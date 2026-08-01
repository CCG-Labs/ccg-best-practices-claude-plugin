# CCG Core Baseline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fill `baseline/core.yaml` with the stack-independent CCG Labs standard — GitHub configuration, quality gates, agent-facing files, and docs — plus the `assets/` templates that remediate them and the `references/` prose that justifies them.

**Architecture:** Pure content against the engine built in plan 1, with one small engine addition (`applies_when.visibility`) that the content cannot be written correctly without. Every rule is authored against `baseline/SCHEMA.md`, which `validate_rules` enforces. Every task ends with fixture-based assertions proving the new rules fail on a bare repo and pass after `ccg-apply`.

**Tech Stack:** YAML manifests, `assets/` file templates, Markdown references, bash tests.

**Scope:** This is plan 2 of 4 — the split changed. Plan 1 (engine) is merged as PR #1. This plan does the **core, stack-independent** baseline only. Per-stack manifests and assets (bash, cloudformation, typescript, python) become plan 3; the four `/ccg:*` commands and the skill migration become plan 4. Core alone is comparable in size to plan 1, and it delivers something useful on its own: any repo can be audited and remediated against the standard even before a single stack manifest exists.

## Global Constraints

- Every rule validates against `baseline/SCHEMA.md`. That file is normative; the design spec's rule-schema section is superseded. When a rule needs a shape the schema does not allow, change the schema and the engine deliberately (task 1 is the only planned instance) — never work around it with a looser rule.
- `id` is dotted and namespaced by category: `gh.*`, `quality.*`, `agent.*`, `docs.*`.
- `rationale` is required and must say *why*, not *what*. It is what a user reads when a rule fails at an inconvenient moment.
- `severity: required` means a failure makes `ccg-audit` exit 1 and blocks CI. Use it only where the practice is genuinely non-negotiable. Everything else is `recommended`.
- Every `gh_api` rule carries `applies_when: {remote: github}` and an explicit `expect`. `validate_rules` does not enforce `expect` for `gh_api` — omitting it silently compares against `""`.
- Assets live under `assets/<group>/<name>`; `src` paths in remedies are relative to `assets/`.
- Tests never require network or GitHub credentials. Every test invocation passes `--offline`, which makes every `gh_api` rule report `skip`.
- Bash: `#!/usr/bin/env bash`, `set -euo pipefail` for executables, 2-space indent, `readonly` constants, passes `shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh` and `shfmt -d -i 2 -ci`.
- Conventional commit messages.
- Supported platform is Linux with GNU coreutils.

## What cannot be tested, and what to do about it

`gh_api` rules cannot be exercised end to end: the suite forbids network and credentials, so every one of them reports `skip`. Three consequences the implementer must accept rather than paper over:

1. A wrong API path or `jq` expression will not be caught by any test. It surfaces as a `fail` at runtime, which reads like a legitimate finding. **Every `gh_api` path and `jq` expression must be verified against the live GitHub REST documentation at authoring time**, and the doc URL recorded in `references/github.md` beside the rule.
2. Tests can assert only that these rules load, validate, and `skip` under `--offline`. Write exactly those assertions and do not dress them up as coverage of the check itself.
3. Where the shape of a response is genuinely uncertain, prefer a `manual` check pointing at `references/github.md` over a `gh_api` check that might be quietly wrong. A rule that says "a human should look at this" is honest; a rule that always fails is noise that trains people to ignore the audit.

## File Structure

| File | Responsibility |
|---|---|
| `bin/ccg-audit` | Task 1 only: `applies_when.visibility` gate and the cached visibility lookup |
| `bin/lib/manifest.sh` | Task 1 only: accept `visibility` as an `applies_when` key |
| `baseline/core.yaml` | Every stack-independent rule, grouped by category with comment banners |
| `assets/core/*` | Templates the core remedies copy or merge |
| `references/github.md` | Rationale and the doc URL for every `gh_api` and `manual` GitHub rule |
| `references/quality.md` | Rationale for the quality-category rules |
| `tests/baseline-core.test.sh` | Fixture-based assertions for the core rules |
| `tests/testdata/baseline/bare/` | A repo satisfying nothing — the failing fixture |
| `tests/testdata/baseline/compliant/` | A repo satisfying every file-based core rule |

`baseline/core.yaml` will reach roughly 400 lines. That is acceptable for a data file read top-to-bottom by rule authors, and splitting it per category would fight `load_rules`, which reads exactly `core.yaml` plus `stacks/<stack>.yaml`.

---

### Task 1: `applies_when.visibility`

**Files:**
- Modify: `bin/lib/manifest.sh` (the `applies_when` key set)
- Modify: `bin/ccg-audit` (`_ccg_rule_applies`, plus a cached visibility lookup)
- Modify: `baseline/SCHEMA.md` (the `applies_when` table)
- Test: `tests/audit.test.sh`, `tests/manifest.test.sh`

**Interfaces:**
- Consumes: `_ccg_rule_applies` and `_ccg_repo_slug` from `bin/ccg-audit`; the `CCG_APPLIES_WHEN_KEYS` closed set in `bin/lib/manifest.sh`
- Produces: `applies_when: {visibility: public|private}` — a rule with it reports `status: skip` unless the repo's GitHub visibility matches. Every later task depends on this for the public-only security rules.

