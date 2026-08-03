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

`--offline` skips `gh_api` checks, and skips any rule carrying
`applies_when: {online: true}`. It does not make the run network-free on its
own: an ungated `command` check that shells out to `gh`, `npx`, or `npm
audit` still reaches the network. `--offline` also exports `CCG_OFFLINE=1`
into every `command` check so a rule author can honor it in the `cmd`, but
`online: true` is the better tool — a `command` check has no `skip` of its
own, so one that only reads `CCG_OFFLINE` reports a vacuous `pass` offline
rather than declining to answer.

A repo-root `.ccgignore` — newline-separated path prefixes, `#` comments
ignored — keeps fixture data out of stack detection.

## What the core baseline enforces

[`baseline/core.yaml`](baseline/core.yaml) holds 37 stack-independent rules —
16 `required`, 21 `recommended` — in four categories. Every rule carries its
own rationale; the summary below is what each category is for.

| Category | Rules | What it covers |
|---|---|---|
| `docs` | 8 | README, SECURITY.md, LICENSE, CONTRIBUTING, and the PR and bug-report templates — plus two rules that catch a scaffolded README or SECURITY.md still carrying its placeholder text. |
| `quality` | 9 | `.gitignore`, `.editorconfig`, pre-commit, Dependabot, and five rules over `.github/workflows/`: a workflow exists and is triggered by both push and pull request, one of them runs the repo's pre-commit hooks, no job inherits the default `GITHUB_TOKEN` scope and nothing grants `write-all`, every `uses:` with a ref is pinned to a full commit SHA, and no workflow references static AWS keys. |
| `agent` | 4 | A committed `CLAUDE.md` and `.claude/settings.json`, `.claude/settings.local.json` covered by the repo's own ignore rules, and a rule that catches a scaffolded `CLAUDE.md` still made of TODO comments. |
| `github` | 16 | Repository settings read through the GitHub API: squash-only merges, branch deletion on merge, auto-merge, wiki and projects off, a description and topics, `main` protected with linear history and no force pushes, and — on public repos only — secret scanning, push protection, and private vulnerability reporting. |

The CI rules are two, and the severity follows what is decidable.
`quality.ci-workflow` is `required` and asserts only that a workflow exists
and is triggered by both push and pull request — nothing about what it does.
`quality.ci-runs-precommit` is `recommended` and asserts that one of those
workflows runs this repository's **pre-commit hooks**; recognising a shell
command line as an invocation is not decidable, so a wrong answer there costs
a line in a report rather than a blocked merge. Neither asserts that the
project's tests run — that is a per-stack rule. See
[`references/quality.md`](references/quality.md).

Scaffolding is the point: `ccg-apply` takes an empty git repository to zero
`required` failures in one pass, and
[`tests/baseline-core.test.sh`](tests/baseline-core.test.sh) asserts exactly
that. What remains after a scaffold is four findings, all `recommended` and
all things a machine cannot decide — choosing a license, describing the
project, naming the repo in the security policy, and writing the project
context into `CLAUDE.md`.

Stack-specific rules live in `baseline/stacks/<stack>.yaml`, loaded only when
`detect_stacks` finds that stack: [`bash`](references/bash.md),
[`cloudformation`](references/cloudformation.md),
[`typescript`](references/typescript.md) and
[`python`](references/python.md). Each ships its own assets, its own CI
workflow, and its own reference page.

"CI runs the tests" is **not** `required` in either stack that has such a
rule, and that is a correction rather than an omission: recognising a test
invocation on a shell command line is the same undecidable judgement
`quality.ci-runs-precommit` was demoted for, and Python alone spells it
`pytest`, `tox`, `nox`, `make test`, `hatch run`, `pdm run`, `poetry run` and
`uv run`. `ts.ci-runs-tests` and `py.ci-runs-tests` are both `recommended`;
the decidable half — that a workflow triggered by both events exists at all —
is `quality.ci-workflow`, above, and that is `required`.

## Writing rules

[`baseline/SCHEMA.md`](baseline/SCHEMA.md) is the normative reference for the
manifest schema and the JSON contract: every `check.type` and `remedy.type`
with its required and optional fields, the `applies_when` keys, the
`{owner_repo}` and `{default_branch}` placeholders, the `origin` URL forms
the engine parses, and the `merge_asset` strategies. `validate_rules`
enforces it, so a rule that violates it fails the audit outright rather than
scoring green.

## Development

```bash
bash tests/run-all.sh
```

Design and plans live in `docs/superpowers/`.
