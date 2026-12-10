-- =============================================================================
-- BVM v7: security hardening after the 30 Nov 2026 audit. Apply after v1-v6
-- (SQL editor: paste and run, or run supabase/bvm_all_in_one.sql). Safe to
-- re-run.
--
--   * Storage caps (audit H3): every relay type is size-limited and counted
--     in the inbox quota; per-sender byte budgets per hour and per day; a
--     global cap on waiting data (refreshed every minute) keeps the database
--     from filling up; inboxes of phones that never fetched are purged.
--   * Sliding-window rate limits (no 2x bursts at window edges) and limits
--     on the remaining RPCs (audit L8).
--   * Spam reports no longer suspend anyone automatically (audit M3): five
--     reports only *restrict* an account (cannot be found, cannot start new
--     chats; existing chats keep working). Suspension and the e-mail ban are
--     operator decisions: private.suspend_user / private.unsuspend_user.
--   * Sign-up caps count confirmed users only, so requesting codes cannot
--     close registration (audit M5); unconfirmed sign-ups are purged faster.
--   * Realtime publishes INSERT events only (audit M4).
--   * Old phone's push address removed when a new phone takes over (L2);
--     wake-up pushes limited per sender and recipient (L3).
--   * One-time keys: a global per-target limit, after which only the
--     fallback key is handed out; no keys for suspended users (L9).
--   * Usernames: reserved by pattern, freed names held 30 days, the
--     24-hour change limit is race-free (L6). E-mail bans also match
--     plus-addresses, Gmail dots and subdomains (L7).
--
-- Every limit lives in private.settings and can be changed without an app
-- update, e.g.:  update private.settings set value = 500 where key = 'relay_max_mb';
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Settings and stats
-- ---------------------------------------------------------------------------
insert into private.settings (key, value) values
  ('relay_max_mb', 250),          -- all undelivered envelopes together
  ('inbox_mb', 10),               -- waiting for one recipient
  ('inbox_pair_mb', 3),           -- from one sender to one recipient
  ('send_mb_per_hour', 25),       -- one sender, all recipients
  ('send_mb_per_day', 100),
  ('unconfirmed_signups_per_hour', 300),
  ('report_threshold', 5),
  ('reporter_min_age_days', 3),
  ('claims_per_target_hour', 100),
  ('pushes_per_pair_hour', 60)
on conflict (key) do nothing;

create table if not exists private.stats (
  key        text primary key,
  value      bigint not null,
  updated_at timestamptz not null default now()
);
alter table private.stats enable row level security;

create or replace function private.refresh_stats()
returns void
language sql
security definer
set search_path = ''
as $$
  insert into private.stats (key, value)
  select 'relay_bytes', coalesce(sum(octet_length(r.ciphertext)), 0) from public.relay r
  on conflict (key) do update set value = excluded.value, updated_at = now()
$$;
revoke all on function private.refresh_stats() from public, anon, authenticated;
select private.refresh_stats();

-- ---------------------------------------------------------------------------
-- Rate limits: sliding window (the previous window is weighted by how much
-- of it still overlaps), with amounts for byte budgets.
-- ---------------------------------------------------------------------------
alter table private.rate_limits add column if not exists prev_hits bigint not null default 0;
alter table private.rate_limits alter column hits type bigint;

create or replace function private.rate_count(p_uid uuid, p_action text, p_amount bigint, p_window interval)
returns double precision
language plpgsql
set search_path = ''
as $$
declare
  v_row private.rate_limits%rowtype;
  v_elapsed double precision;
begin
  if p_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  insert into private.rate_limits as t (user_id, action, window_start, hits, prev_hits)
  values (p_uid, p_action, now(), p_amount, 0)
  on conflict (user_id, action) do update
    set prev_hits = case when t.window_start <= now() - 2 * p_window then 0
                         when t.window_start <= now() - p_window then t.hits
                         else t.prev_hits end,
        hits = case when t.window_start <= now() - p_window then p_amount else t.hits + p_amount end,
        window_start = case when t.window_start <= now() - p_window then now() else t.window_start end
  returning t.* into v_row;
  v_elapsed := extract(epoch from (now() - v_row.window_start)) / extract(epoch from p_window);
  return v_row.hits + v_row.prev_hits * greatest(0, 1 - v_elapsed);
