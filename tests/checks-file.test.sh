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

status_of() { jq -r .status <<<"$1"; }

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
assert_contains "failure detail reports actual value" "$(jq -r .detail <<<"$result")" "1.2.3"

r='{"id":"t","check":{"type":"file_matches","path":"dependabot.yml","query":".version","expect":"2"}}'
assert_eq "yaml query passes" "pass" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"wat"}}'
assert_eq "unknown check type errors" "error" "$(status_of "$(run_check "$r" "$REPO" "")")"

finish_tests
