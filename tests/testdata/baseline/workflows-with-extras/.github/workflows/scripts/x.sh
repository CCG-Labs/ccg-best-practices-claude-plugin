#!/usr/bin/env bash
# Colocated helper script — nested under .github/workflows/, not itself a
# workflow. GitHub never runs it directly, and it must not be scanned as if
# it were one. Intentionally has no top-level `permissions:` line, an
# unpinned `uses: actions/checkout@v1` in this comment, and mentions
# AWS_ACCESS_KEY_ID here to prove the quality.* rules ignore it.
set -euo pipefail
echo "helper script, not a workflow"