**Why this exists:** `applies_when` currently supports `remote`, `path_exists`, and `path_absent`. Private vulnerability reporting, secret scanning push protection, and CodeQL are free and expected on public repos and either unavailable or licence-gated on private ones. Without a visibility gate every private repo collects three permanent false failures, and the standard response to a permanently-failing rule is to stop reading the audit.

- [ ] **Step 1: Write the failing tests**

Add to `tests/manifest.test.sh`, after the existing `applies_when` assertions:

```bash
rules='[{"id":"v.ok","category":"github","severity":"recommended",
  "applies_when":{"visibility":"public"},
  "check":{"type":"file_exists","path":"X"},"rationale":"r"}]'
assert_exit_code "applies_when.visibility validates" 0 validate_rules "$rules"

rules='[{"id":"v.bad","category":"github","severity":"recommended",
  "applies_when":{"visibility":"invisible"},
  "check":{"type":"file_exists","path":"X"},"rationale":"r"}]'
errors="$(validate_rules "$rules" 2>&1 || true)"
assert_contains "invalid visibility value reported" "$errors" "v.bad"
assert_exit_code "invalid visibility rejected" 2 validate_rules "$rules"
```

Add to `tests/audit.test.sh`, inside the existing offline section:

```bash
# A visibility-gated rule cannot be evaluated without asking GitHub, so
# --offline must skip it rather than guess.
vis_baseline="$WORK/vis-baseline"
mkdir -p "$vis_baseline"
cat > "$vis_baseline/core.yaml" << 'YAML'
version: 1
rules:
  - id: vis.public-only
    category: github
    severity: required
    applies_when: {visibility: public}
    check: {type: file_exists, path: NOPE.md}
    rationale: "gated on visibility"
YAML

out="$("$AUDIT" --repo "$DATA/broken" --baseline "$vis_baseline" --offline --format json)"
assert_eq "visibility rule skips when offline" "skip" \
  "$(jq -r '.results[] | select(.id == "vis.public-only") | .status' <<< "$out")"
assert_eq "a skipped visibility rule is not scored" "0" \
  "$(jq -r '.score.required.fail' <<< "$out")"
assert_exit_code "a skipped required rule still exits 0" 0 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$vis_baseline" --offline
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/manifest.test.sh; bash tests/audit.test.sh`
Expected: the manifest test fails because `visibility` is rejected as an unknown `applies_when` key; the audit test fails because the rule is evaluated and reports `fail`, not `skip`.

- [ ] **Step 3: Accept the key in the manifest schema**

In `bin/lib/manifest.sh`, add `visibility` to the `applies_when` allowed-key set, and add a value constraint alongside the existing ones so that only `public` and `private` are accepted. Follow the shape of the existing `applies_when.remote` value check, which already restricts that key to `github`.

- [ ] **Step 4: Implement the gate**

In `bin/ccg-audit`, add the lookup above `_ccg_rule_applies`:

```bash
# Repo visibility, fetched at most once per run. Prints "public", "private",
# or nothing when it cannot be determined (offline, no remote, gh failure).
_ccg_repo_visibility() {
  local slug="$1"
  if [ -n "${_CCG_VISIBILITY_CACHED:-}" ]; then
    printf '%s\n' "$_CCG_VISIBILITY_CACHE"
    return 0
  fi
  _CCG_VISIBILITY_CACHED=1
  _CCG_VISIBILITY_CACHE=""
  if [ "${CCG_OFFLINE:-0}" != "1" ] && [ -n "$slug" ]; then
    _CCG_VISIBILITY_CACHE="$(gh api "repos/$slug" --jq .visibility 2> /dev/null || true)"
  fi
  printf '%s\n' "$_CCG_VISIBILITY_CACHE"
}
```

Then extend `_ccg_rule_applies` with a branch alongside the existing `remote` / `path_exists` / `path_absent` checks:

```bash
  want="$(jq -r '.applies_when.visibility // ""' <<< "$rule")"
  if [ -n "$want" ]; then
    local actual
    actual="$(_ccg_repo_visibility "$slug")"
    if [ "$actual" != "$want" ]; then return 1; fi
  fi
```

An unknown visibility yields `""`, which never matches, so the rule skips. That is the correct failure mode: not knowing whether a repo is public is not grounds for asserting it is.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `bash tests/manifest.test.sh && bash tests/audit.test.sh && bash tests/run-all.sh`
Expected: all pass.

- [ ] **Step 6: Mutation-test the new assertions**

Revert step 4's `_ccg_rule_applies` branch, confirm the audit assertion goes red, restore. Revert step 3, confirm the manifest assertions go red, restore. An assertion that stays green against the unfixed code is a defect in the assertion — three separate reviews caught that pattern on plan 1.

- [ ] **Step 7: Document it**

In `baseline/SCHEMA.md`, add to the `applies_when` table:

```
| `visibility` | `public` \| `private`. Skips the rule unless the repo's GitHub visibility matches. Always skips under `--offline`, with no remote, or when the lookup fails — an unknown visibility never matches. Costs one cached `gh api` call per run. |
```

