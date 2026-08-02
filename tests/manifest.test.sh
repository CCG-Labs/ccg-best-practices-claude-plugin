#!/usr/bin/env bash
# Tests bin/lib/manifest.sh: rules load from core plus stack files, get
# tagged with their stack, and invalid manifests are rejected with a
# message naming every problem.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly BAD="$SCRIPT_DIR/testdata/baseline-bad"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/manifest.sh
source "$SCRIPT_DIR/../bin/lib/manifest.sh"

echo "Testing load_rules and validate_rules"

rules="$(load_rules "$BASELINE")"
# Compared against core.yaml's own declared rule count rather than a
# hardcoded literal: the literal drifted stale once already (2, then 7, now
# 8) as the baseline grew, and a fixed number here would need editing again
# on every future rule addition. Deriving it from the manifest is strictly
# stronger than either choice — it still catches a rule the loader silently
# drops, regardless of how many rules core.yaml declares in total.
core_rule_count="$(yq '.rules | length' "$BASELINE/core.yaml")"
assert_eq "core.yaml loads every rule it declares" "$core_rule_count" \
  "$(jq 'length' <<<"$rules")"
assert_eq "core rules are tagged core" "core" "$(jq -r '.[0].stack' <<<"$rules")"
assert_eq "first rule id" "docs.readme" "$(jq -r '.[0].id' <<<"$rules")"

assert_exit_code "valid rules validate" 0 validate_rules "$rules"
assert_exit_code "missing baseline dir returns 2" 2 load_rules "$SCRIPT_DIR/nope"

bad_rules="$(load_rules "$BAD")"
errors="$(validate_rules "$bad_rules" 2>&1 || true)"
assert_contains "bad category reported" "$errors" "bad.category"
assert_contains "bad severity reported" "$errors" "bad.severity"
assert_contains "bad check type reported" "$errors" "bad.checktype"
assert_contains "missing rationale reported" "$errors" "bad.norationale"
assert_contains "duplicate id reported" "$errors" "duplicate id bad.duplicate"
assert_exit_code "invalid rules return 2" 2 validate_rules "$bad_rules"

# Per-check-type required fields. Every one of these validated cleanly
# before and then produced a plausible pass/fail at run time, so a typo'd
# key in a hand-written rule yielded a silently green rule rather than a
# reported error.
assert_contains "file_exists with an empty path reported" "$errors" "bad.emptypath: check.path"
assert_contains "file_exists with no path reported" "$errors" "bad.nopath: check.path"
assert_contains "file_matches with no path reported" "$errors" "bad.nomatchpath: check.path"
assert_contains "command check with no cmd reported" "$errors" "bad.nocmd: check.cmd"
assert_contains "gh_api with no path reported" "$errors" "bad.noghpath: check.path"

# file_matches carries its assertion in pattern or query, so exactly one of
# them is required. Neither is the dangerous shape: the runtime answers
# "fail" for a missing target before it reaches the pattern/query test, so
# such a rule scores a plausible fail instead of erroring, and the audit can
# exit 0 on a rule that asserts nothing at all.
assert_contains "file_matches with neither pattern nor query reported" "$errors" \
  "bad.matchneither: check requires exactly one of pattern or query"
assert_contains "file_matches with both pattern and query reported" "$errors" \
  "bad.matchboth: check.pattern and check.query are mutually exclusive"
assert_contains "file_matches query with no expect reported" "$errors" \
  "bad.matchnoexpect: check.expect is required with check.query"
assert_contains "file_matches pattern with an ignored expect reported" "$errors" \
  "bad.matchpatternexpect: check.expect has no effect with check.pattern"

# Per-remedy-type required fields.
assert_contains "copy_asset with no dest reported" "$errors" "bad.nodest: remedy.dest"
assert_contains "merge_asset with no src reported" "$errors" "bad.nosrc: remedy.src"
assert_contains "manual remedy with no text reported" "$errors" "bad.nomanualtext: remedy.text"
assert_contains "unknown merge strategy reported" "$errors" "bad.strategy: invalid remedy.strategy"
assert_contains "append_unique with no path reported" "$errors" \
  "bad.appendnopath: remedy.path is required"
