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

# .ccgignore support. The two fixtures below hold byte-identical sample/
# trees (a CloudFormation template and a shell script) plus a main.py at the
# root; only "ignored" carries a .ccgignore naming sample/. The control
# fixture is what makes the ignored one discriminating: without it, an
# assertion of "python" could not tell "the prune worked" apart from "these
# files never detected anything in the first place".
assert_eq "a repo with no .ccgignore is unaffected" "bash
cloudformation
python" "$(detect_stacks "$DATA/noignore")"
assert_eq ".ccgignore prunes its entries from detection" "python" \
  "$(detect_stacks "$DATA/ignored")"

# This project's own .ccgignore. tests/testdata/detect/cfn/template.yaml is
# the sole reason this repo used to self-detect as a CloudFormation repo,
# which would make the CI self-audit demand cfn-lint config for a repo with
# zero CloudFormation once plan 2 lands baseline/stacks/cloudformation.yaml.
assert_eq "this repo does not self-detect cloudformation from fixture data" "" \
  "$(detect_stacks "$SCRIPT_DIR/.." | grep -x cloudformation || true)"
assert_eq "this repo still detects the bash stack it really is" "bash" \
  "$(detect_stacks "$SCRIPT_DIR/.." | grep -x bash || true)"

finish_tests
