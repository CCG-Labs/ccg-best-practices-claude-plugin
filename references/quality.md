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

The check itself (`quality.actions-sha-pinned`) greps every `uses:` line for
a ref that looks like a version tag or branch name rather than a 40-character
SHA — `v4`, `4.4.0`, `main`, `master`, `latest`. The regex requires that
version-like token to end at a word boundary (whitespace, a `#` comment, or
end of line), not merely start with a digit: an early draft of this check
matched `@11d5960a...` as tag-pinned because the ref's first character
happens to be a digit and the pattern had no trailing boundary. A full
commit SHA is hex (`[0-9a-f]{40}`), so as soon as the token includes any of
`b`–`f` — which a real SHA does, overwhelmingly — the boundary check throws
out the false match. Remediate with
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
