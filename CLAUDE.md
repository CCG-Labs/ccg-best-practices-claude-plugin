# CLAUDE.md

Guidance for Claude Code (and any other agent) working in this repository.

## Project purpose

A Claude Code plugin (`ccg`) that encodes the CCG Labs repository standard as
a declarative baseline manifest, then enforces it: `ccg-audit` scores any
repo against it and `ccg-apply` fixes what it can.

## Architecture

- `bin/ccg-audit` / `bin/ccg-apply` — the engine; `bin/lib/*.sh` holds
  manifest loading, checks, remedies, and stack detection, sourced by both.
- `baseline/core.yaml` — stack-independent rules; `baseline/stacks/*.yaml` —
  rules loaded only when that stack is detected. `baseline/SCHEMA.md` is the
  normative schema reference — read it before touching either.
- `assets/` — files `copy_asset`/`merge_asset` remedies scaffold into a repo.
- `tests/*.test.sh` — fixture-based assertions against `tests/testdata/`.

## Commands

- `bash tests/run-all.sh` — the full test suite.
- `shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh` and
  `shfmt -d -i 2 -ci` on the same files — required before every commit.
- `bin/ccg-audit --offline --format text` — audit this repo against its own
  baseline; CI runs this ungated, so it must stay green.

## Conventions

- Conventional Commits (`feat:`, `fix:`, `docs:`, `chore:`, ...).
- TDD: extend fixtures and assertions first, confirm red, then implement.
- Mutation-test new assertions — break the thing they cover and confirm the
  assertion goes red before trusting it.
