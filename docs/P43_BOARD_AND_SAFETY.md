# P43 board, comments and moderation — what shipped

Companion to `docs/P43_PLAN.md` (scope + timetable) and
`docs/P43_DATABASE_GATE.md` (the migration packet awaiting owner approval).

Everything below is covered by **widget/unit tests with injected fakes**. The
signed-in surfaces (board, editor, My posts, moderation console, block/unblock,
hidden posts) were **not** exercised on device; a real session on the emulator is
still outstanding. The migrations are **applied** (`docs/P43_DATABASE_GATE.md`
§9–§10), and the hosted probes in §9/§10 are SQL with JWT claims, not app runs.
Claims are limited to what the tests and probes actually exercise.

## 1. Posts

| Capability | Behaviour | Evidence |
| --- | --- | --- |
| Edit own post | Reuses the composer pre-filled with body and attachments; the header reads "Edit post" / "Save changes" | `test/board/post_edit_test.dart` |
| Edited marker | `Edited` shown beside the timestamp once the server has stamped `edited_at` | `post_edit_test.dart`, `post_card` |
| Edit own attachments | Add/remove/reorder inside the editor; removing a published attachment asks for confirmation | `post_edit_test.dart` |
| Delete own post | Queue a cleanup row → delete the post row → delete its objects/attachment rows | `test/board/post_delete_cleanup_test.dart` |
| Retryable media cleanup | A failed Storage delete stays `pending` and is retried on next launch and from My posts; the UI says "Media cleanup pending…" until it is confirmed | `post_delete_cleanup_test.dart`, `test/board/my_posts_test.dart` |
| My posts | List own posts, open, edit, copy link, delete, see the pending banner | `my_posts_test.dart` |

Honesty rules encoded in the code:

- `edited_at` is **never** sent by the client; a server trigger stamps it only
  when `body` or `image_path` changed. An attachment-only edit does not move it.
- The delete order is queue-row-first, so a failed cleanup enqueue never deletes
  a post. If the post delete fails, the post and its media stay.
- Nothing is claimed deleted until both the Storage call and the row update
  succeed.

## 2. Comments

| Capability | Behaviour | Evidence |
| --- | --- | --- |
| Author names | Comments carry only `user_id`; the repository attaches the same `public_profile_cards` row the post cards use, so a comment reads the author's display name/handle (or `@username`, else `Traveller`) | `comment_thread_p43_test.dart` (‘author cards’ group) |
| Replies | One level only; a reply renders indented with "replying to …" | `test/board/comment_thread_p43_test.dart` |
| Reply-to-reply | Refused in the UI and by a database trigger | `comment_thread_p43_test.dart`, migration 1 |
| Edit own comment | Inline editor, `Edited` marker from the server timestamp | `comment_thread_p43_test.dart` |
| Delete own comment | Confirmation states how many replies go with it; realtime removal | `comment_thread_p43_test.dart`, `comment_section_realtime_test.dart` |
| Report a comment | Same sheet as posts/profiles, filed into the unified queue | `test/moderation/moderation_report_dialog_test.dart` |
| Pagination | Parents paged (50 per page) with replies attached; "Load more" stops at the end | `comment_thread_p43_test.dart` |

A reply is rejected by the trigger when the parent is missing, belongs to a
different post, or is itself a reply — the client check is not the authority.

## 3. Moderation and safety

| Surface | Behaviour | Evidence |
| --- | --- | --- |
| Staff gate | Neutral "not available" card for everyone without a capability; nothing about the queue leaks | `test/moderation/moderation_gate_test.dart` |
| Queue | RPC-only list, filterable by target type, state and reason, keyset paged | `moderation_queue_test.dart` |
| Case | One case with its reports, target snapshot (body truncated), history | `moderation_case_test.dart` |
| Decisions | `dismiss`, `hide`, `restore`, `remove`, `warn`, `suspend` — each re-checks a capability on the server | `moderation_case_test.dart`, migration 3 |
| Audit | Append-only; `revoke update, delete` **and** a trigger that raises `MODERATION_AUDIT_IMMUTABLE` | `moderation_audit_test.dart`, migration 3 |
| Blocks | One-way block/unblock; hides each party from the other in reads; the blocked party is never told | `moderation_blocks_test.dart` |
| My reports | Reporter sees their own receipts and status, never other reporters | `moderation_receipts_test.dart` |
| Report sheet | Post, comment and profile targets; the queue notice says pre-P43 reports are not in the receipt list yet | `moderation_report_dialog_test.dart` |

