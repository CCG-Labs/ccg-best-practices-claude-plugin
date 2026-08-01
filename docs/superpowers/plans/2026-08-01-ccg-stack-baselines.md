# CCG Per-Stack Baselines Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `baseline/stacks/{bash,cloudformation,typescript,python}.yaml` and their assets, so a repo is audited against the linting, formatting, and CI standards of the languages it actually contains — and close the engine and test-harness debts plan 2 recorded, before four stacks multiply them.

**Architecture:** Content against the plan-1 engine, plus three bounded engine changes plan 2 proved are needed. Bash and CloudFormation are ports of tested material from the personal `quality-baseline` skill; TypeScript and Python are new. This is the first plan to use `merge_asset`, which is how per-stack Dependabot ecosystems and pre-commit hooks compose onto the core assets.

**Tech Stack:** YAML manifests, `assets/` templates, Markdown references, bash tests.

**Scope:** Plan 3 of 4. Plan 1 (engine) and plan 2 (core baseline, PR #2) are done. Plan 4 adds the four `/ccg:*` commands.

## Global Constraints

- Every rule validates against `baseline/SCHEMA.md`, which is normative. `validate_rules` enforces it.
- `id` is namespaced by stack, not category: `bash.*`, `cfn.*`, `ts.*`, `py.*`. Category remains one of `github`/`quality`/`agent`/`docs`.
- `rationale` is required and must name the cost of getting it wrong. It is what a user reads at the moment of failure.
- `severity: required` blocks CI. Reserve it for the genuinely non-negotiable.
- Assets under `assets/<stack>/<name>`, filenames without a leading dot. Remedy `src` is relative to `assets/`.
- Tests never need network or credentials; always `--offline`.
- Executables: `#!/usr/bin/env bash` + `set -euo pipefail`. Libraries under `bin/lib/` are sourced and set no shell options.
- Everything passes `shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh` and `shfmt -d -i 2 -ci`.
- 2-space indent, `readonly` constants, no Node.js or Python runtime **in the engine** (the Python and TypeScript *assets* naturally reference their own toolchains; the engine that reads them stays bash).
- Conventional commits.
- **All three CI steps green before every commit** — lint, `bash tests/run-all.sh`, `bin/ccg-audit --offline --format text`. Plan 2 shipped a Critical because only the suite was run.
- This repo must stay green against its own baseline by complying, never by exempting. It detects as `bash`, so task 4 will make it subject to the bash stack — expect to dogfood.

## What plan 2 learned, that this plan must not relearn

Read these before writing a rule. Each cost a fix round.

1. **`file_matches` has no negation.** Every "must not contain" assertion is a `command` check. But a `command` check whose target is missing exits non-zero in a way that often inverts to a false `pass` — so gate it with `applies_when: {path_exists: ...}` rather than a shell guard inside the `cmd`. `baseline/SCHEMA.md`'s Authoring notes state this normatively.
2. **A `command` check must name the file and the reason in its output.** Use the `if`/`echo`/`exit 1` form, never a bare `!`, or the operator sees `exit 1, want 0:` and nothing else.
3. **Never claim behaviour you have not measured.** Documentation contradicted reality eight times in plan 2. `tests/docs-claims.test.sh` now pins documented claims; **every behavioural sentence you write about a rule must be registered there.**
4. **Mutation-test every assertion.** Revert the code it covers, confirm red, restore. Eight assertions shipped green against broken code in plan 2; every one was caught this way and no other.
5. **A rule that passes vacuously is worse than no rule.** Two separate `required` rules shipped green on the worst possible input before review caught them.

## File Structure

| File | Responsibility |
|---|---|
| `bin/ccg-audit` | Tasks 1: `{default_branch}` resolution, `ssh://` slug parsing, unrecognised-origin warning |
| `bin/lib/manifest.sh` | Task 1: accept the new placeholder in validation |
| `tests/lib/audit-cache.sh` | Task 2: one audit per fixture instead of one per assertion |
| `baseline/stacks/<stack>.yaml` | One file per stack, loaded only when that stack is detected |
| `assets/<stack>/*` | Per-stack templates, including the merge fragments |
| `references/<stack>.md` | Per-stack rationale, in the shape `references/quality.md` established |
| `tests/baseline-<stack>.test.sh` | One test file per stack, so a stack can be worked on without a 4-minute suite |

Splitting the tests per stack is deliberate: `tests/baseline-core.test.sh` is already 2 minutes and adding four stacks to it would make the inner loop unusable.

---

### Task 1: Engine follow-ups

**Files:**
- Modify: `bin/ccg-audit`, `bin/lib/manifest.sh`, `baseline/SCHEMA.md`, `baseline/core.yaml`
- Test: `tests/audit.test.sh`, `tests/manifest.test.sh`, `tests/docs-claims.test.sh`

**Interfaces:**
- Consumes: `_ccg_repo_slug`, `_ccg_rule_applies`, and the `visibility`/`online` resolution pattern from plan 2
- Produces: a `{default_branch}` placeholder usable in `gh_api` `check.path` and in `command` checks; `ssh://` slug support; a warning when a GitHub-looking origin yields no slug

Three debts plan 2 recorded. All three are small, and all three make existing rules honest rather than adding new surface.

**1a. `{default_branch}`.** Three rules currently hard-code `main`, so a repo on `master`/`trunk` takes two `required` failures. Plan 2's residual pass made the message honest ("the default branch is master, not main; this rule only reads main") but it still blocks. Resolve the default branch once per run, the same way `visibility` is resolved — lazily, only when a loaded rule needs it, cached, and never guessed when unknown. Then replace the hard-coded `main` in `gh.branch-protection`, `gh.linear-history` and `gh.no-force-push`.

**1b. `ssh://` origins.** `ssh://git@github.com/owner/repo.git` is a legitimate GitHub remote that `_ccg_repo_slug` does not recognise. It yields an empty slug, so all sixteen github rules silently skip — the whole category goes inert with no signal.

**1c. The warning.** Independently of 1b: when `origin` exists and looks like GitHub but the slug comes back empty, write one line to stderr. Silence is the worst outcome; a user who sees sixteen skips deserves to know why.

- [ ] **Step 1: Write the failing tests**

Add to `tests/audit.test.sh`, using the existing `mktemp -d` + `TMP_DIRS` idiom:

```bash
# ssh:// is a legitimate GitHub remote form. Before this, it yielded an empty
# slug and every github rule skipped with no indication anything was wrong.
for url in \
  "ssh://git@github.com/CCG-Labs/thing.git" \
  "ssh://git@github.com/CCG-Labs/thing"; do
  d="$(mktemp -d)"; TMP_DIRS+=("$d")
  git -C "$d" init -q
  git -C "$d" remote add origin "$url"
  assert_eq "ssh:// origin resolves ($url)" "CCG-Labs/thing" \
    "$("$AUDIT" --repo "$d" --baseline "$BASELINE" --offline --format json | jq -r .repo)"
done

# A GitHub-looking origin the parser cannot handle must say so, not go quiet.
d="$(mktemp -d)"; TMP_DIRS+=("$d")
git -C "$d" init -q
git -C "$d" remote add origin "https://github.example.invalid/o/r.git"
err="$("$AUDIT" --repo "$d" --baseline "$BASELINE" --offline --format json 2>&1 >/dev/null || true)"
assert_eq "an unparseable origin still yields a null repo" "null" \
  "$("$AUDIT" --repo "$d" --baseline "$BASELINE" --offline --format json 2>/dev/null | jq -r .repo)"
```

For the warning, decide what "looks like GitHub" means and assert the exact case you implement — do not assert on a substring that a future edit could satisfy accidentally.

For `{default_branch}`, follow the shape of plan 2's `visibility` tests: a manifest whose rule uses the placeholder must resolve it when online, and the rule must be skipped or honestly reported when the value is unknown. Assert with a PATH-injected fake `gh` that counts calls, exactly as the `visibility` tests do — one call per run, zero when no loaded rule uses the placeholder, zero under `--offline`.

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/audit.test.sh`
Expected: ssh:// assertions fail (`repo` is `null`); the default-branch assertions fail because the placeholder is unrecognised.

- [ ] **Step 3: Implement**

In `bin/ccg-audit`, extend `_ccg_repo_slug`'s `case` with the `ssh://git@github.com/` form. Keep the existing forms byte-identical — `tests/audit.test.sh` pins all four.

Add `_ccg_default_branch`, mirroring `_ccg_repo_visibility`: resolved after `load_rules`/`validate_rules`, only when `jq -e 'any(.[]; ...)'` finds a rule that needs it, cached, empty when unknown. Plan 2 shipped this wrong twice — first the cache lived inside a `$(...)` subshell and died with it, then the resolution was eager and fired on every run. Read how `visibility` ended up and follow it exactly.

Substitute `{default_branch}` in `check.path` where `{owner_repo}` is already substituted. Decide deliberately whether it also substitutes into `command` `cmd` strings; `SCHEMA.md` currently states `remedy.cmd` is passed to `bash -c` unexpanded, so if you extend substitution there, that sentence must change with it and the change must be registered in `tests/docs-claims.test.sh`.

When the default branch is unknown, a rule using the placeholder must not guess. Skip is the honest answer.

- [ ] **Step 4: Update the three branch rules**

Replace the hard-coded `main` in `gh.branch-protection`, `gh.linear-history`, `gh.no-force-push`, and delete the "the default branch is master, not main" fallback message those rules now carry — it becomes unreachable. Verify read-only against a `master`-default repo (`torvalds/linux` via an origin-only scratch clone works) that the rules now evaluate the real branch.

**No write calls.** Read-only `gh` GETs only.

- [ ] **Step 5: Documentation**

Add `{default_branch}` to `baseline/SCHEMA.md`'s placeholder documentation beside `{owner_repo}`, and add the `ssh://` form to whatever documents slug parsing. Register both claims in `tests/docs-claims.test.sh`.

- [ ] **Step 6: Mutation-test, verify, commit**

```bash
bash tests/run-all.sh
shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
shfmt -d -i 2 -ci bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
bin/ccg-audit --offline --format text
git add bin baseline tests
git commit -m "feat: resolve the default branch and accept ssh:// origins"
```

Revert each change in turn and confirm the covering assertion goes red.

---

### Task 2: Test harness — performance and the guard gaps

**Files:**
- Create: `tests/lib/audit-cache.sh`
- Modify: `tests/baseline-core.test.sh`, `tests/docs-claims.test.sh`, `tests/run-all.sh`

**Interfaces:**
- Produces: `cached_audit <repo> [extra-args...]` printing the JSON report, computing it once per (repo, args) and reusing it; `cached_status <repo> <rule-id>` layered on top. Every later task uses these instead of calling `ccg-audit` per assertion.

The suite takes **190 seconds**, almost all of it `tests/baseline-core.test.sh` running one full audit per assertion. Four stack test files would make the inner loop unusable, and a slow suite is one people stop running.

Three guard gaps plan 2 parked, all cheap, all in this file's neighbourhood:
- The "no bare `exit 1, want 0:` detail" guard reaches 4 of 10 command rules. Reverting `agent.settings-local-ignored` to the bare form stays green.
- The slug-pinning guard filters on `.remedy.type == "command"`, so the three `check.cmd` slug pipelines are unguarded. A break there corrupts what a `required` rule audits, not merely what it writes.
- `tests/docs-claims.test.sh` pins chosen phrases rather than semantics, and nothing forces a *new* documented claim to be registered.

- [ ] **Step 1: Write the cache**

`tests/lib/audit-cache.sh`, sourced not executed:

```bash
#!/usr/bin/env bash
# Memoises ccg-audit runs within a single test file. A full audit costs
# ~1s and the suite made 27 of them against the same handful of fixtures.
#
# Provides:
#   cached_audit <repo> [args...]   → the JSON report, computed once per key
#   cached_status <repo> <rule-id>  → one rule's status from that report

declare -A _CCG_AUDIT_CACHE

cached_audit() {
  local repo="$1"
  shift
  local key="$repo|$*"
  if [ -z "${_CCG_AUDIT_CACHE[$key]+set}" ]; then
    _CCG_AUDIT_CACHE[$key]="$("$AUDIT" --repo "$repo" --baseline "$BASELINE" \
      --offline --format json "$@" 2> /dev/null || true)"
  fi
  printf '%s\n' "${_CCG_AUDIT_CACHE[$key]}"
}

cached_status() {
  cached_audit "$1" | jq -r --arg id "$2" '.results[] | select(.id == $id) | .status'
}
```

`declare -A` needs bash 4, which the project already requires. The `|| true` matters: `ccg-audit` exits 1 on a fixture with required failures, and an unguarded assignment aborts the file under `set -e` — that bug has appeared three times in this project.

The cache is per-file, so a test that mutates a fixture mid-file must not reuse a stale entry. Either avoid mutating fixtures (preferred) or expose a `cache_reset` and call it after any mutation. Say which you did.

- [ ] **Step 2: Convert `tests/baseline-core.test.sh`**

Replace `status_of` with `cached_status`. Keep every assertion's text and meaning identical — this is a performance change, not a coverage change. Assertion count before and after must match exactly; report both.

- [ ] **Step 3: Measure**

```bash
/usr/bin/time -f "%e s" bash tests/baseline-core.test.sh
/usr/bin/time -f "%e s" bash tests/run-all.sh
```

Record both in your report against the 190s baseline. If the improvement is under 2×, say so rather than claiming success — the point is a usable inner loop, and a cache that misses is worth knowing about.

- [ ] **Step 4: Close the three guard gaps**

Extend the bare-detail guard to reach every `command`-check rule, not the four that happen to fail on the two fixtures it uses. The scaffolded resting-state repo and a fixture with a `.git` between them reach six more. Mutation-test by reverting `agent.settings-local-ignored` to the bare one-liner and confirming red — that exact mutation is currently green.

Extend the slug-pinning assertion to cover `.check.cmd` alongside `.remedy.cmd`, and assert the pipelines are *identical* rather than merely present, which is what `references/github.md` promises.

For `docs-claims.test.sh`'s registration gap: add the cheapest mechanism that makes an unregistered claim visible. A marker convention the test greps for, or a count, or a list of files it must cover. It does not have to be airtight — it has to make the omission noticeable, which nothing currently does.

- [ ] **Step 5: Verify and commit**

All three CI steps, plus mutation results for each guard change.

```bash
git add tests
git commit -m "perf: memoise audits per fixture, and close three guard gaps"
```

---

### Task 3: Requalify `quality.ci-workflow`, and the remaining core minors

**Files:**
- Create: `assets/core/baseline.yml`
- Modify: `baseline/core.yaml`, `assets/core/*`, `references/quality.md`, `tests/baseline-core.test.sh`, `tests/docs-claims.test.sh`

Plan 2 demoted `quality.ci-workflow` to `recommended` because no stack-independent asset could satisfy it, and recorded the intended answer in `references/quality.md`: a `required` rule with a narrowed assertion — *a workflow runs this repo's pre-commit hooks on every push and PR* — satisfied by a shipped asset, with "CI runs the tests" becoming a per-stack `required` rule in the stack manifests. Deliver that.

`assets/core/baseline.yml` runs `pre-commit run --all-files`. That is a real gate over the core baseline's own quality bar (gitleaks, `check-yaml`, `check-json`, the whitespace fixers) and it is honest about being narrower than "CI runs your tests".

**The risk to handle deliberately:** scaffolding a workflow immediately activates three `required` rules against an asset this repo cannot execute — `quality.ci-permissions`, `quality.actions-sha-pinned`, `quality.no-static-aws-keys`. A mistake there is a red CI in every client repo on day one. Add a fixture that copies the asset into `.github/workflows/` and asserts all three pass, and SHA-pin every `uses:` in the asset.

Also close, all recorded in plan 2's ledger:
- `agent.claude-md-not-placeholder`. Two of three placeholder-bearing assets are policed; a scaffolded `CLAUDE.md` is entirely HTML comments and scores green. Same shape as the two existing placeholder rules.
- `assets/core/pre-commit-config.yaml` pins `rev:` to tags in a baseline whose flagship argument is that tags are mutable. Either pin SHAs or state the exemption in `references/quality.md` and register the claim.
- Rename `assets/core/settings-fragment.json` — it is a `copy_asset`, and `-fragment` is a leftover from an abandoned `merge_asset` design that will mislead this plan's later tasks.
- `docs.license`'s severity is unpinned by any assertion; promoting it would silently break the headline claim.
- `README.md:59` says "empty directory" where the test asserts an empty *git* directory.

- [ ] **Step 1: Write the assertions** — `quality.ci-workflow` fails on a repo with no workflows, passes on the scaffolded asset, and the three negative CI rules all pass against that asset. Plus one per closed minor.
- [ ] **Step 2: Run to verify they fail.**
- [ ] **Step 3: Write `assets/core/baseline.yml`**, SHA-pinned, with `permissions: contents: read` and no static credentials.
- [ ] **Step 4: Narrow `quality.ci-workflow`'s assertion and rationale, restore `severity: required`.** The rationale must say what it does and does not assert — a reader who thinks this proves their tests run is worse off than one who knows it does not.
- [ ] **Step 5: Close the five minors.**
- [ ] **Step 6: Re-verify the headline claim.** An empty git repo plus one `ccg-apply` must still yield zero `required` failures. `quality.ci-workflow` moves from the four remaining findings into the satisfied set; confirm the resting state is now three findings and update whatever asserts it.
- [ ] **Step 7: All three CI steps, mutation tests, commit.**

---

### Tasks 4-7: The four stacks

The four stack tasks share one shape. Each delivers `baseline/stacks/<stack>.yaml`, `assets/<stack>/*`, `references/<stack>.md`, `tests/baseline-<stack>.test.sh`, and fixtures. Each follows the same steps; only the content differs.

**The shared step sequence, for each of tasks 4-7:**

- [ ] **Step 1: Build fixtures** — a `<stack>-bare` repo that triggers detection but satisfies nothing, and a `<stack>-compliant` repo that satisfies every file-based rule. Both under `tests/testdata/baseline/`. Remember `.ccgignore` already prunes `tests/testdata` from this repo's own detection; verify with `bin/ccg-audit --offline --format json | jq .stacks` that adding fixtures does not change what this repo detects.
- [ ] **Step 2: Write the assertions** using `cached_status` from task 2. Every rule needs bare-fails, compliant-passes, and — where it has a non-`manual` remedy — passes-after-`ccg-apply`.
- [ ] **Step 3: Run; confirm they fail for the right reason.**
- [ ] **Step 4: Write the assets.**
- [ ] **Step 5: Write the rules and `references/<stack>.md`.**
- [ ] **Step 6: Wire the merge fragments** (see below).
- [ ] **Step 7: Mutation-test every assertion.**
- [ ] **Step 8: All three CI steps; dogfood if this repo is affected; commit.**

**The `merge_asset` wiring, common to all four.** This plan is the first real use of `merge_asset`, and plan 1 built it with three data-loss paths that took three fix rounds to close. Two composition points per stack:

```yaml
# .github/dependabot.yml — core ships only the github-actions ecosystem
remedy:
  type: merge_asset
  src: <stack>/dependabot-fragment.yml
  dest: .github/dependabot.yml
  strategy: append_unique
  path: .updates
  key: package-ecosystem

# .pre-commit-config.yaml — core ships the language-agnostic hooks
remedy:
  type: merge_asset
  src: <stack>/precommit-fragment.yaml
  dest: .pre-commit-config.yaml
  strategy: append_unique
  path: .repos
  key: repo
```

`append_unique` is idempotent by construction, but plan 2's idempotence assertion has never been able to fail because every remedy so far is `copy_asset`. **Task 4 is where that assertion becomes live** — verify it genuinely fires by running `ccg-apply` twice and diffing, and confirm the assertion would go red if the merge duplicated an entry. Say so explicitly in your report; it is the first real exercise of the hardest code in the engine.

Note also that a target array of scalars with a `key` set is a deliberate hard failure, and that YAML comments and anchors survive a merge — both properties plan 1 fixed and tested. Do not re-derive them; do rely on them.

---

### Task 4: Bash stack

**Port, do not reinvent.** The source is `/home/brian/.claude/skills/quality-baseline/`:
- `references/bash.md` — the compliance bar, already written
- `assets/bash/{lint-bash.sh,lint-bash.test.sh,.semgrep.yml,.editorconfig}` and `assets/bash/testdata/bash/{good,bad}.sh`
- `assets/pre-commit/pre-commit-config-fragment.yaml` and `assets/github-actions/quality.yml`

The `.semgrep.yml` carries seven house rules — `no-curl-pipe-shell`, `no-eval`, `rm-rf-unguarded-variable`, `no-predictable-tmp-path`, `function-naming-lower-snake-case`, `constant-should-be-readonly`, `no-backticks`. Port all seven verbatim; they encode real incidents.

Rules to write, from `references/bash.md`'s "Required files" and "Required wiring":

| id | severity | asserts |
|---|---|---|
| `bash.lint-script` | required | `scripts/ci/lint-bash.sh` exists |
| `bash.lint-script-self-test` | recommended | `scripts/ci/lint-bash.test.sh` and its fixtures exist |
| `bash.semgrep-config` | required | `.semgrep.yml` exists and defines all seven house rule ids |
| `bash.editorconfig-sh` | recommended | `.editorconfig` has a `[*.sh]` section with the five required settings |
| `bash.precommit-hook` | required | `.pre-commit-config.yaml` wires `lint-bash.sh` scoped to `\.sh$` |
| `bash.ci-job` | required | a workflow runs `lint-bash.sh` over tracked `.sh` files |
| `bash.shellcheck-clean` | required | `command` — `lint-bash.sh` passes over the repo's own `.sh` files |

`bash.semgrep-config` and `bash.editorconfig-sh` are content checks over structured files: use `file_matches` with `query`, not a grep. Plan 2's Authoring notes are explicit that `query` + `expect` is the right shape for YAML and JSON, and that a hand-written negation is where false passes come from.

`bash.shellcheck-clean` shells out to the repo's own linter. It is the only rule here that executes repo code — think about whether that is acceptable in an audit tool and say what you concluded. If it stays, it must honour `CCG_OFFLINE` if the linter reaches the network, and it must not be the reason an audit takes minutes.

**Important:** the source `references/bash.md` says a CI job's name is *intended* to become a required branch-protection check but that enabling it is a human-confirmed step, and that a file-based audit must not query live branch protection or treat its absence as a gap. Plan 2's `gh.*` rules do query it, deliberately and gated on `applies_when: {remote: github}`. These are consistent — one is about the file audit, the other about the GitHub audit — but say so in `references/bash.md` so a reader does not think they contradict.

**This repo is a bash repo.** Adding this stack subjects it to every rule above. Expect the self-audit to go red and fix it by complying. That is the point.

---

### Task 5: CloudFormation stack

Source: `references/cloudformation.md` and `assets/cloudformation/{lint-cfn.sh,lint-cfn.test.sh,.cfnlintrc}` plus `testdata/cfn/{good,bad}.yaml` in the same skill directory.

| id | severity | asserts |
|---|---|---|
| `cfn.lint-script` | required | `scripts/ci/lint-cfn.sh` exists |
| `cfn.lint-script-self-test` | recommended | the self-test and its fixtures exist |
| `cfn.lintrc` | required | `.cfnlintrc` exists and declares at least one region |
| `cfn.precommit-hook` | required | pre-commit wires `lint-cfn.sh` over the template path |
| `cfn.ci-job` | required | a workflow runs `lint-cfn.sh` over tracked templates |
| `cfn.nag-suppressions-justified` | recommended | `manual` — every `cfn_nag` suppression carries a justification |

The source document has a section on handling findings against already-deployed infrastructure: suppress with an inline `Metadata.cfn_nag.rules_to_suppress` entry and a justification rather than silently changing live infrastructure, and new or changed resources must pass clean. Port that reasoning into `references/cloudformation.md` — it is the kind of judgement a `manual` rule exists to carry.

`.cfnlintrc`'s shipped content is `regions: [us-east-1]`. A repo deploying elsewhere must edit it, which makes `cfn.lintrc` the same placeholder shape as `docs.security-policy-configured`: the file existing is not the same as the file being right. Decide whether to add a companion rule and say why.

---

### Task 6: TypeScript stack

New work, no port. The design spec's stack table specifies: tsconfig, eslint flat config, prettier, vitest, `exports`/`publishConfig` package.json rules, and `ci.yml`/`release.yml` with npm provenance.

The npm packaging rules come from the `create-repo` material and are unusually specific — port the reasoning, not just the assertions:

| id | severity | asserts |
|---|---|---|
| `ts.tsconfig` | required | `tsconfig.json` exists |
| `ts.strict` | required | `compilerOptions.strict` is true |
| `ts.declaration-map` | recommended | `declarationMap` is true — consumers get go-to-definition into source |
| `ts.eslint-config` | required | a flat config exists |
| `ts.prettier` | recommended | prettier is configured |
| `ts.test-runner` | required | vitest is a devDependency and a `test` script exists |
| `ts.ci-runs-tests` | required | a workflow runs the test script |
| `ts.exports-field` | recommended | `applies_when` package is a library; `exports` is defined |
| `ts.exports-package-json` | required | `applies_when` `exports` is defined; `./package.json` is listed in it |
| `ts.publish-access` | recommended | scoped package sets `publishConfig.access` |
| `ts.publish-provenance` | recommended | `publishConfig.provenance` is true |
| `ts.repository-url` | recommended | `repository.url` matches the origin — provenance attestation requires it |
| `ts.files-allowlist` | recommended | `files` is an explicit allowlist |
| `ts.no-install-scripts` | recommended | no `postinstall` in this package |

`ts.exports-package-json` is the sharpest of these and worth its `required`: defining `exports` without listing `./package.json` blocks every tool that reads it directly — version checks, bundler analysis, monorepo tooling — with `ERR_PACKAGE_PATH_NOT_EXPORTED`. It is a footgun that only bites consumers, which is exactly the kind of thing a baseline should catch.

Several of these apply only to published libraries, not applications. `applies_when` has no "is a library" predicate. Do not add one — express it with `path_exists`/`path_absent` where you can, gate on something honest, or make the rule `recommended` and say in its rationale when it does not apply. Adding engine surface for this is out of scope; say what you chose.

All the `package.json` rules are `file_matches` with `query` against a JSON target, which `jq` handles natively. Watch the `expect` quoting trap: an unquoted `expect: false` fails closed on every repo, as `SCHEMA.md` now documents.

---

### Task 7: Python stack

New work. The design spec specifies ruff (lint and format), mypy, pytest, and a uv-based `pyproject.toml`.

| id | severity | asserts |
|---|---|---|
| `py.pyproject` | required | `pyproject.toml` exists |
| `py.ruff-config` | required | ruff is configured |
| `py.ruff-format` | recommended | ruff format is used rather than a second formatter |
| `py.mypy-config` | recommended | mypy is configured |
| `py.mypy-strict` | recommended | strict mode is on |
| `py.test-runner` | required | pytest is a dev dependency |
| `py.ci-runs-tests` | required | a workflow runs pytest |
| `py.lockfile` | recommended | `uv.lock` is committed |
| `py.requires-python` | recommended | `project.requires-python` is set |
| `py.no-setup-py` | recommended | `path_absent` `setup.py` — `pyproject.toml` supersedes it |

`pyproject.toml` is TOML and the engine's `file_matches` `query` path uses `yq` for non-JSON targets. **Verify that mikefarah `yq` can read TOML in the installed version before writing a single `query` rule** — if it cannot, these become `command` checks with a different shape, and the whole table changes. Establish this in Step 1 and report it; do not discover it in Step 5.

---

### Task 8: Multi-stack integration

**Files:** `tests/baseline-integration.test.sh`, `README.md`, `baseline/SCHEMA.md`, `.ccgignore` if needed

The stacks have only ever been tested alone. This task proves they compose.

- [ ] **Step 1: A polyglot fixture** — one repo containing bash, TypeScript, and Python. Assert `detect_stacks` reports all three, that `load_rules` loads core plus exactly those three stack files, that no rule id collides across manifests, and that the audit reports rules from every one.
- [ ] **Step 2: Composed remedies** — run `ccg-apply` on the polyglot fixture and assert the merge targets are correct: `.github/dependabot.yml` gains one `updates` entry per stack with no duplicates, `.pre-commit-config.yaml` gains each stack's hooks, and both files remain valid. Run it twice and assert idempotence — with three stacks merging into two shared files, this is the strongest idempotence evidence the project will have.
- [ ] **Step 3: Scaffold-to-green per stack** — for each stack alone and for the polyglot fixture, an empty repo plus one `ccg-apply` must reach zero `required` failures, or every remaining `required` failure must have `remedy_available: false` and an honest reason. Report the resting state for each. This is where a stack whose `required` rule has no working remedy will surface.
- [ ] **Step 4: Detection precision** — assert a repo with a vendored `node_modules` containing `.py` files does not detect as Python, and that `.ccgignore` still works. Plan 1's prune list is tested, but not against four stacks at once.
- [ ] **Step 5: Docs** — update `README.md`'s summary to cover the stacks, and add to `baseline/SCHEMA.md` whatever the stack manifests taught about authoring. Register every new claim in `tests/docs-claims.test.sh`.
- [ ] **Step 6: Full verification** — all three CI steps, the suite runtime measured against task 2's figure, and a final read of the whole `baseline/` tree for coherence: do the four stacks use `required` consistently with each other and with core?

---

## What plan 4 depends on

Plan 4 (commands and skills) shells out to `bin/ccg-audit --format json` and `bin/ccg-apply`, and branches on `remedy.type` to decide what needs confirmation. It needs no engine change from this plan. It does need the stack manifests to exist for `/ccg:new-repo` to scaffold a stack-appropriate repo, which is why it comes after.
