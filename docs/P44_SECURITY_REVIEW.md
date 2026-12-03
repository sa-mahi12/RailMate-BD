# P44 security review (2026-12-03)

Scope: the P44 finish pass over the hosted project `psuzlyingfmstnyfvlnj` and
the Flutter client. Sources: the hosted schema (`pg_policies`, `pg_proc`,
`information_schema`), live RLS probes executed as `anon` / `authenticated`
with a real JWT claim, two-account Realtime probes, and the app test suite.

Everything below was observed. Anything that was not observed is labelled as
such. No secret value appears in this file.

---

## 1. Findings fixed in P44

### 1.1 Blocking did not stop signed media

`storage.objects` SELECT called `post_media_visible(name)`, which only asked
"is the parent post visible, or is it mine". `posts_read` already excluded a
blocked author's posts, but the signing gate did not consult
`is_blocked(...)`. A blocked account that knew or guessed a path could still
obtain a signed URL for the other account's media.

Fix (`20261203000001_p44_visibility_hardening`): the signing predicate now
requires block symmetry as well as post visibility. Verified as a temporary
fixture:

| Caller | Visible post media | Hidden post media | Blocked author media |
|---|---|---|---|
| anon | signs (public post) | 0 | 0 |
| unrelated moderator | signs | 0 | 0 |
| blocked Bob | 0 | 0 | 0 |
| author Alice | signs own | signs own hidden | signs own |

Observation: `storage.objects` rows were created for the fixture through the
Storage API, then removed with `storage.allow_delete_query`; final cleanup read
posts 0, attachments 0, blocks 0, reactions 0.

Residual, documented, intentional: **anonymous readers can still sign media
for a visible public post.** The app and the public site are read-only without a
session, and public media is part of that product. Blocking is a signed-in
relationship; it is not a guarantee that a third party cannot view public
content. This is stated in the app's safety copy and in
`docs/P43_BOARD_AND_SAFETY.md`.

### 1.2 Raw engagement rows bypassed post visibility

`post_reactions` and `post_ratings` had `using (true)` SELECT policies. Aggregate
counts come from `public_post_stats` (visible rows only), but the raw rows were
readable for removed posts and for authors who had blocked the reader.

Fix (`20261203000001`): both policies now require the parent post to be readable
for that caller. Verified: hidden post → 0 reaction rows and 0 rating rows for a
reader; author still sees their own; blocked reader sees 0.

### 1.3 Staff administration had no supported, safe path

`staff_roles` / `staff_capabilities` had no client policies or grants, so role
changes required raw SQL. P44 adds SECURITY DEFINER RPCs
(`20261203000002_p44_staff_administration`):

- every mutation starts with `is_staff('roles_manage')` (ADMIN only);
- role text is re-validated against the allowlist **and** the table CHECK;
- `roles_manage` and `settings_manage` can never be granted to a MODERATOR, so
  a moderator cannot escalate into role management;
- the existing `staff_roles_last_admin` trigger still protects the last ADMIN;
- every mutation appends to `staff_role_audit`; the table is append-only (no
  UPDATE/DELETE policy or grant).

Verified with a temporary ADMIN account: list/search/grant/revoke/capability/
audit all succeeded; `INVALID_ROLE`, `INVALID_CAPABILITY`, `FORBIDDEN`
(moderator without `roles_manage`), `UNAUTHENTICATED` (anon) and
`LAST_ADMIN_PROTECTED` all returned their documented codes. Fixture roles were
removed afterwards; only the owner ADMIN remains and capabilities are 0.

### 1.4 Realtime hide sync leaked another account's unhide

This one was found by the new live probe, not by inspection. `post_hides` was
added to the Realtime publication (`20261203000003`). Realtime applies RLS to
INSERT payloads but **cannot apply RLS to DELETE payloads** (the deleted row is
no longer visible to the policy). The probe showed account B receiving account
A's `delete:<post_id>` event: the pair `(user_id, post_id)` of a private
preference.

Fix (`20261203000005_p44_hide_sync_broadcast`): the table is removed from the
publication. Cross-device sync uses a private Broadcast topic
`hide-sync:<uid>`, authorised by RLS on `realtime.messages`:

```sql
using      (realtime.topic() = 'hide-sync:' || (select auth.uid())::text)
with check (realtime.topic() = 'hide-sync:' || (select auth.uid())::text)
```

Live probe result: same account received `hide` and `unhide`; a different
account subscribed to the same topic received nothing and could not write to it.
The broadcast is only a hint — `post_hides` remains the source of truth and
every reload runs through `posts_read`.

