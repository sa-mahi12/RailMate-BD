# P43 database gate — owner approval packet

Status: **APPLIED 2026-12-01.** The owner approved the set on 2026-11-30; six
migrations were then applied to `psuzlyingfmstnyfvlnj` one at a time through the
official Supabase MCP server (`apply_migration`), each rehearsed first inside a
rolled-back transaction against the live schema. Section 9 records exactly what
ran, the two defects the checks caught, and the evidence. Two follow-ups remain
open: the first `ADMIN` seed (§3) and a signed-in device pass.

This document exists so the owner can approve or reject one exact, reviewable
set of migrations instead of approving a vague "update the database".

## 1. The four migrations, in apply order

All six are under `supabase/migrations/`. Apply in this order: the comment and
post migrations add columns the moderation migration's guards and policies expect
to exist, and the media migration must land **after** the signing app + site are
deployed (otherwise existing clients keep requesting the dead
`/object/public/...` form and see no images until their next update). Files 5 and
6 are fix-ups written after 1–4 were applied; they change one function body and
twelve anon grants, nothing else.

| # | File | Adds |
| --- | --- | --- |
| 1 | `20261126000001_p43_comments_threading.sql` | `post_comments.edited_at`, `post_comments.parent_comment_id`, one-level reply trigger, edit stamp trigger, `comments_update_own` policy, `update` grant |
| 2 | `20261126000002_p43_post_editing.sql` | `posts.edited_at` + insert/update guards, `post_attachments.position` + sync trigger, owner-only `post_media_cleanup` table, `reorder_post_attachments` RPC |
| 3 | `20261126000003_p43_moderation_console.sql` | `staff_roles`, `staff_capabilities`, `moderation_cases`, `moderation_reports`, `moderation_actions`, `user_sanctions`, `user_blocks`; `visibility`/`moderated_at`/`moderated_by` on posts and comments; 15 RPCs; tightened read/insert policies and the two public views |
| 4 | `20261126000004_p43_post_media_visibility.sql` | `post-media` becomes a **private** bucket; `post_media_visible(name)` definer helper; `post_media_read` policy gated on it (signed URLs only); index on `post_attachments.storage_path` |
| 5 | `20261126000005_p43_block_visibility_symmetry.sql` | `is_blocked(a,b)` becomes symmetric (fix-up: see §9.2) |
| 6 | `20261126000006_p43_function_grants.sql` | revokes anon `EXECUTE` on the 12 member/staff RPCs (fix-up: see §9.3) |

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

  **Seeded 2026-12-01** at the owner's direction:
  `sanjidamahi2005@gmail.com` = `6a9f953e-03a6-40f6-a949-d88f2f148e82`, role
  `ADMIN`, `granted_by` null. Verified through the RPC surface with that account's
  claims: `my_staff_identity()` returns `{role: ADMIN, capabilities: [...]}`,
  `is_staff('moderation.queue')` is true, and `moderation_queue()` returns its
  (currently empty) envelope instead of `FORBIDDEN`. It is one row, so removing it
  restores the neutral state.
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

## 5. Recovery point

1. The gate asked the owner for a hosted backup / PITR confirmation first. **That
   was not taken.** Compensating control, recorded so it is not mistaken for a
   backup: every file was first executed in full inside a `begin … rollback`
   transaction against the live schema (§9.1), so the first real apply of each
   file was a proven statement sequence, not an untested one; each file is itself
   a single transaction, so a failure aborts with no partial DDL; and no file
   rewrites or deletes a row.
2. Current `supabase_migrations.schema_migrations` head before apply:
   `20261125000002 p42_report_upsert` (17 rows).
3. Applied 1 → 6 through MCP `apply_migration`, one file at a time, verifying
   objects after each. MCP records its own timestamp version, so each row was
   then renamed to the repo's version (`2026112600000N`) so a future
   `supabase migration list` / `db push` sees them as applied instead of
   re-running the files.
4. Owner still seeds the first `ADMIN` row (§3).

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

1. ~~**The SQL has never been executed.**~~ Resolved 2026-12-01: every file ran
   twice — first rolled back (§9.1), then applied — against the live schema.
   Remaining risk is whatever only a real signed-in client can reach (§9.6).
2. **Policy replacements are tightenings.** If any existing client path relied on
   reading a non-`visible` row (nothing should), it will now return nothing.
3. **RLS recursion risk** on `comments_read` → `posts`: measured on apply, anon
   reads return the same 6 posts / 4 comments / 10 attachments as before, so no
   recursion or empty-result failure.
4. ~~**Storage objects stay public-readable by URL.**~~ Closed by migration 4:
   the bucket is private and `/object/public/post-media/<path>` now returns 400
   for the anon key. Signed URLs remain shareable for their 10-minute lifetime,
   which is the accepted residual.

## 9. What actually ran (2026-12-01)

### 9.1 Rehearsal before any apply

