-- P44 - visibility hardening for signed media and engagement rows
--
-- Findings (2026-12-03 audit against the hosted schema):
--
--   1. `storage.objects` SELECT policy calls `post_media_visible(name)`, which
--      only asked "is the parent post visible (or mine)". Blocking hid posts in
--      `posts_read` but did NOT stop a blocked account from requesting a signed
--      URL for the other account's media by path. Blocking is meant to be
--      symmetric, so the signing gate must honour it too.
--   2. `post_reactions` and `post_ratings` had `using (true)` reads: any caller
--      could select rows belonging to a post that moderation had removed, or to
--      a post whose author blocked them. Aggregates are already scoped by
--      `public_post_stats` (visible rows only); the raw rows were not.
--
-- Already correct and left alone:
--   * `post_comments.comments_read` and `post_attachments.attachments_read`
--     gate on `exists (select 1 from posts ...)`, which is evaluated with the
--     caller's RLS, so hidden/removed/blocked posts hide their comments and
--     attachment metadata.
--   * `public_post_stats` selects `where visibility = 'visible'`.
--   * anonymous readers keep access to media of visible posts. That is
--     intentional public content and is NOT a blocking guarantee: a blocked
--     account that is signed out can still view a public post. This is recorded
--     in docs/P44_SECURITY_REVIEW.md.
--
-- Rollback:
--   restore the previous `post_media_visible` body (no block clause) and the
--   previous `reactions_read` / `ratings_read` policies (`using (true)`).

-- ---------------------------------------------------------------------------
-- 1. Signed media follows block semantics (anonymous access unchanged)
-- ---------------------------------------------------------------------------

create or replace function public.post_media_visible(p_name text)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select exists (
    select 1
    from public.post_attachments a
    join public.posts p on p.id = a.post_id
    where a.storage_path = p_name
      and (
        p.visibility = 'visible'
        or p.user_id = (select auth.uid())
      )
      and (
        (select auth.uid()) is null
        or not public.is_blocked(p.user_id, (select auth.uid()))
      )
  );
$function$;

comment on function public.post_media_visible(text) is
  'P44: a post-media path can be signed when its post is visible (or yours) '
  'and the caller is not blocked from the author. Anonymous callers still see '
  'visible public media by design.';

revoke all on function public.post_media_visible(text) from public;
grant execute on function public.post_media_visible(text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Reactions are readable only through a post the caller can read
-- ---------------------------------------------------------------------------

drop policy if exists reactions_read on public.post_reactions;

create policy reactions_read on public.post_reactions
  for select to anon, authenticated
  using (
    exists (
      select 1
      from public.posts p
      where p.id = post_reactions.post_id
        and (p.visibility = 'visible' or p.user_id = (select auth.uid()))
        and (
          (select auth.uid()) is null
          or not public.is_blocked(p.user_id, (select auth.uid()))
        )
    )
  );

comment on policy reactions_read on public.post_reactions is
  'P44: reaction rows follow the parent post visibility, so removed posts and '
  'blocked authors stop leaking engagement rows.';

-- ---------------------------------------------------------------------------
-- 3. Same rule for star ratings
-- ---------------------------------------------------------------------------

drop policy if exists ratings_read on public.post_ratings;

create policy ratings_read on public.post_ratings
  for select to anon, authenticated
  using (
    exists (
      select 1
      from public.posts p
      where p.id = post_ratings.post_id
        and (p.visibility = 'visible' or p.user_id = (select auth.uid()))
        and (
          (select auth.uid()) is null
          or not public.is_blocked(p.user_id, (select auth.uid()))
        )
    )
  );

comment on policy ratings_read on public.post_ratings is
  'P44: rating rows follow the parent post visibility, matching reactions.';
