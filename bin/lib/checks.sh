#!/usr/bin/env bash
# Check execution for ccg-audit. Sourced, not executed.
#
# Provides:
#   run_check <rule_json> <repo_dir> <owner_repo>
#     → {"status":"pass|fail|skip|manual|error","detail":"..."}

_ccg_emit() {
  jq -cn --arg s "$1" --arg d "$2" '{status: $s, detail: $d}'
}

_ccg_check_file_exists() {
  local rule="$1" repo="$2" path
  path="$(jq -r '.check.path' <<<"$rule")"
  if [ -e "$repo/$path" ]; then
    _ccg_emit pass "$path exists"
  else
    _ccg_emit fail "$path is missing"
  fi
}

_ccg_check_file_matches() {
  local rule="$1" repo="$2" path pattern query expect actual
  path="$(jq -r '.check.path' <<<"$rule")"
  if [ ! -f "$repo/$path" ]; then
    _ccg_emit fail "$path is missing"
    return 0
  fi

  pattern="$(jq -r '.check.pattern // ""' <<<"$rule")"
  if [ -n "$pattern" ]; then
    if grep -Eq -- "$pattern" "$repo/$path"; then
      _ccg_emit pass "$path matches /$pattern/"
    else
      _ccg_emit fail "$path does not match /$pattern/"
    fi
    return 0
  fi

  query="$(jq -r '.check.query // ""' <<<"$rule")"
  if [ -z "$query" ]; then
    _ccg_emit error "file_matches needs either pattern or query"
    return 0
  fi
  expect="$(jq -r '.check.expect // ""' <<<"$rule")"

  case "$path" in
    *.json) actual="$(jq -r "$query" "$repo/$path" 2>/dev/null || echo '<query error>')" ;;
    *) actual="$(yq -r "$query" "$repo/$path" 2>/dev/null || echo '<query error>')" ;;
  esac

  if [ "$actual" = "$expect" ]; then
    _ccg_emit pass "$path: $query is $expect"
  else
    _ccg_emit fail "$path: $query is $actual, want $expect"
  fi
}

run_check() {
  # slug: consumed by _ccg_check_gh_api in the next task
  # shellcheck disable=SC2034
  local rule="$1" repo="$2" slug="$3" type
  type="$(jq -r '.check.type // "<missing>"' <<<"$rule")"
  case "$type" in
    file_exists) _ccg_check_file_exists "$rule" "$repo" ;;
    file_matches) _ccg_check_file_matches "$rule" "$repo" ;;
    *) _ccg_emit error "unknown check type: $type" ;;
  esac
}
