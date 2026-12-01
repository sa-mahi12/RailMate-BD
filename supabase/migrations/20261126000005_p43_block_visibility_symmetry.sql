-- P43 fix-up 1: block visibility must be symmetric.
--
-- Found by the post-apply checks on 2026-12-01, after 20261126000003 was
-- applied. `posts_read`, `comments_read`, `comments_insert_own` and the
-- `public_profile_cards` view all call
-- `public.is_blocked(<row owner>, auth.uid())`, and the v1 predicate only
-- matched the stored row `blocker_id = <row owner> and blocked_id = me`.
-- Result: when A blocked B, B stopped seeing A (A was the blocker) but A kept
-- seeing B. The gate requires the pair to disappear in **both** directions.
--
-- `block_user` stays one-way as an action - B is never told - but the read
-- predicate has to be symmetric. Only the function body changes: no policy, no
-- grant, no table, no view is touched, so applying this cannot change the shape
-- of any existing row.
--
-- Reverse (manual, only if needed):
--   Re-apply the v1 body from 20261126000003_p43_moderation_console.sql:
--   create or replace function public.is_blocked(p_blocker uuid, p_blocked uuid)
--   returns boolean language sql stable security definer
--   set search_path to '' as $function$
--     select exists (
--       select 1 from public.user_blocks b
--       where b.blocker_id = p_blocker and b.blocked_id = p_blocked
--         and (select auth.uid()) in (p_blocker, p_blocked)
--     );
--   $function$;
--   (comment and grants are unchanged, so nothing else to restore)

begin;

create or replace function public.is_blocked(p_blocker uuid, p_blocked uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select exists (
    select 1
    from public.user_blocks b
    where (
        (b.blocker_id = p_blocker and b.blocked_id = p_blocked)
        or (b.blocker_id = p_blocked and b.blocked_id = p_blocker)
      )
      -- Answers only when the caller is one of the two accounts, so the name
      -- cannot be used to probe someone else's block list.
      and (select auth.uid()) in (p_blocker, p_blocked)
  );
$function$;

comment on function public.is_blocked(uuid, uuid) is
  'True when the two accounts have a block in either direction. Blocking is '
  'one-way as an action but hides each account from the other in reads. '
  'Answers only when the caller is one of the two parties; null caller (anon) '
  'is always false so a signed-out gate is neutral.';

revoke all on function public.is_blocked(uuid, uuid) from public;
grant execute on function public.is_blocked(uuid, uuid) to anon, authenticated;

commit;
