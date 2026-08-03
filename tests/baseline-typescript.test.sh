#!/usr/bin/env bash
# Fixture-based assertions for baseline/stacks/typescript.yaml. Always
# --offline: no typescript rule reaches the network, and the suite must never
# need one.
#
# The stack manifest is loaded only for a repo detect_stacks reports as
# `typescript`, so every fixture here carries a root package.json. A fixture
# that lost that would not fail these assertions — it would make every one of
# them read an empty status — so the first assertion in the file is that the
# manifest is loaded at all.
#
# Several fixtures below are workflow `run:` lines written as single-quoted
# shell strings — `$(npm test)` and `${{ ... }}` are data this file writes
# into a YAML file, not substitutions it wants performed.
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
readonly MANIFEST="$BASELINE/stacks/typescript.yaml"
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

readonly TS_RULE_IDS=(
  ts.tsconfig ts.strict ts.strict-explicit ts.declaration-map ts.eslint-config
  ts.prettier ts.test-runner ts.ci-runs-tests ts.exports-field
  ts.exports-package-json ts.publish-access ts.publish-provenance
  ts.repository-url ts.files-allowlist ts.no-install-scripts ts.dependabot
)

# ts_repo <name> [package.json body] → the repo dir. A repo detect_stacks
# reports as `typescript` and nothing else: one package.json, no shell script,
# no *.py. Every scratch fixture below starts here, so a rule's verdict cannot
# come from some other stack's manifest.
ts_repo() {
  local dir="$WORK/$1"
  mkdir -p "$dir"
  printf '%s\n' "${2:-\{\"name\": \"scratch\", \"version\": \"0.0.0\"\}}" >"$dir/package.json"
  printf '%s' "$dir"
}

echo "Testing typescript stack — the manifest is loaded, and only for a ts repo"

assert_eq "the typescript stack is detected on the bare fixture" "typescript" \
  "$(cached_audit "$DATA/ts-bare" | jq -r '.stacks | join(",")')"
assert_eq "every typescript rule is present in that report" "${#TS_RULE_IDS[@]}" \
  "$(cached_audit "$DATA/ts-bare" | jq '[.results[] | select(.stack == "typescript")] | length')"
assert_eq "...and the manifest holds exactly those rules and no others" "" \
  "$(cached_audit "$DATA/ts-bare" |
    jq -r --arg want "$(printf '%s\n' "${TS_RULE_IDS[@]}" | sort | tr '\n' ' ')" '
      ([.results[] | select(.stack == "typescript") | .id] | sort | join(" ") + " ") as $got
      | if $got == $want then "" else "got: \($got)" end')"
# A repo with no package.json must not be audited against this manifest at
# all. Without this, every "fails on the bare fixture" assertion below could
# be satisfied by a rule that is simply never loaded.
assert_eq "no typescript rule is loaded for a repo with no package.json" "0" \
  "$(cached_audit "$DATA/bare" | jq '[.results[] | select(.stack == "typescript")] | length')"

echo "Testing typescript stack — the bare fixture, rule by rule"

# The WHOLE table, not just the failures, and each expectation carries its
# reason. "Everything fails on the bare fixture" is untrue here and asserting
# it would have meant bending the rules until it was: two rules are vacuous on
# a package.json with nothing in it, and three cannot reach a verdict without
# a file or a remote the bare fixture does not have.
bare_expect() { # <rule id> <expected status>
  assert_eq "$1 is $2 on the bare fixture" "$2" "$(cached_status "$DATA/ts-bare" "$1")"
}
bare_expect ts.tsconfig fail
bare_expect ts.eslint-config fail
bare_expect ts.prettier fail
bare_expect ts.test-runner fail
bare_expect ts.ci-runs-tests fail
bare_expect ts.exports-field fail
bare_expect ts.publish-access fail
bare_expect ts.publish-provenance fail
bare_expect ts.files-allowlist fail
# Vacuous, and correctly so: the footgun each of these describes does not
# exist in a package.json that has neither field. Asserted rather than
# omitted, because a `required` rule passing on the worst fixture in the suite
# is exactly the shape somebody should have to justify.
bare_expect ts.exports-package-json pass
bare_expect ts.no-install-scripts pass
# Gated: the file or the remote they read is not there, and another rule
# reports each absence — ts.tsconfig for the first two, core's
# quality.dependabot for the third.
bare_expect ts.strict skip
bare_expect ts.strict-explicit skip
bare_expect ts.declaration-map skip
bare_expect ts.dependabot skip
bare_expect ts.repository-url skip

echo "Testing typescript stack — the compliant fixture"

for id in "${TS_RULE_IDS[@]}"; do
  expected="pass"
  # No .git, so there is no origin to compare package.json against. The rule's
  # own fixtures are further down, with a real remote.
  [ "$id" = "ts.repository-url" ] && expected="skip"
  assert_eq "$id is $expected on the compliant fixture" "$expected" \
    "$(cached_status "$DATA/ts-compliant" "$id")"
done
assert_eq "no required TYPESCRIPT rule fails on the compliant fixture" "" \
  "$(cached_audit "$DATA/ts-compliant" |
    jq -r '[.results[] | select(.stack == "typescript" and .severity == "required"
            and .status == "fail") | .id] | join(", ")')"

echo "Testing typescript stack — severities follow decidability"

severity_of() {
  id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$MANIFEST"
}
assert_eq "the five decidable-and-non-negotiable rules are required" \
  "required required required required required" \
  "$(severity_of ts.tsconfig) $(severity_of ts.strict) $(severity_of ts.eslint-config) $(severity_of ts.test-runner) $(severity_of ts.exports-package-json)"
assert_eq "...and nothing else in the stack is" "11" \
  "$(yq -r '[.rules[] | select(.severity == "recommended")] | length' "$MANIFEST")"
# The two that a first draft had at `required`. Both are judgements rather
# than readings, and core already demoted its own copy of the second one, so
# the pair is asserted by name: a later edit promoting either has to argue
# with this line first.
assert_eq "the two judgement rules are recommended, not required" "recommended recommended" \
  "$(severity_of ts.strict-explicit) $(severity_of ts.ci-runs-tests)"
assert_eq "...and core's quality.ci-runs-precommit still is too, which is the precedent" \
  "recommended required" \
  "$(id=quality.ci-runs-precommit yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/core.yaml") $(id=quality.ci-workflow yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/core.yaml")"

echo "Testing typescript stack — ts.strict reads JSONC, which jq alone cannot"

# The measurement the two command checks exist for. A `tsc --init` tsconfig is
# JSONC, both engines the file_matches path could use reject it outright, and
# _ccg_check_file_matches turns that into a fail — on a repository whose file
# says "strict": true.
readonly JSONC_TSCONFIG='{
  "compilerOptions": {
    /* Language and Environment */
    "target": "es2022",                  /* Set the JavaScript language version. */
    // "lib": [],                        /* Specify a set of bundled library declarations. */
    "strict": true,                      /* Enable all strict type-checking options. */
    "declarationMap": true,
  }
}'
jsonc_probe="$WORK/jsonc-probe.json"
printf '%s\n' "$JSONC_TSCONFIG" >"$jsonc_probe"
assert_exit_code "jq cannot read a tsc --init tsconfig at all" 5 \
  jq -r '.compilerOptions.strict' "$jsonc_probe"
