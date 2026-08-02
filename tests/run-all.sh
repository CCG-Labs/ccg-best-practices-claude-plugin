#!/usr/bin/env bash
# Runs every *.test.sh in tests/ and reports an aggregate result.
#
# The files run CONCURRENTLY. Every one of them is self-contained: each makes
# its own `mktemp -d` scratch directory, and none writes anywhere under
# tests/testdata, so there is no shared state to race over. What there is, is
# a suite dominated by two files that spend most of a minute each waiting on
# ccg-audit, which leaves the other seven and the rest of the machine idle.
#
# Output is buffered per file and printed in glob order once each file has
# finished, so a parallel run reads exactly like a serial one. Nine files
# interleaving their PASS lines live would cost more than the wait saves, and
# a nondeterministic transcript is a poor thing to diff a regression against.
# stderr is folded into the same buffer, which is an improvement on the serial
# form: a warning now appears under the file that produced it rather than
# wherever the terminal happened to be.
#
# Only `*.test.sh` is executed. tests/helpers.sh and tests/lib/*.sh are
# sourced by the files that need them and must never be run on their own.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
OUT_DIR="$(mktemp -d)"
readonly OUT_DIR
trap 'rm -rf "$OUT_DIR"' EXIT # nosemgrep: rm-rf-unguarded-variable -- the path is a readonly mktemp -d, set before this line

names=()
declare -A pids
for test_file in "$SCRIPT_DIR"/*.test.sh; do
  name="$(basename "$test_file")"
  names+=("$name")
  bash "$test_file" >"$OUT_DIR/$name.out" 2>&1 &
  pids["$name"]=$!
done

failed=0
for name in "${names[@]}"; do
  if ! wait "${pids[$name]}"; then
    failed=$((failed + 1))
  fi
  echo "=== $name ==="
  cat "$OUT_DIR/$name.out"
  echo ""
done

if [ "$failed" -gt 0 ]; then
  echo "$failed test file(s) failed"
  exit 1
fi
echo "All test files passed"
