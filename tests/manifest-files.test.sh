#!/usr/bin/env bash
# Verifies the plugin and marketplace manifests are valid JSON and declare
# the plugin name the command namespace depends on.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly REPO_ROOT="$SCRIPT_DIR/.."
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

echo "Testing plugin manifests"

assert_eq "plugin name is ccg" "ccg" \
  "$(jq -r .name "$REPO_ROOT/.claude-plugin/plugin.json")"
assert_eq "marketplace lists the ccg plugin" "ccg" \
  "$(jq -r '.plugins[0].name' "$REPO_ROOT/.claude-plugin/marketplace.json")"
assert_eq "marketplace sources the repo root" "./" \
  "$(jq -r '.plugins[0].source' "$REPO_ROOT/.claude-plugin/marketplace.json")"

finish_tests
