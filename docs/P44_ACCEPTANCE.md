# P44 final acceptance report (2026-12-03)

This report separates what actually happened from what is still someone else's
action. A green test suite is not treated as proof of a deployed or observed
behaviour.

Legend: **[TREE]** implemented in this working tree · **[HOSTED]** observed
against the hosted project · **[BROWSER]** observed in a real browser ·
**[EMULATOR]** observed on the Android emulator · **[PHONE]** needs a physical
device · **[OWNER]** needs the owner's account/authorization.

---

## 1. Implemented in this tree (not yet published unless stated)

| Area | Change |
|---|---|
| Security | Media signing and raw `post_reactions`/`post_ratings` reads now honour block + visibility (`20261203000001`). |
| Staff admin | RPC-only list/search/grant/revoke/capability/audit (`20261203000002`), anon EXECUTE revoked (`20261203000004`), app screen under Profile → Staff & roles behind `roles_manage`. |
| Hide sync | Private per-account `hide-sync:<uid>` Broadcast topic with `realtime.messages` RLS (`20261203000005`); the table-replication attempt (`20261203000003`) is superseded because it leaked DELETE payloads. |
| Board polish | Realtime INSERT without a joined author now triggers one bounded feed reload instead of rendering a nameless card; empty profile card removed; staff role chips no longer emphasise ADMIN; self-revoke leaves the screen instead of showing a permission error. |
| Tests | `test/admin/staff_admin_test.dart` (13), `tool/live_hide_probe.dart` (live, two accounts). Full Flutter suite green (see §7). |
| Version | `1.0.0+30` in `pubspec.yaml` (was `+29`). No release published. |

---

## 2. Hosted-verified (observed against `psuzlyingfmstnyfvlnj`)

- `20261203000001` … `20261203000005` applied one file at a time through the
  MCP migration route; history normalised to the repository prefixes.
- Visibility probes: anon signs visible media; hidden/removed posts return no
  signed media, 0 reactions, 0 ratings; blocked Bob likewise; unrelated
  moderator sees only visible rows; author sees their own.
- Staff administration probes: list, search, grant MODERATOR, set capability,
  audit all succeeded as a temporary ADMIN; `INVALID_ROLE`,
  `INVALID_CAPABILITY`, `FORBIDDEN`, `UNAUTHENTICATED`, `LAST_ADMIN_PROTECTED`
  returned as documented; anon cannot reach the RPC after the grants migration.
- Hide sync probe: same account receives `hide`/`unhide`; a different account
  receives nothing and cannot spoof a write.
- After probes: posts 0, attachments 0, hides 0, reactions 0, ratings 0, blocks
  0, staff roles only the owner ADMIN, capabilities 0, audit rows retained.
- `post_hides` is **not** in the Realtime publication; both private-topic
  policies exist on `realtime.messages` (definition re-read after apply).

---

## 3. Browser-verified

P44 changed no public-site code. Site behaviour carried over from P43:
the public page is read-only (no session, no write UI) and the compiled
`styles.css` is produced from `styles.scss` with
`assets/styles_parity.test.mjs`. The site unit suite was re-run at this tree:
**23/23 pass**.

Not claimed: a new P44 browser walkthrough of the feed with a post. The board is
intentionally empty after the wipe, so the browser empty state is the correct
observation; no new browser screenshot was taken for P44.

---

## 4. Emulator-verified (`RailMate_API36`, 1080×2400, Android 16)

Captured in `docs/qa/p44/*.png`:

- launch → home, official timetable header + compact service cards (no
  overflow; Bengali train names render), login form, signed-in home.
- Board card with author enrichment after a realtime insert; overflow menu with
  Hide / Report / Block; hide → snackbar → hidden post; Hidden posts list;
  Undo/Unhide; empty hidden state; post card layout at 1080 px.
- Staff & roles: member list, search by display name, role dialog, capability
  sheet (switch state observed), audit rows, revoke confirmation, self-revoke
  returning to Profile.
- Profile: empty identity card removed; Staff & roles entry present.

Bugs found on device and fixed in this tree: nameless realtime card, empty
profile card, self-revoke dead-end, ADMIN chip visual noise.

---

## 5. Phone-deferred

No physical device was connected. The 26 checks in
`docs/qa/physical-device-checklist.md` remain unperformed. Nothing in this
report should be read as physical-phone acceptance. Release installability on a
real handset, real network handover, keyboard/inset behaviour on OEM skins and
Keystore-backed OpenRouter key storage are still device gates.

---

## 6. Owner-dependent / blocked

| Item | Why blocked | What the owner must do |
|---|---|---|
| Release publication | Workflow dispatch creates a public GitHub Release and tag | Authorize `release.yml` for `1.0.0+30` after reviewing this tree |
| Historical service-role JWT | Owner-only dashboard action | Execute `docs/security/credential-rotation-runbook.md`; confirm the old key is rejected |
| Storage orphans (~27 MB) | No service key here; destructive | Follow §3 of `docs/P44_SECURITY_REVIEW.md`; delete only unreferenced objects |
| `backup_prewipe_20261202` | Retention decision | Decide keep/drop; dropping needs separate authorization |
| Migration drift `20261103000001_realtime_publication` | Effect exists without history row | Decide: insert an equivalent ledger record or re-apply deliberately; never both blindly |
| Telegram verification (R-05) | Migration never applied; bot/webhook not deployed | Finish Telegram setup, deploy functions, apply migration, then run the live flow |
| R-24 | Teacher has not announced the task | Wait for the announcement; do not invent scope |
| Live OpenRouter success (R-23) | Needs a real user key entered on a device | Enter a key privately in-app and observe one rewrite |
| Timetable coverage extension | Source PDFs are scanned (no text layer); commuter/mail summary tables would have to be transcribed row by row | Supply a verified transcription (or authorize an OCR pass with human review); the app must not invent rows |
| Evaluation data + cross-account run | Needs fresh synthetic accounts and run-scoped cleanup | Authorize the run; the procedure is documented in `docs/P44_EVALUATION.md` |

---

## 7. Automated gates at this tree

| Gate | Result |
|---|---|
| `dart format --set-exit-if-changed lib test` | clean (0 changed) |
| `flutter analyze` | no issues |
| `flutter test` | 912 passed (see §1 tests; full run) |
| `site: npm test` | 23 passed |
| Deno function tests | not run locally (no Deno binary); functions unchanged by P44, CI-covered where configured |
| Debug APK install/launch | observed on emulator |
| Release APK/AAB | **not produced/published**; requires owner authorization and CI signing secrets |

---

## 8. Honest status statement

P44 is code-complete and hosted-verified for the security, staff-administration
and hide-sync work. It is emulator-verified for the UI paths listed above. It is
**not** released, **not** physical-phone accepted, and it does not close the
historical-credential, Storage-orphan, backup-retention or Telegram items, all of
which are owner actions. The timetable dataset remains at 126 published services
with the two commuter/mail summary sections explicitly declared as not imported;
no source row was invented.

