#!/usr/bin/env bash
# Fixture-based assertions for baseline/stacks/cloudformation.yaml. Always
# --offline: no cloudformation rule reaches the network, and the suite must
# never need one.
#
# The stack manifest is loaded only for a repo detect_stacks reports as
# `cloudformation`, so every fixture here carries a template or one of the two
# conventional directories. A fixture that lost that would not fail these
# assertions — it would make every one of them read an empty status — so the
# first assertion in the file is that the manifest is loaded at all.
#
# Several fixtures below are workflow `run:` lines written as single-quoted
# shell strings — `$(git ls-files "*.yaml")` is data this file writes into a
# YAML file, not a substitution it wants performed.
# shellcheck disable=SC2016
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly ROOT="$SCRIPT_DIR/.."
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly ASSETS="$SCRIPT_DIR/../assets"
readonly DATA="$SCRIPT_DIR/testdata/baseline"
readonly MANIFEST="$BASELINE/stacks/cloudformation.yaml"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=tests/lib/audit-cache.sh
source "$SCRIPT_DIR/lib/audit-cache.sh"
# shellcheck source=bin/lib/remedies.sh
source "$SCRIPT_DIR/../bin/lib/remedies.sh"

# A REFUSED MERGE UNDER `set -e` ABORTS THIS WHOLE FILE — no `Results:` line
# and no assertion naming the problem, which reads as a missing test rather
# than a failing one. Found in tests/baseline-python.test.sh by a mutation
# that deleted `subkeys` from a manifest and was caught by nothing; the same
# shape was live here. Every unattended apply_remedy below goes through this
# wrapper, and the tally is asserted just before finish_tests.
MERGE_SEQ=0       # nosemgrep: constant-should-be-readonly -- counter, incremented by merge_ok
MERGE_FAILURES="" # nosemgrep: constant-should-be-readonly -- accumulator, appended by merge_ok
merge_ok() {
  MERGE_SEQ=$((MERGE_SEQ + 1))
  local rc=0
  apply_remedy "$@" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || MERGE_FAILURES="$MERGE_FAILURES #$MERGE_SEQ(exit $rc)"
}
# For _ccg_find, so the .ccgignore assertions at the end of this file measure
# the engine's own pruning rather than a copy of it here.
# shellcheck source=bin/lib/detect.sh
source "$SCRIPT_DIR/../bin/lib/detect.sh"

# Fixtures sit inside this repo and have no .git of their own, so git would
# resolve their remote to this repo's origin. Same guard the rest of the
# suite uses.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT # nosemgrep: rm-rf-unguarded-variable -- the path is a readonly mktemp -d, set before this line
cache_init "$WORK/audit-cache"

readonly CFN_RULE_IDS=(
  cfn.lint-script cfn.lint-script-self-test cfn.lintrc cfn.precommit-hook
  cfn.ci-job cfn.nag-suppressions-justified
)

# A repo detect_stacks reports as `cloudformation` and nothing else: one
# template, no shell script. Every scratch fixture below starts here, so a
# rule's verdict cannot come from some other stack's manifest.
cfn_repo() {
  local dir="$WORK/$1"
  mkdir -p "$dir/cloudformation"
  printf 'AWSTemplateFormatVersion: %s\nResources:\n  Q:\n    Type: AWS::SQS::Queue\n' \
    "'2010-09-09'" >"$dir/cloudformation/vpc.yaml"
  printf '%s' "$dir"
}

echo "Testing cloudformation stack — the manifest is loaded, and only for a cfn repo"

assert_eq "the cloudformation stack is detected on the bare fixture" "cloudformation" \
  "$(cached_audit "$DATA/cfn-bare" | jq -r '.stacks | join(",")')"
assert_eq "every cloudformation rule is present in that report" "${#CFN_RULE_IDS[@]}" \
  "$(cached_audit "$DATA/cfn-bare" | jq '[.results[] | select(.stack == "cloudformation")] | length')"
# A repo with no template must not be audited against this manifest at all.
# Without this, every "fails on the bare fixture" assertion below could be
# satisfied by a rule that is simply never loaded.
assert_eq "no cloudformation rule is loaded for a repo with no templates" "0" \
  "$(cached_audit "$DATA/bare" | jq '[.results[] | select(.stack == "cloudformation")] | length')"

echo "Testing cloudformation stack — the bare fixture"

for id in cfn.lint-script cfn.lint-script-self-test cfn.lintrc \
  cfn.precommit-hook cfn.ci-job; do
  assert_eq "$id fails on the bare fixture" "fail" \
    "$(cached_status "$DATA/cfn-bare" "$id")"
