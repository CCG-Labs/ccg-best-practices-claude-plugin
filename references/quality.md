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
quotes from each `uses:` ref and require what is actually required —
exactly 40 lowercase hex characters, nothing else. A tag, a branch,
`./local`, `docker://alpine:3.18` — none of those is a 40-character hex
string, so all of them fail regardless of shape, and the only way to pass
is to be a full commit SHA. Remediate with
[`pinact`](https://github.com/suzuki-shunsuke/pinact) (`pinact run`), a Go
binary distributed via GitHub releases; it resolves every `uses:` tag to its
current SHA and rewrites the workflow in place, appending the original tag
as a trailing comment exactly like the worked example above.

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
remedy — the mechanism is unremarkable. What is worth recording is why two
of these are `required` and two are `recommended`.

`quality.gitignore` is `required`: without one, the first careless
`git add .` commits build output or a local secrets file into history, where
it survives even after a later commit deletes the file — `git log -p` still
has it. `quality.dependabot` is `required` for the same class of reason:
without Dependabot watching `.github/workflows/`, a pinned action with a
disclosed CVE stays pinned to the vulnerable SHA indefinitely, because
nothing else in this baseline re-checks a SHA once it is pinned.

`quality.editorconfig` and `quality.pre-commit-config` are `recommended`:
missing either one is friction (whitespace-noise diffs, lint failures caught
in CI instead of before the commit) rather than a standing exposure, so
neither blocks CI on its own.
