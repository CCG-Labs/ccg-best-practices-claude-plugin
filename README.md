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

## What each stack adds

Stack rules live in `baseline/stacks/<stack>.yaml` and are loaded **only when
`detect_stacks` finds that stack**, so a Python repository is never asked for
a `tsconfig.json`. All four stacks have shipped.

| Stack | Detected by | Rules | What it enforces |
|---|---|---|---|
| [`bash`](references/bash.md) | any `*.sh` | 7 — 4 `required` | The scaffolded `scripts/ci/lint-bash.sh` (shfmt, ShellCheck, semgrep, gitleaks) and its `.semgrep.yml`, a workflow that runs it, a `repo: local` pre-commit hook, an `[*.sh]` section in `.editorconfig`, and the linter's own self-test. |
| [`cloudformation`](references/cloudformation.md) | `AWSTemplateFormatVersion`, or a `cloudformation/` or `infrastructure/` directory | 6 — 4 `required` | The scaffolded `scripts/ci/lint-cfn.sh` (cfn-lint and cfn_nag) and its `.cfnlintrc`, a workflow that runs it, a `repo: local` pre-commit hook, and justified cfn_nag suppressions. |
| [`typescript`](references/typescript.md) | a root `package.json` | 16 — 5 `required` | `tsconfig.json` with `strict`, an ESLint flat config, Prettier, vitest, and — gated on the package not being `private` — the publishing rules: `exports`, `./package.json` in the exports map, `publishConfig` access and provenance, a `files` allowlist, no install scripts, and a `repository.url` that matches `origin`. |
| [`python`](references/python.md) | a root `pyproject.toml`, or any `*.py` | 13 — 4 `required` | A uv-shaped `pyproject.toml`, ruff for lint and format, mypy in `strict`, pytest, `requires-python`, a committed lockfile, no metadata-carrying `setup.py`, and the hosted ruff pre-commit hook. |

Each stack ships its own assets, its own CI workflow, and its own reference
page. Two of them are **composition points into files core already wrote**:
`bash`, `cloudformation` and `python` merge hooks into
`.pre-commit-config.yaml`, and `typescript` and `python` merge an ecosystem
into `.github/dependabot.yml`. Both merges are `append_unique`, so a repo
that already has the entry is merged into rather than duplicated, and a
polyglot repository gets all of them in one file.

"CI runs the tests" is **not** `required` in either stack that has such a
rule, and that is a correction rather than an omission: recognising a test
invocation on a shell command line is the same undecidable judgement
`quality.ci-runs-precommit` was demoted for, and Python alone spells it
`pytest`, `tox`, `nox`, `make test`, `hatch run`, `pdm run`, `poetry run` and
`uv run`. `ts.ci-runs-tests` and `py.ci-runs-tests` are both `recommended`;
the decidable half — that a workflow triggered by both events exists at all —
is `quality.ci-workflow`, above, and that is `required`. **Severity follows
decidability** throughout: two rules were split rather than softened for it
(`quality.ci-workflow` / `quality.ci-runs-precommit`, and `ts.strict` /
`ts.strict-explicit`).

### Scaffolding a stack, and the rules it cannot reach

**`ccg-apply` converges in two passes, not one**, for every stack and for a
polyglot repository, starting from an empty one. The second pass exists
because the first one changes what the audit can see: core writes the
`.editorconfig` that
`bash.editorconfig-sh` needs before it will do anything but skip, core writes
the `.github/dependabot.yml` that `ts.dependabot` and `py.dependabot` merge
into, and the CloudFormation remedy writes a `*.sh`, which makes the
repository a Bash repository and loads a whole second manifest. Run it twice.

**`ccg-apply` now says so itself.** A pass that applied a remedy prints
`run ccg-apply again` before the re-audit and tells you to keep going until
the note stops appearing; a pass with nothing left to apply prints nothing,
and neither does a pass whose only remaining remedies cannot reach their
destination. Until this note existed the two-pass rule was discoverable only
by re-auditing and noticing that the answer had moved. The count is
deliberately not in the printed note — see the next paragraph but one for why
two is a statement about an empty repository.

After those two passes, **an empty repository seeded with `bash`,
`cloudformation` or `python` reaches zero `required` failures**, and so does a
polyglot repository combining them. TypeScript does not: `ts.test-runner` is
`required`, its remedy is `manual`, and no asset can satisfy it. That is
deliberate — the remedy would be to write `vitest` into `devDependencies`,
which desynchronises `package-lock.json` and breaks the `npm ci` in the
workflow the same scaffold just installed — but it does mean **a scaffolded
TypeScript repository rests at one required finding**, with
`remedy_available: false` and a detail saying what is missing.

