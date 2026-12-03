# P44 database gate (hosted Supabase, 2026-12-03)

Route: MCP `apply_migration` against `psuzlyingfmstnyfvlnj`, one file at a time,
with the objects re-read after each apply. No `supabase db push`, no reset, no
`migration repair`. History was normalised to the repository file prefixes
because MCP records the tool-supplied name, not the filename.

## Applied set

| Version | File | Effect | Rollback sketch |
|---|---|---|---|
| `20261203000001` | `p44_visibility_hardening` | signed-media predicate + `post_reactions`/`post_ratings` reads require a visible parent post and no block | restore the previous `post_media_visible` / `true` policies |
| `20261203000002` | `p44_staff_administration` | `staff_role_audit`, SECURITY DEFINER list/search/grant/revoke/set-capability RPCs, `is_staff('roles_manage')` gate, capability allowlist excluding `roles_manage`/`settings_manage` | drop the P44 RPCs and audit table; existing `staff_roles` trigger stays |
| `20261203000003` | `p44_post_hides_realtime` | adds `post_hides` to `supabase_realtime` | **superseded** by `.000005` |
| `20261203000004` | `p44_staff_rpc_grants` | revokes `anon` EXECUTE on P44 staff RPCs and the guard | re-grant EXECUTE to anon |
| `20261203000005` | `p44_hide_sync_broadcast` | removes `post_hides` from the publication; adds private `hide_sync_read`/`hide_sync_write` policies on `realtime.messages` | drop both policies, re-add the table to the publication |

## Why `.000003` was superseded

A live two-account Realtime probe showed a different account receiving an
unhide `DELETE` event for `post_hides`. Realtime applies RLS to INSERT payloads,
but the deleted row is not visible to the DELETE filter. The private Broadcast
topic is authorised by `realtime.messages` RLS and carries no row data. The file
is kept as history with a superseded header; replaying `.000003` then `.000005`
ends in the correct state.

## Verified end state

- `post_hides` absent from `pg_publication_tables` for `supabase_realtime`.
- `realtime.messages` policies: `hide_sync_read` (SELECT) and `hide_sync_write`
  (INSERT), both `authenticated`, both constrained to
  `'hide-sync:' || auth.uid()::text`.
- `staff_roles`: owner ADMIN only, capabilities 0. Audit rows retained.
- App test suite and live probes recorded in `docs/P44_ACCEPTANCE.md`.

## Drift left untouched

- `20261103000001_realtime_publication`: effect present, no history row. P44
  did not invent a ledger row. A separate reconciliation decision is required
  (equivalent record or deliberate re-apply, not both).
- `20261120000001_telegram_phone_verification`: never applied, still pending.
  R-05 remains PARTIAL. It was not marked applied to make the ledger look clean.

## Post-gate fixture cleanup

After the probes: posts 0, attachments 0, hides 0, reactions 0, ratings 0,
blocks 0. The temporary ADMIN grant was revoked; the P44 test accounts
(`p44.alice`, `p44.bob`, `p44.moderator`) still exist and hold no staff role.
