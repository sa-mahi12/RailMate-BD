# P43 database gate — owner approval packet

Status: **DRAFT / NOT APPLIED.** Owner approved the set on 2026-11-30; the apply
is waiting on a working credential (`SUPABASE_ACCESS_TOKEN` + DB password, or the
Management API token used for the P42 apply). Nothing in this packet has been run
against the hosted project, a staging project or a local database. No DDL, DML,
Storage, auth, policy, Realtime, Edge Function or secret change has been made.

This document exists so the owner can approve or reject one exact, reviewable
set of migrations instead of approving a vague "update the database".

## 1. The four migrations, in apply order

All four are drafts under `supabase/migrations/`. Apply in this order: the
comment and post migrations add columns the moderation migration's guards and
policies expect to exist, and the media migration must land **after** the signing
app + site are deployed (otherwise existing clients keep requesting the dead
`/object/public/...` form and see no images until their next update).

| # | File | Adds |
| --- | --- | --- |
| 1 | `20261126000001_p43_comments_threading.sql` | `post_comments.edited_at`, `post_comments.parent_comment_id`, one-level reply trigger, edit stamp trigger, `comments_update_own` policy, `update` grant |
| 2 | `20261126000002_p43_post_editing.sql` | `posts.edited_at` + insert/update guards, `post_attachments.position` + sync trigger, owner-only `post_media_cleanup` table, `reorder_post_attachments` RPC |
| 3 | `20261126000003_p43_moderation_console.sql` | `staff_roles`, `staff_capabilities`, `moderation_cases`, `moderation_reports`, `moderation_actions`, `user_sanctions`, `user_blocks`; `visibility`/`moderated_at`/`moderated_by` on posts and comments; 15 RPCs; tightened read/insert policies and the two public views |
| 4 | `20261126000004_p43_post_media_visibility.sql` | `post-media` becomes a **private** bucket; `post_media_visible(name)` definer helper; `post_media_read` policy gated on it (signed URLs only); index on `post_attachments.storage_path` |

Every migration file carries its own manual rollback block, commented out at the
bottom of the file. The rollback restores the pre-P43 shape exactly, including
the P42 policies (`using (true)` for reads), the P42 views and the public
`post-media` bucket flag.

## 2. New database objects

### Tables (8 new)

| Table | Access | Notes |
| --- | --- | --- |
| `post_media_cleanup` | owner-only RLS (select/insert/update/delete own) | Queue written **before** a post row is deleted so a failed Storage delete is retried, not forgotten |
| `staff_roles` | no client access (revoked) | `(user_id, role)`; roles `ADMIN`, `MODERATOR`, `REVIEWER`; last-admin removal blocked by trigger |
| `staff_capabilities` | no client access (revoked) | Role → capability rows; seeded with `on conflict do nothing` |
| `moderation_cases` | RPC only (RLS on, revoked) | One case per report |
| `moderation_reports` | RPC only | Reporter identity is not returned by any RPC except a receipt for the reporter's own report |
| `moderation_actions` | RPC only, append-only | `revoke update, delete` **and** a `BEFORE UPDATE OR DELETE` trigger raising `MODERATION_AUDIT_IMMUTABLE` |
| `user_sanctions` | select-own only | `warning` or `suspension`; a suspension must expire within 30 days — **no permanent ban exists** |
| `user_blocks` | select/insert/delete own | One-way: A blocking B never tells B, and hides each from the other in reads |

### Columns (additive, all nullable or defaulted)

- `public.posts`: `edited_at timestamptz`, `visibility text not null default
  'visible'`, `moderated_at timestamptz`, `moderated_by uuid`.
- `public.post_comments`: `edited_at timestamptz`, `parent_comment_id uuid`,
  `visibility text not null default 'visible'`, `moderated_at`,
  `moderated_by`.
- `public.post_attachments`: `position integer not null default 0`.

`visibility` defaults to `'visible'`, so **every existing row stays visible**;
`position` defaults to `0` and is then mirrored from `display_order` by the
guard, so **existing attachment order is unchanged**.