assert_exit_code "...and neither can yq" 1 \
  yq -r '.compilerOptions.strict' "$jsonc_probe"

# tsconfig_repo <name> <tsconfig body> → a ts repo carrying that tsconfig.
tsconfig_repo() {
  local dir
  dir="$(ts_repo "tsc-$1")"
  printf '%s\n' "$2" >"$dir/tsconfig.json"
  printf '%s' "$dir"
}
tsc_plain="$(tsconfig_repo plain '{"compilerOptions": {"strict": true, "declarationMap": true}}')"
tsc_jsonc="$(tsconfig_repo jsonc "$JSONC_TSCONFIG")"
assert_eq "all three tsconfig rules pass on plain JSON" "pass pass pass" \
  "$(cached_status "$tsc_plain" ts.strict) $(cached_status "$tsc_plain" ts.strict-explicit) $(cached_status "$tsc_plain" ts.declaration-map)"
assert_eq "...and on the JSONC file jq and yq both refused" "pass pass pass" \
  "$(cached_status "$tsc_jsonc" ts.strict) $(cached_status "$tsc_jsonc" ts.strict-explicit) $(cached_status "$tsc_jsonc" ts.declaration-map)"

# THE COMMENT STRIPPER IS A CHARACTER SCANNER, NOT A REGEX, and this is the
# fixture that says so. `s|//.*||` on the second line would truncate the URL,
# leaving `"paths": {"@x/*": ["./src/x` and an unparseable document — which
# reads as a fail, i.e. exactly the same verdict a genuinely non-strict repo
# gets. So the assertion is a PASS on a file whose strictness is only
# reachable through the stripper.
tsc_slashes="$(tsconfig_repo slashes '{
  // a comment, so the stripper runs at all
  "compilerOptions": {"strict": true, "declarationMap": true},
  "docs": "https://example.invalid/a//b",
  "notacomment": "/* still a string */",
  "escaped": "a\" // still a string"
}')"
assert_eq "the stripper leaves // and /* inside strings alone" "pass pass pass" \
  "$(cached_status "$tsc_slashes" ts.strict) $(cached_status "$tsc_slashes" ts.strict-explicit) $(cached_status "$tsc_slashes" ts.declaration-map)"

tsc_false="$(tsconfig_repo false '{"compilerOptions": {"strict": false}}')"
tsc_absent="$(tsconfig_repo absent '{"compilerOptions": {"target": "es2022"}}')"
tsc_broken="$(tsconfig_repo broken '{"compilerOptions":')"
tsc_extends="$(tsconfig_repo extends '{"extends": "@tsconfig/strictest/tsconfig.json"}')"
assert_eq "ts.strict fails on false, on absent, and on an unreadable file" "fail fail fail" \
  "$(cached_status "$tsc_false" ts.strict) $(cached_status "$tsc_absent" ts.strict) $(cached_status "$tsc_broken" ts.strict)"
# Three different findings, not one status three times: an operator who reads
# only the detail has to be able to tell them apart.
assert_contains "...and says which, for an explicit false" \
  "$(cached_detail "$tsc_false" ts.strict)" "sets compilerOptions.strict to false"
assert_contains "...for an absent key" \
  "$(cached_detail "$tsc_absent" ts.strict)" "does not set compilerOptions.strict and extends nothing"
assert_contains "...and for a file it could not read at all" \
  "$(cached_detail "$tsc_broken" ts.strict)" "cannot be read as JSON or as JSONC"
# jq's `//` discards `false` as readily as `null`, so a reader written
# `.strict // null` reports an explicitly disabled option as "not set" — the
# right verdict for the wrong reason, and the same trap SCHEMA.md records for
# an unquoted `expect: false`. Both rules read the key with `has` instead, and
# these are the two assertions that would go red if either stopped.
tsc_dmap_false="$(tsconfig_repo dmapfalse '{"compilerOptions": {"declarationMap": false}}')"
assert_contains "ts.declaration-map tells an explicit false from an absent key" \
  "$(cached_detail "$tsc_dmap_false" ts.declaration-map)" \
  "sets compilerOptions.declarationMap to false"
echo "Testing typescript stack — the ts.strict / ts.strict-explicit split"

# THE SPLIT. ts.strict is `required` and must not redden a repository whose
# base config may well turn strict on; ts.strict-explicit is `recommended`
# and is the rule that says the file does not declare it itself. Both
# directions on one fixture, because either half alone is satisfied by a rule
# that never reaches a verdict.
assert_eq "ts.strict passes a tsconfig that defers to an extends" "pass" \
  "$(cached_status "$tsc_extends" ts.strict)"
assert_eq "...and ts.strict-explicit is the rule that reports it" "fail" \
  "$(cached_status "$tsc_extends" ts.strict-explicit)"
assert_contains "...naming the base neither rule reads" \
  "$(cached_detail "$tsc_extends" ts.strict-explicit)" "it extends \"@tsconfig/strictest/tsconfig.json\""
# The pass has no detail worth reading — `command succeeded` — which is
# exactly why the second rule exists rather than a softer message on the
# first. Asserted, because it is the whole argument for the split.
assert_eq "...and ts.strict's pass says nothing an operator could act on" "command succeeded" \
  "$(cached_detail "$tsc_extends" ts.strict)"
# An array-valued extends (TypeScript 5.0) is the same case and must not
# fall through the string branch into a required failure.
tsc_extends_array="$(tsconfig_repo extendsarray '{"extends": ["./base.json", "@tsconfig/node20/tsconfig.json"]}')"
assert_eq "an array extends is treated the same way by both rules" "pass fail" \
  "$(cached_status "$tsc_extends_array" ts.strict) $(cached_status "$tsc_extends_array" ts.strict-explicit)"
# `strict: false` UNDER an extends is still decidably off — the local file
# overrides the base — so the required rule must keep failing there. Without
# this, "pass when extends is present" is one edit away from a required rule
# that cannot fail at all.
tsc_extends_false="$(tsconfig_repo extendsfalse '{"extends": "./base.json", "compilerOptions": {"strict": false}}')"
assert_eq "an explicit false under an extends still fails the required rule" "fail fail" \
  "$(cached_status "$tsc_extends_false" ts.strict) $(cached_status "$tsc_extends_false" ts.strict-explicit)"