assert_contains "subkeys on a non-append_unique merge reported" "$errors" \
  "bad.subkeysstrategy: remedy.subkeys has no effect"
assert_contains "subkeys whose value is not a field name reported" "$errors" \
  "bad.subkeysshape: remedy.subkeys must be a mapping"

# ...and the shape the bash stack actually ships must validate, or the
# assertions above are satisfied by a rule that rejects everything.
subkey_rules='[{"id":"s.ok","category":"quality","severity":"required",
  "check":{"type":"file_exists","path":"X"},
  "remedy":{"type":"merge_asset","src":"a.yaml","dest":"b.yaml",
    "strategy":"append_unique","path":".repos","key":"repo","subkeys":{"hooks":"id"}},
  "rationale":"r"}]'
assert_exit_code "append_unique with subkeys validates" 0 validate_rules "$subkey_rules"

# Unknown keys. A typo'd key is what makes all of the above reachable in
# practice, and it is invisible unless the closed sets are enforced.
assert_contains "unknown check key reported" "$errors" "bad.checkkey: unknown check key paht"
assert_contains "unknown remedy key reported" "$errors" "bad.remedykey: unknown remedy key txt"
assert_contains "unknown applies_when key reported" "$errors" \
  "bad.appllieskey: unknown applies_when key remotes"
assert_contains "unknown top-level rule key reported" "$errors" \
  "bad.rulekey: unknown rule key remedies"
assert_contains "unhonorable applies_when.remote reported" "$errors" \
  "bad.remote: invalid applies_when.remote gitlab"
assert_contains "applies_when.online: false reported" "$errors" \
  "bad.onlinefalse: applies_when.online must be true, not false"
assert_contains "a quoted applies_when.online reported" "$errors" \
  "bad.onlinestring: applies_when.online must be true"

# applies_when.visibility gates public-only rules (secret scanning push
# protection, private vulnerability reporting, CodeQL) that are free on
# public repos and unavailable or licence-gated on private ones.
#
# NOTE: uses vis_rules rather than the brief's suggested `rules`, which would
# clobber the top-level $rules variable the "real baseline still validates
# cleanly" assertion below reads.
vis_rules='[{"id":"v.ok","category":"github","severity":"recommended",
  "applies_when":{"visibility":"public"},
  "check":{"type":"file_exists","path":"X"},"rationale":"r"}]'
assert_exit_code "applies_when.visibility validates" 0 validate_rules "$vis_rules"

online_rules='[{"id":"o.ok","category":"github","severity":"required",
  "applies_when":{"remote":"github","online":true},
  "check":{"type":"command","cmd":"gh api repos/x"},"rationale":"r"}]'
assert_exit_code "applies_when.online: true validates" 0 validate_rules "$online_rules"

vis_rules='[{"id":"v.bad","category":"github","severity":"recommended",
  "applies_when":{"visibility":"invisible"},
  "check":{"type":"file_exists","path":"X"},"rationale":"r"}]'
errors="$(validate_rules "$vis_rules" 2>&1 || true)"
assert_contains "invalid visibility value reported" "$errors" "v.bad"
assert_exit_code "invalid visibility rejected" 2 validate_rules "$vis_rules"

# The valid manifest must survive all of the above unscathed: a required-
# field table that rejects everything would pass every assertion here.
assert_eq "the real baseline still validates cleanly" "" \
  "$(validate_rules "$rules" 2>&1 || true)"

# ...and so must every file_matches shape baseline/SCHEMA.md documents,
# including the explicit `expect: ""` that asserts a query produces nothing.
# Only the *implicit* empty expect is rejected.
good_matches='[
  {"id":"ok.pattern","category":"docs","severity":"required","rationale":"r",
   "check":{"type":"file_matches","path":"X","pattern":"x"}},
  {"id":"ok.query","category":"docs","severity":"required","rationale":"r",
   "check":{"type":"file_matches","path":"X","query":".x","expect":"y"}},
  {"id":"ok.query-empty-expect","category":"docs","severity":"required","rationale":"r",
   "check":{"type":"file_matches","path":"X","query":".x","expect":""}}
]'
assert_eq "every documented file_matches shape still validates" "" \
  "$(validate_rules "$good_matches" 2>&1 || true)"

finish_tests
