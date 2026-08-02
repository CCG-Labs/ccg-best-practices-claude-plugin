# GitHub category

Background for the `gh.*` rules in `baseline/core.yaml`, in more depth than a
`rationale` field allows. See `baseline/SCHEMA.md` for the rule and check-type
reference; this file is prose, not spec.

## Why this file matters more than the other reference files

Every `gh.*` rule reaches the GitHub API, and **not one of them is exercised
by a test**. Thirteen are `gh_api` checks, where `_ccg_check_gh_api` returns
`skip` before it reads `path` or `jq` at all; the three branch rules are
`command` checks gated on `applies_when: {online: true}`, which skips them the
same way. `tests/baseline-core.test.sh` always runs `--offline`, and the suite
is forbidden from needing network or credentials. The assertions the suite
does make about this category say only that it is populated, that every rule
in it skips offline, and that no rule in it is scored while skipped. None of
them touches an API path, a `jq` expression, or a branch-rule `cmd`.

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

Five endpoints cover all sixteen rules.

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
| `gh.secret-scanning` | `GET repos/{owner_repo}` | `.security_and_analysis.secret_scanning.status` | `enabled` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.push-protection` | `GET repos/{owner_repo}` | `.security_and_analysis.secret_scanning_push_protection.status` | `enabled` | [Get a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository) |
| `gh.private-vuln-reporting` | `GET repos/{owner_repo}/private-vulnerability-reporting` | `.enabled` | `true` | [Check if private vulnerability reporting is enabled](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#check-if-private-vulnerability-reporting-is-enabled-for-a-repository) |

The three branch rules are not in the table above because they are not
`gh_api` checks — no single endpoint answers their question. Each is a
`command` check gated on `applies_when: {remote: github, online: true}`,
and each consults these:

None of them names a branch. All three follow the actual default branch, via
the engine's `{default_branch}` placeholder — see
[below](#all-three-follow-the-actual-default-branch). `{branch}` in the table
is that value, and `{slug}` is `{owner_repo}`.

| Rule | Endpoints | Passes when |
|---|---|---|
| `gh.branch-protection` | `GET repos/{slug}/branches/{branch}/protection`, `GET repos/{slug}/rules/branches/{branch}`, `GET repos/{slug}/rulesets/{id}` | classic protection has `enforce_admins.enabled`, **or** every ruleset supplying a branch rule on the default branch returns a `bypass_actors` list and it is empty |
| `gh.linear-history` | `GET repos/{slug}/rules/branches/{branch}`, `GET repos/{slug}/branches/{branch}/protection` | an active ruleset carries a `required_linear_history` rule, **or** classic `required_linear_history.enabled` is true |
| `gh.no-force-push` | `GET repos/{slug}/rules/branches/{branch}`, `GET repos/{slug}/branches/{branch}/protection` | an active ruleset carries a `non_fast_forward` rule, **or** classic `allow_force_pushes.enabled` is false |

Docs: [Get branch protection](https://docs.github.com/en/rest/branches/branch-protection?apiVersion=2022-11-28#get-branch-protection),
[Get rules for a branch](https://docs.github.com/en/rest/repos/rules?apiVersion=2022-11-28#get-rules-for-a-branch),
[Get a repository ruleset](https://docs.github.com/en/rest/repos/rules?apiVersion=2022-11-28#get-a-repository-ruleset).

Remedy endpoints, verified the same way:

| Used by | Endpoint | Doc |
|---|---|---|
| the eight `gh repo edit` remedies | `PATCH repos/{owner}/{repo}` (via `gh repo edit`) | [Update a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#update-a-repository) |
| `gh.secret-scanning`, `gh.push-protection` | `PATCH repos/{owner}/{repo}` with `security_and_analysis` | [Update a repository](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#update-a-repository) |
| `gh.private-vuln-reporting` | `PUT repos/{owner}/{repo}/private-vulnerability-reporting` | [Enable private vulnerability reporting](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#enable-private-vulnerability-reporting-for-a-repository) |
| `gh.branch-protection`, `gh.linear-history`, `gh.no-force-push` | none — manual only. See below. | [Update branch protection](https://docs.github.com/en/rest/branches/branch-protection?apiVersion=2022-11-28#update-branch-protection) |

### Why every remedy names its target repository the long way

In a `check.path` and a `check.cmd`, `{owner_repo}` is **the engine's**
placeholder and expands to the `owner/name` slug the engine derived from
`origin`. In a `remedy.cmd`, **nothing is expanded by the engine at all**. A
remedy is a plain string handed to `bash -c` from the repo root, so it has to
work out its own target — and letting `gh` work it out is wrong.

The engine reads the slug strictly from `origin` (`_ccg_slug_from_url` in
`bin/ccg-audit`). `gh` does not. Left to itself `gh` resolves `upstream` ahead
of `origin`. That is the ordinary remote layout of any contributor's fork
clone:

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

**`GH_REPO` is not the fix**, and the reason is not the one it is tempting to
write down. `GH_REPO` is not a general override that `gh` honours ahead of
both remotes: `gh api` reads it when expanding `{owner}/{repo}`, and
`gh repo view` / `gh repo edit` ignore it outright. Neither of those two
subcommands registers a `--repo` flag at all — they take the target as a
positional argument, and `GH_REPO` never enters into it. Measured in a clone
whose only remote is `origin`:

```
$ GH_REPO=cli/cli gh api repos/{owner}/{repo} --jq .full_name
cli/cli
$ GH_REPO=cli/cli gh repo view --json nameWithOwner
{"nameWithOwner":"CCG-Labs/ccg-best-practices-claude-plugin"}
```

So the two halves of this category cannot be steered by one variable. Setting
`GH_REPO` would redirect the three `gh api` remedies and leave the eight
`gh repo edit` ones on `gh`'s own remote resolution — a disagreement that is
silent in the direction that writes to the wrong repository.

What every remedy here does instead is re-derive the slug from `origin` with
the same three URL forms `_ccg_slug_from_url` accepts, and pass it to `gh`
explicitly — positionally for `gh repo edit`, interpolated into
the path for `gh api`:

```
gh repo edit "$(git remote get-url origin \
  | sed -e 's|^git@github.com:||' -e 's|^ssh://git@github.com/||' \
  -e 's|^https://github.com/||' -e 's|\.git$||')" \
  --enable-squash-merge
