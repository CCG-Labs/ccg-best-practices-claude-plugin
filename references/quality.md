# Quality category

Background for the `quality.*` rules in `baseline/core.yaml`, in more depth
than a `rationale` field allows. See `baseline/SCHEMA.md` for the rule and
check-type reference; this file is prose, not spec.

## The four CI hygiene rules

`quality.ci-workflow`, `quality.ci-permissions`, `quality.actions-sha-pinned`,
and `quality.no-static-aws-keys` all look at `.github/workflows/`. Only the
first has no `applies_when` — it is the one that notices the directory is
missing at all. The other three are gated on
`applies_when: {path_exists: .github/workflows}` so a repo with no CI
collects exactly one finding about that, not four cascading ones about the
contents of workflows that do not exist.

All four also restrict their search to files named `*.yml`/`*.yaml`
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

### `quality.ci-workflow` is `recommended` on purpose, and temporarily

`quality.ci-workflow` is the one rule in this group that is not `required`,
and the demotion was forced by the baseline's headline claim: an empty git
repo plus one `ccg-apply` must leave zero `required` failures. A `required`
rule whose only remedy is `manual` can never satisfy that, so every repo
this baseline scaffolds would have exited 1 from the day it was created. The
full argument, including why inventing a stack-independent `ci.yml` to keep
it `required` would have been worse, is in the comment above the rule in
`baseline/core.yaml`.

**This is a placeholder, not a verdict.** Recorded here so it does not
quietly become permanent, because a demoted rule is very easy to stop
noticing. The intended plan-3 answer is to split the one claim this rule is
currently making into two:

1. A `required` core rule with a **narrowed** assertion — *a workflow runs
   this repository's pre-commit hooks on every push and pull request* —
   satisfied by a shipped `assets/core/baseline.yml` with a `copy_asset`
   remedy. That assertion is stack-independent and honestly scaffoldable,
   which is exactly what the current rule's is not: `.pre-commit-config.yaml`
   is already part of this baseline, so a workflow that runs it needs to know
   nothing about the project's language or test runner.
2. "CI runs the tests" becomes a **per-stack** `required` rule in
   `baseline/stacks/<stack>.yaml`, where the manifest knows what the tests
   are and can ship a workflow that runs them.

Until both exist, this rule stays `recommended` and keeps reporting the
finding without blocking the exit gate.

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

`quality.dependabot` is `recommended` too, and that is a demotion. The
argument for it is real — nothing else in this baseline re-checks a SHA once
`quality.actions-sha-pinned` has pinned it, so without Dependabot a pinned
action with a disclosed CVE stays pinned to the vulnerable SHA indefinitely.
But the argument is entirely about watching `.github/workflows/`, and
`assets/core/dependabot.yml` declares `github-actions` as its only ecosystem.
Put next to `quality.ci-workflow` being `recommended`, that produces two bad
outcomes for a `required` rule: a repo with no Actions takes a CI-blocking
failure for a watcher that would watch nothing, and a repo scaffolded by
`ccg-apply` gets a Dependabot config pointed at a directory that does not
exist. Per-stack manifests (plan 3) add the ecosystems — npm, pip — that give
this rule something to bite on, and it can be `required` there.
