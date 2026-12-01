-- APPLIED 2026-12-01 - P43 comments threading (2026-11-26)
--
-- One reply level for `public.post_comments`, plus author edits.
-- Applied to `psuzlyingfmstnyfvlnj` on 2026-12-01 after a full rehearsal inside
-- a rolled-back transaction (see `docs/P43_DATABASE_GATE.md` section 9). The
-- body below is exactly what ran. Additive and idempotent: no existing row was
-- touched.
--
-- Why this shape:
--   * Threading is stored as `parent_comment_id self references … on delete
--     cascade`. Deleting a parent therefore deletes its replies inside the
--     same transaction, so no client can leave an orphaned reply behind and
--     the mobile UI's "also removes N replies" confirmation is truthful.
--   * One level is enforced twice: the app refuses to reply to a reply
--     (`CommentThread.replyTargetError`) and `enforce_one_level_reply`
--     rejects the same shape from any other client, including a hand-written
--     REST call. A reply whose parent lives on another post is also rejected,
--     so a thread can never render a row from a different post.
--   * `edited_at` is stamped by the server (`stamp_comment_edited_at`), never
--     by the client, so the "Edited" marker is real. The trigger keeps the
--     previous stamp when the body did not change and overwrites whatever the
--     client sent, so nobody can backdate or forge an edit. A client INSERT
--     cannot pre-set `edited_at` either: `enforce_one_level_reply` clears it
--     on insert.
--   * `comments_update_own` + `grant update` are the only way an author can
--     rewrite a body. `enforce_one_level_reply` additionally freezes
--     `post_id`, `user_id` and `parent_comment_id` on UPDATE, so an edit can
--     never move a comment to another post, another author or another thread.
--
-- Objects added:
--   * column public.post_comments.parent_comment_id (self FK, cascade)
--   * column public.post_comments.edited_at
--   * constraint post_comments_parent_not_self_chk
--   * index comments_post_parent_created_idx (post_id, parent_comment_id,
--     created_at)
--   * function/trigger stamp_comment_edited_at
--   * function/trigger enforce_one_level_reply
--   * policy comments_update_own + grant update to authenticated
--
-- Notes:
--   * `public.post_comments` is already in the `supabase_realtime`
--     publication (20261103000001_realtime_publication.sql), so INSERT,
--     UPDATE and DELETE reach the clients without another publication change.
--   * Replica identity stays `default`: UPDATE events carry the full new row;
--     DELETE events carry the primary key only, which is all the client needs
--     (it removes by id and cascades its own local replies).
--   * No row is deleted, no policy is loosened, and the public read surface
--     (`comments_read using (true)`) is unchanged.
--
-- Reverse (manual, only if needed):
--   drop trigger if exists post_comments_enforce_one_level_reply
--     on public.post_comments;
--   drop trigger if exists post_comments_stamp_edited_at
--     on public.post_comments;
--   drop function if exists public.enforce_one_level_reply();
--   drop function if exists public.stamp_comment_edited_at();
--   drop policy if exists comments_update_own on public.post_comments;
--   revoke update on public.post_comments from authenticated;
--   drop index if exists public.comments_post_parent_created_idx;
--   alter table public.post_comments
--     drop constraint if exists post_comments_parent_not_self_chk;
--   alter table public.post_comments drop column if exists edited_at;
--   alter table public.post_comments drop column if exists parent_comment_id;

begin;

-- ---------------------------------------------------------------------------
-- 1. Columns
-- ---------------------------------------------------------------------------

alter table public.post_comments
  add column if not exists parent_comment_id uuid
    references public.post_comments(id) on delete cascade;

alter table public.post_comments
  add column if not exists edited_at timestamptz;

comment on column public.post_comments.parent_comment_id is
  'Top-level comment this row answers. NULL = top-level comment. Only one '
  'level exists (enforce_one_level_reply); deleting the parent cascades.';

comment on column public.post_comments.edited_at is
  'Server-stamped last body edit (stamp_comment_edited_at). NULL = never '
  'edited. Clients may not set or backdate this value.';

