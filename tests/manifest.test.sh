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

finish_tests
