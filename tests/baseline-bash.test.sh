#!/usr/bin/env bash
# Fixture-based assertions for baseline/stacks/bash.yaml. Always --offline:
# no bash rule reaches the network, and the suite must never need one.
#
# The stack manifest is loaded only for a repo detect_stacks reports as
# `bash`, so every fixture here carries at least one *.sh file. A fixture
# that lost its shell script would not fail these assertions — it would make
# every one of them read an empty status — so the first assertion in the file
# is that the manifest is loaded at all.
#
# Several fixtures below are workflow `run:` lines written as single-quoted
# shell strings — `$(git ls-files "*.sh")` is data this file writes into a
# YAML file, not a substitution it wants performed. Same reason
# tests/docs-claims.test.sh carries this directive.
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

readonly BASH_RULE_IDS=(
  bash.lint-script bash.lint-script-self-test bash.semgrep-config
  bash.editorconfig-sh bash.precommit-hook bash.ci-job bash.shellcheck-clean
)

echo "Testing bash stack — the manifest is loaded, and only for a bash repo"

assert_eq "the bash stack is detected on the bare fixture" "bash" \
  "$(cached_audit "$DATA/bash-bare" | jq -r '.stacks | join(",")')"
assert_eq "every bash rule is present in that report" "${#BASH_RULE_IDS[@]}" \
  "$(cached_audit "$DATA/bash-bare" | jq '[.results[] | select(.stack == "bash")] | length')"
# A repo with no shell script must not be audited against the bash manifest
# at all. Without this, every "fails on the bare fixture" assertion below
# could be satisfied by a rule that is simply never loaded.
assert_eq "no bash rule is loaded for a repo with no shell scripts" "0" \
  "$(cached_audit "$DATA/bare" | jq '[.results[] | select(.stack == "bash")] | length')"

echo "Testing bash stack — the bare fixture"

# bash-bare is one clean shell script and nothing else. Every rule that
# asserts WIRING fails; bash.shellcheck-clean does not, because a repo with
# one clean script really is shellcheck-clean — the missing thing there is
# the gate, which is bash.ci-job's and bash.precommit-hook's finding.
for id in bash.lint-script bash.lint-script-self-test bash.semgrep-config \
  bash.precommit-hook bash.ci-job; do
  assert_eq "$id fails on the bare fixture" "fail" \
    "$(cached_status "$DATA/bash-bare" "$id")"
done
assert_eq "bash.shellcheck-clean passes on the bare fixture" "pass" \
  "$(cached_status "$DATA/bash-bare" bash.shellcheck-clean)"

# A self-test with the script and the two multi-tool fixtures but none of the
# three single-tool ones. It RUNS, and it is worthless: `bad.sh fails` stays
# green with any one leg contributing nothing, which is exactly how semgrep
# came to be invoked without --error and gate nothing at all. Without this
# control the rule could quietly stop listing the leg fixtures and no
# assertion would notice — measured.
half_selftest="$WORK/half-selftest"
mkdir -p "$half_selftest/scripts/ci/testdata/bash"
printf '#!/usr/bin/env bash\necho hi\n' >"$half_selftest/script.sh"
: >"$half_selftest/scripts/ci/lint-bash.test.sh"
: >"$half_selftest/scripts/ci/testdata/bash/good.sh"
: >"$half_selftest/scripts/ci/testdata/bash/bad.sh"
assert_eq "bash.lint-script-self-test fails without the single-tool fixtures" "fail" \
  "$(cached_status "$half_selftest" bash.lint-script-self-test)"