done
# The manual rule reports `manual` everywhere and is scored nowhere — on the
# fixture that satisfies nothing as much as on the one that satisfies
# everything. Both directions, because a rule that reported `fail` here would
# still look right if only the bare fixture were checked.
assert_eq "cfn.nag-suppressions-justified is manual on both fixtures" "manual manual" \
  "$(cached_status "$DATA/cfn-bare" cfn.nag-suppressions-justified) $(cached_status "$DATA/cfn-compliant" cfn.nag-suppressions-justified)"
assert_eq "...and there really is a manual result to be scored or not" "1" \
  "$(cached_audit "$DATA/cfn-compliant" |
    jq '[.results[] | select(.stack == "cloudformation" and .status == "manual")] | length')"
assert_eq "...and the recommended score counts every pass and fail and nothing else" "true" \
  "$(cached_audit "$DATA/cfn-compliant" | jq -r '
      (.score.recommended.pass + .score.recommended.fail) ==
      ([.results[] | select(.severity == "recommended"
        and (.status == "pass" or .status == "fail"))] | length)')"

echo "Testing cloudformation stack — the compliant fixture"

for id in "${CFN_RULE_IDS[@]}"; do
  expected="pass"
  [ "$id" = "cfn.nag-suppressions-justified" ] && expected="manual"
  assert_eq "$id is $expected on the compliant fixture" "$expected" \
    "$(cached_status "$DATA/cfn-compliant" "$id")"
done

echo "Testing cloudformation stack — severities follow decidability"

severity_of() {
  id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$MANIFEST"
}
# The four rules whose assertion is read out of a file or a filesystem are
# `required`; the one ccg-apply cannot satisfy and the one that is a human
# judgement are not.
assert_eq "the decidable rules are required" "required required required required" \
  "$(severity_of cfn.lint-script) $(severity_of cfn.lintrc) $(severity_of cfn.precommit-hook) $(severity_of cfn.ci-job)"
assert_eq "the unremediable and the judgement rule are recommended" "recommended recommended" \
  "$(severity_of cfn.lint-script-self-test) $(severity_of cfn.nag-suppressions-justified)"

echo "Testing cloudformation stack — cfn.lint-script-self-test names what is missing"

# A self-test with the script and the two MULTI-tool fixtures but neither
# single-tool one. It RUNS, and it is worthless: `bad.yaml fails` stays green
# with either leg contributing nothing, which is exactly how the bash stack's
# semgrep came to be invoked without --error. Without this control the rule
# could quietly stop listing the leg fixtures and no assertion would notice.
half_selftest="$(cfn_repo half-selftest)"
mkdir -p "$half_selftest/scripts/ci/testdata/cfn"
: >"$half_selftest/scripts/ci/lint-cfn.test.sh"
: >"$half_selftest/scripts/ci/testdata/cfn/good.yaml"
: >"$half_selftest/scripts/ci/testdata/cfn/bad.yaml"
assert_eq "cfn.lint-script-self-test fails without the single-tool fixtures" "fail" \
  "$(cached_status "$half_selftest" cfn.lint-script-self-test)"

# ONE CONTROL PER PATH, because the fixture above cannot supply them: it omits
# two files at once, so the status assertion fires on either, and `detail` is
# truncated at 200 characters. So the rule's own cmd is run directly, once per
# path, against a tree that holds the other four. No audit, so it costs
# nothing, and the output is untruncated.
selftest_cmd="$(id=cfn.lint-script-self-test yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.cmd' "$MANIFEST")"
readonly SELFTEST_PATHS=(
  scripts/ci/lint-cfn.test.sh
  scripts/ci/testdata/cfn/good.yaml
  scripts/ci/testdata/cfn/bad.yaml
  scripts/ci/testdata/cfn/only-cfn-lint.yaml
  scripts/ci/testdata/cfn/only-cfn-nag.yaml
)
for omitted in "${SELFTEST_PATHS[@]}"; do
  one_missing="$WORK/selftest-without-$(basename "$omitted")"
  mkdir -p "$one_missing/scripts/ci/testdata/cfn"
  for present in "${SELFTEST_PATHS[@]}"; do
    [ "$present" = "$omitted" ] || : >"$one_missing/$present"
  done
  rc=0
  out="$(cd "$one_missing" && bash -c "$selftest_cmd" 2>&1)" || rc=$?
  assert_eq "the self-test rule notices $omitted is missing" "1" "$rc"
  assert_contains "...and names it" "$out" "$omitted"
done
# ...and the same cmd is silent on a tree that has all five, so the loop above
# is not simply failing on everything.
all_five="$WORK/selftest-complete"
mkdir -p "$all_five/scripts/ci/testdata/cfn"
for present in "${SELFTEST_PATHS[@]}"; do : >"$all_five/$present"; done
assert_exit_code "the self-test rule passes when all five are present" 0 \
  bash -c "cd '$all_five' && $selftest_cmd"

echo "Testing cloudformation stack — cfn.lintrc reads the region list"

