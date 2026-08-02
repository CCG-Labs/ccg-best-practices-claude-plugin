#!/usr/bin/env bash
# Tests for scripts/ci/lint-bash.sh: verifies it passes clean input and fails
# on a file with known issues. Requires shfmt, shellcheck, semgrep and
# gitleaks on PATH.
#
# The two fixtures are real files rather than heredocs written at run time,
# and that is deliberate: testdata/bash/bad.sh is DESIGNED to fail every tool
# this script runs, so it has to be excluded from the lint sweep — and a file
# is the only unit the pre-commit `exclude:` and the CI job's file list can
# both name. Inlining its content here would move six deliberate violations
# into a file that IS linted.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly LINT="$SCRIPT_DIR/lint-bash.sh"
readonly GOOD="$SCRIPT_DIR/testdata/bash/good.sh"
readonly BAD="$SCRIPT_DIR/testdata/bash/bad.sh"

PASS=0 # nosemgrep: constant-should-be-readonly -- pass counter, incremented throughout the run
FAIL=0 # nosemgrep: constant-should-be-readonly -- fail counter, incremented throughout the run

assert_exit_code() {
  local desc="$1" expected="$2"
  shift 2
  local actual=0
  "$@" >/dev/null 2>&1 || actual=$?
  if [ "$actual" -eq "$expected" ]; then
    echo "  PASS: $desc"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc (expected exit $expected, got $actual)"
    FAIL=$((FAIL + 1))
  fi
}

echo "Testing lint-bash.sh"
assert_exit_code "clean file passes" 0 "$LINT" "$GOOD"
assert_exit_code "file with issues fails" 1 "$LINT" "$BAD"
assert_exit_code "no arguments is a usage error" 2 "$LINT"

# The status that keeps "nothing was checked" from looking like "nothing was
# found". PATH is emptied rather than PATH-shadowed, which is why the
# preflight has to come before the script touches dirname or pwd.
empty_bin="$(mktemp -d)"
trap 'rm -rf "$empty_bin"' EXIT # nosemgrep: rm-rf-unguarded-variable -- a readonly-by-convention mktemp -d created on the line above
assert_exit_code "a missing tool is exit 3, not a finding" 3 \
  env PATH="$empty_bin" "$BASH" "$LINT" "$GOOD"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
