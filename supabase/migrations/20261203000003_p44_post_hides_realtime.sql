-- P44 - same-account hide synchronisation over Realtime
--
-- SUPERSEDED by 20261203000005_p44_hide_sync_broadcast. A live two-account
-- probe proved that Realtime does not apply RLS to DELETE payloads, so an
-- unhide row was delivered to a different account. The table is removed from
-- the publication again and the app uses a private per-account Broadcast topic.
-- Kept unchanged as history: replaying this file followed by .000005 ends in
-- the correct state.
--
-- Hiding a post is a private, per-reader preference. Until now a second device
-- of the same account only saw the change after a manual refresh, because
-- `post_hides` was not on the Realtime publication.
--
-- Safety:
--   * `post_hides` already has RLS with an own-row SELECT policy, and Realtime
--     evaluates RLS for `postgres_changes`, so a subscriber only ever receives
--     its own hide rows - never another account's.
--   * the replica identity is left at the default: the primary key is
--     (user_id, post_id), so a DELETE payload still carries the post id the
--     client needs, without shipping whole rows.
--   * the table stays off the Data API for anonymous callers (no anon grants).
--
-- Rollback:
--   alter publication supabase_realtime drop table public.post_hides;

do $do$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'post_hides'
  ) then
    alter publication supabase_realtime add table public.post_hides;
  end if;
end;
$do$;

comment on table public.post_hides is
  'P43/P44 per-reader hide list. Private: the author is never told, there is no '
  'counter, and deleting the row is the undo. On the Realtime publication so '
  'the same account''s other devices stay in sync; RLS limits events to the '
  'subscriber''s own rows.';
