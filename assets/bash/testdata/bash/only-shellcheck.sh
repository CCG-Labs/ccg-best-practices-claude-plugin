#!/usr/bin/env bash
# Trips ShellCheck only: SC2086, an unquoted expansion.
set -euo pipefail

target="$1"
cd $target