# ONE CONTROL PER PATH, and the reason is that the fixture above cannot
# supply them. It omits three files at once, so the status assertion fires
# on any of the three, and the DETAIL is truncated at 200 characters — the
# real output is 216, with the last path cut off mid-string. Measured:
# dropping only `only-semgrep.sh` from the rule's list changed no assertion
# in this file. So the rule's own cmd is run directly, once per path, against
# a tree that holds the other five. No audit, so it costs nothing, and the
# output is untruncated.
selftest_cmd="$(id=bash.lint-script-self-test yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.cmd' "$BASELINE/stacks/bash.yaml")"
readonly SELFTEST_PATHS=(
  scripts/ci/lint-bash.test.sh
  scripts/ci/testdata/bash/good.sh
  scripts/ci/testdata/bash/bad.sh
  scripts/ci/testdata/bash/only-shfmt.sh
  scripts/ci/testdata/bash/only-shellcheck.sh
  scripts/ci/testdata/bash/only-semgrep.sh
)
for omitted in "${SELFTEST_PATHS[@]}"; do
  one_missing="$WORK/selftest-without-$(basename "$omitted")"
  mkdir -p "$one_missing/scripts/ci/testdata/bash"
  for present in "${SELFTEST_PATHS[@]}"; do
    [ "$present" = "$omitted" ] || : >"$one_missing/$present"
  done
  rc=0
  out="$(cd "$one_missing" && bash -c "$selftest_cmd" 2>&1)" || rc=$?
  assert_eq "the self-test rule notices $omitted is missing" "1" "$rc"
  assert_contains "...and names it" "$out" "$omitted"
done
# ...and the same cmd is silent on a tree that has all six, so the loop above
# is not simply failing on everything.
all_six="$WORK/selftest-complete"
mkdir -p "$all_six/scripts/ci/testdata/bash"
for present in "${SELFTEST_PATHS[@]}"; do : >"$all_six/$present"; done
assert_exit_code "the self-test rule passes when all six are present" 0 \
  bash -c "cd '$all_six' && $selftest_cmd"
# Gated on applies_when.path_exists: a repo with no .editorconfig at all is
# core's quality.editorconfig finding, and one problem gets one finding.
assert_eq "bash.editorconfig-sh skips when there is no .editorconfig" "skip" \
  "$(cached_status "$DATA/bash-bare" bash.editorconfig-sh)"

echo "Testing bash stack — the compliant fixture"

for id in "${BASH_RULE_IDS[@]}"; do
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(cached_status "$DATA/bash-compliant" "$id")"
done

echo "Testing bash stack — severities follow decidability"

severity_of() {
  id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .severity' \
    "$BASELINE/stacks/bash.yaml"
}
# The four rules whose assertion is read out of a file or a filesystem are
# `required`; the three that judge free-form text, run an external tool, or
# cannot be satisfied by ccg-apply are not. That split is the house rule task
# 3 paid eight commits to learn, so it is asserted rather than described.
assert_eq "the decidable rules are required" "required required required" \
  "$(severity_of bash.lint-script) $(severity_of bash.semgrep-config) $(severity_of bash.precommit-hook)"
assert_eq "the rules that judge or execute are recommended" \
  "recommended recommended recommended" \
  "$(severity_of bash.lint-script-self-test) $(severity_of bash.editorconfig-sh) $(severity_of bash.shellcheck-clean)"

echo "Testing bash stack — bash.semgrep-config names the ids that are missing"

# The assertion is a yq query over the YAML, not a grep per id: the detail an
# operator reads is the list of ids the config lacks, and there is no
# hand-written negation anywhere in it.
sg_repo() {
  local dir="$WORK/sg-$1"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/script.sh"
  shift
  {
    printf 'rules:\n'
    printf '  - id: %s\n    languages: [generic]\n    severity: WARNING\n    message: x\n    pattern-regex: x\n' "$@"
  } >"$dir/.semgrep.yml"
  printf '%s' "$dir"
}
sg_partial="$(sg_repo partial no-eval no-backticks)" # nosemgrep: no-eval -- the rule ID string "no-eval" as data; generic mode matches the substring, not a shell keyword
assert_eq "bash.semgrep-config fails when only two of the seven are present" "fail" \
  "$(cached_status "$sg_partial" bash.semgrep-config)"
assert_contains "...and the detail names every missing id" \
  "$(cached_detail "$sg_partial" bash.semgrep-config)" \
  "no-curl-pipe-shell,rm-rf-unguarded-variable,no-predictable-tmp-path,function-naming-lower-snake-case,constant-should-be-readonly"

