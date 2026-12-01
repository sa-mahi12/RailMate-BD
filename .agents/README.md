# Vendored agent skills

`.agents/skills/` is an OpenCode *project compatibility* source: OpenCode
discovers it automatically (see `https://opencode.ai/docs/skills`), so an agent
gets these skills without any machine-level setup.

## What is here

| Skill | Source | Purpose |
| --- | --- | --- |
| `supabase` | `github.com/supabase/agent-skills` | Supabase security checklist (RLS, `security_invoker` views, `TO authenticated` instead of `auth.role()`, UPDATE needs SELECT + `WITH CHECK`, no `SECURITY DEFINER` to paper over a permission error), CLI/MCP usage, docs lookup |
| `supabase-postgres-best-practices` | `github.com/supabase/agent-skills` | Schema, migration, index, policy and query rules. Load before writing any migration |

Both are copyright Supabase and licensed **MIT** (the repository `LICENSE`).
They are copied unmodified; local additions belong in
`.opencode/skills/<id>/SKILL.md` instead, so `npx skills update` never has to
merge a fork.

Pinned source commit, per-skill hash and install mode: `skills-lock.json` at the
repository root.

## Updating

```powershell
npx skills update                 # all vendored skills
npx skills update supabase        # one skill
```

Then re-read `.agents/skills/supabase/CHANGELOG.md`: Supabase changes quickly,
and the skill's first rule is to verify against current docs rather than memory.

## Restoring on a fresh clone

The copies are committed, so nothing is needed. If a directory is ever missing:

```powershell
npx skills install                # restores from skills-lock.json
```
