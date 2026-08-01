# CCG Plugin Engine Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the deterministic engine of the `ccg` plugin — a bash checker that scores a repository against a declarative baseline manifest and emits JSON, plus a remedy applier that fixes what it finds.

**Architecture:** `bin/ccg-audit` sources four libraries under `bin/lib/` (detection, manifest loading, checks, JSON helpers), walks every rule in `baseline/`, and emits a single JSON document. `bin/ccg-apply` consumes that JSON and applies each failed rule's remedy. No Node or Python runtime — bash plus `jq`, `yq`, `git`, and `gh`.

**Tech Stack:** Bash 4+, jq, yq (mikefarah v4), gh CLI, plain-bash test scripts.

**Scope:** This is plan 1 of 3. It delivers a working engine tested against synthetic fixture repos and a deliberately minimal `baseline/core.yaml`. The real baseline content (plan 2) and the `/ccg:*` commands (plan 3) build on the interfaces defined here.

## Global Constraints

- Plugin name is `ccg` (the plugin name is the command namespace).
- Every script starts with `#!/usr/bin/env bash` and `set -euo pipefail`.
- Every script passes `shellcheck`, `shfmt -d -i 2 -ci`, and the house semgrep rules.
- Indentation is 2 spaces. Constants are `readonly`.
- Runtime dependencies: `bash` >= 4, `git`, `jq` >= 1.6, `yq` (mikefarah) >= 4, `gh` >= 2.40. `gh` is required only for `gh_api` checks.
- No Node.js or Python runtime in the engine.
- JSON output carries `"schema": 1`.
- Exit codes are uniform across both binaries: `0` success, `1` required-rule failure, `2` usage or internal error.
- Conventional commit messages (`feat:`, `test:`, `chore:`, `docs:`, `fix:`).
- Tests are plain bash scripts named `*.test.sh`, run by `tests/run-all.sh`.

## Refinements to the spec

Three schema details the spec left underspecified. Implement these versions:

1. **`gh_api` checks use separate fields**, not one `cmd` string with an embedded `--jq`. The spec's `cmd: 'repos/{owner}/{repo}/... --jq .foo'` would require `eval` to word-split correctly. Instead: `path`, `jq`, `expect` as distinct keys.
2. **The path placeholder is `{owner_repo}`**, a single token replaced with `owner/name`, rather than separate `{owner}` and `{repo}`.
3. **`merge_asset` takes an explicit `strategy`** — `deep_merge` or `append_unique` with a `key` naming the array-element identity field. A single generic merge cannot correctly handle both "add a field to `.claude/settings.json`" and "add a hook to `.pre-commit-config.yaml`'s `repos` array without duplicating it."

## File Structure

| File | Responsibility |
|---|---|
| `.claude-plugin/plugin.json` | Plugin identity — name `ccg`, version, author |
| `.claude-plugin/marketplace.json` | Makes this repo its own marketplace, `source: "./"` |
| `bin/ccg-audit` | Entrypoint: arg parsing, rule iteration, JSON assembly, exit status |
| `bin/ccg-apply` | Entrypoint: consumes audit JSON, dispatches remedies |
| `bin/lib/detect.sh` | `detect_stacks` — which stacks a repo contains |
| `bin/lib/manifest.sh` | `load_rules`, `validate_rules` — YAML manifests to validated JSON |
| `bin/lib/checks.sh` | `run_check` — dispatches the five check types |
| `bin/lib/remedies.sh` | `apply_remedy` — dispatches the four remedy types |
| `baseline/core.yaml` | Minimal manifest in this plan; filled out in plan 2 |
| `tests/helpers.sh` | Shared assertion helpers |
| `tests/run-all.sh` | Runs every `*.test.sh`, aggregates results |
| `tests/testdata/` | Fixture repos and fixture baselines |

Libraries are sourced, never executed. They define functions and constants only — no top-level side effects — so tests can source them directly.

---

### Task 1: Plugin skeleton and test harness

**Files:**
- Create: `.claude-plugin/plugin.json`
- Create: `.claude-plugin/marketplace.json`
- Create: `tests/helpers.sh`
- Create: `tests/run-all.sh`
- Test: `tests/manifest-files.test.sh`

**Interfaces:**
- Consumes: nothing
- Produces: `assert_eq <desc> <expected> <actual>`, `assert_exit_code <desc> <expected_code> <cmd...>`, `assert_contains <desc> <haystack> <needle>`, `finish_tests` — sourced by every later test file. Each assertion increments the globals `PASS` / `FAIL`; `finish_tests` prints the tally and returns non-zero if `FAIL` is greater than zero.

- [ ] **Step 1: Write the failing test**

`tests/manifest-files.test.sh`:

```bash
#!/usr/bin/env bash
# Verifies the plugin and marketplace manifests are valid JSON and declare
# the plugin name the command namespace depends on.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly REPO_ROOT="$SCRIPT_DIR/.."
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

echo "Testing plugin manifests"

assert_eq "plugin name is ccg" "ccg" \
  "$(jq -r .name "$REPO_ROOT/.claude-plugin/plugin.json")"
assert_eq "marketplace lists the ccg plugin" "ccg" \
  "$(jq -r '.plugins[0].name' "$REPO_ROOT/.claude-plugin/marketplace.json")"
assert_eq "marketplace sources the repo root" "./" \
  "$(jq -r '.plugins[0].source' "$REPO_ROOT/.claude-plugin/marketplace.json")"

finish_tests
```

- [ ] **Step 2: Write the harness the test needs**

`tests/helpers.sh`:

```bash
#!/usr/bin/env bash
# Shared assertion helpers for ccg test scripts. Sourced, not executed.
# Each assertion increments PASS or FAIL; call finish_tests at the end.

PASS=0 # nosemgrep: constant-should-be-readonly -- pass counter, incremented throughout the run
FAIL=0 # nosemgrep: constant-should-be-readonly -- fail counter, incremented throughout the run

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    echo "  PASS: $desc"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc"
    echo "        expected: $expected"
    echo "        actual:   $actual"
    FAIL=$((FAIL + 1))
  fi
}

assert_contains() {
  local desc="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "  PASS: $desc"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc"
    echo "        wanted substring: $needle"
    echo "        in:               $haystack"
    FAIL=$((FAIL + 1))
  fi
}

assert_exit_code() {
  local desc="$1" expected="$2"
  shift 2
  local actual=0
  "$@" > /dev/null 2>&1 || actual=$?
  if [ "$actual" -eq "$expected" ]; then
    echo "  PASS: $desc"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc (expected exit $expected, got $actual)"
    FAIL=$((FAIL + 1))
  fi
}

finish_tests() {
  echo ""
  echo "Results: $PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ]
}
```

- [ ] **Step 3: Run the test to verify it fails**

Run: `bash tests/manifest-files.test.sh`
Expected: FAIL — `jq` errors because `.claude-plugin/plugin.json` does not exist.

- [ ] **Step 4: Write the manifests**

`.claude-plugin/plugin.json`:

```json
{
  "name": "ccg",
  "description": "CCG Labs repository baseline: scaffold, audit, and remediate repos against a non-negotiable standard",
  "version": "0.1.0",
  "author": {
    "name": "Brian Reich",
    "email": "brian.reich@thecoresolution.com"
  },
  "homepage": "https://github.com/CCG-Labs/ccg-best-practices-claude-plugin",
  "repository": "https://github.com/CCG-Labs/ccg-best-practices-claude-plugin",
  "license": "MIT",
  "keywords": ["best-practices", "repository", "ci", "security", "baseline"]
}
```

`.claude-plugin/marketplace.json`:

```json
{
  "name": "ccg-labs",
  "description": "CCG Labs Claude Code plugins",
  "owner": {
    "name": "Brian Reich",
    "email": "brian.reich@thecoresolution.com"
  },
  "plugins": [
    {
      "name": "ccg",
      "description": "CCG Labs repository baseline: scaffold, audit, and remediate repos against a non-negotiable standard",
      "version": "0.1.0",
      "source": "./"
    }
  ]
}
```

- [ ] **Step 5: Write the test runner**

`tests/run-all.sh`:

```bash
#!/usr/bin/env bash
# Runs every *.test.sh in tests/ and reports an aggregate result.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
failed=0

for test_file in "$SCRIPT_DIR"/*.test.sh; do
  echo "=== $(basename "$test_file") ==="
  if ! bash "$test_file"; then
    failed=$((failed + 1))
  fi
  echo ""
done

if [ "$failed" -gt 0 ]; then
  echo "$failed test file(s) failed"
  exit 1
fi
echo "All test files passed"
```

- [ ] **Step 6: Run the tests to verify they pass**

Run: `bash tests/run-all.sh`
Expected: PASS — 3 assertions pass, "All test files passed".

- [ ] **Step 7: Commit**

```bash
chmod +x tests/run-all.sh
git add .claude-plugin tests
git commit -m "feat: add plugin manifests and bash test harness"
```

---

### Task 2: Stack detection

**Files:**
- Create: `bin/lib/detect.sh`
- Test: `tests/detect.test.sh`
- Create: `tests/testdata/detect/{empty,ts,py,bash,cfn,mixed,noisy}/` fixture repos

**Interfaces:**
- Consumes: `tests/helpers.sh` from Task 1
- Produces: `detect_stacks <repo_dir>` — prints zero or more of `bash`, `cloudformation`, `python`, `typescript`, one per line, sorted alphabetically and deduplicated. Callers convert this to a JSON array. Also produces the private helpers `_ccg_find`, `_ccg_has_files`, `_ccg_is_cloudformation`.

- [ ] **Step 1: Build the fixture repos**

```bash
mkdir -p tests/testdata/detect/{empty,ts,py,bash,cfn,mixed,noisy}
touch tests/testdata/detect/empty/.gitkeep

echo '{"name":"fixture"}' > tests/testdata/detect/ts/package.json

printf '[project]\nname = "fixture"\n' > tests/testdata/detect/py/pyproject.toml

printf '#!/usr/bin/env bash\necho hi\n' > tests/testdata/detect/bash/script.sh

printf 'AWSTemplateFormatVersion: "2010-09-09"\nResources: {}\n' \
  > tests/testdata/detect/cfn/template.yaml

echo '{"name":"fixture"}' > tests/testdata/detect/mixed/package.json
printf '#!/usr/bin/env bash\necho hi\n' > tests/testdata/detect/mixed/deploy.sh

# noisy: a package.json that only exists inside node_modules must NOT count
mkdir -p tests/testdata/detect/noisy/node_modules/dep
echo '{"name":"dep"}' > tests/testdata/detect/noisy/node_modules/dep/package.json
printf '#!/usr/bin/env bash\necho vendored\n' \
  > tests/testdata/detect/noisy/node_modules/dep/install.sh
```

The `noisy` fixture is the important one: it proves the prune list works. Without it, every Node repo would falsely detect as a Bash repo because some dependency ships a shell script.

- [ ] **Step 2: Write the failing test**

`tests/detect.test.sh`:

```bash
#!/usr/bin/env bash
# Tests bin/lib/detect.sh against fixture repos covering each stack,
# a mixed repo, and a repo whose only matches are inside node_modules.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly DATA="$SCRIPT_DIR/testdata/detect"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/detect.sh
source "$SCRIPT_DIR/../bin/lib/detect.sh"

echo "Testing detect_stacks"

assert_eq "empty repo detects nothing" "" "$(detect_stacks "$DATA/empty")"
assert_eq "package.json detects typescript" "typescript" "$(detect_stacks "$DATA/ts")"
assert_eq "pyproject.toml detects python" "python" "$(detect_stacks "$DATA/py")"
assert_eq "shell script detects bash" "bash" "$(detect_stacks "$DATA/bash")"
assert_eq "template detects cloudformation" "cloudformation" "$(detect_stacks "$DATA/cfn")"
assert_eq "mixed repo detects both, sorted" "bash
typescript" "$(detect_stacks "$DATA/mixed")"
assert_eq "node_modules contents are ignored" "" "$(detect_stacks "$DATA/noisy")"

finish_tests
```

- [ ] **Step 3: Run the test to verify it fails**

Run: `bash tests/detect.test.sh`
Expected: FAIL — `bin/lib/detect.sh: No such file or directory`.

- [ ] **Step 4: Write the implementation**

`bin/lib/detect.sh`:

```bash
#!/usr/bin/env bash
# Stack detection for ccg-audit. Sourced, not executed.
#
# Provides:
#   detect_stacks <repo_dir>  → one stack name per line, sorted and deduplicated

# Prints matching file paths, pruning vendored and generated directories.
# Without the prune list a single dependency shipping a .sh file would make
# every Node repo detect as a Bash repo.
_ccg_find() {
  local repo="$1" glob="$2"
  find "$repo" \
    \( -path '*/node_modules' -o -path '*/vendor' -o -path '*/.git' \
    -o -path '*/.venv' -o -path '*/dist' -o -path '*/build' \) -prune -o \
    -type f -name "$glob" -print
}

_ccg_has_files() {
  local found
  found="$(_ccg_find "$1" "$2" | head -n 1)"
  [ -n "$found" ]
}

_ccg_is_cloudformation() {
  local repo="$1" file
  if [ -d "$repo/cloudformation" ] || [ -d "$repo/infrastructure" ]; then
    return 0
  fi
  while IFS= read -r file; do
    if grep -qE '^[[:space:]]*AWSTemplateFormatVersion' "$file"; then
      return 0
    fi
  done < <(_ccg_find "$repo" '*.y*ml')
  return 1
}

detect_stacks() {
  local repo="$1"
  {
    if [ -f "$repo/package.json" ]; then echo typescript; fi
    if [ -f "$repo/pyproject.toml" ] || _ccg_has_files "$repo" '*.py'; then echo python; fi
    if _ccg_has_files "$repo" '*.sh'; then echo bash; fi
    if _ccg_is_cloudformation "$repo"; then echo cloudformation; fi
  } | sort -u
}
```

Every detection is an `if` condition rather than an `&&` chain. Under `set -e` a bare `[ -f x ] && echo y` that fails would abort the function.

- [ ] **Step 5: Run the test to verify it passes**

Run: `bash tests/detect.test.sh`
Expected: PASS — 7 assertions pass.

- [ ] **Step 6: Lint**

Run: `shellcheck bin/lib/detect.sh tests/detect.test.sh && shfmt -d -i 2 -ci bin/lib/detect.sh tests/detect.test.sh`
Expected: no output, exit 0.

- [ ] **Step 7: Commit**

```bash
git add bin/lib/detect.sh tests/detect.test.sh tests/testdata/detect
git commit -m "feat: add stack detection with vendored-directory pruning"
```

---

### Task 3: Manifest loading and validation

**Files:**
- Create: `bin/lib/manifest.sh`
- Create: `baseline/core.yaml` (minimal — two rules; plan 2 fills it out)
- Test: `tests/manifest.test.sh`
- Create: `tests/testdata/baseline-bad/core.yaml`

**Interfaces:**
- Consumes: nothing from earlier tasks
- Produces:
  - `load_rules <baseline_dir> [stack ...]` — prints a compact JSON array of rule objects. Every rule gains a `.stack` field: `"core"` for rules from `core.yaml`, otherwise the stack name. Returns 2 if `core.yaml` is missing.
  - `validate_rules <rules_json>` — returns 0 if valid, else prints every problem to stderr and returns 2.
  - Constants `CCG_CHECK_TYPES`, `CCG_REMEDY_TYPES`, `CCG_CATEGORIES`, `CCG_SEVERITIES` — JSON arrays of the closed sets.

- [ ] **Step 1: Write the minimal baseline**

`baseline/core.yaml`:

```yaml
# CCG Labs baseline — stack-independent rules.
# Expanded in plan 2. These two exist so the engine has something real to run.
version: 1
rules:
  - id: docs.readme
    category: docs
    severity: required
    check:
      type: file_exists
      path: README.md
    remedy:
      type: copy_asset
      src: core/README.md
      dest: README.md
    rationale: "A repo with no README is undocumented by definition."

  - id: docs.license
    category: docs
    severity: recommended
    check:
      type: file_exists
      path: LICENSE
    remedy:
      type: manual
      text: "Add a LICENSE file. MIT unless the client contract says otherwise."
    rationale: "Unlicensed code is legally unusable by anyone who finds it."
```