end
$$;
revoke all on function private.rate_count(uuid, text, bigint, interval) from public, anon, authenticated;

-- Raises BVM05 over the limit (the increment is rolled back with the call).
create or replace function private.hit_rate_limit(p_uid uuid, p_action text, p_limit integer, p_window interval)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if private.rate_count(p_uid, p_action, 1, p_window) > p_limit then
    raise exception 'too many requests, try again later' using errcode = 'BVM05';
  end if;
end
$$;
revoke all on function private.hit_rate_limit(uuid, text, integer, interval) from public, anon, authenticated;

create or replace function private.hit_byte_limit(p_uid uuid, p_action text, p_bytes bigint, p_limit bigint, p_window interval)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if private.rate_count(p_uid, p_action, p_bytes, p_window) > p_limit then
    raise exception 'too much data sent, try again later' using errcode = 'BVM05';
  end if;
end
$$;
revoke all on function private.hit_byte_limit(uuid, text, bigint, bigint, interval) from public, anon, authenticated;

-- Non-raising variant: true while under the limit (the hit is kept).
create or replace function private.rate_ok(p_uid uuid, p_action text, p_limit integer, p_window interval)
returns boolean
language plpgsql
set search_path = ''
as $$
begin
  return private.rate_count(p_uid, p_action, 1, p_window) <= p_limit;
end
$$;
revoke all on function private.rate_ok(uuid, text, integer, interval) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Relay storage caps (H3)
-- ---------------------------------------------------------------------------
create or replace function private.assert_relay_allowed(p_sender uuid, p_recipient uuid, p_type text, p_bytes integer)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_cap     integer := case p_type
                         when 'message' then 65536
                         when 'receipt' then 65536    -- also carries the (small) profile picture
                         when 'delete' then 16384
                         when 'timer_change' then 4096
                       end;
  v_control boolean := p_type in ('delete', 'timer_change');
  v_mb      bigint := 1048576;
  v_total   bigint;
  v_pair    bigint;
  v_reserve bigint := 0;
begin
  if v_cap is not null and p_bytes > v_cap then
    raise exception 'envelope too large' using errcode = '22023';
  end if;
  perform private.hit_byte_limit(p_sender, 'send_bytes_hour', p_bytes,
                                 private.setting('send_mb_per_hour', 25) * v_mb, interval '1 hour');
  perform private.hit_byte_limit(p_sender, 'send_bytes_day', p_bytes,
                                 private.setting('send_mb_per_day', 100) * v_mb, interval '1 day');
  -- Whole server: wipe and delete commands still get through.
  if not v_control and coalesce((select s.value from private.stats s where s.key = 'relay_bytes'), 0)
       > private.setting('relay_max_mb', 250) * v_mb then
    raise exception 'the server is busy, try again later' using errcode = 'BVM06';
  end if;
  select coalesce(sum(octet_length(r.ciphertext)), 0),
         coalesce(sum(octet_length(r.ciphertext)) filter (where r.sender_id = p_sender), 0)
    into v_total, v_pair
    from public.relay r
   where r.recipient_id = p_recipient;
  -- Control envelopes may use a small reserve above a full inbox.
  if v_control then
    v_reserve := v_mb;
  end if;
  if v_total + p_bytes > private.setting('inbox_mb', 10) * v_mb + v_reserve
     or v_pair + p_bytes > private.setting('inbox_pair_mb', 3) * v_mb + v_reserve then
    raise exception 'the recipient''s inbox is full, try again later' using errcode = 'BVM06';
  end if;
