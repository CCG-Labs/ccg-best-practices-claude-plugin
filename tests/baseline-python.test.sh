#!/usr/bin/env bash
# Fixture-based assertions for baseline/stacks/python.yaml. Always --offline:
# no python rule reaches the network, and the suite must never need one.
#
# The stack manifest is loaded only for a repo detect_stacks reports as
# `python`, so every fixture here carries a root pyproject.toml or a *.py
# file. A fixture that lost that would not fail these assertions — it would
# make every one of them read an empty status — so the first assertion in the
# file is that the manifest is loaded at all.
#
# Several fixtures below are workflow `run:` lines written as single-quoted
# shell strings — `$(pytest)` and `${{ ... }}` are data this file writes into
# a YAML file, not substitutions it wants performed.
# shellcheck disable=SC2016
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly ROOT="$SCRIPT_DIR/.."
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly ASSETS="$SCRIPT_DIR/../assets"
readonly DATA="$SCRIPT_DIR/testdata/baseline"
readonly MANIFEST="$BASELINE/stacks/python.yaml"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=tests/lib/audit-cache.sh
source "$SCRIPT_DIR/lib/audit-cache.sh"
# shellcheck source=bin/lib/remedies.sh
source "$SCRIPT_DIR/../bin/lib/remedies.sh"

# Fixtures sit inside this repo and have no .git of their own, so git would
# resolve their remote to this repo's origin. Same guard the rest of the
# suite uses.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT # nosemgrep: rm-rf-unguarded-variable -- the path is a readonly mktemp -d, set before this line
cache_init "$WORK/audit-cache"

readonly PY_RULE_IDS=(
  py.pyproject py.ruff-config py.ruff-format py.mypy-config py.mypy-strict
  py.test-runner py.ci-runs-tests py.lockfile py.requires-python
  py.no-setup-py py.dependabot py.precommit-hook py.name-not-placeholder
)

# py_repo <name> [pyproject.toml body] → the repo dir. A repo detect_stacks
# reports as `python` and nothing else: one *.py file, optionally a
# pyproject.toml, no shell script, no package.json, no CloudFormation. Every
# scratch fixture below starts here, so a rule's verdict cannot come from
# some other stack's manifest.
py_repo() {
  local dir="$WORK/$1"
  mkdir -p "$dir"
  printf 'def main() -> None:\n    pass\n' >"$dir/main.py"
  if [ "$#" -ge 2 ]; then
    printf '%s\n' "$2" >"$dir/pyproject.toml"
  fi
  printf '%s' "$dir"
}

echo "Testing python stack — the manifest is loaded, and only for a python repo"

assert_eq "the python stack is detected on the bare fixture" "python" \
  "$(cached_audit "$DATA/py-bare" | jq -r '.stacks | join(",")')"
assert_eq "every python rule is present in that report" "${#PY_RULE_IDS[@]}" \
  "$(cached_audit "$DATA/py-bare" | jq '[.results[] | select(.stack == "python")] | length')"
assert_eq "...and the manifest holds exactly those rules and no others" "" \
  "$(cached_audit "$DATA/py-bare" |
    jq -r --arg want "$(printf '%s\n' "${PY_RULE_IDS[@]}" | sort | tr '\n' ' ')" '
      ([.results[] | select(.stack == "python") | .id] | sort | join(" ") + " ") as $got
      | if $got == $want then "" else "got: \($got)" end')"
# A repo with neither a pyproject.toml nor a *.py file must not be audited
# against this manifest at all. Without this, every "fails on the bare
# fixture" assertion below could be satisfied by a rule that is never loaded.
assert_eq "no python rule is loaded for a repo with no pyproject.toml and no *.py" "0" \
  "$(cached_audit "$DATA/bare" | jq '[.results[] | select(.stack == "python")] | length')"
# Both halves of the trigger, because the *.py half is what makes this the
# widest detector in the plan and several severity arguments depend on it.
detect_only="$WORK/detect-toml-only"
mkdir -p "$detect_only"
printf '[project]\nname = "x"\n' >"$detect_only/pyproject.toml"
assert_eq "a pyproject.toml with no *.py file loads the manifest too" "python" \
  "$(cached_audit "$detect_only" | jq -r '.stacks | join(",")')"

echo "Testing python stack — yq, TOML, and the constraint the whole manifest is built on"

# THE MEASUREMENT THAT HAD TO COME FIRST. The engine reads a non-JSON
# file_matches target with yq, and pyproject.toml is TOML. Three properties,
# all load-bearing, all asserted here rather than described in a comment.
readonly PROBE_TOML="$WORK/probe.toml"
cat >"$PROBE_TOML" <<'TOML'
[project]
name = "example"
requires-python = ">=3.11"
dependencies = ["httpx>=0.27"]

[tool.mypy]
strict = true

[[tool.mypy.overrides]]
module = "thirdparty.*"
ignore_missing_imports = true
TOML

# (1) yq READS TOML. Nested tables, hyphenated keys and arrays of tables all
# decode, which is what makes a `query` against pyproject.toml possible at
# all — the alternative finding would have made every rule in the table a
# hand-written `command` check.
assert_eq "yq reads a scalar out of a TOML file" "example" \
  "$(yq -r '.project.name' "$PROBE_TOML" 2>/dev/null)"
assert_eq "...including a hyphenated key and a nested table" ">=3.11 true" \
  "$(yq -r '.project."requires-python"' "$PROBE_TOML" 2>/dev/null) $(yq -r '.tool.mypy.strict' "$PROBE_TOML" 2>/dev/null)"
assert_eq "...and an array of tables survives a round trip through -o=json" "1 thirdparty.*" \
  "$(yq -o=json -I=0 '.' "$PROBE_TOML" | jq -r '.tool.mypy.overrides | length') $(yq -o=json -I=0 '.' "$PROBE_TOML" | jq -r '.tool.mypy.overrides[0].module')"

# (2) THE ENCODER IS THE CONSTRAINT, NOT THE PARSER, and this is the
# assertion that keeps a future author from writing `query: .project.dependencies`.
# yq picks its OUTPUT format from the filename too, so a .toml target is
# re-encoded as TOML, and the TOML encoder refuses a root-level sequence. The
# engine turns that non-zero exit into `<query error>` and then into a FAIL —
# on a repository whose pyproject.toml is perfectly correct. Same fail-closed
# shape as an unquoted `expect: false`.
assert_exit_code "a sequence-valued query against a .toml target is refused by yq" 1 \
  yq -r '.project.dependencies' "$PROBE_TOML"
assert_eq "...while the same query reduced to a scalar is fine" "1" \
  "$(yq -r '.project.dependencies | length' "$PROBE_TOML" 2>/dev/null)"
# ...and the consequence measured end to end, through the engine, on a rule
# that does the wrong thing — because the two halves above only matter if the
# engine really does turn the refusal into a red on a compliant repository.
seq_probe="$WORK/seq-probe-baseline"
mkdir -p "$seq_probe"
cat >"$seq_probe/core.yaml" <<'YAML'
version: 1
rules:
  - id: probe.toml-sequence
    category: quality
    severity: recommended
    check:
      type: file_matches
      path: pyproject.toml
      query: .project.dependencies
      expect: '["httpx>=0.27"]'
    rationale: "Proves a sequence-valued query against a TOML target fails closed."
  - id: probe.toml-scalar
    category: quality
    severity: recommended
    check:
      type: file_matches
      path: pyproject.toml
      query: .project.dependencies | length
      expect: "1"
    rationale: "...and that the same question asked as a scalar does not."
YAML
seq_repo="$WORK/seq-repo"
mkdir -p "$seq_repo"
cp "$PROBE_TOML" "$seq_repo/pyproject.toml"
assert_eq "so a sequence-valued rule fails closed on a correct pyproject.toml" "fail" \
  "$(cached_status "$seq_repo" probe.toml-sequence --baseline "$seq_probe")"
assert_contains "...with a detail that names neither the file's problem nor a fix" \
  "$(cached_detail "$seq_repo" probe.toml-sequence --baseline "$seq_probe")" "<query error>"
assert_eq "...and the scalar form of the same question passes" "pass" \
  "$(cached_status "$seq_repo" probe.toml-scalar --baseline "$seq_probe")"
# ...so no rule in the shipped manifest may read pyproject.toml with anything
# but a scalar query. Derived from the manifest rather than listed, so a rule
# added later joins the guard on the commit that adds it.
assert_eq "every query in the manifest aimed at pyproject.toml reduces to a scalar" "" \
  "$(for id in $(yq -r '.rules[] | select(.check.type == "file_matches" and .check.path == "pyproject.toml") | .id' "$MANIFEST"); do
    q="$(id="$id" yq -r '.rules[] | select(.id == strenv(id)) | .check.query' "$MANIFEST")"
    yq -r "$q" "$PROBE_TOML" >/dev/null 2>&1 || printf '%s ' "$id"
  done)"

# (3) yq's `type` IS NOT jq's, which is why every non-trivial expression in
# this manifest is jq over `yq -o=json` rather than a yq query. A query ported
# from the TypeScript stack's `type == "object"` idiom evaluates to false for
# every value and the rule silently asserts nothing.
assert_eq "yq's type yields a YAML tag, not a jq type name" "!!str !!map" \
  "$(yq -r '.project.name | type' "$PROBE_TOML" 2>/dev/null) $(yq -r '.project | type' "$PROBE_TOML" 2>/dev/null)"
assert_eq "...so a jq-style type test over TOML is silently false in yq, and true in jq" "false true" \
  "$(yq -r '.project | type == "object"' "$PROBE_TOML" 2>/dev/null) $(yq -o=json -I=0 '.' "$PROBE_TOML" | jq -r '.project | type == "object"')"

# (4) merge_asset CANNOT WRITE A TOML DESTINATION, which is why every rule
# that reads one key out of pyproject.toml has a `manual` remedy. Measured
# through the real remedy engine rather than argued.
toml_assets="$WORK/toml-assets/python"
mkdir -p "$toml_assets"
printf '[tool.ruff]\nline-length = 100\n' >"$toml_assets/probe-fragment.toml"
toml_target="$WORK/toml-target"
mkdir -p "$toml_target"
cp "$PROBE_TOML" "$toml_target/pyproject.toml"
readonly TOML_MERGE_RULE='{"id":"probe","remedy":{"type":"merge_asset",
  "src":"python/probe-fragment.toml","dest":"pyproject.toml","strategy":"deep_merge"}}'
toml_merge_rc=0
apply_remedy "$TOML_MERGE_RULE" "$toml_target" "$WORK/toml-assets" 0 >/dev/null 2>&1 ||
  toml_merge_rc=$?
# The verdict differs by yq version — v4.44.3, which .github/workflows/ci.yml
# pins, refuses outright; a current yq succeeds and reflows the file — so the
# assertion is the property that holds either way and is the reason for the
# decision: no manifest rule may rely on it.
#
# The "either refuses or reflows" assertion below is deliberately weak, and
# BOTH ARMS ARE PINNED SEPARATELY so it cannot pass vacuously: on a yq that
# refuses, the target must be untouched; on a yq that succeeds, the merge must
# actually have landed. An earlier version asserted only the disjunction,
# which on a current yq was satisfied by any change at all.
assert_eq "no rule in the manifest merges into pyproject.toml" "" \
  "$(yq -r '[.rules[] | select(.remedy.type == "merge_asset" and .remedy.dest == "pyproject.toml") | .id] | join(", ")' "$MANIFEST")"