# The query is a yq expression over the config file, not a grep, so every
# shape below is answered by the parser rather than by a regex. The two that
# matter most are the scalar and the empty list: both look like a configured
# file to any line-oriented check and neither gives cfn-lint a region.
rc_repo() {
  local dir
  dir="$(cfn_repo "rc-$1")"
  printf '%s' "$2" >"$dir/.cfnlintrc"
  printf '%s' "$dir"
}
rc_one="$(rc_repo one 'regions:
  - us-east-1
')"
rc_two="$(rc_repo two 'regions: [eu-west-2, us-west-2]
')"
rc_json="$(rc_repo json '{"regions": ["eu-west-2"]}')"
rc_empty_list="$(rc_repo empty-list 'regions: []
')"
rc_no_key="$(rc_repo no-key 'ignore_checks:
  - W3011
')"
rc_scalar="$(rc_repo scalar 'regions: us-east-1
')"
rc_blank="$(rc_repo blank '')"
rc_comment="$(rc_repo comment '# not configured yet
')"
assert_eq "cfn.lintrc passes on one region, two regions, and the JSON spelling" \
  "pass pass pass" \
  "$(cached_status "$rc_one" cfn.lintrc) $(cached_status "$rc_two" cfn.lintrc) $(cached_status "$rc_json" cfn.lintrc)"
assert_eq "cfn.lintrc fails on an empty list, a missing key, and a scalar" \
  "fail fail fail" \
  "$(cached_status "$rc_empty_list" cfn.lintrc) $(cached_status "$rc_no_key" cfn.lintrc) $(cached_status "$rc_scalar" cfn.lintrc)"
assert_eq "cfn.lintrc fails on an empty file and a comments-only file" "fail fail" \
  "$(cached_status "$rc_blank" cfn.lintrc) $(cached_status "$rc_comment" cfn.lintrc)"
assert_contains "...and the detail on a missing file names the file" \
  "$(cached_detail "$DATA/cfn-bare" cfn.lintrc)" ".cfnlintrc is missing"

# THE PLACEHOLDER, asserted as the residual it is rather than described. The
# shipped file is unedited us-east-1 and it PASSES; there is no companion rule
# and this is what says so. Both halves: no rule id in the manifest claims to
# check the value, and the shipped value scores green.
shipped_rc="$(cfn_repo shipped-lintrc)"
cp "$ASSETS/cloudformation/cfnlintrc" "$shipped_rc/.cfnlintrc"
assert_eq "the unedited shipped .cfnlintrc passes cfn.lintrc" "pass" \
  "$(cached_status "$shipped_rc" cfn.lintrc)"
assert_eq "cfn.lintrc is the only lintrc rule — there is no companion" "cfn.lintrc" \
  "$(yq -r '[.rules[] | select(.id | test("lintrc")) | .id] | join(",")' "$MANIFEST")"
assert_eq "...so nothing in this stack fails on the unedited shipped file" "" \
  "$(cached_audit "$shipped_rc" |
    jq -r '[.results[] | select(.stack == "cloudformation" and .status == "fail"
            and (.id | test("lintrc"))) | .id] | join(",")')"

echo "Testing cloudformation stack — cfn.precommit-hook asserts a scope, not one regex"

pc_repo() {
  local dir
  dir="$(cfn_repo "pc-$1")"
  printf '%s\n' "$2" >"$dir/.pre-commit-config.yaml"
  printf '%s' "$dir"
}
# An unscoped hook hands lint-cfn.sh every changed file, and cfn-lint answers
# by rejecting .pre-commit-config.yaml for having no Resources section. That
# is the failure the scope exists to prevent, and it is what this rule reports.
pc_unscoped="$(pc_repo unscoped 'repos:
  - repo: local
    hooks:
      - id: lint-cfn
        name: lint-cfn
        entry: scripts/ci/lint-cfn.sh
        language: script')"
pc_other="$(pc_repo other 'repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: cef0300fd0fc4d2a87a85fa2093c6b283ea36f4b
    hooks:
      - id: check-yaml')"
# A different scope is equally correct: the assertion is that the linter is
# wired in with SOME scope, not that the scope is the shipped regex.
pc_alt="$(pc_repo alt 'repos:
  - repo: local
    hooks:
      - id: lint-cfn
        name: lint-cfn
        entry: bash scripts/ci/lint-cfn.sh
        language: script
        files: ^deploy/.*\.yaml$')"
assert_eq "cfn.precommit-hook fails on a hook with no files scope" "fail" \
  "$(cached_status "$pc_unscoped" cfn.precommit-hook)"
assert_eq "cfn.precommit-hook fails when no hook runs the linter at all" "fail" \
  "$(cached_status "$pc_other" cfn.precommit-hook)"