# A .semgrep.yml with no `rules:` key at all must be a fail naming all seven,
# not a query error and not a pass.
sg_empty="$WORK/sg-empty"
mkdir -p "$sg_empty"
printf '#!/usr/bin/env bash\necho hi\n' >"$sg_empty/script.sh"
printf '# nothing here yet\nfoo: bar\n' >"$sg_empty/.semgrep.yml"
assert_eq "bash.semgrep-config fails on a .semgrep.yml with no rules key" "fail" \
  "$(cached_status "$sg_empty" bash.semgrep-config)"
assert_contains "...naming all seven" \
  "$(cached_detail "$sg_empty" bash.semgrep-config)" "no-curl-pipe-shell,no-eval,"

echo "Testing bash stack — bash.precommit-hook asserts a scope, not one regex"

pc_repo() {
  local dir="$WORK/pc-$1"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/script.sh"
  printf '%s\n' "$2" >"$dir/.pre-commit-config.yaml"
  printf '%s' "$dir"
}
# An unscoped hook runs lint-bash.sh over every changed file, shell or not,
# and lint-bash.sh answers by running shfmt on a Markdown file. That is the
# failure the scope exists to prevent, and it is what this rule reports.
pc_unscoped="$(pc_repo unscoped 'repos:
  - repo: local
    hooks:
      - id: lint-bash
        name: lint-bash
        entry: scripts/ci/lint-bash.sh
        language: script')"
pc_other="$(pc_repo other 'repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: cef0300fd0fc4d2a87a85fa2093c6b283ea36f4b
    hooks:
      - id: check-yaml')"
# `bash scripts/ci/lint-bash.sh` is a legitimate entry and must be accepted:
# the assertion is that the linter is wired in, not that it is spelled as a
# bare path.
pc_wrapped="$(pc_repo wrapped 'repos:
  - repo: local
    hooks:
      - id: lint-bash
        name: lint-bash
        entry: bash scripts/ci/lint-bash.sh
        language: script
        files: \.sh$')"
assert_eq "bash.precommit-hook fails on a hook with no files scope" "fail" \
  "$(cached_status "$pc_unscoped" bash.precommit-hook)"
assert_eq "bash.precommit-hook fails when no hook runs the linter at all" "fail" \
  "$(cached_status "$pc_other" bash.precommit-hook)"
assert_eq "bash.precommit-hook accepts a wrapped entry" "pass" \
  "$(cached_status "$pc_wrapped" bash.precommit-hook)"

# The control for the entry anchor. pre-commit runs `entry` as a command and
# appends the file list, so the script has to BE the command; unanchored,
# this passed a required rule while linting nothing.
pc_echo="$(pc_repo echo 'repos:
  - repo: local
    hooks:
      - id: lint-bash
        name: lint-bash
        entry: echo scripts/ci/lint-bash.sh
        language: system
        files: \.sh$')"
assert_eq "bash.precommit-hook rejects an entry that merely names the script" "fail" \
  "$(cached_status "$pc_echo" bash.precommit-hook)"

echo "Testing bash stack — bash.ci-job, and the controls for each widening"

