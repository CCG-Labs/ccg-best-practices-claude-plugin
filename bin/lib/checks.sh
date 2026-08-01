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
  # A missing target is a finding, not an engine error — and it is answered
  # before the pattern/query test below, which is why a rule that asserts
  # nothing cannot be caught here: it reads as a plain "fail" whenever its
  # target happens to be absent. validate_rules rejects that shape when the
  # manifest loads.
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
  # Defense in depth: validate_rules requires exactly one of pattern and
  # query, so no rule loaded from a manifest reaches this branch.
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

_ccg_check_command() {
  local rule="$1" repo="$2" cmd expect_exit expect out rc=0
  cmd="$(jq -r '.check.cmd' <<<"$rule")"
  expect_exit="$(jq -r '.check.expect_exit // 0' <<<"$rule")"
  expect="$(jq -r '.check.expect // ""' <<<"$rule")"

  out="$(cd "$repo" && bash -c "$cmd" 2>&1)" || rc=$?

  if [ "$rc" -ne "$expect_exit" ]; then
    _ccg_emit fail "exit $rc, want $expect_exit: ${out:0:200}"
    return 0
  fi
  if [ -n "$expect" ] && [ "$out" != "$expect" ]; then
    _ccg_emit fail "output '${out:0:200}', want '$expect'"
    return 0
  fi
  _ccg_emit pass "command succeeded"
}

_ccg_check_gh_api() {
  local rule="$1" slug="$2" path query expect actual rc=0

  if [ "${CCG_OFFLINE:-0}" = "1" ]; then
    _ccg_emit skip "offline mode"
    return 0
  fi
  if [ -z "$slug" ]; then
    _ccg_emit skip "no github remote"
    return 0
  fi

  path="$(jq -r '.check.path' <<<"$rule")"
  path="${path//\{owner_repo\}/$slug}"
  query="$(jq -r '.check.jq // "."' <<<"$rule")"
  expect="$(jq -r '.check.expect // ""' <<<"$rule")"

  actual="$(gh api "$path" --jq "$query" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    _ccg_emit fail "gh api $path failed (exit $rc)"
    return 0
  fi
  if [ "$actual" = "$expect" ]; then
    _ccg_emit pass "$query is $expect"
  else
    _ccg_emit fail "$query is $actual, want $expect"
  fi
}

_ccg_check_manual() {
  local rule="$1" reference
  reference="$(jq -r '.check.reference // "see references/"' <<<"$rule")"
  _ccg_emit manual "$reference"
}

run_check() {
  local rule="$1" repo="$2" slug="$3" type
  type="$(jq -r '.check.type // "<missing>"' <<<"$rule")"
  case "$type" in
    file_exists) _ccg_check_file_exists "$rule" "$repo" ;;
    file_matches) _ccg_check_file_matches "$rule" "$repo" ;;
    command) _ccg_check_command "$rule" "$repo" ;;
    gh_api) _ccg_check_gh_api "$rule" "$slug" ;;
    manual) _ccg_check_manual "$rule" ;;
    *) _ccg_emit error "unknown check type: $type" ;;
  esac
}