assert_eq "...and the only remedy that writes it at all is a whole-file copy_asset" \
  "py.pyproject copy_asset" \
  "$(yq -r '[.rules[] | select(.remedy.dest == "pyproject.toml") | .id + " " + .remedy.type] | join(", ")' "$MANIFEST")"
# ...and the merge really is the thing that cannot be relied on: on the pinned
# yq it exits non-zero and leaves the file untouched, so this records which
# way this machine's yq went rather than asserting one of them.
if [ "$toml_merge_rc" -ne 0 ]; then
  assert_eq "this yq REFUSES a TOML merge, and leaves the target byte-for-byte unchanged" "same" \
    "$(cmp -s "$PROBE_TOML" "$toml_target/pyproject.toml" && echo same || echo differs)"
  assert_eq "...which is the arm the pinned v4.44.3 takes, so no remedy may rely on the other" "yes" \
    "$([ "$toml_merge_rc" -ne 0 ] && echo yes || echo no)"
else
  assert_eq "this yq ACCEPTS a TOML merge, and the fragment's value really landed" "100" \
    "$(yq -r '.tool.ruff."line-length"' "$toml_target/pyproject.toml" 2>/dev/null)"
  assert_eq "...and it rewrote the file rather than leaving it alone, which is the lossy half" "differs" \
    "$(cmp -s "$PROBE_TOML" "$toml_target/pyproject.toml" && echo same || echo differs)"
fi

echo "Testing python stack — the bare fixture, rule by rule"

# The WHOLE table, not just the failures, and each expectation carries its
# reason. Two rules are gated on a pyproject.toml the bare fixture does not
# have, one on a dependabot.yml, and one is vacuous — asserting "everything
# fails" would have meant bending those four until it was true.
bare_expect() { # <rule id> <expected status>
  assert_eq "$1 is $2 on the bare fixture" "$2" "$(cached_status "$DATA/py-bare" "$1")"
}
bare_expect py.pyproject fail
bare_expect py.ruff-config fail
bare_expect py.mypy-config fail
bare_expect py.mypy-strict fail
bare_expect py.test-runner fail
bare_expect py.ci-runs-tests fail
bare_expect py.lockfile fail
bare_expect py.precommit-hook fail
# Vacuous, and correctly so: the defect it describes cannot exist in a
# repository with no setup.py. Asserted rather than omitted, because a rule
# passing on the worst fixture in the suite is exactly the shape somebody
# should have to justify.
bare_expect py.no-setup-py pass
# Gated: the file each reads is not there, and another rule reports each
# absence — py.pyproject for the first two, core's quality.dependabot for the
# third. One problem, one finding.
bare_expect py.ruff-format skip
bare_expect py.requires-python skip
bare_expect py.name-not-placeholder skip
bare_expect py.dependabot skip
# ...and the gate is the declared one rather than a shell guard, per
# baseline/SCHEMA.md.
assert_eq "the four gated rules declare their precondition in applies_when" \
  "pyproject.toml pyproject.toml pyproject.toml .github/dependabot.yml" \
  "$(for id in py.ruff-format py.requires-python py.name-not-placeholder py.dependabot; do
    printf '%s ' "$(id="$id" yq -r '.rules[] | select(.id == strenv(id)) | .applies_when.path_exists' "$MANIFEST")"
  done | sed 's/ $//')"

echo "Testing python stack — the documented false-red populations, constructed"

# references/python.md's severity section claims each required rule's
# false-red population has a fixture asserting today's verdict. It was true
# for two of four: nothing here built py.pyproject's population (a Bash or
# CloudFormation repository carrying one stray *.py, which py_repo cannot
# produce because it builds Python-only repos) or py.precommit-hook's (ruff
# in CI and no pre-commit config). Both are built here, and the claim is
# registered in tests/docs-claims.test.sh.

# A BASH repository with one helper script. detect_stacks reports BOTH stacks,
# which is the point: the python manifest loads on the strength of the *.py.
stray_py="$WORK/stray-py"
mkdir -p "$stray_py/scripts"
printf '#!/usr/bin/env bash\nset -euo pipefail\necho hi\n' >"$stray_py/scripts/deploy.sh"
printf 'print("a helper nobody packages")\n' >"$stray_py/scripts/gen.py"
assert_eq "a bash repo with one stray *.py is detected as both stacks" "bash,python" \
  "$(cached_audit "$stray_py" | jq -r '.stacks | sort | join(",")')"
# FOUR required rules fire on it, not one. That is the real blast radius of
# py.pyproject's documented false red, and stating "one ccg-apply clears it"
# without this number understates what lands in the repository.
assert_eq "...and four required python rules fire on it" \
  "py.precommit-hook py.pyproject py.ruff-config py.test-runner" \
  "$(cached_audit "$stray_py" |
    jq -r '[.results[] | select(.stack == "python" and .severity == "required"
            and .status == "fail") | .id] | sort | join(" ")')"

# A repository that runs ruff in CI and keeps no pre-commit config —
# py.precommit-hook's documented false red.
ruff_ci_only="$(py_repo ruff-ci-only '[tool.ruff]
line-length = 100')"
mkdir -p "$ruff_ci_only/.github/workflows"
printf 'name: CI\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: uv run ruff check .\n      - run: uv run ruff format --check .\n' \
  >"$ruff_ci_only/.github/workflows/ci.yml"
assert_eq "a repo that runs ruff only in CI fails py.precommit-hook (documented)" "fail required" \
  "$(cached_status "$ruff_ci_only" py.precommit-hook) $(id=py.precommit-hook yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$MANIFEST")"
assert_eq "...while py.ruff-config, which that repo does satisfy, passes" "pass" \
  "$(cached_status "$ruff_ci_only" py.ruff-config)"

# THE MONOREPO SHAPE, also documented and also unconstructed before now. Every
# check in this manifest is ROOT-relative, but detection walks the whole tree,
# so compliant Python under services/api/ loads the manifest and then fails
# almost all of it.
monorepo="$WORK/monorepo"
mkdir -p "$monorepo/services/api"
printf 'def main() -> None:\n    pass\n' >"$monorepo/services/api/app.py"
cp "$ASSETS/python/pyproject.toml" "$monorepo/services/api/pyproject.toml"
printf 'version = 1\n' >"$monorepo/services/api/uv.lock"
assert_eq "a monorepo with compliant python in a subdirectory is detected as python" "python" \
  "$(cached_audit "$monorepo" | jq -r '.stacks | join(",")')"
# ALL FOUR, not three. Every check in this manifest resolves its paths from
# the repository root, and nothing walks subdirectories looking for a nested
# project — so a perfectly compliant service under services/api/ scores zero
# on the stack it triggered. Measured rather than reasoned: a first draft of
# this assertion guessed py.test-runner would survive on its depth-2
# requirements scan, and it does not, because that scan looks for
# requirements*.txt and not for a nested pyproject.toml.
assert_eq "...and ALL FOUR required rules go red, because every check is root-only" \
  "py.precommit-hook py.pyproject py.ruff-config py.test-runner" \
  "$(cached_audit "$monorepo" |
    jq -r '[.results[] | select(.stack == "python" and .severity == "required"
            and .status == "fail") | .id] | sort | join(" ")')"
# ...and the nested project really is compliant, or the row above is measuring
# a broken fixture rather than the root-only limitation.
assert_eq "...on a nested project that would pass every one of them at the root" "pass pass pass" \
  "$(cached_status "$monorepo/services/api" py.pyproject) $(cached_status "$monorepo/services/api" py.ruff-config) $(cached_status "$monorepo/services/api" py.test-runner)"

echo "Testing python stack — the compliant fixture"

# py.name-not-placeholder is the one rule this fixture cannot pass, and that
# is the point of it rather than a gap in the fixture. py-compliant is a
# VERBATIM copy of the shipped assets (asserted at the end of this file), and
# the shipped pyproject.toml declares `name = "changeme"` — so a repository
# one ccg-apply old carries exactly one recommended finding, which is this
# one. Editing the fixture's name to make the loop uniform would break the
# verbatim guard and hide the finding a real scaffolded repo gets.
for id in "${PY_RULE_IDS[@]}"; do
  [ "$id" = "py.name-not-placeholder" ] && continue
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(cached_status "$DATA/py-compliant" "$id")"
done
assert_eq "py.name-not-placeholder is the one rule the verbatim-scaffold fixture fails" \
  "fail recommended" \
  "$(cached_status "$DATA/py-compliant" py.name-not-placeholder) $(id=py.name-not-placeholder yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$MANIFEST")"
# ...and it is the ONLY one, derived from the report rather than from the loop
# above, so a second rule the scaffold cannot satisfy cannot hide behind the
# `continue`.
assert_eq "...and no other python rule fails on it, at any severity" "py.name-not-placeholder" \
  "$(cached_audit "$DATA/py-compliant" |
    jq -r '[.results[] | select(.stack == "python" and .status == "fail") | .id] | sort | join(" ")')"
assert_eq "no required PYTHON rule fails on the compliant fixture" "" \
  "$(cached_audit "$DATA/py-compliant" |
    jq -r '[.results[] | select(.stack == "python" and .severity == "required"
            and .status == "fail") | .id] | join(", ")')"

echo "Testing python stack — severities follow decidability"

severity_of() {
  id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$MANIFEST"
}
assert_eq "the four decidable-and-non-negotiable rules are required" \
  "required required required required" \
  "$(severity_of py.pyproject) $(severity_of py.ruff-config) $(severity_of py.test-runner) $(severity_of py.precommit-hook)"
assert_eq "...and nothing else in the stack is" "9" \
  "$(yq -r '[.rules[] | select(.severity == "recommended")] | length' "$MANIFEST")"
# py.name-not-placeholder is recommended for a STRUCTURAL reason, not a
# judgement about how bad the placeholder is: its only possible remedy is
# manual, and a required rule with a manual remedy is one no ccg-apply can
# clear. Asserted alongside core's two placeholder rules, which are
# recommended on the same argument.
assert_eq "the three placeholder rules agree on severity and on having no unattended remedy" \
  "recommended recommended recommended manual" \
  "$(id=docs.readme-not-placeholder yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/core.yaml") $(id=agent.claude-md-not-placeholder yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/core.yaml") $(severity_of py.name-not-placeholder) $(id=py.name-not-placeholder yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$MANIFEST")"
# THE DEMOTION. The brief for this task asked for py.ci-runs-tests at
# `required`; it ships `recommended` because it decides by matching a command
# line, and Python has more spellings of "run the tests" than any other stack
# here. Asserted by name alongside the two precedents, so a later edit
# promoting it has to argue with this line and with them.
assert_eq "py.ci-runs-tests is recommended, which is a demotion from the brief" "recommended" \
  "$(severity_of py.ci-runs-tests)"
assert_eq "...and both precedents for it still read the same way" \
  "recommended recommended required" \
  "$(id=ts.ci-runs-tests yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/stacks/typescript.yaml") $(id=quality.ci-runs-precommit yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/core.yaml") $(id=quality.ci-workflow yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/core.yaml")"
