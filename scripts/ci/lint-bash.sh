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
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <file.sh> [file.sh ...]" >&2
  exit 2
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly REPO_ROOT
status=0

echo "== shfmt (format check) =="
shfmt -d "$@" || status=1

echo "== shellcheck =="
shellcheck "$@" || status=1

echo "== semgrep (house policy) =="
# --metrics=off as well as --disable-version-check: without it semgrep posts
# usage telemetry, so a lint run reaches the network on a machine that may
# have no route to it, and the failure looks like a policy finding.
semgrep scan --config "$REPO_ROOT/.semgrep.yml" --quiet --disable-version-check \
  --metrics=off "$@" || status=1

echo "== gitleaks (secrets) =="
for file in "$@"; do
  gitleaks detect --no-git --source "$file" --no-banner --exit-code 1 || status=1
done

exit "$status"
