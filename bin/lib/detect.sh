#!/usr/bin/env bash
# Stack detection for ccg-audit. Sourced, not executed.
#
# Provides:
#   detect_stacks <repo_dir>  → one stack name per line, sorted and deduplicated

# Prints matching file paths, pruning vendored and generated directories.
# Without the prune list a single dependency shipping a .sh file would make
# every Node repo detect as a Bash repo.
_ccg_find() {
  local repo="$1" glob="$2"
  find "$repo" \
    \( -path '*/node_modules' -o -path '*/vendor' -o -path '*/.git' \
    -o -path '*/.venv' -o -path '*/dist' -o -path '*/build' \) -prune -o \
    -type f -name "$glob" -print
}

_ccg_has_files() {
  local found
  found="$(_ccg_find "$1" "$2" | head -n 1)"
  if [ -n "$found" ]; then
    return 0
  else
    return 1
  fi
}

_ccg_is_cloudformation() {
  local repo="$1" file
  if [ -d "$repo/cloudformation" ] || [ -d "$repo/infrastructure" ]; then
    return 0
  fi
  while IFS= read -r file; do
    if grep -qE '^[[:space:]]*AWSTemplateFormatVersion' "$file"; then
      return 0
    fi
  done < <(_ccg_find "$repo" '*.y*ml')
  return 1
}

detect_stacks() {
  local repo="$1"
  {
    if [ -f "$repo/package.json" ]; then echo typescript; fi
    if [ -f "$repo/pyproject.toml" ] || _ccg_has_files "$repo" '*.py'; then echo python; fi
    if _ccg_has_files "$repo" '*.sh'; then echo bash; fi
    if _ccg_is_cloudformation "$repo"; then echo cloudformation; fi
  } | sort -u
}