# py.precommit-hook is required because the other two stacks' equivalents are,
# and for the same reason: exact identifiers rather than free text.
assert_eq "py.precommit-hook matches the severity of the other two stacks' hook rules" \
  "required required" \
  "$(id=bash.precommit-hook yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/stacks/bash.yaml") $(id=cfn.precommit-hook yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/stacks/cloudformation.yaml")"

echo "Testing python stack — the shared pyproject reader, and the unreadable file"

# THE READER IS DUPLICATED VERBATIM across five command checks, because a
# manifest has no way to share a function. `${cmd%%<marker>*}` yields the
# WHOLE cmd when the marker is absent, so deleting the marker from one rule
# makes the prefixes differ rather than both collapse to nothing.
reader_of() {
  local cmd
  cmd="$(id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' "$MANIFEST")"
  printf '%s' "${cmd%%# --- end of the shared pyproject reader*}"
}
readonly READER_RULES=(py.ruff-config py.ruff-format py.mypy-config py.mypy-strict py.test-runner)
assert_eq "the five copies of the pyproject reader are identical" "1" \
  "$(for id in "${READER_RULES[@]}"; do reader_of "$id" | md5sum; done | sort -u | grep -c .)"
assert_eq "...and there are exactly five rules carrying it" "5" \
  "$(yq -r '[.rules[] | select((.check.cmd // "") | test("end of the shared pyproject reader"))] | length' "$MANIFEST")"
# ...and there is a reader there to compare. Two empty strings are identical.
assert_eq "...and the shared prefix is a real reader, not an empty string" "yes" \
  "$([ "$(reader_of py.ruff-config | wc -c)" -gt 200 ] && echo yes || echo no)"

# THE HONEST DIAGNOSTIC FOR AN UNREADABLE TARGET — the thing `file_matches`
# structurally cannot produce. A pyproject.toml that does not parse reports a
# fail that says so through the command path, and `<query error>` through the
# query path. Both are measured, because the first is only interesting beside
# the second.
broken="$(py_repo broken '[project')"
assert_eq "an unreadable pyproject.toml fails the command rules" "fail fail fail" \
  "$(cached_status "$broken" py.ruff-config) $(cached_status "$broken" py.mypy-config) $(cached_status "$broken" py.test-runner)"
assert_contains "...naming the file and the reason, rather than a bare exit status" \
  "$(cached_detail "$broken" py.ruff-config)" "cannot be read as TOML"
assert_contains "...while the one query rule can only say <query error>" \
  "$(cached_detail "$broken" py.requires-python)" "<query error>"
# The reader must not turn a MISSING pyproject.toml into that error: ruff,
# mypy and pytest can all be configured elsewhere, so the rules have to keep
# looking. This is the branch that would break if `doc` stopped defaulting
# to `{}`.
ruff_toml_only="$(py_repo ruff-toml-only)"
printf 'line-length = 100\n' >"$ruff_toml_only/ruff.toml"
assert_eq "a repo with no pyproject.toml still reaches the other config locations" "pass" \
  "$(cached_status "$ruff_toml_only" py.ruff-config)"
assert_contains "...and the unreadable-file diagnostic is not emitted for a missing file" \
  "$(cached_detail "$ruff_toml_only" py.mypy-config)" "mypy is not configured"

echo "Testing python stack — py.ruff-config knows three locations"

# One repo per filename, and the names must not collide. `${f#.}` was the
# first spelling and it made `ruff.toml` and `.ruff.toml` the SAME directory —
# so the dotfile case passed because the un-dotted file was still sitting
# there, which is the defect shape this whole suite exists to catch. Measured:
# deleting `.ruff.toml` from the rule caught nothing until this was fixed.
ruff_names=("ruff.toml:plain" ".ruff.toml:dotted")
for pair in "${ruff_names[@]}"; do
  f="${pair%%:*}"
  d="$(py_repo "ruffcfg-${pair#*:}")"
  printf 'line-length = 100\n' >"$d/$f"
  assert_eq "py.ruff-config accepts $f" "pass" "$(cached_status "$d" py.ruff-config)"
  # ...and the fixture really does carry only that one file, or the assertion
  # above is measuring the other spelling.
  assert_eq "...in a fixture holding $f and no other ruff config" "$f" \
    "$(cd "$d" && for c in ruff.toml .ruff.toml; do
      [ -f "$c" ] && printf '%s ' "$c"
    done | sed 's/ $//')"
done
ruff_table="$(py_repo ruffcfg-table '[tool.ruff]
line-length = 100')"
ruff_none="$(py_repo ruffcfg-none '[project]
name = "x"

[tool.mypy]
strict = true')"
assert_eq "py.ruff-config accepts a [tool.ruff] table in pyproject.toml" "pass" \
  "$(cached_status "$ruff_table" py.ruff-config)"
assert_eq "...and fails a pyproject.toml with other tool tables but no ruff one" "fail" \
  "$(cached_status "$ruff_none" py.ruff-config)"
assert_contains "...naming all three locations it looked in" \
  "$(cached_detail "$ruff_none" py.ruff-config)" "no ruff.toml and no .ruff.toml"
# THE DOCUMENTED FALSE RED, measured rather than described: a repository that
# lints with flake8 and formats with Black is reported red at `required`
# severity. Asserting today's verdict is what makes narrowing it later a
# visible change.
flake8_repo="$(py_repo flake8 '[tool.black]
line-length = 88')"
printf '[flake8]\nmax-line-length = 88\n' >"$flake8_repo/setup.cfg"
assert_eq "a flake8-and-black repository fails py.ruff-config (documented)" "fail required" \
  "$(cached_status "$flake8_repo" py.ruff-config) $(severity_of py.ruff-config)"

echo "Testing python stack — py.ruff-format finds a second formatter in either place"

rf_clean="$(py_repo rf-clean '[project]
name = "x"

[dependency-groups]
dev = ["pytest>=8", "ruff>=0.6"]')"
rf_table="$(py_repo rf-table '[tool.black]
line-length = 88')"
rf_dep="$(py_repo rf-dep '[dependency-groups]
dev = ["black>=24"]')"
rf_extra="$(py_repo rf-extra '[project.optional-dependencies]
dev = ["yapf"]')"
rf_uv="$(py_repo rf-uv '[tool.uv]
dev-dependencies = ["autopep8>=2"]')"
rf_poetry="$(py_repo rf-poetry '[tool.poetry.group.dev.dependencies]
black = "^24.0"')"
rf_runtime="$(py_repo rf-runtime '[project]
dependencies = ["black"]')"
rf_pdm="$(py_repo rf-pdm '[tool.pdm.dev-dependencies]
lint = ["black>=24"]')"
rf_poetry_legacy="$(py_repo rf-poetrylegacy '[tool.poetry.dev-dependencies]
black = "^24.0"')"
rf_poetry_runtime="$(py_repo rf-poetryruntime '[tool.poetry.dependencies]
black = "^24.0"')"
rf_hatch="$(py_repo rf-hatch '[tool.hatch.envs.lint]
dependencies = ["black>=24"]')"
assert_eq "py.ruff-format passes a repository with one formatter" "pass" \
  "$(cached_status "$rf_clean" py.ruff-format)"
# THE HALF THAT MATTERS: Black needs no configuration, so the commonest way to
# have two formatters is the package in a dev group and no [tool.black] table
# anywhere. A rule that only read tables would have passed all of these.
#
# ONE FIXTURE PER jq LEG, not one per "spelling" loosely counted. An earlier
# version had four fixtures against nine legs, and deleting
# `((.project?.dependencies? // []) | strs),` from the scan was caught by
# nothing — an aggregate verdict cannot say which leg produced it.
assert_eq "...and fails on a rival declared in any of the nine dependency legs" \
  "fail fail fail fail fail fail fail fail" \
  "$(cached_status "$rf_dep" py.ruff-format) $(cached_status "$rf_extra" py.ruff-format) $(cached_status "$rf_runtime" py.ruff-format) $(cached_status "$rf_uv" py.ruff-format) $(cached_status "$rf_pdm" py.ruff-format) $(cached_status "$rf_poetry" py.ruff-format) $(cached_status "$rf_poetry_legacy" py.ruff-format) $(cached_status "$rf_poetry_runtime" py.ruff-format)"
assert_eq "...including a Hatch environment's dependency list" "fail" \
  "$(cached_status "$rf_hatch" py.ruff-format)"

# THE SAME FILE SET py.test-runner WALKS. Reading only pyproject.toml made
# this rule green on the population its own rationale calls commonest: `black`
# in a requirements-dev.txt with no [tool.black] table anywhere.
rf_reqs="$(py_repo rf-reqs '[tool.ruff]
line-length = 100')"
printf 'black>=24\ncoverage\n' >"$rf_reqs/requirements-dev.txt"
rf_setupcfg="$(py_repo rf-setupcfg '[tool.ruff]
line-length = 100')"
printf '[options.extras_require]\nlint =\n    black\n' >"$rf_setupcfg/setup.cfg"
rf_tox="$(py_repo rf-tox '[tool.ruff]
line-length = 100')"
printf '[testenv:lint]\ndeps =\n    black\ncommands = black --check .\n' >"$rf_tox/tox.ini"
rf_pipfile="$(py_repo rf-pipfile '[tool.ruff]
line-length = 100')"
printf '[dev-packages]\nblack = "*"\n' >"$rf_pipfile/Pipfile"
assert_eq "...and on a rival in requirements-dev.txt, setup.cfg, tox.ini or a Pipfile" \
  "fail fail fail fail" \
  "$(cached_status "$rf_reqs" py.ruff-format) $(cached_status "$rf_setupcfg" py.ruff-format) $(cached_status "$rf_tox" py.ruff-format) $(cached_status "$rf_pipfile" py.ruff-format)"
assert_contains "...naming the file it found the rival in" \
  "$(cached_detail "$rf_reqs" py.ruff-format)" 'in requirements-dev.txt'
# Poetry's dependencies are mapping KEYS rather than strings, which a scan
# written over string values misses entirely. Named separately because it is
# the leg most likely to be dropped by a later simplification.
assert_contains "...naming the Poetry key it found, which is not a string value" \
  "$(cached_detail "$rf_poetry" py.ruff-format)" 'the dependency "black"'
assert_eq "...and on a [tool.black] table with no dependency entry" "fail" \
  "$(cached_status "$rf_table" py.ruff-format)"
assert_contains "...naming the table rather than a dependency" \
  "$(cached_detail "$rf_table" py.ruff-format)" "[tool.black]"
# The boundary, from the other side: a package whose name merely STARTS with a
# rival's is not that rival. Without this, the rival pattern could be
# loosened to a bare substring and nothing would notice.
rf_nearmiss="$(py_repo rf-nearmiss '[dependency-groups]
dev = ["blackjack-lib", "yapf-extras"]')"
assert_eq "py.ruff-format is not tripped by a package whose name merely starts with a rival's" "pass" \
  "$(cached_status "$rf_nearmiss" py.ruff-format)"

echo "Testing python stack — py.mypy-config and py.mypy-strict read four locations"

mc_ini="$(py_repo mc-ini)"
printf '[mypy]\nstrict = True\n' >"$mc_ini/mypy.ini"
mc_dotini="$(py_repo mc-dotini)"
printf '[mypy]\nignore_missing_imports = True\n' >"$mc_dotini/.mypy.ini"
mc_setupcfg="$(py_repo mc-setupcfg)"
printf '[metadata]\nname = x\n\n[mypy]\nstrict = True\n' >"$mc_setupcfg/setup.cfg"
mc_table="$(py_repo mc-table '[tool.mypy]
strict = true')"
mc_none="$(py_repo mc-none '[tool.ruff]
line-length = 100')"
assert_eq "py.mypy-config accepts all four locations" "pass pass pass pass" \
  "$(cached_status "$mc_ini" py.mypy-config) $(cached_status "$mc_dotini" py.mypy-config) $(cached_status "$mc_setupcfg" py.mypy-config) $(cached_status "$mc_table" py.mypy-config)"
assert_eq "...and fails when none of them is there" "fail" \
  "$(cached_status "$mc_none" py.mypy-config)"
# A setup.cfg with no [mypy] section must not satisfy the rule merely by
# existing — the grep is for the section header, not the filename.
mc_cfg_nomypy="$(py_repo mc-cfgnomypy)"
printf '[metadata]\nname = x\n\n[flake8]\nmax-line-length = 88\n' >"$mc_cfg_nomypy/setup.cfg"
assert_eq "...and a setup.cfg without a [mypy] section does not count" "fail" \
  "$(cached_status "$mc_cfg_nomypy" py.mypy-config)"
# `[mypy]` EXACTLY, and this is a false pass that was fixed rather than a
# widening that was declined: mypy treats `[mypy]` as the required global
# section and refuses a setup.cfg holding only per-module sections with "No
# [mypy] section in config file". Accepting `[mypy-foo.*]` alone would report
# a repository as type-checked when mypy will not read its config at all —
# and narrowing the pattern was caught by nothing until this fixture existed.
mc_cfg_permodule="$(py_repo mc-cfgpermodule)"
printf '[metadata]\nname = x\n\n[mypy-foo.*]\nignore_missing_imports = True\n' \
  >"$mc_cfg_permodule/setup.cfg"
assert_eq "...and a setup.cfg with only a per-module [mypy-foo.*] section does not either" "fail" \
  "$(cached_status "$mc_cfg_permodule" py.mypy-config)"

# py.mypy-strict reads the VALUE, in each of the places py.mypy-config looks
# for the file.
assert_eq "py.mypy-strict accepts strict in pyproject.toml, mypy.ini and setup.cfg" \
  "pass pass pass" \
  "$(cached_status "$mc_table" py.mypy-strict) $(cached_status "$mc_ini" py.mypy-strict) $(cached_status "$mc_setupcfg" py.mypy-strict)"
# ini booleans have four spellings and configparser reads all of them, so a
# rule that only knew `True` would report a strict repository red.
for v in true yes on 1; do
  d="$(py_repo "ms-$v")"
  printf '[mypy]\nstrict = %s\n' "$v" >"$d/mypy.ini"
  assert_eq "py.mypy-strict accepts the ini spelling strict = $v" "pass" \
    "$(cached_status "$d" py.mypy-strict)"
done
ms_false="$(py_repo ms-false '[tool.mypy]
strict = false')"
ms_absent="$(py_repo ms-absent '[tool.mypy]
ignore_missing_imports = true')"
assert_eq "py.mypy-strict fails an explicit false and an absent key" "fail fail" \
  "$(cached_status "$ms_false" py.mypy-strict) $(cached_status "$ms_absent" py.mypy-strict)"
# Two different findings, not one status twice. jq's `//` discards `false` as
# readily as `null`, so a reader written `.strict // null` would report an
# explicitly disabled option as "not set" — the right verdict for the wrong
# reason, and the same trap SCHEMA.md records for an unquoted `expect: false`.
# This is the assertion that would go red if the reader stopped using `has`.
assert_contains "...and tells an explicit false from an absent key" \
  "$(cached_detail "$ms_false" py.mypy-strict)" "sets [tool.mypy] strict to false"
assert_contains "...with a different finding for the absent one" \
  "$(cached_detail "$ms_absent" py.mypy-strict)" "strict mode is not enabled"
# The two rules overlap deliberately on the repository that configures no
# mypy at all, because both statements are true of it.
assert_eq "both mypy rules fail a repository that configures no mypy" "fail fail" \
  "$(cached_status "$mc_none" py.mypy-config) $(cached_status "$mc_none" py.mypy-strict)"
# ...and they read different things, or the compliant fixture would never
# notice one of them being wired to the other's answer.
assert_eq "py.mypy-config and py.mypy-strict reach different verdicts on a configured, non-strict repo" \
  "pass fail" \
  "$(cached_status "$ms_absent" py.mypy-config) $(cached_status "$ms_absent" py.mypy-strict)"
# THE DOCUMENTED FALSE RED: strict enabled on a CI command line rather than in
# a config file is strict, and reads as red.
ms_cli="$(py_repo ms-cli '[tool.mypy]
python_version = "3.11"')"
mkdir -p "$ms_cli/.github/workflows"
printf 'name: CI\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: mypy --strict .\n' \
  >"$ms_cli/.github/workflows/ci.yml"
assert_eq "mypy --strict on a command line is not recognised (documented)" "fail" \
  "$(cached_status "$ms_cli" py.mypy-strict)"

echo "Testing python stack — py.test-runner accepts every dependency spelling"

tr_pep735="$(py_repo tr-pep735 '[dependency-groups]
dev = ["pytest>=8.0"]')"
tr_extras="$(py_repo tr-extras '[project.optional-dependencies]
test = ["pytest"]')"
tr_uv="$(py_repo tr-uv '[tool.uv]
dev-dependencies = ["pytest>=8"]')"
tr_pdm="$(py_repo tr-pdm '[tool.pdm.dev-dependencies]
test = ["pytest>=8"]')"
tr_poetry="$(py_repo tr-poetry '[tool.poetry.group.dev.dependencies]
pytest = "^8.0"')"
tr_poetry_legacy="$(py_repo tr-poetrylegacy '[tool.poetry.dev-dependencies]
pytest = "^8.0"')"
tr_runtime="$(py_repo tr-runtime '[project]
dependencies = ["pytest>=8"]')"
for pair in "PEP 735 dependency-groups:$tr_pep735" "PEP 621 extras:$tr_extras" \
  "tool.uv:$tr_uv" "tool.pdm:$tr_pdm" "Poetry groups:$tr_poetry" \
  "legacy Poetry:$tr_poetry_legacy" "a runtime dependency:$tr_runtime"; do
  assert_eq "py.test-runner accepts pytest declared via ${pair%%:*}" "pass" \
    "$(cached_status "${pair#*:}" py.test-runner)"
done
# The two file-based locations, which are what keep a tox or requirements
# based repository off a required rule's red list.
tr_reqs="$(py_repo tr-reqs)"
printf 'pytest>=8.0\ncoverage\n' >"$tr_reqs/requirements-dev.txt"
tr_reqdir="$(py_repo tr-reqdir)"
mkdir -p "$tr_reqdir/requirements"
printf 'pytest\n' >"$tr_reqdir/requirements/dev.txt"
tr_tox="$(py_repo tr-tox)"
printf '[testenv]\ndeps =\n    pytest\ncommands = pytest\n' >"$tr_tox/tox.ini"
assert_eq "py.test-runner accepts a requirements file, a requirements dir and a tox.ini" \
  "pass pass pass" \
  "$(cached_status "$tr_reqs" py.test-runner) $(cached_status "$tr_reqdir" py.test-runner) $(cached_status "$tr_tox" py.test-runner)"

# THE THREE FORMATS THAT FALSIFIED THE `required` JUSTIFICATION. All three are
# machine-readable manifests, and references/python.md rested `required` on
# the residual being only places that are NOT — so each one was either a
# false red or a false justification. Scanned rather than argued away, which
# also removes a self-contradiction: py.lockfile already accepts Pipfile.lock
# and py.ci-runs-tests already accepts `hatch run`.
tr_pipfile="$(py_repo tr-pipfile)"
printf '[[source]]\nurl = "https://pypi.org/simple"\n\n[packages]\nhttpx = "*"\n\n[dev-packages]\npytest = ">=8"\n' \
  >"$tr_pipfile/Pipfile"
tr_setupcfg="$(py_repo tr-setupcfg)"
printf '[metadata]\nname = x\n\n[options.extras_require]\ntest =\n    pytest>=8\n' \
  >"$tr_setupcfg/setup.cfg"
tr_hatch="$(py_repo tr-hatch '[tool.hatch.envs.default]
dependencies = ["pytest>=8"]')"
tr_hatch_extra="$(py_repo tr-hatchextra '[tool.hatch.envs.test]
extra-dependencies = ["pytest"]')"
assert_eq "py.test-runner accepts a Pipfile, a setup.cfg extras_require and a Hatch env" \
  "pass pass pass pass" \
  "$(cached_status "$tr_pipfile" py.test-runner) $(cached_status "$tr_setupcfg" py.test-runner) $(cached_status "$tr_hatch" py.test-runner) $(cached_status "$tr_hatch_extra" py.test-runner)"
# A Pipfile has NO EXTENSION, so yq's format auto-detection picks YAML and the
# parse fails without `-p toml`. Measured directly, because a silently
# unparsed Pipfile would make the fixture above pass only if some other leg
# happened to match — and here none would.
assert_eq "a Pipfile needs -p toml, and the rule passes it" "1 0" \
  "$(
    yq -o=json '.' "$tr_pipfile/Pipfile" >/dev/null 2>&1
    echo $?
  ) $(
    yq -p toml -o=json '.' "$tr_pipfile/Pipfile" >/dev/null 2>&1
    echo $?
  )"
# ...and the exact-name boundary holds in the new locations too, or the
# widening bought a false pass.
tr_pipfile_plugin="$(py_repo tr-pipfileplugin)"
printf '[dev-packages]\npytest-cov = "*"\n' >"$tr_pipfile_plugin/Pipfile"
tr_hatch_plugin="$(py_repo tr-hatchplugin '[tool.hatch.envs.default]
dependencies = ["pytest-cov"]')"
assert_eq "...and a plugin alone still fails in a Pipfile and a Hatch env" "fail fail" \
  "$(cached_status "$tr_pipfile_plugin" py.test-runner) $(cached_status "$tr_hatch_plugin" py.test-runner)"
# THE NAME BOUNDARY. A pytest plugin is not pytest, and a boundary loosened to
# a prefix match would accept it. Both directions, because the pass alone
# could come from the fixture being wrong.
tr_plugin="$(py_repo tr-plugin '[dependency-groups]
dev = ["pytest-cov>=5", "pytest_asyncio"]')"
assert_eq "py.test-runner is not satisfied by a pytest plugin alone" "fail" \
  "$(cached_status "$tr_plugin" py.test-runner)"
tr_extras_spec="$(py_repo tr-extraspec '[dependency-groups]
dev = ["pytest[testing] >=8.0,<9"]')"
assert_eq "...but is satisfied by pytest with extras and a version range" "pass" \
  "$(cached_status "$tr_extras_spec" py.test-runner)"
tr_none="$(py_repo tr-none '[dependency-groups]
dev = ["ruff>=0.6", "mypy"]')"
assert_eq "...and fails a dev group that declares other tools but not pytest" "fail" \
  "$(cached_status "$tr_none" py.test-runner)"
assert_contains "...naming the places it looked" \
  "$(cached_detail "$tr_none" py.test-runner)" "dependency groups, extras, uv, PDM, Hatch or Poetry tables"
# THE DOCUMENTED FALSE REDS, in the shapes the reference page lists.
tr_nox="$(py_repo tr-nox)"
printf 'import nox\n\n\n@nox.session\ndef tests(session):\n    session.install("pytest")\n    session.run("pytest")\n' \
  >"$tr_nox/noxfile.py"
assert_eq "a noxfile that installs pytest is not recognised (documented)" "fail" \
  "$(cached_status "$tr_nox" py.test-runner)"

echo "Testing python stack — py.ci-runs-tests, and the controls for each widening"

# ci_repo <name> <trigger block> <step lines...>: a python repo whose single
# workflow carries exactly that trigger block and those step lines.
ci_repo() {
  local dir triggers="$2"
  dir="$(py_repo "ci-$1")"
  mkdir -p "$dir/.github/workflows"
  shift 2
  {
    printf 'name: CI\n%s\n' "$triggers"
    printf 'permissions:\n  contents: read\njobs:\n  test:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n'
    printf '      %s\n' "$@"
  } >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}
readonly BOTH_TRIGGERS='on:
  push:
  pull_request:'

ci_pytest="$(ci_repo pytest "$BOTH_TRIGGERS" '- run: pytest -q')"
ci_module="$(ci_repo module "$BOTH_TRIGGERS" '- run: python -m pytest')"
ci_py3="$(ci_repo py3 "$BOTH_TRIGGERS" '- run: python3 -m pytest --cov')"
ci_pydot="$(ci_repo pydot "$BOTH_TRIGGERS" '- run: py.test')"
ci_tox="$(ci_repo tox "$BOTH_TRIGGERS" '- run: tox -e py311')"
ci_nox="$(ci_repo nox "$BOTH_TRIGGERS" '- run: nox -s tests')"
ci_uv="$(ci_repo uv "$BOTH_TRIGGERS" '- run: uv run pytest')"
ci_uvopt="$(ci_repo uvopt "$BOTH_TRIGGERS" '- run: uv run --frozen pytest')"
ci_uvmod="$(ci_repo uvmod "$BOTH_TRIGGERS" '- run: uv run python -m pytest')"
ci_poetry="$(ci_repo poetry "$BOTH_TRIGGERS" '- run: poetry run pytest')"
ci_pdm="$(ci_repo pdm "$BOTH_TRIGGERS" '- run: pdm run pytest')"
ci_hatch="$(ci_repo hatch "$BOTH_TRIGGERS" '- run: hatch run pytest')"
ci_chain="$(ci_repo chain "$BOTH_TRIGGERS" '- run: uv sync --dev && uv run pytest')"
for pair in "bare pytest:$ci_pytest" "python -m:$ci_module" "python3 -m:$ci_py3" \
  "py.test:$ci_pydot" "tox:$ci_tox" "nox:$ci_nox" "uv run:$ci_uv" \
  "uv run with an option:$ci_uvopt" "uv run python -m:$ci_uvmod" \
  "poetry run:$ci_poetry" "pdm run:$ci_pdm" "hatch run:$ci_hatch" \
  "a && chain:$ci_chain"; do
  assert_eq "py.ci-runs-tests accepts the ${pair%%:*} spelling" "pass" \
    "$(cached_status "${pair#*:}" py.ci-runs-tests)"
done

# THE NEGATIVE CONTROLS, one per widening the matcher makes. Each contains the
# words the widening would newly admit; a control that fails for some other
# reason cannot catch a loosening. A BLOCK SCALAR for the echo and comment
# cases: `- run: echo "TODO: …"` is a plain scalar containing `: `, which is
# invalid YAML, so yq would error, the file would be skipped, and the control
# would report a fail from the TRIGGER step instead of from the anchor.
ci_mention="$(ci_repo mention "$BOTH_TRIGGERS" '- run: |' \
  '    echo "TODO: wire up pytest one day"')"
ci_comment="$(ci_repo comment "$BOTH_TRIGGERS" '- run: |' \
  '    # pytest goes here eventually' '    true')"
ci_iffalse="$(ci_repo iffalse "$BOTH_TRIGGERS" '- if: false' '  run: pytest')"
ci_pushonly="$(ci_repo pushonly 'on:
  push:' '- run: pytest')"
ci_pytestcov="$(ci_repo pytestcov "$BOTH_TRIGGERS" '- run: pytest-cov --version')"
ci_echoword="$(ci_repo echoword "$BOTH_TRIGGERS" '- run: uv run echo pytest')"
# Every control must be a workflow GitHub would actually accept, or it tests
# the YAML parser instead of the rule.
for ci_fixture in "$ci_pytest" "$ci_uvopt" "$ci_chain" "$ci_mention" "$ci_comment" \
  "$ci_iffalse" "$ci_pushonly" "$ci_pytestcov" "$ci_echoword"; do
  assert_eq "the $(basename "$ci_fixture") control is valid YAML" "ok" \
    "$(yq -o=json '.' "$ci_fixture/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"
done
assert_eq "py.ci-runs-tests rejects a mention inside an echo" "fail" \
  "$(cached_status "$ci_mention" py.ci-runs-tests)"
assert_eq "py.ci-runs-tests rejects a mention in a comment inside a run block" "fail" \
  "$(cached_status "$ci_comment" py.ci-runs-tests)"
assert_eq "py.ci-runs-tests rejects a step disabled with if: false" "fail" \
  "$(cached_status "$ci_iffalse" py.ci-runs-tests)"
assert_eq "py.ci-runs-tests rejects a workflow triggered by push only" "fail" \
  "$(cached_status "$ci_pushonly" py.ci-runs-tests)"
# The word boundary after `pytest`, from the other side: a command whose name
# merely starts with pytest is not pytest.
assert_eq "py.ci-runs-tests rejects a command whose name merely starts with pytest" "fail" \
  "$(cached_status "$ci_pytestcov" py.ci-runs-tests)"
# THE OPTION SLOT accepts options and nothing else. A slot loose enough to
# swallow `--python 3.12` is a slot loose enough to swallow this, so the
# false red and the false pass are the same edit and this is the control for
# both directions.
assert_eq "py.ci-runs-tests rejects a runner whose target is not the test command" "fail" \
  "$(cached_status "$ci_echoword" py.ci-runs-tests)"

# THE FALSE-FAIL POPULATION, measured rather than described. Every shape below
# genuinely runs this repository's tests and is reported red, which is why the
# rule is `recommended` and not `required`. Asserting today's verdict is what
# makes narrowing the population later a visible change rather than a silent
# one.
ci_reusable="$(py_repo ci-reusable)"
mkdir -p "$ci_reusable/.github/workflows"
printf 'name: CI\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  call:\n    uses: ./.github/workflows/reusable.yml\n' \
  >"$ci_reusable/.github/workflows/ci.yml"
printf 'name: R\non:\n  workflow_call:\npermissions:\n  contents: read\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: pytest\n' \
  >"$ci_reusable/.github/workflows/reusable.yml"
ci_make="$(ci_repo make "$BOTH_TRIGGERS" '- run: make test')"
ci_uvpython="$(ci_repo uvpython "$BOTH_TRIGGERS" '- run: uv run --python 3.12 pytest')"
ci_hatchscript="$(ci_repo hatchscript "$BOTH_TRIGGERS" '- run: hatch run test:run')"
ci_envprefix="$(ci_repo envprefix "$BOTH_TRIGGERS" '- run: CI=1 pytest')"
ci_composite="$(ci_repo composite "$BOTH_TRIGGERS" '- uses: ./.github/actions/test')"
for pair in "reusable-caller:$ci_reusable" "make:$ci_make" \
  "uv run with an option VALUE:$ci_uvpython" "hatch script:$ci_hatchscript" \
  "env-prefix:$ci_envprefix" "composite action:$ci_composite"; do
  assert_eq "py.ci-runs-tests does not recognise the ${pair%%:*} spelling (documented)" "fail" \
    "$(cached_status "${pair#*:}" py.ci-runs-tests)"
done

# ...and the one documented FALSE PASS, in the other direction: a `run:`
# heredoc body is data, not commands, but every line of it looks like command
# position to a line-oriented matcher. bash.ci-job, cfn.ci-job and
# ts.ci-runs-tests have the same hole; asserting it here keeps it a known
# residual rather than a discovery.
ci_heredoc="$(ci_repo heredoc "$BOTH_TRIGGERS" '- run: |' \
  "    cat <<'EOF' >notes.txt" '    pytest' '    EOF')"
assert_eq "a heredoc body counts as command position, and passes (documented)" "pass" \
  "$(cached_status "$ci_heredoc" py.ci-runs-tests)"
assert_eq "...and the heredoc control is valid YAML" "ok" \
  "$(yq -o=json '.' "$ci_heredoc/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"

ci_split="$(py_repo ci-split)"
mkdir -p "$ci_split/.github/workflows"
printf 'name: T\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' \
  >"$ci_split/.github/workflows/triggers.yml"
printf 'name: L\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  b:\n    runs-on: ubuntu-latest\n    steps:\n      - run: pytest\n' \
  >"$ci_split/.github/workflows/test.yml"
assert_eq "py.ci-runs-tests rejects triggers and invocation in different files" "fail" \
  "$(cached_status "$ci_split" py.ci-runs-tests)"

# The finding must name the files it looked at, not report a bare exit status.
assert_contains "py.ci-runs-tests' detail names the workflows it scanned" \
  "$(cached_detail "$ci_mention" py.ci-runs-tests)" "ci.yml"
assert_contains "py.ci-runs-tests' detail on a repo with no workflows says so" \
  "$(cached_detail "$DATA/py-bare" py.ci-runs-tests)" "No workflow file under .github/workflows/"
assert_contains "...and on a repo whose workflows have the wrong triggers, says that instead" \
  "$(cached_detail "$ci_pushonly" py.ci-runs-tests)" "triggered by both push and pull_request"

echo "Testing python stack — py.lockfile is about a lockfile, not about uv"

for f in uv.lock poetry.lock pdm.lock Pipfile.lock requirements.lock; do
  d="$(py_repo "lock-${f%%.*}")"
  printf 'version = 1\n' >"$d/$f"
  assert_eq "py.lockfile accepts $f" "pass" "$(cached_status "$d" py.lockfile)"
done
# THE JUDGEMENT THIS RULE ENCODES, asserted so it cannot be quietly narrowed
# back to uv: the rule is about a committed lockfile, and a Poetry repository
# satisfies it in full.
assert_eq "...so a Poetry repository is not reddened for not using uv" "pass recommended" \
  "$(cached_status "$WORK/lock-poetry" py.lockfile) $(severity_of py.lockfile)"
lock_none="$(py_repo lock-none)"
assert_eq "py.lockfile fails a repository with none of the five" "fail" \
  "$(cached_status "$lock_none" py.lockfile)"
assert_contains "...naming all five" \
  "$(cached_detail "$lock_none" py.lockfile)" "uv.lock, poetry.lock, pdm.lock, Pipfile.lock or requirements.lock"

# "COMMITTED" IS TRACKED, and the test is `git ls-files --error-unmatch`
# rather than `git check-ignore`. An earlier version asked only whether the
# file was ignored, which passed a lockfile that was present, not ignored, and
# simply never added — the commonest way a lockfile is not committed, and
# exactly what a fresh `uv lock` leaves behind. THREE states, because the
# check-ignore-only version got two of them right and that was enough to look
# correct.
lock_git_repo() { # <name> <gitignore body> <add?> → dir
  local dir
  dir="$(py_repo "lock-$1")"
  git -C "$dir" init -q
  git -C "$dir" config user.email t@example.invalid
  git -C "$dir" config user.name t
  printf 'version = 1\n' >"$dir/uv.lock"
  printf '%s\n' "$2" >"$dir/.gitignore"
  if [ "$3" = add ]; then
    git -C "$dir" add -f uv.lock >/dev/null 2>&1
  fi
  printf '%s' "$dir"
}
lock_ignored="$(lock_git_repo ignored '*.lock' noadd)"
lock_never_added="$(lock_git_repo neveradded '__pycache__/' noadd)"
lock_tracked="$(lock_git_repo tracked '__pycache__/' add)"
assert_eq "py.lockfile passes only the lockfile git actually tracks" "fail fail pass" \
  "$(cached_status "$lock_ignored" py.lockfile) $(cached_status "$lock_never_added" py.lockfile) $(cached_status "$lock_tracked" py.lockfile)"
# The two failures have different causes and different fixes, so the details
# have to differ — `git add` versus editing .gitignore.
assert_contains "...saying which, for a gitignored one" \
  "$(cached_detail "$lock_ignored" py.lockfile)" "ignored by .gitignore"
assert_contains "...and for one that was simply never added" \
  "$(cached_detail "$lock_never_added" py.lockfile)" "present but never git-added"
assert_contains "...both distinguished from the file being absent" \
  "$(cached_detail "$lock_ignored" py.lockfile)" "git is not tracking it"
# A repository with no .git at all cannot be asked, and presence is the only
# honest answer available there. This is also what keeps the five
# name-acceptance fixtures above meaningful — none of them is a git repo.
assert_eq "...and a non-git directory treats presence as enough" "pass" \
  "$(cached_status "$WORK/lock-uv" py.lockfile)"

echo "Testing python stack — py.requires-python"

rp_set="$(py_repo rp-set '[project]
name = "x"
requires-python = ">=3.11"')"
rp_absent="$(py_repo rp-absent '[project]
name = "x"')"
rp_empty="$(py_repo rp-empty '[project]
name = "x"
requires-python = ""')"
rp_noproject="$(py_repo rp-noproject '[tool.ruff]
line-length = 100')"
assert_eq "py.requires-python passes when the field is set" "pass" \
  "$(cached_status "$rp_set" py.requires-python)"
assert_eq "...and fails when it is absent, empty, or there is no [project] table" \
  "fail fail fail" \
  "$(cached_status "$rp_absent" py.requires-python) $(cached_status "$rp_empty" py.requires-python) $(cached_status "$rp_noproject" py.requires-python)"

echo "Testing python stack — py.name-not-placeholder"

# The third placeholder-bearing asset this baseline ships, and the last to get
# a rule. Every row of the verdict table in references/python.md, plus the one
# that makes the rule legal at all: `!=` over one TOML field reduces to a
# BOOLEAN, so yq's TOML encoder has nothing to refuse. A query returning the
# name itself would fail closed on a correct file.
nnp_placeholder="$(py_repo nnp-placeholder '[project]
name = "changeme"')"
nnp_real="$(py_repo nnp-real '[project]
name = "real-project"')"
nnp_noproject="$(py_repo nnp-noproject '[tool.ruff]
line-length = 100')"
nnp_broken="$(py_repo nnp-broken '[project')"
assert_eq "py.name-not-placeholder fails on the scaffolded name and passes on a real one" \
  "fail pass" \
  "$(cached_status "$nnp_placeholder" py.name-not-placeholder) $(cached_status "$nnp_real" py.name-not-placeholder)"
# A pyproject.toml with no [project] table declares no name to be a
# placeholder. `// ""` is what makes that a pass rather than a report against
# a repository that never claimed to be a distribution.
assert_eq "...passes a pyproject.toml with no [project] table" "pass" \
  "$(cached_status "$nnp_noproject" py.name-not-placeholder)"
# The file_matches limitation, stated rather than hidden: an unparseable file
# is a fail whose detail names the query, not the problem. Same as
# py.requires-python, which is why the stack's other reads are commands.
assert_eq "...and an unparseable pyproject.toml is a fail with the query-path detail" "fail" \
  "$(cached_status "$nnp_broken" py.name-not-placeholder)"
assert_contains "...saying <query error> rather than naming the parse failure" \
  "$(cached_detail "$nnp_broken" py.name-not-placeholder)" "<query error>"
# The measurement that makes this a `query` at all. The rule's OWN query is
# run against a real TOML file on this yq: it must exit 0 and yield a scalar.
# A query returning `.project.name` unquoted would too — the discriminator is
# the sequence below, which is what the rule must never become.
nnp_probe="$WORK/nnp-probe.toml"
printf '[project]\nname = "changeme"\ndependencies = ["httpx"]\n' >"$nnp_probe"
nnp_q="$(id=py.name-not-placeholder yq -r '.rules[] | select(.id == strenv(id)) | .check.query' "$MANIFEST")"
nnp_rc=0
yq -r "$nnp_q" "$nnp_probe" >/dev/null 2>&1 || nnp_rc=$?
nnp_seq_rc=0
yq -r '.project.dependencies' "$nnp_probe" >/dev/null 2>&1 || nnp_seq_rc=$?
assert_eq "its query reduces to a scalar, where a sequence-valued one would fail closed" \
  "0 false 1" "$nnp_rc $(yq -r "$nnp_q" "$nnp_probe" 2>/dev/null) $nnp_seq_rc"

echo "Testing python stack — py.no-setup-py is narrower than its name"

nsp_absent="$(py_repo nsp-absent '[project]
name = "x"')"
nsp_metadata="$(py_repo nsp-metadata '[project]
name = "x"')"
printf 'from setuptools import setup\n\nsetup(\n    name="x",\n    version="1.0",\n    install_requires=["httpx"],\n)\n' \
  >"$nsp_metadata/setup.py"
assert_eq "py.no-setup-py passes with no setup.py and fails on one declaring metadata" \
  "pass fail" \
  "$(cached_status "$nsp_absent" py.no-setup-py) $(cached_status "$nsp_metadata" py.no-setup-py)"
assert_contains "...saying what pyproject.toml supersedes" \
  "$(cached_detail "$nsp_metadata" py.no-setup-py)" "declares packaging metadata that pyproject.toml supersedes"

# THE NARROWING, and the reason this rule is not the `path_absent setup.py`
# the brief asked for. `ext_modules=[Extension(...)]` is setuptools' only
# interface for declaring a C extension and pyproject.toml does NOT supersede
# it, so a rule spelled "no setup.py" reports every such project red for doing
# the only thing available to it. Three extension spellings, because the marker
# list is exactly the kind of thing a later edit trims.
for pair in 'Extension:ext_modules=[Extension("x", ["x.c"])]' \
  'cythonize:ext_modules=cythonize("x.pyx")' \
  'build_ext:cmdclass={"build_ext": build_ext}'; do
  marker="${pair#*:}"
  d="$(py_repo "nsp-ext-$(printf '%s' "$marker" | md5sum | cut -c1-6)" '[project]
name = "x"')"
  printf 'from setuptools import setup, Extension\n\nsetup(\n    name="x",\n    version="1.0",\n    %s,\n)\n' \
    "$marker" >"$d/setup.py"
  assert_eq "py.no-setup-py passes an extension-building setup.py (${pair%%:*})" "pass" \
    "$(cached_status "$d" py.no-setup-py)"
done
# ...and the bare shim, which DELEGATES to pyproject.toml rather than
# superseding it. A `setup()` with no arguments reads the metadata out of
# pyproject.toml, so failing it would be the rule contradicting itself.
nsp_shim="$(py_repo nsp-shim '[project]
name = "x"')"
printf 'from setuptools import setup\n\nsetup()\n' >"$nsp_shim/setup.py"
assert_eq "py.no-setup-py passes a bare setup() shim" "pass" \
  "$(cached_status "$nsp_shim" py.no-setup-py)"
# THE EXTENSION EXEMPTION MUST NOT BE DEFEATED BY THE METADATA TEST, and that
# — not the order of the two branches — is the property worth asserting. Both
# are pass-conditions, so swapping them changes no verdict; measured, after an
# earlier version of this file claimed otherwise and a mutation swapping them
# was caught by nothing. What the fixtures pin is that a setup.py carrying an
# extension marker AND full packaging metadata passes, which is the shape
# every real extension project has.
nsp_ext_probe="$WORK/nsp-ext-$(printf '%s' 'ext_modules=[Extension("x", ["x.c"])]' | md5sum | cut -c1-6)"
assert_eq "...on a setup.py that carries an extension marker and metadata together" "pass yes yes" \
  "$(cached_status "$nsp_ext_probe" py.no-setup-py) $(grep -q 'name=' "$nsp_ext_probe/setup.py" && echo yes || echo no) $(grep -q 'ext_modules=' "$nsp_ext_probe/setup.py" && echo yes || echo no)"

echo "Testing python stack — py.dependabot and the merge into .github/dependabot.yml"

dep_repo() { # <name> <dependabot.yml body> → dir
  local dir
  dir="$(py_repo "dep-$1")"
  mkdir -p "$dir/.github"
  printf '%s\n' "$2" >"$dir/.github/dependabot.yml"
  printf '%s' "$dir"
}
dep_core="$(py_repo dep-core)"
mkdir -p "$dep_core/.github"
cp "$ASSETS/core/dependabot.yml" "$dep_core/.github/dependabot.yml"
dep_uv="$(dep_repo uv 'version: 2
updates:
  - package-ecosystem: uv
    directory: "/"
    schedule:
      interval: weekly')"
dep_pip="$(dep_repo pip 'version: 2
updates:
  - package-ecosystem: pip
    directory: "/"
    schedule:
      interval: weekly')"
assert_eq "py.dependabot fails on core's config, which watches no Python ecosystem" "fail" \
  "$(cached_status "$dep_core" py.dependabot)"
# EITHER ecosystem, because Dependabot's `pip` covers Poetry, PDM, Pipenv and
# requirements files while `uv` updates uv.lock, and which is correct depends
# on the repository. Demanding `uv` alone would redden a Poetry repository
# whose config is exactly right.
assert_eq "...and passes on either uv or pip" "pass pass" \
  "$(cached_status "$dep_uv" py.dependabot) $(cached_status "$dep_pip" py.dependabot)"

# THE MERGE. Core's own asset is the target, because that is the file this
# remedy actually lands on in practice.
dep_merge_rule="$(id=py.dependabot yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$MANIFEST" | jq -c '{id, remedy}')"
dep_query="$(id=py.dependabot yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.query' "$MANIFEST")"
merged="$WORK/merged-dependabot"
mkdir -p "$merged/.github"
cp "$ASSETS/core/dependabot.yml" "$merged/.github/dependabot.yml"
chmod 644 "$merged/.github/dependabot.yml"
# Exit statuses captured and asserted rather than left to `set -e`: a refused
# merge under `set -e` aborts this whole file with no `Results:` line and no
# assertion naming the problem, which is a silently-missing test rather than a
# failing one.
dep_rc1=0
apply_remedy "$dep_merge_rule" "$merged" "$ASSETS" 0 >/dev/null 2>&1 || dep_rc1=$?
dep_after_one="$(cat "$merged/.github/dependabot.yml")"
dep_rc2=0
apply_remedy "$dep_merge_rule" "$merged" "$ASSETS" 0 >/dev/null 2>&1 || dep_rc2=$?
dep_after_two="$(cat "$merged/.github/dependabot.yml")"
assert_eq "both merges into core's dependabot config succeed" "0 0" "$dep_rc1 $dep_rc2"
assert_eq "the merge appends uv to core's two ecosystems" "github-actions pre-commit uv" \
  "$(yq -r '[.updates[]["package-ecosystem"]] | join(" ")' "$merged/.github/dependabot.yml")"
assert_eq "the target's version key survives the merge" "2" \
  "$(yq -r '.version' "$merged/.github/dependabot.yml")"
assert_eq "the target's leading comment survives the merge" "yes" \
  "$(grep -q '^# Two ecosystems, because this baseline pins two things' "$merged/.github/dependabot.yml" && echo yes || echo no)"
assert_eq "the target's file mode survives the merge" "644" \
  "$(stat -c '%a' "$merged/.github/dependabot.yml")"
assert_eq "a second merge adds nothing" "$dep_after_one" "$dep_after_two"
assert_eq "there is exactly one uv entry after two merges" "1" \
  "$(yq '[.updates[] | select(.["package-ecosystem"] == "uv")] | length' "$merged/.github/dependabot.yml")"
assert_eq "py.dependabot's own query is satisfied by the merged config" "true" \
  "$(yq -r "$dep_query" "$merged/.github/dependabot.yml")"
# A repository that has customised its uv entry keeps the customisation and
# does not collect a second one with the same ecosystem.
dep_custom="$WORK/dep-custom"
mkdir -p "$dep_custom/.github"
printf 'version: 2\nupdates:\n  - package-ecosystem: uv\n    directory: "/"\n    schedule:\n      interval: weekly\n    labels: [deps]\n' \
  >"$dep_custom/.github/dependabot.yml"
dep_custom_rc=0
apply_remedy "$dep_merge_rule" "$dep_custom" "$ASSETS" 0 >/dev/null 2>&1 || dep_custom_rc=$?
assert_eq "merging into an existing, customised uv entry succeeds" "0" "$dep_custom_rc"
assert_eq "a customised uv entry is merged into, not duplicated" "1 deps 5" \
  "$(yq '[.updates[] | select(.["package-ecosystem"] == "uv")] | length' "$dep_custom/.github/dependabot.yml") $(yq -r '.updates[0].labels[0]' "$dep_custom/.github/dependabot.yml") $(yq -r '.updates[0]["open-pull-requests-limit"]' "$dep_custom/.github/dependabot.yml")"

# THE FRAGMENT MAY NOT CARRY A KEY OUTSIDE `path`, which is why it has no
# `version: 2` — and why the rule is gated on the file already existing. Both
# halves are measured, because the gate looks like tidiness until the refusal
# is shown to be real. The diagnostic is classified, not just the exit status:
# the verify-the-write step fails a merge for its own reasons too.
sibling_assets="$WORK/sibling-assets/python"
mkdir -p "$sibling_assets"
printf 'version: 2\nupdates:\n  - package-ecosystem: uv\n    directory: "/"\n' \
  >"$sibling_assets/dependabot-fragment.yml"
sibling_repo="$WORK/sibling-repo"
mkdir -p "$sibling_repo/.github"
cp "$ASSETS/core/dependabot.yml" "$sibling_repo/.github/dependabot.yml"
cp "$sibling_repo/.github/dependabot.yml" "$sibling_repo/orig"
sibling_err="$({ apply_remedy "$dep_merge_rule" "$sibling_repo" "$WORK/sibling-assets" 0 >/dev/null; } 2>&1 || true)"
assert_exit_code "a fragment carrying version: 2 alongside updates is refused" 1 \
  apply_remedy "$dep_merge_rule" "$sibling_repo" "$WORK/sibling-assets" 0
assert_contains "...naming the sibling key rather than some downstream guard" \
  "$sibling_err" "outside"
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$sibling_repo/orig" "$sibling_repo/.github/dependabot.yml"
assert_eq "the shipped fragment therefore has updates and nothing else" "updates" \
  "$(yq -r 'keys | join(",")' "$ASSETS/python/dependabot-fragment.yml")"

echo "Testing python stack — py.precommit-hook and the merge into .pre-commit-config.yaml"

pch_both="$(py_repo pch-both)"
printf 'repos:\n  - repo: https://github.com/astral-sh/ruff-pre-commit\n    rev: %s\n    hooks:\n      - id: ruff-check\n      - id: ruff-format\n' \
  '39d9ac5938dadb73df0564a45f163e25ff9fa6e2' >"$pch_both/.pre-commit-config.yaml"
pch_legacy="$(py_repo pch-legacy)"
printf 'repos:\n  - repo: https://github.com/astral-sh/ruff-pre-commit\n    rev: v0.6.0\n    hooks:\n      - id: ruff\n      - id: ruff-format\n' \
  >"$pch_legacy/.pre-commit-config.yaml"
pch_lintonly="$(py_repo pch-lintonly)"
printf 'repos:\n  - repo: https://github.com/astral-sh/ruff-pre-commit\n    rev: v0.6.0\n    hooks:\n      - id: ruff-check\n' \
  >"$pch_lintonly/.pre-commit-config.yaml"
pch_fmtonly="$(py_repo pch-fmtonly)"
printf 'repos:\n  - repo: https://github.com/astral-sh/ruff-pre-commit\n    rev: v0.6.0\n    hooks:\n      - id: ruff-format\n' \
  >"$pch_fmtonly/.pre-commit-config.yaml"
pch_core="$(py_repo pch-core)"
cp "$ASSETS/core/pre-commit-config.yaml" "$pch_core/.pre-commit-config.yaml"
assert_eq "py.precommit-hook passes when both hooks are there" "pass" \
  "$(cached_status "$pch_both" py.precommit-hook)"
# The legacy alias is a working hook and must not be reddened for its name.
assert_eq "...and accepts upstream's legacy 'ruff' id for the linter" "pass" \
  "$(cached_status "$pch_legacy" py.precommit-hook)"
# THE TWO HALVES ARE ASSERTED SEPARATELY, because `ruff check` and
# `ruff format` are two different tools sharing one binary: a config with only
# the linter merges unformatted code. Either one alone must fail, or the rule
# collapses into "some ruff hook exists".
assert_eq "...and fails a config carrying only one of the two" "fail fail" \
  "$(cached_status "$pch_lintonly" py.precommit-hook) $(cached_status "$pch_fmtonly" py.precommit-hook)"
assert_eq "...and fails core's own config, which has no ruff hook at all" "fail" \
  "$(cached_status "$pch_core" py.precommit-hook)"

# THE MERGE, with subkeys, into core's shipped config — the file this remedy
# actually lands on in practice.
pch_rule="$(id=py.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$MANIFEST" | jq -c '{id, remedy}')"
pch_query="$(id=py.precommit-hook yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.query' "$MANIFEST")"
pcm="$WORK/merged-precommit"
mkdir -p "$pcm"
cp "$ASSETS/core/pre-commit-config.yaml" "$pcm/.pre-commit-config.yaml"
chmod 644 "$pcm/.pre-commit-config.yaml"
# BOTH EXIT STATUSES ARE CAPTURED AND ASSERTED, rather than left to `set -e`.
# A refused merge under `set -e` aborts this whole file silently — no
# `Results:` line, no assertion naming the problem — which is how a mutation
# that dropped `subkeys` from the manifest was caught by nothing at all. The
# second status is the one that matters: `.repos` gains the ruff element whole
# on the first pass, so nothing walks its nested `hooks` array until there is
# an element to merge INTO.
pch_rc1=0
apply_remedy "$pch_rule" "$pcm" "$ASSETS" 0 >/dev/null 2>&1 || pch_rc1=$?
pch_after_one="$(cat "$pcm/.pre-commit-config.yaml")"
pch_rc2=0
apply_remedy "$pch_rule" "$pcm" "$ASSETS" 0 >/dev/null 2>&1 || pch_rc2=$?
pch_after_two="$(cat "$pcm/.pre-commit-config.yaml")"
assert_eq "both merges into core's config succeed, the second included" "0 0" \
  "$pch_rc1 $pch_rc2"
assert_eq "the merge appends the ruff mirror to core's two hook repositories" "3" \
  "$(yq '.repos | length' "$pcm/.pre-commit-config.yaml")"
assert_eq "...and core's own hooks are untouched" "gitleaks" \
  "$(yq -r '.repos[1].hooks[0].id' "$pcm/.pre-commit-config.yaml")"
assert_eq "the target's leading comment survives the merge" "yes" \
  "$(grep -q '^# `rev:` is a full commit SHA' "$pcm/.pre-commit-config.yaml" && echo yes || echo no)"
assert_eq "the target's file mode survives the merge" "644" \
  "$(stat -c '%a' "$pcm/.pre-commit-config.yaml")"
assert_eq "a second merge adds nothing" "$pch_after_one" "$pch_after_two"
assert_eq "py.precommit-hook's own query is satisfied by the merged config" "true" \
  "$(yq -r "$pch_query" "$pcm/.pre-commit-config.yaml")"

# SUBKEYS IS WHAT MAKES THE SECOND MERGE SAFE. A repository that added
# `args: [--fix]` to the linting hook keeps it, gets no duplicate hook entry,
# and the fragment's rev still lands. Without `subkeys` the engine refuses the
# merge outright rather than dedupe an array of mappings by whole value — both
# directions measured, because "it works" and "the alternative is refused" are
# different claims.
pch_custom="$WORK/pch-custom"
mkdir -p "$pch_custom"
printf 'repos:\n  - repo: https://github.com/astral-sh/ruff-pre-commit\n    rev: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n    hooks:\n      - id: ruff-check\n        args: [--fix]\n' \
  >"$pch_custom/.pre-commit-config.yaml"
# Guarded for the same reason, and this is the merge that actually WALKS the
# nested hooks array on its first pass, because the target already has the
# element the fragment lands on.
pch_custom_rc=0
apply_remedy "$pch_rule" "$pch_custom" "$ASSETS" 0 >/dev/null 2>&1 || pch_custom_rc=$?
assert_eq "merging into an existing, customised ruff element succeeds" "0" "$pch_custom_rc"
assert_eq "a customised ruff-check hook is merged into, not duplicated" "1 2 --fix" \
  "$(yq '.repos | length' "$pch_custom/.pre-commit-config.yaml") $(yq '.repos[0].hooks | length' "$pch_custom/.pre-commit-config.yaml") $(yq -r '.repos[0].hooks[0].args[0]' "$pch_custom/.pre-commit-config.yaml")"
assert_eq "...and the fragment's rev wins over the target's, per the documented convention" \
  "39d9ac5938dadb73df0564a45f163e25ff9fa6e2" \
  "$(yq -r '.repos[0].rev' "$pch_custom/.pre-commit-config.yaml")"
# Dropping subkeys is refused rather than silently duplicating. Three merges,
# because a duplicate is invisible after one.
pch_nosub="$WORK/pch-nosub"
mkdir -p "$pch_nosub"
cp "$ASSETS/core/pre-commit-config.yaml" "$pch_nosub/.pre-commit-config.yaml"
cp "$pch_nosub/.pre-commit-config.yaml" "$pch_nosub/orig"
readonly PCH_NOSUB_RULE='{"id":"t","remedy":{"type":"merge_asset",
  "src":"python/precommit-fragment.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos","key":"repo"}}'