- [ ] **Step 8: Lint and commit**

```bash
shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
shfmt -d -i 2 -ci bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
bash tests/run-all.sh
git add bin baseline/SCHEMA.md tests
git commit -m "feat: add applies_when.visibility to gate public-only rules"
```

---

### Task 2: Test fixtures and the docs category

**Files:**
- Create: `tests/testdata/baseline/bare/.gitkeep`, `tests/testdata/baseline/compliant/*`
- Create: `tests/baseline-core.test.sh`
- Create: `assets/core/README.md`, `assets/core/CONTRIBUTING.md`, `assets/core/SECURITY.md`, `assets/core/pull_request_template.md`, `assets/core/issue_template_bug.md`
- Modify: `baseline/core.yaml` (docs category)
- Modify: `.ccgignore` if the new fixtures perturb detection

**Interfaces:**
- Consumes: `applies_when.visibility` from task 1
- Produces: `tests/baseline-core.test.sh` with a `bare` fixture helper that every later task extends; the `docs.*` rule namespace.

**Rules:**

| id | severity | check | remedy |
|---|---|---|---|
| `docs.readme` | required | `file_exists` `README.md` | `copy_asset` `core/README.md` |
| `docs.readme-not-placeholder` | recommended | `command` — see the note below on why not `file_matches` | none |
| `docs.license` | recommended | `file_exists` `LICENSE` | `manual` |
| `docs.contributing` | recommended | `file_exists` `CONTRIBUTING.md` | `copy_asset` `core/CONTRIBUTING.md` |
| `docs.security-policy` | required | `file_exists` `SECURITY.md` | `copy_asset` `core/SECURITY.md` |
| `docs.pr-template` | recommended | `file_exists` `.github/pull_request_template.md` | `copy_asset` |
| `docs.issue-template` | recommended | `file_exists` `.github/ISSUE_TEMPLATE/bug_report.md` | `copy_asset` |

`docs.readme` and `docs.license` already exist — keep their ids, rationales, and remedies exactly as they are. `tests/audit.test.sh` asserts on both, and changing them breaks plan 1's contract assertions.

**Note on `docs.readme-not-placeholder`:** `file_matches` has no negation. Express "the README is still the untouched template" as a `command` check instead:

```yaml
  - id: docs.readme-not-placeholder
    category: docs
    severity: recommended
    check:
      type: command
      cmd: '! grep -qF "TODO: describe this project" README.md'
    rationale: >-
      A scaffolded README that still says TODO is worse than none: it looks
      documented to anyone scanning the repo list and answers nothing.
```

`assets/core/README.md` must therefore contain that exact line, and the two must stay in sync. Note that coupling in a comment above the rule.

- [ ] **Step 1: Build the fixtures**

```bash
mkdir -p tests/testdata/baseline/bare tests/testdata/baseline/compliant/.github/ISSUE_TEMPLATE
touch tests/testdata/baseline/bare/.gitkeep
```

Populate `tests/testdata/baseline/compliant/` with a `README.md` that does NOT contain the placeholder line, a `LICENSE`, a `CONTRIBUTING.md`, a `SECURITY.md`, `.github/pull_request_template.md`, and `.github/ISSUE_TEMPLATE/bug_report.md`. Each may hold one line of plausible content — these prove the check finds them, not that their content is good.

- [ ] **Step 2: Write the failing test**

`tests/baseline-core.test.sh`:

```bash
#!/usr/bin/env bash
# Fixture-based assertions for the stack-independent rules in
# baseline/core.yaml. Always --offline: every gh_api rule reports skip, and
# the suite must never need network or GitHub credentials.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly ASSETS="$SCRIPT_DIR/../assets"
readonly DATA="$SCRIPT_DIR/testdata/baseline"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

# Fixtures sit inside this repo and have no .git of their own, so git would
# resolve their remote to this repo's origin. Same guard tests/audit.test.sh uses.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

# Prints the status of one rule id in a --offline audit of a repo.
status_of() {
  "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json \
    | jq -r --arg id "$2" '.results[] | select(.id == $id) | .status'
}

echo "Testing core baseline — docs"

for id in docs.readme docs.security-policy docs.contributing \
  docs.pr-template docs.issue-template; do
  assert_eq "$id fails on a bare repo" "fail" "$(status_of "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(status_of "$DATA/compliant" "$id")"
done

# ccg-apply must take a bare repo to green on every file-based docs rule.
cp -r "$DATA/bare" "$WORK/applied"
"$APPLY" --repo "$WORK/applied" --baseline "$BASELINE" --assets "$ASSETS" --offline > /dev/null || true
for id in docs.readme docs.security-policy docs.contributing \
  docs.pr-template docs.issue-template; do
  assert_eq "$id passes after ccg-apply" "pass" "$(status_of "$WORK/applied" "$id")"
done

# The scaffolded README is deliberately a placeholder, so the
# not-placeholder rule must fail immediately after apply. This is the rule
# telling the user to finish the job, and it is the assertion proving the
# template and the rule's grep string are still in sync.
assert_eq "the scaffolded README is flagged as a placeholder" "fail" \
  "$(status_of "$WORK/applied" docs.readme-not-placeholder)"
assert_eq "a real README is not flagged" "pass" \
  "$(status_of "$DATA/compliant" docs.readme-not-placeholder)"

finish_tests
```