# The two rules overlap deliberately on the shapes that are both decidably
# off and undeclared; asserted so the overlap is a choice rather than a
# surprise in a report.
assert_eq "the two rules overlap on an explicit false and an unreadable file" \
  "fail fail fail fail" \
  "$(cached_status "$tsc_false" ts.strict) $(cached_status "$tsc_false" ts.strict-explicit) $(cached_status "$tsc_broken" ts.strict) $(cached_status "$tsc_broken" ts.strict-explicit)"
assert_eq "...and both fail an absent strict with no extends at all" "fail fail" \
  "$(cached_status "$tsc_absent" ts.strict) $(cached_status "$tsc_absent" ts.strict-explicit)"

# declarationMap is read independently of strict. Without this, both rules
# could be reading the same key and the compliant fixture would never notice.
tsc_strict_only="$(tsconfig_repo strictonly '{"compilerOptions": {"strict": true}}')"
tsc_dmap_only="$(tsconfig_repo dmaponly '{"compilerOptions": {"declarationMap": true}}')"
assert_eq "ts.strict and ts.declaration-map read different keys" "pass fail fail pass" \
  "$(cached_status "$tsc_strict_only" ts.strict) $(cached_status "$tsc_strict_only" ts.declaration-map) $(cached_status "$tsc_dmap_only" ts.strict) $(cached_status "$tsc_dmap_only" ts.declaration-map)"

echo "Testing typescript stack — ts.eslint-config knows six filenames"

for ext in js mjs cjs ts mts cts; do
  d="$(ts_repo "eslint-$ext")"
  : >"$d/eslint.config.$ext"
  assert_eq "ts.eslint-config accepts eslint.config.$ext" "pass" \
    "$(cached_status "$d" ts.eslint-config)"
done
eslintrc="$(ts_repo eslintrc)"
printf '{}\n' >"$eslintrc/.eslintrc.json"
assert_eq "ts.eslint-config rejects the eslintrc format ESLint 9 stopped reading" "fail" \
  "$(cached_status "$eslintrc" ts.eslint-config)"
assert_contains "...and says so rather than reporting no config at all" \
  "$(cached_detail "$eslintrc" ts.eslint-config)" "which is the eslintrc format"
assert_contains "ts.eslint-config's detail on a repo with neither names what it looked for" \
  "$(cached_detail "$DATA/ts-bare" ts.eslint-config)" "eslint.config.{js,mjs,cjs,ts,mts,cts}"

echo "Testing typescript stack — ts.prettier accepts a file or the package.json key"

pretty_file="$(ts_repo prettier-file)"
printf '{}\n' >"$pretty_file/.prettierrc.json"
pretty_cfg="$(ts_repo prettier-cfg)"
: >"$pretty_cfg/prettier.config.mjs"
pretty_key="$(ts_repo prettier-key '{"name": "k", "prettier": {"semi": false}}')"
pretty_none="$(ts_repo prettier-none '{"name": "n", "prettierIgnore": true}')"
assert_eq "ts.prettier accepts .prettierrc.json, prettier.config.mjs and the package.json key" \
  "pass pass pass" \
  "$(cached_status "$pretty_file" ts.prettier) $(cached_status "$pretty_cfg" ts.prettier) $(cached_status "$pretty_key" ts.prettier)"
# The control for the package.json branch: a key that merely CONTAINS the word
# is not the key, which a grep over the file would have accepted.
assert_eq "ts.prettier is not satisfied by a package.json key that merely looks like it" "fail" \
  "$(cached_status "$pretty_none" ts.prettier)"

echo "Testing typescript stack — ts.test-runner rejects npm init's placeholder"

tr_placeholder="$(ts_repo tr-placeholder '{"name": "p", "devDependencies": {"vitest": "^3.2.4"},
  "scripts": {"test": "echo \"Error: no test specified\" && exit 1"}}')"
tr_no_dep="$(ts_repo tr-nodep '{"name": "p", "scripts": {"test": "vitest run"}}')"
tr_runtime_dep="$(ts_repo tr-runtimedep '{"name": "p", "dependencies": {"vitest": "^3.2.4"},
  "scripts": {"test": "vitest run"}}')"
tr_no_script="$(ts_repo tr-noscript '{"name": "p", "devDependencies": {"vitest": "^3.2.4"}}')"
tr_ok="$(ts_repo tr-ok '{"name": "p", "devDependencies": {"vitest": "^3.2.4"},
  "scripts": {"test": "vitest run --coverage"}}')"
assert_eq "ts.test-runner passes only when both halves are real" "pass" \
  "$(cached_status "$tr_ok" ts.test-runner)"
assert_eq "...and fails on npm init's placeholder, a missing devDependency, a runtime dependency, and a missing script" \
  "fail fail fail fail" \
  "$(cached_status "$tr_placeholder" ts.test-runner) $(cached_status "$tr_no_dep" ts.test-runner) $(cached_status "$tr_runtime_dep" ts.test-runner) $(cached_status "$tr_no_script" ts.test-runner)"

echo "Testing typescript stack — ts.ci-runs-tests, and the controls for each widening"

# ci_repo <name> <trigger block> <step lines...>: a ts repo whose single
# workflow carries exactly that trigger block and those step lines.
ci_repo() {
  local dir triggers="$2"
  dir="$(ts_repo "ci-$1")"
  mkdir -p "$dir/.github/workflows"
  shift 2
  {
    printf 'name: CI\n%s\n' "$triggers"
    printf 'permissions:\n  contents: read\njobs:\n  test:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n'
    printf '      %s\n' "$@"
  } >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}
readonly BOTH_TRIGGERS='on:
  push:
  pull_request:'

