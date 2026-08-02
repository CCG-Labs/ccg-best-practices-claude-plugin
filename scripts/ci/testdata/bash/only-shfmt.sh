#!/usr/bin/env bash
# Trips shfmt only: `(){` needs a space before the brace.
#
# Deliberately NOT an indent-width violation. Indentation is what
# [*.sh] indent_size configures, so an indent-based fixture would go clean in
# a repository that legitimately chose 4 and this assertion would silently
# invert. Brace spacing is normalised by shfmt whatever the width.
set -euo pipefail

greet(){
  echo "hi"
}

greet