- [ ] **Step 3: Run to verify it fails**

Run: `bash tests/baseline-core.test.sh`
Expected: every assertion fails — the rules do not exist yet, so `status_of` prints nothing.

- [ ] **Step 4: Write the assets**

`assets/core/README.md` must contain the literal line `TODO: describe this project`. Give it a skeleton: title, one-line description placeholder, Install, Usage, Development, License headings.

`assets/core/SECURITY.md` is the create-repo policy with the org URL parameterized as `REPO_NAME` — the same placeholder the source material used, since a `copy_asset` remedy cannot interpolate. Note in the file that the URL must be edited after scaffolding, and cover that with `docs.security-policy` staying `required` while an unedited URL is a `manual` follow-up in `references/github.md`.

`assets/core/CONTRIBUTING.md`, `assets/core/pull_request_template.md`, and `assets/core/issue_template_bug.md` are short and conventional.

- [ ] **Step 5: Write the rules**

Add a `# --- docs ---` banner section to `baseline/core.yaml` and write the seven rules from the table. Keep `docs.readme` and `docs.license` byte-identical to their current form.

- [ ] **Step 6: Run to verify it passes**

Run: `bash tests/baseline-core.test.sh && bash tests/run-all.sh`
Expected: all pass, including plan 1's existing assertion that the real baseline validates cleanly.

- [ ] **Step 7: Mutation-test**

For each new rule, break it (change the `path` to something that exists in the bare fixture) and confirm the matching assertion goes red. Restore. Then delete the `TODO:` line from `assets/core/README.md` and confirm the placeholder assertion goes red — that pair is the only thing keeping the asset and the rule's grep string in sync.

- [ ] **Step 8: Commit**

```bash
git add assets baseline/core.yaml tests
git commit -m "feat: add core docs rules and their assets"
```

---

### Task 3: The quality category

**Files:**
- Create: `assets/core/gitignore`, `assets/core/editorconfig`, `assets/core/pre-commit-config.yaml`, `assets/core/dependabot.yml`
- Modify: `baseline/core.yaml`, `tests/baseline-core.test.sh`, `tests/testdata/baseline/compliant/*`
- Create: `references/quality.md`

**Interfaces:**
- Consumes: the `status_of` helper and both fixtures from task 2
- Produces: the `quality.*` rule namespace

Asset filenames deliberately drop the leading dot (`assets/core/gitignore` → `dest: .gitignore`). A dotfile under `assets/` is easy to lose to a stray glob and invisible in a plain `ls`.

**Rules:**

| id | severity | check | remedy |
|---|---|---|---|
| `quality.gitignore` | required | `file_exists` `.gitignore` | `copy_asset` |
| `quality.editorconfig` | recommended | `file_exists` `.editorconfig` | `copy_asset` |
| `quality.pre-commit-config` | recommended | `file_exists` `.pre-commit-config.yaml` | `copy_asset` |
| `quality.dependabot` | required | `file_exists` `.github/dependabot.yml` | `copy_asset` |
| `quality.ci-workflow` | required | `command` — at least one file under `.github/workflows/` | `manual` |
| `quality.ci-permissions` | required | `command` — every workflow declares a top-level `permissions:` | `manual` |
| `quality.actions-sha-pinned` | required | `command` — no `uses:` resolves to a tag or branch | `manual` |
| `quality.no-static-aws-keys` | required | `command` — no workflow references `AWS_SECRET_ACCESS_KEY` | `manual` |

The last four are `command` checks because each is a negative assertion over a glob, which `file_matches` cannot express. All four must pass on a repo with no `.github/workflows/` directory at all — a repo without CI fails `quality.ci-workflow` and should not also collect three cascading failures about the contents of workflows that do not exist. Write each `cmd` so it is vacuously true when the directory is absent, and assert that.

Worked examples:

```yaml
  - id: quality.actions-sha-pinned
    category: quality
    severity: required
    applies_when: {path_exists: .github/workflows}
    check:
      type: command
      cmd: '! grep -rEq "uses:[[:space:]]*[^#[:space:]]+@(v?[0-9]|main|master|latest)" .github/workflows/'
    remedy:
      type: manual
      text: >-
        Pin every `uses:` to a full commit SHA. `pinact run` rewrites them in
        place; it is a Go binary from GitHub releases, not an npm package.
    rationale: >-
      Tags are mutable. The tj-actions compromise in March 2025 moved a
      popular action's tag to malicious code; SHA-pinned repos were unaffected
      and everyone else shipped it.

  - id: quality.no-static-aws-keys
    category: quality
    severity: required
    applies_when: {path_exists: .github/workflows}
    check:
      type: command
      cmd: '! grep -rEq "AWS_SECRET_ACCESS_KEY|AWS_ACCESS_KEY_ID" .github/workflows/'
    remedy:
      type: manual
      text: >-
        Replace static keys with OIDC role assumption. See references/github.md.
    rationale: >-
      Static keys are long-lived and exfiltrable from a compromised workflow.
      OIDC tokens last fifteen minutes and are scoped to one repo and ref, so a
      stolen one is worth almost nothing.
```