Deliberate limits:

- **No permanent ban.** A suspension must expire within 30 days; the console
  issues 7 days.
- **No role-management UI.** The first `ADMIN` row is seeded once by the owner
  (see the gate doc). Without it every account, including the owner, sees the
  neutral gate.
- **No silent hiding.** A report alone changes nothing; only a staff decision
  with `content_hide`/`content_remove` moves `visibility`.
- **No person-level score.** Reporting and moderation never produce a public
  reputation, star rating or ranking.
- Historic P42 reports are not backfilled into the unified queue. The backfill is
  a commented, inert block in migration 3 and the UI states the gap.

## 4. Storage URLs: closed by migration 4 (signed URLs)

The P42 gap was that hiding a post removed it from API and view reads but not
from the bucket: one `post-media` object URL kept working forever. P43 closes
that with `supabase/migrations/20261126000004_p43_post_media_visibility.sql`:

| Before | After |
| --- | --- |
| `post-media` public bucket, `/object/public/post-media/<path>` | private bucket; that form returns 404/400 for every object |
| Anyone with the URL loads the photo, forever | Display URL is a signature from `/object/sign/post-media`, requested with `expiresIn: 600` |
| Hide/remove only closed the API rows | Minting a signature is an RLS read of `storage.objects`, gated on `public.post_media_visible(name)`, so a hidden or removed post's media can no longer be signed |

How the clients use it:

- **App** (`lib/features/board/media/signed_media_urls.dart`): the feed, permalink
  and profile loads sign a whole page in one `createSignedUrlsResult` call,
  before the cards are built; `boardImageUrl`/`boardAttachmentUrl` then answer
  from that cache. Widgets that run ahead of the batch render no image, never a
  dead public link. Signatures are reused for 9 minutes and re-signed after
  that.
- **Site** (`site/assets/app.js` + `util.js`): `loadMediaUrls` batches the same
  call for the feed, permalink and profile pages; unresolved paths fall back to
  "Photo unavailable"/"File unavailable" text instead of a broken tile.
- **Uploads and deletes** are untouched: paths stay `<uid>/<uuid>.<ext>` and the
  owner-prefix policies (`post_media_upload_own`, `post_media_delete_own`) are
  not modified.
- **Deploy stamping**: Pages caches `assets/*` for ten minutes, so
  `site/scripts/write-config.mjs` stamps `?v=<sha>` into the HTML **and** into
  `app.js`'s `./util.js` import. Without that second stamp a fresh `app.js` could
  still run a cached `util.js`, which is exactly what happened while the media
  fix was being deployed.

Honest residual limit: a signature that was already handed out stays valid for
its own lifetime, so a reader who holds a signed URL from the last 10 minutes can
still fetch that object until it expires. That is bounded and short, unlike the
pre-P43 forever-URL; it is a property of signed URLs, not an open hole.

Migration 4 was applied on 2026-12-01, after the signing clients shipped, together
with migrations 1–3 plus two fix-ups written during the apply. `post-media` is
now private: the `/object/public/post-media/<path>` form returns 400 for the anon
key and a signed URL for a visible post loads. The whole set is recorded in the
owner gate packet (`docs/P43_DATABASE_GATE.md`, especially §9).

## 5. What is still open

