# CLAUDE.md

## What this is

The `ccg` Claude Code plugin: CCG Labs repository best practices, written as
skills and commands that Claude reads and acts on. There is no engine here —
if a change would add a script, a manifest format, or a scoring system, that
is the wrong shape for this repo.

## Where things go

- `commands/<name>.md` — slash commands, invoked as `/ccg:<name>`.
- `skills/<name>/SKILL.md` — skills, with `name` and `description`
  frontmatter; the description is what decides whether Claude loads it.
- `agents/<name>.md` — subagents.
- `hooks/hooks.json` — hooks.
- `.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json` — the two
  manifests; keep `version` identical in both.

## Conventions

- Conventional Commits (`feat:`, `fix:`, `docs:`, `chore:`, ...).
- Prose over process: write the guidance directly, don't build machinery to
  enforce it.
- Don't document what doesn't exist yet.