end
$$;
revoke all on function private.assert_relay_allowed(uuid, uuid, text, integer) from public, anon, authenticated;

create or replace function public.relay_send(
  p_device_key text,
  p_id         uuid,
  p_recipient  uuid,
  p_type       text,
  p_ciphertext text,
  p_expires_at timestamptz default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.assert_not_suspended(v_uid);
  if p_id is null or p_recipient is null then
    raise exception 'missing id or recipient' using errcode = '22023';
  end if;
  perform private.hit_rate_limit(v_uid, 'send', 3000, interval '1 hour');
  if exists (select 1 from private.blocks b where b.blocker_id = p_recipient and b.blocked_id = v_uid) then
    return;
  end if;
  -- A retry of an envelope that is already stored is a no-op, not a quota hit.
  if exists (select 1 from public.relay r where r.id = p_id) then
    return;
  end if;
  perform private.assert_relay_allowed(v_uid, p_recipient, p_type, octet_length(coalesce(p_ciphertext, '')));
  insert into public.relay (id, recipient_id, sender_id, type, ciphertext, expires_at)
  values (p_id, p_recipient, v_uid, p_type, p_ciphertext, p_expires_at)
  on conflict (id) do nothing;
end
$$;

create or replace function public.relay_fetch(p_device_key text, p_limit integer default 100)
returns table (id uuid, sender_id uuid, type text, ciphertext text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.hit_rate_limit(v_uid, 'fetch', 7200, interval '1 hour');
  update public.users u set last_fetch_at = now()
   where u.id = v_uid and (u.last_fetch_at is null or u.last_fetch_at < now() - interval '1 hour');
  return query
    select r.id, r.sender_id, r.type, r.ciphertext
      from public.relay r
     where r.recipient_id = v_uid and r.expires_at > now()
     order by r.created_at, r.id
     limit least(greatest(coalesce(p_limit, 100), 1), 200);
end
$$;

create or replace function public.relay_ack(p_device_key text, p_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := auth.uid();
  v_count integer;
begin
  perform private.assert_current_device(v_uid, p_device_key);
  if p_ids is null or cardinality(p_ids) = 0 then
    return 0;
  end if;
  if cardinality(p_ids) > 200 then
    raise exception 'too many ids' using errcode = '22023';
  end if;
  perform private.hit_rate_limit(v_uid, 'ack', 7200, interval '1 hour');
  delete from public.relay r where r.recipient_id = v_uid and r.id = any (p_ids);
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- Expired envelopes; inboxes of phones that stopped fetching (30 days) or
-- never fetched (1 day after registration); stats refresh every minute.
select cron.schedule(
  'bvm-relay-ttl',
  '*/5 * * * *',
  $$delete from public.relay where expires_at < now()
      or recipient_id in (select u.id from public.users u
                           where u.last_fetch_at < now() - interval '30 days'
                              or (u.last_fetch_at is null and u.created_at < now() - interval '1 day'))$$
);
select cron.schedule('bvm-relay-stats', '* * * * *', $$select private.refresh_stats()$$);

-- ---------------------------------------------------------------------------
-- Realtime: INSERT events only (M4). Supabase does not apply RLS to DELETE
-- events, which would tell any subscriber when envelopes were fetched.
-- ---------------------------------------------------------------------------
alter publication supabase_realtime set (publish = 'insert');

-- ---------------------------------------------------------------------------
-- Device takeover (L2, L8)
-- ---------------------------------------------------------------------------
create or replace function public.replace_device_keys(
  p_identity_key  text,
  p_signing_key   text,
  p_fallback_key  jsonb,
  p_one_time_keys jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.hit_rate_limit(v_uid, 'replace_keys', 10, interval '1 day');
  perform private.assert_b64(p_identity_key, 40, 64);
  perform private.assert_b64(p_signing_key, 40, 64);

  update public.users
     set identity_key = p_identity_key,
         signing_key = p_signing_key,
         fallback_key = private.clean_signed_key(p_fallback_key),
         keys_updated_at = now(),
         last_fetch_at = now()
   where id = v_uid;
  if not found then
    raise exception 'no account for this user' using errcode = 'P0002';
  end if;

  delete from public.one_time_keys where user_id = v_uid;
  delete from public.relay where recipient_id = v_uid;
  delete from private.inbox_tokens where user_id = v_uid;
  -- The previous phone must not be woken for this account any more.
  delete from private.push_tokens where user_id = v_uid;
  perform private.insert_one_time_keys(v_uid, p_one_time_keys);
end
$$;

create or replace function public.upload_keys(
  p_device_key    text,
  p_one_time_keys jsonb,
  p_fallback_key  jsonb default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := auth.uid();
  v_count integer;
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.hit_rate_limit(v_uid, 'upload_keys', 30, interval '1 hour');
  perform private.insert_one_time_keys(v_uid, p_one_time_keys);
  if p_fallback_key is not null and jsonb_typeof(p_fallback_key) <> 'null' then
    update public.users
       set fallback_key = private.clean_signed_key(p_fallback_key), keys_updated_at = now()
     where id = v_uid;
  end if;
  select count(*) into v_count from public.one_time_keys where user_id = v_uid;
  return v_count;
end
$$;

create or replace function public.set_push_token(p_device_key text, p_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.hit_rate_limit(v_uid, 'push_token', 30, interval '1 hour');
  if p_token is null or length(p_token) = 0 then
    delete from private.push_tokens where user_id = v_uid;
    return;
  end if;
  if length(p_token) > 4096 then
    raise exception 'invalid token' using errcode = '22023';
  end if;
  delete from private.push_tokens where fcm_token = p_token and user_id <> v_uid;
  insert into private.push_tokens (user_id, fcm_token)
  values (v_uid, p_token)
  on conflict (user_id) do update set fcm_token = excluded.fcm_token, updated_at = now();
end
$$;

create or replace function public.set_inbox_token(p_device_key text, p_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.hit_rate_limit(v_uid, 'inbox_token', 30, interval '1 hour');
  if p_token is null or length(p_token) < 32 or length(p_token) > 128 then
    raise exception 'invalid token' using errcode = '22023';
  end if;
  insert into private.inbox_tokens (user_id, token_hash)
  values (v_uid, encode(extensions.digest(p_token, 'sha256'), 'hex'))
  on conflict (user_id) do update set token_hash = excluded.token_hash, updated_at = now();
end
$$;

-- Wake-ups: at most one per recipient every 5 s, and per sender/recipient
-- pair at most pushes_per_pair_hour (L3).
create or replace function public.push_targets(p_sender uuid, p_relay_ids uuid[])
returns table (recipient_id uuid, fcm_token text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_uid uuid;
begin
  if p_relay_ids is null or cardinality(p_relay_ids) = 0 or cardinality(p_relay_ids) > 100 then
    return;
  end if;
  for v_uid in
    select distinct r.recipient_id from public.relay r
     where r.id = any (p_relay_ids) and r.sender_id = p_sender and r.type = 'message'
  loop
    if not private.rate_ok(p_sender, 'push:' || v_uid::text,
                           private.setting('pushes_per_pair_hour', 60), interval '1 hour') then
      continue;
    end if;
    return query
      with due as (
        update private.push_tokens t
           set last_push_at = now()
         where t.user_id = v_uid
           and (t.last_push_at is null or t.last_push_at < now() - interval '5 seconds')
        returning t.user_id, t.fcm_token
      )
      select due.user_id, due.fcm_token from due;
  end loop;
end
$$;
revoke all on function public.push_targets(uuid, uuid[]) from public, anon, authenticated;
grant execute on function public.push_targets(uuid, uuid[]) to service_role;

-- ---------------------------------------------------------------------------
-- Blocking (L8): rate limits and a cap on the block list.
-- ---------------------------------------------------------------------------
create or replace function public.block_user(p_device_key text, p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  perform private.assert_current_device(v_uid, p_device_key);
  if p_user is null or p_user = v_uid then
    raise exception 'invalid user' using errcode = '22023';
  end if;
  perform private.hit_rate_limit(v_uid, 'block', 200, interval '1 day');
  if (select count(*) from private.blocks b where b.blocker_id = v_uid) >= 5000 then
    raise exception 'block list is full' using errcode = 'BVM05';
  end if;
  insert into private.blocks (blocker_id, blocked_id)
  select v_uid, p_user where exists (select 1 from auth.users au where au.id = p_user)
  on conflict do nothing;
  delete from public.relay r where r.recipient_id = v_uid and r.sender_id = p_user;
end
$$;

create or replace function public.unblock_user(p_device_key text, p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.hit_rate_limit(v_uid, 'unblock', 200, interval '1 day');
  delete from private.blocks b where b.blocker_id = v_uid and b.blocked_id = p_user;
end
$$;

create or replace function public.my_blocks()
returns table (user_id uuid, username text, blocked_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.hit_rate_limit(auth.uid(), 'my_blocks', 120, interval '1 hour');
  return query
    select b.blocked_id, u.username, b.created_at
      from private.blocks b
      left join public.users u on u.id = b.blocked_id
     where b.blocker_id = auth.uid()
     order by b.created_at desc
     limit 5000;
end
$$;

-- ---------------------------------------------------------------------------
-- Spam (M3): reports restrict, the operator suspends.
-- ---------------------------------------------------------------------------
alter table public.users add column if not exists restricted_at timestamptz;

create or replace function private.assert_not_restricted(p_uid uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if exists (select 1 from public.users u where u.id = p_uid and u.restricted_at is not null) then
    raise exception 'this account is restricted after spam reports' using errcode = 'BVM07';
  end if;
end
$$;
revoke all on function private.assert_not_restricted(uuid) from public, anon, authenticated;

create or replace function public.report_spam(p_device_key text, p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_reports integer;
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.hit_rate_limit(v_uid, 'report', 20, interval '1 day');
  perform public.block_user(p_device_key, p_user);
  insert into private.spam_reports (reporter_id, reported_id)
  select v_uid, p_user where exists (select 1 from auth.users au where au.id = p_user)
  on conflict (reporter_id, reported_id) do nothing;

  select count(*) into v_reports
    from private.spam_reports s
    join public.users reporter on reporter.id = s.reporter_id
   where s.reported_id = p_user
     and s.created_at > now() - interval '30 days'
     and reporter.created_at < now() - make_interval(days => private.setting('reporter_min_age_days', 3))
     and reporter.restricted_at is null
     and reporter.suspended_at is null;

  if v_reports >= private.setting('report_threshold', 5) then
    -- Cannot be found or start new chats; existing chats keep working, so a
    -- coordinated false report cannot cut someone off. Review it with:
    --   select * from private.restricted_accounts;
    update public.users set restricted_at = now() where id = p_user and restricted_at is null;
  end if;
end
$$;

-- Operator review list (SQL editor).
create or replace view private.restricted_accounts as
  select u.username, u.restricted_at, u.suspended_at, u.created_at,
         (select count(*) from private.spam_reports s where s.reported_id = u.id) as reports
    from public.users u
   where u.restricted_at is not null or u.suspended_at is not null;

-- Operator decisions (SQL editor only).
create or replace function private.suspend_user(p_username text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid;
begin
  select u.id into v_uid from public.users u where u.username = lower(trim(p_username));
  if v_uid is null then raise exception 'no such user'; end if;
  update public.users set suspended_at = now(), restricted_at = coalesce(restricted_at, now()) where id = v_uid;
  perform private.block_email((select au.email from auth.users au where au.id = v_uid), 'spam');
  delete from public.one_time_keys where user_id = v_uid;
end
$$;

create or replace function private.unsuspend_user(p_username text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid;
  v_email text;
begin
  select u.id into v_uid from public.users u where u.username = lower(trim(p_username));
  if v_uid is null then raise exception 'no such user'; end if;
  select au.email into v_email from auth.users au where au.id = v_uid;
  update public.users set suspended_at = null, restricted_at = null where id = v_uid;
  delete from private.spam_reports where reported_id = v_uid;
  delete from private.blocked_emails
   where email_hash in (private.email_hash(v_email), private.email_hash(private.email_canonical(v_email)));
end
$$;
revoke all on function private.suspend_user(text) from public, anon, authenticated;
revoke all on function private.unsuspend_user(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- E-mail bans (L7): canonical form also covers plus-addresses and Gmail dots;
-- banned domains also cover their subdomains.
-- ---------------------------------------------------------------------------
create or replace function private.email_canonical(p_email text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_email  text := lower(trim(coalesce(p_email, '')));
  v_local  text := split_part(v_email, '@', 1);
  v_domain text := split_part(v_email, '@', 2);
begin
  v_local := split_part(v_local, '+', 1);
  if v_domain in ('gmail.com', 'googlemail.com') then
    v_local := replace(v_local, '.', '');
    v_domain := 'gmail.com';
  end if;
  return v_local || '@' || v_domain;
end
$$;
revoke all on function private.email_canonical(text) from public, anon, authenticated;

create or replace function private.is_email_blocked(p_email text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_email is not null and (
    exists (select 1 from private.blocked_emails b
             where b.email_hash in (private.email_hash(p_email), private.email_hash(private.email_canonical(p_email))))
    or exists (
      select 1 from private.blocked_email_domains d
       where lower(split_part(trim(p_email), '@', 2)) = d.domain
          or lower(split_part(trim(p_email), '@', 2)) like '%.' || d.domain
    )
  )
$$;

create or replace function private.block_email(p_email text, p_reason text default 'manual')
returns void
language sql
security definer
set search_path = ''
as $$
  insert into private.blocked_emails (email_hash, reason)
  values (private.email_hash(private.email_canonical(p_email)), coalesce(p_reason, 'manual'))
  on conflict (email_hash) do nothing
$$;

-- ---------------------------------------------------------------------------
-- Usernames (L6)
-- ---------------------------------------------------------------------------
create table if not exists private.released_usernames (
  username    text primary key,
  user_id     uuid,
  released_at timestamptz not null default now()
);
alter table private.released_usernames enable row level security;

create or replace function private.assert_username_allowed(p_username text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
declare
  -- Look-alike digits and separators do not get around the reserved words.
  v_plain text := replace(translate(coalesce(p_username, ''), '013457', 'oieast'), '_', '');
begin
  if p_username is null or p_username !~ '^[a-z0-9_]{3,24}$' then
    raise exception 'invalid username' using errcode = '22023';
  end if;
  if v_plain in ('help', 'root', 'staff', 'system', 'security', 'moderator', 'team', 'info', 'contact', 'service')
     or v_plain ~ '(admin|bvm|support|official|moderat|verified)' then
    raise exception 'this username is reserved' using errcode = '23505';
  end if;
end
$$;

-- Taken, reserved, or released by someone else in the last 30 days.
create or replace function private.assert_username_free(p_username text, p_uid uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  perform private.assert_username_allowed(p_username);
  if exists (select 1 from private.released_usernames r
              where r.username = p_username and r.released_at > now() - interval '30 days'
                and r.user_id is distinct from p_uid) then
    raise exception 'this username is not available yet' using errcode = '23505';
  end if;
end
$$;
revoke all on function private.assert_username_free(text, uuid) from public, anon, authenticated;

create or replace function private.users_release_username()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    insert into private.released_usernames (username, user_id) values (old.username, old.id)
    on conflict (username) do update set user_id = excluded.user_id, released_at = now();
    return old;
  end if;
  if new.username is distinct from old.username then
    insert into private.released_usernames (username, user_id) values (old.username, old.id)
    on conflict (username) do update set user_id = excluded.user_id, released_at = now();
  end if;
  return new;
end
$$;
revoke all on function private.users_release_username() from public, anon, authenticated;
drop trigger if exists users_release_username on public.users;
create trigger users_release_username
  after update of username or delete on public.users
  for each row execute function private.users_release_username();

create or replace function public.username_available(p_username text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.hit_rate_limit(auth.uid(), 'lookup', 200, interval '1 hour');
  begin
    perform private.assert_username_free(p_username, auth.uid());
  exception when others then
    return false;
  end;
  return not exists (select 1 from public.users u where u.username = p_username);
end
$$;

create or replace function public.change_username(p_device_key text, p_username text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_current text;
  v_changed timestamptz;
begin
  perform private.assert_current_device(v_uid, p_device_key);
  perform private.assert_not_suspended(v_uid);
  perform private.assert_username_free(p_username, v_uid);
  select u.username, u.username_changed_at into v_current, v_changed
    from public.users u where u.id = v_uid
    for update;
  if v_current = p_username then
    return;
  end if;
  if v_changed is not null and v_changed > now() - interval '24 hours' then
    raise exception 'the username can be changed once every 24 hours' using errcode = 'BVM04';
  end if;
  update public.users set username = p_username, username_changed_at = now() where id = v_uid;
end
$$;

create or replace function public.create_account(
  p_username      text,
  p_phone         text,
  p_identity_key  text,
  p_signing_key   text,
  p_fallback_key  jsonb,
  p_one_time_keys jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.hit_rate_limit(v_uid, 'create_account', 10, interval '1 hour');
  if private.is_email_blocked((select au.email from auth.users au where au.id = v_uid)) then
    raise exception 'this e-mail address cannot be used' using errcode = 'BVM03';
  end if;
  if (select count(*) from public.users) >= private.setting('max_accounts', 1000) then
    raise exception 'BVM is not accepting new sign-ups right now' using errcode = 'BVM05';
  end if;
  perform private.assert_username_free(p_username, v_uid);
  if p_phone is null or p_phone !~ '^\+[1-9][0-9]{6,14}$' then
    raise exception 'invalid phone number' using errcode = '22023';
  end if;
  perform private.assert_b64(p_identity_key, 40, 64);
  perform private.assert_b64(p_signing_key, 40, 64);

  insert into public.users (id, username, identity_key, signing_key, fallback_key)
  values (v_uid, p_username, p_identity_key, p_signing_key, private.clean_signed_key(p_fallback_key));

  insert into private.user_contact (user_id, phone_enc)
  values (v_uid, extensions.pgp_sym_encrypt(p_phone, private.contact_key(), 'cipher-algo=aes256'))
  on conflict (user_id) do update
    set phone_enc = excluded.phone_enc, phone_verified = false, updated_at = now();

  perform private.insert_one_time_keys(v_uid, p_one_time_keys);
end
$$;

-- ---------------------------------------------------------------------------
-- Discovery and one-time keys (M3, L9)
-- ---------------------------------------------------------------------------
create or replace function public.lookup_user(p_username text)
returns table (id uuid, username text, identity_key text, signing_key text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.hit_rate_limit(auth.uid(), 'lookup', 200, interval '1 hour');
  return query
    select u.id, u.username, u.identity_key, u.signing_key
      from public.users u
     where u.username = lower(trim(p_username))
       and u.suspended_at is null
       and u.restricted_at is null;
end
$$;

create or replace function public.claim_one_time_key(p_user_id uuid)
returns table (key_id text, public_key text, signature text, is_fallback boolean)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row public.one_time_keys%rowtype;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_user_id = auth.uid() then
    raise exception 'cannot claim your own keys' using errcode = '22023';
  end if;
  perform private.assert_not_suspended(auth.uid());
  perform private.hit_rate_limit(auth.uid(), 'claim', 200, interval '1 hour');
  perform private.hit_rate_limit(auth.uid(), 'claim:' || p_user_id::text, 20, interval '1 hour');
  -- Unknown or suspended targets: nothing to hand out.
  if not exists (select 1 from public.users u where u.id = p_user_id and u.suspended_at is null) then
    return;
  end if;
  -- A restricted account (spam reports) cannot set up new sessions. Its
  -- existing sessions keep working, and others can still write to it.
  perform private.assert_not_restricted(auth.uid());

  -- After claims_per_target_hour claims by anyone, only the fallback key is
  -- handed out, so nobody can drain a user's one-time keys.
  if private.rate_ok(p_user_id, 'claimed', private.setting('claims_per_target_hour', 100), interval '1 hour') then
    delete from public.one_time_keys k
     where k.id = (
       select k2.id from public.one_time_keys k2
        where k2.user_id = p_user_id
        order by k2.id
        limit 1
        for update skip locked
     )
    returning k.* into v_row;
  end if;

  if v_row.id is not null then
    return query select v_row.key_id, v_row.public_key, v_row.signature, false;
    return;
  end if;

  return query
    select u.fallback_key->>'id', u.fallback_key->>'key', u.fallback_key->>'sig', true
      from public.users u
     where u.id = p_user_id and u.fallback_key is not null;
end
$$;

-- ---------------------------------------------------------------------------
-- Sign-up caps (M5): only confirmed users count, so requesting codes for
-- made-up addresses cannot close registration. A separate, much higher cap
-- on unconfirmed sign-ups protects the e-mail quota.
-- ---------------------------------------------------------------------------
create or replace function public.bvm_before_user_created(event jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_busy jsonb := jsonb_build_object('error', jsonb_build_object(
    'message', 'BVM is not accepting new sign-ups right now. Please try again later.',
    'http_code', 429
  ));
begin
  if private.is_email_blocked(event->'user'->>'email') then
    return jsonb_build_object('error', jsonb_build_object(
      'message', 'This e-mail address cannot be used with BVM.',
      'http_code', 403
    ));
  end if;
  if (select count(*) from auth.users au
       where au.created_at > now() - interval '1 hour' and au.email_confirmed_at is not null)
       >= private.setting('signups_per_hour', 30)
     or (select count(*) from auth.users au
          where au.created_at > now() - interval '1 day' and au.email_confirmed_at is not null)
       >= private.setting('signups_per_day', 150)
     or (select count(*) from auth.users au
          where au.created_at > now() - interval '1 hour' and au.email_confirmed_at is null)
       >= private.setting('unconfirmed_signups_per_hour', 300)
     or (select count(*) from public.users) >= private.setting('max_accounts', 1000) then
    return v_busy;
  end if;
  return '{}'::jsonb;
end
$$;
revoke all on function public.bvm_before_user_created(jsonb) from public, anon, authenticated;
grant execute on function public.bvm_before_user_created(jsonb) to supabase_auth_admin;

-- Unconfirmed sign-ups go after 1 hour, confirmed ones without a BVM
-- account after 24 hours.
create or replace function private.purge_unfinished_signups()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  delete from auth.users au
   where not exists (select 1 from public.users u where u.id = au.id)
     and ((au.email_confirmed_at is null and au.created_at < now() - interval '1 hour')
          or au.created_at < now() - interval '24 hours');
  get diagnostics v_count = row_count;
  return v_count;
end
$$;
revoke all on function private.purge_unfinished_signups() from public, anon, authenticated;
select cron.schedule('bvm-purge-unfinished-signups', '*/15 * * * *', $$select private.purge_unfinished_signups()$$);

-- Daily purge of old counters and of usernames held longer than 30 days.
select cron.schedule(
  'bvm-rate-limit-purge',
  '17 3 * * *',
  $$delete from private.rate_limits where window_start < now() - interval '2 days';
    delete from private.released_usernames where released_at < now() - interval '30 days'$$
);
