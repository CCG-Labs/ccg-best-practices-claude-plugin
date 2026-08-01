#!/usr/bin/env bash
# Baseline manifest loading and validation. Sourced, not executed.
#
# Provides:
#   load_rules <baseline_dir> [stack ...] → JSON array of rules, each .stack-tagged
#   validate_rules <rules_json>           → 0, or 2 with problems on stderr

# The normative rule schema, mirrored in prose in baseline/SCHEMA.md. These
# tables are the single source of truth for which check and remedy types
# exist and which keys each one accepts: "required" fields must be present
# and non-empty, "optional" ones may appear, and anything else is a typo.
#
# Enforcing them matters more than it looks. Without the required-field
# table, `check: {type: file_exists, path: ""}` scored "pass", a file_exists
# with no path at all scored "fail", a command check with no cmd ran
# `bash -c "null"`, and a copy_asset with no dest created a file named
# "null" and reported success — every miss produced a plausible result
# instead of an error, so a typo'd key in a hand-written rule yielded a
# silently green rule.
#
# file_matches deliberately does not require pattern or query here: that
# rule is enforced at run time, where it surfaces as a check "error" and
# exits 2. Keeping it there preserves the engine's only live exercise of
# the error-status path.
readonly CCG_CHECK_SCHEMA='{
  "file_exists":  {"required": ["path"], "optional": []},
  "file_matches": {"required": ["path"], "optional": ["pattern", "query", "expect"]},
  "command":      {"required": ["cmd"],  "optional": ["expect", "expect_exit"]},
  "gh_api":       {"required": ["path"], "optional": ["jq", "expect"]},
  "manual":       {"required": [],       "optional": ["reference"]}
}'
readonly CCG_REMEDY_SCHEMA='{
  "copy_asset":  {"required": ["src", "dest"], "optional": []},
  "merge_asset": {"required": ["src", "dest"], "optional": ["strategy", "path", "key"]},
  "command":     {"required": ["cmd"],         "optional": []},
  "manual":      {"required": ["text"],        "optional": []}
}'
readonly CCG_RULE_KEYS='["id","category","severity","applies_when","check","remedy","rationale","stack"]'
readonly CCG_APPLIES_WHEN_KEYS='["remote","path_exists","path_absent"]'
readonly CCG_MERGE_STRATEGIES='["deep_merge","append_unique"]'
readonly CCG_REMOTES='["github"]'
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
    --argjson cs "$CCG_CHECK_SCHEMA" \
    --argjson rs "$CCG_REMEDY_SCHEMA" \
    --argjson rk "$CCG_RULE_KEYS" \
    --argjson aw "$CCG_APPLIES_WHEN_KEYS" \
    --argjson ms "$CCG_MERGE_STRATEGIES" \
    --argjson rmt "$CCG_REMOTES" \
    --argjson cat "$CCG_CATEGORIES" \
    --argjson sev "$CCG_SEVERITIES" '
    # Present, not null, and — for strings — not empty. An empty string is
    # the failure mode that produced the worst result of all: a file_exists
    # with path "" resolved to the repo directory itself and scored "pass".
    def filled($o; $k):
      $o[$k] as $v | ($v != null) and (($v | type) != "string" or ($v != ""));

    def field_errors($id; $label; $obj; $schema):
      ( $schema.required[]
        | select(filled($obj; .) | not)
        | "\($id): \($label).\(.) is required and must be non-empty" ),
      ( ($obj | keys_unsorted[]) as $k
        | select(["type"] + $schema.required + $schema.optional | index($k) | not)
        | "\($id): unknown \($label) key \($k)" );

    def check_errors($id):
      .check as $c
      | if ($c | type) != "object" then
          "\($id): check must be a mapping, not \($c | type)"
        elif ($cs | has($c.type | tostring) | not) then
          "\($id): invalid check.type \($c.type // "<missing>")"
        else
          field_errors($id; "check"; $c; $cs[$c.type])
        end;

    def remedy_errors($id):
      .remedy as $m
      | if $m == null then empty
        elif ($m | type) != "object" then
          "\($id): remedy must be a mapping, not \($m | type)"
        elif ($rs | has($m.type | tostring) | not) then
          "\($id): invalid remedy.type \($m.type // "<missing>")"
        else
          field_errors($id; "remedy"; $m; $rs[$m.type]),
          ( select($m.type == "merge_asset")
            | ( select(($m | has("strategy")) and ($ms | index($m.strategy) | not))
                | "\($id): invalid remedy.strategy \($m.strategy)" ),
              ( select((($m.strategy // "deep_merge") == "append_unique")
                       and (filled($m; "path") | not))
                | "\($id): remedy.path is required for the append_unique strategy" ) )
        end;

    def applies_when_errors($id):
      .applies_when as $a
      | if $a == null then empty
        elif ($a | type) != "object" then
          "\($id): applies_when must be a mapping, not \($a | type)"
        else
          ( ($a | keys_unsorted[]) as $k
            | select($aw | index($k) | not)
            | "\($id): unknown applies_when key \($k)" ),
          ( select(($a | has("remote")) and ($rmt | index($a.remote) | not))
            | "\($id): invalid applies_when.remote \($a.remote)" )
        end;

    [ ( .[]
        | (.id // "?") as $id
        | ( select(has("id") | not) | "rule with no id" ),
          ( select(.category as $c | $cat | index($c) | not)
            | "\($id): invalid category \(.category // "<missing>")" ),
          ( select(.severity as $s | $sev | index($s) | not)
            | "\($id): invalid severity \(.severity // "<missing>")" ),
          ( select((.rationale // "") == "") | "\($id): missing rationale" ),
          ( (keys_unsorted[]) as $k
            | select($rk | index($k) | not)
            | "\($id): unknown rule key \($k)" ),
          check_errors($id),
          remedy_errors($id),
          applies_when_errors($id) ),
      ( group_by(.id)[] | select(length > 1) | "duplicate id \(.[0].id)" )
    ] | .[]' <<<"$rules")"

  if [ -n "$errors" ]; then
    printf 'ccg: invalid baseline manifest:\n%s\n' "$errors" >&2
    return 2
  fi
}