| Item | State |
| --- | --- |
| Apply migrations 1–6 to hosted Supabase | **DONE 2026-12-01** (`docs/P43_DATABASE_GATE.md` §9) |
| Seed the first `ADMIN` row | **DONE 2026-12-01**: `sanjidamahi2005@gmail.com` (`6a9f953e-…`); the console gate and `moderation_queue()` were verified with that account's claims |
| Device/emulator run of edit, My posts, console, block/unblock | not done: launch-only evidence (onboarding + sign-in gate); reaching these needs a hosted test account, i.e. an auth write |
| Public site "Edited" marker | DONE (`2fac961`) - a card shows "&middot; Edited" only when the row carries `edited_at` |
| UI polish pass with before/after captures | pending |
| New Android release | not started; `v1.0.0+29` preserved |

## 6. Verification actually run

| Command | Result |
| --- | --- |
| `dart analyze lib` | no issues |
| `dart format lib test` | 274 files, 0 changed |
| `flutter test` (whole suite) | **867 tests pass** |
| `flutter build apk --debug` | builds with `--dart-define` URL + anon key only |
| Emulator launch (API 36) | installs, starts, onboarding + sign-in gate render; no crash |
| GitHub "Flutter CI - main only" | green on `2fac961`, `aa7ca6c`, `5312787`, `66f1644`, `a0c7511`, `3709933`, `294b3eb`, `da0ed04` |
| Pages deploy | success on the same SHAs |
| Hosted rehearsal (`begin … rollback`, 2026-12-01) | all four files pass after one ordering defect was found and fixed (`is_suspended` before its table) |
| Hosted apply via MCP `apply_migration` | 6 files, objects verified after each; history `20261126000001`–`20261126000006` |
| anon RLS regression after apply | 6 posts / 4 comments / 10 attachments / 13 cards / 6 stats, unchanged |
| Storage after the bucket flip | `/object/public/...` 400, single + batch `/object/sign/...` 200, signed object 645 019 bytes |
| Block symmetry probes | both directions hidden, cross-comment `42501`; migration 5 |
| anon EXECUTE audit | 12 RPCs revoked, the 4 intended retained; migration 6 |
| Live feed (deployed site) | 6 cards; every `img` points at `/storage/v1/object/sign/post-media/...`, none at `/object/public/...`; the first above-the-fold image loads (`naturalWidth > 0`) |
| Live permalinks | all three image-bearing cards open with a signed, loaded image |
| Anon signing, 9 object paths | `POST /storage/v1/object/sign/post-media` returns 9 rows with the public anon key |
| Signed vs public form (pre-migration) | `/storage/v1/object/sign/...` loads; `/object/public/...` **also still loads** - the leak is real and only migration 4 closes it |

Test files added in this phase: `test/board/post_edit_test.dart`,
`post_delete_cleanup_test.dart`, `my_posts_test.dart`,
`comment_thread_p43_test.dart`, and 12 files under `test/moderation/`.

## 7. Interaction controls (2026-12-02 follow-up)

Full plan, research and wipe record: `docs/P43_INTERACTION_CONTROLS.md`.

| Control | Who sees it | Behaviour |
| --- | --- | --- |
| Edit post / Delete post | The post's author | Composer prefilled; delete queues media cleanup first and reports "pending" honestly |
| `Edited` marker | Everyone | Server-stamped `edited_at` only |
| Hide post | Any other signed-in reader | Private per-reader row in `post_hides`; card leaves the feed, Undo restores it; the author is never told |
| Report post | Any other signed-in reader | Existing reason + note sheet into the staff queue |
| Block author | Any other signed-in reader | Confirmation naming the account; symmetric invisibility server-side |
| Hidden posts | The account itself | Profile → Hidden posts, newest first, per-row Unhide |

All five live in one overflow menu (`Post actions`) on the card, so the author
never sees reader actions and readers never see author actions. Comments keep
their author edit/delete + `Edited` + report controls; there is no per-comment
hide by design (see the companion doc, §1).

Test evidence: `test/board/post_menu_controls_test.dart` (10 tests) plus hosted
hide/unhide/anon probes. No device pass yet.
