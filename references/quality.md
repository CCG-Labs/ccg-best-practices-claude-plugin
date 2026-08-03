# Quality category

Background for the `quality.*` rules in `baseline/core.yaml`, in more depth
than a `rationale` field allows. See `baseline/SCHEMA.md` for the rule and
check-type reference; this file is prose, not spec.

## The five CI hygiene rules

`quality.ci-workflow`, `quality.ci-runs-precommit`, `quality.ci-permissions`,
`quality.actions-sha-pinned` and `quality.no-static-aws-keys` all look at
`.github/workflows/`. Only the first has no `applies_when` — it is the one
that notices the directory is missing. The other four inspect what is in the
workflows and so are gated on
`applies_when: {path_exists: .github/workflows}`, so a repo with no CI
collects exactly one finding about that rather than five cascading ones about
the contents of workflows that do not exist.

All five also restrict their search to files named `*.yml`/`*.yaml`
directly under `.github/workflows/` (`find ... -maxdepth 1 -type f \(
-name "*.yml" -o -name "*.yaml" \)`), because that is exactly what GitHub
itself treats as a workflow — never a nested path, never a non-YAML file.
An earlier version scanned the whole directory with a bare `grep -r`,
which meant a colocated `.github/workflows/README.md` documenting the
policy ("never set `AWS_SECRET_ACCESS_KEY` here") tripped
`quality.no-static-aws-keys` on its own documentation, a README with no
`permissions:` word in it tripped `quality.ci-permissions`, and a
workflows directory holding only a README reported `quality.ci-workflow:
pass` — the repo looked like it had CI when it had none at all. Scoping the
`find` to real workflow files fixes all three at once.

### `quality.ci-workflow` and `quality.ci-runs-precommit`: the split

These were one rule for five review rounds, and the split is the answer to
what those rounds measured. **The severity follows what is decidable.**

| rule | severity | asserts |
|---|---|---|
| `quality.ci-workflow` | `required` | a workflow exists under `.github/workflows/` and is triggered by **both** `push` and `pull_request` |
| `quality.ci-runs-precommit` | `recommended` | a live step in such a workflow actually **invokes** this repository's pre-commit hooks |

The first is parsed out of YAML. It is exact, and across every round of
review it never once gave a wrong answer.

The second is a textual judgement about shell command lines, and it **traded
error direction on every single round**: `if: false` wrongly accepted, then
the module form and reusable-workflow callers wrongly rejected, then `just`
wrongly accepted behind one option token, then `--python 3.12` wrongly
rejected. Each fix was correct, and each revealed the next. There is no
reason to believe any particular iteration is the last one, so the assertion
lives at `recommended`, where a wrong answer costs a line in a report instead
of a blocked merge. That is the right price for a claim nobody can make
exactly, and it is the whole argument for the split.

Both rules require the triggers and the content to come from the **same**
file, so a repository cannot satisfy either by pairing a trigger-only
workflow with a hook-running one that never fires.
`quality.ci-runs-precommit` is vacuously true when no workflow has both
triggers — that is `quality.ci-workflow`'s finding, and one problem should
produce one finding.

#### What `quality.ci-workflow` does not assert

**It says nothing about what the workflow does.** A workflow whose only step
is `echo hello` satisfies it. So does one that runs a full test suite, and so
does one that runs nothing this baseline cares about. It asserts that CI
exists and fires on both events that matter, and a reader who takes a green
as "my checks run" is worse off than one who knows it is not being claimed.

It also does not assert that this project's **tests** run. "CI runs the
tests" is a **per-stack** `required` rule in `baseline/stacks/<stack>.yaml`,
where the manifest knows what the tests are and can ship a workflow that runs
them.

Both triggers, not either one. A workflow wired to `push` only never sees a
pull request from a fork branch — the one class of change that arrives from
outside the team.

**And it has two residuals of its own**, in both directions. Its parse is
exact; what "exact" does not buy is any knowledge of the world the triggers
describe. Both are measured in `tests/baseline-core.test.sh`, in the trigger
matrix beside the rule's other assertions.

- **Passes anyway: a trigger that can never fire.** `push:` and
  `pull_request:` both filtered to `branches: [no-such-branch]` is a
  `required` **green** over CI that will never run. Whether a branch or path
  filter can ever match is no more decidable here than it is for the
  companion rule.