ci_npm="$(ci_repo npm "$BOTH_TRIGGERS" '- run: npm ci && npm test')"
ci_run="$(ci_repo run "$BOTH_TRIGGERS" '- run: npm run test')"
ci_pnpm="$(ci_repo pnpm "$BOTH_TRIGGERS" '- run: pnpm test')"
ci_yarn="$(ci_repo yarn "$BOTH_TRIGGERS" '- run: yarn run test')"
ci_bun="$(ci_repo bun "$BOTH_TRIGGERS" '- run: bun run test')"
ci_suffix="$(ci_repo suffix "$BOTH_TRIGGERS" '- run: npm run test:ci')"
ci_vitest="$(ci_repo vitest "$BOTH_TRIGGERS" '- run: npx vitest run --coverage')"
for pair in "npm:$ci_npm" "run:$ci_run" "pnpm:$ci_pnpm" "yarn:$ci_yarn" "bun:$ci_bun" \
  "test-colon-suffix:$ci_suffix" "npx-vitest:$ci_vitest"; do
  assert_eq "ts.ci-runs-tests accepts the ${pair%%:*} spelling" "pass" \
    "$(cached_status "${pair#*:}" ts.ci-runs-tests)"
done

# THE NEGATIVE CONTROLS, one per widening the matcher makes. Each contains the
# words the widening would newly admit; a control that fails for some other
# reason cannot catch a loosening. A BLOCK SCALAR for the echo and comment
# cases: `- run: echo "TODO: …"` is a plain scalar containing `: `, which is
# invalid YAML, so yq would error, the file would be skipped, and the control
# would report a fail from the TRIGGER step instead of from the anchor.
ci_mention="$(ci_repo mention "$BOTH_TRIGGERS" '- run: |' \
  '    echo "TODO: wire up npm test one day"')"
ci_comment="$(ci_repo comment "$BOTH_TRIGGERS" '- run: |' \
  '    # npm test goes here eventually' '    true')"
ci_iffalse="$(ci_repo iffalse "$BOTH_TRIGGERS" '- if: false' '  run: npm test')"
ci_pushonly="$(ci_repo pushonly 'on:
  push:' '- run: npm test')"
ci_testbuild="$(ci_repo testbuild "$BOTH_TRIGGERS" '- run: npm run testbuild')"
# Every control must be a workflow GitHub would actually accept, or it tests
# the YAML parser instead of the rule.
for ci_fixture in "$ci_npm" "$ci_suffix" "$ci_vitest" "$ci_mention" "$ci_comment" \
  "$ci_iffalse" "$ci_pushonly" "$ci_testbuild"; do
  assert_eq "the $(basename "$ci_fixture") control is valid YAML" "ok" \
    "$(yq -o=json '.' "$ci_fixture/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"
done
assert_eq "ts.ci-runs-tests rejects a mention inside an echo" "fail" \
  "$(cached_status "$ci_mention" ts.ci-runs-tests)"
assert_eq "ts.ci-runs-tests rejects a mention in a comment inside a run block" "fail" \
  "$(cached_status "$ci_comment" ts.ci-runs-tests)"
assert_eq "ts.ci-runs-tests rejects a step disabled with if: false" "fail" \
  "$(cached_status "$ci_iffalse" ts.ci-runs-tests)"
assert_eq "ts.ci-runs-tests rejects a workflow triggered by push only" "fail" \
  "$(cached_status "$ci_pushonly" ts.ci-runs-tests)"
assert_eq "ts.ci-runs-tests rejects a script whose name merely starts with test" "fail" \
  "$(cached_status "$ci_testbuild" ts.ci-runs-tests)"

# THE FALSE-FAIL POPULATION, measured rather than described. Every shape
# below genuinely runs this repository's tests and is reported red, which is
# why the rule is `recommended` and not `required`. Asserting today's verdict
# is what makes narrowing the population later a visible change rather than a
# silent one; a rule that quietly started passing `make test` would otherwise
# move through this suite without a single assertion noticing.
ci_reusable="$(ts_repo ci-reusable)"
mkdir -p "$ci_reusable/.github/workflows"
printf 'name: CI\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  call:\n    uses: ./.github/workflows/reusable.yml\n' \
  >"$ci_reusable/.github/workflows/ci.yml"
printf 'name: R\non:\n  workflow_call:\npermissions:\n  contents: read\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: npm test\n' \
  >"$ci_reusable/.github/workflows/reusable.yml"
ci_make="$(ci_repo make "$BOTH_TRIGGERS" '- run: make test')"
ci_turbo="$(ci_repo turbo "$BOTH_TRIGGERS" '- run: npx turbo run test')"
ci_nx="$(ci_repo nx "$BOTH_TRIGGERS" '- run: npx nx run-many -t test')"
ci_recursive="$(ci_repo recursive "$BOTH_TRIGGERS" '- run: pnpm -r test')"
ci_workspaces="$(ci_repo workspaces "$BOTH_TRIGGERS" '- run: yarn workspaces foreach run test')"
ci_envprefix="$(ci_repo envprefix "$BOTH_TRIGGERS" '- run: CI=1 npm test')"
for pair in "reusable-caller:$ci_reusable" "make:$ci_make" "turbo:$ci_turbo" \
  "nx:$ci_nx" "pnpm-recursive:$ci_recursive" "yarn-workspaces:$ci_workspaces" \
  "env-prefix:$ci_envprefix"; do
  assert_eq "ts.ci-runs-tests does not recognise the ${pair%%:*} spelling (documented)" "fail" \
    "$(cached_status "${pair#*:}" ts.ci-runs-tests)"
done

# ...and the one documented FALSE PASS, in the other direction: a `run:`
# heredoc body is data, not commands, but every line of it looks like command
# position to a line-oriented matcher. bash.ci-job and cfn.ci-job have the
# same hole; asserting it here keeps it a known residual rather than a
# discovery.
ci_heredoc="$(ci_repo heredoc "$BOTH_TRIGGERS" '- run: |' \
  "    cat <<'EOF' >notes.txt" '    npm test' '    EOF')"
assert_eq "a heredoc body counts as command position, and passes (documented)" "pass" \
  "$(cached_status "$ci_heredoc" ts.ci-runs-tests)"
assert_eq "...and the heredoc control is valid YAML" "ok" \
  "$(yq -o=json '.' "$ci_heredoc/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"

ci_split="$(ts_repo ci-split)"
mkdir -p "$ci_split/.github/workflows"
printf 'name: T\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' \
  >"$ci_split/.github/workflows/triggers.yml"
printf 'name: L\non:\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  b:\n    runs-on: ubuntu-latest\n    steps:\n      - run: npm test\n' \
  >"$ci_split/.github/workflows/test.yml"
assert_eq "ts.ci-runs-tests rejects triggers and invocation in different files" "fail" \
  "$(cached_status "$ci_split" ts.ci-runs-tests)"

# The finding must name the files it looked at, not report a bare exit status.
assert_contains "ts.ci-runs-tests' detail names the workflows it scanned" \
  "$(cached_detail "$ci_mention" ts.ci-runs-tests)" "ci.yml"
assert_contains "ts.ci-runs-tests' detail on a repo with no workflows says so" \
  "$(cached_detail "$DATA/ts-bare" ts.ci-runs-tests)" "No workflow file under .github/workflows/"

echo "Testing typescript stack — ts.exports-package-json, the sharpest rule here"

ex_absent="$(ts_repo ex-absent '{"name": "x", "main": "./dist/index.js"}')"
ex_string="$(ts_repo ex-string '{"name": "x", "exports": "./dist/index.js"}')"
ex_object_without="$(ts_repo ex-without '{"name": "x", "exports": {".": "./dist/index.js"}}')"
ex_conditions="$(ts_repo ex-conditions '{"name": "x",
  "exports": {"types": "./dist/index.d.ts", "default": "./dist/index.js"}}')"
ex_with="$(ts_repo ex-with '{"name": "x",
  "exports": {".": "./dist/index.js", "./package.json": "./package.json"}}')"
assert_eq "ts.exports-package-json is vacuous when there is no exports map" "pass" \
  "$(cached_status "$ex_absent" ts.exports-package-json)"
