-- P43 post editing + retryable media cleanup - APPLIED 2026-12-01 (2026-11-26)
--
-- Status: APPLIED to `psuzlyingfmstnyfvlnj` on 2026-12-01, after a full
-- rehearsal inside a rolled-back transaction. The body below is exactly what
-- ran. A worker must never apply a hosted migration; the coordinator does.
--
-- Additive and backward compatible. No existing row is rewritten or deleted,
-- and a client that ships today keeps working:
--   * `edited_at` is nullable and only ever written by the server trigger, so
--     an older client that never selects the column is unaffected.
--   * `position` mirrors the existing `display_order` until the reorder RPC
--     runs, so pre-P43 rows and older clients keep their current order.
--   * `post_media_cleanup` is a new owner-only table; nothing reads it except
--     the P43 app.
--
-- What this adds
--   1. `public.posts.edited_at` (timestamptz, nullable) plus two guards:
--      `posts_reset_edited_at` (BEFORE INSERT) discards any client-forged
--      value, and `posts_server_edited_at` (BEFORE UPDATE) stamps `now()`
--      only when the body or `image_path` actually changed. An unchanged
--      update keeps the previous timestamp, so a retry does not move the
--      "Edited" marker.
--   2. `public.post_attachments.position` (integer, not null, default 0) with
--      a 0..50 range check, an index for ordered reads, and an insert guard
--      that mirrors `display_order` into `position` for older clients.
--   3. `public.post_media_cleanup`: one retryable queue row per Storage
--      object of a post that is being deleted. Owner-only RLS, a
--      `(owner_id, status)` index and a unique target so a repeated delete
--      never queues the same object twice.
--   4. `public.reorder_post_attachments(uuid, uuid[])`: SECURITY DEFINER RPC
--      that checks `auth.uid()` = post author, rejects duplicates / foreign
--      ids / a partial id set, then writes `position` and `display_order`
--      from the array index.
--
-- Security posture
--   * Both functions are SECURITY DEFINER with `set search_path to ''` and
--     fully qualified names (the convention used by
--     20261125000001_p42_hardening.sql).
--   * `edited_at` cannot be forged: the insert guard resets it and the update
--     trigger ignores a client-supplied value (unchanged content restores the
--     old value).
--   * The cleanup table is owner-only for SELECT/INSERT/UPDATE/DELETE; no
--     anon access at all.
--   * The reorder RPC validates ownership and membership before writing, so
--     an attachment id from another post can never be reordered.
--
-- Reverse (manual, only if needed):
--   drop function if exists public.reorder_post_attachments(uuid, uuid[]);
--   drop table if exists public.post_media_cleanup;
--   drop trigger if exists post_attachments_position_guard
--     on public.post_attachments;
--   drop function if exists public.sync_post_attachment_position();
--   alter table public.post_attachments drop column if exists position;
--   drop trigger if exists posts_server_edited_at on public.posts;
--   drop trigger if exists posts_reset_edited_at on public.posts;
--   drop function if exists public.stamp_post_edited_at();
--   drop function if exists public.reset_post_edited_at_on_insert();
--   alter table public.posts drop column if exists edited_at;

begin;

-- ---------------------------------------------------------------------------
-- 1. Server-stamped edit marker on posts
-- ---------------------------------------------------------------------------

alter table public.posts
  add column if not exists edited_at timestamptz;

comment on column public.posts.edited_at is
  'P43: server-stamped last content edit. Null means never edited. Written '
  'only by posts_server_edited_at; clients can neither set nor forge it.';

-- A client may include edited_at in an insert payload. Discard it: a new post
-- has never been edited, and only the update trigger may write this column.
create or replace function public.reset_post_edited_at_on_insert()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  new.edited_at := null;
  return new;
end;
$function$;

drop trigger if exists posts_reset_edited_at on public.posts;
create trigger posts_reset_edited_at
  before insert on public.posts
  for each row execute function public.reset_post_edited_at_on_insert();

