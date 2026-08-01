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

status_of() { jq -r .status <<<"$1"; }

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
  "$(status_of "$(CCG_OFFLINE=1 run_check "$r" "$REPO" "CCG-Labs/x")")"
assert_eq "no remote skips gh_api" "skip" "$(status_of "$(run_check "$r" "$REPO" "")")"

r='{"id":"t","check":{"type":"manual","reference":"references/github.md#iam"}}'
result="$(run_check "$r" "$REPO" "")"
assert_eq "manual check reports manual" "manual" "$(status_of "$result")"
assert_contains "manual detail carries the reference" \
  "$(jq -r .detail <<<"$result")" "references/github.md#iam"

finish_tests
