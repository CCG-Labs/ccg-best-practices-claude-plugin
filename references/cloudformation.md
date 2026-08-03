# CloudFormation stack

`baseline/stacks/cloudformation.yaml` is loaded when `detect_stacks` reports
`cloudformation` — when the repository has a root `cloudformation/` or
`infrastructure/` directory, or when some `*.yaml`/`*.yml` outside the pruned
directories and whatever its `.ccgignore` names carries an
`AWSTemplateFormatVersion` key.

Six rules. Four say a file or a wiring exists and are read out of the
filesystem or out of YAML; one cannot be satisfied by `ccg-apply`, and one is
a judgement no file can answer.

| id | severity | asserts |
|---|---|---|
| `cfn.lint-script` | `required` | `scripts/ci/lint-cfn.sh` exists |
| `cfn.lintrc` | `required` | `.cfnlintrc` exists and declares at least one region |
| `cfn.precommit-hook` | `required` | a pre-commit hook runs the linter, with a `files:` scope |
| `cfn.ci-job` | `required` | a live step in a `push` + `pull_request` workflow runs the linter |
| `cfn.lint-script-self-test` | `recommended` | the self-test and its four fixtures exist |
| `cfn.nag-suppressions-justified` | `recommended` | `manual` — every cfn-nag suppression carries a justification that still holds |

## Severity follows decidability

The house rule the bash stack paid eight commits to learn, applied unchanged.
`cfn.lintrc` and `cfn.precommit-hook` are `file_matches` with a `query`: one
`yq` expression, one literal, no shell and nothing to invert. `cfn.lint-script`
is a `file_exists`. `cfn.ci-job` is the one `required` rule whose check matches
text, and it is `required` for the same reason `bash.ci-job` is: the target is
`scripts/ci/lint-cfn.sh`, a path with a slash and an extension that nothing
else in a workflow is called, not a bare command name that appears in prose
and job names.

The two that are not `required` are not judgement calls about importance.
`cfn.lint-script-self-test` is perfectly decidable and `ccg-apply` simply
cannot satisfy it. `cfn.nag-suppressions-justified` is a `manual` check, which
is never scored at all.

## What each rule does not assert

### `cfn.lintrc`, and the placeholder that has no companion rule

**The rule asserts that some region is declared, not that it is the right
one.** `.cfnlintrc` ships as `regions: [us-east-1]`, so a repository that
deploys to `eu-west-2` and never opened the file is linted against the wrong
service catalogue and told it is clean.

That is the same shape as `docs.security-policy-configured`, which the task
brief points at — and **no companion rule is added, deliberately.** The reason
is that the two placeholders are not alike in the one way that matters:

- `assets/core/SECURITY.md` carries the literal token `REPO_NAME`. No real
  repository is called that, so "does this file still contain REPO_NAME" is a
  decidable question with no false positives, and
  `docs.security-policy-configured` asks exactly it.
- `.cfnlintrc` carries `us-east-1`, which is a **real, common, correct
  value** — and cfn-lint's own default besides. An unedited file and a
  repository that genuinely deploys to us-east-1 are byte-identical. A rule
  spelled "the region must not be us-east-1" would report the commonest
  correct configuration in AWS as a violation, at `required` severity, which
  is a worse failure than the one it is trying to catch.

Two sentinels were considered and rejected for being worse than nothing. A
magic comment (`# EDIT ME`) goes green when somebody deletes the comment
without touching the regions and red when somebody edits the regions and keeps
the comment — it measures tidiness, not configuration. A second `manual` rule
would report on every CloudFormation repository forever, including the ones
that are right, which is how a report full of `manual` lines stops being read.

What is done instead, in three places that cost nothing:

- the shipped `assets/cloudformation/cfnlintrc` leads with **EDIT `regions`
  BEFORE YOU TRUST A GREEN RUN** and says why;
- `cfn.lintrc`'s rationale, which is what an operator reads next to the
  finding, states that cfn-lint validates against the listed regions and no
  others;
- this section.

**A typo is not part of the residual.** A region name cfn-lint does not
recognise is not silently ignored: measured on 1.53.3, an unsupported region
in the config makes cfn-lint exit 32 with `Regions [...] are unsupported`, so
the lint job goes red. The residual is exactly and only "a valid region that
is not this repository's".