assert_eq "cfn.precommit-hook accepts a wrapped entry and a different scope" "pass" \
  "$(cached_status "$pc_alt" cfn.precommit-hook)"

# The control for the entry anchor. pre-commit runs `entry` as a command and
# appends the file list, so the script has to BE the command; unanchored, this
# passes a required rule while linting nothing.
pc_echo="$(pc_repo echo 'repos:
  - repo: local
    hooks:
      - id: lint-cfn
        name: lint-cfn
        entry: echo scripts/ci/lint-cfn.sh
        language: system
        files: \.yaml$')"
assert_eq "cfn.precommit-hook rejects an entry that merely names the script" "fail" \
  "$(cached_status "$pc_echo" cfn.precommit-hook)"

# `tostring` on entry, and THIS CONTROL HAD TO BE BUILT TO DISCRIMINATE. The
# obvious fixture — one hook with `entry: true` and no linter anywhere — is
# vacuous: measured on yq v4.53.3, test() on a YAML boolean errors outright,
# and _ccg_check_file_matches turns a query error into the literal detail
# `<query error>`, which is still a `fail`. So that fixture reports `fail`
# with the tostring and without it, and proves nothing. Measured: deleting
# `tostring` left it green.
#
# What tostring actually buys is that ONE malformed hook does not poison the
# whole query. This fixture carries a boolean-entry hook AND a correct
# lint-cfn hook: with `tostring` the query answers true, without it yq errors
# on the first element and a COMPLIANT repository reads as red.
pc_boolean_mixed="$(pc_repo boolean-mixed 'repos:
  - repo: local
    hooks:
      - id: something
        name: something
        entry: true
        language: system
      - id: lint-cfn
        name: lint-cfn
        entry: scripts/ci/lint-cfn.sh
        language: script
        files: ^cloudformation/.*\.yaml$')"
assert_eq "cfn.precommit-hook is not poisoned by another hook's boolean entry" "pass" \
  "$(cached_status "$pc_boolean_mixed" cfn.precommit-hook)"
# ...and where no hook runs the linter at all the verdict is an honest
# `false` rather than a query error. The DETAIL is the assertion here, for
# the reason above: the status alone cannot tell the two apart.
pc_boolean="$(pc_repo boolean 'repos:
  - repo: local
    hooks:
      - id: something
        name: something
        entry: true
        language: system
        files: \.yaml$')"
assert_eq "cfn.precommit-hook reaches a verdict on a boolean entry" "fail" \
  "$(cached_status "$pc_boolean" cfn.precommit-hook)"
assert_contains "...by evaluating the query rather than erroring on it" \
  "$(cached_detail "$pc_boolean" cfn.precommit-hook)" "is false, want true"

echo "Testing cloudformation stack — the shipped hook is deliberately not serial"

# require_serial is on the bash hook because ShellCheck resolves a `source`
# only against files it was handed. cfn-lint resolves no cross-file reference,
# so the flag is omitted here — asserted, so that copying the bash fragment
# wholesale in a later edit goes red and has to be re-argued.
assert_eq "the cfn fragment sets no require_serial" "null" \
  "$(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' \
    "$ASSETS/cloudformation/precommit-fragment.yaml")"
assert_eq "...while the bash fragment still does, so this is a difference and not an omission" \
  "true" \
  "$(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' \
    "$ASSETS/bash/precommit-fragment.yaml")"

echo "Testing cloudformation stack — cfn.ci-job, and the controls for each widening"

# ci_repo <name> <trigger block> <step lines...>: a cfn repo whose single
# workflow carries exactly that trigger block and those step lines.
ci_repo() {
  local dir triggers="$2"
  dir="$(cfn_repo "ci-$1")"
  mkdir -p "$dir/.github/workflows"
  shift 2
  {
    printf 'name: CI\n%s\n' "$triggers"
    printf 'permissions:\n  contents: read\njobs:\n  lint:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n'
    printf '      %s\n' "$@"
  } >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}
readonly BOTH_TRIGGERS='on:
  push:
  pull_request:'

ci_plain="$(ci_repo plain "$BOTH_TRIGGERS" '- run: scripts/ci/lint-cfn.sh $(git ls-files "*.yaml")')"
ci_dotslash="$(ci_repo dotslash "$BOTH_TRIGGERS" '- run: ./scripts/ci/lint-cfn.sh a.yaml')"
ci_bash="$(ci_repo bashwrap "$BOTH_TRIGGERS" '- run: sudo bash scripts/ci/lint-cfn.sh a.yaml')"
assert_eq "cfn.ci-job accepts a bare path invocation" "pass" \
  "$(cached_status "$ci_plain" cfn.ci-job)"
assert_eq "cfn.ci-job accepts ./ and a sudo bash wrapper" "pass pass" \
  "$(cached_status "$ci_dotslash" cfn.ci-job) $(cached_status "$ci_bash" cfn.ci-job)"

