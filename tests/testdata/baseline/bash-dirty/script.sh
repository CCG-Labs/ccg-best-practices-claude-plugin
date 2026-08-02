#!/usr/bin/env bash
# Deliberately not shellcheck-clean: $1 is unquoted (SC2086) and the
# undefined variable below is SC2154. Drives bash.shellcheck-clean to a fail.
cd $1
echo $undefined_var
