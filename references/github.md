# GitHub category

Background for the `gh.*` rules in `baseline/core.yaml`, in more depth than a
`rationale` field allows. See `baseline/SCHEMA.md` for the rule and check-type
reference; this file is prose, not spec.

## Why this file matters more than the other reference files

Every `gh.*` rule is a `gh_api` check, and **not one of them is exercised by a
test**. `tests/baseline-core.test.sh` always runs `--offline`, where
`_ccg_check_gh_api` returns `skip` before it reads `path` or `jq` at all, and
the suite is forbidden from needing network or credentials. The three
assertions the suite does make about this category say only that it is
populated, that every rule in it skips offline, and that no rule in it is
scored while skipped. None of them touches an API path or a `jq` expression.

That matters because of how the engine reports failure. A non-zero `gh` exit
is a `fail`, not an `error` — so a rule pointed at a path that does not exist,
or reading a field by the wrong name, produces
`{"status": "fail", "severity": "required"}` that is indistinguishable from a
real finding about the user's repository. It blocks their CI and sends them
looking for a misconfiguration that is not there.

The only defences are the two below, and both are manual:

1. Every path and response shape in the table was verified against the live
   GitHub REST documentation, and against the live API with an authenticated
   `gh`, at the time the rules were written. **The doc URL is recorded per
   rule. Re-verify before changing any path or `jq` expression.**
2. Run `bin/ccg-audit --format text` (no `--offline`) against a real repo by
   hand after any change here, and read every failure critically: each one is
   either a genuine finding or a bug in the rule, and only a human can tell
   which.

## Verified API surface

Three endpoints cover all sixteen rules.