# ci_repo <name> <trigger block> <step lines...>: a repo whose single
# workflow carries exactly that trigger block and those step lines.
ci_repo() {
  local dir="$WORK/ci-$1" triggers="$2"
  mkdir -p "$dir/.github/workflows"
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/script.sh"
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

ci_plain="$(ci_repo plain "$BOTH_TRIGGERS" '- run: scripts/ci/lint-bash.sh $(git ls-files "*.sh")')"
ci_dotslash="$(ci_repo dotslash "$BOTH_TRIGGERS" '- run: ./scripts/ci/lint-bash.sh a.sh')"
ci_bash="$(ci_repo bashwrap "$BOTH_TRIGGERS" '- run: bash scripts/ci/lint-bash.sh a.sh')"
assert_eq "bash.ci-job accepts a bare path invocation" "pass" \
  "$(cached_status "$ci_plain" bash.ci-job)"
assert_eq "bash.ci-job accepts ./ and a bash wrapper" "pass pass" \
  "$(cached_status "$ci_dotslash" bash.ci-job) $(cached_status "$ci_bash" bash.ci-job)"

# THE NEGATIVE CONTROLS, one per widening the matcher makes. Each contains
# the words the widening would newly admit; a control that fails for some
# other reason cannot catch a loosening.
#
#   mention   the path in an echo. The anchor is what rejects it — drop the
#             command-position requirement and this goes green.
#   comment   the path in a `#` comment inside a real run: block. Same
#             anchor, different shape: the line has leading text.
#   iffalse   a step GitHub never runs. Dropping the if: false filter admits it.
#   pushonly  the invocation is real, but the workflow never sees a fork PR.
#             Dropping the same-file trigger requirement admits it.
#   splitfile triggers in one workflow, the invocation in another that has
#             none. Reading the two files independently admits it.
# A BLOCK SCALAR, not `- run: echo "TODO: …"`. The plain form contains `: `
# and is invalid YAML, so yq errored, the file was skipped, and this control
# reported a fail from the TRIGGER step having found no parseable workflow —
# a verdict reached for the wrong reason. Measured: with the plain form,
# deleting the command-position anchor left this assertion green, which is
# exactly the silent no-op a negative control exists to prevent.
ci_mention="$(ci_repo mention "$BOTH_TRIGGERS" '- run: |' \
  '    echo "TODO: wire up scripts/ci/lint-bash.sh one day"')"
ci_comment="$(ci_repo comment "$BOTH_TRIGGERS" '- run: |' \
  '    # scripts/ci/lint-bash.sh goes here eventually' '    true')"
ci_iffalse="$(ci_repo iffalse "$BOTH_TRIGGERS" '- if: false' \
  '  run: scripts/ci/lint-bash.sh a.sh')"
ci_pushonly="$(ci_repo pushonly 'on:
  push:' '- run: scripts/ci/lint-bash.sh a.sh')"
# Every control must be a workflow GitHub would actually accept, or it tests
# the YAML parser instead of the rule. One assertion for the whole set,
# because the failure mode is silent and applies to all of them equally.
for ci_fixture in "$ci_plain" "$ci_dotslash" "$ci_bash" "$ci_mention" \
  "$ci_comment" "$ci_iffalse" "$ci_pushonly"; do
  assert_eq "the $(basename "$ci_fixture") control is valid YAML" "ok" \
    "$(yq -o=json '.' "$ci_fixture/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"
done

assert_eq "bash.ci-job rejects a mention inside an echo" "fail" \
  "$(cached_status "$ci_mention" bash.ci-job)"
assert_eq "bash.ci-job rejects a mention in a comment inside a run block" "fail" \
  "$(cached_status "$ci_comment" bash.ci-job)"
assert_eq "bash.ci-job rejects a step disabled with if: false" "fail" \
  "$(cached_status "$ci_iffalse" bash.ci-job)"
assert_eq "bash.ci-job rejects a workflow triggered by push only" "fail" \
  "$(cached_status "$ci_pushonly" bash.ci-job)"

ci_split="$WORK/ci-split"
mkdir -p "$ci_split/.github/workflows"
printf '#!/usr/bin/env bash\necho hi\n' >"$ci_split/script.sh"
printf 'name: T\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' \
  >"$ci_split/.github/workflows/triggers.yml"
printf 'name: L\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  b:\n    runs-on: ubuntu-latest\n    steps:\n      - run: scripts/ci/lint-bash.sh a.sh\n' \
  >"$ci_split/.github/workflows/lint.yml"
assert_eq "bash.ci-job rejects triggers and invocation in different files" "fail" \
  "$(cached_status "$ci_split" bash.ci-job)"

# The finding must name the files it looked at, not report a bare exit
# status. tests/docs-claims.test.sh enforces this for every command rule in
# every manifest; this pins the sentence for the one most likely to be read.
assert_contains "bash.ci-job's detail names the workflows it scanned" \
  "$(cached_detail "$ci_mention" bash.ci-job)" "ci.yml"
assert_contains "bash.ci-job's detail on a repo with no workflows says so" \
  "$(cached_detail "$DATA/bash-bare" bash.ci-job)" "No workflow file under .github/workflows/"

echo "Testing bash stack — bash.editorconfig-sh"

ec_repo() {
  local dir="$WORK/ec-$1"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/script.sh"
  shift
  printf '%s\n' "$@" >"$dir/.editorconfig"
  printf '%s' "$dir"
}
ec_none="$(ec_repo none 'root = true' '' '[*]' 'indent_style = space')"
ec_partial="$(ec_repo partial 'root = true' '[*.sh]' 'indent_style = space' 'indent_size = 2')"
ec_cascade="$(ec_repo cascade 'root = true' '[*]' 'indent_style = space' 'indent_size = 2' \
  '' '[*.sh]' 'switch_case_indent = true' 'binary_next_line = false' 'space_redirects = false')"
ec_wrong="$(ec_repo wrong 'root = true' '[*.sh]' 'indent_style = tab' 'indent_size = 2' \
  'switch_case_indent = true' 'binary_next_line = false' 'space_redirects = false')"
assert_eq "bash.editorconfig-sh fails when there is no [*.sh] section" "fail" \
  "$(cached_status "$ec_none" bash.editorconfig-sh)"
assert_contains "...and names the settings that are unset" \
  "$(cached_detail "$ec_none" bash.editorconfig-sh)" "switch_case_indent"
assert_eq "bash.editorconfig-sh fails when the section is incomplete" "fail" \
  "$(cached_status "$ec_partial" bash.editorconfig-sh)"
# editorconfig cascades: a setting in [*] applies to *.sh unless [*.sh]
# overrides it. A rule that only read [*.sh] would report this compliant
# repository red.
assert_eq "bash.editorconfig-sh honours a value inherited from [*]" "pass" \
  "$(cached_status "$ec_cascade" bash.editorconfig-sh)"
assert_eq "bash.editorconfig-sh fails on a wrong value, not just a missing key" "fail" \
  "$(cached_status "$ec_wrong" bash.editorconfig-sh)"
assert_contains "...and names the value it found" \
  "$(cached_detail "$ec_wrong" bash.editorconfig-sh)" "indent_style is tab"

echo "Testing bash stack — bash.shellcheck-clean"

assert_eq "bash.shellcheck-clean fails on a repo whose script has findings" "fail" \
  "$(cached_status "$DATA/bash-dirty" bash.shellcheck-clean)"
assert_contains "...and names the offending file rather than dumping shellcheck" \
  "$(cached_detail "$DATA/bash-dirty" bash.shellcheck-clean)" "script.sh"
# The fixture directories this baseline itself ships are deliberately not
# clean — scripts/ci/testdata/bash/bad.sh exists to fail every tool. A rule
# that swept them would report every compliant repository red.
assert_eq "bash.shellcheck-clean ignores anything under a testdata directory" "pass" \
  "$(cached_status "$DATA/bash-compliant" bash.shellcheck-clean)"

# .ccgignore is the mechanism this project already documents for "this shell
# is fixture data", and detect_stacks obeys it. A rule that pruned a
# different set from the one that decided this manifest should load would
# report findings in files the engine had been told to ignore. Both
# directions, because a prune that ignored everything would also pass the
# first half.
sc_ignored="$WORK/sc-ignored"
mkdir -p "$sc_ignored/examples"
printf '#!/usr/bin/env bash\nset -euo pipefail\necho ok\n' >"$sc_ignored/script.sh"
printf '#!/usr/bin/env bash\ncd $1\necho $undefined_var\n' >"$sc_ignored/examples/dirty.sh"
assert_eq "bash.shellcheck-clean fails on a dirty script with no .ccgignore" "fail" \
  "$(cached_status "$sc_ignored" bash.shellcheck-clean)"
printf '# sample code, not production source\nexamples/\n' >"$sc_ignored/.ccgignore"
cache_reset
assert_eq "bash.shellcheck-clean honours .ccgignore" "pass" \
  "$(cached_status "$sc_ignored" bash.shellcheck-clean)"
# ...and an entry that names nothing must not prune everything.
printf '# nothing real\nno-such-directory\n' >"$sc_ignored/.ccgignore"
cache_reset
assert_eq "an unrelated .ccgignore entry prunes nothing" "fail" \
  "$(cached_status "$sc_ignored" bash.shellcheck-clean)"

# With no shellcheck on PATH the rule must say it could not check, not pass.
# A vacuous pass here is the silently-green-rule failure this project has
# shipped twice.
sc_cmd="$(id=bash.shellcheck-clean yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' \
  "$BASELINE/stacks/bash.yaml")"
sc_bash="$(command -v bash)"
sc_empty="$WORK/empty-bin"
mkdir -p "$sc_empty"
sc_out="$(cd "$DATA/bash-bare" && PATH="$sc_empty" "$sc_bash" -c "$sc_cmd" 2>&1)" && sc_rc=0 || sc_rc=$?
assert_eq "bash.shellcheck-clean fails when shellcheck is not installed" "1" "$sc_rc"
assert_contains "...and says so rather than blaming the repository" "$sc_out" \
  "shellcheck is not installed"

echo "Testing bash stack — ccg-apply"

applied="$WORK/applied"
cp -r "$DATA/bash-bare" "$applied"
"$APPLY" --repo "$applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
for id in bash.lint-script bash.semgrep-config bash.precommit-hook bash.ci-job \
  bash.shellcheck-clean; do
  assert_eq "$id passes after one ccg-apply" "pass" "$(cached_status "$applied" "$id")"
done
assert_eq "no required rule fails after one ccg-apply" "0" \
  "$(cached_audit "$applied" | jq '.score.required.fail')"
# The scaffolded lint script must be executable, or pre-commit's
# `language: script` hook cannot run it and the CI job fails on the first
# push. copy_asset preserves the asset's mode; this is what pins that.
assert_eq "the scaffolded lint script is executable" "yes" \
  "$([ -x "$applied/scripts/ci/lint-bash.sh" ] && echo yes || echo no)"
assert_eq "the scaffolded lint script is byte-identical to the asset" "" \
  "$(diff "$ASSETS/bash/lint-bash.sh" "$applied/scripts/ci/lint-bash.sh" || echo differs)"
assert_eq "the scaffolded workflow is byte-identical to the asset" "" \
  "$(diff "$ASSETS/bash/lint-workflow.yml" "$applied/.github/workflows/bash-lint.yml" || echo differs)"

# The two recommended rules ccg-apply cannot clear in one pass, each for a
# stated reason. bash.lint-script-self-test needs three files and the engine
# has no directory remedy; bash.editorconfig-sh was SKIPPED at the audit that
# chose the remedies (no .editorconfig existed yet) and so was never offered
# one on this run.
assert_eq "bash.lint-script-self-test still fails after ccg-apply" "fail" \
  "$(cached_status "$applied" bash.lint-script-self-test)"
assert_eq "bash.editorconfig-sh fails after the first ccg-apply" "fail" \
  "$(cached_status "$applied" bash.editorconfig-sh)"
"$APPLY" --repo "$applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
assert_eq "bash.editorconfig-sh passes after a second ccg-apply" "pass" \
  "$(cached_status "$applied" bash.editorconfig-sh)"

echo "Testing bash stack — the merge into .pre-commit-config.yaml"

# The first live append_unique in this project. Plan 2's idempotence
# assertion could never fail because every remedy before this one was a
# copy_asset, so the merge below is run TWICE directly rather than through
# ccg-apply — a second ccg-apply would find the rule already passing and
# apply no remedy at all, which proves nothing about the merge.
merge_rule="$(id=bash.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$BASELINE/stacks/bash.yaml" |
  jq -c '{id, remedy}')"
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
# require_serial is what stops pre-commit partitioning the file list across
# concurrent invocations, which makes ShellCheck raise SC1091 on every script
# that sources a helper it was not handed. Asserted on the merged output
# rather than on the fragment, because the fragment is only correct if it
# survives the merge.
assert_eq "the merged hook is serial, so ShellCheck sees every file at once" "true" \
  "$(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' \
    "$merged/.pre-commit-config.yaml")"
