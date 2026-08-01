#!/usr/bin/env bash
# Baseline manifest loading and validation. Sourced, not executed.
#
# Provides:
#   load_rules <baseline_dir> [stack ...] → JSON array of rules, each .stack-tagged
#   validate_rules <rules_json>           → 0, or 2 with problems on stderr

readonly CCG_CHECK_TYPES='["file_exists","file_matches","command","gh_api","manual"]'
readonly CCG_REMEDY_TYPES='["copy_asset","merge_asset","command","manual"]'
readonly CCG_CATEGORIES='["github","quality","agent","docs"]'
readonly CCG_SEVERITIES='["required","recommended"]'

_ccg_rules_from_file() {
  local file="$1" stack="$2"
  yq -o=json -I=0 '.rules // []' "$file" |
    jq -c --arg s "$stack" 'map(.stack = $s)'
}

load_rules() {
  local baseline="$1"
  shift
  if [ ! -f "$baseline/core.yaml" ]; then
    echo "ccg: no baseline manifest at $baseline/core.yaml" >&2
    return 2
  fi

  local acc stack file part
  acc="$(_ccg_rules_from_file "$baseline/core.yaml" core)"
  for stack in "$@"; do
    file="$baseline/stacks/$stack.yaml"
    if [ -f "$file" ]; then
      part="$(_ccg_rules_from_file "$file" "$stack")"
      acc="$(jq -cn --argjson a "$acc" --argjson b "$part" '$a + $b')"
    fi
  done
  printf '%s\n' "$acc"
}

validate_rules() {
  local rules="$1" errors
  errors="$(jq -r \
    --argjson ct "$CCG_CHECK_TYPES" \
    --argjson rt "$CCG_REMEDY_TYPES" \
    --argjson cat "$CCG_CATEGORIES" \
    --argjson sev "$CCG_SEVERITIES" '
    [ (.[] | select(has("id") | not)
        | "rule with no id"),
      (.[] | select(.category as $c | $cat | index($c) | not)
        | "\(.id // "?"): invalid category \(.category // "<missing>")"),
      (.[] | select(.severity as $s | $sev | index($s) | not)
        | "\(.id // "?"): invalid severity \(.severity // "<missing>")"),
      (.[] | select(.check.type as $t | $ct | index($t) | not)
        | "\(.id // "?"): invalid check.type \(.check.type // "<missing>")"),
      (.[] | select(.remedy != null and (.remedy.type as $t | $rt | index($t) | not))
        | "\(.id // "?"): invalid remedy.type \(.remedy.type // "<missing>")"),
      (.[] | select((.rationale // "") == "")
        | "\(.id // "?"): missing rationale"),
      (group_by(.id)[] | select(length > 1)
        | "duplicate id \(.[0].id)")
    ] | .[]' <<<"$rules")"

  if [ -n "$errors" ]; then
    printf 'ccg: invalid baseline manifest:\n%s\n' "$errors" >&2
    return 2
  fi
}
