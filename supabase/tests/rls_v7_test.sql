-- Checks for the v7 hardening. Runs after rls_test.sql and rls_v2_test.sql
-- on the same database (uses reporter1-5 from the v2 checks).
\set ON_ERROR_STOP on

create or replace function pg_temp.act_as(p_user text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p_user, false);
  execute 'set role authenticated';
end $$;

-- Realtime publishes inserts only.
do $$
begin
  if (select pubdelete or pubupdate from pg_publication where pubname = 'supabase_realtime') then
    raise exception 'realtime still publishes delete/update events';
  end if;
end $$;

-- Size caps per type, and every type counts in the inbox quota.
select pg_temp.act_as('00000000-0000-0000-0000-000000000101');
do $$
begin
  begin
    perform public.relay_send(repeat('G', 43), gen_random_uuid(), '00000000-0000-0000-0000-000000000102',
                              'delete', repeat('x', 20000));
    raise exception 'an oversized delete envelope was accepted';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
update private.settings set value = 1 where key in ('inbox_mb', 'inbox_pair_mb');
select pg_temp.act_as('00000000-0000-0000-0000-000000000101');
do $$
declare i int;
begin
  for i in 1..16 loop
    perform public.relay_send(repeat('G', 43), gen_random_uuid(), '00000000-0000-0000-0000-000000000102',
                              'receipt', repeat('r', 65000));
  end loop;
  begin
    perform public.relay_send(repeat('G', 43), gen_random_uuid(), '00000000-0000-0000-0000-000000000102',
                              'receipt', repeat('r', 65000));
    raise exception 'receipts are not counted in the inbox quota';
  exception when sqlstate 'BVM06' then null;
  end;
  -- Wipe and delete commands keep a small reserve above a full inbox.
  perform public.relay_send(repeat('G', 43), gen_random_uuid(), '00000000-0000-0000-0000-000000000102',
                            'delete', repeat('w', 1000));
end $$;
reset role;
update private.settings set value = 10 where key = 'inbox_mb';
update private.settings set value = 3 where key = 'inbox_pair_mb';

-- Global cap: a full server refuses messages but not wipe commands.
insert into private.stats (key, value) values ('relay_bytes', 999999999999)
on conflict (key) do update set value = excluded.value;
select pg_temp.act_as('00000000-0000-0000-0000-000000000101');
do $$
begin
  begin
    perform public.relay_send(repeat('G', 43), gen_random_uuid(), '00000000-0000-0000-0000-000000000103', 'message', 'm');
    raise exception 'a full server accepted a message';
  exception when sqlstate 'BVM06' then null;
  end;
  perform public.relay_send(repeat('G', 43), gen_random_uuid(), '00000000-0000-0000-0000-000000000103', 'delete', 'w');
end $$;
reset role;
select private.refresh_stats();
delete from public.relay;

-- A new phone removes the old phone's push address.
select pg_temp.act_as('00000000-0000-0000-0000-000000000101');
select public.set_push_token(repeat('G', 43), 'fid-reporter1');
select public.replace_device_keys(repeat('Q', 43), repeat('Q', 43), null, null);
reset role;
do $$
begin
  if exists (select 1 from private.push_tokens where user_id = '00000000-0000-0000-0000-000000000101') then
    raise exception 'the old phone keeps its push address';
  end if;
end $$;

-- Usernames: reserved by pattern, freed names are held for 30 days.
select pg_temp.act_as('00000000-0000-0000-0000-000000000103');
do $$
begin
  begin
    perform public.change_username(repeat('I', 43), 'bvm_support');
    raise exception 'a reserved pattern was accepted';
  exception when unique_violation then null;
  end;
  begin
    perform public.change_username(repeat('I', 43), 'adm1n_x');
    raise exception 'a look-alike reserved name was accepted';
  exception when unique_violation then null;
  end;
  begin
    perform public.change_username(repeat('I', 43), 'dana');
    raise exception 'a freed username was taken at once';
  exception when unique_violation then null;
  end;
  if public.username_available('dana') then raise exception 'username_available ignores held names'; end if;
  if public.username_available('admin') then raise exception 'username_available ignores reserved names'; end if;
end $$;