# The discriminating assertion: a merge that appended unconditionally would
# leave two `repo: local` entries and two lint-bash hooks here.
assert_eq "a second merge adds nothing" "$after_one" "$after_two"
assert_eq "there is exactly one repo: local entry after two merges" "1" \
  "$(yq '[.repos[] | select(.repo == "local")] | length' "$merged/.pre-commit-config.yaml")"
assert_eq "there is exactly one lint-bash hook after two merges" "1" \
  "$(yq '[.repos[].hooks[] | select(.id == "lint-bash")] | length' "$merged/.pre-commit-config.yaml")"
# ...and the merged file satisfies the very rule whose remedy produced it,
# read with that rule's own query out of the manifest rather than a copy of
# it here — a copy is a copy that can disagree.
merge_query="$(id=bash.precommit-hook yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.query' "$BASELINE/stacks/bash.yaml")"
assert_eq "bash.precommit-hook's own query is satisfied by the merged config" "true" \
  "$(yq -r "$merge_query" "$merged/.pre-commit-config.yaml")"

# THE SHARED `repo: local` NAMESPACE. Every stack that ships a project-local
# hook spells the block `repo: local`, because that is the only spelling
# pre-commit has. For as long as append_unique skipped an element whose key
# already matched, a repo holding ANY local block kept it and silently did
# not gain lint-bash — and tasks 5-7 each add a second local block, so
# whichever merged second would have been dropped in full.
#
# The assertion is the joined, ORDERED pair of hook ids rather than a count
# or a membership test: a count of 2 is satisfied by two copies of either
# side, "lint-bash is present" is satisfied by a merge that threw the repo's
# own hook away, and "something-else is present" is satisfied by the old
# behaviour of doing nothing at all. The fixture's `entry: true` is a YAML
# boolean on purpose: the rule's own query is read back below, and yq's
# test() errors on a non-string, which made a `required` rule report neither
# pass nor fail — so the fixture pins the `tostring` the manifest now carries.
collide="$WORK/collide"
mkdir -p "$collide"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: something-else\n        name: something else\n        entry: true\n        language: system\n' \
  >"$collide/.pre-commit-config.yaml"
