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
assert_eq "node_modules contents are ignored" "" "$(detect_stacks "$DATA/noisy")"

finish_tests
