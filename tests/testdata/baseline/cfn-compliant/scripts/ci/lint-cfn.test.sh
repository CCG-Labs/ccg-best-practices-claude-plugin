#!/usr/bin/env bash
# Tests for scripts/ci/lint-cfn.sh: verifies it passes a clean template, fails
# on a template each of its two tools would reject, and reports a run it could
# not make distinctly from a finding. Requires cfn-lint and cfn-nag on PATH.
#
# ONE FIXTURE PER TOOL, and that is the point of this file rather than a
# nicety. testdata/cfn/bad.yaml trips both tools at once, so "bad.yaml fails"
# stays green while a leg contributes nothing — which is exactly how the bash
# stack's `semgrep scan` came to be run without `--error` and gated nothing at
# all for the lifetime of the script. Each only-*.yaml fixture is clean to the
# other tool, so each assertion below fails if and only if its own leg still
# reports.
#
# only-cfn-nag.yaml is deliberately a WARNING-only template, so it also fails
# the moment `--fail-on-warnings` leaves the cfn-nag command line: measured on
# cfn-nag 0.8.10, that file exits 0 without the flag and 1 with it.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly LINT="$SCRIPT_DIR/lint-cfn.sh"
readonly DATA="$SCRIPT_DIR/testdata/cfn"

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT # nosemgrep: rm-rf-unguarded-variable -- a readonly mktemp -d, set on the line above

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

echo "Testing lint-cfn.sh"
assert_exit_code "clean template passes" 0 "$LINT" "$DATA/good.yaml"
assert_exit_code "template with issues fails" 1 "$LINT" "$DATA/bad.yaml"

# One per leg. A green here means the tool is wired in AND its exit status is
# read; either half missing turns exactly one of these red.
assert_exit_code "a cfn-lint-only violation fails" 1 "$LINT" "$DATA/only-cfn-lint.yaml"
assert_exit_code "a cfn-nag warning-only violation fails" 1 "$LINT" "$DATA/only-cfn-nag.yaml"

# ...AND THE TWO THAT HOLD THOSE TWO HONEST. lint-cfn.sh aggregates both tools
# into ONE exit status, so neither assertion above can say which leg produced
# it: let only-cfn-lint.yaml drift until cfn-nag also rejects it and the
# cfn-lint leg can be deleted outright with "a cfn-lint-only violation fails"
# still green. Measured, in this repository, on exactly that pair of edits.
# These two run the tools directly, so the cross-cleanliness the fixtures are
# built on is asserted rather than assumed.
assert_exit_code "only-cfn-lint.yaml is clean to cfn-nag, so the assertion above is about cfn-lint" 0 \
  cfn_nag_scan --fail-on-warnings --input-path "$DATA/only-cfn-lint.yaml"
assert_exit_code "only-cfn-nag.yaml is clean to cfn-lint, so the assertion above is about cfn-nag" 0 \
  cfn-lint --config-file "$SCRIPT_DIR/../../.cfnlintrc" "$DATA/only-cfn-nag.yaml"

assert_exit_code "no arguments is a usage error" 2 "$LINT"

# The two ways the configured lint cannot be run, each its own status rather
# than a finding.
#
# A PATH CARRYING `dirname` AND NOTHING ELSE, not an empty one, and the
# difference is what makes this assertion mean anything. With PATH empty the
# script cannot run `dirname`, REPO_ROOT resolves to `/`, and the missing
# `/.cfnlintrc` makes it exit 3 for the OTHER reason — so the assertion stays
# green with the tool preflight deleted, which is a control that passes for a
# reason other than the one it names. Measured.
min_bin="$WORK/min-bin"
mkdir -p "$min_bin"
ln -s "$(command -v dirname)" "$min_bin/dirname"
assert_exit_code "a missing tool is exit 3, not a finding" 3 \
  env PATH="$min_bin" "$BASH" "$LINT" "$DATA/good.yaml"

# A copy of the script two directories below a root with no .cfnlintrc, so
# REPO_ROOT resolves there. Without this guard the run would be silently
# green: `cfn-lint --config-file <missing path>` prints nothing and exits 0.
noconf="$WORK/no-cfnlintrc"
mkdir -p "$noconf/scripts/ci"
cp "$LINT" "$noconf/scripts/ci/lint-cfn.sh"
assert_exit_code "a missing .cfnlintrc is exit 3, not a clean run" 3 \
  "$noconf/scripts/ci/lint-cfn.sh" "$DATA/good.yaml"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
