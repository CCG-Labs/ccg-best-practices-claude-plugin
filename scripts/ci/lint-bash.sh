#!/usr/bin/env bash
# Lints Bash files: shfmt (format check), ShellCheck (bugs), Semgrep (house
# policy rules), gitleaks (secrets). Exits non-zero if any tool reports an
# issue on any of the given files.
#
# shfmt is invoked with NO formatting flags on purpose, so it reads the
# repository's .editorconfig. That is what keeps one declaration of the
# format — the [*.sh] section this baseline requires — driving editors, the
# pre-commit hook and CI alike. Passing -i/-ci here would make shfmt ignore
# .editorconfig entirely and give contributors an editor that disagrees with
# the gate.
#
# Usage: scripts/ci/lint-bash.sh file1.sh [file2.sh ...]
#
# Exit: 0 clean, 1 findings, 2 usage error, 3 a required tool is not installed.
# 3 is its own status because "nothing was checked" and "nothing was found"
# must never look alike to whatever is reading the exit code. Running the
# tools and letting each one exit 127 would report `command not found` as if
# it were a policy violation, and a run that quietly skipped a missing tool
# would be the vacuous-green failure this baseline exists to prevent.
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <file.sh> [file.sh ...]" >&2
  exit 2
fi

# The preflight runs before anything external, so this script can report a
# bare environment using only shell builtins.
missing=()
for tool in shfmt shellcheck semgrep gitleaks; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "lint-bash.sh: not installed: ${missing[*]}" >&2
  echo "lint-bash.sh: nothing was checked. This is a finding about this machine, not about the files." >&2
  exit 3
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly REPO_ROOT
status=0

echo "== shfmt (format check) =="
shfmt -d "$@" || status=1

echo "== shellcheck =="
shellcheck "$@" || status=1

echo "== semgrep (house policy) =="
# --error is what makes this leg a gate rather than a report. `semgrep scan`
# exits 0 when it finds things — findings are printed, marked "Blocking",
# and the status is still 0 — so without it `|| status=1` never fired and
# all seven house rules were decorative. Measured on semgrep 1.172.0: a file
# that pipes a downloaded installer straight into a shell scored a clean run.
#
# --metrics=off as well as --disable-version-check: without it semgrep posts
# usage telemetry, so a lint run reaches the network on a machine that may
# have no route to it, and the failure looks like a policy finding.
semgrep scan --config "$REPO_ROOT/.semgrep.yml" --quiet --disable-version-check \
  --metrics=off --error "$@" || status=1

echo "== gitleaks (secrets) =="
for file in "$@"; do
  gitleaks detect --no-git --source "$file" --no-banner --exit-code 1 || status=1
done

exit "$status"