-- A restricted account cannot start chats and cannot be found.
reset role;
update public.users set restricted_at = now() where id = '00000000-0000-0000-0000-000000000104';
select pg_temp.act_as('00000000-0000-0000-0000-000000000104');
do $$
begin
  begin
    perform public.claim_one_time_key('00000000-0000-0000-0000-00000000000a');
    raise exception 'a restricted account could start a chat';
  exception when sqlstate 'BVM07' then null;
  end;
end $$;
select pg_temp.act_as('00000000-0000-0000-0000-000000000105');
do $$
begin
  if (select count(*) from public.lookup_user('reporter4')) <> 0 then
    raise exception 'a restricted account is still discoverable';
  end if;
end $$;

-- One-time keys: over the per-target limit only the fallback is handed out.
reset role;
update private.settings set value = 0 where key = 'claims_per_target_hour';
do $$
declare v_before integer;
begin
  select count(*) into v_before from public.one_time_keys where user_id = '00000000-0000-0000-0000-00000000000a';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000105', false);
  execute 'set role authenticated';
  perform * from public.claim_one_time_key('00000000-0000-0000-0000-00000000000a');
  execute 'reset role';
  if (select count(*) from public.one_time_keys where user_id = '00000000-0000-0000-0000-00000000000a') <> v_before then
    raise exception 'one-time keys were handed out over the per-target limit';
  end if;
end $$;
reset role;
update private.settings set value = 100 where key = 'claims_per_target_hour';

-- Operator: unsuspend clears the suspension, the reports and the e-mail ban.
select private.unsuspend_user('eve');
do $$
begin
  if (select suspended_at is not null or restricted_at is not null from public.users where username = 'eve') then
    raise exception 'unsuspend left eve suspended or restricted';
  end if;
  if private.is_email_blocked('eve@example.org') then raise exception 'unsuspend left the e-mail ban'; end if;
  if exists (select 1 from private.spam_reports where reported_id = '00000000-0000-0000-0000-0000000000d2') then
    raise exception 'unsuspend left the reports';
  end if;
end $$;

-- E-mail bans match plus-addresses, Gmail dots and subdomains.
select private.block_email('John.Smith+x@GoogleMail.com');
select private.block_email_domain('spam.example');
do $$
begin
  if not private.is_email_blocked('johnsmith@gmail.com') then raise exception 'gmail dots not normalized'; end if;
  if not private.is_email_blocked('john.smith+promo@gmail.com') then raise exception 'plus-address not normalized'; end if;
  if not private.is_email_blocked('a@mail.spam.example') then raise exception 'subdomain of a banned domain allowed'; end if;
  if private.is_email_blocked('someone@notspam.example') then raise exception 'domain suffix matched too broadly'; end if;
end $$;

-- Sign-up caps count confirmed users; unconfirmed ones have their own cap.
update private.settings set value = 2 where key = 'unconfirmed_signups_per_hour';
insert into auth.users (id, email, email_confirmed_at)
select gen_random_uuid(), 'pending' || g || '@example.org', null from generate_series(1, 2) g;
do $$
begin
  if (public.bvm_before_user_created('{"user":{"email":"new@example.org"}}'::jsonb)->'error') is null then
    raise exception 'unconfirmed sign-up cap not applied';
  end if;
end $$;
update private.settings set value = 300 where key = 'unconfirmed_signups_per_hour';
do $$
begin
  if public.bvm_before_user_created('{"user":{"email":"new@example.org"}}'::jsonb) <> '{}'::jsonb then
    raise exception 'unconfirmed users counted against the confirmed sign-up cap';
  end if;
end $$;

-- Sliding window: a fresh window still carries the previous one's weight.
do $$
declare v double precision;
begin
  insert into private.rate_limits (user_id, action, window_start, hits, prev_hits)
  values ('00000000-0000-0000-0000-000000000105', 'test', now() - interval '61 minutes', 100, 0)
  on conflict (user_id, action) do update set window_start = excluded.window_start, hits = 100, prev_hits = 0;
  v := private.rate_count('00000000-0000-0000-0000-000000000105', 'test', 1, interval '1 hour');
  if v < 90 then raise exception 'sliding window lost the previous window (%).', v; end if;
end $$;

select 'ALL V7 CHECKS PASSED' as result;