Using `applies_when: {path_exists: .github/workflows}` is what makes them vacuous on a CI-less repo, and it is cleaner than encoding the guard in the shell. `quality.ci-workflow` itself must NOT carry that precondition — it is the rule that notices the absence.

- [ ] **Step 1: Extend the compliant fixture**

Add to `tests/testdata/baseline/compliant/`: `.gitignore`, `.editorconfig`, `.pre-commit-config.yaml`, `.github/dependabot.yml`, and `.github/workflows/ci.yml` containing a top-level `permissions:` block and one `uses:` pinned to a 40-character hex SHA.

Create a third fixture `tests/testdata/baseline/bad-ci/` holding a `.github/workflows/ci.yml` with no `permissions:`, a tag-pinned `uses:`, and an `AWS_SECRET_ACCESS_KEY` reference — one file that trips all three negative rules.

`tests/testdata` is already listed in this repo's `.ccgignore`, so none of these fixtures should perturb its own stack detection. Verify rather than assume: run `bin/ccg-audit --offline --format json | jq .stacks` after adding them; it must still print `["bash"]`.

- [ ] **Step 2: Write the failing assertions**

Extend `tests/baseline-core.test.sh`:

```bash
echo "Testing core baseline — quality"

for id in quality.gitignore quality.editorconfig quality.pre-commit-config \
  quality.dependabot quality.ci-workflow; do
  assert_eq "$id fails on a bare repo" "fail" "$(status_of "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(status_of "$DATA/compliant" "$id")"
done

for id in quality.ci-permissions quality.actions-sha-pinned quality.no-static-aws-keys; do
  assert_eq "$id skips when there are no workflows" "skip" \
    "$(status_of "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(status_of "$DATA/compliant" "$id")"
  assert_eq "$id fails on the bad-ci fixture" "fail" \
    "$(status_of "$DATA/bad-ci" "$id")"
done

# A repo with no CI collects exactly one finding about it, not four.
assert_eq "a CI-less repo reports one workflow finding" "1" \
  "$("$AUDIT" --repo "$DATA/bare" --baseline "$BASELINE" --offline --format json \
    | jq '[.results[] | select(.category == "quality" and .status == "fail"
           and (.id | startswith("quality.ci") or . == "quality.actions-sha-pinned"))] | length')"
```

- [ ] **Step 3: Run to verify it fails**

Run: `bash tests/baseline-core.test.sh`
Expected: the quality assertions fail; the docs assertions from task 2 still pass.

- [ ] **Step 4: Write the assets**

`assets/core/gitignore` — OS cruft, editor directories, `node_modules/`, `.venv/`, `dist/`, `*.log`, `.claude/settings.local.json`.

`assets/core/editorconfig` — `root = true`, UTF-8, LF, final newline, trimmed trailing whitespace, 2-space indent, with `trim_trailing_whitespace = false` for `[*.md]`.

`assets/core/pre-commit-config.yaml` — the `pre-commit-hooks` set this repo already uses (`end-of-file-fixer`, `trailing-whitespace`, `check-yaml`, `check-json`, `check-executables-have-shebangs`), plus `gitleaks`. Pin every `rev`.

`assets/core/dependabot.yml` — `version: 2`, a `github-actions` ecosystem entry on a monthly schedule with `open-pull-requests-limit: 5`. Do **not** include an `npm` entry: ecosystem entries are stack-specific and belong in plan 3's stack manifests, which will `merge_asset` them in with `append_unique` on `.updates`.

- [ ] **Step 5: Write the rules and the reference**

Add the `# --- quality ---` banner and the eight rules. Write `references/quality.md` covering the rationale for the four negative CI rules in more depth than a `rationale` field allows, especially the tj-actions incident and the OIDC-over-static-keys position.

- [ ] **Step 6: Run to verify it passes**

Run: `bash tests/baseline-core.test.sh && bash tests/run-all.sh`
Expected: all pass.

- [ ] **Step 7: Mutation-test each negative rule**

For each of `quality.ci-permissions`, `quality.actions-sha-pinned`, `quality.no-static-aws-keys`: invert the `cmd`'s sense, confirm both the compliant-passes and bad-ci-fails assertions flip, restore. A negative check that is accidentally always-true is the exact failure this suite exists to prevent, and it will not show up any other way.

- [ ] **Step 8: Commit**

```bash
git add assets baseline/core.yaml references tests
git commit -m "feat: add core quality rules, assets, and reference"
```

---

### Task 4: The agent category

**Files:**
- Create: `assets/core/CLAUDE.md`, `assets/core/settings-fragment.json`
- Modify: `baseline/core.yaml`, `tests/baseline-core.test.sh`, `tests/testdata/baseline/compliant/*`

**Interfaces:**
- Consumes: task 2's helper and fixtures
- Produces: the `agent.*` rule namespace; the first `merge_asset` remedy in the core baseline

**Rules:**

| id | severity | check | remedy |
|---|---|---|---|
| `agent.claude-md` | recommended | `file_exists` `CLAUDE.md` | `copy_asset` `core/CLAUDE.md` |
| `agent.settings-committed` | recommended | `file_exists` `.claude/settings.json` | `copy_asset` from the fragment |
| `agent.settings-local-ignored` | required | `command` — `.gitignore` covers `.claude/settings.local.json` | `manual` |