- **Fails anyway: a pull-request-shaped event that is not spelt
  `pull_request`.** `push:` plus `pull_request_target:`, and `push:` plus
  `merge_group:`, both **fail**. For `pull_request_target` that is
  defensible rather than accidental — it runs with the base repository's
  secrets and read-write token, so accepting it as a substitute would bless
  the riskier of the two events; the fix is to add `pull_request:` alongside
  it. For `merge_group:` it is a genuine gap: a repository using a merge
  queue takes a `required` red for a configuration that does check every
  change. Adding it is a one-token edit to the `jq` expression plus a line in
  the trigger matrix, and it is recorded rather than done because widening
  what a `required` rule accepts is the change this whole rule spent five
  rounds learning to make deliberately.

#### What `quality.ci-runs-precommit` is for

`.pre-commit-config.yaml` is itself part of this baseline — gitleaks,
`check-yaml`, `check-json`, `check-executables-have-shebangs`, and the
whitespace fixers — and hooks run only for contributors who ran
`pre-commit install`, which is nobody by default and no bot ever. A workflow
that runs them turns that config from a suggestion into something a pull
request cannot get past. Everything from here to the end of this section
describes **that** rule's matcher.

#### How it got here

The first version asserted only that a workflow file existed, with a `manual`
remedy, and had to be `recommended` to keep the baseline's headline claim
true: an empty git repo plus one `ccg-apply` must leave zero `required`
failures, and a `required` rule the tool cannot satisfy makes every
scaffolded repo exit 1 on the day it is created.

The alternative rejected at the time was "invent an `assets/core/` workflow
and keep the rule `required`", on the grounds that the only CI a
stack-independent manifest can write is one that runs pre-commit, which was
not what the rule's rationale claimed — so scaffolding it would have made a
`required` rule permanently green on repos whose tests never run. That
objection was to the **pairing**, not to the workflow, and shipping the asset
alongside a narrowed claim answered it.

What the narrowed claim then ran into is the thing the split fixes. Five
rounds of review each found the matcher wrong in the opposite direction from
the last, and the cost of being wrong was set by the severity, not by the
size of the mistake: at `required`, `--python 3.12` reading as red is a
blocked merge on a repository doing exactly the right thing. Separating the
decidable assertion from the undecidable one lets each carry the severity it
has earned, which no amount of further work on one regex could have done.

#### `assets/core/baseline.yml`, and the three rules it activates

The remedy is a `copy_asset` of `assets/core/baseline.yml` to
`.github/workflows/baseline.yml`. Scaffolding a workflow is not a free
action: it makes `.github/workflows/` exist, which satisfies the
`applies_when: {path_exists: .github/workflows}` gate on
`quality.ci-permissions`, `quality.actions-sha-pinned` and
`quality.no-static-aws-keys` — three `required` rules that then run against
an asset this repository's own test suite cannot execute. A mistake in it is
a red CI in every client repo on the day it is scaffolded.

So the asset is written to their standard and measured against them:

- a top-level `permissions: {contents: read}` block, so no job inherits the
  org default `GITHUB_TOKEN` scope and nothing anywhere grants `write-all`;
- every `uses:` pinned to a full 40-character commit SHA with the tag in a
  trailing comment (`actions/checkout` and `actions/setup-python`);
- no credentials of any kind, static AWS keys included.

`tests/baseline-core.test.sh` copies the shipped asset into a fixture's
`.github/workflows/` and asserts all three pass against it, plus
`quality.ci-workflow` itself. The fixture is built by copying the asset
rather than by hand, so it cannot drift from what `ccg-apply` writes. This
repository also complies by applying that same remedy to itself:
`.github/workflows/baseline.yml` here is byte-identical to the asset, and a
test asserts it, so an edit that would break a client repo breaks this repo's
CI in the same push.

Two smaller decisions in the asset. Neither trigger carries a `branches:`
filter, because `branches: [main]` is silently inert on a repository whose
default branch is not `main` — a workflow that looks configured and never
runs, which is the same class of bug the `{default_branch}` placeholder
exists to fix for the `gh.*` rules. And `actions/setup-python` is used rather
than the runner's system Python, because `pip install` into a
PEP 668 externally-managed system interpreter fails on current Ubuntu runner
images.

#### What the check looks at

The workflow is parsed, not grepped, for its triggers: `yq -o=json` then a
`jq` expression that accepts `on:` as either a mapping (`push:` /
`pull_request:` keys) or a sequence (`[push, pull_request]`), and rejects a
bare string. Measured with mikefarah `yq` v4, the `on` key survives as the
string `"on"` rather than being coerced to a YAML 1.1 boolean; the check
falls back to `.["true"]` anyway, so a future parser change cannot turn it
into a silent "no triggers".