**A missing `.cfnlintrc` is the failure this rule is `required` for.**
Measured on cfn-lint 1.53.3: `cfn-lint --config-file` pointed at a path that
does not exist prints nothing and exits 0. The scaffolded
`scripts/ci/lint-cfn.sh` refuses to run in that state — see the exit contract
below — but a repository that never had the file at all would otherwise be
linted against a default catalogue and reported clean.

### `cfn.precommit-hook`

**It asserts that a scope exists, not that the scope is the shipped regex.**
The fragment ships `files: ^(cloudformation|infrastructure)/.*\.(yaml|yml)$` —
`detect_stacks`' own two directory names — but a repository whose templates
live in `deploy/` or `stacks/` is equally compliant, and a `required` rule
demanding one exact string would report it red. What matters is that *some*
scope is set: an unscoped `local` hook hands `lint-cfn.sh` every changed file,
so cfn-lint is given `.pre-commit-config.yaml` and the commit fails for a
reason that has nothing to do with CloudFormation.

**The narrow default has a residual, in the pass direction.** A repository
detected by an `AWSTemplateFormatVersion` key somewhere outside those two
directories gets a hook whose `files:` matches nothing, and pre-commit reports
that as a skip rather than an error — a hook that is installed, green, and
inert. It is the *second* thing in this stack that a scaffold gets right only
if a human reads it, alongside `regions`. Widening the shipped default to
`\.(yaml|yml)$` is not the fix: that hands every workflow file and
`.pre-commit-config.yaml` itself to cfn-lint, which rejects them for having no
`Resources` section, and the usual response to a hook that fails on unrelated
files is to delete the hook.

`entry` is matched rather than compared, so `bash scripts/ci/lint-cfn.sh` and
`./scripts/ci/lint-cfn.sh` are accepted. **The match is anchored to the start
of the string**, because pre-commit runs `entry` as a command and appends the
file list, so the script has to *be* the command. Unanchored,
`entry: echo scripts/ci/lint-cfn.sh` passes a `required` rule while linting
nothing.

**There is no `require_serial`, and that is measured rather than assumed.**
The bash stack sets it because ShellCheck resolves a `source` only against
files it was handed, so pre-commit partitioning the file list produces SC1091
on scripts with nothing wrong with them — a wrong verdict, not a slow run.
cfn-lint has no equivalent: it resolves no cross-file reference, and a local
nested-stack `TemplateURL` raises `W3002` whether or not the child template is
in the same invocation. Measured on 1.53.3 over this stack's own fixtures,
linting them split one per invocation yields exactly the verdicts the single
whole-list invocation does. cfn-nag is per-file by construction —
`--input-path` takes one path.

### `cfn.ci-job`

**It does not assert which files the job is given.** The compliance bar says
"over every tracked template", and no static scan can decide that an argument
list is that set — `scripts/ci/lint-cfn.sh one-template.yaml` passes. The
shipped workflow does the right thing; the rule only asserts the job exists
and runs.

The invocation must be in **command position** in a live step's `run:`, so
these read as red and each has a negative control in
`tests/baseline-cloudformation.test.sh`, because a widening that no control
names is a widening nothing can catch:

| shape | verdict | the widening it defends against |
|---|---|---|
| `echo "TODO: wire up scripts/ci/lint-cfn.sh one day"` | **fail** | dropping the command-position anchor |
| the path inside a `#` comment in a `run:` block | **fail** | the same anchor, with leading text on the line |
| the invocation in a step marked `if: false` | **fail** | dropping the literal-`false` filter |
| a real invocation in a `push`-only workflow | **fail** | dropping the both-triggers requirement |
| triggers in one workflow file, the invocation in another | **fail** | reading the two files independently |

`bash`, `sh`, `sudo` and a leading `./` are accepted in front of the path.

### `cfn.lint-script-self-test`

**`ccg-apply` cannot satisfy this one,** for the tooling reason the bash stack
recorded: a self-test needs five files — the script and the four templates it
lints — and they must land together or the self-test is broken in a new way.
`copy_asset` takes a single `src` and the engine has no `copy_tree`. A
`manual` remedy naming the source directory is the honest shape;
`recommended` is what keeps it from blocking anything meanwhile.

