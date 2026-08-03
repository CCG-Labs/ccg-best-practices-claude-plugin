# CCG Best Practices Plugin — Design

**Date:** 2026-07-31
**Status:** Approved, ready for implementation planning

## Problem

Repository best practices at CCG Labs live in three personal Claude Code skills
(`create-repo`, `quality-baseline`, `github-org-review`) under `~/.claude/skills/`.
They are not distributable, not versioned, not testable, and cover only Bash and
CloudFormation. Nothing verifies that a repo still meets the standard after
commit #1.

## Goal

A distributable Claude Code plugin, `ccg`, that makes a repository compliant
with CCG Labs practices at its first commit and can score any existing repo
against the same standard.

## Approach

A declarative baseline manifest is the single source of truth. A deterministic
bash checker executes the mechanical rules and emits JSON. Every command
consumes that JSON, so creation, auditing, and remediation cannot drift apart.

Rules requiring judgment (is the README useful, is this IAM policy
least-privilege) are declared `manual`: the checker reports them as unresolved
and the model reviews them, rather than a shell one-liner faking a green check.

### Alternatives considered

- **Prose reference docs only** (scaling up what `quality-baseline` does today).
  Cheapest to write and handles judgment well, but audit results are
  non-deterministic, there is no trustworthy score, and every audit re-reads the
  repo. Rejected: "non-negotiable" requires a check that answers the same way
  every run.
- **Manifest without a checker script**, with the model interpreting each rule.
  Single source of truth, but reintroduces non-determinism at execution time and
  makes remediation interpretive rather than mechanical.

## Repository layout

```
.claude-plugin/
  plugin.json          name: "ccg"  → /ccg:* commands, ccg:* skills
  marketplace.json     this repo is its own marketplace (source: "./")
commands/
  new-repo.md  audit-repo.md  fix-repo.md  audit-org.md
skills/
  repo-baseline/       baseline knowledge + orchestration
  quality-baseline/    per-stack linting/CI (migrated, extended to TS + Python)
  github-org-review/   migrated as-is
baseline/
  core.yaml            stack-independent rules
  stacks/{typescript,python,bash,cloudformation}.yaml
bin/
  ccg-audit            bash, no runtime deps; emits JSON
  lib/*.sh
assets/
  core/  typescript/  python/  bash/  cloudformation/
references/
  {typescript,python,bash,cloudformation,github}.md
tests/
  *.test.sh + testdata/ fixture repos
```

The plugin is named `ccg` because the plugin name is the command namespace:
`/ccg:new-repo`, `ccg:repo-baseline`.

`create-repo` does not survive as a skill. Its content splits three ways:
mechanical settings become `baseline/core.yaml` rules, rationale prose becomes
`references/github.md`, and sequencing becomes `commands/new-repo.md`.

## Rule schema

> **Superseded by [`baseline/SCHEMA.md`](../../../baseline/SCHEMA.md).** This
> section records the design as written and is kept unedited for history. The
> implementation diverged from it in ways that matter to anyone authoring
> rules — most visibly, a `gh_api` check takes `check.path` plus `check.jq`
> with an `{owner_repo}` placeholder, not the single `check.cmd` with
> `{owner}`/`{repo}` shown below. Write rules against `baseline/SCHEMA.md`;
> `validate_rules` enforces that file, not this one.

```yaml
# baseline/core.yaml
version: 1
rules:
  - id: gh.branch-protection.enforce-admins
    category: github            # github | quality | agent | docs
    severity: required          # required | recommended
    applies_when: {remote: github}
    check:
      type: gh_api
      cmd: 'repos/{owner}/{repo}/branches/main/protection --jq .enforce_admins.enabled'
      expect: "true"
    remedy: {type: command, cmd: "..."}
    rationale: "Admins bypass protection by default; without this the CI gate is theater."
```

`check.type` is a closed set:

| Type | Behavior |
|---|---|
| `file_exists` | Path present in the repo |
| `file_matches` | Path content satisfies a regex, `jq`, or `yq` expression |
| `command` | Shell command; compare exit status and/or stdout to `expect` |
| `gh_api` | `gh api` call; compare stdout to `expect` |
| `manual` | No automated check; emits `status: manual` with a `references/` pointer |

`remedy.type` is a closed set:

| Type | Behavior |
|---|---|
| `copy_asset` | Copy `assets/<path>` to a repo path |
| `merge_asset` | Merge a YAML/JSON fragment into an existing file, preserving all existing content. Never overwrites. |
| `command` | Run a command (`gh`, `npx`, etc.) |
| `manual` | Emit instruction text; no automated action |

## Checker contract

> **Superseded by [`baseline/SCHEMA.md`](../../../baseline/SCHEMA.md).** The
> shipped contract also carries `stack`, `rationale`, and a `remedy`
> descriptor on each result, and `status` has a fifth value, `error`.

`bin/ccg-audit` emits a single JSON document on stdout:

```json
{"schema":1, "repo":"CCG-Labs/foo", "stacks":["typescript","bash"],
 "score":{"required":{"pass":18,"fail":3},"recommended":{"pass":5,"fail":4}},
 "results":[{"id":"gh.branch-protection.enforce-admins","status":"fail",
             "severity":"required","category":"github",
             "detail":"enforce_admins=false","remedy_available":true}]}
```

