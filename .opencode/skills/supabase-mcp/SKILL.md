---
name: supabase-mcp
description: Apply or inspect hosted Supabase through the official MCP server and official Supabase skills (no local DB, no Docker, no DB password). Use when a migration must reach the hosted project, when schema/RLS must be inspected live, or when advisors must be run.
---

# Hosted Supabase through MCP

The documented route for this project. Local Postgres, `supabase start`,
`supabase db reset` and Docker stay banned.

## What is installed

- MCP server `supabase`, remote, in `.opencode/opencode.jsonc`:
  `https://mcp.supabase.com/mcp?project_ref=psuzlyingfmstnyfvlnj`
  `project_ref` scoping also disables the account tools (`create_project`,
  `pause_project`, `restore_project`, org/cost tools).
- Official skills from `github.com/supabase/agent-skills` (MIT), vendored in
  `.agents/skills/` and pinned by `skills-lock.json`:
  - `supabase` — security checklist (RLS, `security_invoker` views, no
    `user_metadata` for authz, `TO authenticated` instead of `auth.role()`,
    UPDATE needs SELECT + `WITH CHECK`, no `SECURITY DEFINER` to fix a
    permission error).
  - `supabase-postgres-best-practices` — schema, migration, index, policy and
    query-shape rules. Load it before writing any migration.
  Update with `npx skills update` and re-read `CHANGELOG.md`; Supabase changes
  often, so never trust memory over `search_docs`.

## Auth

Two independent credentials, do not conflate them:

- MCP: OAuth 2.1 browser grant (`opencode mcp auth supabase`, or `/mcps` in the
  app). No PAT needed. Nothing is stored in the repo.
- CLI: `supabase login` (PAT in the OS keyring, or `SUPABASE_ACCESS_TOKEN`).
  Only needed for `supabase gen types --lang dart --remote`,
  `migration list`, `db advisors`.

## Order of operations for a migration

1. The SQL file is already committed under `supabase/migrations/` and reviewed.
   MCP `apply_migration` records history but creates no file — it must never be
   the only record of a schema change.
2. `list_migrations` first; confirm the exact remote head and that the file is
   not already applied.
3. Apply **one** migration, then verify with `execute_sql` (`select ...` against
   `supabase_migrations.schema_migrations` and the new objects).
4. `get_advisors` after each apply; fix new security/perf findings or record why
   they are accepted.
5. Re-run the migration's own post-apply checks from `docs/P43_DATABASE_GATE.md`.

## Safety

- Never iterate schema with `apply_migration` — it writes one history row per
  call. Iterate with `execute_sql` on a scratch object, then write the file.
- Keep `project_ref` on the URL at all times; drop `read_only` only for the
  reviewed apply, and put it back for audits.
- Do not call notebook tools (`run_notebook` runs arbitrary SQL even when the
  Database group is restricted).
- `service_role`, DB passwords and PATs never enter the repo, logs, prompts or
  the Flutter app. Keys reach the client through `--dart-define` from CI
  secrets, never from a document.
- Migrations and Edge Function deploys are coordinator-only (`AGENTS.md`);
  workers author files and hand them off.