-- Stamp now() only when the content changed. An update with the same body and
-- image_path (e.g. a retried save or an engagement counter update) keeps the
-- previous timestamp, and a forged edited_at is overwritten with old.edited_at.
create or replace function public.stamp_post_edited_at()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if new.body is distinct from old.body
     or new.image_path is distinct from old.image_path then
    new.edited_at := now();
  else
    new.edited_at := old.edited_at;
  end if;
  return new;
end;
$function$;

comment on function public.stamp_post_edited_at() is
  'P43: stamps posts.edited_at from the server clock only when body or '
  'image_path changed; ignores any client-supplied value otherwise.';

drop trigger if exists posts_server_edited_at on public.posts;
create trigger posts_server_edited_at
  before update on public.posts
  for each row execute function public.stamp_post_edited_at();

-- ---------------------------------------------------------------------------
-- 2. Explicit attachment position
-- ---------------------------------------------------------------------------

alter table public.post_attachments
  add column if not exists position integer not null default 0;

-- Backfill from the legacy ordering column exactly once per pre-P43 row. A
-- reordered row has both columns equal (the RPC writes both), so this is a
-- no-op on later runs.
update public.post_attachments
   set position = display_order
 where position <> display_order
   and display_order between 0 and 50;

alter table public.post_attachments
  drop constraint if exists post_attachments_position_chk;
alter table public.post_attachments
  add constraint post_attachments_position_chk
  check (position >= 0 and position <= 50) not valid;
alter table public.post_attachments
  validate constraint post_attachments_position_chk;

comment on column public.post_attachments.position is
  'P43: explicit display position (0..50). reorder_post_attachments writes '
  'this and the legacy display_order together so older clients keep order.';

create index if not exists post_attachments_post_position_idx
  on public.post_attachments (post_id, position, created_at);

-- Older clients insert display_order only, leaving position at its default 0.
-- Mirror it on insert so their ordering is preserved; the new client sends
-- both equal, and the RPC keeps them equal on reorder.
create or replace function public.sync_post_attachment_position()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if tg_op = 'INSERT' and new.position = 0 and new.display_order <> 0 then
    new.position := new.display_order;
  end if;
  return new;
end;
$function$;

drop trigger if exists post_attachments_position_guard
  on public.post_attachments;
create trigger post_attachments_position_guard
  before insert on public.post_attachments
  for each row execute function public.sync_post_attachment_position();

-- ---------------------------------------------------------------------------
-- 3. Retryable Storage cleanup queue
-- ---------------------------------------------------------------------------

create table if not exists public.post_media_cleanup (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  -- Deliberately not a foreign key: the post row is deleted before the object
  -- delete completes, and the queue must outlive it.
  post_id uuid not null,
  storage_path text not null,
  bucket text not null default 'post-media',
  status text not null default 'pending' check (status in ('pending', 'done')),
  attempts integer not null default 0 check (attempts >= 0),
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint post_media_cleanup_path_chk check (
    char_length(storage_path) between 1 and 320
    and position('..' in storage_path) = 0
  ),
  constraint post_media_cleanup_bucket_chk check (
    char_length(bucket) between 1 and 64
  ),
  constraint post_media_cleanup_error_chk check (
    last_error is null or char_length(last_error) <= 500
  )
);

-- One queue row per owner/post/object: a repeated delete is idempotent.
create unique index if not exists post_media_cleanup_target_uidx
  on public.post_media_cleanup (owner_id, post_id, storage_path);

-- The retry reads one owner's pending rows on launch/refresh.
create index if not exists post_media_cleanup_owner_status_idx
  on public.post_media_cleanup (owner_id, status);

comment on table public.post_media_cleanup is
  'P43: retryable Storage object deletes for deleted board posts. The app '
  'writes a pending row BEFORE deleting the post and marks it done only after '
  'the bucket confirms the object is gone. Owner-only RLS.';

