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

Requires `bash` 4+, `git`, `jq`, `yq` (mikefarah v4), and `gh` for GitHub checks.
Pass `--offline` to skip everything that needs the network.

## Development

```bash
bash tests/run-all.sh
```

Design and plans live in `docs/superpowers/`.
