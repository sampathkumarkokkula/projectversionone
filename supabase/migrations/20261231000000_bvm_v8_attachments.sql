-- =============================================================================
-- BVM v8: room for voice messages and files. Apply after v1-v7 (SQL editor:
-- paste and run, or run supabase/bvm_all_in_one.sql). Safe to re-run.
--
-- Files (up to 5 MB) and voice messages travel like photos: end-to-end
-- encrypted parts of 30 KB, each in its own relay envelope (about 54 KB once
-- encrypted and encoded), deleted when delivered and after 7 days at the
-- latest. A 5 MB file is about 9 MB on the relay, more than the old 3 MB
-- per-sender allowance of one inbox, so a file to someone who is offline
-- would wait on the sender's phone. The two inbox limits are raised, but
-- only where they still have the v7 defaults (an operator's own values are
-- kept). The server-wide cap (relay_max_mb) and the per-sender hourly and
-- daily budgets stay as they are.
--
-- Edits, reactions, typing signals and "view-once photo opened" notices use
-- the existing relay types (message / receipt), so the relay table and its
-- policies do not change.
-- =============================================================================

update private.settings set value = 12 where key = 'inbox_pair_mb' and value = 3;
update private.settings set value = 25 where key = 'inbox_mb' and value = 10;