**All four fixtures are listed, and the two `only-*` ones are the point.**
`lint-cfn.sh` aggregates two tools into one exit status, and
`testdata/cfn/bad.yaml` trips both of them — so `bad.yaml fails` stays green
with either leg contributing nothing at all. A rule that asserted only the
script's presence would accept a repository whose self-test cannot tell which
leg is dead.

## What the two tools return, measured

Both numbers below were measured against cfn-lint 1.53.3 and cfn-nag 0.8.10,
because "exits non-zero on findings" is an assumption this project has already
been burned by once: `semgrep scan` does not, and for the lifetime of the
ported bash linter seven house rules gated nothing.

| tool | on a clean template | on findings |
|---|---|---|
| `cfn-lint` | `0` | a **bit field**: `2` error, `4` warning, `8` informational, `32` a config problem such as an unsupported region, OR-ed together |
| `cfn_nag_scan --fail-on-warnings` | `0` | the **count of violations** — `1` for one warning, `3` for `bad.yaml`'s one failure and two warnings |
| `cfn_nag_scan` *without* the flag | `0` | `0` when every finding is a warning |

Two things follow, and both are wired into the shipped script.

**`--fail-on-warnings` is cfn-nag's `--error`.** Without it a template whose
only findings are `W` rules — which is most of what cfn-nag has to say about a
security group — exits 0, so the leg runs, prints its findings, and reports
success. `testdata/cfn/only-cfn-nag.yaml` is a warning-only template precisely
so that dropping the flag turns exactly one self-test assertion red.

**cfn-nag's status is a count, not a 1,** so `lint-cfn.sh` normalises it
rather than propagating it. A caller that tested `[ $? -eq 1 ]` would read
`bad.yaml`'s `3` as something other than a finding.

### Each `only-*` fixture is clean to the other tool, and that is measured

The whole value of the two single-tool fixtures is the *cross*-cleanliness:
`only-cfn-lint.yaml` must be clean to cfn-nag, or the assertion named "a
cfn-lint-only violation fails" passes because cfn-nag failed it, and the
cfn-lint leg can die unnoticed. That is the `semgrep scan --error` defect
again, one layer further in — in the fixture built to prevent it.

Stating the property in a comment does not hold it. `lint-cfn.sh` aggregates
two tools into **one** exit status, so no assertion on that status can say
which leg produced it. Reproduced end to end: make `only-cfn-lint.yaml` also
trip cfn-nag and change `cfn-lint … || status=1` to `|| true`, and the shipped
self-test still reports `PASS: a cfn-lint-only violation fails`.

So the four numbers are measured directly against the tools, not through the
script, and all four are in one expectation because only the pair discriminates:

| | cfn-lint | `cfn_nag_scan --fail-on-warnings` |
|---|---|---|
| `only-cfn-lint.yaml` | **2** | **0** |
| `only-cfn-nag.yaml` | **0** | **1** |

The diagonal is what makes each leg observable; the anti-diagonal is what
stops the diagonal being satisfied by two fixtures that trip nothing at all.

### The exit contract `scripts/ci/lint-cfn.sh` publishes

`0` clean, `1` findings, `2` usage error, **`3` the configured lint could not
be run.** `3` exists for the same reason the bash linter's does: "nothing was
checked" and "nothing was found" must never look alike to whatever reads the
status. Two states reach it — a tool that is not installed, and a missing
`.cfnlintrc`. The second is not defensiveness; it is the direct consequence of
`cfn-lint --config-file <missing>` exiting 0 in silence.

## Findings against already-deployed infrastructure

This is the section `cfn.nag-suppressions-justified` points at, and it is the
whole content of that rule.

A cfn-nag finding against a resource that is **already live** is suppressed
with an inline `Metadata.cfn_nag.rules_to_suppress` entry **and a
justification**, not silently fixed as a side effect of a lint rollout.
Changing live infrastructure is a separate, deliberate project with its own
review and its own change window. **New or changed resources must pass
clean** — that half is not negotiable, and it is what keeps the gate credible.

```yaml
Resources:
  LegacyBucket:
    Type: AWS::S3::Bucket
    Metadata:
      cfn_nag:
        rules_to_suppress:
          - id: W35
            reason: >-
              Access logging is off on this bucket in production and has been
              since 2023. Turning it on is a separate change with its own
              review; tracked in INFRA-412.
```

