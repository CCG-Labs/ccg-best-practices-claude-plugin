#!/usr/bin/env bash
# Tests bin/lib/detect.sh against fixture repos covering each stack,
# a mixed repo, and a repo whose only matches are inside node_modules.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly DATA="$SCRIPT_DIR/testdata/detect"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/detect.sh
source "$SCRIPT_DIR/../bin/lib/detect.sh"

echo "Testing detect_stacks"

assert_eq "empty repo detects nothing" "" "$(detect_stacks "$DATA/empty")"
assert_eq "package.json detects typescript" "typescript" "$(detect_stacks "$DATA/ts")"
assert_eq "pyproject.toml detects python" "python" "$(detect_stacks "$DATA/py")"
assert_eq "shell script detects bash" "bash" "$(detect_stacks "$DATA/bash")"
assert_eq "template detects cloudformation" "cloudformation" "$(detect_stacks "$DATA/cfn")"
assert_eq "mixed repo detects both, sorted" "bash
typescript" "$(detect_stacks "$DATA/mixed")"
# noisy repo has shell scripts in pruned dirs: node_modules, vendor, .venv, dist, build
# (.git is omitted to avoid confusing git tooling)
assert_eq "all vendored/generated dirs are ignored" "" "$(detect_stacks "$DATA/noisy")"
assert_eq "cloudformation/ directory detects cloudformation" "cloudformation" "$(detect_stacks "$DATA/cfn-dir-cf")"
assert_eq "infrastructure/ directory detects cloudformation" "cloudformation" "$(detect_stacks "$DATA/cfn-dir-infra")"

finish_tests