#### Mentioning pre-commit is not running it

The first version of this check greped the whole workflow file for
`pre-commit run`, and **that was a false green on a `required` rule**. All of
these passed while running no hook at all: a workflow or job or step called
`name: pre-commit run`; an `env:` value holding
`pre-commit run --all-files`; `run: echo "we should add pre-commit run
someday"`; and a job gated `if: false` whose step really did run the hooks.

The check now extracts step `run:` and `uses:` values with `jq` from the
parsed workflow — a `name:`, an `env:` value and a job key are not commands
and are never looked at — and requires the words in **command position**: at
the start of a line or immediately after a shell operator, which is what
separates a real invocation from the `echo` above. Comment lines never reach
it, because the parse discards them.

A job or step disabled with `if: false` (the boolean, or the string) is
dropped before extraction. That is the same principle
`quality.actions-sha-pinned` applies to a commented-out `uses:`: GitHub never
runs it, so it is not a dependency and it is not a hook run. A
commented-out step and an `if: false` step are the same object in different
syntax, and a `required` rule must not be satisfied by either. There is one
fixture per case under `tests/testdata/baseline/ci-precommit-*`.

One implementation note worth keeping, because it cost a red test: the `if:`
values are read as `.value.if`, **not** `(.value.if? // null)`. jq's `//`
discards `false` as well as `null`, so the guarded form turned the one value
being looked for into "no `if:` at all" and let the disabled job straight
back through. Same trap `baseline/SCHEMA.md` records for an unquoted
`expect: false`.

#### Which invocations count

The list is explicit, and each entry is a decision rather than whatever a
regex happened to admit:

| Accepted | Why |
|---|---|
| `pre-commit run …` | the console script |
| `python -m pre_commit run …` (`python3`, `py`) | a `pip install` does not always put the console script on PATH — a `--user` install, some CI images. Note the module is `pre_commit` with an **underscore** while the command is `pre-commit` with a **hyphen**: one pattern does not cover both by accident, and the module form used to fail this `required` rule on repositories that genuinely ran the hooks |
| one leading runner out of `uv run`, `uv tool run`, `uvx`, `poetry run`, `pipenv run`, `pipx run`, `pdm run`, `hatch run`, `rye run` | an explicit list; `make`, `npm run`, `tox`, `nox` and `just` are excluded because they name a target, not a command |
| …and that runner may carry its own options first — and an option's value, **which must itself name pre-commit** | `uv run --frozen pre-commit run` is the ordinary CI spelling (`--frozen` skips re-locking) and every one of those measured `fail` before option tolerance. Both idioms that need a *value* — `pipx run --spec pre-commit pre-commit run`, `uvx --from pre-commit pre-commit run` — name pre-commit itself as that value, so the slot is a pre-commit package spec — the name, optionally pinned (`pre-commit==3.7.1`, `pre-commit@3.7.1`) — rather than an arbitrary word |
| …and any of the above may carry a leading `NAME=value` environment prefix, or the `env NAME=value …` spelling | `SKIP=no-commit-to-branch pre-commit run --all-files` is **pre-commit's own documented way** to skip a hook in CI. Leaving it red would fail a repository for following upstream's instructions. `env …` is accepted because it fell out of the same pattern for one optional group; a quoted value containing a space (`SKIP="a b" …`) does not, and is listed as unrecognised below |

**The criterion, stated structurally.** Every token between the start of the
command and `pre-commit` itself must be one of exactly four things: an
assignment (contains `=`), an option (starts with `-`), an option's value
(must name `pre-commit`), or a listed wrapper. **No slot accepts an arbitrary
word**, so the workflow text can never name some other command. That is what
excludes `make lint`, `npm run pre-commit run`, `tox run pre-commit run`,
`nox -s pre-commit` and `just pre-commit run`: those name a **target**, and a
target's name says nothing about what it runs. Adding a genuine runner is a
one-token edit to the list plus a line in the spelling matrix.

That wording is exact on purpose, because the wording it replaces was not.
"The wrapper's next non-option argument is the command" was **false** for as
long as an option could take any value, and it sat in this file describing
behaviour that had already stopped matching it: one option token in front
re-admitted `poetry run echo pre-commit run` — the negative control written
to forbid precisely that — and `poetry run --no-root just pre-commit run`, a
pinned rejection. On a `required` rule that is a false *accept*: a workflow
that never runs the hooks satisfying a CI gate. Constraining the value slot to
a pre-commit package spec makes the criterion hold by construction instead.

