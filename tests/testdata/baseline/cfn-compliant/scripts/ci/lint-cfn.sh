#!/usr/bin/env bash
# Lints CloudFormation templates: cfn-lint (correctness against the AWS
# resource schemas) and cfn-nag (security misconfigurations). Exits non-zero
# if either tool reports anything on any of the given files.
#
# Usage: scripts/ci/lint-cfn.sh template.yaml [template.yaml ...]
#
# Exit: 0 clean, 1 findings, 2 usage error, 3 the configured lint could not be
# run. 3 is its own status because "nothing was checked" and "nothing was
# found" must never look alike to whatever is reading the exit code, and there
# are two ways to reach it here: a tool that is not installed, and a missing
# .cfnlintrc. The second one matters more than it looks — measured on cfn-lint
# 1.53.3, `cfn-lint --config-file <path that does not exist>` prints nothing
# and exits 0, so without this guard a repository that lost its .cfnlintrc
# would be linted against cfn-lint's default region list and told it was
# clean.
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <template.yaml> [template.yaml ...]" >&2
  exit 2
fi

# The preflight runs before anything external — including `dirname` below — so
# this script can report a bare machine using only shell builtins.
missing=()
for tool in cfn-lint cfn_nag_scan; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "lint-cfn.sh: not installed: ${missing[*]}" >&2
  echo "lint-cfn.sh: nothing was checked. This is a finding about this machine, not about the templates." >&2
  exit 3
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly REPO_ROOT

if [ ! -f "$REPO_ROOT/.cfnlintrc" ]; then
  echo "lint-cfn.sh: no .cfnlintrc at $REPO_ROOT" >&2
  echo "lint-cfn.sh: nothing was checked against this repository's target regions." >&2
  exit 3
fi

status=0

echo "== cfn-lint =="
# cfn-lint's exit status is a bit field OR-ed together — 2 error, 4 warning,
# 8 informational, 32 a configuration problem such as an unsupported region —
# so every finding, including a warning-only run, is non-zero and `|| status=1`
# catches all of them. Measured on 1.53.3: an unknown resource property exits
# 2 and an unused parameter exits 4.
#
# One invocation over the whole list rather than one per file, which is what
# the tool is built for; splitting the list changes no verdict, because
# cfn-lint resolves no cross-file reference (a local nested-stack TemplateURL
# raises W3002 whether or not the child template is in the same invocation).
# That measurement is also why the pre-commit hook this baseline ships does
# NOT set `require_serial`.
cfn-lint --config-file "$REPO_ROOT/.cfnlintrc" "$@" || status=1

echo "== cfn-nag =="
# --fail-on-warnings is what makes this leg a gate rather than a report, and
# it is the exact analogue of `semgrep scan --error` in the bash stack.
# Measured on cfn-nag 0.8.10 against testdata/cfn/only-cfn-nag.yaml, whose
# only finding is a W rule: `cfn_nag_scan --input-path` exits 0 and
# `cfn_nag_scan --fail-on-warnings --input-path` exits 1.
#
# cfn_nag_scan's status is the NUMBER of violations rather than a plain 1 —
# testdata/cfn/bad.yaml exits 3 — so it is normalised to 1 here instead of
# being propagated. One file per invocation because --input-path takes one
# path.
for file in "$@"; do
  cfn_nag_scan --fail-on-warnings --input-path "$file" || status=1
done

exit "$status"