| Rule | Endpoint | `jq` | expect | Verified against |
|---|---|---|---|---|
| `gh.squash-only` | `GET repos/{owner_repo}` | `.allow_merge_commit` | `false` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.squash-enabled` | `GET repos/{owner_repo}` | `.allow_squash_merge` | `true` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.rebase-disabled` | `GET repos/{owner_repo}` | `.allow_rebase_merge` | `false` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.delete-branch-on-merge` | `GET repos/{owner_repo}` | `.delete_branch_on_merge` | `true` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.auto-merge` | `GET repos/{owner_repo}` | `.allow_auto_merge` | `true` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.update-branch` | `GET repos/{owner_repo}` | `.allow_update_branch` | `true` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.wiki-disabled` | `GET repos/{owner_repo}` | `.has_wiki` | `false` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.projects-disabled` | `GET repos/{owner_repo}` | `.has_projects` | `false` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.description-set` | `GET repos/{owner_repo}` | `(.description // "") \| length > 0` | `true` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.topics-set` | `GET repos/{owner_repo}` | `(.topics \| length) > 0` | `true` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.branch-protection` | `GET repos/{owner_repo}/branches/main/protection` | `.enforce_admins.enabled` | `true` | [Get branch protection](https://docs.github.com/en/rest/branches/branch-protection?apiVersion=2022-11-28#get-branch-protection) |
| `gh.linear-history` | `GET repos/{owner_repo}/branches/main/protection` | `.required_linear_history.enabled` | `true` | [Get branch protection](https://docs.github.com/en/rest/branches/branch-protection?apiVersion=2022-11-28#get-branch-protection) |
| `gh.no-force-push` | `GET repos/{owner_repo}/branches/main/protection` | `.allow_force_pushes.enabled` | `false` | [Get branch protection](https://docs.github.com/en/rest/branches/branch-protection?apiVersion=2022-11-28#get-branch-protection) |
| `gh.secret-scanning` | `GET repos/{owner_repo}` | `.security_and_analysis.secret_scanning.status` | `enabled` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.push-protection` | `GET repos/{owner_repo}` | `.security_and_analysis.secret_scanning_push_protection.status` | `enabled` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.private-vuln-reporting` | `GET repos/{owner_repo}/private-vulnerability-reporting` | `.enabled` | `true` | [Check if private vulnerability reporting is enabled](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#check-if-private-vulnerability-reporting-is-enabled-for-a-repository) |

Remedy endpoints, verified the same way:

| Used by | Endpoint | Doc |
|---|---|---|
| the eight `gh repo edit` remedies | `PATCH repos/{owner}/{repo}` (via `gh repo edit`) | [Update a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#update-a-repository) |
| `gh.secret-scanning`, `gh.push-protection` | `PATCH repos/{owner}/{repo}` with `security_and_analysis` | [Update a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#update-a-repository) |
| `gh.private-vuln-reporting` | `PUT repos/{owner}/{repo}/private-vulnerability-reporting` | [Enable private vulnerability reporting](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#enable-private-vulnerability-reporting-for-a-repository) |
| `gh.branch-protection`, `gh.linear-history`, `gh.no-force-push` | none — manual only. See below. | [Update branch protection](https://docs.github.com/en/rest/branches/branch-protection?apiVersion=2022-11-28#update-branch-protection) |

### Why every remedy names its target repository the long way

In a `check.path`, `{owner_repo}` is **the engine's** placeholder and expands
to the `owner/name` slug the engine derived from `origin`. In a `remedy.cmd`,
**nothing is expanded by the engine at all**. A remedy is a plain string handed
to `bash -c` from the repo root, so it has to work out its own target — and
letting `gh` work it out is wrong.

The engine reads the slug strictly from `origin` (`_ccg_repo_slug` in
`bin/ccg-audit`). `gh` does not. Left to itself `gh` resolves `upstream` ahead
of `origin`, and honors a `GH_REPO` in the environment ahead of both. That is
the ordinary remote layout of any contributor's fork clone:

```
$ git remote add origin   https://github.com/CCG-Labs/ccg-best-practices-claude-plugin.git
$ git remote add upstream https://github.com/cli/cli.git
$ gh api repos/{owner}/{repo} --jq .full_name
cli/cli
```

So a bare `gh repo edit --enable-squash-merge` would audit the fork and then
write to the parent — a repository the audit never examined — and the
`/ccg:fix-repo` confirmation prompt would show a command that names no
repository at all, giving the operator nothing to catch it with.

**`GH_REPO` is not the fix.** `GH_REPO=<url> gh api repos/{owner}/{repo}`
resolves correctly, but `GH_REPO=<url> gh repo edit` silently ignores the URL
and falls back to upstream resolution. The two subcommands disagree, and they
disagree silently in the direction that writes to the wrong repository.

What every remedy here does instead is re-derive the slug from `origin` with
character-for-character the same transformation `_ccg_repo_slug` performs, and
pass it to `gh` explicitly — positionally for `gh repo edit`, interpolated into
the path for `gh api`:

```
gh repo edit "$(git remote get-url origin \
  | sed -e 's|^git@github.com:||' -e 's|^https://github.com/||' -e 's|\.git$||')" \
  --enable-squash-merge
```

Verified against the live API for https and ssh origins, with an `upstream`
present, and with a hostile `GH_REPO=cli/cli` inherited from the environment:
all eleven remedies resolve to `origin` in every combination.

Two consequences worth keeping in mind before editing any of them:

- **Do not "simplify" a remedy back to the bare form.** It will look like it
  works on a clone whose only remote is `origin`, which is every maintainer's
  clone and no contributor's.
- The pipeline is repeated verbatim eleven times because a `remedy.cmd` is a
  lone string with nowhere to share a helper. The real fix is for the engine to
  substitute `{owner_repo}` into `remedy.cmd` the way it already does for
  `check.path`; that is engine work for a later plan. Until then the eleven
  copies must stay identical — `grep -c 'remote get-url origin' baseline/core.yaml`
  should equal the number of `command` remedies in this category.

An origin that is missing or is not a GitHub URL yields an empty or unstripped
slug, and `gh` exits non-zero, so the remedy fails loudly rather than writing
somewhere unintended.

## Failure modes that are not findings

### A 404 on an unprotected branch

`gh.branch-protection`, `gh.linear-history` and `gh.no-force-push` all read
`GET /repos/{owner}/{repo}/branches/main/protection`. When `main` has no
protection rule at all, that endpoint returns **404 Not Found** with the body
`{"message": "Branch not protected"}` — not a 200 with everything disabled.
`gh` exits non-zero on a 404, and `_ccg_check_gh_api` reports a non-zero `gh`
exit as `fail` with the detail `gh api ... failed (exit 1)`.

The verdict is right — an unprotected `main` fails all three of these rules —
but the detail talks about the API call rather than the branch. **All three
failing at once with an "API call failed" detail almost always means `main` is
simply unprotected.** Confirm with:

```
gh api repos/OWNER/NAME/branches/main/protection
```

If that prints `Branch not protected`, there is no bug to find. The same
detail would also appear for a repo whose default branch is not named `main`
(the path is hard-coded), for a token without the scope to read protection
settings, and for a genuine network failure — check the command's output
before assuming which.

### `security_and_analysis` is admin-only

The `security_and_analysis` block is only present in the `GET /repos` response
for a caller with admin permission on the repository, or an owner or security
manager of the owning organization. For anyone else the field is absent, `jq`
yields `null`, and `gh.secret-scanning` and `gh.push-protection` both fail with
`... is null, want enabled`.

That is a permissions artifact, not a finding, and it is deliberately not
papered over: a rule that read "I cannot see this setting" as "this setting is
fine" would be worse than one that occasionally over-reports. Run the audit as
someone with admin on the repo, or treat a `null` as unknown.

### Private repos

`gh.secret-scanning`, `gh.push-protection` and `gh.private-vuln-reporting`
carry `applies_when: {remote: github, visibility: public}`. On a private
repository secret scanning and push protection require GitHub Advanced
Security licensing, and private vulnerability reporting is not offered at all —
so without the gate these three would be permanently red on every private
client repo, a standing finding nobody can act on. That is precisely how a
baseline trains people to skim past its output, so it is worth the extra
precondition.

`applies_when.visibility` never matches an unknown visibility. Offline, with
no remote, or when the lookup fails, these three skip rather than guess.

## The merge policy: squash only

Six rules describe one policy — `gh.squash-only`, `gh.squash-enabled`,
`gh.rebase-disabled`, `gh.delete-branch-on-merge`, `gh.linear-history`, and
`gh.no-force-push`. They are separate rules rather than one compound check
because each maps to a single field, so each can name the one setting that is
wrong and carry a remedy that changes only that setting.

**Squash, not merge.** A merge commit interleaves a branch's intermediate
commits into `main`. After a few months `git log` is no longer a list of
changes, it is a list of keystrokes, and `git bisect` starts landing on
mid-branch commits that never built and never passed CI. One squashed commit
per pull request means every commit on `main` is a reviewed, tested unit, a
revert is a single revert, and `git log --oneline` is a changelog.

**Squash, not rebase-merge either.** Rebase-merge replays each commit of the
branch onto `main` individually. That reintroduces exactly the "twelve WIP
commits" problem squash exists to solve, and the replayed commits get new SHAs
that no longer match anything anyone reviewed in the PR.

**Enable squash before disabling merge.** `gh.squash-enabled` is `required` for
a reason that is easy to miss: if a repo ends up with merge commits disabled,
rebase disabled, and squash never enabled, the Merge button greys out entirely
and PRs get landed by hand from the command line. That is how direct pushes to
`main` start.

**The settings and the branch rule are different claims.**
`gh.squash-only`/`gh.rebase-disabled` say "the repository prefers squash";
`gh.linear-history` says "`main` will reject anything else". The first is a
preference a determined contributor routes around, the second is enforcement.
Both are wanted.

**Squash makes per-branch commit signing largely redundant.** When GitHub
performs a squash merge it creates the commit itself, server-side, and signs
it with GitHub's own key — so on a squash-only repository every commit that
reaches `main` arrives verified regardless of how the contributor's local git
is configured. That is why this baseline does not include a
`required_signatures` rule: on a solo or small-team repo it mostly produces
setup friction and a red check, in exchange for a guarantee squash-only merges
already provide for the branch that matters.

The better-value habit for an individual is **GitHub Vigilant Mode**
(Settings → SSH and GPG keys → Vigilant mode). With it on, GitHub marks every
commit attributed to you that is *not* signed as `Unverified`, which is the
half of the problem that actually catches something: an attacker can trivially
author a commit under your name and email, and without vigilant mode it
displays exactly like your real work.

## `enforce_admins`, and why the other branch rules depend on it

`gh.branch-protection` checks `enforce_admins.enabled`, and that specific
field, rather than the mere existence of a protection rule, is the point.

By default, branch protection does not apply to repository administrators.
Required reviews, required status checks, required linear history — an admin
bypasses all of them. On a small team, where most of the people pushing are
admins, that means the CI gate is theater for precisely the accounts most able
to break `main` at 2am on a Friday, and the protection page still shows every
rule as switched on while it is being routinely bypassed. Nothing in the UI
tells you the rule was not enforced.

Turning on "Do not allow bypassing the above settings" makes the protection
rule mean what it says. It is the difference between a policy and a note.

`gh.no-force-push` closes the other end. A force push to `main` destroys
commits that other clones already have and that no pull request records — the
one class of git mistake that cannot be recovered from the repository itself,
only from whoever happens to still have the old objects in a local clone.

### Why these three have no automatic remedy

`gh.branch-protection`, `gh.linear-history` and `gh.no-force-push` all have
`remedy: {type: manual}`, which makes `remedy_available` false and keeps
`/ccg:fix-repo` from ever applying them unattended. Two reasons, and the
second is the harder one:

1. Branch protection is shared, hard-to-reverse state. It should follow a
   human-confirmed step, and specifically it should follow CI having proven
   itself green on the default branch — turning on required status checks
   before the checks reliably pass locks the repo against its own team.
2. **`PUT /repos/{owner}/{repo}/branches/{branch}/protection` is a full
   replacement, not a patch.** `required_status_checks`, `enforce_admins`,
   `required_pull_request_reviews` and `restrictions` are all *required* body
   parameters. A remedy that wanted to flip `required_linear_history` alone
   would have to send the other four, and sending nulls would silently delete
   whatever protection the repository already had. Correctly implementing it
   means a read-modify-write against the existing configuration — an entirely
   different shape from the one-line `command` remedies the other rules use,
   and not one to run unattended.

Apply them in the GitHub UI, or by hand with a full `PUT` payload built from
the current settings.

## Secret scanning, push protection, and the order they go on in

`gh.secret-scanning` and `gh.push-protection` are two halves of one control,
and the halves are not interchangeable.

Secret scanning is detection: GitHub matches known credential patterns against
the repository's contents and history and alerts on hits. It reports the leak
**after** the commit is public, and by then the only honest remedy is rotating
the credential and assuming it was taken — a public repository is scraped by
bots within minutes of a push, and deleting the file does nothing, because the
blob stays reachable in history forever.

Push protection is prevention: the push carrying the credential is rejected at
the server before it lands. That turns an incident into a thirty-second amend.

**Enable secret scanning first.** Push protection builds on it, and enabling
push protection on a repository with secret scanning off is not a meaningful
state. The rules are ordered accordingly in `baseline/core.yaml`, so a
`/ccg:fix-repo` run that applies them in file order does the right thing.

Both are free on public repositories. On private repositories they are part of
GitHub Advanced Security, which is why these rules are gated on
`visibility: public`.

## Private vulnerability reporting, and the SECURITY.md follow-up

`gh.private-vuln-reporting` is the counterpart to `docs.security-policy` in the
`docs` category. `SECURITY.md` tells a researcher where to report; this setting
is the channel it points at. Without it a researcher acting in good faith has
only the public issue tracker, so the disclosure and the exploit window begin
at the same moment — the exact outcome a security policy exists to prevent.

**Follow-up left over from task 2.** `assets/core/SECURITY.md` — the template
`docs.security-policy` scaffolds — points at
`https://github.com/CCG-Labs/REPO_NAME/security/advisories/new`, with
`REPO_NAME` as a literal placeholder, because `copy_asset` cannot interpolate
the repository name at scaffold time. `docs.security-policy-configured`
(`recommended`) catches the unedited placeholder with a `grep -qF REPO_NAME`.
So a fully green repository needs three things that are checked by three
different rules and are easy to satisfy only two of:

1. `SECURITY.md` exists (`docs.security-policy`, `required`),
2. its advisory link names the real repository
   (`docs.security-policy-configured`, `recommended`),
3. and private vulnerability reporting is actually switched on
   (`gh.private-vuln-reporting`, `required`) — otherwise the link resolves to
   a page that tells the researcher the feature is unavailable.

Number 3 is invisible offline, so a repo can pass the whole offline suite with
a security policy whose only stated channel does not work.

## Metadata: description and topics

`gh.description-set` and `gh.topics-set` are the two rules here with a `manual`
remedy for an editorial rather than a safety reason. The correct value is a
judgement call, and a remedy that filled in a generic string would satisfy the
check while leaving the repository exactly as unfindable as it was — a green
rule that improved nothing, which is worse than a red one.

The description is the only text shown beside a repository in an
organization's repository list and in search results. Topics are how anyone
finds "all our Terraform repos" or "everything that touches billing" across an
org. Without either, the only discovery mechanism left is remembering the
repository's name, which works until the org has more than about thirty of
them.

Both are `recommended`: missing metadata is friction, not exposure.

## Severity, in one place

`required` — blocks CI on failure:

- `gh.squash-only`, `gh.squash-enabled`, `gh.delete-branch-on-merge`. History
  and branch-list hygiene that degrade irreversibly. You cannot un-interleave
  a merged history without rewriting published commits, and a repo that
  accumulates a hundred stale branches does not get tidied later.
- `gh.branch-protection`, `gh.linear-history`, `gh.no-force-push`. Without
  `enforce_admins` every other branch rule is advisory, and a force push to
  `main` is unrecoverable from the repository itself.
- `gh.secret-scanning`, `gh.push-protection`, `gh.private-vuln-reporting`.
  Standing security exposure on a public repository, and the last of the three
  is what makes the `required` `docs.security-policy` rule mean anything.

`recommended` — reported, does not block:

- `gh.rebase-disabled`, `gh.auto-merge`, `gh.update-branch`. Preference and
  velocity. `gh.squash-only` plus `gh.linear-history` already prevent the
  history damage; leaving rebase available is untidy rather than harmful.
- `gh.wiki-disabled`, `gh.projects-disabled`. Surface-area tidiness.
- `gh.description-set`, `gh.topics-set`. Discoverability.

## Related material in other reference files

Two arguments that belong to the GitHub-configuration story live with the
rules that actually check them, in `references/quality.md`, because those rules
inspect `.github/workflows/` on disk rather than the GitHub API:

- **Pin every action to a full commit SHA** (`quality.actions-sha-pinned`). In
  March 2025 the `tj-actions/changed-files` action was compromised by moving
  its version tags to a commit that dumped CI secrets into build logs. Every
  workflow referencing it by tag pulled the malicious code on its next run,
  with no PR and no review. SHA-pinned workflows were unaffected, because a
  SHA is the content rather than a pointer to it. Remediate with
  [`pinact`](https://github.com/suzuki-shunsuke/pinact).
- **Use OIDC, never static AWS keys** (`quality.no-static-aws-keys`). A stored
  `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` pair is long-lived, works from
  anywhere, and is only as safe as every place it is ever pasted. OIDC role
  assumption replaces it with a token GitHub mints per run: scoped to one
  repository and ref, valid for about fifteen minutes, and worthless to
  anyone who exfiltrates it after the run ends.

Two further GitHub-side practices are recommended but deliberately **not**
rules in this baseline, because nothing here can check them honestly:

- **npm provenance.** Publishing from GitHub Actions with `--provenance` (and
  `id-token: write` on the job) attaches a signed, verifiable statement of
  which repository, workflow and commit produced the tarball, so a consumer
  can tell a real release from one published by whoever obtained the
  maintainer's npm token. Requires a trusted publisher configured on the npm
  side; verifying it means querying the npm registry, not GitHub, so it is out
  of scope for a `gh_api` rule and belongs in the TypeScript stack manifest if
  it is ever added.
- **Vigilant mode**, discussed above. It is an *account* setting, not a
  repository one — there is no repository-scoped API to read it, so no rule in
  this category could check it without making a claim about the auditor's
  account rather than the repo under audit.
