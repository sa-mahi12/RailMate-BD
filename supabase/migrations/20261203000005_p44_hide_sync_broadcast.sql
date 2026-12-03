-- P44 - hide sync moves from table replication to a private per-account topic
--
-- `post_hides` was briefly on the Realtime publication. INSERT events are
-- filtered by RLS, but Realtime cannot apply RLS to DELETE events (the old row
-- is not visible to the policy). A live two-account probe showed a third
-- account receiving another account's unhide DELETE, which leaked the
-- (user_id, post_id) pair of a private preference.
--
-- Fix: stop replicating the table and use a private Broadcast topic scoped to
-- the signed-in account (`hide-sync:<uid>`). Broadcast on a private channel is
-- authorised by RLS on `realtime.messages`, so only the same account can read
-- or write its own topic. The database stays the source of truth; the broadcast
-- is only a hint that another device changed the list.
--
-- Rollback:
--   drop policy hide_sync_read on realtime.messages;
--   drop policy hide_sync_write on realtime.messages;
--   alter publication supabase_realtime add table public.post_hides;

do $do$
begin
  if exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'post_hides'
  ) then
    alter publication supabase_realtime drop table public.post_hides;
  end if;
end;
$do$;

drop policy if exists hide_sync_read on realtime.messages;
create policy hide_sync_read on realtime.messages
  for select to authenticated
  using (realtime.topic() = 'hide-sync:' || (select auth.uid())::text);

drop policy if exists hide_sync_write on realtime.messages;
create policy hide_sync_write on realtime.messages
  for insert to authenticated
  with check (realtime.topic() = 'hide-sync:' || (select auth.uid())::text);

comment on table public.post_hides is
  'P43/P44 per-reader hide list. Private: the author is never told, no counter, '
  'deleting the row is the undo. Cross-device sync uses the private '
  'hide-sync:<uid> Broadcast topic, never table replication (DELETE events '
  'cannot be RLS-filtered).';
