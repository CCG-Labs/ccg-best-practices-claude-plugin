#!/usr/bin/env bash
# Tests for scripts/ci/lint-bash.sh: verifies it passes clean input, fails on
# input each of its four tools would reject, and reports a bare machine
# distinctly from a finding. Requires shfmt, shellcheck, semgrep and gitleaks
# on PATH.
#
# ONE FIXTURE PER TOOL, and that is the point of this file rather than a
# nicety. testdata/bash/bad.sh trips several tools at once, so "bad.sh fails"
# stayed green while a leg contributed nothing — which is exactly how
# `semgrep scan` came to be run without `--error` (it exits 0 on findings)
# and gated nothing at all for the lifetime of the script. Each only-*.sh
# fixture is clean to the other three tools, so each assertion below fails if
# and only if its own tool still reports.
#
# The fixtures are real files rather than heredocs written at run time
# because they are DESIGNED to be rejected: they have to be excluded from the
# lint sweep, and a file is the only unit the pre-commit `exclude:` and the
# CI job's file list can both name. Inlining them would move the violations
# into a file that IS linted — semgrep's generic-mode rules match text, not
# syntax, so a heredoc hides nothing from them.
#
# The gitleaks leg is the exception and is built at run time, because a
# fixture carrying a credential would be flagged by the gitleaks hook the
# core baseline installs — here and in every repository this baseline
# scaffolds. Its token is assembled from two halves for the same reason:
# neither half matches on its own, so this file stays clean.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly LINT="$SCRIPT_DIR/lint-bash.sh"
readonly DATA="$SCRIPT_DIR/testdata/bash"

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

echo "Testing lint-bash.sh"
assert_exit_code "clean file passes" 0 "$LINT" "$DATA/good.sh"
assert_exit_code "file with issues fails" 1 "$LINT" "$DATA/bad.sh"

# One per leg. A green here means the tool is wired in AND its exit status is
# read; either half missing turns exactly one of these red.
assert_exit_code "a shfmt-only violation fails" 1 "$LINT" "$DATA/only-shfmt.sh"
assert_exit_code "a shellcheck-only violation fails" 1 "$LINT" "$DATA/only-shellcheck.sh"
assert_exit_code "a semgrep-only violation fails" 1 "$LINT" "$DATA/only-semgrep.sh"

leak="$WORK/only-gitleaks.sh"
half_a="ghp_"
half_b="0123456789abcdefghijklmnopqrstuvwxyz"
printf '#!/usr/bin/env bash\nset -euo pipefail\nexport TOKEN="%s%s"\n' \
  "$half_a" "$half_b" >"$leak"
assert_exit_code "a gitleaks-only violation fails" 1 "$LINT" "$leak"

assert_exit_code "no arguments is a usage error" 2 "$LINT"

# The status that keeps "nothing was checked" from looking like "nothing was
# found". PATH is emptied rather than shadowed, which is why lint-bash.sh's
# preflight has to run before the script touches dirname or pwd.
empty_bin="$WORK/empty-bin"
mkdir -p "$empty_bin"
assert_exit_code "a missing tool is exit 3, not a finding" 3 \
  env PATH="$empty_bin" "$BASH" "$LINT" "$DATA/good.sh"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