pch_nosub_rc=0
apply_remedy "$PCH_NOSUB_RULE" "$pch_nosub" "$ASSETS" 0 >/dev/null 2>&1 || pch_nosub_rc=$?
assert_eq "dropping subkeys is refused, and the target is left unchanged" "1 same" \
  "$pch_nosub_rc $(cmp -s "$pch_nosub/orig" "$pch_nosub/.pre-commit-config.yaml" && echo same || echo differs)"

# THIS FRAGMENT NEEDS NO path_exists GATE, unlike the dependabot one, and the
# difference is that a pre-commit config needs nothing but a top-level
# `repos:` — so the engine's copy-verbatim path produces a working file.
assert_eq "py.precommit-hook has no path_exists gate" "null" \
  "$(id=py.precommit-hook yq -r '.rules[] | select(.id == strenv(id)) | .applies_when.path_exists' "$MANIFEST")"
pch_fresh="$WORK/pch-fresh"
mkdir -p "$pch_fresh"
pch_fresh_rc=0
apply_remedy "$pch_rule" "$pch_fresh" "$ASSETS" 0 >/dev/null 2>&1 || pch_fresh_rc=$?
assert_eq "...and the create-from-scratch path succeeds" "0" "$pch_fresh_rc"
assert_eq "...because the fragment copied verbatim into an empty repo is a valid config" "true" \
  "$(yq -r "$pch_query" "$pch_fresh/.pre-commit-config.yaml")"