assert_eq "...and passes when ./package.json is listed" "pass" \
  "$(cached_status "$ex_with" ts.exports-package-json)"
# The string shorthand is the shape a query written with a bare `has` would
# have ERRORED on rather than judged — the right verdict for the wrong reason,
# and green the day somebody made it defensive.
assert_eq "ts.exports-package-json fails on the string shorthand" "fail" \
  "$(cached_status "$ex_string" ts.exports-package-json)"
assert_contains "...by evaluating the query rather than erroring on it" \
  "$(cached_detail "$ex_string" ts.exports-package-json)" "is false, want true"
assert_eq "ts.exports-package-json fails on a subpath map and a conditions map without it" \
  "fail fail" \
  "$(cached_status "$ex_object_without" ts.exports-package-json) $(cached_status "$ex_conditions" ts.exports-package-json)"
# A NULL TARGET IS HOW exports BLOCKS A SUBPATH, so the key being present is
# not the assertion — the value being non-null is. `has` alone accepted this.
ex_null="$(ts_repo ex-null '{"name": "x",
  "exports": {".": "./dist/index.js", "./package.json": null}}')"
assert_eq "ts.exports-package-json fails on a null ./package.json target" "fail" \
  "$(cached_status "$ex_null" ts.exports-package-json)"
# ...and the identity wildcard really does export package.json, so failing it
# was a false red. Only the identity form: a wildcard pointing into dist maps
# package.json to dist/package.json and is still the defect.
ex_wildcard="$(ts_repo ex-wildcard '{"name": "x", "exports": {"./*": "./*"}}')"
ex_wildcard_dist="$(ts_repo ex-wildcarddist '{"name": "x", "exports": {"./*": "./dist/*"}}')"
assert_eq "ts.exports-package-json accepts the identity wildcard and only that" "pass fail" \
  "$(cached_status "$ex_wildcard" ts.exports-package-json) $(cached_status "$ex_wildcard_dist" ts.exports-package-json)"

# ...and it is deliberately NOT gated on private, unlike the other five: the
# resolver throws inside the repository's own monorepo tooling too.
ex_private="$(ts_repo ex-private '{"name": "x", "private": true,
  "exports": {".": "./dist/index.js"}}')"
assert_eq "ts.exports-package-json still fails for a private package" "fail" \
  "$(cached_status "$ex_private" ts.exports-package-json)"

echo "Testing typescript stack — private: true is the library gate, and it is the only one"

# The five rules that begin `(.private == true) or …`. The fixture is
# otherwise as bare as ts-bare, so a pass here cannot come from the package
# satisfying the rule some other way.
private_app="$(ts_repo private-app '{"name": "@ccg-labs/app", "version": "0.0.0", "private": true}')"
for id in ts.exports-field ts.publish-access ts.publish-provenance \
  ts.files-allowlist; do
  assert_eq "$id passes for a private package" "pass" \
    "$(cached_status "$private_app" "$id")"
  assert_eq "...and fails for the same package without private: true" "fail" \
    "$(cached_status "$DATA/ts-bare" "$id")"
done
# npm reads `private` with a plain truthiness check, so a string or a number
# keeps a package off the registry exactly as the boolean does — and a rule
# spelled `.private == true` would report five findings against a package
# that cannot be published at all. Both directions: JavaScript's falsy values
# must NOT open the gate, or "truthiness" degenerates into "the key exists".
priv_string="$(ts_repo priv-string '{"name": "@ccg-labs/app", "private": "true"}')"
priv_one="$(ts_repo priv-one '{"name": "@ccg-labs/app", "private": 1}')"
priv_zero="$(ts_repo priv-zero '{"name": "@ccg-labs/app", "private": 0}')"
priv_empty="$(ts_repo priv-empty '{"name": "@ccg-labs/app", "private": ""}')"
priv_false="$(ts_repo priv-false '{"name": "@ccg-labs/app", "private": false}')"
assert_eq "a truthy private opens the gate whatever its type" "pass pass" \
  "$(cached_status "$priv_string" ts.exports-field) $(cached_status "$priv_one" ts.exports-field)"
assert_eq "...and a falsy one does not" "fail fail fail" \
  "$(cached_status "$priv_zero" ts.exports-field) $(cached_status "$priv_empty" ts.exports-field) $(cached_status "$priv_false" ts.exports-field)"
# ...measured on ALL FOUR queries, not just one of them. The expression is
# copied four times and a drift in any copy is otherwise invisible: a rule
# spelled `(.private != null)` would open the gate for `private: 0` and no
# assertion aimed at ts.exports-field would notice.
gate_row() { # <repo> → the four verdicts, in manifest order
  printf '%s %s %s %s' \
    "$(cached_status "$1" ts.exports-field)" \
    "$(cached_status "$1" ts.publish-access)" \
    "$(cached_status "$1" ts.publish-provenance)" \
    "$(cached_status "$1" ts.files-allowlist)"
}
assert_eq "every copy of the gate opens for a truthy private" "pass pass pass pass" \
  "$(gate_row "$priv_string")"
assert_eq "...and every copy stays shut for a falsy one" "fail fail fail fail" \
  "$(gate_row "$priv_zero")"
# The bare fixture and the private one differ in exactly that one key, so the
# eight assertions above cannot be measuring anything else.
assert_eq "the two fixtures differ only in private and the fields nothing reads" "true" \
  "$(jq -s -r '(.[0] | del(.description)) as $bare | (.[1] | del(.private)) as $priv
    | ($bare | .name = "x") == ($priv | .name = "x")' \
    "$DATA/ts-bare/package.json" "$private_app/package.json")"

echo "Testing typescript stack — ts.publish-access is about scoped names"

pa_unscoped="$(ts_repo pa-unscoped '{"name": "plain-thing", "version": "1.0.0"}')"
pa_scoped="$(ts_repo pa-scoped '{"name": "@ccg-labs/thing", "version": "1.0.0"}')"
pa_set="$(ts_repo pa-set '{"name": "@ccg-labs/thing", "version": "1.0.0",
  "publishConfig": {"access": "restricted"}}')"
assert_eq "ts.publish-access does not apply to an unscoped package" "pass" \
  "$(cached_status "$pa_unscoped" ts.publish-access)"
assert_eq "...fails for a scoped one that says nothing" "fail" \
  "$(cached_status "$pa_scoped" ts.publish-access)"
# `restricted`, not `public`: the rule asserts that the decision was MADE, not
# which way it went, and a rule demanding "public" would report a deliberately
# private scoped package red.
assert_eq "...and accepts restricted as readily as public" "pass" \
  "$(cached_status "$pa_set" ts.publish-access)"
# ...so ccg-apply must not choose for a repository that has never said. The
# rule that accepts either value cannot have a remedy that writes one of them
# unattended; ts.publish-provenance, whose value has one correct setting and
# no bearing on who may install the package, keeps its merge.
assert_eq "ts.publish-access has no unattended remedy, and provenance does" \
  "manual merge_asset" \
  "$(id=ts.publish-access yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$MANIFEST") $(id=ts.publish-provenance yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$MANIFEST")"
assert_eq "...and no asset exists that would let it write one" "no" \
  "$([ -f "$ASSETS/typescript/publish-access-fragment.json" ] && echo yes || echo no)"

pp_true="$(ts_repo pp-true '{"name": "x", "publishConfig": {"provenance": true}}')"
pp_string="$(ts_repo pp-string '{"name": "x", "publishConfig": {"provenance": "true"}}')"
assert_eq "ts.publish-provenance wants the boolean, not the string" "pass fail" \
  "$(cached_status "$pp_true" ts.publish-provenance) $(cached_status "$pp_string" ts.publish-provenance)"

echo "Testing typescript stack — ts.no-install-scripts"

pi_none="$(ts_repo pi-none '{"name": "x", "scripts": {"build": "tsc"}}')"
pi_post="$(ts_repo pi-post '{"name": "x", "scripts": {"postinstall": "node ./scripts/setup.js"}}')"
pi_prepare="$(ts_repo pi-prepare '{"name": "x", "scripts": {"prepare": "tsc"}}')"
pi_pre="$(ts_repo pi-pre '{"name": "x", "scripts": {"preinstall": "node ./scripts/setup.js"}}')"
assert_eq "ts.no-install-scripts passes with no postinstall and fails with one" "pass fail" \
  "$(cached_status "$pi_none" ts.no-install-scripts) $(cached_status "$pi_post" ts.no-install-scripts)"
assert_eq "...and leaves prepare alone, which runs at pack time rather than on install" "pass" \
  "$(cached_status "$pi_prepare" ts.no-install-scripts)"
# The documented non-assertion, measured rather than described: preinstall is
# the same footgun and this rule deliberately does not cover it.
assert_eq "...and deliberately says nothing about preinstall" "pass" \
  "$(cached_status "$pi_pre" ts.no-install-scripts)"

echo "Testing typescript stack — ts.repository-url, against a real origin"

# The only rule here that needs a remote. Each fixture is a git repository
# with an origin, so the rule reaches a verdict instead of skipping.
repo_url_repo() { # <name> <origin url> <package.json body> → dir
  local dir
  dir="$(ts_repo "url-$1" "$3")"
  git -C "$dir" init -q
  git -C "$dir" remote add origin "$2"
  printf '%s' "$dir"
}
readonly ORIGIN="git@github.com:CCG-Labs/thing.git"
url_match="$(repo_url_repo match "$ORIGIN" '{"name": "x",
  "repository": {"type": "git", "url": "https://github.com/CCG-Labs/thing"}}')"
url_dotgit="$(repo_url_repo dotgit "$ORIGIN" '{"name": "x",
  "repository": {"type": "git", "url": "git+https://github.com/CCG-Labs/thing.git"}}')"
url_shorthand="$(repo_url_repo shorthand "$ORIGIN" '{"name": "x",
  "repository": "github:CCG-Labs/thing"}')"
url_ssh="$(repo_url_repo ssh "$ORIGIN" '{"name": "x",
  "repository": {"url": "ssh://git@github.com/CCG-Labs/thing.git"}}')"
url_wrong="$(repo_url_repo wrong "$ORIGIN" '{"name": "x",
  "repository": {"url": "https://github.com/CCG-Labs/something-else"}}')"
url_case="$(repo_url_repo case "$ORIGIN" '{"name": "x",
  "repository": {"url": "https://github.com/ccg-labs/thing"}}')"
url_missing="$(repo_url_repo missing "$ORIGIN" '{"name": "x"}')"
url_gitlab="$(repo_url_repo gitlab "$ORIGIN" '{"name": "x",
  "repository": {"url": "https://gitlab.com/CCG-Labs/thing"}}')"
url_private="$(repo_url_repo private "$ORIGIN" '{"name": "x", "private": true}')"
assert_eq "ts.repository-url accepts the four spellings of the same repository" \
  "pass pass pass pass" \
  "$(cached_status "$url_match" ts.repository-url) $(cached_status "$url_dotgit" ts.repository-url) $(cached_status "$url_shorthand" ts.repository-url) $(cached_status "$url_ssh" ts.repository-url)"
assert_eq "...and fails on a different repository and on a missing field" "fail fail" \
  "$(cached_status "$url_wrong" ts.repository-url) $(cached_status "$url_missing" ts.repository-url)"
# The case comparison is the documented one, and it is the assertion most
# likely to be "fixed" by somebody adding an ascii_downcase.
assert_eq "...and on the same repository spelled in the wrong case" "fail" \
  "$(cached_status "$url_case" ts.repository-url)"
assert_contains "...naming both sides of the comparison" \
  "$(cached_detail "$url_case" ts.repository-url)" "ccg-labs/thing as its repository, but origin is CCG-Labs/thing"
# A non-github host is reported as unrecognisable rather than compared: the
# two findings are different problems and the details have to differ.
assert_contains "a non-github repository url is reported as unrecognisable" \
  "$(cached_detail "$url_gitlab" ts.repository-url)" "which is not a github.com owner/name"
assert_eq "...and a private package is not asked for one at all" "pass" \
  "$(cached_status "$url_private" ts.repository-url)"
# ts.repository-url makes the library gate's test in shell rather than in a
# query, so it gets its own measurement rather than being assumed to agree
# with the four `file_matches` copies.
url_priv_string="$(repo_url_repo privstring "$ORIGIN" '{"name": "x", "private": "true"}')"
url_priv_zero="$(repo_url_repo privzero "$ORIGIN" '{"name": "x", "private": 0}')"
assert_eq "...and its copy of the truthiness test agrees with the queries" "pass fail" \
  "$(cached_status "$url_priv_string" ts.repository-url) $(cached_status "$url_priv_zero" ts.repository-url)"
# The rule takes the slug from the engine rather than from git, which is what
# makes the skip above honest and what references/github.md requires.
url_cmd="$(id=ts.repository-url yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' \
  "$MANIFEST")"
assert_eq "ts.repository-url's check names {owner_repo} and runs no git of its own" "yes no" \
  "$(grep -qF '{owner_repo}' <<<"$url_cmd" && echo yes || echo no) $(grep -qF 'remote get-url' <<<"$url_cmd" && echo yes || echo no)"

echo "Testing typescript stack — ts.dependabot and the merge into .github/dependabot.yml"

dep_repo() { # <name> <dependabot.yml body> → dir
  local dir
  dir="$(ts_repo "dep-$1")"
  mkdir -p "$dir/.github"
  printf '%s\n' "$2" >"$dir/.github/dependabot.yml"
  printf '%s' "$dir"
}
dep_core="$(ts_repo dep-core)"
mkdir -p "$dep_core/.github"
cp "$ASSETS/core/dependabot.yml" "$dep_core/.github/dependabot.yml"
dep_npm="$(dep_repo npm 'version: 2
updates:
  - package-ecosystem: npm
    directory: "/"
    schedule:
      interval: weekly')"
assert_eq "ts.dependabot fails on core's config, which watches no npm" "fail" \
  "$(cached_status "$dep_core" ts.dependabot)"
assert_eq "...and passes once an npm ecosystem is there, on any schedule" "pass" \
  "$(cached_status "$dep_npm" ts.dependabot)"

# THE MERGE. Core's own asset is the target, because that is the file this
# remedy actually lands on in practice.
merge_rule="$(id=ts.dependabot yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$MANIFEST" | jq -c '{id, remedy}')"
dep_query="$(id=ts.dependabot yq -r \
  '.rules[] | select(.id == strenv(id)) | .check.query' "$MANIFEST")"
merged="$WORK/merged"
mkdir -p "$merged/.github"
cp "$ASSETS/core/dependabot.yml" "$merged/.github/dependabot.yml"
chmod 644 "$merged/.github/dependabot.yml"
merge_ok "$merge_rule" "$merged" "$ASSETS" 0
after_one="$(cat "$merged/.github/dependabot.yml")"
merge_ok "$merge_rule" "$merged" "$ASSETS" 0
after_two="$(cat "$merged/.github/dependabot.yml")"
assert_eq "the merge appends npm to core's two ecosystems" "github-actions pre-commit npm" \
  "$(yq -r '[.updates[]["package-ecosystem"]] | join(" ")' "$merged/.github/dependabot.yml")"
assert_eq "the target's version key survives the merge" "2" \
  "$(yq -r '.version' "$merged/.github/dependabot.yml")"
assert_eq "the target's leading comment survives the merge" "yes" \
  "$(grep -q '^# Two ecosystems, because this baseline pins two things' "$merged/.github/dependabot.yml" && echo yes || echo no)"
assert_eq "the target's file mode survives the merge" "644" \
  "$(stat -c '%a' "$merged/.github/dependabot.yml")"
assert_eq "a second merge adds nothing" "$after_one" "$after_two"
assert_eq "there is exactly one npm entry after two merges" "1" \
  "$(yq '[.updates[] | select(.["package-ecosystem"] == "npm")] | length' "$merged/.github/dependabot.yml")"
assert_eq "ts.dependabot's own query is satisfied by the merged config" "true" \
  "$(yq -r "$dep_query" "$merged/.github/dependabot.yml")"

# A repository that has customised its npm entry keeps the customisation and
# does not collect a second one with the same ecosystem.
dep_custom="$WORK/dep-custom"
mkdir -p "$dep_custom/.github"
printf 'version: 2\nupdates:\n  - package-ecosystem: npm\n    directory: "/"\n    schedule:\n      interval: weekly\n    labels: [deps]\n' \
  >"$dep_custom/.github/dependabot.yml"
merge_ok "$merge_rule" "$dep_custom" "$ASSETS" 0
assert_eq "a customised npm entry is merged into, not duplicated" "1 deps 5" \
  "$(yq '[.updates[] | select(.["package-ecosystem"] == "npm")] | length' "$dep_custom/.github/dependabot.yml") $(yq -r '.updates[0].labels[0]' "$dep_custom/.github/dependabot.yml") $(yq -r '.updates[0]["open-pull-requests-limit"]' "$dep_custom/.github/dependabot.yml")"
# ...and the fragment's value wins on a scalar conflict, which is the
# documented convention rather than an accident.
assert_eq "...and the fragment's schedule wins over the target's" "monthly" \
  "$(yq -r '.updates[0].schedule.interval' "$dep_custom/.github/dependabot.yml")"

# THE FRAGMENT MAY NOT CARRY A KEY OUTSIDE `path`, which is why it has no
# `version: 2` — and why the rule is gated on the file already existing. Both
# halves are measured, because the gate looks like tidiness until the refusal
# is shown to be real. The diagnostic is classified, not just the exit status:
# the verify-the-write step fails a merge for its own reasons too.
sibling_assets="$WORK/sibling-assets/typescript"
mkdir -p "$sibling_assets"
printf 'version: 2\nupdates:\n  - package-ecosystem: npm\n    directory: "/"\n' \
  >"$sibling_assets/dependabot-fragment.yml"
sibling_repo="$WORK/sibling-repo"
mkdir -p "$sibling_repo/.github"
cp "$ASSETS/core/dependabot.yml" "$sibling_repo/.github/dependabot.yml"
cp "$sibling_repo/.github/dependabot.yml" "$sibling_repo/orig"
sibling_err="$({ apply_remedy "$merge_rule" "$sibling_repo" "$WORK/sibling-assets" 0 >/dev/null; } 2>&1 || true)"
assert_exit_code "a fragment carrying version: 2 alongside updates is refused" 1 \
  apply_remedy "$merge_rule" "$sibling_repo" "$WORK/sibling-assets" 0
assert_contains "...naming the sibling key rather than some downstream guard" \
  "$sibling_err" "outside"
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$sibling_repo/orig" "$sibling_repo/.github/dependabot.yml"
assert_eq "the shipped fragment therefore has updates and nothing else" "updates" \
  "$(yq -r 'keys | join(",")' "$ASSETS/typescript/dependabot-fragment.yml")"
assert_eq "...and the rule is gated on the file it must not create" ".github/dependabot.yml" \
  "$(id=ts.dependabot yq -r '.rules[] | select(.id == strenv(id)) | .applies_when.path_exists' \
    "$MANIFEST")"

echo "Testing typescript stack — ccg-apply"

applied="$WORK/applied"
cp -r "$DATA/ts-bare" "$applied"
"$APPLY" --repo "$applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
for id in ts.tsconfig ts.strict ts.strict-explicit ts.declaration-map \
  ts.eslint-config ts.prettier ts.ci-runs-tests ts.publish-provenance; do
  assert_eq "$id passes after one ccg-apply" "pass" "$(cached_status "$applied" "$id")"
done
# ...and ts.publish-access does NOT, on purpose: its remedy is manual because
# the value is a publication decision. A scoped package that has never
# declared one stays red rather than being made public by a scaffold.
assert_eq "ts.publish-access is still failing after ccg-apply, with a manual remedy" \
  "fail manual false" \
  "$(cached_status "$applied" ts.publish-access) $(cached_audit "$applied" | jq -r '.results[] | select(.id == "ts.publish-access") | "\(.remedy.type) \(.remedy_available)"')"
assert_eq "...and nothing wrote an access into package.json" "null" \
  "$(jq -r '.publishConfig.access' "$applied/package.json")"
# The one required rule ccg-apply cannot clear, and it says why rather than
# offering an absent remedy.
assert_eq "ts.test-runner is the only required rule left after one ccg-apply" "ts.test-runner" \
  "$(cached_audit "$applied" |
    jq -r '[.results[] | select(.stack == "typescript" and .severity == "required" and .status == "fail") | .id] | join(", ")')"
assert_eq "...and it reports a manual remedy, so nothing claims it is fixable unattended" "manual false" \
  "$(cached_audit "$applied" |
    jq -r '.results[] | select(.id == "ts.test-runner") | "\(.remedy.type) \(.remedy_available)"')"

# SCAFFOLDING THIS STACK DOES NOT MAKE THE REPO A BASH REPO, unlike the
# CloudFormation stack, whose remedy writes a *.sh and whose honest headline
# is therefore two ccg-apply passes. Both directions: the detected list is
# measured, and so is the claim it rests on — that no asset here is shell.
assert_eq "the applied repo is still detected as typescript alone" "typescript" \
  "$(cached_audit "$applied" | jq -r '.stacks | join(",")')"
assert_eq "...because nothing under assets/typescript/ is a shell script" "" \
  "$(find "$ASSETS/typescript" -name '*.sh' | tr '\n' ' ')"

# The dependabot ecosystem lands on the SECOND pass, and only on a repository
# that had no .github/dependabot.yml at the start of the first — the cost of
# the path_exists gate, stated in references/typescript.md and measured here
# rather than described.
assert_eq "ts.dependabot is still failing after one pass" "fail" \
  "$(cached_status "$applied" ts.dependabot)"
"$APPLY" --repo "$applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
assert_eq "...and passes after the second, with core's file underneath it" "pass 2" \
  "$(cached_status "$applied" ts.dependabot) $(yq -r '.version' "$applied/.github/dependabot.yml")"
assert_eq "...which is three ecosystems, not a replaced file" "github-actions pre-commit npm" \
  "$(yq -r '[.updates[]["package-ecosystem"]] | join(" ")' "$applied/.github/dependabot.yml")"

for pair in "tsconfig.json:tsconfig.json" \
  "eslint.config.mjs:eslint.config.mjs" \
  "prettierrc.json:.prettierrc.json" \
  "ci-workflow.yml:.github/workflows/node-ci.yml"; do
  assert_eq "the scaffolded ${pair#*:} is byte-identical to the asset" "" \
    "$(diff "$ASSETS/typescript/${pair%%:*}" "$applied/${pair#*:}" || echo differs)"
done
# The workflow must not land on core's Baseline file, and must not take the
# commonest workflow filename there is: copy_asset never overwrites, so a name
# collision silently skips instead of clobbering — quieter and just as wrong.
assert_eq "the stack workflow is not named ci.yml or baseline.yml" \
  ".github/workflows/node-ci.yml" \
  "$(id=ts.ci-runs-tests yq -r '.rules[] | select(.id == strenv(id)) | .remedy.dest' "$MANIFEST")"
# The publishConfig merges are additive: the package's own fields survive.
assert_eq "the package.json merge added one key and removed none" \
  "@ccg-labs/ts-bare 0.0.0 provenance true" \
  "$(jq -r '"\(.name) \(.version) \(.publishConfig | keys | join(",")) \(.publishConfig.provenance)"' \
    "$applied/package.json")"

echo "Testing typescript stack — the shipped assets satisfy the rules they scaffold"

asset_repo="$(ts_repo asset-repo "$(cat "$DATA/ts-compliant/package.json")")"
mkdir -p "$asset_repo/.github/workflows" "$asset_repo/.github"
cp "$ASSETS/typescript/tsconfig.json" "$asset_repo/tsconfig.json"
cp "$ASSETS/typescript/eslint.config.mjs" "$asset_repo/eslint.config.mjs"
cp "$ASSETS/typescript/prettierrc.json" "$asset_repo/.prettierrc.json"
cp "$ASSETS/typescript/ci-workflow.yml" "$asset_repo/.github/workflows/node-ci.yml"
for id in ts.tsconfig ts.strict ts.strict-explicit ts.declaration-map \
  ts.eslint-config ts.prettier ts.ci-runs-tests; do
  assert_eq "$id passes against the shipped assets" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done
# The shipped workflow is also evaluated by four `required` CORE rules the
# moment it lands. A mistake there is a red CI in every client repo on the day
# the stack is scaffolded.
for id in quality.ci-workflow quality.ci-permissions quality.actions-sha-pinned \
  quality.no-static-aws-keys; do
  assert_eq "$id passes against the shipped node-ci workflow" "pass" \
    "$(cached_status "$asset_repo" "$id")"
done
# The committed ts-compliant fixture is a copy of those same assets, and a
# copy is a copy that can drift: an asset edited without its fixture leaves
# every "passes on the compliant fixture" assertion above green against a
# repository shape this baseline no longer scaffolds.
for pair in "tsconfig.json:tsconfig.json" \
  "eslint.config.mjs:eslint.config.mjs" \
  "prettierrc.json:.prettierrc.json" \
  "ci-workflow.yml:.github/workflows/node-ci.yml"; do
  assert_eq "the compliant fixture still carries assets/typescript/${pair%%:*} verbatim" "" \
    "$(diff "$ASSETS/typescript/${pair%%:*}" "$DATA/ts-compliant/${pair#*:}" || echo differs)"
done
# The one package.json fragment carries one key, deliberately: a fragment
# that also set `access` would fix a finding its rule did not report, and
# deep_merge means the fragment wins on conflict — so it would rewrite an
# `access: restricted` a repository had chosen.
assert_eq "the publishConfig fragment carries exactly one key" "provenance" \
  "$(jq -r '.publishConfig | keys | join(",")' "$ASSETS/typescript/publish-provenance-fragment.json")"

echo "Testing typescript stack — this repository is deliberately NOT a ts repo"

# tests/testdata/baseline/ts-* hold package.json files, and .ccgignore already
# prunes tests/testdata. Both directions, because detection here keys on a
# ROOT package.json and an entry that pruned nothing would also satisfy the
# first half.
assert_eq "this repo does not detect as typescript" "bash" \
  "$("$AUDIT" --repo "$ROOT" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '.stacks | join(",")')"
assert_eq "...and there is no package.json at its root to make it one" "no" \
  "$([ -f "$ROOT/package.json" ] && echo yes || echo no)"
assert_eq "this repo's own audit has no failing typescript rule" "" \
  "$("$AUDIT" --repo "$ROOT" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '[.results[] | select(.stack == "typescript" and .status == "fail") | .id] | join(", ")')"

# THE MERGE TALLY. Both halves: no merge failed, and the wrapper was
# actually used 3 times — a count of zero would satisfy the first
# assertion while proving nothing.
assert_eq "every unattended merge in this file succeeded" "" "${MERGE_FAILURES# }"
assert_eq "...and there were 3 of them" "3" "$MERGE_SEQ"

finish_tests