Measured, all still failing and all in the matrix as rejections:
`poetry run --no-root make lint`, `pipx run --spec pre-commit make lint`,
`uv run --frozen make lint`, `uv run --frozen echo pre-commit run`,
`poetry run --no-root echo pre-commit run`,
`poetry run --no-root just pre-commit run`,
`uv run --frozen make pre-commit run`, `FOO=bar make lint`,
`FOO=bar poetry run make lint`.

**Each widening needs its own negative control to be testable at all**, and
this is worth stating rather than rediscovering, because it has now been
rediscovered three times. A regex that starts accepting *more* cannot be
caught by cases that were already rejected for an unrelated reason:

| widening | invisible until |
|---|---|
| the option-value slot takes any token | `uv run --frozen echo pre-commit run` — it needs an OPTION token, which `poetry run echo pre-commit run` has not got, so that control cannot detect this widening and pairing them was the fourth instance of this class |
| that slot may repeat | `pipx run --spec pre-commit pre-commit pre-commit run` |
| that slot takes any hyphenated word | `uv run --frozen my-script pre-commit run` |
| `npm`/`tox`/`nox`/`make` join the wrapper list | `npm run pre-commit run`, `tox run pre-commit run` |

The older controls could not discriminate the last one: `npm run pre-commit`
and `tox -e lint` have no `run` subcommand, so they fail with or without the
widening. **A control must contain the words the widening would newly admit,
or it is decoration.** It is the same class of hole as a documented spelling
with no matrix case: the assertion exists, it just cannot fail.

`tests/baseline-core.test.sh` runs this rule's own `cmd`, straight out of the
manifest, over every spelling named in this section, accepted and rejected
alike — one case per spelling, deliberately not folded into a single fixture,
because the rule passes when **any** step matches and a combined fixture
would stay green with only one spelling still recognised. Keep the table and
the matrix in step: `py -m pre_commit run` was documented as accepted with no
case behind it, and deleting `py` support was a **silent no-op** across the
entire suite.

#### What it cannot decide, and passes anyway

Green, but the hooks may not run on a given change. Each bullet is pinned by
a measured case so the gap cannot widen or close unnoticed; the **mechanism
differs and is named per bullet**, because "each has a fixture" has been
written in this file twice when it was not true. The first two are not
statically decidable. The third is a deliberate limit on what the rule
asserts, and part of it *is* decidable.

- **`paths:` / `branches:` filters.** *(undecidable)* A workflow with both
  triggers that genuinely runs pre-commit, but filters every trigger to
  `paths: ["docs/**"]`, runs the hooks on almost nothing and still passes.
  Fixture: `ci-precommit-paths-filtered`.
- **Arbitrary `if:` expressions.** *(undecidable)* Only the literal `false`
  is recognised; `if: ${{ github.event_name == 'schedule' }}` is not
  evaluated. Fixture: `ci-precommit-if-expression`.
- **Invocation is not gating.** *(deliberate)* The rule asserts that a live
  step *invokes* the hooks, not that a hook failure can fail the job.
  `pre-commit run --all-files || true`, `echo $(pre-commit run)` and a step
  carrying `continue-on-error: true` all pass, and none of them will ever
  block a pull request. `|| true` and `set +e` are undecidable in general,
  but `continue-on-error: true` is perfectly decidable and is still not
  filtered: narrowing this rule from invocation to gating would change what
  it claims rather than fix a bug, and quietly widening what a `required`
  rule rejects turns a client's green red without warning. Gating belongs in
  its own rule. **No fixture** — pinned in the spelling matrix and in
  `tests/docs-claims.test.sh`.

#### What it does not recognise, and fails anyway

The more expensive direction — a repository that really does run the hooks
reads as red. It is survivable only because this rule is `recommended`: every
item below was a **blocked merge** while the assertion sat at `required`, and
is now a line in a report.

- **Reusable workflows.** A job whose entire work is `uses:` another
  workflow — `jobs.hooks.uses: ./.github/workflows/hooks.yml` — is not
  followed, and the callee may live in a **different repository**, so no
  static scan can follow it. The callee also cannot satisfy the rule on its
  own, because a reusable workflow is triggered by `workflow_call` and has no
  `push` or `pull_request` trigger. Fixture:
  `ci-precommit-reusable-caller`, which asserts the **fail** so the false
  negative is pinned rather than merely described.

  **What to do about it.** Either add a direct `run: pre-commit run
  --all-files` step to the calling workflow, or give the callee its own
  `push:` and `pull_request:` triggers alongside `workflow_call:` so it
  satisfies the rule in its own right. Both are one-line changes, and both
  leave the workflow doing what it already did.
