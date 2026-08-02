#!/usr/bin/env bash
# Memoises ccg-audit runs within a single test file. Sourced, not executed,
# and it sets no shell options — the sourcing test file owns those.
#
# Why. A full audit costs about a second, and the suite asserts one rule's
# status per assertion against the same handful of fixtures.
# tests/baseline-core.test.sh alone ran 97 audits to make 103 assertions about
# twenty-two repositories. The report is the same every time; only the jq
# expression reading it differs.
#
# Provides:
#   cache_init <dir>                 where to keep the reports; call once
#   cached_audit <repo> [args...]    the JSON report, computed once per key
#   cached_status <repo> <rule-id>   one rule's status out of that report
#   cached_detail <repo> <rule-id>   one rule's detail out of that report
#   cache_reset                      drops every entry
#
# The store is a DIRECTORY, not an associative array, and that is the whole
# design. Every assertion in this suite spends a report inside `$( ... )`,
# which is a subshell: an in-memory cache populated there is discarded the
# moment the substitution closes, so a `declare -A` version of this file
# misses on literally every call while looking like it works. Measured — 97
# audits before, 97 after. A file written by a subshell outlives it.
#
# Requires the sourcing file to have set $AUDIT and $BASELINE. Extra args are
# appended after `--format json`, so `--baseline DIR` may be passed to
# override the default (ccg-audit's parser is last-wins) and lands in the key.
#
# Two things the caller must know:
#
#   1. The key is (repo, args) and NOTHING else. A call that varies the
#      ENVIRONMENT — GIT_CONFIG_GLOBAL, PATH, a stubbed gh — is not
#      distinguished from one that does not, so such a call must not come
#      through here. Run $AUDIT directly for those.
#   2. A fixture mutated mid-file leaves a stale entry behind, and a stale hit
#      is a false pass. Call cache_reset after any mutation.

_CCG_CACHE_DIR=""

# cache_init <dir>: creates the store. Pass a path inside the caller's own
# scratch directory so its existing EXIT trap cleans this up too — a trap set
# here would be silently replaced by the `trap ... EXIT` every test file
# installs after sourcing.
cache_init() {
  _CCG_CACHE_DIR="$1"
  mkdir -p "$_CCG_CACHE_DIR"
}

# cached_audit <repo> [extra ccg-audit args...]
#
# The `|| true` is load-bearing. ccg-audit exits 1 whenever a required rule
# fails, which it does on most fixtures here, and callers assign the result —
# under the caller's `set -e` an unguarded command substitution aborts the
# whole test file silently, before a single assertion runs. That bug has
# shipped three times in this project.
#
# The report is written to a temporary file and moved into place, so an audit
# killed midway leaves no half-written entry to be served as a hit.
cached_audit() {
  local repo="$1"
  shift
  if [ -z "$_CCG_CACHE_DIR" ]; then
    echo "audit-cache: cache_init was never called" >&2
    return 1
  fi
  local key entry
  key="$(printf '%s\0' "$repo" "$@" | sha256sum | cut -d' ' -f1)"
  entry="$_CCG_CACHE_DIR/$key"
  if [ ! -f "$entry" ]; then
    "$AUDIT" --repo "$repo" --baseline "$BASELINE" --offline --format json \
      "$@" >"$entry.part" 2>/dev/null || true
    mv "$entry.part" "$entry"
  fi
  cat "$entry"
}

# cached_status <repo> <rule-id> [extra ccg-audit args...]
cached_status() {
  local repo="$1" id="$2"
  shift 2
  cached_audit "$repo" "$@" | jq -r --arg id "$id" '.results[] | select(.id == $id) | .status'
}

# cached_detail <repo> <rule-id> [extra ccg-audit args...]
cached_detail() {
  local repo="$1" id="$2"
  shift 2
  cached_audit "$repo" "$@" | jq -r --arg id "$id" '.results[] | select(.id == $id) | .detail'
}

# Drops every entry. Deliberately global rather than per-repo: a reset that
# takes an argument is a reset that can be given the wrong one, and the cost
# of over-clearing is one re-run audit, while the cost of under-clearing is an
# assertion passing against a repository state that no longer exists.
cache_reset() {
  [ -n "$_CCG_CACHE_DIR" ] || return 0
  rm -rf "${_CCG_CACHE_DIR:?}" # nosemgrep: rm-rf-unguarded-variable -- :? already makes an empty or unset value a hard error
  mkdir -p "$_CCG_CACHE_DIR"
}