### 1.5 Staff RPCs were reachable by `anon`

Supabase default privileges grant `anon` an explicit `EXECUTE` on new
functions, so `revoke ... from public` was not enough. An anon probe reached
`staff_admin_list()` and was stopped only by the internal guard. Fixed in
`20261203000004_p44_staff_rpc_grants`: `anon` loses EXECUTE on every P44 staff
RPC and on `staff_admin_guard()`; `authenticated` keeps it because each RPC
checks `is_staff('roles_manage')`. Re-probe: `permission denied for function
staff_admin_list` for anon.

### 1.6 Card UI: no per-comment hide

Deliberate: hiding a comment would break threading and the visible count.
Readers report a comment or block its author; the author can edit/delete their
own comment. Documented in `docs/P43_INTERACTION_CONTROLS.md`.

---

## 2. Historical privileged credential

The public repository history contains a service-role JWT committed in
`app.env.json` (2026-10-02 to 2026-10-14). A clean current tree does **not**
prove the credential was revoked.

- Retirement procedure: `docs/security/credential-rotation-runbook.md`
  (owner-only, not executed by an agent).
- Status: **NOT VERIFIED**. No evidence in this project shows the legacy key was
  deactivated or the legacy JWT signer revoked.
- P44 requirement: the owner must either complete the runbook or explicitly
  accept the risk in writing. Until then this stays an open security item in the
  acceptance report.

No P44 code path reads a service key. The app receives only
`SUPABASE_URL` + `SUPABASE_ANON_KEY` through `--dart-define`; `app.env.json` is
git-ignored.

---

## 3. Storage orphan inventory

After the P43 wipe, no `post_attachments` row references the private
`post-media` bucket, while approximately 27 MB of object bytes may remain. The
Storage API needs a service key to list/delete them; this environment holds
none. Direct SQL against `storage.objects` is possible only with the storage
guard flag and would be a destructive operation, which P44 is not authorised to
perform.

Owner procedure (safe, auditable):

1. In the Dashboard Storage browser, open `post-media` and export the object
   list (path, size, updated_at) privately.
2. Join it against `select storage_path from public.post_attachments` to get the
   true orphan set. Do not delete anything a row still references.
3. Delete orphans in bounded batches from the Dashboard, recording the count and
   bytes removed. Do not publish the object list or any media bytes.
4. Re-check `post_attachments` and the bucket count. Record the result here.

Status: **OWNER ACTION / UNVERIFIED**. No object was deleted in P44.

---

## 4. Backup schema exposure

`backup_prewipe_20261202` contains pre-wipe posts, profiles and auth-adjacent
rows. It is not exposed through the Data API (it is not in `public` and has no
grants), but it is live data in the hosted project.

- P44 did not read, export or drop it.
- Dropping it needs separate owner authorization; so does any retention change.
- If it is ever exported, the export must stay out of GitHub, logs, CI artifacts
  and release bundles.

Status: **RETAINED, OWNER-GATED**.

---

## 5. Migration ledger truth

| Migration | Hosted history | State |
|---|---|---|
| `20261203000001_p44_visibility_hardening` | applied, history normalised | live |
| `20261203000002_p44_staff_administration` | applied, history normalised | live |
| `20261203000003_p44_post_hides_realtime` | applied then superseded | live effect removed by .000005 |
| `20261203000004_p44_staff_rpc_grants` | applied, history normalised | live |
| `20261203000005_p44_hide_sync_broadcast` | applied, history normalised | live |

Pre-existing drift, unchanged by P44:

- `20261103000001_realtime_publication` has no history row although its effect
  (the Realtime publication) exists. It is not re-run blindly; the ledger entry
  needs a deliberate reconciliation decision.
- `20261120000001_telegram_phone_verification` was never applied. R-05 stays
  PARTIAL; the migration is explicitly pending, not marked applied.

---

## 6. Residual risks

1. Historical service-role JWT not proven revoked (§2).
2. ~27 MB of possible orphaned media (§3).
3. Backup schema still present (§4).
4. Anonymous access to visible public media is intentional but means "block"
   is not a confidentiality boundary against logged-out readers.
5. Direct SQL bootstrap grants (`staff_roles` inserted by postgres) are not
   audited; only RPC mutations append to `staff_role_audit`.
6. Realtime `postgres_changes` DELETE payloads cannot be RLS-filtered. Any future
   table with private rows must not rely on table replication for deletes; use a
   private Broadcast topic like `hide-sync:<uid>`.