`agent.settings-local-ignored` is `required` because `settings.local.json` is where personal tokens and machine-specific paths land; committing one is a credential leak with a friendly filename. Implement the check with `git check-ignore` rather than grepping `.gitignore`, so it is correct for a pattern that matches via a parent directory or a global ignore file:

```yaml
  - id: agent.settings-local-ignored
    category: agent
    severity: required
    check:
      type: command
      cmd: 'git check-ignore -q .claude/settings.local.json'
    rationale: >-
      settings.local.json holds personal tokens and machine paths. Committing
      one is a credential leak wearing an innocuous filename, and it is the
      kind that survives review because nobody opens it.
```

Note the consequence and handle it: `git check-ignore` exits 1 outside a git repository, so this rule fails on a non-git directory. That is defensible — the whole standard assumes a repo — but assert it explicitly so the behavior is a decision rather than an accident. The `bare` fixture is not a git repo; either `git init` it in the test setup or accept and assert the failure. Pick one, and say which in the report.

The `merge_asset` case is worth a rule of its own only once there is an existing `settings.json` to merge into, which the core baseline cannot assume. Use `copy_asset` here; plan 3's stack manifests are where `merge_asset` earns its place, merging per-stack `PostToolUse` lint hooks into whatever is already there.

- [ ] **Step 1: Extend the compliant fixture**

Add `CLAUDE.md` and `.claude/settings.json` to `tests/testdata/baseline/compliant/`. Add `.claude/settings.local.json` to the compliant fixture's `.gitignore`.

- [ ] **Step 2: Write the failing assertions**

```bash
echo "Testing core baseline — agent"

for id in agent.claude-md agent.settings-committed; do
  assert_eq "$id fails on a bare repo" "fail" "$(status_of "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(status_of "$DATA/compliant" "$id")"
  assert_eq "$id passes after ccg-apply" "pass" "$(status_of "$WORK/applied" "$id")"
done

# git check-ignore needs a real repo, so this case builds one.
ignored="$WORK/ignored"
mkdir -p "$ignored"
git -C "$ignored" init -q
printf '.claude/settings.local.json\n' > "$ignored/.gitignore"
assert_eq "settings-local-ignored passes when gitignored" "pass" \
  "$(status_of "$ignored" agent.settings-local-ignored)"

notignored="$WORK/notignored"
mkdir -p "$notignored"
git -C "$notignored" init -q
assert_eq "settings-local-ignored fails when not gitignored" "fail" \
  "$(status_of "$notignored" agent.settings-local-ignored)"
```

The `$WORK/applied` re-check requires task 2's apply run to have happened earlier in the same file — keep the ordering.

- [ ] **Step 3: Run to verify it fails**

Run: `bash tests/baseline-core.test.sh`
Expected: the agent assertions fail.

- [ ] **Step 4: Write the assets**

`assets/core/CLAUDE.md` — a skeleton with headings for project purpose, architecture, commands, and conventions, each carrying a one-line prompt for what belongs there. Do not invent project-specific content; this is a template applied to unknown repos.

`assets/core/settings-fragment.json` — a minimal `.claude/settings.json` with a `permissions.allow` list covering the read-only commands this standard implies (`Bash(git status:*)`, `Bash(git diff:*)`, `Bash(shellcheck:*)`). Keep it small: an over-broad allowlist shipped as a default is worse than none.

- [ ] **Step 5: Write the rules**

Add the `# --- agent ---` banner and the three rules.

- [ ] **Step 6: Run, mutation-test, commit**

```bash
bash tests/baseline-core.test.sh && bash tests/run-all.sh
shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
shfmt -d -i 2 -ci bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
git add assets baseline/core.yaml tests
git commit -m "feat: add core agent rules and assets"
```

Mutation-test `agent.settings-local-ignored` by removing the line from the `ignored` fixture's `.gitignore` and confirming the pass assertion goes red.

---

### Task 5: The github category

**Files:**
- Modify: `baseline/core.yaml`
- Create: `references/github.md`
- Modify: `tests/baseline-core.test.sh`

**Interfaces:**
- Consumes: `applies_when.visibility` from task 1
- Produces: the `gh.*` rule namespace — the only rules in the plan that cannot be tested end to end

**Every rule here carries `applies_when: {remote: github}`.** Verify every `path` and `jq` expression against the live GitHub REST documentation while authoring, and record the doc URL beside each rule in `references/github.md`. Nothing downstream will catch a wrong one.

