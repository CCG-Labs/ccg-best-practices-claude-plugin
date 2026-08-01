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

# Placeholder expansion. Both checks that can carry a placeholder expand the
# same two, and neither may run against a placeholder it could not resolve —
# an empty {owner_repo} asks about `repos//...` and a guessed {default_branch}
# reports on a branch the repository may not have.
r='{"id":"t","check":{"type":"command","cmd":"echo {owner_repo} {default_branch}","expect":"o/r dev"}}'
assert_eq "a command cmd expands both placeholders" "pass" \
  "$(status_of "$(run_check "$r" "$REPO" "o/r" "dev")")"

r='{"id":"t","check":{"type":"command","cmd":"echo {default_branch}"}}'
result="$(run_check "$r" "$REPO" "o/r" "")"
assert_eq "a command cmd skips on an unknown default branch" "skip" "$(status_of "$result")"
assert_eq "...and names the missing value" "default branch unknown" \
  "$(jq -r .detail <<<"$result")"

r='{"id":"t","check":{"type":"command","cmd":"echo {owner_repo}"}}'
result="$(run_check "$r" "$REPO" "" "")"
assert_eq "a command cmd skips with no github remote" "skip" "$(status_of "$result")"
assert_eq "...and names that as the reason" "no github remote" \
  "$(jq -r .detail <<<"$result")"

# No {default_branch} in the string, no requirement for one: an unresolved
# branch must not take out checks that never asked about it.
r='{"id":"t","check":{"type":"command","cmd":"true"}}'
assert_eq "a command cmd with no placeholder is unaffected by an unknown branch" "pass" \
  "$(status_of "$(run_check "$r" "$REPO" "" "")")"

# Not a network call: the expansion is tested before gh is reached, which is
# what keeps this assertion offline.
r='{"id":"t","check":{"type":"gh_api","path":"repos/{owner_repo}/branches/{default_branch}","expect":"x"}}'
assert_eq "a gh_api path skips on an unknown default branch" "skip" \
  "$(status_of "$(run_check "$r" "$REPO" "o/r" "")")"

r='{"id":"t","check":{"type":"manual","reference":"references/github.md#iam"}}'
result="$(run_check "$r" "$REPO" "")"
assert_eq "manual check reports manual" "manual" "$(status_of "$result")"
assert_contains "manual detail carries the reference" \
  "$(jq -r .detail <<<"$result")" "references/github.md#iam"

finish_tests