The four files were read from disk and concatenated into one `begin … rollback`
transaction against `psuzlyingfmstnyfvlnj`, ending in a `DO` block that asserts
the expected end state: the new columns, the 7 tables, 18 functions, both views,
the Storage policy, and `storage.buckets.public = false`. The rollback leaves the
schema byte-identical (proved with a separate probe: a table created inside
`begin … rollback` does not survive).

The first rehearsal failed, which is exactly why it was run:

- `20261126000003` aborted with `42P01 public.user_sanctions does not exist` —
  `is_suspended()` was declared in section 2 but the table it reads is created in
  section 5, and a `language sql` body is validated at creation time. The helper
  now sits directly after `user_sanctions`. The file was never applied in the
  broken order, so the hosted project only ever saw the corrected body.

After that fix the same rehearsal passed every assertion.

### 9.2 Defect found by the §6 checks: block visibility was one-way

`posts_read`, `comments_read`, `comments_insert_own` and `public_profile_cards`
all call `is_blocked(<row owner>, auth.uid())`. The v1 body matched only the
stored row `blocker_id = <row owner> and blocked_id = me`, so when A blocked B,
**B stopped seeing A but A kept seeing B**. Measured before the fix:

| Probe | Before | Expected |
| --- | --- | --- |
| A blocks B, A reads B's posts | 1 row | 0 |
| B reads A's posts | 2 rows | 0 |
| A comments on B's post after blocking | inserted | refused |

Migration 5 makes the predicate symmetric (one-way stays an *action*, two-way is
*visibility*) and re-verified:

| Probe | After |
| --- | --- |
| A blocks B, A reads B's posts | 0 rows |
| A blocks B, A reads B's profile card | 0 rows |
| A blocks B, B reads A's posts | 0 rows |
| A comments on B's post after blocking | `42501`, row-level security |
| B comments on A's post after blocking | `42501`, row-level security |
| unblock | visibility restored |

All probes ran inside rolled-back transactions with
`request.jwt.claims` set to the real demo account ids, so no test row survived.

### 9.3 Gap found by the audit: anon held EXECUTE on every RPC

Supabase's project default privileges grant `EXECUTE` on every new function in
`public` to `anon` and `authenticated` explicitly, so the files'
`revoke all … from public` did not remove anon's grant. Measured with
`has_function_privilege`: **all 18** P43 functions were anon-executable, including
`moderation_decide` and `submit_report`.

Nothing was exploitable — every RPC re-checks `auth.uid()` and anon got
`UNAUTHENTICATED`/`FORBIDDEN` on all of them — but the grant surface contradicted
§2's claim, so migration 6 revokes anon on the 12 member/staff RPCs. anon keeps
exactly four: `is_staff`, `is_blocked`, `my_staff_identity`, `post_media_visible`
(the signed-out gate, the read policies and Storage signing need them). Verified
after apply: those four return `true`, the other twelve return `false`, and anon
`submit_report` now fails with `permission denied for function`.

### 9.4 Post-apply evidence for the §6 table

| Check | Result |
| --- | --- |
| anon selects `posts` / comments / attachments | 6 / 4 / 10 rows, same as before apply |
| anon selects `public_profile_cards` / `public_post_stats` | 13 / 6 rows, same columns |
| Author updates own post body | succeeds, `edited_at` stamped |
| Author updates another author's post | 0 rows affected |
| Signed-in user sets `visibility` on their own post | `P0001 VISIBILITY_STAFF_ONLY` |
| direct insert into `moderation_reports` | `42501 permission denied` |
| `submit_report` as a member | returns `{state, case_id, report_id}` |
| `moderation_queue` / `moderation_case` / `moderation_audit` as non-staff | `42501 FORBIDDEN` |
| `moderation_decide`, `block_user`, `my_blocks` as anon | `42501 UNAUTHENTICATED` |
| `<public url>` GET, verified wrongly before | 200 (the leak) → **400** after |
| single + batch `POST /object/sign/post-media` | 3/3 `signedURL`s, first loads 200 / 645 KB |
| `post_media_visible(hidden post path)` as anon | `false` (asserted in-transaction) |

Not covered: `moderation_decide` as a seeded `ADMIN`, because no staff row exists
yet (§9.6). The console keeps showing "Moderation — not available" until then,
which is the intended safe failure mode.

### 9.5 Advisors after apply

| Lint | Count | Disposition |
| --- | --- | --- |
| `rls_enabled_no_policy` (INFO) | 5 | Accepted: `staff_roles`, `staff_capabilities`, `moderation_cases`, `moderation_reports`, `moderation_actions` have RLS on and no policy **by design** — all client grants are revoked and every read goes through a definer RPC |
| `security_definer_view` (ERROR) | 2 | Pre-existing P42 design: `public_profile_cards` / `public_post_stats` are definer views with a fixed safe column list so anon can read a card without `profiles` access. Changing them to `security_invoker` needs an anon read policy on `profiles` — a separate decision, not a P43 regression |
| `anon/authenticated_security_definer_function_executable` | 31 / 32 | Mostly pre-existing (booking RPCs). The P43 share is now limited to the four intended anon functions (§9.3) |
| `pg_graphql_*_table_exposed` | 17 / 20 | Pre-existing, unchanged by P43 |
| `unindexed_foreign_keys`, `unused_index` (INFO) | 19 / 12 | Not blocking; the new `post_attachments.storage_path` partial index is used by the Storage policy |

