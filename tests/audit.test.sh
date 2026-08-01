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

# The fixture repos live inside this project's own git working tree and have
# no .git of their own, so without a discovery ceiling `git -C <fixture>
# remote get-url origin` would walk up and report *this* repo's origin
# instead of "no remote". Cap discovery at the fixture root so the fixtures
# behave like the remote-less repos they are meant to simulate.
export GIT_CEILING_DIRECTORIES="$DATA"

run_audit() {
  "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json
}

echo "Testing ccg-audit"

ok="$(run_audit "$DATA/compliant")"
assert_eq "schema version is 1" "1" "$(jq -r .schema <<<"$ok")"
assert_eq "compliant repo has no required failures" "0" \
  "$(jq -r .score.required.fail <<<"$ok")"
assert_eq "compliant repo passes one required rule" "1" \
  "$(jq -r .score.required.pass <<<"$ok")"
assert_eq "compliant repo passes one recommended rule" "1" \
  "$(jq -r .score.recommended.pass <<<"$ok")"
assert_eq "no github remote reports null repo" "null" "$(jq -r .repo <<<"$ok")"
assert_exit_code "compliant repo exits 0" 0 \
  "$AUDIT" --repo "$DATA/compliant" --baseline "$BASELINE" --offline

bad="$(run_audit "$DATA/broken" || true)"
assert_eq "broken repo fails one required rule" "1" \
  "$(jq -r .score.required.fail <<<"$bad")"
assert_eq "broken repo fails one recommended rule" "1" \
  "$(jq -r .score.recommended.fail <<<"$bad")"
assert_eq "broken repo detects the bash stack" "bash" \
  "$(jq -r '.stacks[0]' <<<"$bad")"
assert_eq "failing result carries its rationale" \
  "A repo with no README is undocumented by definition." \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .rationale' <<<"$bad")"
assert_eq "failing result advertises an available remedy" "true" \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .remedy_available' <<<"$bad")"
assert_exit_code "broken repo exits 1" 1 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$BASELINE" --offline

text="$("$AUDIT" --repo "$DATA/broken" --baseline "$BASELINE" --offline --format text || true)"
assert_contains "text format names the failing rule" "$text" "docs.readme"
assert_contains "text format shows a score" "$text" "required"

assert_exit_code "unknown flag exits 2" 2 "$AUDIT" --wat
assert_exit_code "missing baseline exits 2" 2 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$SCRIPT_DIR/nope" --offline

finish_tests
