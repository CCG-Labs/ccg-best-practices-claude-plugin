#!/usr/bin/env bash
# Runs every *.test.sh in tests/ and reports an aggregate result.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
failed=0

for test_file in "$SCRIPT_DIR"/*.test.sh; do
  echo "=== $(basename "$test_file") ==="
  if ! bash "$test_file"; then
    failed=$((failed + 1))
  fi
  echo ""
done

if [ "$failed" -gt 0 ]; then
  echo "$failed test file(s) failed"
  exit 1
fi
echo "All test files passed"
