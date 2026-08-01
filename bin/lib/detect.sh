#!/usr/bin/env bash
# Stack detection for ccg-audit. Sourced, not executed.
#
# Provides:
#   detect_stacks <repo_dir>  → one stack name per line, sorted and deduplicated

# Directories that are vendored or generated everywhere they appear.
# Without this list a single dependency shipping a .sh file would make every
# Node repo detect as a Bash repo.
readonly CCG_PRUNE_DIRS='node_modules vendor .git .venv dist build'

# Prints one repo-relative path prefix per line from a .ccgignore at the repo
# root, skipping blank lines and "#" comments and trimming surrounding
# whitespace, a leading "./", and trailing slashes. A repo with no .ccgignore
# prints nothing, so it behaves exactly as it did before this file existed.
#
# The hardcoded list above cannot cover fixture data: a repo that keeps
# sample CloudFormation templates or shell scripts under tests/ is not a
# CloudFormation or Bash repo, but nothing in the tree distinguishes fixture
# data from production source. .ccgignore is how a repo says so.
_ccg_ignore_paths() {
  local repo="$1" line
  [ -f "$repo/.ccgignore" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    line="${line#./}"
    while [ -n "$line" ] && [ "${line%/}" != "$line" ]; do
      line="${line%/}"
    done
    # An absolute entry can never match find's output, which is always
    # rooted at $repo; rejecting it here keeps a typo from looking effective.
    case "$line" in "" | /*) continue ;; esac
    printf '%s\n' "$line"
  done <"$repo/.ccgignore"
}

# Prints matching file paths, pruning vendored and generated directories plus
# anything named in the repo's .ccgignore.
_ccg_find() {
  local repo="$1" glob="$2" dir entry
  local -a prune=()
  # shellcheck disable=SC2086 # deliberate word splitting of the prune list
  for dir in $CCG_PRUNE_DIRS; do
    prune+=(-o -path "*/$dir")
  done
  while IFS= read -r entry; do
    prune+=(-o -path "${repo%/}/$entry")
  done < <(_ccg_ignore_paths "$repo")
  # "${prune[@]:1}" drops the leading -o that every element carries so the
  # list can be built uniformly.
  find "$repo" \( "${prune[@]:1}" \) -prune -o -type f -name "$glob" -print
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