| id | severity | `gh api` path | `jq` | expect |
|---|---|---|---|---|
| `gh.squash-only` | required | `repos/{owner_repo}` | `.allow_merge_commit` | `false` |
| `gh.squash-enabled` | required | `repos/{owner_repo}` | `.allow_squash_merge` | `true` |
| `gh.rebase-disabled` | recommended | `repos/{owner_repo}` | `.allow_rebase_merge` | `false` |
| `gh.delete-branch-on-merge` | required | `repos/{owner_repo}` | `.delete_branch_on_merge` | `true` |
| `gh.auto-merge` | recommended | `repos/{owner_repo}` | `.allow_auto_merge` | `true` |
| `gh.update-branch` | recommended | `repos/{owner_repo}` | `.allow_update_branch` | `true` |
| `gh.wiki-disabled` | recommended | `repos/{owner_repo}` | `.has_wiki` | `false` |
| `gh.projects-disabled` | recommended | `repos/{owner_repo}` | `.has_projects` | `false` |
| `gh.description-set` | recommended | `repos/{owner_repo}` | `(.description // "") \| length > 0` | `true` |
| `gh.topics-set` | recommended | `repos/{owner_repo}` | `(.topics \| length) > 0` | `true` |
| `gh.branch-protection` | required | `repos/{owner_repo}/branches/main/protection` | `.enforce_admins.enabled` | `true` |
| `gh.linear-history` | required | `repos/{owner_repo}/branches/main/protection` | `.required_linear_history.enabled` | `true` |
| `gh.no-force-push` | required | `repos/{owner_repo}/branches/main/protection` | `.allow_force_pushes.enabled` | `false` |
| `gh.secret-scanning` | required | `repos/{owner_repo}` | `.security_and_analysis.secret_scanning.status` | `enabled` |
| `gh.push-protection` | required | `repos/{owner_repo}` | `.security_and_analysis.secret_scanning_push_protection.status` | `enabled` |
| `gh.private-vuln-reporting` | required | `repos/{owner_repo}/private-vulnerability-reporting` | `.enabled` | `true` |

The last three carry `applies_when: {remote: github, visibility: public}` in addition — that is what task 1 exists for.

`gh.branch-protection`, `gh.linear-history`, and `gh.no-force-push` all query an endpoint that 404s when `main` is unprotected. A 404 makes `gh` exit non-zero, which the engine reports as `fail` — the right answer, but the `detail` will say the API call failed rather than "main is unprotected." Note that in `references/github.md` so nobody debugs the wrong thing.

**Remedies.** Give the settings rules a `command` remedy invoking `gh repo edit` or `gh api --method PUT`; these are the writes `/ccg:fix-repo` will confirm before running, which is exactly why the JSON contract carries `remedy.type`. Example:

```yaml
  - id: gh.delete-branch-on-merge
    category: github
    severity: required
    applies_when: {remote: github}
    check:
      type: gh_api
      path: repos/{owner_repo}
      jq: .delete_branch_on_merge
      expect: "true"
    remedy:
      type: command
      cmd: 'gh repo edit --delete-branch-on-merge'
    rationale: >-
      Merged branches that linger make the branch list useless within a
      quarter, and a stale branch is an invitation to branch from the wrong
      base months later.
```

Give `gh.branch-protection` a `manual` remedy, not a `command` one. Applying branch protection is shared, hard-to-reverse state, and the source material is explicit that it should follow a human-confirmed step after CI has proven itself on the default branch. A `manual` remedy also makes `remedy_available` false, which keeps `/ccg:fix-repo` from ever applying it unattended.

- [ ] **Step 1: Write the assertions**

There are exactly three honest things to assert. Write these and nothing that implies more:

```bash
echo "Testing core baseline — github (structure only; gh_api cannot run offline)"

gh_ids="$("$AUDIT" --repo "$DATA/bare" --baseline "$BASELINE" --offline --format json \
  | jq -r '.results[] | select(.category == "github") | .id')"
assert_contains "the github category is populated" "$gh_ids" "gh.branch-protection"

assert_eq "every github rule skips when offline" "0" \
  "$("$AUDIT" --repo "$DATA/bare" --baseline "$BASELINE" --offline --format json \
    | jq '[.results[] | select(.category == "github" and .status != "skip")] | length')"

assert_eq "no github rule is scored when skipped" "0" \
  "$("$AUDIT" --repo "$DATA/bare" --baseline "$BASELINE" --offline --format json \
    | jq '[.results[] | select(.category == "github")
           | select(.status == "pass" or .status == "fail")] | length')"
```

Validation coverage comes free: plan 1's `tests/manifest.test.sh` already asserts the real baseline validates cleanly, so a malformed `gh_api` rule fails that assertion.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/baseline-core.test.sh`
Expected: the `assert_contains` fails — no github-category rules exist.

- [ ] **Step 3: Write the rules**

Add the `# --- github ---` banner and all sixteen rules. Verify each API path and `jq` expression against the GitHub REST docs as you go.

- [ ] **Step 4: Write `references/github.md`**

Port the rationale prose from the source material: why `enforce_admins` matters (without it the CI requirement is theater), why squash-only, why SHA pinning, why OIDC over static keys, the npm provenance notes, and the GitHub Vigilant Mode recommendation. Record the doc URL for every `gh_api` rule. Add the 404-on-unprotected-branch note and the SECURITY.md `REPO_NAME` follow-up from task 2.

- [ ] **Step 5: Verify and commit**

```bash
bash tests/baseline-core.test.sh && bash tests/run-all.sh
bin/ccg-audit --offline --format text     # this repo: github rules must all skip
git add baseline/core.yaml references tests
git commit -m "feat: add core github rules and reference"
```

