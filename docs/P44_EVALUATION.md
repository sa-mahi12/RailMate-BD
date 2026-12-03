# P44 evaluation-data procedure (synthetic, run-scoped)

Purpose: produce a repeatable, disposable dataset for demonstrating the
acceptance matrix (R-02, R-03, R-07, R-13, R-19) without touching owner data.
This procedure has **not** been executed in P44. It is the reviewed recipe for
the owner-authorised run.

Rules:

- Only synthetic addresses in the `example.test` domain. Never a real person's
  email or phone number.
- Every row is tagged with a run id so cleanup is exact. Nothing is deleted by
  date range, pattern or "looks like a test".
- Media stays small and attributable: one PNG, one WebM, one text/PDF, all
  generated for the run.
- The run may create accounts through the Auth admin API only. The service key
  is supplied by the owner in the shell environment for that run and is never
  written to a file, committed, printed or passed to the Flutter build.
- No real money, no real booking, no fare claim. Tickets remain
  `DEMONSTRATION ONLY`.

## 1. Run id and accounts

```
RUN=eval-$(date +%Y%m%d-%H%M%S)
```

Create three accounts with the Auth admin API:

| Role | Address | Purpose |
|---|---|---|
| A | `$RUN.a@example.test` | author, uploads media, edits a post |
| B | `$RUN.b@example.test` | second client: comments, reacts, rates, hides |
| C | `$RUN.c@example.test` | blocker / hidden reader (only if the matrix row needs it) |

Set a unique password per run and keep it only in the shell session. Do not
grant any account a staff role.

## 2. Rows

1. A inserts one post whose body contains the run id.
2. B inserts a comment containing the run id.
3. B reacts LIKE, then DISLIKE, then removes the reaction.
4. B rates 5, then 3, then removes the rating.
5. A uploads one small PNG and one small WebM through the app/Storage API and
   attaches them to the post; the server must own the paths under A's folder.
6. One link attachment to `https://example.test/$RUN` (non-HTTPS variants are
   rejected by the constraint and are not part of the happy path).
7. Optional block fixture: C blocks A, then reads; C must see 0 posts, 0
   reactions/ratings and no signed media for A. Unblock afterwards.

## 3. Observations to record

- Two signed-in clients: B subscribed, A inserts a comment → B receives
  `insert` without refresh; delete → `delete`.
- Reactions: B's LIKE → DISLIKE → removal changes exactly one per-user reaction
  and both clients recompute aggregates from rows.
- Ratings: same, on `post_ratings`.
- Anonymous reader sees the post and its attachments (public read), and can
  sign visible media. Signed-in blocked C cannot.
- Storage: object rows exist under A's folder, paths are returned by the app,
  and an anonymous reader can load the public attachment.
- PostgREST: the app's real request path is used (no direct SQL substitute).

## 4. Cleanup (run-scoped, after evidence capture)

Use the run id at every step; never a global wipe.

1. Delete the attachments for the post, then the post. Cascades remove comments,
   reactions, ratings and hides.
2. Delete the uploaded objects through the Storage API (they are under A's
   folder). If an object cannot be deleted, record its path privately; do not
   leave a fabricated metadata row.
3. Delete the block rows for the run.
4. Delete the three Auth users through the admin API (this removes profiles and
   usernames by cascade).
5. Verify counts scoped to the run id are 0, and that owner/admin rows are
   untouched. Record the before/after counts.

## 5. What is never done

- No `supabase db reset`, no `db push`, no hosted migration from this procedure.
- No deletion of `backup_prewipe_20261202`, no touching owner posts.
- No inserting/altering `storage.objects` rows directly.
- No printing of keys, passwords or full media URLs in logs.