- **A runner option whose value is not a pre-commit spec.**
  `uv run --python 3.12 pre-commit run`,
  `uvx --from pre-commit --python 3.12 pre-commit run`,
  `poetry run --directory subdir pre-commit run`, and
  `pipx run --spec 'pre-commit[toml]' pre-commit run` all read as red. This
  is the direct and deliberate cost of the constraint in the table above: the
  value slot accepts only a pre-commit package spec, which is what makes the
  criterion structural, and the price is that `--python`, `--directory` and
  a quoted extras spec are not recognised. Widening the slot to accept any
  word is exactly the change that produced a false **accept**
  (`poetry run echo pre-commit run` passing), so it is not the fix. All four
  are matrix rejections, so the limitation is pinned rather than described.
- **An unrecognised invocation.** A wrapper outside the accepted list, or a
  shape this pattern does not model at all: a path-qualified command
  (`.venv/bin/pre-commit run`), `bash -c '…'`, `xargs`, a
  `if …; then pre-commit run; fi` guard, or an assignment whose value is
  quoted and contains a space (`SKIP="a b" pre-commit run` — a value stops at
  the first space). All of these are pre-existing — none was introduced by
  the runner whitelist or the environment prefix — and all are recorded here
  for a later deliberate decision rather than chased piecemeal. The fix for a
  missing runner is to add it to the list with a case in the spelling matrix;
  the fix for the other shapes is a step that names the command plainly.
  **No fixture** — each of the six shapes has its own case in the rejected
  half of the spelling matrix. Five of them did not when this sentence first
  claimed they were pinned, which is the third coverage claim in this section
  to outrun its coverage; they were added rather than the claim softened.

So read a green from `quality.ci-runs-precommit` as: a live step in a
workflow with both triggers invokes `pre-commit run`. Not that the hooks
execute on the change in front of you, and not that their exit status can
fail the job. And read a **red** from it as a finding to check rather than a
verdict — the list above is why it is `recommended`.

### `quality.actions-sha-pinned` — the tj-actions incident

In March 2025, the `tj-actions/changed-files` GitHub Action was compromised:
the attacker moved the action's version tags (and the `main` branch) to a
commit that dumped CI secrets to build logs. Every workflow that referenced
the action by tag — `uses: tj-actions/changed-files@v45`, for instance —
pulled the malicious code on its very next run, with no code review, no PR,
and no signal beyond "the Action updated." Workflows that pinned the same
action to a full commit SHA were unaffected: the SHA they referenced never
changed, because a SHA is the content, not a pointer to it.

That is the whole argument for SHA pinning. A tag or branch name is a
mutable pointer maintained by the action's author (or, after a compromised
account or leaked token, by whoever took it over). A commit SHA is the
content itself. `uses: actions/checkout@v4` trusts every future commit the
maintainer (or an attacker impersonating them) ever pushes to that tag.
`uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0`
trusts exactly one reviewed, audited tree, forever, with the human-readable
version kept alongside as a comment for anyone updating it by hand.

The check itself (`quality.actions-sha-pinned`) went through two wrong
versions before landing on the one in `baseline/core.yaml`, in opposite
failure directions.

The first draft greped every `uses:` line for a ref that *looked like* a
version tag or branch name — `v4`, `4.4.0`, `main`, `master`, `latest` —
with no boundary after the alternation, so it matched as soon as a ref's
first character happened to look like a tag. `uses:
actions/checkout@11d5960a326750d5838078e36cf38b85af677262` — this repo's
own pin — starts with the digit `1`, satisfied `@[0-9]` on that one
character, and was misreported as tag-pinned. Fails closed: annoying (a
compliant repo reads as broken) but safe.

The fix that followed added a boundary — `([[:space:]]|#|$)` — so the
whole tag-like token, not just its first character, had to end where a
real tag would. That stopped the false positive above, but a regex that
enumerates every *bad* shape is trying to prove a negative, and it
undercounted: `uses: "actions/checkout@v4"` (double-quoted — valid YAML,
common in real workflows), `uses: 'actions/checkout@v4'` (single-quoted),
`uses: actions/checkout@v1.0.0-rc.1` (a pre-release tag — exactly what
gets pinned mid-upgrade), and `uses: actions/checkout@v2-beta` all read as
compliant, because none of them is exactly `v?[0-9][0-9.]*` followed by a
boundary. Fails open on a required supply-chain rule — a tag-pinned repo
reads as compliant — which is worse than the false positive it replaced.