**Every sentence above is measured on an EMPTY repository, and a repository
that brings its own `pyproject.toml` or `package.json` rests at required
findings the scaffold cannot reach, because `copy_asset` never overwrites.**
Two more fixtures in
[`tests/baseline-integration.test.sh`](tests/baseline-integration.test.sh)
measure that case. A Python repository holding its own `pyproject.toml` — the
majority shape for any existing project — rests at `py.ruff-config` and
`py.test-runner`, because on an empty repository both are satisfied as a side
effect of `py.pyproject` copying a whole file in, and neither has a remedy
that can edit a `pyproject.toml` that is already there. A CloudFormation
repository holding its own `.cfnlintrc` rests at `cfn.lintrc`, and `--force`
is the only thing that clears it. All of them report
`remedy_available: false`, so `ccg-apply` neither claims a fix it does not
have nor asks to be run again over a pass that would write nothing.

## Writing rules

[`baseline/SCHEMA.md`](baseline/SCHEMA.md) is the normative reference for the
manifest schema and the JSON contract: every `check.type` and `remedy.type`
with its required and optional fields, the `applies_when` keys, the
`{owner_repo}` and `{default_branch}` placeholders, the `origin` URL forms
the engine parses, and the `merge_asset` strategies. `validate_rules`
enforces it, so a rule that violates it fails the audit outright rather than
scoring green.

Four things the stack manifests taught, each written up where the next author
will hit it:

- **Prefer a structured query to a text match.** Every rule in this repository
  that reads YAML, JSON or TOML through `query`/`expect` was right the first
  time; the one that matches a free-form shell command line
  (`quality.ci-runs-precommit`) took six rounds and is `recommended` because
  of it. SCHEMA.md's *Negative assertions on plain text need a `command`
  check* section is the rule of thumb.
- **TOML is not YAML-with-a-different-suffix.** yq reads it completely and
  then refuses to *write* anything but a scalar, its `type` returns YAML tags
  rather than jq type names, and `merge_asset` cannot write a `.toml`
  destination at all on the pinned yq. All four constraints are measured on
  both yq versions in SCHEMA.md's *TOML targets* section, which is why eight
  of Python's thirteen rules are `command` checks running `jq` over
  `yq -o=json`.
- **A stack's composition points belong to a rule.** `ccg-apply` applies the
  remedies of *failing rules*, so a fragment in `assets/` that no rule owns is
  never written and nothing keeps it honest.
- **Categories.** Core spreads across `docs`, `quality`, `agent` and `github`;
  every stack rule so far is `quality`, because a stack rule is a quality gate
  on the code. There is nothing stopping a stack rule using another category —
  just no case for one yet.

## Known limitations

Three, all engine-shaped, all recorded rather than worked around:

- **Detection walks the tree; every check reads the root.** A monorepo whose
  `services/api/` is a fully compliant Python project detects as `python` and
  then fails almost every Python rule, because there is no `pyproject.toml` at
  the root. It misses the other way too: a `services/web/package.json` is not
  detected as TypeScript at all, because that detector is root-only like the
  checks. The workaround is one `ccg-audit --repo services/api` per project
  directory, plus one run at the root for the `docs`/`agent`/`github` rules.
  SCHEMA.md states it in full.
- **`copy_asset` never overwrites, so asset corrections do not propagate — and
  where the rule still passes, `--force` does not change that.** A repository
  scaffolded before an asset changed keeps its old copy forever. `ccg-apply`
  only applies the remedies of **failing** rules, so when the rule that owns
  the `copy_asset` asks only whether the file *exists* it passes and its remedy
  is never reached; `--force` lifts the never-overwrite guard but is never
  consulted, because nothing tried to write. Measured against a stale
  `.github/workflows/baseline.yml`: `quality.ci-workflow` passes, `ccg-apply
  --force` leaves the file byte-for-byte unchanged. The migration is to
  **delete the file and re-run `ccg-apply`**, which restores it byte-identical
  to the asset. This matters most for `assets/core/baseline.yml`, whose `SKIP=`
  list has grown twice as stacks landed: a repository scaffolded before those
  corrections runs the old list.
- **Where the rule tests the file's *content*, the same guard makes the rule
  unfixable, and there `--force` is the only fix.** Ten rules pair a
  `copy_asset` remedy with a content check — six of them `required`, including
  `cfn.lintrc`, `bash.semgrep-config` and `ts.eslint-config`, whose
  destinations are the names cfn-lint, semgrep and ESLint read and so cannot be
  renamed out of the way. On a repository that brought its own copy those rules
  fail, the remedy is reached, and it declines. They report
  `remedy_available: false` so nothing claims otherwise, but clearing them
  needs `ccg-apply --force` or a hand edit. See
  [`references/quality.md`](references/quality.md) for both directions.

## Development

```bash
bash tests/run-all.sh
```

Design and plans live in `docs/superpowers/`.