`tests/testdata/baseline-bad/core.yaml` — every field wrong in a different way, so one fixture exercises the whole validator:

```yaml
version: 1
rules:
  - id: bad.category
    category: nonsense
    severity: required
    check: {type: file_exists, path: X}
    rationale: "has a bad category"
  - id: bad.severity
    category: docs
    severity: whenever
    check: {type: file_exists, path: X}
    rationale: "has a bad severity"
  - id: bad.checktype
    category: docs
    severity: required
    check: {type: telepathy}
    rationale: "has a bad check type"
  - id: bad.norationale
    category: docs
    severity: required
    check: {type: file_exists, path: X}
  - id: bad.duplicate
    category: docs
    severity: required
    check: {type: file_exists, path: X}
    rationale: "first"
  - id: bad.duplicate
    category: docs
    severity: required
    check: {type: file_exists, path: X}
    rationale: "second"
```

- [ ] **Step 2: Write the failing test**

`tests/manifest.test.sh`:

```bash
#!/usr/bin/env bash
# Tests bin/lib/manifest.sh: rules load from core plus stack files, get
# tagged with their stack, and invalid manifests are rejected with a
# message naming every problem.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly BAD="$SCRIPT_DIR/testdata/baseline-bad"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/manifest.sh
source "$SCRIPT_DIR/../bin/lib/manifest.sh"

echo "Testing load_rules and validate_rules"

rules="$(load_rules "$BASELINE")"
assert_eq "core.yaml loads two rules" "2" "$(jq 'length' <<< "$rules")"
assert_eq "core rules are tagged core" "core" "$(jq -r '.[0].stack' <<< "$rules")"
assert_eq "first rule id" "docs.readme" "$(jq -r '.[0].id' <<< "$rules")"

assert_exit_code "valid rules validate" 0 validate_rules "$rules"
assert_exit_code "missing baseline dir returns 2" 2 load_rules "$SCRIPT_DIR/nope"

bad_rules="$(load_rules "$BAD")"
errors="$(validate_rules "$bad_rules" 2>&1 || true)"
assert_contains "bad category reported" "$errors" "bad.category"
assert_contains "bad severity reported" "$errors" "bad.severity"
assert_contains "bad check type reported" "$errors" "bad.checktype"
assert_contains "missing rationale reported" "$errors" "bad.norationale"
assert_contains "duplicate id reported" "$errors" "duplicate id bad.duplicate"
assert_exit_code "invalid rules return 2" 2 validate_rules "$bad_rules"

finish_tests
```

- [ ] **Step 3: Run the test to verify it fails**

Run: `bash tests/manifest.test.sh`
Expected: FAIL — `bin/lib/manifest.sh: No such file or directory`.

- [ ] **Step 4: Write the implementation**

`bin/lib/manifest.sh`:

```bash
#!/usr/bin/env bash
# Baseline manifest loading and validation. Sourced, not executed.
#
# Provides:
#   load_rules <baseline_dir> [stack ...] → JSON array of rules, each .stack-tagged
#   validate_rules <rules_json>           → 0, or 2 with problems on stderr

readonly CCG_CHECK_TYPES='["file_exists","file_matches","command","gh_api","manual"]'
readonly CCG_REMEDY_TYPES='["copy_asset","merge_asset","command","manual"]'
readonly CCG_CATEGORIES='["github","quality","agent","docs"]'
readonly CCG_SEVERITIES='["required","recommended"]'

_ccg_rules_from_file() {
  local file="$1" stack="$2"
  yq -o=json -I=0 '.rules // []' "$file" \
    | jq -c --arg s "$stack" 'map(.stack = $s)'
}

load_rules() {
  local baseline="$1"
  shift
  if [ ! -f "$baseline/core.yaml" ]; then
    echo "ccg: no baseline manifest at $baseline/core.yaml" >&2
    return 2
  fi

  local acc stack file part
  acc="$(_ccg_rules_from_file "$baseline/core.yaml" core)"
  for stack in "$@"; do
    file="$baseline/stacks/$stack.yaml"
    if [ -f "$file" ]; then
      part="$(_ccg_rules_from_file "$file" "$stack")"
      acc="$(jq -cn --argjson a "$acc" --argjson b "$part" '$a + $b')"
    fi
  done
  printf '%s\n' "$acc"
}

validate_rules() {
  local rules="$1" errors
  errors="$(jq -r \
    --argjson ct "$CCG_CHECK_TYPES" \
    --argjson rt "$CCG_REMEDY_TYPES" \
    --argjson cat "$CCG_CATEGORIES" \
    --argjson sev "$CCG_SEVERITIES" '
    [ (.[] | select(has("id") | not)
        | "rule with no id"),
      (.[] | select(.category as $c | $cat | index($c) | not)
        | "\(.id // "?"): invalid category \(.category // "<missing>")"),
      (.[] | select(.severity as $s | $sev | index($s) | not)
        | "\(.id // "?"): invalid severity \(.severity // "<missing>")"),
      (.[] | select(.check.type as $t | $ct | index($t) | not)
        | "\(.id // "?"): invalid check.type \(.check.type // "<missing>")"),
      (.[] | select(.remedy != null and (.remedy.type as $t | $rt | index($t) | not))
        | "\(.id // "?"): invalid remedy.type \(.remedy.type // "<missing>")"),
      (.[] | select((.rationale // "") == "")
        | "\(.id // "?"): missing rationale"),
      (group_by(.id)[] | select(length > 1)
        | "duplicate id \(.[0].id)")
    ] | .[]' <<< "$rules")"

  if [ -n "$errors" ]; then
    printf 'ccg: invalid baseline manifest:\n%s\n' "$errors" >&2
    return 2
  fi
}
```

`rationale` is validated as required. A rule that cannot explain why it exists is a rule nobody will trust when it fails.

- [ ] **Step 5: Run the test to verify it passes**

Run: `bash tests/manifest.test.sh`
Expected: PASS — 11 assertions pass.

- [ ] **Step 6: Lint**

Run: `shellcheck bin/lib/manifest.sh tests/manifest.test.sh && shfmt -d -i 2 -ci bin/lib/manifest.sh tests/manifest.test.sh`
Expected: no output, exit 0.

- [ ] **Step 7: Commit**

```bash
git add bin/lib/manifest.sh baseline/core.yaml tests/manifest.test.sh tests/testdata/baseline-bad
git commit -m "feat: add baseline manifest loading and validation"
```

---

### Task 4: File-based checks

**Files:**
- Create: `bin/lib/checks.sh`
- Test: `tests/checks-file.test.sh`
- Create: `tests/testdata/checks/` fixture repo

**Interfaces:**
- Consumes: nothing from earlier tasks
- Produces:
  - `_ccg_emit <status> <detail>` — prints `{"status":"...","detail":"..."}` as compact JSON
  - `run_check <rule_json> <repo_dir> <owner_repo>` — prints one such object. `status` is `pass`, `fail`, `skip`, `manual`, or `error`.
  - This task implements the `file_exists` and `file_matches` branches. Task 5 adds `command`, `gh_api`, and `manual` to the same `case` statement.

- [ ] **Step 1: Build the fixture repo**

```bash
mkdir -p tests/testdata/checks
printf '# Fixture\n\nSome content.\n' > tests/testdata/checks/README.md
printf '{"name":"fixture","version":"1.2.3"}\n' > tests/testdata/checks/package.json
printf 'version: 2\nupdates:\n  - package-ecosystem: npm\n' \
  > tests/testdata/checks/dependabot.yml
```

- [ ] **Step 2: Write the failing test**

`tests/checks-file.test.sh`:

```bash
#!/usr/bin/env bash
# Tests the file_exists and file_matches branches of run_check.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly REPO="$SCRIPT_DIR/testdata/checks"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/checks.sh
source "$SCRIPT_DIR/../bin/lib/checks.sh"

status_of() { jq -r .status <<< "$1"; }

echo "Testing file checks"

r='{"id":"t","check":{"type":"file_exists","path":"README.md"}}'
assert_eq "existing file passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"file_exists","path":"NOPE.md"}}'
assert_eq "missing file fails" "fail" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"file_matches","path":"README.md","pattern":"^# Fixture"}}'
assert_eq "matching pattern passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"file_matches","path":"README.md","pattern":"^# Absent"}}'
assert_eq "non-matching pattern fails" "fail" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"file_matches","path":"GONE.md","pattern":"x"}}'
assert_eq "pattern on missing file fails" "fail" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"file_matches","path":"package.json","query":".version","expect":"1.2.3"}}'
assert_eq "json query matching expect passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"file_matches","path":"package.json","query":".version","expect":"9.9.9"}}'
result="$(run_check "$r" "$REPO" "")"
assert_eq "json query mismatching expect fails" "fail" "$(status_of "$result")"
assert_contains "failure detail reports actual value" "$(jq -r .detail <<< "$result")" "1.2.3"

r='{"id":"t","check":{"type":"file_matches","path":"dependabot.yml","query":".version","expect":"2"}}'
assert_eq "yaml query passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"wat"}}'
assert_eq "unknown check type errors" "error" "$(status_of "$(run_check "$r" "$REPO" "")")"

finish_tests
```

- [ ] **Step 3: Run the test to verify it fails**

Run: `bash tests/checks-file.test.sh`
Expected: FAIL — `bin/lib/checks.sh: No such file or directory`.

- [ ] **Step 4: Write the implementation**

`bin/lib/checks.sh`:

```bash
#!/usr/bin/env bash
# Check execution for ccg-audit. Sourced, not executed.
#
# Provides:
#   run_check <rule_json> <repo_dir> <owner_repo>
#     → {"status":"pass|fail|skip|manual|error","detail":"..."}

_ccg_emit() {
  jq -cn --arg s "$1" --arg d "$2" '{status: $s, detail: $d}'
}

_ccg_check_file_exists() {
  local rule="$1" repo="$2" path
  path="$(jq -r '.check.path' <<< "$rule")"
  if [ -e "$repo/$path" ]; then
    _ccg_emit pass "$path exists"
  else
    _ccg_emit fail "$path is missing"
  fi
}

_ccg_check_file_matches() {
  local rule="$1" repo="$2" path pattern query expect actual
  path="$(jq -r '.check.path' <<< "$rule")"
  if [ ! -f "$repo/$path" ]; then
    _ccg_emit fail "$path is missing"
    return 0
  fi

  pattern="$(jq -r '.check.pattern // ""' <<< "$rule")"
  if [ -n "$pattern" ]; then
    if grep -Eq -- "$pattern" "$repo/$path"; then
      _ccg_emit pass "$path matches /$pattern/"
    else
      _ccg_emit fail "$path does not match /$pattern/"
    fi
    return 0
  fi

  query="$(jq -r '.check.query // ""' <<< "$rule")"
  if [ -z "$query" ]; then
    _ccg_emit error "file_matches needs either pattern or query"
    return 0
  fi
  expect="$(jq -r '.check.expect // ""' <<< "$rule")"

  case "$path" in
    *.json) actual="$(jq -r "$query" "$repo/$path" 2> /dev/null || echo '<query error>')" ;;
    *) actual="$(yq -r "$query" "$repo/$path" 2> /dev/null || echo '<query error>')" ;;
  esac

  if [ "$actual" = "$expect" ]; then
    _ccg_emit pass "$path: $query is $expect"
  else
    _ccg_emit fail "$path: $query is $actual, want $expect"
  fi
}

run_check() {
  local rule="$1" repo="$2" slug="$3" type
  type="$(jq -r '.check.type // "<missing>"' <<< "$rule")"
  case "$type" in
    file_exists) _ccg_check_file_exists "$rule" "$repo" ;;
    file_matches) _ccg_check_file_matches "$rule" "$repo" ;;
    *) _ccg_emit error "unknown check type: $type" ;;
  esac
}
```

`slug` is unused in this task; Task 5 uses it for `gh_api`. Keep it in the signature now so no caller changes later.

- [ ] **Step 5: Run the test to verify it passes**

Run: `bash tests/checks-file.test.sh`
Expected: PASS — 11 assertions pass.

- [ ] **Step 6: Lint**

Run: `shellcheck bin/lib/checks.sh tests/checks-file.test.sh && shfmt -d -i 2 -ci bin/lib/checks.sh tests/checks-file.test.sh`
Expected: no output, exit 0.

Note: shellcheck may warn SC2034 (unused variable) about `slug` in Task 4's version. If it does, leave the parameter and add `# shellcheck disable=SC2034 -- consumed by _ccg_check_gh_api in the next task` above the `local` line.

- [ ] **Step 7: Commit**

```bash
git add bin/lib/checks.sh tests/checks-file.test.sh tests/testdata/checks
git commit -m "feat: add file_exists and file_matches checks"
```

---

### Task 5: Command, gh_api, and manual checks

**Files:**
- Modify: `bin/lib/checks.sh` (add three branches to the `case` in `run_check`)
- Test: `tests/checks-command.test.sh`

**Interfaces:**
- Consumes: `run_check`, `_ccg_emit` from Task 4
- Produces: `run_check` now handles all five check types. Honors `CCG_OFFLINE=1` to force every `gh_api` check to `skip`, which is what makes the test suite runnable without network or credentials.

- [ ] **Step 1: Write the failing test**

`tests/checks-command.test.sh`:

```bash
#!/usr/bin/env bash
# Tests the command, gh_api, and manual branches of run_check. gh_api is
# exercised only in offline and no-remote modes — the suite must never
# require network access or GitHub credentials.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly REPO="$SCRIPT_DIR/testdata/checks"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/checks.sh
source "$SCRIPT_DIR/../bin/lib/checks.sh"

status_of() { jq -r .status <<< "$1"; }

echo "Testing command, gh_api, and manual checks"

r='{"id":"t","check":{"type":"command","cmd":"true"}}'
assert_eq "zero-exit command passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"command","cmd":"false"}}'
assert_eq "non-zero-exit command fails" "fail" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"command","cmd":"exit 3","expect_exit":3}}'
assert_eq "expected non-zero exit passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"command","cmd":"echo hello","expect":"hello"}}'
assert_eq "matching stdout passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"command","cmd":"echo goodbye","expect":"hello"}}'
assert_eq "mismatching stdout fails" "fail" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"command","cmd":"test -f README.md"}}'
assert_eq "command runs inside the repo dir" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"gh_api","path":"repos/{owner_repo}","jq":".private","expect":"false"}}'
assert_eq "offline skips gh_api" "skip" \
  "$(CCG_OFFLINE=1 run_check "$r" "$REPO" "CCG-Labs/x")"
assert_eq "no remote skips gh_api" "skip" "$(run_check "$r" "$REPO" "")"

r='{"id":"t","check":{"type":"manual","reference":"references/github.md#iam"}}'
result="$(run_check "$r" "$REPO" "")"
assert_eq "manual check reports manual" "manual" "$(status_of "$result")"
assert_contains "manual detail carries the reference" \
  "$(jq -r .detail <<< "$result")" "references/github.md#iam"

finish_tests
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash tests/checks-command.test.sh`
Expected: FAIL — every check returns `error` ("unknown check type"), so all 10 assertions fail.

- [ ] **Step 3: Add the three check functions**

Insert into `bin/lib/checks.sh` above `run_check`:

```bash
_ccg_check_command() {
  local rule="$1" repo="$2" cmd expect_exit expect out rc=0
  cmd="$(jq -r '.check.cmd' <<< "$rule")"
  expect_exit="$(jq -r '.check.expect_exit // 0' <<< "$rule")"
  expect="$(jq -r '.check.expect // ""' <<< "$rule")"

  out="$(cd "$repo" && bash -c "$cmd" 2>&1)" || rc=$?

  if [ "$rc" -ne "$expect_exit" ]; then
    _ccg_emit fail "exit $rc, want $expect_exit: ${out:0:200}"
    return 0
  fi
  if [ -n "$expect" ] && [ "$out" != "$expect" ]; then
    _ccg_emit fail "output '${out:0:200}', want '$expect'"
    return 0
  fi
  _ccg_emit pass "command succeeded"
}

_ccg_check_gh_api() {
  local rule="$1" slug="$2" path query expect actual rc=0

  if [ "${CCG_OFFLINE:-0}" = "1" ]; then
    _ccg_emit skip "offline mode"
    return 0
  fi
  if [ -z "$slug" ]; then
    _ccg_emit skip "no github remote"
    return 0
  fi

  path="$(jq -r '.check.path' <<< "$rule")"
  path="${path//\{owner_repo\}/$slug}"
  query="$(jq -r '.check.jq // "."' <<< "$rule")"
  expect="$(jq -r '.check.expect // ""' <<< "$rule")"

  actual="$(gh api "$path" --jq "$query" 2> /dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    _ccg_emit fail "gh api $path failed (exit $rc)"
    return 0
  fi
  if [ "$actual" = "$expect" ]; then
    _ccg_emit pass "$query is $expect"
  else
    _ccg_emit fail "$query is $actual, want $expect"
  fi
}

_ccg_check_manual() {
  local rule="$1" reference
  reference="$(jq -r '.check.reference // "see references/"' <<< "$rule")"
  _ccg_emit manual "$reference"
}
```

`gh_api` builds an argument vector rather than `eval`-ing a command string. That is why the schema splits `path`, `jq`, and `expect` into separate fields.

- [ ] **Step 4: Extend the dispatch**

Replace the `case` body in `run_check`:

```bash
  case "$type" in
    file_exists) _ccg_check_file_exists "$rule" "$repo" ;;
    file_matches) _ccg_check_file_matches "$rule" "$repo" ;;
    command) _ccg_check_command "$rule" "$repo" ;;
    gh_api) _ccg_check_gh_api "$rule" "$slug" ;;
    manual) _ccg_check_manual "$rule" ;;
    *) _ccg_emit error "unknown check type: $type" ;;
  esac
```

If Task 4 added a `# shellcheck disable=SC2034` for `slug`, remove it now — `slug` is used.

- [ ] **Step 5: Run both check test files to verify they pass**

Run: `bash tests/checks-command.test.sh && bash tests/checks-file.test.sh`
Expected: PASS — 10 assertions then 11 assertions.

- [ ] **Step 6: Lint**

Run: `shellcheck bin/lib/checks.sh tests/checks-command.test.sh && shfmt -d -i 2 -ci bin/lib/checks.sh tests/checks-command.test.sh`
Expected: no output, exit 0.

- [ ] **Step 7: Commit**

```bash
git add bin/lib/checks.sh tests/checks-command.test.sh
git commit -m "feat: add command, gh_api, and manual checks"
```

---

### Task 6: The ccg-audit entrypoint

**Files:**
- Create: `bin/ccg-audit`
- Test: `tests/audit.test.sh`
- Create: `tests/testdata/audit/{compliant,broken}/` fixture repos

**Interfaces:**
- Consumes: `detect_stacks` (Task 2), `load_rules` / `validate_rules` (Task 3), `run_check` (Tasks 4–5)
- Produces: the `ccg-audit` CLI and the JSON contract every command in plan 3 depends on.

```
Usage: ccg-audit [--repo DIR] [--baseline DIR] [--offline] [--format json|text]
```

Output shape:

```json
{"schema":1,"repo":"CCG-Labs/foo","stacks":["bash"],
 "score":{"required":{"pass":1,"fail":1},"recommended":{"pass":0,"fail":1}},
 "results":[{"id":"docs.readme","status":"fail","severity":"required",
             "category":"docs","stack":"core","detail":"README.md is missing",
             "rationale":"...","remedy_available":true}]}
```

`repo` is `null` when there is no GitHub remote. `skip` and `manual` results appear in `results` but are counted in neither `score` bucket.

Exit: `0` when no required rule failed, `1` when one or more did, `2` on usage or manifest error.

- [ ] **Step 1: Build the fixture repos**

```bash
mkdir -p tests/testdata/audit/compliant tests/testdata/audit/broken

# compliant: satisfies both core rules
printf '# Compliant fixture\n' > tests/testdata/audit/compliant/README.md
printf 'MIT\n' > tests/testdata/audit/compliant/LICENSE

# broken: fails the required rule and the recommended one
printf '#!/usr/bin/env bash\necho hi\n' > tests/testdata/audit/broken/script.sh
```

`broken` also contains a `.sh` file so the run reports `stacks: ["bash"]`, proving detection feeds through to output even when no stack manifest exists yet.

- [ ] **Step 2: Write the failing test**

`tests/audit.test.sh`:

```bash
#!/usr/bin/env bash
# End-to-end tests for bin/ccg-audit against compliant and broken fixture
# repos. Always runs with --offline so no network or gh credentials are needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly DATA="$SCRIPT_DIR/testdata/audit"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

run_audit() {
  "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json
}

echo "Testing ccg-audit"

ok="$(run_audit "$DATA/compliant")"
assert_eq "schema version is 1" "1" "$(jq -r .schema <<< "$ok")"
assert_eq "compliant repo has no required failures" "0" \
  "$(jq -r .score.required.fail <<< "$ok")"
assert_eq "compliant repo passes one required rule" "1" \
  "$(jq -r .score.required.pass <<< "$ok")"
assert_eq "compliant repo passes one recommended rule" "1" \
  "$(jq -r .score.recommended.pass <<< "$ok")"
assert_eq "no github remote reports null repo" "null" "$(jq -r .repo <<< "$ok")"
assert_exit_code "compliant repo exits 0" 0 \
  "$AUDIT" --repo "$DATA/compliant" --baseline "$BASELINE" --offline

bad="$(run_audit "$DATA/broken")"
assert_eq "broken repo fails one required rule" "1" \
  "$(jq -r .score.required.fail <<< "$bad")"
assert_eq "broken repo fails one recommended rule" "1" \
  "$(jq -r .score.recommended.fail <<< "$bad")"
assert_eq "broken repo detects the bash stack" "bash" \
  "$(jq -r '.stacks[0]' <<< "$bad")"
assert_eq "failing result carries its rationale" \
  "A repo with no README is undocumented by definition." \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .rationale' <<< "$bad")"
assert_eq "failing result advertises an available remedy" "true" \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .remedy_available' <<< "$bad")"
assert_exit_code "broken repo exits 1" 1 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$BASELINE" --offline

text="$("$AUDIT" --repo "$DATA/broken" --baseline "$BASELINE" --offline --format text || true)"
assert_contains "text format names the failing rule" "$text" "docs.readme"
assert_contains "text format shows a score" "$text" "required"

assert_exit_code "unknown flag exits 2" 2 "$AUDIT" --wat
assert_exit_code "missing baseline exits 2" 2 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$SCRIPT_DIR/nope" --offline

finish_tests
```

- [ ] **Step 3: Run the test to verify it fails**

Run: `bash tests/audit.test.sh`
Expected: FAIL — `bin/ccg-audit: No such file or directory`.

- [ ] **Step 4: Write the implementation**

`bin/ccg-audit`:

```bash
#!/usr/bin/env bash
# Scores a repository against the CCG Labs baseline manifest and emits JSON.
#
# Usage: ccg-audit [--repo DIR] [--baseline DIR] [--offline] [--format json|text]
#
# Exit: 0 no required failures, 1 one or more required failures,
#       2 usage or manifest error.
set -euo pipefail

BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly BIN_DIR
# shellcheck source=bin/lib/detect.sh
source "$BIN_DIR/lib/detect.sh"
# shellcheck source=bin/lib/manifest.sh
source "$BIN_DIR/lib/manifest.sh"
# shellcheck source=bin/lib/checks.sh
source "$BIN_DIR/lib/checks.sh"

usage() {
  cat >&2 << 'EOF'
Usage: ccg-audit [--repo DIR] [--baseline DIR] [--offline] [--format json|text]

  --repo DIR      repository to audit (default: current directory)
  --baseline DIR  baseline manifest directory (default: <plugin>/baseline)
  --offline       skip all gh_api checks
  --format FMT    json (default) or text
EOF
}

repo_dir="."
baseline_dir="$BIN_DIR/../baseline"
format="json"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      repo_dir="${2:-}"
      shift 2
      ;;
    --baseline)
      baseline_dir="${2:-}"
      shift 2
      ;;
    --offline)
      export CCG_OFFLINE=1
      shift
      ;;
    --format)
      format="${2:-}"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "ccg-audit: unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
done

if [ ! -d "$repo_dir" ]; then
  echo "ccg-audit: not a directory: $repo_dir" >&2
  exit 2
fi
case "$format" in
  json | text) ;;
  *)
    echo "ccg-audit: unknown format: $format" >&2
    exit 2
    ;;
esac

# Prints owner/name for a GitHub origin remote, or nothing.
_ccg_repo_slug() {
  local url
  url="$(git -C "$1" remote get-url origin 2> /dev/null)" || return 0
  case "$url" in
    git@github.com:*) url="${url#git@github.com:}" ;;
    https://github.com/*) url="${url#https://github.com/}" ;;
    *) return 0 ;;
  esac
  printf '%s\n' "${url%.git}"
}

# Returns 0 if the rule's applies_when preconditions hold.
_ccg_rule_applies() {
  local rule="$1" repo="$2" slug="$3" want path
  want="$(jq -r '.applies_when.remote // ""' <<< "$rule")"
  if [ "$want" = "github" ] && [ -z "$slug" ]; then return 1; fi
  path="$(jq -r '.applies_when.path_exists // ""' <<< "$rule")"
  if [ -n "$path" ] && [ ! -e "$repo/$path" ]; then return 1; fi
  path="$(jq -r '.applies_when.path_absent // ""' <<< "$rule")"
  if [ -n "$path" ] && [ -e "$repo/$path" ]; then return 1; fi
  return 0
}

slug="$(_ccg_repo_slug "$repo_dir")"
mapfile -t stacks < <(detect_stacks "$repo_dir")

rules="$(load_rules "$baseline_dir" "${stacks[@]+"${stacks[@]}"}")"
validate_rules "$rules"

results='[]'
total="$(jq 'length' <<< "$rules")"
for ((i = 0; i < total; i++)); do
  rule="$(jq -c ".[$i]" <<< "$rules")"

  if _ccg_rule_applies "$rule" "$repo_dir" "$slug"; then
    outcome="$(run_check "$rule" "$repo_dir" "$slug")"
  else
    outcome="$(_ccg_emit skip "preconditions not met")"
  fi

  entry="$(jq -cn --argjson rule "$rule" --argjson out "$outcome" '{
    id: $rule.id,
    status: $out.status,
    severity: $rule.severity,
    category: $rule.category,
    stack: $rule.stack,
    detail: $out.detail,
    rationale: $rule.rationale,
    remedy_available: (($rule.remedy // null) != null
                       and $rule.remedy.type != "manual")
  }')"
  results="$(jq -cn --argjson a "$results" --argjson b "$entry" '$a + [$b]')"
done

stacks_json="$(printf '%s\n' "${stacks[@]+"${stacks[@]}"}" \
  | jq -R . | jq -sc 'map(select(. != ""))')"

report="$(jq -n \
  --arg repo "$slug" \
  --argjson stacks "$stacks_json" \
  --argjson results "$results" '
  def tally($sev; $st): [$results[] | select(.severity == $sev and .status == $st)] | length;
  {
    schema: 1,
    repo: (if $repo == "" then null else $repo end),
    stacks: $stacks,
    score: {
      required: {pass: tally("required"; "pass"), fail: tally("required"; "fail")},
      recommended: {pass: tally("recommended"; "pass"), fail: tally("recommended"; "fail")}
    },
    results: $results
  }')"

if [ "$format" = "json" ]; then
  jq . <<< "$report"
else
  jq -r '
    "CCG baseline audit — \(.repo // "local repo")",
    "stacks: \(if (.stacks | length) == 0 then "none detected" else (.stacks | join(", ")) end)",
    "",
    "required:    \(.score.required.pass) pass, \(.score.required.fail) fail",
    "recommended: \(.score.recommended.pass) pass, \(.score.recommended.fail) fail",
    "",
    (.results
     | group_by(.category)[]
     | "[\(.[0].category)]",
       (.[] | "  \(
         if .status == "pass" then "✓"
         elif .status == "fail" then "✗"
         elif .status == "manual" then "?"
         else "-" end
       ) \(.id) — \(.detail)")
    )' <<< "$report"
fi

if [ "$(jq -r .score.required.fail <<< "$report")" -gt 0 ]; then
  exit 1
fi
exit 0
```

Two bash subtleties worth knowing: `"${stacks[@]+"${stacks[@]}"}"` expands to nothing rather than an empty string when the array is empty, which matters under `set -u`. And `validate_rules` returning 2 aborts the script under `set -e`, which is the behavior the "missing baseline exits 2" assertion checks.

- [ ] **Step 5: Run the test to verify it passes**

```bash
chmod +x bin/ccg-audit
bash tests/audit.test.sh
```

Expected: PASS — 16 assertions pass.

- [ ] **Step 6: Lint**

Run: `shellcheck bin/ccg-audit tests/audit.test.sh && shfmt -d -i 2 -ci bin/ccg-audit tests/audit.test.sh`
Expected: no output, exit 0.

- [ ] **Step 7: Run the whole suite**

Run: `bash tests/run-all.sh`
Expected: "All test files passed".

- [ ] **Step 8: Commit**

```bash
git add bin/ccg-audit tests/audit.test.sh tests/testdata/audit
git commit -m "feat: add ccg-audit entrypoint with json and text output"
```

---

### Task 7: The ccg-apply remedy applier

**Files:**
- Create: `bin/lib/remedies.sh`
- Create: `bin/ccg-apply`
- Test: `tests/apply.test.sh`
- Create: `tests/testdata/assets/` fixture assets

**Interfaces:**
- Consumes: the audit JSON from Task 6; `load_rules` from Task 3
- Produces:
  - `apply_remedy <rule_json> <repo_dir> <assets_dir> <dry_run>` — prints one line describing the action taken and returns 0, or prints to stderr and returns 1 on failure. `dry_run` is `1` or `0`.
  - The `ccg-apply` CLI:

```
Usage: ccg-apply [--repo DIR] [--baseline DIR] [--assets DIR] [--dry-run] [--force]
```

It runs an audit internally, applies a remedy for every `fail` result whose rule has a non-`manual` remedy, prints `manual` remedies as instructions without acting, and re-audits at the end. Exit follows the re-audit: `0` if no required failures remain.

`merge_asset` strategies:

| Strategy | Behavior |
|---|---|
| `deep_merge` | `yq eval-all '. as $i ireduce ({}; . * $i)'` — fragment values win on conflict, nested maps merge |
| `append_unique` | Appends fragment array elements to the target array at `path`, skipping any whose `key` field already exists in the target |

- [ ] **Step 1: Build the fixture assets**

```bash
mkdir -p tests/testdata/assets/core
printf '# TODO: describe this project\n' > tests/testdata/assets/core/README.md

cat > tests/testdata/assets/core/precommit-fragment.yaml << 'EOF'
repos:
  - repo: local
    hooks:
      - id: lint-bash
        name: lint bash
        entry: scripts/ci/lint-bash.sh
        language: script
        files: \.sh$
EOF

cat > tests/testdata/assets/core/settings-fragment.json << 'EOF'
{"permissions": {"allow": ["Bash(shellcheck:*)"]}}
EOF
```

- [ ] **Step 2: Write the failing test**

`tests/apply.test.sh`:

```bash
#!/usr/bin/env bash
# Tests bin/lib/remedies.sh and bin/ccg-apply. Every case works on a
# throwaway copy of a fixture repo so tests never mutate testdata.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly ASSETS="$SCRIPT_DIR/testdata/assets"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/remedies.sh
source "$SCRIPT_DIR/../bin/lib/remedies.sh"

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

echo "Testing remedies"

# copy_asset into an empty repo
mkdir -p "$WORK/copy"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"README.md"}}'
apply_remedy "$rule" "$WORK/copy" "$ASSETS" 0 > /dev/null
assert_exit_code "copy_asset creates the file" 0 test -f "$WORK/copy/README.md"

# copy_asset must not clobber existing content
mkdir -p "$WORK/noclobber"
printf 'mine\n' > "$WORK/noclobber/README.md"
apply_remedy "$rule" "$WORK/noclobber" "$ASSETS" 0 > /dev/null || true
assert_eq "copy_asset leaves an existing file alone" "mine" \
  "$(cat "$WORK/noclobber/README.md")"

# dry run writes nothing
mkdir -p "$WORK/dry"
apply_remedy "$rule" "$WORK/dry" "$ASSETS" 1 > /dev/null
assert_exit_code "dry run creates nothing" 1 test -f "$WORK/dry/README.md"

# merge_asset deep_merge into existing JSON, preserving unrelated keys
mkdir -p "$WORK/merge/.claude"
printf '{"model":"opus","permissions":{"allow":["Bash(git:*)"]}}\n' \
  > "$WORK/merge/.claude/settings.json"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":".claude/settings.json","strategy":"deep_merge"}}'
apply_remedy "$rule" "$WORK/merge" "$ASSETS" 0 > /dev/null
assert_eq "deep_merge preserves unrelated keys" "opus" \
  "$(jq -r .model "$WORK/merge/.claude/settings.json")"
assert_eq "deep_merge adds the fragment value" "Bash(shellcheck:*)" \
  "$(jq -r '.permissions.allow | index("Bash(shellcheck:*)") as $i | .[$i]' \
    "$WORK/merge/.claude/settings.json")"

# merge_asset append_unique is idempotent
mkdir -p "$WORK/precommit"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: other\n' \
  > "$WORK/precommit/.pre-commit-config.yaml"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/precommit-fragment.yaml",
  "dest":".pre-commit-config.yaml","strategy":"append_unique","path":".repos","key":"repo"}}'
apply_remedy "$rule" "$WORK/precommit" "$ASSETS" 0 > /dev/null
apply_remedy "$rule" "$WORK/precommit" "$ASSETS" 0 > /dev/null
assert_eq "append_unique does not duplicate on a second run" "1" \
  "$(yq '[.repos[] | select(.repo == "local")] | length' \
    "$WORK/precommit/.pre-commit-config.yaml")"

# command remedy
mkdir -p "$WORK/cmd"
rule='{"id":"t","remedy":{"type":"command","cmd":"touch made-by-command"}}'
apply_remedy "$rule" "$WORK/cmd" "$ASSETS" 0 > /dev/null
assert_exit_code "command remedy runs in the repo" 0 test -f "$WORK/cmd/made-by-command"

# manual remedy acts on nothing but reports
mkdir -p "$WORK/man"
rule='{"id":"t","remedy":{"type":"manual","text":"do it yourself"}}'
out="$(apply_remedy "$rule" "$WORK/man" "$ASSETS" 0)"
assert_contains "manual remedy reports its text" "$out" "do it yourself"

echo ""
echo "Testing ccg-apply end to end"

mkdir -p "$WORK/e2e"
printf '#!/usr/bin/env bash\necho hi\n' > "$WORK/e2e/script.sh"
"$APPLY" --repo "$WORK/e2e" --baseline "$BASELINE" --assets "$ASSETS" --offline > /dev/null || true
assert_exit_code "apply fixes the required README rule" 0 test -f "$WORK/e2e/README.md"

finish_tests
```

- [ ] **Step 3: Run the test to verify it fails**

Run: `bash tests/apply.test.sh`
Expected: FAIL — `bin/lib/remedies.sh: No such file or directory`.

- [ ] **Step 4: Write the remedy library**

`bin/lib/remedies.sh`:

```bash
#!/usr/bin/env bash
# Remedy application for ccg-apply. Sourced, not executed.
#
# Provides:
#   apply_remedy <rule_json> <repo_dir> <assets_dir> <dry_run>
#     Prints a one-line description of the action. Returns 1 on failure.

_ccg_remedy_copy_asset() {
  local rule="$1" repo="$2" assets="$3" dry="$4" src dest
  src="$(jq -r '.remedy.src' <<< "$rule")"
  dest="$(jq -r '.remedy.dest' <<< "$rule")"

  if [ ! -f "$assets/$src" ]; then
    echo "ccg: asset not found: $assets/$src" >&2
    return 1
  fi
  if [ -e "$repo/$dest" ] && [ "${CCG_FORCE:-0}" != "1" ]; then
    echo "skip $dest (already exists; use --force to overwrite)"
    return 0
  fi
  if [ "$dry" = "1" ]; then
    echo "would create $dest from $src"
    return 0
  fi
  mkdir -p "$(dirname "$repo/$dest")"
  cp "$assets/$src" "$repo/$dest"
  echo "created $dest"
}

_ccg_remedy_merge_asset() {
  local rule="$1" repo="$2" assets="$3" dry="$4"
  local src dest strategy path key target tmp
  src="$(jq -r '.remedy.src' <<< "$rule")"
  dest="$(jq -r '.remedy.dest' <<< "$rule")"
  strategy="$(jq -r '.remedy.strategy // "deep_merge"' <<< "$rule")"
  target="$repo/$dest"

  if [ ! -f "$assets/$src" ]; then
    echo "ccg: asset not found: $assets/$src" >&2
    return 1
  fi
  if [ "$dry" = "1" ]; then
    echo "would $strategy $src into $dest"
    return 0
  fi
  if [ ! -f "$target" ]; then
    mkdir -p "$(dirname "$target")"
    cp "$assets/$src" "$target"
    echo "created $dest from $src"
    return 0
  fi

  tmp="$(mktemp)"
  case "$strategy" in
    deep_merge)
      case "$dest" in
        *.json)
          jq -s '.[0] * .[1]' "$target" "$assets/$src" > "$tmp"
          ;;
        *)
          yq eval-all '. as $i ireduce ({}; . * $i)' "$target" "$assets/$src" > "$tmp"
          ;;
      esac
      ;;
    append_unique)
      path="$(jq -r '.remedy.path' <<< "$rule")"
      key="$(jq -r '.remedy.key' <<< "$rule")"
      yq eval-all --inplace=false \
        "select(fi == 0) as \$t | select(fi == 1) as \$f
         | \$t | ${path} = ((${path} // []) + [\$f${path}[]
           | select([\$t${path}[]?.${key}] | contains([.${key}]) | not)])" \
        "$target" "$assets/$src" > "$tmp"
      ;;
    *)
      rm -f "$tmp"
      echo "ccg: unknown merge strategy: $strategy" >&2
      return 1
      ;;
  esac

  mv "$tmp" "$target"
  echo "merged $src into $dest ($strategy)"
}

_ccg_remedy_command() {
  local rule="$1" repo="$2" dry="$3" cmd
  cmd="$(jq -r '.remedy.cmd' <<< "$rule")"
  if [ "$dry" = "1" ]; then
    echo "would run: $cmd"
    return 0
  fi
  if ! (cd "$repo" && bash -c "$cmd" > /dev/null 2>&1); then
    echo "ccg: remedy command failed: $cmd" >&2
    return 1
  fi
  echo "ran: $cmd"
}

apply_remedy() {
  local rule="$1" repo="$2" assets="$3" dry="$4" type
  type="$(jq -r '.remedy.type // "none"' <<< "$rule")"
  case "$type" in
    copy_asset) _ccg_remedy_copy_asset "$rule" "$repo" "$assets" "$dry" ;;
    merge_asset) _ccg_remedy_merge_asset "$rule" "$repo" "$assets" "$dry" ;;
    command) _ccg_remedy_command "$rule" "$repo" "$dry" ;;
    manual) jq -r '"manual: " + (.remedy.text // "see references/")' <<< "$rule" ;;
    none)
      echo "no remedy defined"
      return 1
      ;;
    *)
      echo "ccg: unknown remedy type: $type" >&2
      return 1
      ;;
  esac
}
```