# THE NEGATIVE CONTROLS, one per widening the matcher makes. Each contains the
# words the widening would newly admit; a control that fails for some other
# reason cannot catch a loosening. A BLOCK SCALAR for the echo and comment
# cases: `- run: echo "TODO: …"` is a plain scalar containing `: `, which is
# invalid YAML, so yq would error, the file would be skipped, and the control
# would report a fail from the TRIGGER step instead of from the anchor.
ci_mention="$(ci_repo mention "$BOTH_TRIGGERS" '- run: |' \
  '    echo "TODO: wire up scripts/ci/lint-cfn.sh one day"')"
ci_comment="$(ci_repo comment "$BOTH_TRIGGERS" '- run: |' \
  '    # scripts/ci/lint-cfn.sh goes here eventually' '    true')"
ci_iffalse="$(ci_repo iffalse "$BOTH_TRIGGERS" '- if: false' \
  '  run: scripts/ci/lint-cfn.sh a.yaml')"
ci_pushonly="$(ci_repo pushonly 'on:
  push:' '- run: scripts/ci/lint-cfn.sh a.yaml')"
# Every control must be a workflow GitHub would actually accept, or it tests
# the YAML parser instead of the rule.
for ci_fixture in "$ci_plain" "$ci_dotslash" "$ci_bash" "$ci_mention" \
  "$ci_comment" "$ci_iffalse" "$ci_pushonly"; do
  assert_eq "the $(basename "$ci_fixture") control is valid YAML" "ok" \
    "$(yq -o=json '.' "$ci_fixture/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"
done

assert_eq "cfn.ci-job rejects a mention inside an echo" "fail" \
  "$(cached_status "$ci_mention" cfn.ci-job)"
assert_eq "cfn.ci-job rejects a mention in a comment inside a run block" "fail" \
  "$(cached_status "$ci_comment" cfn.ci-job)"
assert_eq "cfn.ci-job rejects a step disabled with if: false" "fail" \
  "$(cached_status "$ci_iffalse" cfn.ci-job)"
assert_eq "cfn.ci-job rejects a workflow triggered by push only" "fail" \
  "$(cached_status "$ci_pushonly" cfn.ci-job)"

ci_split="$(cfn_repo ci-split)"
mkdir -p "$ci_split/.github/workflows"
printf 'name: T\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' \
  >"$ci_split/.github/workflows/triggers.yml"
printf 'name: L\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  b:\n    runs-on: ubuntu-latest\n    steps:\n      - run: scripts/ci/lint-cfn.sh a.yaml\n' \
  >"$ci_split/.github/workflows/lint.yml"
assert_eq "cfn.ci-job rejects triggers and invocation in different files" "fail" \
  "$(cached_status "$ci_split" cfn.ci-job)"

# The finding must name the files it looked at, not report a bare exit status.
assert_contains "cfn.ci-job's detail names the workflows it scanned" \
  "$(cached_detail "$ci_mention" cfn.ci-job)" "ci.yml"
assert_contains "cfn.ci-job's detail on a repo with no workflows says so" \
  "$(cached_detail "$DATA/cfn-bare" cfn.ci-job)" "No workflow file under .github/workflows/"

echo "Testing cloudformation stack — ccg-apply"

applied="$WORK/applied"
cp -r "$DATA/cfn-bare" "$applied"
"$APPLY" --repo "$applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
for id in cfn.lint-script cfn.lintrc cfn.precommit-hook cfn.ci-job; do
  assert_eq "$id passes after one ccg-apply" "pass" "$(cached_status "$applied" "$id")"
done
assert_eq "no required CLOUDFORMATION rule fails after one ccg-apply" "" \
  "$(cached_audit "$applied" |
    jq -r '[.results[] | select(.stack == "cloudformation" and .severity == "required" and .status == "fail") | .id] | join(", ")')"
# The one rule ccg-apply cannot clear, and the reason is stated: five files,
# and the engine has one file per remedy.
assert_eq "cfn.lint-script-self-test still fails after ccg-apply" "fail" \
  "$(cached_status "$applied" cfn.lint-script-self-test)"
assert_eq "...and it says so with a manual remedy rather than an absent one" "manual" \
  "$(cached_audit "$applied" |
    jq -r '.results[] | select(.id == "cfn.lint-script-self-test") | .remedy.type')"

# The scaffolded lint script must be executable, or pre-commit's
# `language: script` hook cannot run it and the CI job fails on the first push.
assert_eq "the scaffolded lint script is executable" "yes" \
  "$([ -x "$applied/scripts/ci/lint-cfn.sh" ] && echo yes || echo no)"
