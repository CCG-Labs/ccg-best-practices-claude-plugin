#!/usr/bin/env bash
# Check execution for ccg-audit. Sourced, not executed.
#
# Provides:
#   run_check <rule_json> <repo_dir> <owner_repo>
#     → {"status":"pass|fail|skip|manual|error","detail":"..."}

_ccg_emit() {
  jq -cn --arg s "$1" --arg d "$2" '{status: $s, detail: $d}'
}

# Expands the two placeholders the engine resolves once per run — {owner_repo}
# from the `origin` remote, {default_branch} from the GitHub API — and prints
# the result.
#
# Returns 1 when the string wants {owner_repo} and this repo has no GitHub
# remote, and 2 when it wants {default_branch} and this run could not read
# one. Neither is expanded to a stand-in, and the caller must skip rather
# than run the check:
#
#   - An empty {owner_repo} asks GitHub about `repos//branches/...`, which
#     404s and reads as a finding about the repository rather than as "the
#     engine never learned which repository this is".
#   - An empty or guessed {default_branch} is worse. `main` is the guess
#     every one of these rules used to hard-code, and on a `master` repo it
#     produced two CI-blocking `required` failures asserting things about a
#     branch that does not exist. GET /repos/{o}/{r}/rules/branches/<missing>
#     answers `[]` with exit 0, exactly as an unprotected real branch does,
#     so nothing downstream can catch the guess.
_ccg_expand_placeholders() {
  local s="$1" slug="$2" branch="$3"
  case "$s" in
    *'{owner_repo}'*)
      [ -n "$slug" ] || return 1
      s="${s//\{owner_repo\}/$slug}"
      ;;
  esac
  case "$s" in
    *'{default_branch}'*)
      [ -n "$branch" ] || return 2
      s="${s//\{default_branch\}/$branch}"
      ;;
  esac
  printf '%s' "$s"
}

# The skip an unexpandable string earns, named by which value was missing.
_ccg_emit_unexpanded() {
  case "$1" in
    1) _ccg_emit skip "no github remote" ;;
    *) _ccg_emit skip "default branch unknown" ;;
  esac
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
  local rule="$1" repo="$2" slug="$3" branch="$4" cmd expect_exit expect out rc=0 erc=0
  cmd="$(jq -r '.check.cmd' <<<"$rule")"
  # A `command` check's cmd carries the same placeholders a `gh_api` check's
  # path does. The three branch rules are `command` checks precisely because
  # no single endpoint answers their question, so a placeholder that stopped
  # at `check.path` would reach none of the rules that need one.
  cmd="$(_ccg_expand_placeholders "$cmd" "$slug" "$branch")" || erc=$?
  if [ "$erc" -ne 0 ]; then
    _ccg_emit_unexpanded "$erc"
    return 0
  fi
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
  local rule="$1" slug="$2" branch="$3" path query expect actual rc=0 erc=0

  if [ "${CCG_OFFLINE:-0}" = "1" ]; then
    _ccg_emit skip "offline mode"
    return 0
  fi
  if [ -z "$slug" ]; then
    _ccg_emit skip "no github remote"
    return 0
  fi

  path="$(jq -r '.check.path' <<<"$rule")"
  # Before the call, not after: an unexpandable path must not be handed to
  # `gh`, where a 404 on `repos//...` would be reported as a fail.
  path="$(_ccg_expand_placeholders "$path" "$slug" "$branch")" || erc=$?
  if [ "$erc" -ne 0 ]; then
    _ccg_emit_unexpanded "$erc"
    return 0
  fi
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
  local rule="$1" repo="$2" slug="$3" branch="${4:-}" type
  type="$(jq -r '.check.type // "<missing>"' <<<"$rule")"
  case "$type" in
    file_exists) _ccg_check_file_exists "$rule" "$repo" ;;
    file_matches) _ccg_check_file_matches "$rule" "$repo" ;;
    command) _ccg_check_command "$rule" "$repo" "$slug" "$branch" ;;
    gh_api) _ccg_check_gh_api "$rule" "$slug" "$branch" ;;
    manual) _ccg_check_manual "$rule" ;;
    *) _ccg_emit error "unknown check type: $type" ;;
  esac
}
