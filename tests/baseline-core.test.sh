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
  "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json |
    jq -r --arg id "$2" '.results[] | select(.id == $id) | .status'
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
"$APPLY" --repo "$WORK/applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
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