for pair in "lint-cfn.sh:scripts/ci/lint-cfn.sh" \
  "cfnlintrc:.cfnlintrc" \
  "lint-workflow.yml:.github/workflows/cfn-lint.yml"; do
  assert_eq "the scaffolded ${pair#*:} is byte-identical to the asset" "" \
    "$(diff "$ASSETS/cloudformation/${pair%%:*}" "$applied/${pair#*:}" || echo differs)"
done
# The workflow must not land on core's Baseline file. copy_asset never
# overwrites, so a name collision would silently skip instead of clobbering —
# which is quieter and just as wrong.
assert_eq "the stack workflow is not named baseline.yml" ".github/workflows/cfn-lint.yml" \
  "$(id=cfn.ci-job yq -r '.rules[] | select(.id == strenv(id)) | .remedy.dest' "$MANIFEST")"

# SCAFFOLDING THIS STACK MAKES THE REPO A BASH REPO. scripts/ci/lint-cfn.sh is
# a *.sh file, so the audit after the first apply loads the bash manifest too.
# That is documented rather than papered over, and it is why this stack's
# shell assets are held to the bash stack's bar — asserted here, because the
# first thing a reader will doubt is that the claim is still true.
assert_eq "the applied repo is now detected as bash as well" "bash,cloudformation" \
  "$(cached_audit "$applied" | jq -r '.stacks | join(",")')"
if command -v shellcheck >/dev/null 2>&1; then
  assert_exit_code "the shell this stack ships is ShellCheck-clean, so that is survivable" 0 \
    shellcheck "$ASSETS/cloudformation/lint-cfn.sh" "$ASSETS/cloudformation/lint-cfn.test.sh"
else
  echo "  SKIP: shellcheck is not installed"
fi

echo "Testing cloudformation stack — the merge into .pre-commit-config.yaml"

merge_rule="$(id=cfn.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$MANIFEST" | jq -c '{id, remedy}')"
bash_rule="$(id=bash.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$BASELINE/stacks/bash.yaml" | jq -c '{id, remedy}')"
cfn_query="$(id=cfn.precommit-hook yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.query' "$MANIFEST")"
bash_query="$(id=bash.precommit-hook yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.query' "$BASELINE/stacks/bash.yaml")"

merged="$WORK/merged"
mkdir -p "$merged"
printf '# kept by ccg\nrepos:\n  - repo: https://github.com/pre-commit/pre-commit-hooks\n    rev: cef0300fd0fc4d2a87a85fa2093c6b283ea36f4b\n    hooks:\n      - id: check-yaml\n' \
  >"$merged/.pre-commit-config.yaml"
chmod 644 "$merged/.pre-commit-config.yaml"
merge_ok "$merge_rule" "$merged" "$ASSETS" 0
after_one="$(cat "$merged/.pre-commit-config.yaml")"
merge_ok "$merge_rule" "$merged" "$ASSETS" 0
after_two="$(cat "$merged/.pre-commit-config.yaml")"

assert_eq "the merge appends the local hook to an existing config" "2" \
  "$(yq '.repos | length' "$merged/.pre-commit-config.yaml")"
assert_eq "the pre-existing hook repo survives the merge" \
  "https://github.com/pre-commit/pre-commit-hooks" \
  "$(yq -r '.repos[0].repo' "$merged/.pre-commit-config.yaml")"
assert_eq "the target's leading comment survives the merge" "yes" \
  "$(grep -q '^# kept by ccg$' "$merged/.pre-commit-config.yaml" && echo yes || echo no)"
assert_eq "the target's file mode survives the merge" "644" \
  "$(stat -c '%a' "$merged/.pre-commit-config.yaml")"
assert_eq "a second merge adds nothing" "$after_one" "$after_two"
assert_eq "there is exactly one lint-cfn hook after two merges" "1" \
  "$(yq '[.repos[].hooks[] | select(.id == "lint-cfn")] | length' "$merged/.pre-commit-config.yaml")"
assert_eq "cfn.precommit-hook's own query is satisfied by the merged config" "true" \
  "$(yq -r "$cfn_query" "$merged/.pre-commit-config.yaml")"

# ...and a target whose .repos is an array of scalars is a hard failure rather
# than a merge that silently does nothing. The DIAGNOSTIC is classified, not
# just the exit status: the verify-the-write step fails a merge for its own
# reasons, so an exit-status-only assertion stays green through the deletion
# of the guard it names.
scalars="$WORK/scalars"
mkdir -p "$scalars"
printf 'repos:\n  - local\n  - other\n' >"$scalars/.pre-commit-config.yaml"
cp "$scalars/.pre-commit-config.yaml" "$scalars/orig"
scalars_err="$({ apply_remedy "$merge_rule" "$scalars" "$ASSETS" 0 >/dev/null; } 2>&1 || true)"
assert_exit_code "append_unique refuses an array of scalars" 1 \
  apply_remedy "$merge_rule" "$scalars" "$ASSETS" 0