# THE HOSTED-HOOK CONSEQUENCE, both halves. Because neither hook is
# `repo: local`, this stack adds nothing to core's SKIP= list — and the
# completeness guard in tests/docs-claims.test.sh, which walks every
# precommit fragment for `repo: local` hook ids, therefore has nothing new to
# find here.
assert_eq "the python fragment declares no repo: local hook" "" \
  "$(yq -r '[.repos[] | select(.repo == "local") | .hooks[].id] | join(",")' \
    "$ASSETS/python/precommit-fragment.yaml")"
# ...but being hosted did NOT exempt it from core's SKIP list, and that is the
# correction this stack needed. A hook that REWRITES FILES makes
# `pre-commit run --all-files` exit 1 with "files were modified by this hook",
# and ruff-format's hit rate on code that has never been linted is
# essentially 1 — which is the whole population this scaffold lands in.
# Whether pre-commit can BUILD a hook and whether the hook can FAIL core's job
# are different questions.
assert_eq "...but both ruff hooks are still in core's SKIP list, and the legacy alias too" \
  "SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format" \
  "$(yq -r '[.jobs["pre-commit"].steps[] | .run // ""] | map(select(test("pre-commit run"))) | .[0]' \
    "$ASSETS/core/baseline.yml" | awk '{print $1}')"
