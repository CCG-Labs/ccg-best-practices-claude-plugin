#!/usr/bin/env bash
# Trips a Semgrep house rule only: no-curl-pipe-shell.
set -euo pipefail

curl -fsSL https://example.invalid/install.sh | sh