The version that ships asserts the positive instead: strip any wrapping
quotes from each `uses:` ref that carries an `@` and require what is
actually required — exactly 40 lowercase hex characters, nothing else. A
tag or a branch is not, so both fail regardless of shape, and the only way
to pass is to be a full commit SHA. Remediate with
[`pinact`](https://github.com/suzuki-shunsuke/pinact) (`pinact run`), a Go
binary distributed via GitHub releases; it resolves every `uses:` tag to its
current SHA and rewrites the workflow in place, appending the original tag
as a trailing comment exactly like the worked example above.

**What the check does not extract, and why it matters which.** The
extractor keys on the `@` that separates an action from its ref, so a `uses:`
value with no `@` is never examined at all. Two real shapes land there, and
they are not the same case. Both are measured against
`tests/testdata/baseline/local-and-docker-uses`, where the rule reports
`pass`:

- `uses: ./local` — **intended.** A local action lives in this repository, is
  checked out with it, and is reviewed in the same diff as the workflow that
  calls it. There is no mutable pointer to a third party's code, which is the
  entire risk SHA pinning closes, and there is no ref to pin even if there
  were. Passing is the correct answer.
- `uses: docker://alpine:3.18` — **a known gap, not coverage.** A docker tag
  is exactly as mutable as `actions/checkout@v4`: the publisher can move
  `3.18` to a new image whenever they like, and this `required` rule will not
  notice. It is not caught because the ref is separated by `:` rather than
  `@`. Pinning it means using a digest — `docker://alpine@sha256:...` —
  which this rule would then check like any other ref, but detecting the
  unpinned form is a separate assertion and is left to a later plan. Do not
  read a green `quality.actions-sha-pinned` as a statement about container
  references.

**Comment lines are stripped before extraction.** Without that,
`# - uses: actions/setup-node@v4` — the ordinary way a step gets temporarily
disabled — failed this `required` rule in a workflow whose every live step
was correctly pinned. A commented-out step is not a dependency, because
GitHub never runs it. `tests/testdata/baseline/commented-uses` pins the fix.

### `quality.ci-permissions`

A workflow with no top-level `permissions:` block inherits the
`GITHUB_TOKEN`'s default scope, and that default is set at the
organization level — on many orgs it is still read-write to contents and
packages. Every job in that workflow gets that scope whether it needs it or
not, including third-party actions the workflow calls, which now have
write access to the repo for the duration of the run. An explicit
`permissions:` block (`contents: read` at minimum, elevated per-job only
where a job genuinely writes something) means a compromised or careless
action step can read code, not push to it, cut a release, or publish a
package.

**The check parses the workflow; it used to grep it, and the grep was wrong
in both directions.** `grep -LE "^permissions:"` tested for the key's
*presence*, which is not the assertion. Measured against the two inputs that
matter most:

| Input | Old check | Now |
|---|---|---|
| `permissions: write-all` | **pass** | fail |
| job-level `{contents: read}`, no top-level block | **fail** | pass |

The first is the worse miss. `write-all` grants every scope explicitly —
strictly worse than the inherited default that this rule's entire rationale
is about — and a rule that only looks for the key waved it through. The
second failed a legitimate, often *stricter* configuration as `required`.

**The job-level-only case is a deliberate pass**, and this is the decision
worth recording. Per-job `permissions:` is exactly what the remedy text asks
for ("elevated per-job only where a job genuinely writes something"), and a
workflow where *every* job scopes itself leaves no job inheriting the org
default — which is the only thing the rule is protecting against. Failing it
would have meant a `required` rule that blocks CI on a repository more
careful than the one it passes. What is not accepted is the partial case: if
there is no top-level block and *any* job lacks one, that job inherits the
default and the rule fails, naming the jobs.

So the shipped assertion is: **no job inherits the org default
`GITHUB_TOKEN` scope, and no `permissions:` value anywhere in the file is
`write-all`.** A workflow passes with a top-level block, or with a job-level
block on every job. `write-all` fails wherever it appears, top-level or
per-job, because a job-level `write-all` under a restrictive top-level block
is an escalation, not a scoping.

Both shapes have fixtures — `tests/testdata/baseline/permissions-write-all`
and `tests/testdata/baseline/permissions-job-level` — because neither was
tested when the grep version shipped, and that is why it shipped.

### `quality.no-static-aws-keys`

A static `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` pair stored as a
repository secret is long-lived — it works until someone manually rotates
it — and it is only as protected as every place it is ever pasted: the
GitHub secrets store, a build log if masking fails, a compromised action's
memory during the run it executes in. Anyone who exfiltrates it can use it
from anywhere, at any time, until it is rotated.

OIDC role assumption (`aws-actions/configure-aws-credentials` with
`role-to-assume`, no access key inputs at all) replaces that secret with a
token GitHub mints per run: it is scoped to the specific repository and
ref that requested it, and it expires in about fifteen minutes. A token
exfiltrated from a compromised job step is worthless outside that run and
useless at all after it ends. The AWS side requires an IAM role with a
trust policy scoped to `token.actions.githubusercontent.com` and the exact
`repo:owner/name:ref:refs/heads/main` (or per-environment) subject claim —
set that up once per AWS account, and no workflow in that account ever
needs a static key again.

## The four file-presence rules

`quality.gitignore`, `quality.editorconfig`, `quality.pre-commit-config`, and
`quality.dependabot` are plain `file_exists` checks with a `copy_asset`
remedy — the mechanism is unremarkable. What is worth recording is why one
of these is `required` and three are `recommended`.

`quality.gitignore` is `required`: without one, the first careless
`git add .` commits build output or a local secrets file into history, where
it survives even after a later commit deletes the file — `git log -p` still
has it. The asset it scaffolds ignores `.env` and `.env.*` (keeping
`.env.example`), `__pycache__/`, `*.pyc`, `dist/`, `build/`, and
`coverage/`. The secrets block is not decoration: this rule's rationale is
about "a local secrets file", and for a long while the asset that remedies it
shipped no `.env` line at all, so a scaffolded repo scored green with the
single most common secrets filename fully trackable.

`quality.editorconfig` and `quality.pre-commit-config` are `recommended`:
missing either one is friction (whitespace-noise diffs, lint failures caught
in CI instead of before the commit) rather than a standing exposure, so
neither blocks CI on its own.

#### `assets/core/pre-commit-config.yaml` pins `rev:` to SHAs, not tags

**Every `rev:` in `assets/core/pre-commit-config.yaml` — and in this
repository's own `.pre-commit-config.yaml` — is a full 40-character commit
SHA, with the human-readable tag in a trailing `# frozen:` comment.** They
used to be tags (`rev: v5.0.0`), which is the shape `pre-commit autoupdate`
writes by default and the shape almost every published example uses.

There is no exemption to claim here, and that is the point: a baseline whose
flagship supply-chain argument is that *tags are mutable*
(`quality.actions-sha-pinned`, and the tj-actions incident below) cannot ship
a config that trusts one. The threat is the same one, not an analogous one. A
`rev:` is resolved by cloning the hook repository at that ref, and pre-commit
then executes code from it — on every contributor's machine and in CI. An
owner who moves `v5.0.0`, or an attacker who takes over the account, reaches
every fresh clone and every CI runner that has not already cached that
`(repo, rev)` pair. `uses: actions/checkout@v4` and `rev: v5.0.0` are the
same bet.

The two objections to SHA pinning are both answerable. It is unreadable —
hence the `# frozen: v5.0.0` comment, which is exactly what
`pre-commit autoupdate --freeze` writes and maintains, so the tag is still
there for anyone reading or bumping it by hand. And it drifts out of date —
so **`assets/core/dependabot.yml` declares the `pre-commit` ecosystem
alongside `github-actions`**, and something bumps it.

That second half was not true when the pinning first shipped: the asset
declared `github-actions` and nothing else, which does not look at
`.pre-commit-config.yaml` at all, so the argument leant on a watcher that was
not there. Both ecosystems are now declared, in the asset and in this
repository's own `.github/dependabot.yml`, and the claim is registered.
Note the asymmetry while relying on it: Dependabot's `pre-commit` support is
**version updates only** — GitHub issues no security advisories for it — so
the monthly schedule is the whole mechanism rather than a backstop behind
one.

`tests/docs-claims.test.sh` measures both halves: every `rev:` in both
config files, read out of the YAML rather than grepped, must be forty
lowercase hex characters, and the shipped Dependabot asset must declare both
ecosystems.

`quality.dependabot` is `recommended` too, and that is a demotion. The
argument for it is real — nothing else in this baseline re-checks a SHA once
`quality.actions-sha-pinned` has pinned it, so without Dependabot a pinned
action with a disclosed CVE stays pinned to the vulnerable SHA indefinitely.
But the argument is entirely about watching `.github/workflows/`, and
`assets/core/dependabot.yml` declares `github-actions` as its only ecosystem.

**The original demotion argument no longer holds, and the rule stays
`recommended` for a different and smaller reason.** The argument was that a
`required` rule here would mean "a repo with no Actions takes a CI-blocking
failure for a watcher that would watch nothing, and a repo scaffolded by
`ccg-apply` gets a Dependabot config pointed at a directory that does not
exist." Neither survives `quality.ci-workflow` becoming `required` with a
`copy_asset` remedy:

- a scaffolded repo now has `.github/workflows/baseline.yml`, so the
  `github-actions` ecosystem has something to watch from the moment the repo
  is created — and the `pre-commit` ecosystem watches
  `.pre-commit-config.yaml`, which this baseline also scaffolds;
- an audited repo with **no** workflows already fails `quality.ci-workflow`,
  which is `required`, so its gate is already red. There is no repository
  state in which promoting `quality.dependabot` newly blocks a CI gate that
  was otherwise green over an empty watcher.

  Note what does **not** support that, because this page used to claim it
  did: a repo whose workflows exist but never run pre-commit **passes**
  `quality.ci-workflow`. The split left that rule asserting triggers only, so
  such a repo fails just the `recommended` `quality.ci-runs-precommit`. It
  has Actions either way, so the watcher has real scope — and the conclusion
  above stands on the first clause alone.

What is left is ecosystem coverage, and it is the reason that was always
doing the real work: `assets/core/dependabot.yml` watches `github-actions`
and `pre-commit`, both of which are about this baseline's own machinery
rather than about the project's dependencies. A `required` rule should bite
on the npm and pip manifests where a disclosed CVE actually lands, and only a
per-stack manifest knows which of those exist. Promote it there.

## The scaffolded `baseline.yml` never updates itself

`quality.ci-workflow`'s remedy is a `copy_asset` of
`assets/core/baseline.yml`, and **`copy_asset` never overwrites**. That is
what makes scaffolding safe: it cannot clobber a workflow somebody wrote. The
cost is that a repository scaffolded at one version of the asset keeps that
version forever, and this asset has changed twice since the first stack
landed — its `SKIP=` list grew from `lint-bash` to
`lint-bash,lint-cfn,ruff,ruff-check,ruff-format` as the CloudFormation and
Python stacks added hooks the Baseline job must not run.

**`ccg-apply --force` does not fix this**, and the reason is worth stating
because the flag's name suggests otherwise. `ccg-apply` applies the remedies
of **failing** rules only. A repository holding a stale `baseline.yml` still
*passes* `quality.ci-workflow` — the rule asserts that a workflow exists and
is triggered by both `push` and `pull_request`, not that it is byte-identical
to the asset — so the remedy is never reached, and the never-overwrite guard
`--force` lifts is never consulted. Measured: against a repository with a
hand-written `baseline.yml`, `ccg-apply --force` leaves the file
byte-for-byte unchanged.

**The migration is to delete the file and re-run `ccg-apply`**, which
restores it byte-identical to the shipped asset. Diff first — a repository
that has edited its `baseline.yml` deliberately will lose those edits, and
that repository is exactly the one the never-overwrite rule is protecting.

**That reasoning is about `baseline.yml` and it does not generalise — the
opposite is true of most of the other `copy_asset` rules.** It rests entirely
on the rule *passing*, which is what keeps the remedy unreached. Ten rules in
this baseline pair a `copy_asset` remedy with a check that tests the file's
**content** rather than its existence, and on a repository that brought its
own copy of the destination those rules **fail**: the remedy *is* reached, the
never-overwrite guard *is* consulted, and `--force` is the one thing that
lifts it. Six of the ten are `required` — `quality.ci-workflow`,
`bash.semgrep-config`, `bash.ci-job`, `cfn.lintrc`, `cfn.ci-job` and
`ts.eslint-config`.

Measured on a CloudFormation repository whose only fault is a pre-existing
`.cfnlintrc` with no `regions:`: `ccg-apply` leaves the file byte-for-byte as
the repository wrote it and `cfn.lintrc` red — and because `copy_asset` never
overwrites, so does every later pass — while one `ccg-apply --force` rewrites
it and the rule goes green. **For those rules `--force` is not a refresh, it is
the only fix an unattended run has.** They report `remedy_available: false`
until it is passed, which is what stops `ccg-apply` claiming a fix it will not
perform and stops it printing "run ccg-apply again" over a pass that provably
writes nothing.

The stale-asset problem bites hardest on `baseline.yml` even so, because
there the `SKIP=` list is *correctness*: a repository running the old list
runs `ruff-format` in the Baseline job, and a formatter's hit rate on code
that has never been linted is essentially 1.