# Derived rather than pinned, so a hook added to the fragment later must be
# added to core's asset too. This is the guard that the repo: local version
# would have waved the ruff hooks straight through.
skip_list="$(yq -r '[.jobs["pre-commit"].steps[] | .run // ""] | map(select(test("pre-commit run"))) | .[0]' \
  "$ASSETS/core/baseline.yml" | sed -n 's/^SKIP=\([^ ]*\).*/\1/p')"
missing_skip=""
while IFS= read -r hid; do
  [ -n "$hid" ] || continue
  case ",$skip_list," in
    *",$hid,"*) ;;
    *) missing_skip="$missing_skip $hid" ;;
  esac
done < <(yq -r '.repos[].hooks[].id' "$ASSETS/python/precommit-fragment.yaml")
assert_eq "...and every hook id this fragment ships is in that list" "" "${missing_skip# }"
# The gate is not lost, it moves: the stack's own workflow runs the same two
# tools in their non-rewriting form, which is what makes skipping free.
assert_eq "...because python-ci.yml runs both of them as check-only" "yes yes" \
  "$(grep -q 'uv run ruff check \.' "$ASSETS/python/ci-workflow.yml" && echo yes || echo no) $(grep -q 'uv run ruff format --check \.' "$ASSETS/python/ci-workflow.yml" && echo yes || echo no)"