assert_contains "...naming the shape rather than some downstream guard" \
  "$scalars_err" "must be an array of mappings that each carry"
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$scalars/orig" "$scalars/.pre-commit-config.yaml"

echo "Testing cloudformation stack — both stacks' hooks coexist in one repo: local block"

# THE COLLISION TASK 4b's REWRITE WAS FOR, now real. Both fragments spell the
# block `repo: local` because that is the only spelling pre-commit has, so
# they land on the SAME element. For as long as append_unique skipped a
# matched element, whichever merged SECOND contributed nothing while its
# remedy printed success.
#
# BOTH ORDERS, because an implementation that merged into the matched element
# in one direction only would be green on one of them. The expectation is the
# joined, ORDERED list of hook ids: a count of 2 is satisfied by two copies of
# either side, and "lint-cfn is present" is satisfied by a merge that threw
# the other stack's hook away.
coexist() { # <name> <first rule> <second rule> → the repo dir
  local dir="$WORK/coexist-$1"
  mkdir -p "$dir"
  printf 'repos:\n  - repo: https://github.com/pre-commit/pre-commit-hooks\n    rev: cef0300fd0fc4d2a87a85fa2093c6b283ea36f4b\n    hooks:\n      - id: check-yaml\n' \
    >"$dir/.pre-commit-config.yaml"
  merge_ok "$2" "$dir" "$ASSETS" 0
  merge_ok "$3" "$dir" "$ASSETS" 0
  printf '%s' "$dir"
}
cfn_first="$(coexist cfn-first "$merge_rule" "$bash_rule")"
bash_first="$(coexist bash-first "$bash_rule" "$merge_rule")"

assert_eq "cfn then bash leaves both hooks, in merge order" "lint-cfn,lint-bash" \
  "$(yq -r '[.repos[].hooks[] | select(.id | test("^lint-"))] | map(.id) | join(",")' \
    "$cfn_first/.pre-commit-config.yaml")"
assert_eq "bash then cfn leaves both hooks, in merge order" "lint-bash,lint-cfn" \
  "$(yq -r '[.repos[].hooks[] | select(.id | test("^lint-"))] | map(.id) | join(",")' \
    "$bash_first/.pre-commit-config.yaml")"
for order in "$cfn_first" "$bash_first"; do
  name="$(basename "$order")"
  assert_eq "$name: the two hooks share ONE repo: local block" "1" \
    "$(yq '[.repos[] | select(.repo == "local")] | length' "$order/.pre-commit-config.yaml")"
  assert_eq "$name: the repo's pre-existing hook repo is still there" "2" \
    "$(yq '.repos | length' "$order/.pre-commit-config.yaml")"
  # Each stack's OWN rule, read out of its own manifest rather than copied
  # here, is satisfied by the config both merges produced.
  assert_eq "$name: both stacks' precommit-hook queries are satisfied" "true true" \
    "$(yq -r "$bash_query" "$order/.pre-commit-config.yaml") $(yq -r "$cfn_query" "$order/.pre-commit-config.yaml")"
  # ...and each hook kept its own scope, which is the field a merge that
  # collapsed the two elements would have overwritten.
  assert_eq "$name: each hook kept its own files scope" \
    '\.sh$ ^(cloudformation|infrastructure)/.*\.(yaml|yml)$' \
    "$(yq -r '[.repos[].hooks[] | select(.id | test("^lint-")) | .files]
              | sort | join(" ")' "$order/.pre-commit-config.yaml")"
  cp "$order/.pre-commit-config.yaml" "$order/after-two"
  merge_ok "$merge_rule" "$order" "$ASSETS" 0
  merge_ok "$bash_rule" "$order" "$ASSETS" 0
  assert_exit_code "$name: re-merging both changes not one byte" 0 \
    cmp "$order/after-two" "$order/.pre-commit-config.yaml"
done

# A repository that has customised its copy of lint-cfn keeps the
# customisation and does not collect a second hook with the same id. That is
# what `subkeys: {hooks: id}` buys, and without it the engine refuses the
# merge rather than guess.
customised="$WORK/customised"
mkdir -p "$customised"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-cfn\n        entry: scripts/ci/lint-cfn.sh\n        verbose: true\n' \
  >"$customised/.pre-commit-config.yaml"
merge_ok "$merge_rule" "$customised" "$ASSETS" 0
assert_eq "a customised lint-cfn hook is merged into, not duplicated" "1 true script" \
  "$(yq '[.repos[].hooks[] | select(.id == "lint-cfn")] | length' "$customised/.pre-commit-config.yaml") $(yq -r '.repos[0].hooks[0].verbose' "$customised/.pre-commit-config.yaml") $(yq -r '.repos[0].hooks[0].language' "$customised/.pre-commit-config.yaml")"

