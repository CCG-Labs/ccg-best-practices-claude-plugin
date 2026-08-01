# ccg-best-practices-claude-plugin

A Claude Code plugin for imposing good practices as non-negotiable project baselines.

## What it does

Defines the CCG Labs repository standard as a declarative manifest, then makes
it enforceable: `ccg-audit` scores any repo against it and `ccg-apply` fixes
what it can.

## Install

```bash
/plugin marketplace add CCG-Labs/ccg-best-practices-claude-plugin
/plugin install ccg
```

## Engine

```bash
bin/ccg-audit --repo path/to/repo --format text
bin/ccg-apply --repo path/to/repo --dry-run
```

`ccg-audit` exits 1 when any `required` rule fails, so it works as a CI gate.
It exits 2 on a usage error or an invalid manifest.

`--format json` emits the contract every `/ccg:*` command consumes: a score
plus one result per rule carrying `status`, `severity`, `category`, `stack`,
`detail`, `rationale`, a `remedy` descriptor (`{type, dest}`, or `null` when
the rule has no remedy), and the `remedy_available` boolean.

Requires `bash` 4+, `git`, `jq`, `yq` (mikefarah v4), and `gh` for GitHub checks.
Supported platform is Linux with GNU coreutils; the remedy path uses GNU-only
`realpath -m` and `stat -Lc`, which fail closed elsewhere.

`--offline` skips `gh_api` checks. It does not make the run network-free on
its own: a `command` check that shells out to `gh`, `npx`, or `npm audit`
still reaches the network. `--offline` exports `CCG_OFFLINE=1` into every
`command` check so rule authors can honor it, and rules that touch the
network are expected to.

A repo-root `.ccgignore` — newline-separated path prefixes, `#` comments
ignored — keeps fixture data out of stack detection.

## Writing rules

[`baseline/SCHEMA.md`](baseline/SCHEMA.md) is the normative reference for the
manifest schema and the JSON contract: every `check.type` and `remedy.type`
with its required and optional fields, the `applies_when` keys, the
`{owner_repo}` placeholder, and the `merge_asset` strategies. `validate_rules`
enforces it, so a rule that violates it fails the audit outright rather than
scoring green.

## Development

```bash
bash tests/run-all.sh
```

Design and plans live in `docs/superpowers/`.