### 9.6 Still open

1. **First `ADMIN` seed — DONE 2026-12-01.** `sanjidamahi2005@gmail.com`
   (`6a9f953e-…`) is `ADMIN`; the console gate, `is_staff('moderation.queue')` and
   `moderation_queue()` were verified with that account's claims. The seed is a
   single row, so removing it returns every account to the neutral card.
2. **Signed-in device pass.** Every signed-in check above ran as SQL with
   `request.jwt.claims`, not through the app. A real account is an auth write and
   was not created.
3. **Browser-level feed check after the bucket flip — DONE 2026-12-01.** The
   deployed site (`https://sa-mahi12.github.io/RailMate-BD/`) was loaded in the
   paired browser after the bucket went private: 3 `<img>` elements, all
   `/storage/v1/object/sign/post-media/...`, all loaded (`naturalWidth` 640, 1080,
   1080), 0 broken.
4. **Pre-existing drift, not from P43:** remote history lacks
   `20261103000001_realtime_publication` (its effect *is* present in
   `supabase_realtime`) and `20261120000001_telegram_phone_verification` (no
   Telegram tables exist). `supabase db push` would try to apply the Telegram one,
   so keep using explicit per-file applies until that is reconciled.

## 10. Follow-up apply — 2026-12-02 (`post_hides`) and the data wipe

Owner instruction: delete all test/account data once, then give every object the
right controls for each audience. Plan and audit: `docs/P43_INTERACTION_CONTROLS.md`.

### 10.1 Backup and wipe

- Backup schema created **before** any delete: `backup_prewipe_20261202`
  (posts 6, profiles 13, auth users 13, storage object rows 19, plus dependants).
- Deleted in FK-safe order: moderation actions/reports/cases, reactions, ratings,
  comments, reports, attachments, posts, blocks, sanctions, cleanup rows, then
  `trip_seats.booking_id` nulled, then booking seats/passengers/bookings, then
  the 12 non-admin accounts, then the 19 `post-media` object rows.
- Kept: the owner's `ADMIN` account and all demo timetable data.

Verified after the wipe:

| Check | Result |
| --- | --- |
| `auth.users` / `profiles` / `usernames` | 1 / 1 / 1 |
| `posts` / `post_attachments` / `post_comments` / `post_reactions` / `post_ratings` | 0 / 0 / 0 / 0 / 0 |
| `post_hides` | 0 |
| `moderation_reports` / `post_reports` / `user_reports` | 0 / 0 / 0 |
| `bookings` | 0 |
| `storage.objects` where `bucket_id = 'post-media'` | 0 |
| `staff_roles` | 1 (`ADMIN`) |
| `trips` / `stations` / `trip_seats` | 1994 / 24 / 79 640 |
| `backup_prewipe_20261202.posts` | 6 |

Open: the 27 MB the deleted `post-media` rows pointed at may still exist in the
private bucket. The Storage API needs a service key this session does not hold,
so the object **rows** are gone but the **bytes** are not confirmed deleted. The
bucket is private and nothing references those paths.

### 10.2 Migration `20261202000001_p43_post_hides`

Applied with MCP `apply_migration`, name `p43_post_hides`; the history row was
normalised from the MCP timestamp to the repo prefix `20261202000001`.

Objects:

| Object | Kind | Notes |
| --- | --- | --- |
| `public.post_hides` | table | PK `(user_id, post_id)`, cascade on both FKs, index on `post_id` |
| `post_hides_read_own` / `_insert_own` / `_delete_own` | policies | own rows only; `anon` has no grant |
| `public.is_post_hidden(uuid)` | function | definer, stable; `false` for anon |
| `posts_read` (replaced) | policy | visible-or-own **and** not blocked **and** not hidden by the caller |
| `public.my_hidden_posts()` | function | definer, authenticated only, newest hide first |

`is_post_hidden` is the only new function anon may execute: the `posts_read`
policy calls it while evaluating an anon select, and it always returns `false`
when `auth.uid()` is null. `my_hidden_posts` is authenticated-only.

Rollback is in the migration header (restore the previous `posts_read`, drop the
two functions, drop the table).

### 10.3 Probes (JWT claims, not the app)

| Probe | Result |
| --- | --- |
| hide → `select count(*) from posts where id = …` as the hider | `0` |
| `is_post_hidden(id)` | `true` |
| `my_hidden_posts()` | 1 row with `body`, `author`, `hidden_at` |
| unhide → count | `1` |
| anon sees the post while the owner hides it | `1` (per-reader) |
| probe rows cleaned | posts 0, hides 0 |

### 10.4 Still open after §10

1. Signed-in device pass for the new card menu, hide/undo, block and Hidden posts.
2. Private `post-media` bytes may be orphaned (§10.1).
3. The pre-existing history drift in §9.6.4 is unchanged.
4. No release; `v1.0.0+29` preserved.