alter table public.post_comments
  drop constraint if exists post_comments_parent_not_self_chk;
alter table public.post_comments
  add constraint post_comments_parent_not_self_chk
  check (parent_comment_id is null or parent_comment_id <> id);

-- ---------------------------------------------------------------------------
-- 2. Read path: one post's parents (and one parent's replies) in order
-- ---------------------------------------------------------------------------

create index if not exists comments_post_parent_created_idx
  on public.post_comments (post_id, parent_comment_id, created_at);

-- ---------------------------------------------------------------------------
-- 3. Server-stamped edit marker
-- ---------------------------------------------------------------------------

create or replace function public.stamp_comment_edited_at()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if new.body is distinct from old.body then
    new.edited_at := now();
  else
    -- Re-saving without a body change (or an attempt to backdate) keeps the
    -- previous honest stamp.
    new.edited_at := old.edited_at;
  end if;
  return new;
end;
$function$;

drop trigger if exists post_comments_stamp_edited_at on public.post_comments;
create trigger post_comments_stamp_edited_at
  before update on public.post_comments
  for each row execute function public.stamp_comment_edited_at();

-- ---------------------------------------------------------------------------
-- 4. One reply level, and an immutable row identity
-- ---------------------------------------------------------------------------

create or replace function public.enforce_one_level_reply()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_parent public.post_comments%rowtype;
begin
  -- An edit may only rewrite the body. Keeping post/author/parent frozen
  -- stops a comment from being moved into another thread or onto another
  -- account to dodge the delete-own policy.
  if tg_op = 'UPDATE' then
    if new.post_id is distinct from old.post_id
      or new.user_id is distinct from old.user_id
      or new.parent_comment_id is distinct from old.parent_comment_id then
      raise exception 'COMMENT_IMMUTABLE_COLUMN'
        using errcode = 'P0001',
              hint = 'Only the body of a comment can be edited.';
    end if;
  else
    -- `edited_at` is a server field. Clearing it on INSERT stops a client
    -- from creating a row that already claims to be edited (the stamp
    -- trigger itself only fires on UPDATE, per the reviewed packet).
    if tg_op = 'INSERT' then
      new.edited_at := null;
    end if;
  end if;

  if new.parent_comment_id is null then
    return new;
  end if;

  if new.id is not null and new.parent_comment_id = new.id then
    raise exception 'COMMENT_PARENT_SELF'
      using errcode = 'P0001',
            hint = 'A comment cannot answer itself.';
  end if;

  select * into v_parent
  from public.post_comments c
  where c.id = new.parent_comment_id;

  if not found then
    raise exception 'COMMENT_PARENT_MISSING'
      using errcode = 'P0001',
            hint = 'The comment you answered is no longer available.';
  end if;

  if v_parent.post_id is distinct from new.post_id then
    raise exception 'COMMENT_PARENT_WRONG_POST'
      using errcode = 'P0001',
            hint = 'A reply must belong to the same post as its parent.';
  end if;

  if v_parent.parent_comment_id is not null then
    raise exception 'COMMENT_REPLY_DEPTH'
      using errcode = 'P0001',
            hint = 'Replies go one level deep: answer the original comment.';
  end if;

  return new;
end;
$function$;

drop trigger if exists post_comments_enforce_one_level_reply
  on public.post_comments;
create trigger post_comments_enforce_one_level_reply
  before insert or update on public.post_comments
  for each row execute function public.enforce_one_level_reply();

-- ---------------------------------------------------------------------------
-- 5. Authors may edit their own comment body (never anyone else's)
-- ---------------------------------------------------------------------------

drop policy if exists comments_update_own on public.post_comments;
create policy comments_update_own on public.post_comments
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

grant update on public.post_comments to authenticated;

-- ---------------------------------------------------------------------------
-- 6. Realtime delivery for edits (publication membership is already present)
-- ---------------------------------------------------------------------------

do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'post_comments'
  ) then
    execute 'alter publication supabase_realtime add table public.post_comments';
  end if;
end $$;

commit;