```

Verified against the live API for https and ssh origins, with an `upstream`
present, and with a hostile `GH_REPO=cli/cli` inherited from the environment:
all eleven remedies resolve to `origin` in every combination.

Three consequences worth keeping in mind before editing any of them:

- **Do not "simplify" a remedy back to the bare form.** It will look like it
  works on a clone whose only remote is `origin`, which is every maintainer's
  clone and no contributor's.
- The pipeline is repeated verbatim in all eleven because a `remedy.cmd` is a
  lone string with nowhere to share a helper. The three `check.cmd` copies
  are gone — the engine substitutes `{owner_repo}` there now — but until it
  does the same for `remedy.cmd`, every remaining copy must stay identical.
  `tests/baseline-core.test.sh` asserts that no `github` `command` remedy has
  been simplified back to the bare form.
- **The three URL forms in that `sed` must match the three the engine
  accepts** (`baseline/SCHEMA.md`). They drifted once already: `ssh://` was
  added to the engine's parser to stop an `ssh://` clone skipping the whole
  category, which turned every one of these remedies from unreachable into
  reachable-and-wrong on such a clone, because `applies_when: {remote:
  github}` had stopped shielding them.

### An empty slug does not fail loudly everywhere

An origin that is missing or is not a GitHub URL yields an empty or
unstripped slug — and the two halves of this category then behave
**differently**. Do not assume either one fails loudly:

| Form | Empty slug behaviour |
|---|---|
| `gh api "repos/"` | 404s and exits non-zero. Loud, as intended. |
| `gh repo edit ""` | Treats the empty positional as **absent** and falls back to `gh`'s own remote resolution, exiting 0 against whatever `gh` picks — which on a fork clone is `upstream`. |