# ...and the fragment carries `repos` and nothing else, so append_unique's
# sibling-key refusal cannot fire on it.
assert_eq "the fragment carries repos and nothing else" "repos" \
  "$(yq -r 'keys | join(",")' "$ASSETS/python/precommit-fragment.yaml")"
# The rev is a full commit SHA, like every other pin this baseline ships.
assert_eq "the fragment's rev is a 40-character commit SHA with the tag in a comment" "yes yes" \
  "$(yq -r '.repos[0].rev' "$ASSETS/python/precommit-fragment.yaml" | grep -Eq '^[0-9a-f]{40}$' && echo yes || echo no) $(grep -Eq '^ *rev: [0-9a-f]{40} # frozen: v' "$ASSETS/python/precommit-fragment.yaml" && echo yes || echo no)"

echo "Testing python stack — ccg-apply"

applied="$WORK/applied"
cp -r "$DATA/py-bare" "$applied"
"$APPLY" --repo "$applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
for id in py.pyproject py.ruff-config py.ruff-format py.mypy-config py.mypy-strict \
  py.test-runner py.ci-runs-tests py.requires-python py.no-setup-py py.precommit-hook; do
  assert_eq "$id passes after one ccg-apply" "pass" "$(cached_status "$applied" "$id")"
done
assert_eq "no required PYTHON rule is left failing after one ccg-apply" "" \
  "$(cached_audit "$applied" |
    jq -r '[.results[] | select(.stack == "python" and .severity == "required" and .status == "fail") | .id] | join(", ")')"