### Functions (20)

Guard/helper: `reset_post_edited_at_on_insert`, `stamp_post_edited_at`,
`sync_post_attachment_position`, `touch_post_media_cleanup`,
`enforce_one_level_reply`, `stamp_comment_edited_at`,
`staff_roles_last_admin_guard`, `moderation_actions_append_only`,
`guard_content_visibility`, `reset_content_moderation_on_insert`, `is_suspended`,
`is_blocked`.

New content is forced to `visibility = 'visible'` and `moderated_at`/`moderated_by`
null on insert, so a member cannot pre-hide their own row or forge a staff
attribution; later changes to those three columns are staff-only
(`VISIBILITY_STAFF_ONLY`).

RPC surface: `reorder_post_attachments`, `staff_role`, `is_staff`,
`submit_report`, `my_staff_identity`, `moderation_queue`, `moderation_case`,
`moderation_decide`, `moderation_audit`, `my_report_receipts`, `block_user`,
`unblock_user`, `my_blocks`.

Every `SECURITY DEFINER` function sets `search_path to ''` and schema-qualifies
its references. Execute is revoked from `public` and granted only to the role
that needs it: `anon` gets `is_staff`, `is_blocked` and `my_staff_identity`
(so a signed-out reader's gate is neutral rather than erroring); everything else
is `authenticated` only.

### Policies

Replaced (tightened, same names): `posts_read`, `comments_read`,
`attachments_read`, `posts_insert_own`, `comments_insert_own`. New:
`user_blocks_read_own` / `_insert_own` / `_delete_own`, `sanctions_read_own`,
`comments_update_own`, the four `post_media_cleanup_*` policies.

Two behaviour changes the owner should expect, both intended:

1. A post/comment whose `visibility` is not `'visible'` is readable only by its
   author. This is what makes moderation real; it also means a hidden post
   disappears from the public site (the site already queries with RLS).
2. Reads and inserts consult `is_blocked`, so a blocked pair does not see each
   other's posts/comments and cannot comment on each other's posts.

### Migration 4 objects (Storage)

| Object | Kind | Notes |
| --- | --- | --- |
| `public.post_media_visible(p_name text)` | function, `security definer`, `search_path ''`, stable | Object name -> `post_attachments.storage_path` (or legacy `posts.image_path`) -> `posts.visibility = 'visible' or owner`. Grants: `execute` to `anon`, `authenticated`; revoked from `public` |
| `post_attachments_storage_path_visible_idx` | partial index | Keeps the per-object policy check cheap |
| `post_media_read` (on `storage.objects`) | policy, replaced | `bucket_id = 'post-media' and public.post_media_visible(name)`; replaces the blanket `bucket_id` check |
| `storage.buckets.public` for `post-media` | data flag | Set to `false`; the upload (`post_media_upload_own`) and delete (`post_media_delete_own`) policies are **not** touched |

### Views

`public_profile_cards` and `public_post_stats` are recreated with the **same
column list**, adding only a `WHERE` clause that hides blocked pairs. Column set
is unchanged so the published site keeps working.

## 3. Data impact

- **No row is rewritten or deleted** by any of the four migrations.
- Migration 4 flips one bucket flag (`storage.buckets.public = false` for
  `post-media`). No object is moved, renamed or deleted, so nothing becomes
  unrecoverable: the rollback flips the flag back and stored bytes are intact.
- Existing rows get `visibility = 'visible'` and `position = 0` from defaults,
  then `position` mirrors `display_order`.
- The tables `staff_roles` and `staff_capabilities` are empty after apply. This
  release has **no role-management RPC or UI** by design — the owner seeds the
  first admin once, using the commented bootstrap at the top of migration 3:

  ```sql
  insert into public.staff_roles (user_id, role, granted_by)
  values ('<owner auth uid>', 'ADMIN', null)
  on conflict (user_id) do update set role = excluded.role;
  ```

  Without that single row, **every** account (including the owner) sees the
  neutral "Moderation — not available" card. That is the safe failure mode.
- Reports filed before P43 live in the P42 tables and are **not** backfilled into
  the unified queue. The UI says so; the backfill stays commented in migration 3.
  Backfilling is a separate, optional decision.

## 4. Rollback / forward repair

Each file has a tested-by-review rollback block. Rolling back all three in
reverse order (3 → 2 → 1) returns the schema to the P42 shape and restores the
P42 policies and views byte-for-byte. Data-loss notes:

- Rollback drops the new tables, so queued cleanup rows, staff roles, cases,
  actions, sanctions and blocks are lost. Take a dump first.
- Rollback drops `visibility`, so moderation state (which rows were hidden) is
  lost.
- Rolling back only migration 3 while keeping 1–2 is supported: editing and
  cleanup keep working, the console and blocks stop.

Forward repair is preferred over rollback if a policy is wrong: each policy is
`drop policy if exists` + `create policy`, so re-running the file's policy
section is idempotent.

## 5. Recovery point (required before apply)

1. Owner triggers a hosted backup / PITR confirmation for
   `psuzlyingfmstnyfvlnj` and records the timestamp.
2. Owner records the current `supabase_migrations.schema_migrations` version list.
3. Apply 1 → 2 → 3 through the management API, one file at a time, checking each
   returns HTTP 201 and appears in `schema_migrations`.
4. Owner seeds the first `ADMIN` row (§3).

## 6. Post-apply checks (run before any release)

| Check | Expected |
| --- | --- |
| `anon` selects `posts` | Only `visibility = 'visible'` rows, all P42 columns present |
| `anon` selects `public_profile_cards` | Same columns as before; blocked pairs hidden |
| Signed-in author updates own post body | Succeeds; `edited_at` moves once; a second identical update does not move it |
| Author updates another author's post | Rejected |
| Signed-in user inserts `moderation_reports` directly | Rejected (no grant, RLS on) |
| `submit_report` as a normal user | Succeeds; case + report rows appear; reporter receives a receipt |
| `moderation_queue` as a non-staff user | Rejected (capability check) |
| `moderation_queue` as seeded `ADMIN` | Returns the case |
| `moderation_decide` hide then unhide | Post leaves and returns to the public site; two audit rows; no update/delete path on `moderation_actions` |
| Delete a staff auth user with audit history | Refused (`ON DELETE RESTRICT`) — intended |
| `block_user` then read the blocked author's posts | Blocked author's rows hidden in both directions |
| Existing P42 posts/comments still render | Visible, unchanged ordering |
| `anon` GET `/storage/v1/object/public/post-media/<path>` | Refused (bucket private) |
| `anon` POST `/storage/v1/object/sign/post-media` with a visible post's path | Returns `signedURL`; the object loads with it |
| Same sign call with a hidden post's path | That path is absent/failed; nothing loads |
| App feed + site feed images | Load through signed URLs; `edited_at` still renders the "Edited" marker |

## 7. What is NOT in this gate

- No Edge Function deploy, no secret change, no auth provider change, no
  Realtime publication change. The only Storage change is file 4's bucket flag
  plus its SELECT policy - no object is moved or deleted.
- No data backfill and no role-management API.
- No release. `v1.0.0+29` is preserved; a new build requires its own approval
  and the Android release runbook.

## 8. Open risks the owner should weigh

1. **The SQL has never been executed.** No hosted or local Postgres was
   permitted, so the four drafts are reviewed text, not a proven run. Expect a
   staging pass; the rollback blocks make a failed apply recoverable.
2. **Policy replacements are tightenings.** If any existing client path relied on
   reading a non-`visible` row (nothing should), it will now return nothing.
3. **RLS recursion risk** on `comments_read` → `posts` is mitigated by
   schema-qualified subqueries and `posts_read` not referencing comments; still
   the first thing to verify on apply.
4. **Storage objects stay public-readable by URL.** Hiding a post removes it from
   API reads, not from anyone who already has the object URL. The bucket policy
   is unchanged in P43; closing that needs a separate Storage decision.
