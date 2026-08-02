#!/usr/bin/env bash
# Fixture: passes every tool scripts/ci/lint-bash.sh runs.
set -euo pipefail

print_greeting() {
  local name="$1"
  echo "Hello, ${name}!"
}

print_greeting "World"