Measured with the read-only twin of the second, which resolves and exits `0`
exactly like the bare form:

```
$ gh repo view "" --json nameWithOwner
{"nameWithOwner":"CCG-Labs/ccg-best-practices-claude-plugin"}
```

So the three `gh api` remedies are safe against an empty slug and the eight
`gh repo edit` ones are not. Neither case is reachable from a normal
`/ccg:fix-repo` run — `applies_when: {remote: github}` already skips every
rule in this category when the engine could not derive a slug from `origin`,
and the engine and the remedies derive it the same way — but a remedy
copy-pasted into a shell by hand has no such gate.

## Branch protection has two mechanisms, and no endpoint reports both

This is the most important paragraph in this file, because getting it wrong
made three `required` rules fail on the majority of the CCG-Labs org while
telling the operator the opposite of what was true.

GitHub protects a branch in two independent ways:

- **Classic branch protection**, read at
  `GET /repos/{owner}/{repo}/branches/{branch}/protection`.
- **Rulesets** (repository- or organization-level), read at
  `GET /repos/{owner}/{repo}/rules/branches/{branch}`.

**Neither endpoint sees the other.** Both halves of that were measured
read-only, and both matter:

```
# Ruleset-protected: 404 from the classic endpoint...
$ gh api repos/CCG-Labs/ccglabs-router/branches/main/protection
{"message":"Branch not protected", ... "status":"404"}
gh: Branch not protected (HTTP 404)

# ...while the rules endpoint enumerates the protection that is actually on.
$ gh api repos/CCG-Labs/ccglabs-router/rules/branches/main --jq '[.[].type]'
["copilot_code_review","deletion","non_fast_forward","copilot_code_review","pull_request"]
```

```
# Classic-protected: fully protected...
$ gh api repos/CCG-Labs/ccglabs-site-reviewer/branches/main/protection \
    --jq '{enforce_admins:.enforce_admins.enabled, lin:.required_linear_history.enabled, force:.allow_force_pushes.enabled}'
{"enforce_admins":true,"lin":true,"force":false}

# ...and the rules endpoint reports nothing at all.
$ gh api repos/CCG-Labs/ccglabs-site-reviewer/rules/branches/main
[]
```

Counted across all sixteen CCG-Labs repositories: **thirteen** 404 on the
classic endpoint (twelve of them ruleset-protected, one genuinely
unprotected), **two** are classic-only with no ruleset restricting pushes,
and **one** (`ccglabs-aws-infrastructure`) carries both mechanisms at once.

So a rule that reads only the classic endpoint fails on thirteen of sixteen —
including twelve that fail `gh.no-force-push` as `required` while literally
carrying an active `non_fast_forward` rule. And a rule that reads only the
rules endpoint is the same bug pointed the other way: it would fail
`ccglabs-site-reviewer`, whose `main` genuinely does require linear history
and genuinely does refuse force pushes.

**All three rules therefore consult both and pass when either mechanism
supplies the protection.** That needs two calls and a decision between them,
which a `gh_api` check cannot express, so all three are `command` checks
gated on `applies_when: {online: true}` — see `baseline/SCHEMA.md` for why
that gate is required rather than optional.

### What each one reports now

There is no 404-shaped detail left. Every outcome about a branch names the
branch rather than the API call, and the two outcomes that are *not* about a
branch say which repository they could not evaluate. Measured, read-only,
against real repositories in each configuration:

| Repository | Configuration | `gh.branch-protection` | `gh.linear-history` | `gh.no-force-push` |
|---|---|---|---|---|
| `ccglabs-router` | ruleset only | pass | fail — no `required_linear_history` rule | pass |
| `ccglabs-site-reviewer` | classic only | pass | pass | pass |
| `crawler` | classic only, `enforce_admins` off | fail — *"main has classic branch protection but enforce_admins is off"* | pass | pass |
| `ccglabs-aws-infrastructure` | both | pass | fail — neither mechanism requires it | pass |
| `ccg-best-practices-claude-plugin` | unprotected | fail — *"main is unprotected: no classic branch protection, and no active ruleset restricting pushes to it"* | fail | fail |
| `torvalds/linux` | default branch `master` | fail — *"master is unprotected: ..."* | fail — *"master does not require linear history: ..."* | fail — *"master allows force pushes: ..."* |
| a repo that does not exist | unreadable | skip — *"default branch unknown"* | same | same |

Every `fail` in that table is a genuine finding about the branch the
repository actually publishes. Under the old classic-endpoint-only rules, the
first, second and fourth rows produced `gh api ... failed (exit 1)` on all
three rules instead.

### All three follow the actual default branch

Not one of the three names a branch. Each writes `{default_branch}`, which the
engine resolves once per run from `GET /repos/{owner}/{repo}` and substitutes
into the `check.cmd` before running it — one call shared by all three, in
place of the one call each they used to make for themselves.

The reason it has to be resolved rather than assumed is that the rules
endpoint cannot tell a missing branch from an unprotected one:

```
# torvalds/linux has no `main`. The rules endpoint does not say so.
$ gh api repos/torvalds/linux/rules/branches/main
[]
$ echo $?
0
```

`[]` with exit 0 is the identical response a real branch with no rules gives,
so the `[ -z "$rules" ]` path these rules lean on is never taken for a
nonexistent branch. Hard-coding `main`, all three reached their closing `echo`
and reported `main is unprotected`, `main does not require linear history` and
`main allows force pushes` about a branch the repository does not have — two
of them as `required`, so a `master`-default repo took two CI-blocking
failures whose details were untrue. Verified read-only against
`torvalds/linux` from an origin-only scratch clone, before and after.

When the engine cannot read the default branch — no credentials, a typo'd
remote, a dead one, `--offline` — it does not guess, and the rule
reports `skip: default branch unknown` rather than guessing at a branch or at
its protection. A skip is scored as neither pass nor fail, so an auditor
without credentials gets no verdict here rather than a false one.

That is only acceptable because the rest of the category is loud, so the
number matters and it is not sixteen. Measured against an origin naming a
repository that does not exist: **ten fail and six skip**. The ten are the
`gh_api` rules with no further precondition, each reporting
`gh api repos/OWNER/NAME failed (exit 1)`. The six are these three, plus the
three carrying `visibility: public` — visibility is unresolvable for exactly
the same reason the branch is, and it never matches an unknown. So the signal
that the *connection* rather than the repository is at fault is ten loud
failures, not thirteen and not sixteen.

### `gh.branch-protection` is `recommended`, and why the other two are not