merge_ok "$merge_rule" "$collide" "$ASSETS" 0
assert_eq "the merge lands lint-bash beside a local hook the repo already had" \
  "something-else,lint-bash" \
  "$(yq -r '[.repos[].hooks[].id] | join(",")' "$collide/.pre-commit-config.yaml")"
assert_eq "...in the one local block, not a second one" "1" \
  "$(yq '[.repos[] | select(.repo == "local")] | length' \
    "$collide/.pre-commit-config.yaml")"
assert_eq "...and the rule the remedy exists for is now satisfied" "true" \
  "$(yq -r "$merge_query" "$collide/.pre-commit-config.yaml")"
cp "$collide/.pre-commit-config.yaml" "$collide/after-one"
merge_ok "$merge_rule" "$collide" "$ASSETS" 0
assert_exit_code "...and a second merge into it changes nothing at all" 0 \
  cmp "$collide/after-one" "$collide/.pre-commit-config.yaml"

# ...and a target whose .repos is an array of scalars is a hard failure
# rather than a merge that silently does nothing. Plan 1 fixed this; the
# bash stack is the first manifest that can reach it.
scalars="$WORK/scalars"
mkdir -p "$scalars"
printf 'repos:\n  - local\n  - other\n' >"$scalars/.pre-commit-config.yaml"
assert_exit_code "append_unique refuses an array of scalars" 1 \
  apply_remedy "$merge_rule" "$scalars" "$ASSETS" 0