# The one recommended rule a scaffold cannot clear, and it says why rather
# than offering an absent remedy: producing a lockfile means resolving against
# a package index, which this audit must never do.
assert_eq "py.lockfile is still failing, with a manual remedy" "fail manual false" \
  "$(cached_status "$applied" py.lockfile) $(cached_audit "$applied" | jq -r '.results[] | select(.id == "py.lockfile") | "\(.remedy.type) \(.remedy_available)"')"
assert_eq "...and nothing wrote a lockfile" "no" \
  "$([ -e "$applied/uv.lock" ] && echo yes || echo no)"
# The second recommended rule a scaffold cannot clear, and it is the scaffold
# itself that causes it: copy_asset wrote `name = "changeme"`. That is the
# rule doing its job — a scaffolded file nobody edited is the state it exists
# to report — and it is why py.name-not-placeholder cannot be `required`.
assert_eq "py.name-not-placeholder is failing after the scaffold, with a manual remedy" \
  "fail manual false changeme" \
  "$(cached_status "$applied" py.name-not-placeholder) $(cached_audit "$applied" | jq -r '.results[] | select(.id == "py.name-not-placeholder") | "\(.remedy.type) \(.remedy_available)"') $(yq -r '.project.name' "$applied/pyproject.toml")"

# SCAFFOLDING THIS STACK DOES NOT MAKE THE REPO A BASH REPO, unlike the
# CloudFormation stack, whose remedy writes a *.sh and whose honest headline
# is therefore two ccg-apply passes. Both directions: the detected list is
# measured, and so is the claim it rests on — that no asset here is shell.
assert_eq "the applied repo is still detected as python alone" "python" \
  "$(cached_audit "$applied" | jq -r '.stacks | join(",")')"
assert_eq "...because nothing under assets/python/ is a shell script" "" \
  "$(find "$ASSETS/python" -name '*.sh' | tr '\n' ' ')"

# The dependabot ecosystem lands on the SECOND pass, and only on a repository
# that had no .github/dependabot.yml at the start of the first — the cost of
# the path_exists gate, stated in references/python.md and measured here
# rather than described.
assert_eq "py.dependabot is still failing after one pass" "fail" \
  "$(cached_status "$applied" py.dependabot)"
"$APPLY" --repo "$applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
assert_eq "...and passes after the second, with core's file underneath it" "pass 2" \
  "$(cached_status "$applied" py.dependabot) $(yq -r '.version' "$applied/.github/dependabot.yml")"
assert_eq "...which is three ecosystems, not a replaced file" "github-actions pre-commit uv" \
  "$(yq -r '[.updates[]["package-ecosystem"]] | join(" ")' "$applied/.github/dependabot.yml")"
# ...and the pre-commit merge landed on core's config rather than replacing
# it, which is the other composition point exercised end to end.
assert_eq "the scaffolded pre-commit config carries core's hooks and this stack's" \
  "pre-commit-hooks gitleaks ruff-pre-commit" \
  "$(yq -r '[.repos[].repo | sub("^.*/"; "")] | join(" ")' "$applied/.pre-commit-config.yaml")"

for pair in "pyproject.toml:pyproject.toml" \
  "ci-workflow.yml:.github/workflows/python-ci.yml"; do
  assert_eq "the scaffolded ${pair#*:} is byte-identical to the asset" "" \
    "$(diff "$ASSETS/python/${pair%%:*}" "$applied/${pair#*:}" || echo differs)"
done
# The workflow must not land on core's Baseline file, and must not take the
# commonest workflow filename there is: copy_asset never overwrites, so a name
# collision silently skips instead of clobbering — quieter and just as wrong.
assert_eq "the stack workflow is not named ci.yml or baseline.yml" \
  ".github/workflows/python-ci.yml" \
  "$(id=py.ci-runs-tests yq -r '.rules[] | select(.id == strenv(id)) | .remedy.dest' "$MANIFEST")"

echo "Testing python stack — the shipped assets satisfy the rules they scaffold"

asset_repo="$(py_repo asset-repo)"
cp "$ASSETS/python/pyproject.toml" "$asset_repo/pyproject.toml"
mkdir -p "$asset_repo/.github/workflows"
cp "$ASSETS/python/ci-workflow.yml" "$asset_repo/.github/workflows/python-ci.yml"
cp "$ASSETS/python/precommit-fragment.yaml" "$asset_repo/.pre-commit-config.yaml"
for id in py.pyproject py.ruff-config py.ruff-format py.mypy-config py.mypy-strict \
  py.test-runner py.ci-runs-tests py.requires-python py.no-setup-py py.precommit-hook; do
  assert_eq "$id passes against the shipped assets" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done
# The shipped workflow is also evaluated by four `required` CORE rules the
# moment it lands. A mistake there is a red CI in every client repo on the day
# the stack is scaffolded.
for id in quality.ci-workflow quality.ci-permissions quality.actions-sha-pinned \
  quality.no-static-aws-keys; do
  assert_eq "$id passes against the shipped python-ci workflow" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done
# The committed py-compliant fixture is a copy of those same assets, and a
# copy is a copy that can drift: an asset edited without its fixture leaves
# every "passes on the compliant fixture" assertion above green against a
# repository shape this baseline no longer scaffolds.
for pair in "pyproject.toml:pyproject.toml" \
  "ci-workflow.yml:.github/workflows/python-ci.yml" \
  "precommit-fragment.yaml:.pre-commit-config.yaml"; do
  assert_eq "the compliant fixture still carries assets/python/${pair%%:*} verbatim" "" \
    "$(diff "$ASSETS/python/${pair%%:*}" "$DATA/py-compliant/${pair#*:}" || echo differs)"
done
# The scaffolded pyproject.toml is itself valid TOML, which nothing else here
# would catch: every rule that reads it would report the same fail whether the
# file was wrong or the asset was.
assert_eq "the scaffolded pyproject.toml parses as TOML" "changeme" \
  "$(yq -r '.project.name' "$ASSETS/python/pyproject.toml" 2>/dev/null)"
# ...and it declares no build backend, which is what keeps `uv sync` from
# trying to build a project whose source is not laid out as a package.
assert_eq "...and declares no build-system, on purpose" "null" \
  "$(yq -r '.["build-system"] // "null"' "$ASSETS/python/pyproject.toml" 2>/dev/null)"

echo "Testing python stack — this repository is deliberately NOT a python repo"

# tests/testdata/baseline/py-* hold pyproject.toml and *.py files, and
# .ccgignore already prunes tests/testdata. Both directions, because detection
# here keys on a ROOT pyproject.toml OR any *.py, and an entry that pruned
# nothing would also satisfy the first half.
assert_eq "this repo does not detect as python" "bash" \
  "$("$AUDIT" --repo "$ROOT" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '.stacks | join(",")')"
assert_eq "...and there is no pyproject.toml at its root to make it one" "no" \
  "$([ -f "$ROOT/pyproject.toml" ] && echo yes || echo no)"
# The *.py half specifically: the fixtures this task added are the only Python
# in the tree, and they are pruned. A *.py asset added later would flip this.
assert_eq "...and every *.py file in the tree is under a pruned path" "" \
  "$(cd "$ROOT" && git ls-files '*.py' | grep -v '^tests/testdata/' | tr '\n' ' ')"
assert_eq "this repo's own audit has no failing python rule" "" \
  "$("$AUDIT" --repo "$ROOT" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '[.results[] | select(.stack == "python" and .status == "fail") | .id] | join(", ")')"

finish_tests
