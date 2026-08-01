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
assert_eq "core.yaml loads two rules" "2" "$(jq 'length' <<<"$rules")"
assert_eq "core rules are tagged core" "core" "$(jq -r '.[0].stack' <<<"$rules")"
assert_eq "first rule id" "docs.readme" "$(jq -r '.[0].id' <<<"$rules")"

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

# Per-check-type required fields. Every one of these validated cleanly
# before and then produced a plausible pass/fail at run time, so a typo'd
# key in a hand-written rule yielded a silently green rule rather than a
# reported error.
assert_contains "file_exists with an empty path reported" "$errors" "bad.emptypath: check.path"
assert_contains "file_exists with no path reported" "$errors" "bad.nopath: check.path"
assert_contains "file_matches with no path reported" "$errors" "bad.nomatchpath: check.path"
assert_contains "command check with no cmd reported" "$errors" "bad.nocmd: check.cmd"
assert_contains "gh_api with no path reported" "$errors" "bad.noghpath: check.path"

# Per-remedy-type required fields.
assert_contains "copy_asset with no dest reported" "$errors" "bad.nodest: remedy.dest"
assert_contains "merge_asset with no src reported" "$errors" "bad.nosrc: remedy.src"
assert_contains "manual remedy with no text reported" "$errors" "bad.nomanualtext: remedy.text"
assert_contains "unknown merge strategy reported" "$errors" "bad.strategy: invalid remedy.strategy"
assert_contains "append_unique with no path reported" "$errors" \
  "bad.appendnopath: remedy.path is required"

# Unknown keys. A typo'd key is what makes all of the above reachable in
# practice, and it is invisible unless the closed sets are enforced.
assert_contains "unknown check key reported" "$errors" "bad.checkkey: unknown check key paht"
assert_contains "unknown remedy key reported" "$errors" "bad.remedykey: unknown remedy key txt"
assert_contains "unknown applies_when key reported" "$errors" \
  "bad.appllieskey: unknown applies_when key remotes"
assert_contains "unknown top-level rule key reported" "$errors" \
  "bad.rulekey: unknown rule key remedies"
assert_contains "unhonorable applies_when.remote reported" "$errors" \
  "bad.remote: invalid applies_when.remote gitlab"

# The valid manifest must survive all of the above unscathed: a required-
# field table that rejects everything would pass every assertion here.
assert_eq "the real baseline still validates cleanly" "" \
  "$(validate_rules "$rules" 2>&1 || true)"

finish_tests