echo "Testing cloudformation stack — the shipped assets satisfy the rules they scaffold"

asset_repo="$(cfn_repo asset-repo)"
mkdir -p "$asset_repo/.github/workflows" "$asset_repo/scripts/ci/testdata/cfn"
cp "$ASSETS/cloudformation/lint-cfn.sh" "$asset_repo/scripts/ci/lint-cfn.sh"
cp "$ASSETS/cloudformation/lint-cfn.test.sh" "$asset_repo/scripts/ci/lint-cfn.test.sh"
cp "$ASSETS"/cloudformation/testdata/cfn/*.yaml "$asset_repo/scripts/ci/testdata/cfn/"
cp "$ASSETS/cloudformation/cfnlintrc" "$asset_repo/.cfnlintrc"
cp "$ASSETS/cloudformation/precommit-fragment.yaml" "$asset_repo/.pre-commit-config.yaml"
cp "$ASSETS/cloudformation/lint-workflow.yml" "$asset_repo/.github/workflows/cfn-lint.yml"
for id in cfn.lint-script cfn.lint-script-self-test cfn.lintrc cfn.precommit-hook \
  cfn.ci-job; do
  assert_eq "$id passes against the shipped assets" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done
# The committed cfn-compliant fixture is a copy of those same assets, and a
# copy is a copy that can drift: an asset edited without its fixture leaves
# every "passes on the compliant fixture" assertion above green against a
# repository shape this baseline no longer scaffolds.
for pair in "lint-cfn.sh:scripts/ci/lint-cfn.sh" \
  "lint-cfn.test.sh:scripts/ci/lint-cfn.test.sh" \
  "testdata/cfn/good.yaml:scripts/ci/testdata/cfn/good.yaml" \
  "testdata/cfn/bad.yaml:scripts/ci/testdata/cfn/bad.yaml" \
  "testdata/cfn/only-cfn-lint.yaml:scripts/ci/testdata/cfn/only-cfn-lint.yaml" \
  "testdata/cfn/only-cfn-nag.yaml:scripts/ci/testdata/cfn/only-cfn-nag.yaml" \
  "cfnlintrc:.cfnlintrc" \
  "precommit-fragment.yaml:.pre-commit-config.yaml" \
  "lint-workflow.yml:.github/workflows/cfn-lint.yml"; do
  assert_eq "the compliant fixture still carries assets/cloudformation/${pair%%:*} verbatim" "" \
    "$(diff "$ASSETS/cloudformation/${pair%%:*}" "$DATA/cfn-compliant/${pair#*:}" || echo differs)"
done
# The shipped workflow is also evaluated by four `required` CORE rules the
# moment it lands. A mistake there is a red CI in every client repo on the day
# the stack is scaffolded.
for id in quality.ci-permissions quality.actions-sha-pinned quality.no-static-aws-keys \
  quality.ci-workflow; do
  assert_eq "$id passes against the shipped cfn workflow" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done

echo "Testing cloudformation stack — this repository is deliberately NOT a cfn repo"

# assets/cloudformation/testdata/cfn holds four real templates, so without a
# .ccgignore entry this plugin reports itself as a CloudFormation repository
# and its own self-audit demands a .cfnlintrc for a repo that deploys nothing.
# Both directions, because an entry that pruned everything would also satisfy
# the first half.
assert_eq "this repo does not detect as cloudformation" "bash" \
  "$("$AUDIT" --repo "$ROOT" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '.stacks | join(",")')"
assert_contains "...because .ccgignore says so, in as many words" \
  "$(<"$ROOT/.ccgignore")" "assets/cloudformation/testdata"
# The narrowness of that entry is the load-bearing half, and it is measured
# through the engine's own _ccg_find rather than by reading the file: an entry
# of `assets` would satisfy the assertion above and silently stop the bash
# stack from ever seeing the shell this stack ships.
assert_eq "the entry prunes the four template fixtures" "0" \
  "$(_ccg_find "$ROOT" '*.yaml' | grep -c 'assets/cloudformation/testdata' || true)"
assert_eq "...and does not prune the shell sitting beside them" "1" \
  "$(_ccg_find "$ROOT" '*.sh' | grep -c 'assets/cloudformation/lint-cfn.sh' || true)"
assert_eq "this repo's own audit has no failing cloudformation rule" "" \
  "$("$AUDIT" --repo "$ROOT" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '[.results[] | select(.stack == "cloudformation" and .status == "fail") | .id] | join(", ")')"

# THE MERGE TALLY. Both halves: no merge failed, and the wrapper was
# actually used 7 times — a count of zero would satisfy the first
# assertion while proving nothing.
assert_eq "every unattended merge in this file succeeded" "" "${MERGE_FAILURES# }"
assert_eq "...and there were 7 of them" "7" "$MERGE_SEQ"

finish_tests