create or replace function public.touch_post_media_cleanup()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  new.updated_at := now();
  return new;
end;
$function$;

drop trigger if exists post_media_cleanup_touch on public.post_media_cleanup;
create trigger post_media_cleanup_touch
  before update on public.post_media_cleanup
  for each row execute function public.touch_post_media_cleanup();

alter table public.post_media_cleanup enable row level security;

drop policy if exists post_media_cleanup_read_own
  on public.post_media_cleanup;
create policy post_media_cleanup_read_own on public.post_media_cleanup
  for select to authenticated
  using (owner_id = (select auth.uid()));

drop policy if exists post_media_cleanup_insert_own
  on public.post_media_cleanup;
create policy post_media_cleanup_insert_own on public.post_media_cleanup
  for insert to authenticated
  with check (owner_id = (select auth.uid()));

drop policy if exists post_media_cleanup_update_own
  on public.post_media_cleanup;
create policy post_media_cleanup_update_own on public.post_media_cleanup
  for update to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));

drop policy if exists post_media_cleanup_delete_own
  on public.post_media_cleanup;
create policy post_media_cleanup_delete_own on public.post_media_cleanup
  for delete to authenticated
  using (owner_id = (select auth.uid()));

revoke all on public.post_media_cleanup from public;
revoke all on public.post_media_cleanup from anon;
grant select, insert, update, delete on public.post_media_cleanup
  to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Ownership-checked reorder RPC
-- ---------------------------------------------------------------------------

create or replace function public.reorder_post_attachments(
  p_post_id uuid,
  p_ids uuid[]
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_author uuid;
  v_requested integer;
  v_distinct integer;
  v_owned integer;
  v_total integer;
  v_index integer;
begin
  if v_uid is null then
    raise exception 'UNAUTHORIZED' using errcode = 'P0001';
  end if;

  select p.user_id into v_author
  from public.posts p
  where p.id = p_post_id;

  if v_author is null then
    raise exception 'POST_NOT_FOUND' using errcode = 'P0001';
  end if;
  if v_author <> v_uid then
    raise exception 'NOT_POST_AUTHOR' using errcode = 'P0001';
  end if;
  if p_ids is null then
    raise exception 'INVALID_ATTACHMENT_ORDER' using errcode = 'P0001';
  end if;

  select count(*)::integer, count(distinct x)::integer
    into v_requested, v_distinct
  from unnest(p_ids) as x;

  if v_requested <> v_distinct then
    raise exception 'DUPLICATE_ATTACHMENT_ID' using errcode = 'P0001';
  end if;

  select count(*)::integer into v_owned
  from public.post_attachments a
  where a.post_id = p_post_id
    and a.id = any(p_ids);

  if v_owned <> v_requested then
    raise exception 'ATTACHMENT_NOT_IN_POST' using errcode = 'P0001';
  end if;

  select count(*)::integer into v_total
  from public.post_attachments a
  where a.post_id = p_post_id;

  if v_total <> v_requested then
    raise exception 'ATTACHMENT_SET_MISMATCH' using errcode = 'P0001';
  end if;

  -- Empty array: array_length is null, the loop body never runs.
  for v_index in 1..coalesce(array_length(p_ids, 1), 0) loop
    update public.post_attachments a
       set position = v_index - 1,
           display_order = v_index - 1
     where a.id = p_ids[v_index]
       and a.post_id = p_post_id;
  end loop;
end;
$function$;

comment on function public.reorder_post_attachments(uuid, uuid[]) is
  'P43: reorders one post''s attachments. Requires auth.uid() = post author '
  'and that the id array is exactly that post''s attachment set.';

revoke all on function public.reorder_post_attachments(uuid, uuid[])
  from public;
revoke all on function public.reorder_post_attachments(uuid, uuid[])
  from anon;
grant execute on function public.reorder_post_attachments(uuid, uuid[])
  to authenticated;

commit;