`status` is one of `pass`, `fail`, `skip` (rule does not apply), or `manual`.

Exit status: `0` when no `required` rule failed, `1` otherwise. This makes
`ccg-audit` usable directly as a CI gate.

## Commands

### `/ccg:new-repo`

Asks for name, visibility, description, topics, stacks, and whether it is an npm
package. Then:

1. `gh repo create --clone`
2. Apply every `copy_asset` and `merge_asset` remedy for core plus selected stacks
3. `npx pinact run` to SHA-pin all workflow actions
4. One initial commit, pushed to `main`
5. Apply GitHub settings and branch protection (`enforce_admins: true`, required
   check `ci`)
6. Run `ccg-audit` as the exit gate — required failures must be zero

Branch protection is applied after the first push. Protecting `main` before any
commit exists means commit #1 fights a gate whose required CI check has never
run. This is the one moment direct-to-main is legitimate.

### `/ccg:audit-repo`

Read-only. Runs `ccg-audit`, renders the report grouped by category, then works
the `manual` items with model review. Operates on any repo, not only ones this
plugin created.

### `/ccg:fix-repo`

Audit, present the remediation plan, apply remedies for `fail` results, re-audit.
Confirms before any `merge_asset` into a file it did not author, and before any
`gh api` write that changes org-visible settings. `manual` items are reported,
never auto-resolved.

### `/ccg:audit-org`

`github-org-review` migrated unchanged in scope.

## Stack coverage

| Stack | Detection | Assets |
|---|---|---|
| Bash | any `*.sh` (excluding `node_modules/`, `vendor/`) | ported from `quality-baseline/assets/bash`: shellcheck, shfmt, semgrep, `.editorconfig` |
| CloudFormation | `AWSTemplateFormatVersion` key, or `cloudformation/` or `infrastructure/` directory | ported as-is: cfn-lint, cfn_nag |
| TypeScript/Node | `package.json` | new: tsconfig, eslint flat config, prettier, vitest, `exports`/`publishConfig` package.json rules, `ci.yml` and `release.yml` with npm provenance |
| Python | `pyproject.toml` or any `*.py` | new: ruff (lint and format), mypy, pytest, uv-based `pyproject.toml`, `ci.yml` |

Core assets applied to every repo: `.gitignore`, `.editorconfig`,
`.pre-commit-config.yaml`, `.github/dependabot.yml`, PR and issue templates,
`SECURITY.md`, `CONTRIBUTING.md`, README skeleton, `CLAUDE.md`, and
`.claude/settings.json` carrying the PostToolUse lint hook.

Bash and CloudFormation are ports of tested content. TypeScript and Python
assets are the substantive new work.

### Deviations from the table above, recorded

All four stacks have shipped. The table is the *original design*; where it and
the manifests disagree, the manifests win — the same precedence
`baseline/SCHEMA.md` declares for itself. Four differences are deliberate and
are recorded here rather than left for a reader to discover:

| The table says | What shipped | Why |
|---|---|---|
| TypeScript `release.yml` with npm provenance | **no asset and no rule** | Whether a repository publishes to npm at all is not decidable from its files — a public, non-`private` package published by hand is ordinary — and an asset no remedy writes is an asset nothing keeps honest. `ts.publish-provenance` states what a publishing repository needs; `references/typescript.md` states the rest. |
| TypeScript `ci.yml` | `.github/workflows/node-ci.yml` | `copy_asset` never overwrites, so scaffolding onto the commonest filename in the ecosystem yields `skip ci.yml (already exists)` and a rule that stays red with no indication why. |
| Python `ci.yml` | `.github/workflows/python-ci.yml` | Same reason, and `baseline.yml` belongs to the core baseline. |
| Bash detection "excluding `node_modules/`, `vendor/`" | six pruned directories plus a repo-root `.ccgignore` | `dist`, `build`, `.venv` and `.git` are vendored or generated everywhere they appear too, and fixture data under `tests/` is indistinguishable from production source without the repository saying so. |

Two further judgement calls narrow or widen a rule relative to the plan that
specified it — `py.no-setup-py` (narrowed, because `ext_modules` is
setuptools' only interface for a C extension) and `py.lockfile` (widened from
`uv.lock` to any lockfile) — and both are argued in `references/python.md`.

## Testing and dogfooding

`bin/ccg-audit` is covered by `tests/*.test.sh` — plain bash, matching the
existing `lint-bash.test.sh` convention — driven by fixture repos under
`tests/testdata/`. Each stack gets a compliant fixture and a deliberately broken
one, asserting exact JSON output.

The plugin applies its own Bash baseline to `bin/`, and its CI runs `ccg-audit`
against this repo. A wrong baseline breaks this repo before it reaches a client
repo.

## Migration

Once the plugin is installed and its audit passes green, delete
`~/.claude/skills/create-repo`, `~/.claude/skills/quality-baseline`, and
`~/.claude/skills/github-org-review`.

`eval-dependency` and `expert-review` remain personal skills. `eval-dependency`
is arguably a repo-practice skill and may move in a later version.

## Out of scope for v1

- Monorepo detection and per-workspace baselines
- Terraform, Go, Docker
- Non-GitHub remotes
- Auto-fixing lint findings in application code (reported, never silently fixed)