Confirm the self-audit still exits 0. This repo has a GitHub origin, so without `--offline` the new rules would run for real — that is a useful manual smoke test to perform once by hand, and worth recording the result of in the report, but CI must keep using `--offline`.

---

### Task 6: End-to-end scaffold, and docs

**Files:**
- Modify: `tests/baseline-core.test.sh`
- Modify: `README.md`, `baseline/SCHEMA.md`
- Modify: `.github/workflows/ci.yml` if the self-audit needs it

**Interfaces:**
- Consumes: everything from tasks 1-5
- Produces: the proof that the baseline is coherent — an empty directory becomes a compliant repo in one `ccg-apply`

- [ ] **Step 1: Write the end-to-end assertion**

```bash
echo "Testing core baseline — end to end"

# The headline claim of the whole project: an empty repo, one apply, zero
# required failures. Nothing here may touch the network.
fresh="$WORK/fresh"
mkdir -p "$fresh"
git -C "$fresh" init -q
"$APPLY" --repo "$fresh" --baseline "$BASELINE" --assets "$ASSETS" --offline > /dev/null || true

report="$("$AUDIT" --repo "$fresh" --baseline "$BASELINE" --offline --format json)"
assert_eq "a scaffolded repo has no required failures" "0" \
  "$(jq -r .score.required.fail <<< "$report")"
assert_exit_code "a scaffolded repo audits clean" 0 \
  "$AUDIT" --repo "$fresh" --baseline "$BASELINE" --offline

# Every remaining finding must be one a machine genuinely cannot fix.
unfixed="$(jq -r '.results[] | select(.status == "fail") | .id' <<< "$report")"
assert_eq "every remaining failure has no automatic remedy" "" \
  "$(jq -r '.results[] | select(.status == "fail" and .remedy_available == true) | .id' <<< "$report")"

# Applying twice must not change anything the first apply produced.
before="$(cd "$fresh" && find . -path ./.git -prune -o -type f -print | sort | xargs sha256sum)"
"$APPLY" --repo "$fresh" --baseline "$BASELINE" --assets "$ASSETS" --offline > /dev/null || true
after="$(cd "$fresh" && find . -path ./.git -prune -o -type f -print | sort | xargs sha256sum)"
assert_eq "ccg-apply is idempotent" "$before" "$after"
```

The `unfixed` variable is captured for the failure message; reference it in the assertion description if the assertion fails, so the output names which rule is unexpectedly unfixable.

- [ ] **Step 2: Run to verify it fails or reveals gaps**

Run: `bash tests/baseline-core.test.sh`

Expected: this is the assertion most likely to expose a real inconsistency — a `required` rule whose remedy does not actually satisfy its own check. Fix the manifest or the asset, not the assertion. If a `required` rule genuinely cannot be auto-remedied (`docs.license` is the honest case, which is why it is `recommended`), either demote it or give it a working remedy, and say which in the report.

- [ ] **Step 3: Reconcile `docs.readme-not-placeholder`**

The scaffolded README deliberately contains the placeholder line, so that rule fails on a freshly scaffolded repo by design. It is `recommended`, so it does not break the exit-0 assertion — confirm that is actually true and note it. If it turns out to be `required`, that is a contradiction between task 2 and task 6 and task 2 is wrong.

- [ ] **Step 4: Update the docs**

In `README.md`, replace the "Writing rules" section's forward reference with a short summary of what the core baseline now enforces, by category, and a line stating that stack-specific rules arrive in plan 3.

In `baseline/SCHEMA.md`, add the `visibility` row from task 1 if task 1 did not already, and add a short "Authoring notes" section covering the three constraints this plan discovered: negative assertions need `command` checks, `applies_when.path_exists` is the right way to make a rule vacuous rather than shell guards, and `gh_api` rules are structurally validated only.

- [ ] **Step 5: Full verification**

```bash
bash tests/run-all.sh
shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
shfmt -d -i 2 -ci bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
bin/ccg-audit --offline --format text
pre-commit run --all-files
```

Expected: suite green, lint silent, self-audit exit 0.

- [ ] **Step 6: Commit**

```bash
git add tests README.md baseline/SCHEMA.md
git commit -m "test: prove an empty repo scaffolds to a clean audit"
```

---

## Dependencies and sequencing

Task 1 must land before task 5 — the public-only security rules cannot be written correctly without it. Tasks 2, 3, and 4 are independent of each other but all extend the same test file, so they must run in sequence to avoid conflicting edits. Task 6 depends on all of them.

This plan assumes PR #1 (the engine) is merged to `main` and that work starts from a branch off the merged `main`. If PR #1 is still open, branch from `feat/engine` instead and note the stacked-PR relationship — do not re-implement any of plan 1.

## What plan 3 and plan 4 depend on

Plan 3 (per-stack manifests and assets) writes `baseline/stacks/<stack>.yaml` against the same schema, `merge_asset`s per-stack entries into `.github/dependabot.yml` and `.pre-commit-config.yaml` using `append_unique`, and ports `quality-baseline`'s bash and cloudformation assets. It changes no engine code.

Plan 4 (commands and skills) shells out to `bin/ccg-audit --format json` and `bin/ccg-apply`, branching on `remedy.type` to decide what needs confirmation.
