-- APPLIED 2026-12-01. Closes the hidden-post Storage gap recorded in
-- `docs/P43_BOARD_AND_SAFETY.md`: `post-media` was a PUBLIC bucket, so a reader
-- who already held an object URL could keep loading a photo after the post was
-- hidden or removed. `post_attachments_read` only closed the API metadata path,
-- never the object itself.
--
-- Applied to `psuzlyingfmstnyfvlnj` on 2026-12-01 after a full rehearsal inside
-- a rolled-back transaction. The body below is exactly what ran.
--
-- What this migration changes (a tightening, not a new feature):
--   1. `post-media` becomes a PRIVATE bucket, so the `/object/public/...` form
--      stops working for every object, including ones whose URL leaked.
--   2. Reads move to short-lived signed URLs
--      (`/storage/v1/object/sign/post-media/<path>?token=...`). Minting a
--      signature is itself an RLS-checked SELECT on `storage.objects`, so the
--      existing `anon` / `authenticated` roles keep the same reach: a visible
--      post's media can be signed, a hidden post's media cannot.
--   3. `public.post_media_visible(text)` is that check: object name ->
--      owning `post_attachments.storage_path` (or the legacy
--      `posts.image_path`) -> `posts.visibility`. Dependency-free: it reads
--      tables from migrations 20260927000001 / 20261124000001 only, so it can
--      be rolled back or re-applied on its own.
--
-- Deliberately NOT changed: the upload/delete policies stay owner-prefix only
-- (`post_media_upload_own`, `post_media_delete_own`), the bucket id and the
-- `<uid>/<uuid>.<ext>` path convention stay the same, and no object is moved or
-- deleted, so this migration is reversible without touching stored bytes.
--
-- Apply order: it must be applied AFTER the app + site that sign URLs are
-- deployed, otherwise existing clients keep requesting the dead `/object/public`
-- paths. See `docs/P43_DATABASE_GATE.md`.
--
-- Rollback: see the commented block at the end of this file.

begin;

-- ---------------------------------------------------------------------------
-- 1. Visibility check for one object name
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
  )
  or exists (
    select 1
    from public.posts p
    where p.image_path = p_name
      and (
        p.visibility = 'visible'
        or p.user_id = (select auth.uid())
      )
  );
$function$;

comment on function public.post_media_visible(text) is
  'P43: true when this storage object belongs to a visible post (or to the '
  'caller''s own post). Used by the post-media SELECT policy so signatures can '
  'only be minted while the post is readable. Never exposes contact data.';

revoke all on function public.post_media_visible(text) from public;
grant execute on function public.post_media_visible(text) to anon, authenticated;

-- The policy runs this check once per object row, so keep the lookup indexed.
create index if not exists post_attachments_storage_path_visible_idx
  on public.post_attachments (storage_path)
  where storage_path is not null;

-- ---------------------------------------------------------------------------
-- 2. Make the bucket private and gate SELECT on visibility
-- ---------------------------------------------------------------------------
update storage.buckets
set public = false
where id = 'post-media'
  and public;

drop policy if exists post_media_read on storage.objects;

create policy post_media_read on storage.objects
  for select to anon, authenticated
  using (
    bucket_id = 'post-media'
    and public.post_media_visible(name)
  );

comment on policy post_media_read on storage.objects is
  'P43: signed URLs only. A client may sign (SELECT) an object while its post is '
  'visible; hiding or removing the post stops all further signatures, and the '
  'public object form is gone because the bucket is private.';

commit;

-- ===========================================================================
-- ROLLBACK (manual, only if the owner asks to revert this file)
-- ===========================================================================
-- begin;
--
--   -- 1. Public bucket again (the pre-P43 state).
--   update storage.buckets
--   set public = true
--   where id = 'post-media';
--
--   -- 2. Restore the permissive read policy from
--   --    20260927000004_storage_policy.sql.
--   drop policy if exists post_media_read on storage.objects;
--   create policy post_media_read on storage.objects
--     for select to anon, authenticated
--     using (bucket_id = 'post-media');
--
--   -- 3. Drop the helper and its index.
--   drop index if exists public.post_attachments_storage_path_visible_idx;
--   revoke all on function public.post_media_visible(text) from anon, authenticated;
--   drop function if exists public.post_media_visible(text);
--
-- commit;
--
-- After a rollback the app and the site must go back to public URLs in the same
-- window, otherwise image tiles stay empty until the next deploy.