echo "Testing bash stack — the shipped assets satisfy the rules they scaffold"

# Every asset, exactly as ccg-apply writes it, measured against the rule it
# is the remedy for. Copied rather than hand-written so the check cannot
# drift from what ships.
asset_repo="$WORK/asset-repo"
mkdir -p "$asset_repo/.github/workflows" "$asset_repo/scripts/ci/testdata/bash"
printf '#!/usr/bin/env bash\necho hi\n' >"$asset_repo/script.sh"
cp "$ASSETS/bash/lint-bash.sh" "$asset_repo/scripts/ci/lint-bash.sh"
cp "$ASSETS/bash/lint-bash.test.sh" "$asset_repo/scripts/ci/lint-bash.test.sh"
cp "$ASSETS"/bash/testdata/bash/*.sh "$asset_repo/scripts/ci/testdata/bash/"
cp "$ASSETS/bash/semgrep.yml" "$asset_repo/.semgrep.yml"
cp "$ASSETS/bash/precommit-fragment.yaml" "$asset_repo/.pre-commit-config.yaml"
cp "$ASSETS/bash/lint-workflow.yml" "$asset_repo/.github/workflows/bash-lint.yml"
for id in bash.lint-script bash.lint-script-self-test bash.semgrep-config \
  bash.precommit-hook bash.ci-job bash.shellcheck-clean; do
  assert_eq "$id passes against the shipped assets" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done
# The shipped workflow is also evaluated by three `required` CORE rules the
# moment it lands. A mistake there is a red CI in every client repo on the
# day the stack is scaffolded — the exact risk task 3 recorded for
# assets/core/baseline.yml.
for id in quality.ci-permissions quality.actions-sha-pinned quality.no-static-aws-keys \
  quality.ci-workflow; do
  assert_eq "$id passes against the shipped bash workflow" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done

echo "Testing bash stack — this repository complies with its own bash rules"

# Dogfooding, byte-identical rather than merely present, so an edit to an
# asset that would break a client repo breaks this repo's CI in the same push.
for pair in "lint-bash.sh:scripts/ci/lint-bash.sh" \
  "lint-bash.test.sh:scripts/ci/lint-bash.test.sh" \
  "testdata/bash/good.sh:scripts/ci/testdata/bash/good.sh" \
  "testdata/bash/bad.sh:scripts/ci/testdata/bash/bad.sh" \
  "testdata/bash/only-shfmt.sh:scripts/ci/testdata/bash/only-shfmt.sh" \
  "testdata/bash/only-shellcheck.sh:scripts/ci/testdata/bash/only-shellcheck.sh" \
  "testdata/bash/only-semgrep.sh:scripts/ci/testdata/bash/only-semgrep.sh" \
  "semgrep.yml:.semgrep.yml" \
  "lint-workflow.yml:.github/workflows/bash-lint.yml"; do
  assert_eq "this repo ships assets/bash/${pair%%:*} verbatim" "" \
    "$(diff "$ASSETS/bash/${pair%%:*}" "$ROOT/${pair#*:}" || echo differs)"
done
# The one property of the shipped linter that is decidable without the
# toolchain installed, and it is the one that was wrong: `semgrep scan` exits
# 0 when it finds things, so `|| status=1` never fired and all seven house
# rules were decorative. The suite runs where semgrep may be absent — the
# measured proof lives in tests/docs-claims.test.sh, guarded on the tools —
# so this asserts the flag is there at all.
#
# THE INVOCATION, not the file. A bare `grep -- --error lint-bash.sh` matched
# the COMMENT beside the flag explaining why it is there, so deleting the flag
# and leaving the comment — the shape a careless revert takes — left this
# green, and on a machine without semgrep nothing else runs at all. Comment
# lines are dropped first, then the `semgrep scan` command and its two
# continuation lines are read.
semgrep_invocation() {
  grep -v '^[[:space:]]*#' "$1" | grep -A2 -F 'semgrep scan' | tr '\n' ' '
}
assert_eq "the shipped linter makes semgrep gate rather than report" "yes" \
  "$(case "$(semgrep_invocation "$ASSETS/bash/lint-bash.sh")" in
    *--error*) echo yes ;;
    *) echo no ;;
  esac)"
# ...and the extractor found an invocation at all, so the assertion above
# cannot pass on an empty string if the script is ever restructured.
assert_contains "...and the extractor actually found the semgrep command" \
  "$(semgrep_invocation "$ASSETS/bash/lint-bash.sh")" "semgrep scan --config"

assert_eq "this repo's own audit has no failing bash rule" "" \
  "$("$AUDIT" --repo "$ROOT" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '[.results[] | select(.stack == "bash" and .status == "fail") | .id] | join(", ")')"

# THE MERGE TALLY. Both halves: no merge failed, and the wrapper was
# actually used 4 times — a count of zero would satisfy the first
# assertion while proving nothing.
assert_eq "every unattended merge in this file succeeded" "" "${MERGE_FAILURES# }"
assert_eq "...and there were 4 of them" "4" "$MERGE_SEQ"

finish_tests