**Why this is a `manual` check and not a `command` one.** Half of it is
decidable — whether every `rules_to_suppress` entry carries a non-empty
`reason` — and the first draft of this page claimed cfn-nag already enforced
that. It does not. **Measured on cfn-nag 0.8.10, a suppression with no
`reason` at all still suppresses the finding**, and the tool's output and exit
status are identical to the same template with a reason written out. So the
presence check is genuinely available, and it is deliberately not made here:

- it would score green on `reason: x`, which is the silently-green shape this
  baseline exists to prevent, and the operator it would help is the one
  already being asked to read every suppression;
- the plan's rule table has six rows and none is that rule. Inventing a
  seventh against a spec nobody reviewed is how a baseline acquires
  requirements its author cannot defend — the same call
  `references/bash.md` records against the unported `PostToolUse` line. It is
  recorded here, with the measurement, as a candidate for a later task.

What is left for a rule to say — and what this one says — is whether the
reason is *true*. "This resource is already deployed and changing it is a
separate project" is either a fact about production or an excuse, and the
difference is invisible from the file.

The rule reports `manual` on every repository — never pass, never fail, never
counted in the score — so it costs a line in a report and blocks nothing.

## The CI job's name, and live branch protection

The bar this stack was ported from says the lint job's name is *intended* to
become a required status check on the default branch, that enabling it is a
deliberate, human-confirmed operational step, and that a file-based audit must
neither query live branch protection nor treat its absence as a compliance
gap.

**No rule in this stack reads the network at all** — every check here is
`file_exists`, `file_matches`, `command`, or `manual`, and none of the
`command` checks shells out to `gh`. `cfn.ci-job` asserts only that the
workflow exists and runs the linter, which is decidable from the files.
`baseline/core.yaml`'s `gh.branch-protection`, `gh.linear-history` and
`gh.no-force-push` do query live protection, but they are `github`-category
rules gated on `applies_when: {remote: github, online: true}`, none of them
has an automatic remedy, and none of them is part of this stack. The ported
instruction holds exactly as written.

## Scaffolding this stack makes the repository a Bash repository too

`ccg-apply` on a CloudFormation repository writes `scripts/ci/lint-cfn.sh`,
and `detect_stacks` reports `bash` for any repository holding a `*.sh` file.
So the audit *after* the first apply loads `baseline/stacks/bash.yaml` as
well, and four `required` bash rules that were not in scope a minute earlier
are now failing.

**That is correct rather than a defect,** and it is why this stack's shell
assets are held to the bash stack's bar: `assets/cloudformation/lint-cfn.sh`
and its self-test are ShellCheck-clean and `shfmt -d -i 2 -ci`-clean, so the
second `ccg-apply` — which scaffolds the bash stack — leaves a repository that
passes both. The repository really does now contain shell that somebody has to
maintain, and the alternative is a linter script that nothing lints.

It does mean the honest headline for this stack is **two `ccg-apply` passes**,
not one: the first clears every `required` CloudFormation rule, the second
clears the Bash rules the first one created.

## Where this differs from the ported material

The source is the personal `quality-baseline` skill. Four changes, all of them
recorded, including the requirement that is deliberately not ported.

### `cfn_nag_scan` keeps `--fail-on-warnings`; `cfn-lint` gains a guarded config

The ported script already passed `--fail-on-warnings`, and measurement says it
was right to: without it the whole cfn-nag leg is decorative for
warning-only templates. What the port adds is the fixture that would *notice*
if it were removed. The source's `testdata/cfn/bad.yaml` trips only cfn-nag —
so its self-test's two assertions could not distinguish a dead cfn-lint leg
from a live one at all, the same structural hole that hid the bash stack's
missing `--error`.

This port ships four templates instead of two: `good.yaml`, `bad.yaml` (both
tools), `only-cfn-lint.yaml`, and `only-cfn-nag.yaml` (warnings only). Each
leg now has exactly one assertion that goes red when it dies.

### A missing `.cfnlintrc` is exit 3 rather than a clean run

The ported script passed `--config-file "$REPO_ROOT/.cfnlintrc"` and did not
check that the file was there. Measured: cfn-lint accepts a nonexistent
`--config-file` silently and exits 0. The port adds a preflight.

