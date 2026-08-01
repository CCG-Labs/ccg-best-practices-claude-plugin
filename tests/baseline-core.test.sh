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

# The docs.* rules whose check is a plain file_exists with a copy_asset
# remedy. Tasks 3 and 4 extend this same loop shape, so it is hoisted to one
# array rather than repeated per-loop.
readonly FILE_RULE_IDS=(
  docs.readme docs.security-policy docs.contributing
  docs.pr-template docs.issue-template
  quality.gitignore quality.editorconfig quality.pre-commit-config
  quality.dependabot
)

for id in "${FILE_RULE_IDS[@]}"; do
  assert_eq "$id fails on a bare repo" "fail" "$(status_of "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(status_of "$DATA/compliant" "$id")"
done

# Neither placeholder-detection rule has anything to check on a bare repo —
# there is no README.md or SECURITY.md yet for their command check to
# inspect — so applies_when.path_exists must skip them rather than report a
# vacuous pass (grep failing on a missing file is not the same claim as "not
# a placeholder").
assert_eq "docs.readme-not-placeholder skips on a bare repo" "skip" \
  "$(status_of "$DATA/bare" docs.readme-not-placeholder)"
assert_eq "docs.security-policy-configured skips on a bare repo" "skip" \
  "$(status_of "$DATA/bare" docs.security-policy-configured)"

# ccg-apply must take a bare repo to green on every file-based docs rule.
cp -r "$DATA/bare" "$WORK/applied"
"$APPLY" --repo "$WORK/applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
for id in "${FILE_RULE_IDS[@]}"; do
  assert_eq "$id passes after ccg-apply" "pass" "$(status_of "$WORK/applied" "$id")"
done

# The scaffolded README and SECURITY.md are deliberately placeholders, so
# both placeholder-detection rules must fail immediately after apply. This
# is the rule telling the user to finish the job, and it is the assertion
# proving each template and its rule's grep string are still in sync.
assert_eq "the scaffolded README is flagged as a placeholder" "fail" \
  "$(status_of "$WORK/applied" docs.readme-not-placeholder)"
assert_eq "the scaffolded SECURITY.md is flagged as unconfigured" "fail" \
  "$(status_of "$WORK/applied" docs.security-policy-configured)"
assert_eq "a real README is not flagged" "pass" \
  "$(status_of "$DATA/compliant" docs.readme-not-placeholder)"
assert_eq "a real SECURITY.md is not flagged" "pass" \
  "$(status_of "$DATA/compliant" docs.security-policy-configured)"

echo "Testing core baseline — quality"

# quality.ci-workflow notices the absence of any workflow at all, so unlike
# the file-based rules above it has no copy_asset remedy and is asserted on
# its own rather than folded into FILE_RULE_IDS's apply loop.
assert_eq "quality.ci-workflow fails on a bare repo" "fail" \
  "$(status_of "$DATA/bare" quality.ci-workflow)"
assert_eq "quality.ci-workflow passes on the compliant fixture" "pass" \
  "$(status_of "$DATA/compliant" quality.ci-workflow)"

# The three negative CI rules are gated on applies_when.path_exists, so a
# repo with no .github/workflows at all must skip them rather than report a
# vacuous pass.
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
  "$("$AUDIT" --repo "$DATA/bare" --baseline "$BASELINE" --offline --format json |
    jq '[.results[] | select(.category == "quality" and .status == "fail"
           and (.id | startswith("quality.ci") or . == "quality.actions-sha-pinned"))] | length')"

finish_tests
