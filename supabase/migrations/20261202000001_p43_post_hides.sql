-- P43 follow-up - "hide this post for me" (per-reader preference)
--
-- Why this exists: reporting asks staff to act, and blocking cuts a whole
-- account off. Neither is the right tool for "I do not want to see this one
-- post again". Every mainstream board has a third, private control for that
-- (Mastodon calls it a filter/mute, Reddit and Facebook "Hide post"), and it
-- must be reversible without telling the author anything.
--
-- Design:
--   * one row per (reader, post); the reader owns it and can delete it, which
--     is the undo;
--   * the post author is never told, gets no counter, and is not affected;
--   * the posts SELECT policy excludes hidden rows for that reader only, so
--     feeds, permalinks and comment threads agree without client filtering;
--   * deleting the post cascades the hide row away, so no stale ids survive;
--   * `my_hidden_posts()` is the only way to list them (RLS on posts would
--     otherwise make the row unreadable), and it is authenticated-only.
--
-- Rollback:
--   drop policy if exists posts_read on public.posts;
--   create policy posts_read on public.posts for select to anon, authenticated
--     using (
--       (visibility = 'visible' or user_id = (select auth.uid()))
--       and ((select auth.uid()) is null
--            or not public.is_blocked(user_id, (select auth.uid())))
--     );
--   drop function if exists public.my_hidden_posts();
--   drop function if exists public.is_post_hidden(uuid);
--   drop table if exists public.post_hides;

-- ---------------------------------------------------------------------------
-- 1. The preference table
-- ---------------------------------------------------------------------------

create table if not exists public.post_hides (
  user_id uuid not null references auth.users (id) on delete cascade,
  post_id uuid not null references public.posts (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, post_id)
);

create index if not exists post_hides_post_idx on public.post_hides (post_id);

alter table public.post_hides enable row level security;

-- Read/insert/delete own rows only. There is no update path: a hide either
-- exists or it does not, and an edited_at column would add nothing.
create policy post_hides_read_own on public.post_hides
  for select to authenticated
  using (user_id = (select auth.uid()));

create policy post_hides_insert_own on public.post_hides
  for insert to authenticated
  with check (user_id = (select auth.uid()));

create policy post_hides_delete_own on public.post_hides
  for delete to authenticated
  using (user_id = (select auth.uid()));

revoke all on table public.post_hides from anon, authenticated;
grant select, insert, delete on table public.post_hides to authenticated;

comment on table public.post_hides is
  'P43 per-reader hide list. Private: the author is never told, there is no '
  'counter, and deleting the row is the undo. Cascades with the post.';

-- ---------------------------------------------------------------------------
-- 2. Policy helper (SECURITY DEFINER so the posts policy can read the table
--    without recursing through its own RLS; returns false for anon)
-- ---------------------------------------------------------------------------

create or replace function public.is_post_hidden(p_post_id uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select exists (
    select 1
    from public.post_hides h
    where h.post_id = p_post_id
      and h.user_id = (select auth.uid())
  );
$function$;

comment on function public.is_post_hidden(uuid) is
  'True when the current reader hid this post. Anonymous readers always get '
  'false, so the public feed is unchanged.';

revoke all on function public.is_post_hidden(uuid) from public;
grant execute on function public.is_post_hidden(uuid) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Replace the posts read policy with the same rule plus the hide exclusion
-- ---------------------------------------------------------------------------

drop policy if exists posts_read on public.posts;

create policy posts_read on public.posts
  for select to anon, authenticated
  using (
    (visibility = 'visible' or user_id = (select auth.uid()))
    and (
      (select auth.uid()) is null
      or not public.is_blocked(user_id, (select auth.uid()))
    )
    and not public.is_post_hidden(id)
  );

comment on policy posts_read on public.posts is
  'P43: visible rows (or your own), never a blocked author, and never a post '
  'the current reader hid for themselves.';

-- ---------------------------------------------------------------------------
-- 4. List the caller's hidden posts so the preference can be undone
-- ---------------------------------------------------------------------------

create or replace function public.my_hidden_posts()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_rows jsonb;
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(entry order by hidden_at desc), '[]'::jsonb)
  into v_rows
  from (
    select
      jsonb_build_object(
        'id', p.id,
        'body', p.body,
        'created_at', p.created_at,
        'hidden_at', h.created_at,
        'author', coalesce(
          nullif(pr.display_name, ''),
          u.username,
          'Traveller'
        )
      ) as entry,
      h.created_at as hidden_at
    from public.post_hides h
    join public.posts p on p.id = h.post_id
    left join public.profiles pr on pr.id = p.user_id
    left join public.usernames u on u.user_id = p.user_id
    where h.user_id = v_uid
  ) rows;

  return v_rows;
end;
$function$;

comment on function public.my_hidden_posts() is
  'The caller''s own hidden posts, newest hide first. Authenticated only; '
  'this is the undo surface and it never includes another reader''s hides.';

revoke all on function public.my_hidden_posts() from public;
grant execute on function public.my_hidden_posts() to authenticated;