The ruleset analogue of `enforce_admins` is an empty `bypass_actors` list on
the ruleset itself, which is a second call per ruleset
(`GET /repos/{owner}/{repo}/rulesets/{id}`). Anyone who can read the
repository can make that call — but per
[Get a repository ruleset](https://docs.github.com/en/rest/repos/rules?apiVersion=2022-11-28#get-a-repository-ruleset),
GitHub returns `bypass_actors` **only to a caller with write access to the
ruleset**. The response is a 200 with the field simply absent.

That is a trap rather than an inconvenience, because `null | length` in `jq`
is `0`. A check that reads `.bypass_actors | length` and compares it to `0`
concludes "no bypass actors" from a field it was never shown, and **passes** —
a silent green on the single assertion the rule exists to make. The check
therefore tests `has("bypass_actors")` first, and a non-admin auditor gets

```
ruleset 11147891 applies to main but GitHub withheld its bypass_actors list,
which it returns only to a caller with write access to the ruleset, so admin
bypass is unverified — re-run as a repo admin.
```

which is a permissions artifact, not a finding — the same class as
`security_and_analysis` below. Reporting it is right; **blocking a CI gate on
it is not**, so this one rule is `recommended`, and the real permission
behaviour makes that demotion more necessary rather than less: the withheld
field is the *ordinary* response for a non-admin, on every ruleset-protected
repo — twelve of the sixteen in this org — where the earlier (wrong)
rationale imagined a rare failed read. Promoting this rule to `required`
would hand a CI-blocking failure to every non-admin auditing a repo that is
in fact correctly protected. `gh.linear-history` and `gh.no-force-push` stay
`required`: both answer from the rules endpoint and the classic endpoint
alone, and neither needs the per-ruleset read.

The non-admin response above is **simulated, not observed**: the token used
for every other measurement on this page has admin on all sixteen repos, and
the only read-only way to produce a withheld field is to delete it from a
real response. `tests/docs-claims.test.sh` does exactly that, with
`jq 'del(.bypass_actors)'` applied to a captured
`GET /repos/{o}/{r}/rulesets/{id}` body, and asserts the rule fails rather
than passes.

Promote `gh.branch-protection` back to `required` once the engine can
distinguish "cannot see this" from "this is not configured" — today the
`command` check has only pass and fail to work with.

### One limit that remains

- **`enforcement: evaluate` and `enforcement: disabled` rulesets** do not
  appear in the rules endpoint's response at all, which is the behaviour we
  want — a ruleset in evaluate mode is not enforcing anything — but it does
  mean a repo can look unprotected here while showing rules in the UI.

## Failure modes that are not findings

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

`gh.branch-protection` asks whether anyone can bypass the protection on
`main` — `enforce_admins.enabled` under classic protection, an empty
`bypass_actors` list under a ruleset. That specific question, rather than the
mere existence of a protection rule, is the point.

By default, classic branch protection does not apply to repository
administrators.
Required reviews, required status checks, required linear history — an admin
bypasses all of them. On a small team, where most of the people pushing are
admins, that means the CI gate is theater for precisely the accounts most able
to break `main` at 2am on a Friday, and the protection page still shows every
rule as switched on while it is being routinely bypassed. Nothing in the UI
tells you the rule was not enforced.

Turning on "Do not allow bypassing the above settings" makes the protection
rule mean what it says. It is the difference between a policy and a note.

Rulesets invert the default: nobody bypasses a ruleset unless they are named
in its `bypass_actors` list, so an active ruleset with an empty list is
already the stronger position. That is why the check treats the two as
equivalent — and why it has to read the ruleset itself to find out, which is
the extra call that keeps this rule `recommended`. An *empty* list and a
*withheld* list are not the same answer, and the check does not treat them
as one; see the demotion rationale above.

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

A third reason arrived with the two-mechanism fix: a remedy would now have to
choose *which* mechanism to write. Adding classic protection to a repo
already governed by a ruleset stacks two overlapping systems whose combined
effect is not obvious from either one's settings page, and writing a ruleset
means `POST /repos/{owner}/{repo}/rulesets` with a full rule set and target
pattern. The right choice depends on what the org already does; a tool should
not guess.

Apply them in the GitHub UI, or by hand — a full `PUT` payload built from the
current settings for classic protection, or an edit to the ruleset that
targets `main`.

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
- `gh.linear-history`, `gh.no-force-push`. A merge commit on `main` cannot be
  undone without rewriting published history, and a force push to `main` is
  unrecoverable from the repository itself. Both answer from the rules
  endpoint and the classic protection endpoint, neither of which needs
  permissions beyond reading the repository.
- `gh.secret-scanning`, `gh.push-protection`, `gh.private-vuln-reporting`.
  Standing security exposure on a public repository, and the last of the three
  is what makes the `required` `docs.security-policy` rule mean anything.

`recommended` — reported, does not block:

- `gh.branch-protection`. The assertion is right for both mechanisms, but
  confirming it for a ruleset needs `GET /repos/{owner}/{repo}/rulesets/{id}`,
  and GitHub withholds `bypass_actors` from any caller without write access to
  the ruleset — the ordinary case for a non-admin auditor. A permissions
  artifact should be reported, not used to block a build. See the section
  above.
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