### The tool preflight, and exit status 3

Ported from the bash stack rather than from the source skill. Without it, a
machine without cfn-lint runs `cfn-lint: command not found`, which `set -e`
and `|| status=1` turn into a plain finding — "nothing was checked" reported
as "something was found", which is the mirror image of the vacuous green and
just as misleading.

### The source bar's third wiring requirement is not ported

The skill this stack came from lists a third item under "Required wiring":

> `.claude/settings.json` must include a `PostToolUse` hook that runs
> `scripts/ci/lint-cfn.sh` (warn-only, non-blocking) against any
> CloudFormation template touched by `Edit` or `Write`.

**No rule here asserts it,** for the reasons `references/bash.md` records
against the identical line in the bash bar: the plan's rule table has six rows
and none covers it; the hook would run repo-supplied code from an agent
session; and "warn-only, non-blocking" is not decidable from the file, because
whether a `PostToolUse` hook blocks depends on its exit status at run time. It
is recorded here rather than dropped.

## Dependabot has no CloudFormation ecosystem

The shared task text specifies two composition points per stack, one of them a
`dependabot-fragment.yml`. Dependabot has no `cloudformation` ecosystem, and
the two tools this stack pins are pinned inside its own workflow — cfn-lint by
a `pip install cfn-lint==1.53.3` line and cfn-nag by
`gem install cfn-nag -v 0.8.10`, neither of which is a manifest Dependabot
reads. The `uses:` refs in that workflow are already covered by core's
`github-actions` ecosystem. No fragment is shipped, and this stack's
`merge_asset` evidence comes from the pre-commit composition point alone —
which is where the interesting case is anyway.

## The `repo: local` namespace, shared with the bash stack

`cfn.precommit-hook`'s remedy is `append_unique` over `.repos`, keyed on
`repo`, with `subkeys: {hooks: id}` — the same shape `bash.precommit-hook`
uses, into the same element, because `repo: local` is the only spelling
pre-commit has for a hook that runs a script out of the repository.

**This is the collision the engine's task-4b rewrite was for, and it is now
real rather than hypothetical.** For as long as `append_unique` skipped an
element whose key already matched, whichever of the two stacks merged second
would have contributed nothing at all while its remedy printed success and
exited 0. `tests/baseline-cloudformation.test.sh` applies both remedies in
**both orders** and asserts the merged config carries both hooks in one
`local` block, that each stack's own rule is satisfied afterwards, and that a
third merge in either order changes no byte.

`subkeys: {hooks: id}` is what makes the shared element safe: it tells the
engine that a hook is identified by its `id`, so a repository that has added
`verbose: true` to its copy of `lint-cfn` keeps that and has the fragment's
own fields merged over the top, rather than collecting a second `lint-cfn`
hook beside the first. Without the line the engine refuses the merge rather
than guess; `baseline/SCHEMA.md` is the normative statement.

## Core's Baseline job already skips this hook

`assets/core/baseline.yml` runs
`SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format pre-commit run --all-files …`, and `lint-cfn` was put
in that list by the bash task, ahead of this one, for the reason
`references/bash.md` sets out at length: core's Baseline job installs
pre-commit and nothing else, and a project-local hook that shells out to a
stack's toolchain would turn it red in every repository the stack is added to.
The gate is not lost, it moves — `.github/workflows/cfn-lint.yml` installs
cfn-lint and cfn-nag and runs the same script over the same files, and a
developer running `pre-commit run` locally sets no `SKIP` and gets the real
hook.

`tests/docs-claims.test.sh` derives that guard from the filesystem: every
`repo: local` hook id across `assets/*/precommit-fragment.yaml` must appear in
core's `SKIP` list. This stack's fragment joined the guarded set on the commit
that added it.

## Tool versions

Pinned in `assets/cloudformation/lint-workflow.yml`.

| tool | version | how |
|---|---|---|
| cfn-lint | 1.53.3 | `pip install cfn-lint==1.53.3` |
| cfn-nag | 0.8.10 | `gem install cfn-nag -v 0.8.10`, on the runner's system Ruby |

Both are pinned because cfn-lint's findings change between minor versions as
AWS publishes new resource schemas: an unpinned install turns a green pull
request red on a day nobody touched the templates. The versions match the ones
the ported bar names.
