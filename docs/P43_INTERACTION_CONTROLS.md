# P43 follow-up — interaction controls, and the 2026-12-02 data wipe

Owner instruction (2026-12-02): delete all test/account data once, then make sure
**every object has the right controls for whoever is looking at it** — author
edit/delete with an edited marker, reader hide-for-me, report, and block —
backed by research into comparable apps, a written plan, and real execution.

This file is the written plan and the record of what was executed. Companion:
`docs/P43_BOARD_AND_SAFETY.md` (shipped behaviour), `docs/P43_DATABASE_GATE.md`
§10 (the apply record), `docs/P43_PLAN.md` (phase status).

---

## 1. What "proper controls" means here

One object, four audiences. The control set must change with the audience, and
the server must enforce the outcome — a hidden menu item is not a permission.

| Audience | Posts | Comments | Profiles |
| --- | --- | --- | --- |
| **Author** | Edit, delete, `Edited` marker, see own hidden-nothing | Edit, delete, `Edited` marker | Own profile (read-only in this phase) |
| **Other signed-in reader** | Hide for me (reversible), report, block author, share/copy | Report, block author | Report, block |
| **Anonymous** | Read + share/copy only | Read only | Read only |
| **Staff** | Everything above, plus the moderation console (queue, case, decision, audit) | Same | Same |

Deliberate asymmetries, with reasons:

- **Hide is per-reader, block is symmetric.** Hiding is a private preference: the
  author is never told, no counter moves, and nobody else's view changes. Blocking
  is a safety boundary and applies in both directions (migration
  `20261126000005_p43_block_visibility_symmetry`).
- **Comments have no per-comment hide.** A comment thread is a conversation; a
  hidden parent would leave orphaned "replying to …" rows and desynchronised
  reply counts. The reader-level controls for a comment are report and block
  author, and hiding the *post* hides the whole thread for that reader. This
  matches how Mastodon treats replies: filters and mutes act on statuses and
  conversations, and reply-level handling is report/block, not per-reply hide.
- **Report never removes anything by itself.** It files a case for staff; only a
  staff decision changes visibility.
- **No seen-by, no hide counters, no ratings of people.** Hiding is invisible by
  construction; there is no number for an author to read.
- **The public website stays read-only.** `site/` has no session, so its feed,
  permalinks and timetable render content without hide/report/block; those
  controls live in the app, where an account exists. The site still shows the
  `Edited` marker from `edited_at`.

---

## 2. Research (what comparable apps do)

Fetched 2026-12-02. Only sources that actually returned content are cited.

| Source | Pattern observed | Adopted? |
| --- | --- | --- |
| Mastodon user docs, posting — <https://docs.joinmastodon.org/user/posting/> | Editing a published post is allowed; the server keeps an edit history and the UI marks the post as edited | **Yes**: server-stamped `edited_at`, `Edited` marker, no client-supplied timestamp |
| Mastodon user docs, moderating — <https://docs.joinmastodon.org/user/moderating/> | Mute/filter is per-user and does not notify the muted account; block is mutual invisibility; reporting takes a reason and a free-text note | **Yes**: `post_hides` (per-reader, silent), symmetric block, report sheet with reason + details |
| Mastodon API, statuses — <https://docs.joinmastodon.org/methods/statuses/> | Status edit history is a server-side resource, not a client rewrite | **Partly**: we store `edited_at` only; a full revision list is out of scope for a demonstration build |
| X, Reddit, Instagram help pages | Not retrievable: X returned 403, Reddit and Instagram served login walls; `websearch` is unavailable (HTTP 402) | **No** — no claim is made about their current behaviour |

What was explicitly **not** copied from any product: no third-party code, SQL,
identifiers, branding or assets. The Norfold rule from `docs/P43_PLAN.md` stands —
behavioural reference only, no copy without a rights-holder/license gate.

---

## 3. The audit that drove the changes

Before this pass, the card had a single flag icon (report). Author edit/delete
existed only on the "My posts" screen, so a reader could not reach them from the
feed; there was no "hide this for me" at all; and the flag icon sat next to
Share/Copy as if reporting were a share action.

| Object | Gap found | Fix |
| --- | --- | --- |
| Post card | Author actions unreachable from the feed; report was a lone icon; no per-reader hide | One overflow menu: author sees **Edit post / Delete post**; every other reader sees **Hide post / Report post / Block author**. Share and Copy link stay as visible buttons |
| Post permalink | Same gap, and a stale body after editing | Same menu; edit replaces the permalink with a fresh fetch, delete/hide/block pop back to the feed |
| Post data | No per-reader hide anywhere in the schema | `post_hides` table + `is_post_hidden()` + `posts_read` policy + `my_hidden_posts()` |
| Profile | Report/block existed, but hidden posts had no undo surface | "Hidden posts" row on Profile → list with Unhide |
| Comments | Author edit/delete + `Edited` + report already shipped | No change; documented above why there is no per-comment hide |
| Account | Sign out, AI-key setup, reports, blocks, moderation | "Hidden posts" added to the same safety sheet |

---

## 4. What was executed

### 4.1 Data wipe (one-time, 2026-12-02)

In-DB backup first: schema `backup_prewipe_20261202` (posts 6, profiles 13,
auth users 13, storage object rows 19, plus the dependent tables).

Deleted, in FK-safe order: moderation cases/reports/actions, reactions, ratings,
comments, reports, attachments, posts, hides, blocks, sanctions, cleanup rows,
booking seats/passengers/bookings, then the 12 non-admin accounts, then the 19
`post-media` object rows. `trip_seats.booking_id` was nulled before the bookings
delete. Demo timetable data was **kept**.

Verified state after the wipe:

| Table | Rows |
| --- | --- |
| `auth.users` | 1 (the owner's `ADMIN`) |
| `profiles` / `usernames` | 1 / 1 |
| `posts` / `post_attachments` / `post_comments` / `post_reactions` / `post_ratings` | 0 / 0 / 0 / 0 / 0 |
| `post_hides` | 0 |
| `moderation_reports` / `post_reports` / `user_reports` | 0 / 0 / 0 |
| `bookings` | 0 |
| `storage.objects` (`post-media`) | 0 |
| `staff_roles` | 1 |
| `trips` / `stations` / `trip_seats` | 1994 / 24 / 79 640 |
| `backup_prewipe_20261202.posts` | 6 |

The 27 MB of `post-media` bytes that the deleted rows pointed at may still exist
in the private bucket: the Storage API needs a service key that the mobile app
and this session do not hold, so the object rows were removed but the bytes were
not confirmed deleted. The bucket is private and no row references them, so they
are unreachable from the app and the site; this is recorded as an open item, not
claimed as cleaned.

### 4.2 Schema (applied through the Supabase MCP)

Migration `supabase/migrations/20261202000001_p43_post_hides.sql`:

- `public.post_hides (user_id, post_id, created_at)`, PK on the pair, cascade on
  both FKs, RLS with own-row select/insert/delete only, no grants to `anon`.
- `public.is_post_hidden(post_id)` — definer, stable, `true` only for the caller.
- `posts_read` replaced so a hidden post is excluded **for that reader only**
  (`and not public.is_post_hidden(id)`); anonymous readers always get `false`.
- `public.my_hidden_posts()` — definer, authenticated-only, returns id, body,
  created_at, hidden_at and the author label, newest hide first.

History row normalised to the repo file prefix (`20261202000001`) after apply,
following the existing rule that repo prefixes are the record of truth.

### 4.3 App

| File | Change |
| --- | --- |
| `lib/features/board/post/post_card.dart` | `_isAuthor` gate; one `PopupMenuButton` (`Post actions`); author → Edit/Delete, reader → Hide/Report/Block; menu hidden entirely when nothing is wired |
| `lib/features/board/post/feed_screen.dart` | Four new seams (`onEditPost`, `onDeletePost`, `onHidePost`, `onBlockAuthor`) passed to every card |
| `lib/features/board/post/post_screen.dart` | Same four seams on the permalink |
| `lib/features/board/post/post_feed_state.dart` | `removePost(id)` drops one loaded row after a local action |
| `lib/features/board/list/cursor_paginator.dart` | `removeById(id)` keeps the id in the seen set so a page fetch cannot re-add it |
| `lib/features/board/post/hidden_posts_screen.dart` | New list with loading/empty/error states and per-row Unhide |
| `lib/app/dependencies.dart` | `hideBoardPost`, `unhideBoardPost`, `fetchHiddenPosts` |
| `lib/app/home_shell.dart` | Hide with an Undo snackbar, block with a confirmation dialog, author edit/delete reusing the composer and the cleanup-aware delete; permalink variants refresh/pop; Profile → Hidden posts |
| `lib/features/profile/profile_screen.dart` | `onOpenHiddenPosts` row in the safety sheet |

### 4.4 What each control actually does

| Control | Client | Server |
| --- | --- | --- |
| Hide post | Inserts the reader's row, removes the card, offers Undo | `post_hides` RLS; `posts_read` excludes the row for that reader everywhere |
| Undo hide | Deletes the row, reloads the feed | Delete policy is own-row only |
| Hidden posts | `my_hidden_posts()` | Definer RPC, authenticated only |
| Report post/comment/profile | Existing reason + note sheet | `submit_report` (server-validated target and reason) |
| Block author | Confirmation dialog naming the account | `block_user`; symmetric visibility policy |
| Edit post | Composer prefilled, server-stamped `edited_at` | Own-row update + trigger |
| Delete post | Confirmation, cleanup queue first | Own-row delete, attachments cascade |

---

## 5. Test evidence

New: `test/board/post_menu_controls_test.dart` (10 tests).

- Author sees Edit/Delete only; reader sees Hide/Report/Block only; signed-out
  reader gets the reader set; an unwired card renders no menu at all.
- Tapping Hide fires the reader callback.
- Hidden posts: list + Unhide removes exactly one row; empty state explains the
  private/reversible rule; a failed load offers Retry.
- `PostFeedState.removePost` drops one row, keeps the rest, and treats an unknown
  id as a no-op.

Hosted probes (SQL, run as the owner's claims):

| Probe | Result |
| --- | --- |
| hide → post count for the reader | `0` |
| `is_post_hidden(id)` | `true` |
| `my_hidden_posts()` | one row, with body, author and `hidden_at` |
| unhide → post count | `1` |
| anon still sees the post while the owner hides it | `1` (per-reader, not global) |
| test rows cleaned | posts 0, hides 0 |

Full suite: `flutter test` 899 tests, `dart analyze lib test` clean,
`dart format` 0 changed (see the handoff for the exact run).

**Not** tested on device: the signed-in board (menu, hide/undo, block, hidden
posts) still needs a real session on the emulator. Widget tests use fakes and the
hosted probes use SQL claims; neither is a device pass, and this file does not
claim one.

---

## 6. Open items

1. Signed-in device pass for the new menu, hide/undo, block and Hidden posts.
2. Private `post-media` bytes may be orphaned (see §4.1); no service key here.
3. Pre-existing migration-history drift (`20261103000001_realtime_publication`
   has no row; `20261120000001_telegram_phone_verification` was never applied) —
   keep applying explicit files, never `supabase db push`.
4. No release; `v1.0.0+29` is unchanged and a release still needs owner approval.
