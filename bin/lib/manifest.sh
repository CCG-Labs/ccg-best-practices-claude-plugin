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
# The tables cover presence; file_matches also needs a one-of rule, applied
# separately below. Its assertion lives in pattern or query, and the run
# time cannot police that for itself: _ccg_check_file_matches answers "fail"
# for a missing target before it ever reaches the pattern/query test, so a
# rule with neither — pointed at a file that is legitimately absent — scored
# a plausible "fail" and the audit exited 0 on a rule that asserts nothing.
readonly CCG_CHECK_SCHEMA='{
  "file_exists":  {"required": ["path"], "optional": []},
  "file_matches": {"required": ["path"], "optional": ["pattern", "query", "expect"]},
  "command":      {"required": ["cmd"],  "optional": ["expect", "expect_exit"]},
  "gh_api":       {"required": ["path"], "optional": ["jq", "expect"]},
  "manual":       {"required": [],       "optional": ["reference"]}
}'
readonly CCG_REMEDY_SCHEMA='{
  "copy_asset":  {"required": ["src", "dest"], "optional": []},
  "merge_asset": {"required": ["src", "dest"], "optional": ["strategy", "path", "key", "subkeys"]},
  "command":     {"required": ["cmd"],         "optional": []},
  "manual":      {"required": ["text"],        "optional": []}
}'
readonly CCG_RULE_KEYS='["id","category","severity","applies_when","check","remedy","rationale","stack"]'
readonly CCG_APPLIES_WHEN_KEYS='["remote","path_exists","path_absent","visibility","online"]'
readonly CCG_MERGE_STRATEGIES='["deep_merge","append_unique"]'
readonly CCG_REMOTES='["github"]'
readonly CCG_VISIBILITIES='["public","private"]'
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
    --argjson vis "$CCG_VISIBILITIES" \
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

    # file_matches asserts with a regex or with a query, never both and
    # never neither. Both are rejected as ambiguous rather than resolved by
    # the pattern-wins precedence the run time happens to have: the loser is
    # dropped in silence along with its expect, and no rule needs both.
    # A query is meaningless without an expect to compare against: the run
    # time defaults it to "", which passes whenever the query happens to
    # produce nothing, so expect must be written out. `expect: ""` is how a
    # rule says it means exactly that. On the pattern path expect is never
    # read at all, so carrying one there is an author error.
    def file_matches_errors($id; $c):
      (filled($c; "pattern")) as $p
      | (filled($c; "query")) as $q
      | ( select(($p or $q) | not)
          | "\($id): check requires exactly one of pattern or query" ),
        ( select($p and $q)
          | "\($id): check.pattern and check.query are mutually exclusive" ),
        ( select($q and ($c | has("expect") | not))
          | "\($id): check.expect is required with check.query" ),
        ( select($p and ($q | not) and ($c | has("expect")))
          | "\($id): check.expect has no effect with check.pattern" );

    def check_errors($id):
      .check as $c
      | if ($c | type) != "object" then
          "\($id): check must be a mapping, not \($c | type)"
        elif ($cs | has($c.type | tostring) | not) then
          "\($id): invalid check.type \($c.type // "<missing>")"
        else
          field_errors($id; "check"; $c; $cs[$c.type]),
          (select($c.type == "file_matches") | file_matches_errors($id; $c))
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
                | "\($id): remedy.path is required for the append_unique strategy" ),
              # subkeys names the identity field for each array nested inside a
              # matched element, so it only means anything to append_unique.
              # Carried on a deep_merge it would be read by nothing at all,
              # which is the silent-typo shape every other check here exists
              # to reject.
              ( select(($m | has("subkeys"))
                       and (($m.strategy // "deep_merge") != "append_unique"))
                | "\($id): remedy.subkeys has no effect without the append_unique strategy" ),
              ( select(($m | has("subkeys"))
                       and ((($m.subkeys | type) != "object")
                            or (($m.subkeys | to_entries
                                 | all(((.value | type) == "string") and (.value != ""))) | not)))
                | "\($id): remedy.subkeys must be a mapping of field path to identity field" ) )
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
            | "\($id): invalid applies_when.remote \($a.remote)" ),
          ( select(($a | has("visibility")) and ($vis | index($a.visibility) | not))
            | "\($id): invalid applies_when.visibility \($a.visibility)" ),
          # `online` has exactly one useful value. `online: false` would read
          # as "only run this offline", which nothing means, and the YAML
          # string "true" is a different value from the boolean the loader
          # produces — both are author errors, not preconditions.
          ( select(($a | has("online")) and ($a.online != true))
            | "\($id): applies_when.online must be true, not \($a.online | tojson)" )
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