`copy_asset` refuses to overwrite by default. Scaffolding a new repo hits the create path; remediating an existing one must not silently destroy a file someone wrote.

If the `append_unique` yq expression proves awkward to get right, an acceptable equivalent is converting both documents to JSON with `yq -o=json`, doing the append-and-dedupe in `jq`, and converting back with `yq -P`. Match the test's behavior, not the exact expression.

- [ ] **Step 5: Write the CLI**

`bin/ccg-apply`:

```bash
#!/usr/bin/env bash
# Applies baseline remedies for every failing rule ccg-audit reports.
#
# Usage: ccg-apply [--repo DIR] [--baseline DIR] [--assets DIR]
#                  [--offline] [--dry-run] [--force]
#
# Exit: 0 no required failures remain, 1 some remain, 2 usage error.
set -euo pipefail

BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly BIN_DIR
# shellcheck source=bin/lib/manifest.sh
source "$BIN_DIR/lib/manifest.sh"
# shellcheck source=bin/lib/remedies.sh
source "$BIN_DIR/lib/remedies.sh"

usage() {
  cat >&2 << 'EOF'
Usage: ccg-apply [--repo DIR] [--baseline DIR] [--assets DIR]
                 [--offline] [--dry-run] [--force]
EOF
}

repo_dir="."
baseline_dir="$BIN_DIR/../baseline"
assets_dir="$BIN_DIR/../assets"
dry_run=0
offline=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      repo_dir="${2:-}"
      shift 2
      ;;
    --baseline)
      baseline_dir="${2:-}"
      shift 2
      ;;
    --assets)
      assets_dir="${2:-}"
      shift 2
      ;;
    --offline)
      offline=(--offline)
      shift
      ;;
    --dry-run)
      dry_run=1
      shift
      ;;
    --force)
      export CCG_FORCE=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "ccg-apply: unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
done

report="$("$BIN_DIR/ccg-audit" --repo "$repo_dir" --baseline "$baseline_dir" \
  "${offline[@]+"${offline[@]}"}" --format json || true)"

mapfile -t failing < <(jq -r '.results[] | select(.status == "fail") | .id' <<< "$report")

if [ "${#failing[@]}" -eq 0 ]; then
  echo "Nothing to fix — no failing rules."
else
  mapfile -t stacks < <(jq -r '.stacks[]' <<< "$report")
  rules="$(load_rules "$baseline_dir" "${stacks[@]+"${stacks[@]}"}")"

  for id in "${failing[@]}"; do
    rule="$(jq -c --arg id "$id" '.[] | select(.id == $id)' <<< "$rules")"
    printf '%s: ' "$id"
    apply_remedy "$rule" "$repo_dir" "$assets_dir" "$dry_run" || true
  done
fi

if [ "$dry_run" = "1" ]; then
  exit 0
fi

echo ""
echo "Re-auditing..."
"$BIN_DIR/ccg-audit" --repo "$repo_dir" --baseline "$baseline_dir" \
  "${offline[@]+"${offline[@]}"}" --format text
```

The final `ccg-audit` call is the last command, so its exit status becomes the script's — a failed remediation surfaces as a non-zero exit without extra plumbing.

- [ ] **Step 6: Run the test to verify it passes**

```bash
chmod +x bin/ccg-apply
bash tests/apply.test.sh
```

Expected: PASS — 10 assertions pass.

- [ ] **Step 7: Lint**

Run: `shellcheck bin/ccg-apply bin/lib/remedies.sh tests/apply.test.sh && shfmt -d -i 2 -ci bin/ccg-apply bin/lib/remedies.sh tests/apply.test.sh`
Expected: no output, exit 0.

- [ ] **Step 8: Commit**

```bash
git add bin/ccg-apply bin/lib/remedies.sh tests/apply.test.sh tests/testdata/assets
git commit -m "feat: add ccg-apply remedy applier"
```

---

### Task 8: Dogfood — this repo's own CI and quality gates

**Files:**
- Create: `.github/workflows/ci.yml`
- Create: `.pre-commit-config.yaml`
- Create: `.editorconfig`
- Create: `.gitignore`
- Modify: `README.md`

**Interfaces:**
- Consumes: `tests/run-all.sh` (Task 1), `bin/ccg-audit` (Task 6)
- Produces: a green CI run that lints the engine's own bash, runs the suite, and audits this repo with its own binary. Nothing later depends on this task's outputs; it is the gate that keeps every earlier task honest.

- [ ] **Step 1: Write the supporting config files**

`.gitignore` — this file already exists and contains `.superpowers/`. Add to it; do not replace it. Final content:

```gitignore
.superpowers/
.DS_Store
node_modules/
*.log
.claude/settings.local.json
```

`.editorconfig`:

```ini
root = true

[*]
charset = utf-8
end_of_line = lf
insert_final_newline = true
trim_trailing_whitespace = true
indent_style = space
indent_size = 2

[*.md]
trim_trailing_whitespace = false
```

`.pre-commit-config.yaml`:

```yaml
repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v5.0.0
    hooks:
      - id: end-of-file-fixer
      - id: trailing-whitespace
      - id: check-yaml
      - id: check-json
      - id: check-executables-have-shebangs

  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.10.0.1
    hooks:
      - id: shellcheck

  - repo: https://github.com/scop/pre-commit-shfmt
    rev: v3.10.0-2
    hooks:
      - id: shfmt
        args: ["-d", "-i", "2", "-ci"]
```

- [ ] **Step 2: Write the CI workflow**

`.github/workflows/ci.yml`:

```yaml
name: CI

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]

permissions:
  contents: read

jobs:
  ci:
    runs-on: ubuntu-latest

    steps:
      - uses: actions/checkout@v4 # PIN TO SHA in step 4

      - name: Install yq
        run: |
          sudo wget -qO /usr/local/bin/yq \
            https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_amd64
          sudo chmod +x /usr/local/bin/yq

      - name: Install shfmt
        run: |
          sudo wget -qO /usr/local/bin/shfmt \
            https://github.com/mvdan/sh/releases/download/v3.10.0/shfmt_v3.10.0_linux_amd64
          sudo chmod +x /usr/local/bin/shfmt

      - name: Lint shell
        run: |
          shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
          shfmt -d -i 2 -ci bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh

      - name: Run tests
        run: bash tests/run-all.sh

      - name: Audit this repo with its own baseline
        run: bin/ccg-audit --offline --format text
```

The job is named `ci` because that is the context name branch protection requires.

- [ ] **Step 3: Verify CI's steps pass locally**

```bash
shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
shfmt -d -i 2 -ci bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh
bash tests/run-all.sh
bin/ccg-audit --offline --format text
```

Expected: lint silent, all test files pass, audit reports 0 required failures (this repo has a README and a LICENSE).

- [ ] **Step 4: Pin the actions to SHAs**

```bash
npx pinact run
git diff .github/workflows/ci.yml
```

Expected: `uses: actions/checkout@v4` becomes `uses: actions/checkout@<40-char-sha> # v4`.

- [ ] **Step 5: Update the README**

Replace `README.md` with:

````markdown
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

Requires `bash` 4+, `git`, `jq`, `yq` (mikefarah v4), and `gh` for GitHub checks.
Pass `--offline` to skip everything that needs the network.

## Development

```bash
bash tests/run-all.sh
```

Design and plans live in `docs/superpowers/`.
````

- [ ] **Step 6: Commit**

```bash
git add .github .pre-commit-config.yaml .editorconfig .gitignore README.md
git commit -m "ci: lint, test, and self-audit the engine"
```

- [ ] **Step 7: Verify the full suite one final time**

Run: `bash tests/run-all.sh && bin/ccg-audit --offline`
Expected: "All test files passed", then exit 0 from the audit.

---

## What plan 2 and plan 3 depend on

Plan 2 (baseline content) writes YAML against the schema in Task 3 and assets consumed by Task 7's remedy types. It changes no code.

Plan 3 (commands and skills) shells out to `bin/ccg-audit --format json` and `bin/ccg-apply`, and reads the JSON contract fixed in Task 6. The four commands are markdown; the only executable surface they touch is these two binaries.
