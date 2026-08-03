#!/usr/bin/env bash
# Guards the sentences in this repo's prose that assert MEASURED behaviour.
#
# Why this file exists. Across six independently reviewed tasks, the same
# defect recurred every single time: a comment, a rationale, or a reference
# page stated the opposite of what the code actually does. Eight instances
# were still live at the final whole-branch review — `./local` and
# `docker://alpine:3.18` described as failing when both pass, an
# `agent.*` rationale describing a pass as a fail, SCHEMA.md declaring a
# `query` uninvertible when it inverts fine, and SCHEMA.md describing a
# fail-closed trap as a silent-miss trap. Every one of them would have been
# caught here, at authoring time, by three lines.
#
# The shape is deliberately flat and dumb: (documented sentence, command,
# expected output). No abstraction, no loops over rule tables — the point is
# that adding a claim costs one `claim` call, so there is no reason not to.
#
# What belongs here: a sentence that says "X does Y", where Y is observable
# by running something. What does NOT belong here: intent, rationale,
# severity arguments, history. Those cannot go stale against the code.
#
# `claim` asserts two things, and the first is the load-bearing one:
#
#   1. the documented phrase is still present, verbatim, in the file that is
#      supposed to contain it. Reword the sentence and this goes red, which
#      forces whoever reworded it to re-measure rather than re-guess.
#   2. the behaviour the sentence describes still measures that way.
#
# Offline and fast, like the rest of the suite: no network, no credentials.
#
# Every documented phrase below is single-quoted on purpose: it is markdown
# copied verbatim out of a doc, so its backticks are code spans and its `$`
# and `{}` are prose. Nothing in a phrase is ever meant to expand.
# shellcheck disable=SC2016
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly ROOT="$SCRIPT_DIR/.."
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
readonly ASSETS="$SCRIPT_DIR/../assets"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly DATA="$SCRIPT_DIR/testdata/baseline"
readonly SELF="${BASH_SOURCE[0]}"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=tests/lib/audit-cache.sh
source "$SCRIPT_DIR/lib/audit-cache.sh"
# For _ccg_expand_placeholders. The branch-rule scenarios below run a rule's
# own cmd out of the manifest, and a copy of the expansion here would be a
# copy that can disagree with the engine — which is the exact class of defect
# this file exists to catch.
# shellcheck source=bin/lib/checks.sh
source "$SCRIPT_DIR/../bin/lib/checks.sh"

# Same isolation the rest of the suite uses: fixtures have no .git of their
# own, so git would otherwise resolve their remote to this repo's origin, and
# git check-ignore would otherwise consult this machine's global excludesfile.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT # nosemgrep: rm-rf-unguarded-variable -- the path is a readonly mktemp -d, set before this line
cache_init "$WORK/audit-cache"

# claim <doc path, repo-relative> <verbatim phrase from it> <expected> <actual>
claim() {
  local doc="$1" phrase="$2" expected="$3" actual="$4"
  assert_contains "[$doc] still says: $phrase" "$(<"$ROOT/$doc")" "$phrase"
  assert_eq "[$doc] measured: $phrase" "$expected" "$actual"
}

# status_of/detail_of <repo> <rule-id> [baseline dir]
#
# Both route through tests/lib/audit-cache.sh. A report says the same thing
# however many rules are read out of it, and several repositories below are
# read two, four, or six times; the cache turns each of those into one audit.
#
# Deliberately NOT cached, and each says why where it is defined: warn_of
# (asserts on stderr, which the cache discards), stubbed (varies PATH and
# counts the stub's invocations, so a hit would prove nothing), origin_slug
# (a fresh repository per URL form, so there is nothing to reuse), and the
# unreadable-repo audit (a stubbed gh again). Nothing in this file mutates a
# repository between two cached reads of it, so there is no cache_reset here.
status_of() {
  if [ "$#" -ge 3 ]; then
    cached_status "$1" "$2" --baseline "$3"
  else
    cached_status "$1" "$2"
  fi
}

detail_of() {
  if [ "$#" -ge 3 ]; then
    cached_detail "$1" "$2" --baseline "$3"
  else
    cached_detail "$1" "$2"
  fi
}

# EVERY manifest, not just core, and that is a carry-forward rather than a
# tidy-up. Four guards in this file globbed baseline/core.yaml alone: the
# bare-detail guard and its coverage assertion, and the two slug guards. A
# stack rule emitting `exit 1, want 0:` or re-deriving the owner/repo slug in
# its own check.cmd was invisible to all four the moment baseline/stacks/
# existed. The array is built from the filesystem so task 5's manifest joins
# the guarded set on the commit that adds it, rather than when somebody
# remembers to extend a list.
MANIFESTS=("$BASELINE/core.yaml") # nosemgrep: constant-should-be-readonly -- built below, then frozen
for _m in "$BASELINE"/stacks/*.yaml; do
  [ -f "$_m" ] && MANIFESTS+=("$_m")
done
readonly MANIFESTS
# Both sides derived from the filesystem, independently, so task 5 does not
# have to edit this line — and so that narrowing MANIFESTS back to core.yaml
# still goes red. That last part is why the assertion exists at all: the
# coverage assertion further down compares two sets that BOTH shrink when the
# array shrinks, so it cannot catch the revert on its own.
assert_eq "every stack manifest is in the guarded set" \
  "$(($(find "$BASELINE/stacks" -maxdepth 1 -name '*.yaml' 2>/dev/null | wc -l) + 1))" \
  "${#MANIFESTS[@]}"

severity_of() {
  id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .severity' "${MANIFESTS[@]}"
}

echo "Testing documented claims — quality.actions-sha-pinned coverage"

# The two `uses:` shapes the rule does not extract. They report the same
# status for the same reason, and the docs must keep saying WHY they differ:
# one is intended, one is a gap. Both were previously documented as failing.
claim references/quality.md '- `uses: ./local` — **intended.**' \
  "pass" "$(status_of "$DATA/local-and-docker-uses" quality.actions-sha-pinned)"
claim references/quality.md '- `uses: docker://alpine:3.18` — **a known gap, not coverage.**' \
  "pass" "$(status_of "$DATA/local-and-docker-uses" quality.actions-sha-pinned)"

# ...and that the fixture still contains both refs, so the two assertions
# above cannot pass by inspecting a file that no longer has them in it.
readonly LOCAL_DOCKER_WF="$DATA/local-and-docker-uses/.github/workflows/ci.yml"
assert_contains "the fixture still carries a ./local ref" \
  "$(<"$LOCAL_DOCKER_WF")" "uses: ./local"
assert_contains "the fixture still carries a docker:// ref" \
  "$(<"$LOCAL_DOCKER_WF")" "uses: docker://alpine:3.18"

claim references/quality.md '`tests/testdata/baseline/commented-uses` pins the fix.' \
  "pass" "$(status_of "$DATA/commented-uses" quality.actions-sha-pinned)"

echo "Testing documented claims — quality.ci-permissions"

claim references/quality.md '| `permissions: write-all` | **pass** | fail |' \
  "fail" "$(status_of "$DATA/permissions-write-all" quality.ci-permissions)"
claim references/quality.md '| job-level `{contents: read}`, no top-level block | **fail** | pass |' \
  "pass" "$(status_of "$DATA/permissions-job-level" quality.ci-permissions)"

echo "Testing documented claims — quality.ci-workflow's narrowed assertion"

# The rule is `required` again. Registering the sentence that says so is the
# cheap half; the expensive half is below, because promoting a rule whose
# remedy scaffolds a file is what turns three other `required` rules loose on
# an asset this suite cannot execute.
claim references/quality.md '| `quality.ci-workflow` | `required` | a workflow exists under `.github/workflows/` and is triggered by **both** `push` and `pull_request` |' \
  "required" "$(severity_of quality.ci-workflow)"
claim references/quality.md '| `quality.ci-runs-precommit` | `recommended` | a live step in such a workflow actually **invokes** this repository'"'"'s pre-commit hooks |' \
  "recommended" "$(severity_of quality.ci-runs-precommit)"

# The shipped asset, exactly as ccg-apply would write it, measured against
# the three rules it activates merely by existing plus the one it satisfies.
# Copied rather than hand-written, so the fixture cannot drift from what
# ships.
asset_wf="$WORK/asset-workflow"
mkdir -p "$asset_wf/.github/workflows"
cp "$ROOT/assets/core/baseline.yml" "$asset_wf/.github/workflows/baseline.yml"
wf_statuses() {
  local id out=""
  for id in "$@"; do out="$out$(status_of "$asset_wf" "$id") "; done
  printf '%s' "${out% }"
}
claim references/quality.md 'and asserts all three pass against it, plus' \
  "pass pass pass pass pass" \
  "$(wf_statuses quality.ci-permissions quality.actions-sha-pinned \
    quality.no-static-aws-keys quality.ci-workflow quality.ci-runs-precommit)"

# What the rule does NOT assert, measured in both directions and in one
# Both triggers are the required rule's whole second half.
claim references/quality.md 'Both triggers, not either one. A workflow wired to `push` only never sees a' \
  "fail" "$(status_of "$DATA/ci-precommit-push-only" quality.ci-workflow)"

# Mentioning is not running. Every one of these four scored a green on this
# `required` rule under the first version of the check, which greped the file.
mention_statuses() {
  local d out=""
  for d in "$@"; do out="$out$(status_of "$DATA/$d" quality.ci-runs-precommit) "; done
  printf '%s' "${out% }"
}
claim references/quality.md '#### Mentioning pre-commit is not running it' \
  "fail fail fail fail" \
  "$(mention_statuses ci-precommit-in-name ci-precommit-in-env ci-precommit-in-echo \
    ci-precommit-if-false)"

# A scratch repo whose single workflow has both triggers and one step made of
# the given YAML lines. Used for the claims whose subject is the shape of a
# step rather than the shape of a whole workflow — cheaper to read than a
# fixture per shape, and the shape is visible at the assertion.
ci_step_repo() {
  local dir="$WORK/ci-step-$1"
  mkdir -p "$dir/.github/workflows"
  {
    printf 'name: CI\non:\n  push:\n  pull_request:\n'
    printf 'permissions:\n  contents: read\njobs:\n  hooks:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n'
    shift
    printf '      %s\n' "$@"
  } >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}

echo_only="$(ci_step_repo echo-only '- run: echo hello')"

# ci_trigger_repo <name> <whole `on:` declaration>: a scratch repo whose
# single workflow carries exactly that trigger block and a real hook step.
# The required rule's residuals are about the triggers, not the step, so they
# need the block varied rather than the command.
ci_trigger_repo() {
  local dir="$WORK/ci-trigger-$1"
  mkdir -p "$dir/.github/workflows"
  {
    printf 'name: CI\n%s\n' "$2"
    printf 'permissions:\n  contents: read\njobs:\n  hooks:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n      - run: pre-commit run --all-files\n'
  } >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}
trig_unreachable="$(ci_trigger_repo unreachable 'on:
  push:
    branches: [no-such-branch]
  pull_request:
    branches: [no-such-branch]')"
trig_pr_target="$(ci_trigger_repo pr-target 'on:
  push:
  pull_request_target:')"
trig_merge_group="$(ci_trigger_repo merge-group 'on:
  push:
  merge_group:')"

# Both directions of the required rule's own residuals, in one expectation:
# a green over CI that can never fire, and a red on two pull-request-shaped
# events it does not recognise.
claim references/quality.md '**And it has two residuals of its own**, in both directions. Its parse is' \
  "pass fail fail" \
  "$(status_of "$trig_unreachable" quality.ci-workflow) $(status_of "$trig_pr_target" quality.ci-workflow) $(status_of "$trig_merge_group" quality.ci-workflow)"

# The required rule is satisfied by a workflow that does nothing this
# baseline cares about; the recommended one is what says otherwise. Three
# measurements in one expectation, because the split IS the claim.
claim references/quality.md 'is `echo hello` satisfies it. So does one that runs a full test suite, and so' \
  "pass pass fail" \
  "$(status_of "$echo_only" quality.ci-workflow) $(status_of "$DATA/ci-tests-only" quality.ci-workflow) $(status_of "$DATA/ci-tests-only" quality.ci-runs-precommit)"

# The accepted spellings. The module form is the one that mattered: it is a
# real invocation of the same hooks and it read as red, which was a blocked
# merge on a repository doing the right thing while this assertion still sat
# at `required`.
#
# All three interpreter names the table lists, not just the one the fixture
# happens to use. `py` was documented as accepted with nothing measuring it,
# and deleting `py` support was a silent no-op across the whole suite — the
# exact failure this file exists to prevent, reached by listing something in
# prose that no case covered.
mod_python="$(ci_step_repo mod-python '- run: python -m pre_commit run --all-files')"
mod_py="$(ci_step_repo mod-py '- run: py -m pre_commit run --all-files')"
claim references/quality.md '| `python -m pre_commit run …` (`python3`, `py`) |' \
  "pass pass pass" \
  "$(status_of "$DATA/ci-precommit-module-form" quality.ci-runs-precommit) $(status_of "$mod_python" quality.ci-runs-precommit) $(status_of "$mod_py" quality.ci-runs-precommit)"

# Option tolerance between the runner and the command, and the criterion it
# must not break, in one expectation because the two halves only mean
# something together.
#
# The rejection is chosen to DISCRIMINATE, which the first version of this
# claim did not: it measured `poetry run --no-root make lint`, which fails
# with or without a loose value slot because it never names pre-commit at all,
# so the claim was green throughout the window in which the sentence it
# registers was false. `uv run --frozen echo pre-commit run` is the shape that
# was actually wrongly accepted.
opt_accepted="$(ci_step_repo opt-accepted '- run: uv run --frozen pre-commit run --all-files')"
opt_spec_accepted="$(ci_step_repo opt-spec '- run: pipx run --spec pre-commit pre-commit run --all-files')"
opt_rejected="$(ci_step_repo opt-rejected '- run: uv run --frozen echo pre-commit run')"
claim references/quality.md '| …and that runner may carry its own options first — and an option'"'"'s value, **which must itself name pre-commit** |' \
  "pass pass fail" \
  "$(status_of "$opt_accepted" quality.ci-runs-precommit) $(status_of "$opt_spec_accepted" quality.ci-runs-precommit) $(status_of "$opt_rejected" quality.ci-runs-precommit)"

# The criterion itself, stated structurally because the previous wording was
# measurably false. A target runner behind one option token is the shape that
# broke it.
crit_target="$(ci_step_repo crit-target '- run: poetry run --no-root just pre-commit run')"
claim references/quality.md '**No slot accepts an arbitrary' \
  "fail" "$(status_of "$crit_target" quality.ci-runs-precommit)"

# The environment prefix, same shape and same discipline. `SKIP=…` is
# pre-commit's own documented way to skip a hook in CI, so leaving it red
# failed a repository for following upstream's instructions. The rejection is
# the load-bearing half: an assignment must contain `=`, so the prefix cannot
# swallow a plain word, and `FOO=bar echo pre-commit run` is the control that
# would catch it if it ever could.
env_accepted="$(ci_step_repo env-accepted \
  '- run: SKIP=no-commit-to-branch pre-commit run --all-files')"
env_rejected="$(ci_step_repo env-rejected '- run: FOO=bar echo pre-commit run')"
claim references/quality.md '| …and any of the above may carry a leading `NAME=value` environment prefix, or the `env NAME=value …` spelling |' \
  "pass fail" \
  "$(status_of "$env_accepted" quality.ci-runs-precommit) $(status_of "$env_rejected" quality.ci-runs-precommit)"

# And the sentence that generalises the widenings, because it is the lesson
# rather than the rule. Measured on the three controls that DEMONSTRATE it —
# each contains the words its widening would newly admit, which is the whole
# point of the sentence and exactly what the first version of this claim got
# wrong by measuring a control that could not discriminate.
ctl_optvalue="$(ci_step_repo ctl-optvalue '- run: uv run --frozen echo pre-commit run')"
ctl_hyphen="$(ci_step_repo ctl-hyphen '- run: uv run --frozen my-script pre-commit run')"
ctl_repeat="$(ci_step_repo ctl-repeat \
  '- run: pipx run --spec pre-commit pre-commit pre-commit run')"
ctl_wrapper="$(ci_step_repo ctl-wrapper '- run: npm run pre-commit run')"
claim references/quality.md '**Each widening needs its own negative control to be testable at all**, and' \
  "fail fail fail fail fail" \
  "$(status_of "$ctl_optvalue" quality.ci-runs-precommit) $(status_of "$ctl_hyphen" quality.ci-runs-precommit) $(status_of "$ctl_repeat" quality.ci-runs-precommit) $(status_of "$ctl_wrapper" quality.ci-runs-precommit) $(status_of "$env_rejected" quality.ci-runs-precommit)"

# The residuals, split by DIRECTION, because a documented gap that passes and
# a documented gap that fails are different problems for whoever reads the
# report. Both halves measured; the header of each half is the registered
# sentence, so re-labelling one without re-measuring goes red.
claim references/quality.md '#### What it cannot decide, and passes anyway' \
  "pass pass" \
  "$(status_of "$DATA/ci-precommit-paths-filtered" quality.ci-runs-precommit) $(status_of "$DATA/ci-precommit-if-expression" quality.ci-runs-precommit)"

claim references/quality.md '#### What it does not recognise, and fails anyway' \
  "fail" "$(status_of "$DATA/ci-precommit-reusable-caller" quality.ci-runs-precommit)"

# The four idioms the round-5 value constraint regressed. They are documented
# limitations of a `recommended` rule now, not shipped false reds on a
# `required` one, and the claim measures all four rather than describing them.
regressed_python="$(ci_step_repo regressed-python '- run: uv run --python 3.12 pre-commit run --all-files')"
regressed_uvx="$(ci_step_repo regressed-uvx '- run: uvx --from pre-commit --python 3.12 pre-commit run')"
regressed_dir="$(ci_step_repo regressed-dir '- run: poetry run --directory subdir pre-commit run')"
regressed_extras="$(ci_step_repo regressed-extras "- run: pipx run --spec 'pre-commit[toml]' pre-commit run")"
claim references/quality.md '- **A runner option whose value is not a pre-commit spec.**' \
  "fail fail fail fail recommended" \
  "$(status_of "$regressed_python" quality.ci-runs-precommit) $(status_of "$regressed_uvx" quality.ci-runs-precommit) $(status_of "$regressed_dir" quality.ci-runs-precommit) $(status_of "$regressed_extras" quality.ci-runs-precommit) $(severity_of quality.ci-runs-precommit)"

# Invocation is not gating. All three of these run the hooks and none can
# fail the job, so a green does not mean a hook failure blocks the PR. The
# `continue-on-error` one is the decidable member of the set and is
# deliberately still a pass — see the bullet this registers.
ungated_or_true="$(ci_step_repo or-true '- run: pre-commit run --all-files || true')"
ungated_subshell="$(ci_step_repo subshell '- run: echo $(pre-commit run)')"
ungated_continue="$(ci_step_repo continue-on-error \
  '- continue-on-error: true' '  run: pre-commit run --all-files')"
claim references/quality.md '- **Invocation is not gating.** *(deliberate)* The rule asserts that a live' \
  "pass pass pass" \
  "$(status_of "$ungated_or_true" quality.ci-runs-precommit) $(status_of "$ungated_subshell" quality.ci-runs-precommit) $(status_of "$ungated_continue" quality.ci-runs-precommit)"

# ...and that this repository complies with its own newly-required rule by
# applying the remedy, not by exempting itself.
claim references/quality.md 'byte-identical to the asset' \
  "" "$(diff "$ROOT/assets/core/baseline.yml" "$ROOT/.github/workflows/baseline.yml" || echo differs)"

echo "Testing documented claims — pre-commit rev pinning"

# Read out of the YAML rather than grepped, so a `rev:` that yq resolves
# differently from a regex cannot pass. Both files, because the claim is that
# this repo pins its own hooks the way it tells everyone else to.
#
# `repo: local` is excluded from both functions, and the exclusion is load
# bearing rather than cosmetic. A local hook runs a script out of the
# repository itself and has no upstream revision to pin — but the first
# version of tagged_revs did not know that, and the moment the bash stack
# merged a local block into this repo's config, `null | test(...)` made jq
# EXIT, the command substitution came back empty, and the claim passed
# vacuously. `// ""` keeps a genuinely missing rev on a real hook repo a
# finding rather than an error.
readonly PRECOMMIT_CONFIGS=(assets/core/pre-commit-config.yaml .pre-commit-config.yaml)
tagged_revs() {
  local f out=""
  for f in "${PRECOMMIT_CONFIGS[@]}"; do
    out="$out$(yq -o=json '.' "$ROOT/$f" |
      jq -r --arg f "$f" '[.repos[] | select(.repo != "local")
                           | select(((.rev // "") | test("^[0-9a-f]{40}$")) | not)
                           | "\($f):\(.rev)"] | join(" ")')"
  done
  printf '%s' "$out"
}
hook_repo_count() {
  local f total=0
  for f in "${PRECOMMIT_CONFIGS[@]}"; do
    total=$((total + $(yq -o=json '.' "$ROOT/$f" |
      jq '[.repos[] | select(.repo != "local")] | length')))
  done
  printf '%s' "$total"
}
# The local blocks are counted separately, so that dropping one — which is
# how bash.precommit-hook would stop being satisfied by this repository —
# cannot hide inside a total that excludes them.
local_hook_count() {
  local f total=0
  for f in "${PRECOMMIT_CONFIGS[@]}"; do
    total=$((total + $(yq -o=json '.' "$ROOT/$f" |
      jq '[.repos[] | select(.repo == "local")] | length')))
  done
  printf '%s' "$total"
}
claim references/quality.md '**Every `rev:` in `assets/core/pre-commit-config.yaml` — and in this' \
  "" "$(tagged_revs)"
assert_eq "[references/quality.md] ...and there are still five pinnable hook repositories" \
  "5" "$(hook_repo_count)"
assert_eq "[references/bash.md] ...plus the one local block the bash stack merges in" \
  "1" "$(local_hook_count)"

# The other half of the pinning argument: something has to bump the pin. The
# sentence used to say "that is Dependabot's job either way" while the shipped
# asset declared github-actions and nothing else, which does not look at
# .pre-commit-config.yaml at all — an unregistered claim the assets
# contradicted. Both ecosystems are measured, in the asset and in this repo's
# own config, because the argument is worth exactly what the config makes true.
ecosystems_of() {
  # .["package-ecosystem"], not .package-ecosystem: jq reads the bare form as
  # the subtraction `.package - ecosystem` and yields nothing at all.
  yq -o=json '.' "$ROOT/$1" | jq -r '[.updates[]["package-ecosystem"]] | sort | join(" ")'
}
claim references/quality.md 'so **`assets/core/dependabot.yml` declares the `pre-commit` ecosystem' \
  "github-actions pre-commit" "$(ecosystems_of assets/core/dependabot.yml)"
assert_eq "[references/quality.md] ...and this repo's own dependabot.yml declares both too" \
  "github-actions pre-commit" "$(ecosystems_of .github/dependabot.yml)"

# The RATIONALE too, not only the prose page. This string is emitted verbatim
# in the JSON report, it is what an operator reads next to the finding, and it
# said "watches github-actions and nothing else" for as long as the asset had
# two ecosystems — reverting it changed no assertion in the suite. A rationale
# is a documented claim like any other.
claim baseline/core.yaml 'the github-actions and pre-commit ecosystems' \
  "github-actions pre-commit" "$(ecosystems_of assets/core/dependabot.yml)"

# The restated demotion argument. The old one claimed a promoted
# quality.dependabot would block CI on a repo with no workflows for a watcher
# with nothing in scope; that repo already fails `required`
# quality.ci-workflow, so there is no such state. Measured rather than
# reasoned, because it was reasoned last time and it was wrong.
# Both clauses, not just the first. The second used to read "so does one
# whose workflows do not run pre-commit", which the split made false — that
# repo PASSES the required rule — and the claim measured only the first
# clause, so the false half sat unguarded. The corrected sentence says which
# rule each repo state fails, and this measures all of it.
claim references/quality.md '- an audited repo with **no** workflows already fails `quality.ci-workflow`,' \
  "fail required pass fail" \
  "$(status_of "$DATA/bare" quality.ci-workflow) $(severity_of quality.ci-workflow) $(status_of "$DATA/ci-tests-only" quality.ci-workflow) $(status_of "$DATA/ci-tests-only" quality.ci-runs-precommit)"
claim references/quality.md '  did: a repo whose workflows exist but never run pre-commit **passes**' \
  "pass fail recommended" \
  "$(status_of "$DATA/ci-tests-only" quality.ci-workflow) $(status_of "$DATA/ci-tests-only" quality.ci-runs-precommit) $(severity_of quality.ci-runs-precommit)"

echo "Testing documented claims — agent.settings-local-ignored"

# The rationale used to read as "a repo protected only by .git/info/exclude
# is reported as failing". It is not: `-c core.excludesFile=/dev/null` has no
# effect on .git/info/exclude, which is per-repo rather than config-based, so
# the rule passes and cannot tell the two sources apart.
excluded="$WORK/info-exclude-only"
mkdir -p "$excluded"
git -C "$excluded" init -q
printf '.claude/settings.local.json\n' >"$excluded/.git/info/exclude"
claim baseline/core.yaml 'tell that apart from a committed .gitignore' \
  "pass" "$(status_of "$excluded" agent.settings-local-ignored)"

echo "Testing documented claims — SCHEMA.md"

# A `query` inverts perfectly well with `expect: "false"`. SCHEMA.md said
# there was "no way to invert a query", which pushed authors toward the
# hand-written shell the very next section calls dangerous.
probe="$WORK/probe-baseline"
mkdir -p "$probe"
cat >"$probe/core.yaml" <<'YAML'
version: 1
rules:
  - id: probe.inverted-query
    category: quality
    severity: recommended
    check: {type: file_matches, path: package.json, query: .private, expect: "false"}
    rationale: "Proves SCHEMA.md's inverted-query example."
  - id: probe.unquoted-expect
    category: quality
    severity: recommended
    check: {type: file_matches, path: package.json, query: .private, expect: false}
    rationale: "Proves SCHEMA.md's unquoted-expect trap."
  - id: probe.bare-negation
    category: quality
    severity: recommended
    check: {type: command, cmd: '! true'}
    rationale: "Proves SCHEMA.md's claim about a bare ! and the detail it yields."
YAML

compliant="$WORK/private-false"
mkdir -p "$compliant"
printf '{"private": false}\n' >"$compliant/package.json"
violating="$WORK/private-true"
mkdir -p "$violating"
printf '{"private": true}\n' >"$violating/package.json"

claim baseline/SCHEMA.md \
  'check: {type: file_matches, path: package.json, query: .private, expect: "false"}' \
  "pass" "$(status_of "$compliant" probe.inverted-query "$probe")"
claim baseline/SCHEMA.md 'passes on the first and fails on the second' \
  "fail" "$(status_of "$violating" probe.inverted-query "$probe")"

# The unquoted-expect trap fails CLOSED, on every repo. SCHEMA.md used to
# frame it as a silent miss, which is the weaker argument for quoting.
claim baseline/SCHEMA.md 'including a fully compliant one**' \
  "fail" "$(status_of "$compliant" probe.unquoted-expect "$probe")"
assert_eq "[baseline/SCHEMA.md] and on a violating one too" "fail" \
  "$(status_of "$violating" probe.unquoted-expect "$probe")"
assert_eq "[baseline/SCHEMA.md] with a blank 'want' in the detail" \
  "package.json: .private is false, want " \
  "$(detail_of "$compliant" probe.unquoted-expect "$probe")"

# A bare `!` produces a detail that is non-empty and useless. SCHEMA.md used
# to call it "a fail with no detail", which is not what an operator sees.
claim baseline/SCHEMA.md 'detail: "exit 1, want 0: "' \
  "exit 1, want 0: " "$(detail_of "$compliant" probe.bare-negation "$probe")"

# ...and that no rule in the shipped baseline still emits that detail. This
# is the assertion that keeps the convention from decaying: every `command`
# check must name the file and the reason.
#
# A guard of this shape is only worth what its fixtures reach. The bad-ci and
# bare fixtures between them drive four of the ten `command` rules to a fail;
# on the other six every rule below `skip`s, so reverting
# agent.settings-local-ignored's check to a bare `!` one-liner left this
# green. Two more fixtures close it:
#
#   scaffolded  a resting-state repo, one ccg-apply after `git init`. The two
#               placeholder rules fail here and nowhere else offline — a bare
#               repo has no README.md or SECURITY.md for them to inspect, so
#               applies_when.path_exists skips them there.
#   gitonly     `git init` and nothing else. The only fixture on which
#               agent.settings-local-ignored reaches a verdict at all; it is
#               gated on applies_when.path_exists: .git, and no other fixture
#               in this file is a git repository with an unprotected path.
#
#   ci-tests-only  real CI on both triggers that never runs pre-commit. The
#               only fixture that drives quality.ci-runs-precommit to a
#               verdict of fail: on bad-ci and bare it is vacuous or skipped,
#               and the scaffolded repo satisfies it.
#
#   bash-rules  a repo detect_stacks reports as `bash`, holding a script
#               ShellCheck rejects and an .editorconfig with no [*.sh]
#               section. None of the five fixtures above contains a *.sh file
#               at all, so before this one baseline/stacks/bash.yaml's four
#               `command` rules were never loaded here, let alone driven to a
#               verdict — the whole stack manifest was outside the guard.
#
#
#   cfn-bare    a repo detect_stacks reports as `cloudformation` — one
#               template under cloudformation/ and nothing else. Same story
#               one stack over: baseline/stacks/cloudformation.yaml's two
#               `command` rules were outside the guard until a fixture loaded
#               that manifest, and the coverage assertion below said so by
#               name on the commit that added the manifest.
#
#   ts-commands a repo detect_stacks reports as `typescript`, carrying a
#               tsconfig.json that sets neither option, no lint or format
#               config, no workflow, and — this is the part no other fixture
#               in this file has — a GitHub origin whose slug disagrees with
#               package.json. baseline/stacks/typescript.yaml has six
#               `command` rules and ts.repository-url is the only rule in any
#               manifest that needs a remote AND is not gated on
#               `online: true`, so it reaches a verdict here and nowhere else
#               offline.
#
#   py-commands a repo detect_stacks reports as `python`, built to drive all
#               eight of baseline/stacks/python.yaml's `command` rules to a
#               fail at once: a pyproject.toml carrying a rival formatter's
#               table and no ruff, mypy, pytest or requires-python, a setup.py
#               carrying packaging metadata, and no workflow and no lockfile.
#               Two of those rules are gated on pyproject.toml existing, so a
#               bare *.py file would have left them skipped rather than red,
#               and py.no-setup-py passes vacuously on every other fixture
#               here.
#
# Those nine reach every `command` rule that can produce a verdict in an
# offline suite. The remaining three are the branch rules, gated on
# `online: true`, and the coverage assertion below derives its expectation
# from EVERY manifest rather than listing them, so a new `command` rule that
# no fixture drives goes red here naming itself.
readonly BARE_DETAIL="exit 1, want 0: "

# Deliberately not the committed bash-dirty fixture on its own: that repo has
# no .editorconfig, so bash.editorconfig-sh would skip rather than fail, and
# a `skip` cannot emit a bare detail. The .editorconfig here exists and is
# incomplete, which is the state that produces a verdict.
bare_detail_bash="$WORK/bare-detail-bash"
mkdir -p "$bare_detail_bash"
cp "$DATA/bash-dirty/script.sh" "$bare_detail_bash/script.sh"
printf 'root = true\n\n[*]\nindent_style = space\n' >"$bare_detail_bash/.editorconfig"

bare_detail_scaffolded="$WORK/bare-detail-scaffolded"
mkdir -p "$bare_detail_scaffolded"
git -C "$bare_detail_scaffolded" init -q
# Output captured rather than discarded, so the "run it again" note README
# promises is measured on an apply this file was going to run anyway.
scaffold_out="$("$APPLY" --repo "$bare_detail_scaffolded" --baseline "$BASELINE" \
  --assets "$ASSETS" --offline 2>&1 || true)"

bare_detail_gitonly="$WORK/bare-detail-gitonly"
mkdir -p "$bare_detail_gitonly"
git -C "$bare_detail_gitonly" init -q

bare_detail_ts="$WORK/bare-detail-ts"
mkdir -p "$bare_detail_ts"
git -C "$bare_detail_ts" init -q
git -C "$bare_detail_ts" remote add origin "git@github.com:ccg/bare-detail-ts.git"
printf '{"name": "x", "repository": {"url": "https://github.com/ccg/some-other-repo"}}\n' \
  >"$bare_detail_ts/package.json"
printf '{"compilerOptions": {"target": "es2022"}}\n' >"$bare_detail_ts/tsconfig.json"

# Every python `command` rule at once. The [tool.black] table is what drives
# py.ruff-format — which is gated on pyproject.toml, so the file has to exist
# even though its absence is what fails py.ruff-config's siblings — and the
# setup.py is what drives py.no-setup-py, which passes vacuously everywhere
# else in this file.
bare_detail_py="$WORK/bare-detail-py"
mkdir -p "$bare_detail_py"
printf 'def main() -> None:\n    pass\n' >"$bare_detail_py/main.py"
printf '[project]\nname = "x"\n\n[tool.black]\nline-length = 88\n' \
  >"$bare_detail_py/pyproject.toml"
printf 'from setuptools import setup\n\nsetup(name="x", version="1.0")\n' \
  >"$bare_detail_py/setup.py"

bare_detail_reached=""
for fixture in "$DATA/bad-ci" "$DATA/bare" "$DATA/ci-tests-only" \
  "$bare_detail_scaffolded" "$bare_detail_gitonly" "$bare_detail_bash" \
  "$DATA/cfn-bare" "$bare_detail_ts" "$bare_detail_py"; do
  bare_detail_report="$(cached_audit "$fixture")"
  assert_eq "no shipped rule reports a bare '$BARE_DETAIL' on the $(basename "$fixture") fixture" "" \
    "$(jq -r --arg d "$BARE_DETAIL" \
      '[.results[] | select(.status == "fail" and .detail == $d) | .id] | join(", ")' \
      <<<"$bare_detail_report")"
  bare_detail_reached+="$(jq -r '.results[] | select(.status == "fail") | .id' \
    <<<"$bare_detail_report")"$'\n'
done

# The coverage half. Without it the four assertions above are satisfied by a
# rule that never runs, which is the state this guard was in.
readonly OFFLINE_COMMAND_IDS="$WORK/offline-command-ids"
# grep -v '^---$': yq emits a document separator between the outputs of two
# input files, and a stray `---` sorted to the top of this list would be
# compared against a rule id and never match anything.
yq -r '.rules[] | select(.check.type == "command" and .applies_when.online != true) | .id' \
  "${MANIFESTS[@]}" | grep -v '^---$' | sort >"$OFFLINE_COMMAND_IDS"
bare_detail_covered="$(printf '%s' "$bare_detail_reached" | sort -u |
  grep -Fxf "$OFFLINE_COMMAND_IDS" | tr '\n' ' ')" || true
assert_eq "every command rule that can fail offline is driven to a fail by one of those nine fixtures" \
  "$(tr '\n' ' ' <"$OFFLINE_COMMAND_IDS")" "$bare_detail_covered"

echo "Testing documented claims — the resting state after one ccg-apply"

# $bare_detail_scaffolded IS the resting state: `git init`, one ccg-apply,
# nothing else. Every claim below is read out of the report the loop above
# already cached for it.
readonly RESTING="$bare_detail_scaffolded"

# The third placeholder-bearing asset, and the last to be policed. Before
# this rule, a scaffolded repo scored green on agent.claude-md holding a file
# that is nothing but headings and TODO comments.
claim baseline/core.yaml 'assets/core/CLAUDE.md is a heading skeleton whose every section is a TODO' \
  "fail" "$(status_of "$RESTING" agent.claude-md-not-placeholder)"

# README.md said "empty directory" while the assertion it cites uses a git
# repository, and the difference is load-bearing: agent.settings-local-ignored
# is `required` and gated on applies_when.path_exists: .git, so on a plain
# directory it skips and the headline claim is quietly one required rule
# weaker than the sentence implies. Both halves are measured.
claim README.md 'takes an empty git repository to zero' \
  "0 pass" \
  "$(cached_audit "$RESTING" | jq -r .score.required.fail) $(status_of "$RESTING" agent.settings-local-ignored)"

claim README.md 'What remains after a scaffold is four findings' \
  "4" "$(cached_audit "$RESTING" | jq '[.results[] | select(.status == "fail")] | length')"

# README.md used to promise that the per-stack manifests are "where 'CI runs
# the tests' becomes a required rule", and both stacks that have such a rule
# ship it at `recommended`. The sentence was already false when
# ts.ci-runs-tests was demoted and nothing measured it; it says the true thing
# now, and this is what keeps it saying so. Every stack manifest is walked, so
# a fifth stack promoting its own copy goes red here.
claim README.md '"CI runs the tests" is **not** `required` in either stack that has such a' \
  "" \
  "$(yq -r '[.rules[] | select((.id | test("\\.ci-runs-tests$")) and .severity == "required") | .id] | join(", ")' \
    "$BASELINE"/stacks/*.yaml | grep -v '^---$' | tr -d '\n')"
assert_eq "[README.md] ...and there are two such rules to have demoted" "2" \
  "$(yq -r '[.rules[] | select(.id | test("\\.ci-runs-tests$"))] | length' \
    "$BASELINE"/stacks/*.yaml | grep -v '^---$' | awk '{s+=$1} END {print s}')"
assert_eq "[README.md] ...and every stack reference page it now links to exists" "" \
  "$(for f in bash cloudformation typescript python; do
    [ -f "$ROOT/references/$f.md" ] || printf '%s ' "$f"
  done)"

echo "Testing documented claims — placeholders"

# A `gh` that answers `.default_branch` with a branch that is not `main` (so
# no assertion below can pass by coincidence) and echoes the path it was
# given back for anything else, so a gh_api check's own call reveals the path
# it built. It also counts its invocations, which is what pins "only when a
# loaded rule contains the token".
readonly PH_BIN="$WORK/ph-bin"
readonly PH_CALLS="$WORK/ph-calls"
mkdir -p "$PH_BIN"
: >"$PH_CALLS"
cat >"$PH_BIN/gh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$PH_CALLS"
case "\$*" in
  *"--jq .default_branch") echo trunk ;;
  *) printf '%s\n' "\$2" ;;
esac
STUB
chmod +x "$PH_BIN/gh"

ph_repo="$WORK/ph-repo"
mkdir -p "$ph_repo"
git -C "$ph_repo" init -q
git -C "$ph_repo" remote add origin "git@github.com:ccg/ph-repo.git"

ph_probe="$WORK/ph-probe"
mkdir -p "$ph_probe"
cat >"$ph_probe/core.yaml" <<'YAML'
version: 1
rules:
  - id: probe.cmd-placeholders
    category: github
    severity: recommended
    applies_when: {remote: github}
    check:
      type: command
      cmd: 'echo "{owner_repo} {default_branch}"'
      expect: "ccg/ph-repo trunk"
    rationale: "Proves both placeholders expand inside a command cmd."
  - id: probe.path-placeholders
    category: github
    severity: recommended
    applies_when: {remote: github}
    check:
      type: gh_api
      path: "repos/{owner_repo}/branches/{default_branch}/protection"
      jq: "."
      expect: "repos/ccg/ph-repo/branches/trunk/protection"
    rationale: "Proves both placeholders expand inside a gh_api path."
  - id: probe.slugless
    category: github
    severity: recommended
    check: {type: command, cmd: 'echo {owner_repo}'}
    rationale: "Proves the other half of the unresolved-placeholder skip."
YAML

ph_no_token="$WORK/ph-no-token"
mkdir -p "$ph_no_token"
cat >"$ph_no_token/core.yaml" <<'YAML'
version: 1
rules:
  - id: probe.no-placeholder
    category: github
    severity: recommended
    applies_when: {remote: github}
    check: {type: command, cmd: 'true'}
    rationale: "A manifest that never writes {default_branch}."
YAML

# stubbed <baseline> [extra flags...] — the audit, non-offline, against the
# canned stub. No network and no credentials, but the online paths taken.
stubbed() {
  local baseline="$1"
  shift
  PATH="$PH_BIN:$PATH" "$AUDIT" --repo "$ph_repo" --baseline "$baseline" \
    --format json "$@" 2>/dev/null || true
}
ph_verdict() {
  jq -r --arg id "$2" '.results[] | select(.id == $id) | "\(.status) \(.detail)"' <<<"$1"
}
ph_resolutions() { grep -c -- '--jq .default_branch' "$PH_CALLS" || true; }

: >"$PH_CALLS"
ph_out="$(stubbed "$ph_probe")"
claim baseline/SCHEMA.md '`gh_api` `check.path` and a `command` `check.cmd`' \
  "pass" "$(ph_verdict "$ph_out" probe.cmd-placeholders | cut -d' ' -f1)"
assert_eq "[baseline/SCHEMA.md] ...and into the gh_api path, verbatim" "pass" \
  "$(ph_verdict "$ph_out" probe.path-placeholders | cut -d' ' -f1)"
claim baseline/SCHEMA.md 'costs one `gh api` call per run' "1" "$(ph_resolutions)"

: >"$PH_CALLS"
stubbed "$ph_no_token" >/dev/null
claim baseline/SCHEMA.md 'makes no call and does not need `gh` on `PATH` at all' \
  "0" "$(ph_resolutions)"

# Two of the four ways it goes unresolved, one per documented detail string.
# --offline is here; the failed call is in the branch-rule section below.
claim baseline/SCHEMA.md 'reports `status: skip` with detail' \
  "skip default branch unknown" \
  "$(ph_verdict "$(stubbed "$ph_probe" --offline)" probe.cmd-placeholders)"

ph_slugless="$WORK/ph-slugless"
mkdir -p "$ph_slugless"
git -C "$ph_slugless" init -q
claim baseline/SCHEMA.md '`no github remote` or `default branch unknown`' \
  "skip no github remote" \
  "$(ph_verdict "$("$AUDIT" --repo "$ph_slugless" --baseline "$ph_probe" \
    --offline --format json 2>/dev/null || true)" probe.slugless)"

# A branch name outside the documented set is refused rather than escaped.
cat >"$PH_BIN/gh" <<'STUB'
#!/usr/bin/env bash
echo 'a";id;"b'
STUB
chmod +x "$PH_BIN/gh"
claim baseline/SCHEMA.md 'when the branch name falls outside `[A-Za-z0-9._/-]`' \
  "skip default branch unknown" \
  "$(ph_verdict "$(stubbed "$ph_probe")" probe.cmd-placeholders)"

# A remedy.cmd is NOT substituted. Measured by running one and reading what
# it wrote: the literal token, not the slug.
ph_remedy_baseline="$WORK/ph-remedy-baseline"
mkdir -p "$ph_remedy_baseline"
cat >"$ph_remedy_baseline/core.yaml" <<'YAML'
version: 1
rules:
  - id: probe.remedy-unexpanded
    category: github
    severity: recommended
    check: {type: file_exists, path: ccg-remedy-probe.txt}
    remedy: {type: command, cmd: 'printf "%s" "{owner_repo}" >ccg-remedy-probe.txt'}
    rationale: "Proves a remedy.cmd reaches bash -c exactly as written."
YAML
ph_remedy_repo="$WORK/ph-remedy-repo"
mkdir -p "$ph_remedy_repo"
git -C "$ph_remedy_repo" init -q
git -C "$ph_remedy_repo" remote add origin "git@github.com:ccg/ph-remedy.git"
"$APPLY" --repo "$ph_remedy_repo" --baseline "$ph_remedy_baseline" --offline >/dev/null 2>&1 || true
claim baseline/SCHEMA.md 'it reaches `bash -c` exactly as written' \
  "{owner_repo}" "$(cat "$ph_remedy_repo/ccg-remedy-probe.txt" 2>/dev/null || echo "<no file>")"

echo "Testing documented claims — the origin forms the engine parses"

# Each documented form, measured. The ssh:// one is the form that used to
# yield no slug at all, which skipped all sixteen github rules in silence.
origin_slug() {
  local d="$WORK/origin-$2"
  mkdir -p "$d"
  git -C "$d" init -q
  git -C "$d" remote add origin "$1"
  "$AUDIT" --repo "$d" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r .repo || true
}
claim baseline/SCHEMA.md 'git@github.com:owner/repo.git' \
  "owner/repo" "$(origin_slug "git@github.com:owner/repo.git" scp)"
claim baseline/SCHEMA.md 'https://github.com/owner/repo.git' \
  "owner/repo" "$(origin_slug "https://github.com/owner/repo.git" https)"
claim baseline/SCHEMA.md 'ssh://git@github.com/owner/repo.git' \
  "owner/repo" "$(origin_slug "ssh://git@github.com/owner/repo.git" sshurl)"
assert_eq "[baseline/SCHEMA.md] ...and the same three without the .git suffix" \
  "owner/repo owner/repo owner/repo" \
  "$(origin_slug "git@github.com:owner/repo" scp2) $(origin_slug "https://github.com/owner/repo" https2) $(origin_slug "ssh://git@github.com/owner/repo" sshurl2)"
claim baseline/SCHEMA.md 'Both halves of the slug must match `[A-Za-z0-9_.-]+`' \
  "null" "$(origin_slug 'https://github.com/owner/repo";id;"x' hostile)"
claim baseline/SCHEMA.md 'neither half may be the segment `.` or `..`' \
  "null null null" \
  "$(origin_slug "https://github.com/../.." trav1) $(origin_slug "https://github.com/owner/.." trav2) $(origin_slug "https://github.com/./repo" trav3)"
claim baseline/SCHEMA.md '`o.rg/re.po.js` parses' \
  "o.rg/re.po.js" "$(origin_slug "https://github.com/o.rg/re.po.js" dotted)"
claim baseline/SCHEMA.md 'yields an empty slug, which reports `"repo": null`' \
  "null" "$(origin_slug "git@gitlab.com:owner/repo.git" gitlab)"

warn_of() {
  local d="$WORK/warn-$2"
  mkdir -p "$d"
  git -C "$d" init -q
  git -C "$d" remote add origin "$1"
  # stderr only: stdout is discarded first, so `2>&1` lands on the capture.
  { "$AUDIT" --repo "$d" --baseline "$BASELINE" --offline --format json >/dev/null || true; } 2>&1
}
# The eleven command remedies re-derive the slug with their own `sed`,
# because a remedy.cmd is not substituted. references/github.md now states as
# a rule that those copies must accept the same forms the engine does — and
# nothing enforced it, which is exactly how the ssh:// hole opened: the
# engine learned a third form, `applies_when: {remote: github}` stopped
# shielding the remedies on such a clone, and every one of them would have
# run against a slug of `ssh://git@github.com/owner/repo`.
#
# Each pipeline is extracted from the real remedy and run against each of the
# three forms with a `git` that answers `remote get-url origin`. Nothing
# reaches the network: only the pipeline is run, never the `gh` around it.
readonly SED_BIN="$WORK/sed-bin"
mkdir -p "$SED_BIN"
cat >"$SED_BIN/git" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$CCG_FAKE_ORIGIN"
STUB
chmod +x "$SED_BIN/git"

# One pipeline per github command remedy, in manifest order. Everything from
# `git remote get-url origin` to the closing paren; no `sed` expression in
# these remedies contains a paren.
remedy_pipelines() {
  local cmd pipeline
  while IFS= read -r cmd; do
    pipeline="git remote get-url origin${cmd#*git remote get-url origin}"
    printf '%s\n' "${pipeline%%)*}"
  done < <(yq -r '.rules[] | select(.category == "github" and .remedy.type == "command")
                  | .remedy.cmd' "$BASELINE/core.yaml")
}

remedy_slugs() {
  local pipeline url out=""
  while IFS= read -r pipeline; do
    for url in "git@github.com:owner/repo.git" \
      "https://github.com/owner/repo.git" \
      "ssh://git@github.com/owner/repo.git"; do
      out="$out$(PATH="$SED_BIN:$PATH" CCG_FAKE_ORIGIN="$url" bash -c "$pipeline")
"
    done
  done < <(remedy_pipelines)
  printf '%s' "$out" | sort -u | tr '\n' ' ' | sed 's/ $//'
}
readonly REMEDY_COUNT=11
assert_eq "[references/github.md] there are still $REMEDY_COUNT github command remedies" \
  "$REMEDY_COUNT" \
  "$(yq -r '[.rules[] | select(.category == "github" and .remedy.type == "command")]
            | length' "$BASELINE/core.yaml")"
assert_eq "[references/github.md] ...and a pipeline was extracted from every one of them" \
  "$REMEDY_COUNT" "$(remedy_pipelines | grep -c .)"
claim references/github.md \
  '- **The three URL forms in that `sed` must match the three the engine' \
  "owner/repo" "$(remedy_slugs)"

# Producing the right slug is not the whole promise. references/github.md says
# the copies must stay *identical*, and eleven pipelines that each happen to
# work are eleven places for the next edit to land in one of them: the
# behavioural assertion above would stay green through a divergence that only
# a fourth URL form, or a hostile one, would ever reveal.
claim references/github.md 'every remaining copy must stay identical.' \
  "1" "$(remedy_pipelines | sort -u | grep -c .)"

# The other half of the same sentence. A `check.cmd` gets `{owner_repo}` from
# the engine, so no check may re-derive the slug for itself — and until task 1
# they all did. A regression here is worse than one in a remedy: it corrupts
# what a `required` rule *audits*, so the wrong repository is scored and
# reported on, rather than merely written to.
#
# Both read EVERY manifest. A stack rule is as capable of shelling out to
# `git remote get-url origin` as a core one, and a stack manifest was outside
# this guard until baseline/stacks/ existed to put inside it.
assert_eq "[references/github.md] no check.cmd re-derives the slug for itself" "" \
  "$(yq -r '[.rules[] | select(.check.cmd // "" | test("remote get-url origin")) | .id]
            | join(", ")' "${MANIFESTS[@]}")"
assert_eq "[references/github.md] every github command check names its target with {owner_repo}" "" \
  "$(yq -r '[.rules[] | select(.category == "github" and .check.type == "command")
            | select(.check.cmd | test("\\{owner_repo\\}") | not) | .id]
            | join(", ")' "${MANIFESTS[@]}")"

claim baseline/SCHEMA.md 'writes a single line to stderr naming' \
  "ccg-audit: origin is a github.com URL this engine cannot parse into owner/name, so every github rule will skip: git://github.com/owner/repo.git" \
  "$(warn_of "git://github.com/owner/repo.git" githubcom)"
assert_eq "[baseline/SCHEMA.md] ...and says nothing at all about any other host" "" \
  "$(warn_of "https://github.example.invalid/owner/repo.git" otherhost)"

echo "Testing documented claims — applies_when.online"

# Every rule gated on online: true must skip under --offline even when its
# other preconditions hold. Without this the three branch rules would make
# live gh calls from a suite that is forbidden from touching the network.
ghremote="$WORK/ghremote"
mkdir -p "$ghremote"
git -C "$ghremote" init -q
git -C "$ghremote" remote add origin https://github.com/example/example.git
online_ids="$(yq -r '[.rules[] | select(.applies_when.online == true) | .id] | join(" ")' \
  "$BASELINE/core.yaml")"
assert_eq "the baseline still has rules gated on online: true" \
  "gh.branch-protection gh.linear-history gh.no-force-push" "$online_ids"
claim baseline/SCHEMA.md '`online: true` exists for `command` checks that reach the network.' \
  "skip" "$(status_of "$ghremote" gh.no-force-push)"
for id in $online_ids; do
  assert_eq "[baseline/SCHEMA.md] $id skips offline despite a github remote" "skip" \
    "$(status_of "$ghremote" "$id")"
done

echo "Testing documented claims — the three branch rules, against a stubbed gh"

# The three branch rules are `command` checks that shell out to `gh`, so the
# audit cannot run them here: they are gated on `online: true`, and the block
# above proves they skip under --offline. Their *cmd* can still be run, from a
# scenario repo, with a `gh` that answers only the endpoints they read out of
# a directory of canned bodies. Offline, no credentials, and it exercises the
# real rule text straight out of the manifest rather than a copy of it.
readonly STUB_BIN="$WORK/bin"
mkdir -p "$STUB_BIN"

# `gh api <path> [--jq expr]`, answered from $GH_STUB/<path, slashes to _>.
# A path with no file behind it is a 404: nothing on stdout, exit 1 — which is
# what the real gh gives these rules for a repo, a branch, or a ruleset they
# cannot see.
cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = "api" ] || { echo "stub gh: only 'gh api' is stubbed: $*" >&2; exit 2; }
path="$2"
shift 2
expr="."
while [ "$#" -gt 0 ]; do
  case "$1" in
    --jq)
      expr="$2"
      shift 2
      ;;
    *) shift ;;
  esac
done
file="$GH_STUB/${path//\//_}"
[ -f "$file" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
jq -r "$expr" <"$file"
STUB
chmod +x "$STUB_BIN/gh"

SCENARIO_DIR=""    # nosemgrep: constant-should-be-readonly -- reset per scenario
SCENARIO_STUB=""   # nosemgrep: constant-should-be-readonly -- reset per scenario
SCENARIO_SLUG=""   # nosemgrep: constant-should-be-readonly -- reset per scenario
SCENARIO_BRANCH="" # nosemgrep: constant-should-be-readonly -- reset per scenario

# scenario <name> [default branch]: a git repo whose origin is
# https://github.com/ccg/<name>, an empty set of canned API bodies for it,
# and the values the engine would have resolved for it — the slug from
# `origin`, the default branch from GET /repos/{owner}/{repo}. The branch
# defaults to `main`; pass another to model a repo that does not use one.
scenario() {
  SCENARIO_DIR="$WORK/scenario-$1"
  SCENARIO_STUB="$WORK/scenario-$1.gh"
  SCENARIO_SLUG="ccg/$1"
  SCENARIO_BRANCH="${2:-main}"
  mkdir -p "$SCENARIO_DIR" "$SCENARIO_STUB"
  git -C "$SCENARIO_DIR" init -q
  git -C "$SCENARIO_DIR" remote add origin "https://github.com/ccg/$1.git"
}

# api <path> <body>: what the stub returns for that path in this scenario.
api() {
  printf '%s\n' "$2" >"$SCENARIO_STUB/${1//\//_}"
}

RULE_RC=0   # nosemgrep: constant-should-be-readonly -- set by run_rule
RULE_OUT="" # nosemgrep: constant-should-be-readonly -- set by run_rule

# run_rule <id>: the rule's own cmd, from the scenario repo, exactly the way
# _ccg_check_command runs it — the engine's own placeholder expansion, then a
# plain `bash -c` with stderr folded into stdout.
run_rule() {
  local cmd
  cmd="$(id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' "$BASELINE/core.yaml")"
  cmd="$(_ccg_expand_placeholders "$cmd" "$SCENARIO_SLUG" "$SCENARIO_BRANCH")"
  RULE_RC=0
  RULE_OUT="$(cd "$SCENARIO_DIR" &&
    PATH="$STUB_BIN:$PATH" GH_STUB="$SCENARIO_STUB" bash -c "$cmd" 2>&1)" || RULE_RC=$?
}

says() {
  case "$RULE_OUT" in
    *"$1"*) echo yes ;;
    *) echo no ;;
  esac
}

# A default branch that is not `main`. Measured against torvalds/linux:
# `rules/branches/main` answers `[]` with exit 0 for a branch that does not
# exist, identically to a real branch carrying no rules, so nothing
# downstream can catch a hard-coded `main` — the rules have to be handed the
# branch that actually exists. Here the engine resolved `master`, and every
# sentence the three rules produce is about `master`.
scenario other-default master
api "repos/ccg/other-default/rules/branches/master" '[]'

run_rule gh.linear-history
claim references/github.md 'All three follow the actual default branch' \
  "master does not require linear history: no required_linear_history ruleset rule, and classic protection does not require it either." \
  "$RULE_OUT"

for id in gh.branch-protection gh.linear-history gh.no-force-push; do
  run_rule "$id"
  assert_eq "[references/github.md] $id evaluates a non-main-default repo" \
    "1" "$RULE_RC"
  assert_eq "[references/github.md] $id names master, the branch that exists" \
    "yes" "$(says "master")"
  # The bar, unchanged: it must not assert anything at all about a branch the
  # repository does not have. `main` must not appear in the output at all.
  assert_eq "[references/github.md] $id says nothing whatever about main" \
    "no" "$(says "main")"
done

# The repository reads, but the rules endpoint does not — a transient, or a
# token that can see the repo and not its rules. The engine got far enough to
# resolve the default branch, so the rules must say which call failed rather
# than guess at protection.
scenario unreadable-rules
for id in gh.branch-protection gh.linear-history gh.no-force-push; do
  run_rule "$id"
  assert_eq "[references/github.md] $id fails when the rules endpoint is unreadable" "1" "$RULE_RC"
  assert_eq "[references/github.md] $id names the call it could not make" \
    "yes" "$(says "could not read repos/ccg/unreadable-rules/rules/branches/main,")"
done

# ...and one level up: when the engine itself cannot read the default branch,
# the three rules are not evaluated at all. Not a guess, and not a fail —
# `main` is exactly the guess that produced two untrue `required` failures on
# every master-default repo. Run against the canned-body stub with no bodies
# at all, so every call 404s the way an expired token or a typo'd remote
# does. Offline in the only sense that matters: nothing touches the network.
unreadable_repo="$WORK/unreadable-repo"
mkdir -p "$unreadable_repo" "$WORK/empty.gh"
git -C "$unreadable_repo" init -q
git -C "$unreadable_repo" remote add origin "https://github.com/ccg/unreadable.git"
unreadable_out="$(PATH="$STUB_BIN:$PATH" GH_STUB="$WORK/empty.gh" \
  "$AUDIT" --repo "$unreadable_repo" --baseline "$BASELINE" --format json 2>/dev/null || true)"
claim references/github.md 'reports `skip: default branch unknown` rather than guessing' \
  "skip default branch unknown" \
  "$(jq -r '.results[] | select(.id == "gh.linear-history")
            | "\(.status) \(.detail)"' <<<"$unreadable_out")"
assert_eq "[references/github.md] a rule skipped for an unknown branch is not scored" "0" \
  "$(jq -r '[.results[] | select(.id == "gh.linear-history" or .id == "gh.no-force-push")
            | select(.status == "pass" or .status == "fail")] | length' <<<"$unreadable_out")"

# The count in that argument is the whole justification for skipping a
# `required` rule, so it is measured rather than asserted in prose. It is not
# sixteen and it is not thirteen: three of the sixteen github rules are these
# `command` checks, and three of the thirteen `gh_api` ones carry
# `visibility: public`, which is unresolvable for exactly the same reason the
# branch is.
claim references/github.md 'ten fail and six skip' \
  "fail 10 / skip 6" \
  "$(jq -r '[.results[] | select(.category == "github")]
            | "fail \([.[] | select(.status == "fail")] | length)
               / skip \([.[] | select(.status == "skip")] | length)"
            | gsub("\\s+"; " ")' <<<"$unreadable_out")"
assert_eq "[references/github.md] ...and the ten are the ungated gh_api rules" "10" \
  "$(yq -r '[.rules[] | select(.check.type == "gh_api" and .applies_when.visibility == null)]
            | length' "$BASELINE/core.yaml")"
assert_eq "[references/github.md] ...out of thirteen gh_api rules in all" "13" \
  "$(yq -r '[.rules[] | select(.check.type == "gh_api")] | length' "$BASELINE/core.yaml")"

# Every fail in that ten says the connection is at fault, not the repository.
assert_eq "[references/github.md] every one of the ten names the call that failed" "10" \
  "$(jq -r '[.results[] | select(.category == "github" and .status == "fail")
            | select(.detail | startswith("gh api repos/ccg/unreadable failed"))]
            | length' <<<"$unreadable_out")"

# The three branch rules' manual remedies must not name a branch either. The
# check learned to follow the default branch; a remedy that still says "main"
# reproduces the defect one line further down the same report, and
# _ccg_remedy_manual prints it verbatim.
names_a_branch() {
  local text
  text="$(id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .remedy.text' \
    "$BASELINE/core.yaml")"
  if grep -Eqw 'main|master|trunk' <<<"$text"; then echo yes; else echo no; fi
}
for id in gh.branch-protection gh.linear-history gh.no-force-push; do
  assert_eq "[references/github.md] $id's remedy names no specific branch" "no" \
    "$(names_a_branch "$id")"
done

# Ruleset-protected, the shape 12 of 16 CCG-Labs repos are in. The ruleset
# body below is a real `GET /repos/{o}/{r}/rulesets/{id}` response with its
# rule list trimmed; the two variants after it are derived from it with jq.
scenario ruleset-protected
readonly REAL_RULESET='{"id":42,"name":"Protect Main","target":"branch","source_type":"Repository","source":"ccg/ruleset-protected","enforcement":"active","bypass_actors":[],"conditions":{"ref_name":{"exclude":[],"include":["~DEFAULT_BRANCH"]}},"rules":[{"type":"deletion"},{"type":"non_fast_forward"},{"type":"pull_request"}]}'
api "repos/ccg/ruleset-protected/rules/branches/main" \
  '[{"type":"deletion","ruleset_id":42},{"type":"non_fast_forward","ruleset_id":42},{"type":"pull_request","ruleset_id":42}]'
api "repos/ccg/ruleset-protected/rulesets/42" "$REAL_RULESET"

run_rule gh.branch-protection
assert_eq "gh.branch-protection passes on an empty bypass_actors list" "0" "$RULE_RC"
run_rule gh.no-force-push
assert_eq "gh.no-force-push passes on a non_fast_forward ruleset rule" "0" "$RULE_RC"

# A named bypass actor is a finding, and the rule has to name the ruleset.
api "repos/ccg/ruleset-protected/rulesets/42" \
  "$(jq -c '.bypass_actors = [{"actor_id": 1, "actor_type": "OrganizationAdmin", "bypass_mode": "always"}]' <<<"$REAL_RULESET")"
run_rule gh.branch-protection
assert_eq "gh.branch-protection fails on a named bypass actor" "1" "$RULE_RC"
assert_eq "gh.branch-protection names the bypassable ruleset" "yes" "$(says "Protect Main")"

# SIMULATED, not observed: this token has admin on every repo above, so the
# only way to see the documented non-admin response is to delete the field
# GitHub withholds. `null | length` is 0 in jq, so a rule that reads
# `.bypass_actors | length` scores this as "no bypass actors" and PASSES —
# a silent green on the one thing the rule exists to assert.
api "repos/ccg/ruleset-protected/rulesets/42" \
  "$(jq -c 'del(.bypass_actors)' <<<"$REAL_RULESET")"
run_rule gh.branch-protection
claim references/github.md 'GitHub returns `bypass_actors` **only to a caller with write access to the' \
  "1" "$RULE_RC"
assert_eq "gh.branch-protection reports the withheld field rather than passing" \
  "yes" "$(says "withheld its bypass_actors list")"

# Classic protection alone still answers all three without a ruleset.
scenario classic-protected
api "repos/ccg/classic-protected/rules/branches/main" '[]'
api "repos/ccg/classic-protected/branches/main/protection" \
  '{"enforce_admins": {"enabled": true}, "required_linear_history": {"enabled": true}, "allow_force_pushes": {"enabled": false}}'
for id in gh.branch-protection gh.linear-history gh.no-force-push; do
  run_rule "$id"
  assert_eq "$id passes on classic protection alone" "0" "$RULE_RC"
done

# ...and a genuinely unprotected repo still fails, with the detail that says so.
scenario unprotected
api "repos/ccg/unprotected/rules/branches/main" '[]'
run_rule gh.branch-protection
assert_eq "gh.branch-protection fails on a genuinely unprotected main" "1" "$RULE_RC"
assert_eq "gh.branch-protection says main is unprotected when main exists and is not" \
  "yes" "$(says "main is unprotected")"
run_rule gh.linear-history
assert_eq "gh.linear-history fails on a genuinely unprotected main" "1" "$RULE_RC"
assert_eq "gh.linear-history says so of a main that exists" \
  "yes" "$(says "main does not require linear history")"
run_rule gh.no-force-push
assert_eq "gh.no-force-push fails on a genuinely unprotected main" "1" "$RULE_RC"
assert_eq "gh.no-force-push says so of a main that exists" \
  "yes" "$(says "main allows force pushes")"

echo "Testing documented claims — the bash stack"

# Every sentence below is one references/bash.md states about behaviour, and
# every one of them is a sentence that could have been written from memory.
# The stack's own fixture assertions live in tests/baseline-bash.test.sh;
# what is registered here is the PROSE, which is the thing that has gone
# stale eight times in this project and zero times since this file existed.
readonly BDATA="$DATA"

# A bash repo built at run time, so the shapes each claim is about are
# visible at the assertion rather than three directories away.
bash_repo() {
  local dir="$WORK/bash-$1"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\nset -euo pipefail\necho hi\n' >"$dir/script.sh"
  printf '%s' "$dir"
}

# The severity split. Four decidable rules are required; the three that
# judge, execute, or cannot be remedied are not.
claim references/bash.md 'rule that came out of it is that **severity follows decidability**, and this' \
  "required required required required recommended recommended recommended" \
  "$(severity_of bash.lint-script) $(severity_of bash.semgrep-config) $(severity_of bash.precommit-hook) $(severity_of bash.ci-job) $(severity_of bash.editorconfig-sh) $(severity_of bash.lint-script-self-test) $(severity_of bash.shellcheck-clean)"

# editorconfig cascades. A repo that sets indent_style in [*] and only the
# shfmt-specific keys in [*.sh] is compliant; the glob form is not
# recognised and reads as red, which is why the rule is recommended.
ec_cascade="$(bash_repo ec-cascade)"
printf 'root = true\n[*]\nindent_style = space\nindent_size = 2\n\n[*.sh]\nswitch_case_indent = true\nbinary_next_line = false\nspace_redirects = false\n' \
  >"$ec_cascade/.editorconfig"
ec_glob="$(bash_repo ec-glob)"
printf 'root = true\n[*.{sh,bash}]\nindent_style = space\nindent_size = 2\nswitch_case_indent = true\nbinary_next_line = false\nspace_redirects = false\n' \
  >"$ec_glob/.editorconfig"
claim references/bash.md '**editorconfig cascades, and this honours it.**' \
  "pass" "$(status_of "$ec_cascade" bash.editorconfig-sh)"
claim references/bash.md '**Glob matching is not implemented.**' \
  "fail" "$(status_of "$ec_glob" bash.editorconfig-sh)"

# The scope assertion, both halves in one expectation because they only mean
# something together: a different scope passes, no scope at all fails.
pc_alt="$(bash_repo pc-alt)"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n        name: lint-bash\n        entry: bash scripts/ci/lint-bash.sh\n        language: script\n        files: \\.(sh|bash)$\n' \
  >"$pc_alt/.pre-commit-config.yaml"
pc_bare="$(bash_repo pc-bare)"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n        name: lint-bash\n        entry: scripts/ci/lint-bash.sh\n        language: script\n' \
  >"$pc_bare/.pre-commit-config.yaml"
claim references/bash.md '**It asserts that a scope exists, not that the scope is `\.sh$`.**' \
  "pass fail" \
  "$(status_of "$pc_alt" bash.precommit-hook) $(status_of "$pc_bare" bash.precommit-hook)"

# bash.ci-job's rejection table, measured rather than described. Each row is
# a widening this matcher would admit if one clause were dropped.
ci_wf() {
  local dir="$WORK/bashci-$1"
  mkdir -p "$dir/.github/workflows"
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/script.sh"
  printf '%s\n' "$2" >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}
readonly WF_HEAD='name: CI
on:
  push:
  pull_request:
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-latest
    steps:'
# A block scalar. `- run: echo "TODO: …"` is a plain scalar containing `: `,
# which is invalid YAML — yq errors, the workflow is skipped, and the control
# reports a fail from the trigger step rather than from the anchor. Measured:
# in that form, deleting the anchor left this claim green.
ci_echo="$(ci_wf echo "$WF_HEAD
      - run: |
          echo \"TODO: wire up scripts/ci/lint-bash.sh one day\"")"
ci_cmt="$(ci_wf cmt "$WF_HEAD
      - run: |
          # scripts/ci/lint-bash.sh goes here eventually
          true")"
ci_iff="$(ci_wf iff "$WF_HEAD
      - if: false
        run: scripts/ci/lint-bash.sh a.sh")"
ci_push="$(ci_wf push 'name: CI
on:
  push:
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-latest
    steps:
      - run: scripts/ci/lint-bash.sh a.sh')"
ci_ok="$(ci_wf ok "$WF_HEAD
      - run: sudo bash ./scripts/ci/lint-bash.sh a.sh")"
for ci_fixture in "$ci_echo" "$ci_cmt" "$ci_iff" "$ci_push" "$ci_ok"; do
  assert_eq "[references/bash.md] the $(basename "$ci_fixture") row is valid YAML" "ok" \
    "$(yq -o=json '.' "$ci_fixture/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"
done
claim references/bash.md '| `echo "TODO: wire up scripts/ci/lint-bash.sh one day"` | **fail** | dropping the command-position anchor |' \
  "fail fail fail fail pass" \
  "$(status_of "$ci_echo" bash.ci-job) $(status_of "$ci_cmt" bash.ci-job) $(status_of "$ci_iff" bash.ci-job) $(status_of "$ci_push" bash.ci-job) $(status_of "$ci_ok" bash.ci-job)"
# ...and the clause the rule deliberately does NOT assert. A job handed one
# file is green, so a reader must not take this as "every script is linted".
ci_onefile="$(ci_wf onefile "$WF_HEAD
      - run: scripts/ci/lint-bash.sh only-one.sh")"
claim references/bash.md '**It does not assert which files the job is given.**' \
  "pass" "$(status_of "$ci_onefile" bash.ci-job)"

# bash.shellcheck-clean: the tool it runs, the directory it prunes, and the
# one thing it cannot report honestly.
claim references/bash.md '**It runs ShellCheck, not `scripts/ci/lint-bash.sh`,**' \
  "no" \
  "$(id=bash.shellcheck-clean yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' \
    "$BASELINE/stacks/bash.yaml" | grep -q 'lint-bash' && echo yes || echo no)"
# The prune set, all three of its parts, and both directions of the
# .ccgignore half — a rule that pruned everything would satisfy the first two
# measurements on its own.
sc_ign="$WORK/sc-ccgignore"
mkdir -p "$sc_ign/examples"
printf '#!/usr/bin/env bash\nset -euo pipefail\necho ok\n' >"$sc_ign/script.sh"
printf '#!/usr/bin/env bash\ncd $1\n' >"$sc_ign/examples/dirty.sh"
sc_before="$(status_of "$sc_ign" bash.shellcheck-clean)"
printf 'examples/\n' >"$sc_ign/.ccgignore"
cache_reset
sc_after="$(status_of "$sc_ign" bash.shellcheck-clean)"
printf 'no-such-directory\n' >"$sc_ign/.ccgignore"
cache_reset
sc_unrelated="$(status_of "$sc_ign" bash.shellcheck-clean)"
claim references/bash.md '**It prunes exactly what `detect_stacks` prunes, plus `testdata`.**' \
  "pass fail pass fail" \
  "$(status_of "$BDATA/bash-compliant" bash.shellcheck-clean) $sc_before $sc_after $sc_unrelated"
sc_missing_cmd="$(id=bash.shellcheck-clean yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' \
  "$BASELINE/stacks/bash.yaml")"
sc_nobin="$WORK/sc-nobin"
mkdir -p "$sc_nobin"
sc_missing_out="$(cd "$BDATA/bash-bare" && PATH="$sc_nobin" "$(command -v bash)" \
  -c "$sc_missing_cmd" 2>&1)" || true
claim references/bash.md 'is not installed, so this repository'"'"'s shell scripts could not be checked"* —' \
  "yes" "$(case "$sc_missing_out" in *"shellcheck is not installed"*) echo yes ;; *) echo no ;; esac)"

# The `no-backticks` deviation, measured in both directions: zero findings
# over this repository's own shell, and the bad fixture still caught.
bt_files=()
while IFS= read -r bt_f; do bt_files+=("$bt_f"); done < <(
  git -C "$ROOT" ls-files '*.sh' | grep -v '/testdata/' || true
)
bt_hits() {
  (cd "$ROOT" && semgrep scan --config .semgrep.yml --quiet --disable-version-check \
    --metrics=off --json "$@" 2>/dev/null | jq '[.results[]
      | select((.check_id | split(".") | last) == "no-backticks")] | length')
}
if command -v semgrep >/dev/null 2>&1; then
  claim references/bash.md '**253 findings, of which zero were command' \
    "0 1" \
    "$(bt_hits "${bt_files[@]}") $(bt_hits scripts/ci/testdata/bash/bad.sh)"
else
  echo "  SKIP: semgrep is not installed, so the no-backticks measurement was not made"
fi

# The two composition points the shared plan text specifies, of which this
# stack has one. A dependabot fragment for bash does not exist and is not
# shipped; asserting its absence is what stops a later task adding an empty
# one to satisfy a checklist.
claim references/bash.md 'There is no `bash` package ecosystem for' \
  "no merge_asset:.pre-commit-config.yaml" \
  "$(if [ -e "$ASSETS/bash/dependabot-fragment.yml" ]; then echo yes; else echo no; fi) $(yq -r '[.rules[] | select(.remedy.type == "merge_asset") | .remedy.type + ":" + .remedy.dest] | join(" ")' "$BASELINE/stacks/bash.yaml")"

# The one rule ccg-apply cannot satisfy, and the one that needs two passes.
# Both are sentences a reader will act on, so both are measured against a
# real scaffold rather than argued.
bash_scaffold="$(bash_repo scaffold)"
"$APPLY" --repo "$bash_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
claim references/bash.md '**`ccg-apply` cannot satisfy this one,**' \
  "fail manual" \
  "$(status_of "$bash_scaffold" bash.lint-script-self-test) $(cached_audit "$bash_scaffold" | jq -r '.results[] | select(.id == "bash.lint-script-self-test") | .remedy.type')"
claim references/bash.md '**The rule is red at the end of' \
  "fail 0" \
  "$(status_of "$bash_scaffold" bash.editorconfig-sh) $(cached_audit "$bash_scaffold" | jq -r .score.required.fail)"
"$APPLY" --repo "$bash_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
assert_eq "[references/bash.md] ...and green after the second" "pass" \
  "$(status_of "$bash_scaffold" bash.editorconfig-sh)"

# The shared `repo: local` namespace, measured through the stack's REAL
# remedy out of the manifest rather than a copy of it, because the
# `subkeys` line the sentence credits is part of that remedy.
#
# The expectation is the joined, ordered pair of hook ids. A count of 2 is
# satisfied by two copies of either side; "lint-bash is present" is satisfied
# by a merge that threw the repository's own hook away; and "other is
# present" is satisfied by the old behaviour of doing nothing at all.
collide="$WORK/bash-collide"
mkdir -p "$collide"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: other\n        name: other\n        entry: true\n        language: system\n' \
  >"$collide/.pre-commit-config.yaml"
collide_rule="$(id=bash.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$BASELINE/stacks/bash.yaml" | jq -c '{id, remedy}')"
(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$collide_rule" "$collide" "$ASSETS" 0 >/dev/null 2>&1 || true
)
claim references/bash.md '**The engine merges into the matched element now,**' \
  "other,lint-bash" \
  "$(yq -r '[.repos[].hooks[].id] | join(",")' "$collide/.pre-commit-config.yaml")"

# ...and the half of the sentence that says what `subkeys` buys: a repository
# that has customised its copy of the hook keeps the customisation and does
# not get a second hook with the same id.
customised="$WORK/bash-customised"
mkdir -p "$customised"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n        entry: scripts/ci/lint-bash.sh\n        verbose: true\n' \
  >"$customised/.pre-commit-config.yaml"
(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$collide_rule" "$customised" "$ASSETS" 0 >/dev/null 2>&1 || true
)
claim references/bash.md '`subkeys: {hooks: id}` is what makes that safe' \
  "1 true true" \
  "$(yq '[.repos[].hooks[] | select(.id == "lint-bash")] | length' "$customised/.pre-commit-config.yaml") $(yq -r '.repos[0].hooks[0].verbose' "$customised/.pre-commit-config.yaml") $(yq -r '.repos[0].hooks[0].require_serial' "$customised/.pre-commit-config.yaml")"

# require_serial, and the exit-status contract that makes the Baseline
# decision honest. Both are sentences somebody will act on: the first is a
# wrong VERDICT if it is dropped, the second is what stops "nothing was
# checked" being reported as "nothing was found".
claim references/bash.md '**`require_serial: true` is part of the hook, not decoration.**' \
  "true true" \
  "$(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' \
    "$ASSETS/bash/precommit-fragment.yaml") $(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' "$ROOT/.pre-commit-config.yaml")"

lb_empty_bin="$WORK/lb-empty-bin"
mkdir -p "$lb_empty_bin"
lb_rc() {
  local rc=0
  (cd "$ROOT" && PATH="$1" "$(command -v bash)" "$ASSETS/bash/lint-bash.sh" \
    "${@:2}" >/dev/null 2>&1) || rc=$?
  printf '%s' "$rc"
}
claim references/bash.md 'exit status 3** for it — `0` clean, `1` findings, `2` usage, `3` a required' \
  "3 2 0" \
  "$(lb_rc "$lb_empty_bin" "$ASSETS/bash/testdata/bash/good.sh") $(lb_rc "$lb_empty_bin") $(lb_rc "$PATH" "$ASSETS/bash/testdata/bash/good.sh")"
assert_eq "[references/bash.md] ...and 1 stays reserved for findings" "1" \
  "$(lb_rc "$PATH" "$ASSETS/bash/testdata/bash/bad.sh")"

# Core's Baseline job must not be breakable by a stack's toolchain. The
# assertion is on the shipped asset and on this repository's copy of it,
# because a SKIP that only exists in the asset protects nobody here.
skip_of() {
  yq -r '[.jobs["pre-commit"].steps[] | .run // ""]
         | map(select(test("pre-commit run"))) | .[0]' "$1"
}
claim references/bash.md 'now runs `SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format pre-commit run --all-files …`.' \
  "SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format pre-commit run --all-files --show-diff-on-failure SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format pre-commit run --all-files --show-diff-on-failure" \
  "$(skip_of "$ASSETS/core/baseline.yml") $(skip_of "$ROOT/.github/workflows/baseline.yml")"
# ...and the skip must not have broken the rule that asserts the hooks run.
assert_eq "[references/bash.md] the Baseline asset still satisfies quality.ci-runs-precommit" \
  "pass" "$(status_of "$asset_wf" quality.ci-runs-precommit)"

# THE COMPLETENESS GUARD, derived from the filesystem on both sides. Pinning
# the literal SKIP string above says the list has not changed; it says
# nothing about the list being RIGHT. A later stack shipping a hook and
# forgetting core's asset reintroduces the Baseline breakage in every
# repository of that stack, with nothing red until a client sees it.
#
# EVERY hook id, not only the `repo: local` ones, and that widening is a
# correction rather than tidiness. The original guard encoded the reason
# `lint-bash` needs skipping — a missing toolchain — as if it were the only
# reason, so the python stack's HOSTED ruff hooks passed it while breaking the
# job just as thoroughly: `pre-commit run --all-files` exits 1 with "files
# were modified by this hook" whenever a formatter reformats anything, and
# ruff-format's hit rate on a repository that has never been linted is
# essentially 1. Whether pre-commit can BUILD the hook is a different question
# from whether the hook can FAIL this job, and only the second one matters
# here.
# ONE EXPRESSION, used by the loop AND by the count that proves the loop
# looked at something. Two copies is how the widening could be reverted while
# both assertions stayed green: the loop would narrow to `repo: local`, the
# count would keep reporting four, and "unskipped" would stay empty because
# the ruff ids happen to be in SKIP today. Sharing the expression makes
# narrowing it move the number.
fragment_hook_ids() { yq -r '.repos[].hooks[].id' "$@"; }

skip_ids="$(skip_of "$ASSETS/core/baseline.yml" | sed -n 's/^SKIP=\([^ ]*\).*/\1/p')"
unskipped=""
for frag in "$ASSETS"/*/precommit-fragment.yaml; do
  [ -f "$frag" ] || continue
  while IFS= read -r hook_id; do
    [ -n "$hook_id" ] || continue
    case ",$skip_ids," in
      *",$hook_id,"*) ;;
      *) unskipped="$unskipped $(basename "$(dirname "$frag")")/$hook_id" ;;
    esac
  done < <(fragment_hook_ids "$frag")
done
assert_eq "[references/bash.md] every hook id any stack fragment merges in is in core's SKIP list" \
  "" "${unskipped# }"
# ...and the guard is only worth anything if it looked at something. The names
# rather than a count, because a count of four is also what a narrowed guard
# reports the day a fifth hook is added.
assert_eq "[references/bash.md] ...and the hooks it walks are all four, hosted and local alike" \
  "lint-bash lint-cfn ruff-check ruff-format" \
  "$(fragment_hook_ids "$ASSETS"/*/precommit-fragment.yaml |
    grep -v '^---$' | sort | tr '\n' ' ' | sed 's/ $//')"
assert_eq "[references/bash.md] ...of which exactly two are repo: local" "2" \
  "$(yq -r '.repos[] | select(.repo == "local") | .hooks[].id' \
    "$ASSETS"/*/precommit-fragment.yaml | grep -cv '^---$')"

# THE FOURTH LEG OF THE EXIT CONTRACT, measured rather than asserted.
# `semgrep scan` exits 0 when it finds things unless --error is passed, so
# for the lifetime of the ported script the seven house rules gated nothing:
# a file containing a piped installer scored a clean run, and
# `pre-commit run lint-bash --all-files` reported Passed over it. It survived
# because the bad.sh fixture also trips shfmt and shellcheck, so
# "bad.sh fails" was green with the semgrep leg contributing nothing. One
# fixture per tool is what makes each leg's status observable.
if command -v shfmt >/dev/null 2>&1 && command -v shellcheck >/dev/null 2>&1 &&
  command -v semgrep >/dev/null 2>&1 && command -v gitleaks >/dev/null 2>&1; then
  leg_rc() {
    local rc=0
    "$ASSETS/bash/lint-bash.sh" "$ASSETS/bash/testdata/bash/$1" >/dev/null 2>&1 || rc=$?
    printf '%s' "$rc"
  }
  claim references/bash.md 'The ported script ran `semgrep scan … || status=1`. **`semgrep scan` exits 0' \
    "0 1 1 1" \
    "$(leg_rc good.sh) $(leg_rc only-shfmt.sh) $(leg_rc only-shellcheck.sh) $(leg_rc only-semgrep.sh)"
else
  echo "  SKIP: the four lint tools are not all installed, so the leg contract was not measured"
fi

# The keyless workaround, which is the first thing anyone will reach for. It
# used to append a duplicate on every merge after the first; it is refused
# outright now, and the refusal is what both documents state. Three merges,
# because the old defect was invisible after one and this expectation has to
# discriminate against it as well as against a silent no-op.
keyless="$WORK/keyless"
mkdir -p "$keyless"
printf 'repos:\n  - repo: https://example.com/a\n    rev: abc\n    hooks:\n      - id: x\n' \
  >"$keyless/.pre-commit-config.yaml"
cp "$keyless/.pre-commit-config.yaml" "$keyless/orig"
keyless_rule='{"id":"t","remedy":{"type":"merge_asset","src":"bash/precommit-fragment.yaml",
  "dest":".pre-commit-config.yaml","strategy":"append_unique","path":".repos"}}'
keyless_rc=0
(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  for _ in 1 2 3; do
    apply_remedy "$keyless_rule" "$keyless" "$ASSETS" 0 >/dev/null 2>&1 || exit $?
  done
) || keyless_rc=$?
claim references/bash.md '**Dropping `key` is still not the workaround**' \
  "1 0 same" \
  "$keyless_rc $(yq '[.repos[] | select(.repo == "local")] | length' "$keyless/.pre-commit-config.yaml") $(cmp -s "$keyless/orig" "$keyless/.pre-commit-config.yaml" && echo same || echo differs)"

echo "Testing documented claims — the cloudformation stack"

# Every sentence below is one references/cloudformation.md states about
# behaviour. The stack's own fixture assertions live in
# tests/baseline-cloudformation.test.sh; what is registered here is the PROSE.
readonly CFN_MANIFEST="$BASELINE/stacks/cloudformation.yaml"

# A cloudformation repo built at run time, so the shape each claim is about is
# visible at the assertion rather than three directories away. The directory
# name is what detect_stacks keys on, so these carry no shell script and load
# no other stack's manifest.
cfn_repo() {
  local dir="$WORK/cfnclaim-$1"
  mkdir -p "$dir/cloudformation"
  printf 'AWSTemplateFormatVersion: %s\nResources:\n  Q:\n    Type: AWS::SQS::Queue\n' \
    "'2010-09-09'" >"$dir/cloudformation/vpc.yaml"
  printf '%s' "$dir"
}

# The severity split. Four decidable rules are required; the one ccg-apply
# cannot satisfy and the one that is a human judgement are not.
claim references/cloudformation.md 'The house rule the bash stack paid eight commits to learn, applied unchanged.' \
  "required required required required recommended recommended" \
  "$(severity_of cfn.lint-script) $(severity_of cfn.lintrc) $(severity_of cfn.precommit-hook) $(severity_of cfn.ci-job) $(severity_of cfn.lint-script-self-test) $(severity_of cfn.nag-suppressions-justified)"

# THE PLACEHOLDER DECISION. The sentence says there is no companion rule; the
# measurement is that the unedited shipped file scores green and that
# cfn.lintrc is the only rule in the manifest that looks at the file at all.
cfn_shipped="$(cfn_repo shipped-lintrc)"
cp "$ROOT/assets/cloudformation/cfnlintrc" "$cfn_shipped/.cfnlintrc"
claim references/cloudformation.md 'no companion rule is added, deliberately.' \
  "pass cfn.lintrc" \
  "$(status_of "$cfn_shipped" cfn.lintrc) $(yq -r '[.rules[] | select(.id | test("lintrc")) | .id] | join(",")' "$CFN_MANIFEST")"

# ...and both halves of what cfn.lintrc DOES assert, in one expectation: a
# region list is a list with something in it. The scalar is the discriminating
# member — it looks configured to any line-oriented check and gives cfn-lint
# no region at all.
cfn_two="$(cfn_repo two-regions)"
printf 'regions: [eu-west-2, us-west-2]\n' >"$cfn_two/.cfnlintrc"
cfn_scalar="$(cfn_repo scalar-region)"
printf 'regions: us-east-1\n' >"$cfn_scalar/.cfnlintrc"
cfn_emptylist="$(cfn_repo empty-regions)"
printf 'regions: []\n' >"$cfn_emptylist/.cfnlintrc"
claim references/cloudformation.md '**The rule asserts that some region is declared, not that it is the right' \
  "pass fail fail" \
  "$(status_of "$cfn_two" cfn.lintrc) $(status_of "$cfn_scalar" cfn.lintrc) $(status_of "$cfn_emptylist" cfn.lintrc)"

# The two measured cfn-lint behaviours the placeholder argument leans on. Both
# are guarded on the tool, because the suite must run without it — and both
# are the kind of sentence that would otherwise be written from memory.
if command -v cfn-lint >/dev/null 2>&1; then
  cfn_probe="$WORK/cfn-lint-probe"
  mkdir -p "$cfn_probe"
  cp "$ROOT/assets/cloudformation/testdata/cfn/good.yaml" "$cfn_probe/good.yaml"
  printf 'regions:\n  - us-east-l\n' >"$cfn_probe/typo.cfnlintrc"
  cfn_lint_rc() {
    local rc=0
    (cd "$cfn_probe" && cfn-lint --config-file "$1" good.yaml >/dev/null 2>&1) || rc=$?
    printf '%s' "$rc"
  }
  claim references/cloudformation.md '**A typo is not part of the residual.**' \
    "32" "$(cfn_lint_rc typo.cfnlintrc)"
  claim references/cloudformation.md '`cfn-lint --config-file` pointed at a path that' \
    "0" "$(cfn_lint_rc no-such-file.cfnlintrc)"
else
  echo "  SKIP: cfn-lint is not installed, so its config-file behaviour was not measured"
fi

# The scope assertion, both halves in one expectation because they only mean
# something together: a different scope passes, no scope at all fails.
cfn_pc_alt="$(cfn_repo pc-alt)"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-cfn\n        name: lint-cfn\n        entry: bash scripts/ci/lint-cfn.sh\n        language: script\n        files: ^deploy/.*\\.yaml$\n' \
  >"$cfn_pc_alt/.pre-commit-config.yaml"
cfn_pc_bare="$(cfn_repo pc-bare)"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-cfn\n        name: lint-cfn\n        entry: scripts/ci/lint-cfn.sh\n        language: script\n' \
  >"$cfn_pc_bare/.pre-commit-config.yaml"
claim references/cloudformation.md '**It asserts that a scope exists, not that the scope is the shipped regex.**' \
  "pass fail" \
  "$(status_of "$cfn_pc_alt" cfn.precommit-hook) $(status_of "$cfn_pc_bare" cfn.precommit-hook)"

# require_serial: the flag's absence here versus its presence in the bash
# fragment, plus the measurement that justifies the difference — splitting the
# file list changes no cfn-lint verdict.
cfn_serial_measured="not measured"
if command -v cfn-lint >/dev/null 2>&1; then
  cfn_split_dir="$WORK/cfn-split"
  mkdir -p "$cfn_split_dir"
  cp "$ROOT"/assets/cloudformation/testdata/cfn/{good,only-cfn-lint,only-cfn-nag}.yaml \
    "$cfn_split_dir/"
  printf 'regions:\n  - us-east-1\n' >"$cfn_split_dir/.cfnlintrc"
  cfn_split_rcs() {
    local f rc out=""
    for f in good only-cfn-lint only-cfn-nag; do
      rc=0
      (cd "$cfn_split_dir" && cfn-lint --config-file .cfnlintrc "$f.yaml" >/dev/null 2>&1) || rc=$?
      out="$out$rc"
    done
    printf '%s' "$out"
  }
  cfn_whole_rc=0
  (cd "$cfn_split_dir" && cfn-lint --config-file .cfnlintrc \
    good.yaml only-cfn-lint.yaml only-cfn-nag.yaml >/dev/null 2>&1) || cfn_whole_rc=$?
  # Split: clean, error, clean. Whole: the union, which is the error. If
  # cfn-lint ever did resolve across the file list these would diverge.
  cfn_serial_measured="$(cfn_split_rcs) $cfn_whole_rc"
fi
if [ "$cfn_serial_measured" != "not measured" ]; then
  claim references/cloudformation.md '**There is no `require_serial`, and that is measured rather than assumed.**' \
    "null true 020 2" \
    "$(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' \
      "$ASSETS/cloudformation/precommit-fragment.yaml") $(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' "$ASSETS/bash/precommit-fragment.yaml") $cfn_serial_measured"
else
  claim references/cloudformation.md '**There is no `require_serial`, and that is measured rather than assumed.**' \
    "null true" \
    "$(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' \
      "$ASSETS/cloudformation/precommit-fragment.yaml") $(yq -r '.repos[] | select(.repo == "local") | .hooks[0].require_serial' "$ASSETS/bash/precommit-fragment.yaml")"
  echo "  SKIP: cfn-lint is not installed, so split-versus-whole was not measured"
fi

# cfn.ci-job's rejection table, measured rather than described. Each row is a
# widening this matcher would admit if one clause were dropped. Block scalars
# for the echo and comment rows, for the reason the bash section records: the
# plain form is invalid YAML and the control then fails at the trigger step.
cfn_ci_wf() {
  local dir
  dir="$(cfn_repo "ci-$1")"
  mkdir -p "$dir/.github/workflows"
  printf '%s\n' "$2" >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}
readonly CFN_WF_HEAD='name: CI
on:
  push:
  pull_request:
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-latest
    steps:'
cfn_ci_echo="$(cfn_ci_wf echo "$CFN_WF_HEAD
      - run: |
          echo \"TODO: wire up scripts/ci/lint-cfn.sh one day\"")"
cfn_ci_cmt="$(cfn_ci_wf cmt "$CFN_WF_HEAD
      - run: |
          # scripts/ci/lint-cfn.sh goes here eventually
          true")"
cfn_ci_iff="$(cfn_ci_wf iff "$CFN_WF_HEAD
      - if: false
        run: scripts/ci/lint-cfn.sh a.yaml")"
cfn_ci_push="$(cfn_ci_wf push 'name: CI
on:
  push:
permissions:
  contents: read
jobs:
  lint:
    runs-on: ubuntu-latest
    steps:
      - run: scripts/ci/lint-cfn.sh a.yaml')"
cfn_ci_ok="$(cfn_ci_wf ok "$CFN_WF_HEAD
      - run: sudo bash ./scripts/ci/lint-cfn.sh a.yaml")"
for cfn_fixture in "$cfn_ci_echo" "$cfn_ci_cmt" "$cfn_ci_iff" "$cfn_ci_push" "$cfn_ci_ok"; do
  assert_eq "[references/cloudformation.md] the $(basename "$cfn_fixture") row is valid YAML" "ok" \
    "$(yq -o=json '.' "$cfn_fixture/.github/workflows/ci.yml" >/dev/null 2>&1 && echo ok || echo unparseable)"
done
claim references/cloudformation.md '| `echo "TODO: wire up scripts/ci/lint-cfn.sh one day"` | **fail** | dropping the command-position anchor |' \
  "fail fail fail fail pass" \
  "$(status_of "$cfn_ci_echo" cfn.ci-job) $(status_of "$cfn_ci_cmt" cfn.ci-job) $(status_of "$cfn_ci_iff" cfn.ci-job) $(status_of "$cfn_ci_push" cfn.ci-job) $(status_of "$cfn_ci_ok" cfn.ci-job)"
cfn_ci_onefile="$(cfn_ci_wf onefile "$CFN_WF_HEAD
      - run: scripts/ci/lint-cfn.sh only-one.yaml")"
claim references/cloudformation.md '**It does not assert which files the job is given.**' \
  "pass" "$(status_of "$cfn_ci_onefile" cfn.ci-job)"

# WHAT THE TWO TOOLS RETURN. This is the table the whole "which flag gates
# what" argument rests on, and it is the one thing in this stack that a later
# tool upgrade can silently invalidate.
if command -v cfn-lint >/dev/null 2>&1 && command -v cfn_nag_scan >/dev/null 2>&1; then
  cfn_tooldir="$WORK/cfn-tools"
  mkdir -p "$cfn_tooldir"
  cp "$ROOT"/assets/cloudformation/testdata/cfn/*.yaml "$cfn_tooldir/"
  cp "$ROOT/assets/cloudformation/cfnlintrc" "$cfn_tooldir/.cfnlintrc"
  nag_rc() { # <fixture> <extra flag or empty>
    local rc=0
    # shellcheck disable=SC2086 # $2 is a single literal flag or nothing
    (cd "$cfn_tooldir" && cfn_nag_scan $2 --input-path "$1.yaml" >/dev/null 2>&1) || rc=$?
    printf '%s' "$rc"
  }
  # cfn-lint straight, not through lint-cfn.sh. THE SCRIPT AGGREGATES TWO
  # TOOLS INTO ONE EXIT STATUS, so nothing measured through it can say which
  # leg produced that status — which is exactly how the gap below went
  # unnoticed.
  lint_rc() { # <fixture>
    local rc=0
    (cd "$cfn_tooldir" && cfn-lint --config-file .cfnlintrc "$1.yaml" >/dev/null 2>&1) || rc=$?
    printf '%s' "$rc"
  }
  # Computed once, read by both claims below.
  nag_onlynag_flag="$(nag_rc only-cfn-nag --fail-on-warnings)"
  nag_onlynag_noflag="$(nag_rc only-cfn-nag "")"
  nag_bad="$(nag_rc bad --fail-on-warnings)"
  nag_onlylint="$(nag_rc only-cfn-lint --fail-on-warnings)"
  lint_onlynag="$(lint_rc only-cfn-nag)"
  lint_onlylint="$(lint_rc only-cfn-lint)"

  claim references/cloudformation.md '| `cfn_nag_scan` *without* the flag | `0` | `0` when every finding is a warning |' \
    "1 0 3 0 0" \
    "$nag_onlynag_flag $nag_onlynag_noflag $nag_bad $nag_onlylint $lint_onlynag"

  # THE CROSS-CLEANLINESS OF THE TWO SINGLE-TOOL FIXTURES, which nothing held
  # before: it was stated in a comment here and in the fixture headers, and
  # every assertion that looked like it covered it actually measured the
  # AGGREGATE status of lint-cfn.sh. Reproduced: drift only-cfn-lint.yaml so
  # it also trips cfn-nag, then change `cfn-lint … || status=1` to `|| true`,
  # and the shipped self-test still reports "a cfn-lint-only violation fails"
  # — a dead cfn-lint leg, fully green, inside the assertion named for it.
  #
  # All four numbers in one expectation because only the pair discriminates.
  # The diagonal (2, 1) is what makes each leg observable; the anti-diagonal
  # (0, 0) is what stops the diagonal being satisfied by two fixtures that
  # trip nothing at all.
  claim references/cloudformation.md '### Each `only-*` fixture is clean to the other tool, and that is measured' \
    "2 0 0 1" \
    "$lint_onlylint $nag_onlylint $lint_onlynag $nag_onlynag_flag"

  # The shipped script's exit contract, all four legs. `1` is the normalised
  # status: cfn-nag's own answer for bad.yaml is 3, measured just above.
  # cfn_lint_sh <script> <PATH to run under> [template...]. No `shift`: the
  # zero-argument usage case has to be callable, and a shifted "$2" is unbound
  # under set -u exactly then.
  cfn_lint_sh() {
    local rc=0
    (PATH="$2" "$(command -v bash)" "$1" "${@:3}" >/dev/null 2>&1) || rc=$?
    printf '%s' "$rc"
  }
  cfn_scaffold_sh="$WORK/cfn-scaffold"
  mkdir -p "$cfn_scaffold_sh/scripts/ci"
  cp "$ROOT/assets/cloudformation/lint-cfn.sh" "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh"
  cp "$ROOT/assets/cloudformation/cfnlintrc" "$cfn_scaffold_sh/.cfnlintrc"
  cfn_noconf_sh="$WORK/cfn-noconf"
  mkdir -p "$cfn_noconf_sh/scripts/ci"
  cp "$ROOT/assets/cloudformation/lint-cfn.sh" "$cfn_noconf_sh/scripts/ci/lint-cfn.sh"
  # A PATH carrying `dirname` and nothing else, not an empty one. With PATH
  # empty the script cannot run `dirname`, REPO_ROOT resolves to `/`, and the
  # missing `/.cfnlintrc` makes it exit 3 for the OTHER reason — so this leg
  # would read 3 with the tool preflight deleted. Measured: it did.
  cfn_min_bin="$WORK/cfn-min-bin"
  mkdir -p "$cfn_min_bin"
  ln -sf "$(command -v dirname)" "$cfn_min_bin/dirname"
  claim references/cloudformation.md '`0` clean, `1` findings, `2` usage error, **`3` the configured lint could not' \
    "0 1 2 3 3" \
    "$(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$PATH" "$cfn_tooldir/good.yaml") $(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$PATH" "$cfn_tooldir/bad.yaml") $(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$PATH") $(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$cfn_min_bin" "$cfn_tooldir/good.yaml") $(cfn_lint_sh "$cfn_noconf_sh/scripts/ci/lint-cfn.sh" "$PATH" "$cfn_tooldir/good.yaml")"

  # ...and the per-leg contract, which is what makes each leg's death visible.
  # only-cfn-lint.yaml is clean to cfn-nag and only-cfn-nag.yaml is clean to
  # cfn-lint, so each of these fails if and only if its own leg still reports.
  claim references/cloudformation.md 'leg now has exactly one assertion that goes red when it dies.' \
    "0 1 1 1" \
    "$(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$PATH" "$cfn_tooldir/good.yaml") $(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$PATH" "$cfn_tooldir/only-cfn-lint.yaml") $(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$PATH" "$cfn_tooldir/only-cfn-nag.yaml") $(cfn_lint_sh "$cfn_scaffold_sh/scripts/ci/lint-cfn.sh" "$PATH" "$cfn_tooldir/bad.yaml")"
else
  echo "  SKIP: cfn-lint and cfn-nag are not both installed, so the tool contract was not measured"
fi

# Nothing in this stack reaches the network — the whole of the "the ported
# instruction holds exactly as written" argument.
claim references/cloudformation.md '**No rule in this stack reads the network at all**' \
  "" \
  "$(yq -r '[.rules[] | select((.check.cmd // "" | test("(^|[^A-Za-z0-9_])gh "))
            or (.check.type == "gh_api")) | .id] | join(", ")' "$CFN_MANIFEST")"

# The suppression rule's argument rests on a measured fact about cfn-nag that
# the first draft of the reference page got backwards: cfn-nag does NOT
# require a `reason`. Both templates below suppress the same three findings;
# one carries reasons and one carries none, and the tool answers identically.
# That is the sentence the page now makes, and it is the reason the decidable
# half is recorded as available rather than described as already enforced.
if command -v cfn_nag_scan >/dev/null 2>&1; then
  cfn_sup="$WORK/cfn-suppress"
  mkdir -p "$cfn_sup"
  cat >"$cfn_sup/with-reason.yaml" <<'CFNYAML'
AWSTemplateFormatVersion: '2010-09-09'
Resources:
  Sg:
    Type: AWS::EC2::SecurityGroup
    Metadata:
      cfn_nag:
        rules_to_suppress:
          - id: F1000
            reason: already deployed, tracked in INFRA-412
          - id: W9
            reason: already deployed
          - id: W2
            reason: already deployed
    Properties:
      GroupDescription: test
      SecurityGroupIngress:
        - IpProtocol: tcp
          FromPort: 22
          ToPort: 22
          CidrIp: 0.0.0.0/0
CFNYAML
  grep -v '^            reason:' "$cfn_sup/with-reason.yaml" >"$cfn_sup/no-reason.yaml"
  sup_rc() {
    local rc=0
    (cd "$cfn_sup" && cfn_nag_scan --fail-on-warnings --input-path "$1.yaml" >"$cfn_sup/$1.out" 2>&1) || rc=$?
    printf '%s' "$rc"
  }
  sup_with="$(sup_rc with-reason)"
  sup_without="$(sup_rc no-reason)"
  # The counts line rather than the whole output: the output names the input
  # file, so a byte comparison could never be equal.
  sup_same="$(cmp -s <(grep -E 'count:' "$cfn_sup/with-reason.out") \
    <(grep -E 'count:' "$cfn_sup/no-reason.out") && echo same || echo differs)"
  claim references/cloudformation.md '`reason` at all still suppresses the finding**' \
    "1 1 same" "$sup_with $sup_without $sup_same"
  # ...and the control: without the suppression block at all, cfn-nag reports
  # three findings rather than one, so "same" above is not two empty runs.
  grep -v -e '^    Metadata:' -e '^      cfn_nag:' -e '^        rules_to_suppress:' \
    -e '^          - id:' -e '^            reason:' "$cfn_sup/with-reason.yaml" \
    >"$cfn_sup/unsuppressed.yaml"
  # 4, not 3: with the block gone cfn-nag reports F1000 plus W2, W9 and the
  # missing-description W, and its exit status is the violation COUNT. The
  # number is measured rather than reasoned for exactly that reason.
  assert_eq "[references/cloudformation.md] ...and the suppressions really were suppressing" "4" \
    "$(sup_rc unsuppressed)"
else
  echo "  SKIP: cfn-nag is not installed, so the suppression measurement was not made"
fi

# The manual rule reports `manual` everywhere and is scored nowhere.
cfn_manual_bare="$(cfn_repo manual-bare)"
claim references/cloudformation.md 'The rule reports `manual` on every repository' \
  "manual manual" \
  "$(status_of "$cfn_manual_bare" cfn.nag-suppressions-justified) $(status_of "$DATA/cfn-compliant" cfn.nag-suppressions-justified)"

# The two composition points the shared plan text specifies, of which this
# stack — like the bash one — has one. Asserting the fragment's absence is
# what stops a later task adding an empty one to satisfy a checklist.
claim references/cloudformation.md 'Dependabot has no `cloudformation` ecosystem, and' \
  "no merge_asset:.pre-commit-config.yaml" \
  "$(if [ -e "$ASSETS/cloudformation/dependabot-fragment.yml" ]; then echo yes; else echo no; fi) $(yq -r '[.rules[] | select(.remedy.type == "merge_asset") | .remedy.type + ":" + .remedy.dest] | join(" ")' "$CFN_MANIFEST")"

# THE COLLISION, in both orders. The expectation is the joined, ORDERED list
# of lint-* hook ids: a count of 2 is satisfied by two copies of either side,
# and "lint-cfn is present" is satisfied by a merge that discarded the other
# stack's hook.
cfn_rule="$(id=cfn.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$CFN_MANIFEST" | jq -c '{id, remedy}')"
bash_pc_rule="$(id=bash.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$BASELINE/stacks/bash.yaml" | jq -c '{id, remedy}')"
cfn_coexist() { # <name> <first rule> <second rule> → hook ids, joined
  local dir="$WORK/cfn-coexist-$1"
  mkdir -p "$dir"
  printf 'repos:\n  - repo: local\n    hooks:\n      - id: house-hook\n        entry: true\n        language: system\n' \
    >"$dir/.pre-commit-config.yaml"
  (
    # shellcheck source=bin/lib/remedies.sh
    source "$SCRIPT_DIR/../bin/lib/remedies.sh"
    apply_remedy "$2" "$dir" "$ASSETS" 0 >/dev/null 2>&1 || true
    apply_remedy "$3" "$dir" "$ASSETS" 0 >/dev/null 2>&1 || true
  )
  yq -r '[.repos[].hooks[].id] | join(",")' "$dir/.pre-commit-config.yaml"
}
claim references/cloudformation.md '**This is the collision the engine'"'"'s task-4b rewrite was for, and it is now' \
  "house-hook,lint-cfn,lint-bash house-hook,lint-bash,lint-cfn" \
  "$(cfn_coexist cfn-first "$cfn_rule" "$bash_pc_rule") $(cfn_coexist bash-first "$bash_pc_rule" "$cfn_rule")"

# TWO ccg-apply PASSES, and the reason: the first apply writes a shell script,
# which makes the repository a Bash repository for the audit that follows.
# Measured end to end rather than argued.
cfn_scaffold="$(cfn_repo scaffold)"
"$APPLY" --repo "$cfn_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
cfn_after_one="$(cached_audit "$cfn_scaffold" |
  jq -r '"\(.stacks | join(",")) \(.score.required.fail)"')"
"$APPLY" --repo "$cfn_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
claim references/cloudformation.md 'It does mean the honest headline for this stack is **two `ccg-apply` passes**,' \
  "bash,cloudformation 4 0" \
  "$cfn_after_one $(cached_audit "$cfn_scaffold" | jq -r .score.required.fail)"
# ...and the first pass really did clear every CLOUDFORMATION required rule,
# so the four failures above are the bash stack's and not this one's.
assert_eq "[references/cloudformation.md] the first pass clears every required cfn rule" "" \
  "$(cached_audit "$cfn_scaffold" |
    jq -r '[.results[] | select(.stack == "cloudformation" and .severity == "required"
            and .status == "fail") | .id] | join(", ")')"

# "held to the bash stack's bar" is a claim about THIS repository's own CI, so
# it is measured against the workflow rather than asserted. The shellcheck
# argument list is pulled out of the Lint shell step and expanded the way bash
# would expand it, from the repo root: `assets/bash/*.sh` would satisfy every
# other assertion in the suite while silently leaving this stack's two shell
# files unlinted here, and the only thing that notices is a glob that reaches
# them.
cfn_lint_step="$(yq -r '.jobs.ci.steps[] | select(.name == "Lint shell") | .run' \
  "$ROOT/.github/workflows/ci.yml" | tr '\n' ' ' | sed 's/\\ / /g')"
cfn_sc_globs="${cfn_lint_step#*shellcheck }"
cfn_sc_globs="${cfn_sc_globs%%shfmt*}"
cfn_covered="$(cd "$ROOT" && bash -c "shopt -s nullglob; printf '%s\n' $cfn_sc_globs" | sort -u)"
covers() { grep -qxF "$1" <<<"$cfn_covered" && echo yes || echo no; }
# The bash file is the control: it proves the extraction above found a real
# argument list, so the two cloudformation answers cannot be `no` because the
# glob expanded to nothing.
claim references/cloudformation.md '**That is correct rather than a defect,**' \
  "yes yes yes" \
  "$(covers assets/bash/lint-bash.sh) $(covers assets/cloudformation/lint-cfn.sh) $(covers assets/cloudformation/lint-cfn.test.sh)"
if command -v shellcheck >/dev/null 2>&1 && command -v shfmt >/dev/null 2>&1; then
  assert_exit_code "[references/cloudformation.md] ...and both are clean under both tools" 0 \
    bash -c "shellcheck '$ROOT/assets/cloudformation/lint-cfn.sh' '$ROOT/assets/cloudformation/lint-cfn.test.sh' && shfmt -d -i 2 -ci '$ROOT/assets/cloudformation/lint-cfn.sh' '$ROOT/assets/cloudformation/lint-cfn.test.sh'"
else
  echo "  SKIP: shellcheck and shfmt are not both installed"
fi

# Core's SKIP list, from this stack's side. The completeness guard in the bash
# section is filesystem-derived and now walks two fragments; this pins the id
# that guard is protecting.
claim references/cloudformation.md '`SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format pre-commit run --all-files …`, and `lint-cfn` was put' \
  "lint-cfn" \
  "$(yq -r '.repos[] | select(.repo == "local") | .hooks[].id' \
    "$ASSETS/cloudformation/precommit-fragment.yaml")"
assert_eq "[references/cloudformation.md] ...and the SKIP guard now walks three stack fragments" "3" \
  "$(find "$ASSETS" -maxdepth 2 -name precommit-fragment.yaml | wc -l)"

echo "Testing documented claims — the typescript stack"

# Every sentence below is one references/typescript.md states about behaviour.
# The stack's own fixture assertions live in tests/baseline-typescript.test.sh;
# what is registered here is the PROSE.
readonly TS_MANIFEST="$BASELINE/stacks/typescript.yaml"

# A typescript repo built at run time: one root package.json, no *.sh and no
# *.py, so no other stack's manifest is loaded and no other stack's rule can
# be the thing a claim below is measuring.
ts_claim_repo() { # <name> <package.json body> → dir
  local dir="$WORK/tsclaim-$1"
  mkdir -p "$dir"
  printf '%s\n' "$2" >"$dir/package.json"
  printf '%s' "$dir"
}
ts_rc() { # <cmd...> → its exit status
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}

# THE MEASUREMENT THE TWO tsconfig RULES EXIST FOR. A tsc --init tsconfig is
# JSONC, both engines the file_matches path could use refuse it outright, and
# the engine turns a failed query into a fail — so a `query` rule would report
# red on a repository whose file says "strict": true. All four numbers in one
# expectation: the two refusals are what makes the two passes meaningful.
ts_jsonc="$(ts_claim_repo jsonc '{"name": "x"}')"
cat >"$ts_jsonc/tsconfig.json" <<'JSONC'
{
  "compilerOptions": {
    /* Language and Environment */
    "target": "es2022",   // set the language version
    "strict": true,
    "declarationMap": true,
  }
}
JSONC
claim references/typescript.md '`_ccg_check_file_matches` turns a failed query into the literal detail' \
  "5 1 pass pass pass" \
  "$(ts_rc jq -r '.compilerOptions.strict' "$ts_jsonc/tsconfig.json") $(ts_rc yq -r '.compilerOptions.strict' "$ts_jsonc/tsconfig.json") $(status_of "$ts_jsonc" ts.strict) $(status_of "$ts_jsonc" ts.strict-explicit) $(status_of "$ts_jsonc" ts.declaration-map)"

# The duplicated reader. `${cmd%%<marker>*}` yields the WHOLE cmd when the
# marker is absent, so deleting the marker from one rule makes the two
# prefixes differ rather than both collapse to nothing.
ts_reader_of() {
  local cmd
  cmd="$(id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' "$TS_MANIFEST")"
  printf '%s' "${cmd%%# --- end of the shared tsconfig reader*}"
}
ts_reader_a="$(ts_reader_of ts.strict)"
ts_distinct="$(for id in ts.strict ts.strict-explicit ts.declaration-map; do
  ts_reader_of "$id" | md5sum
done | sort -u | grep -c .)"
claim references/typescript.md '**The three copies are identical, and something enforces that.**' \
  "1 3" \
  "$ts_distinct $(yq -r '[.rules[] | select((.check.cmd // "") | test("end of the shared tsconfig reader"))] | length' "$TS_MANIFEST")"
# ...and there is a reader there to compare. Two empty strings are identical.
assert_eq "[references/typescript.md] ...and the shared prefix is a real reader" "yes" \
  "$([ "${#ts_reader_a}" -gt 400 ] && echo yes || echo no)"

# ONE ccg-apply PASS, unlike the CloudFormation stack, because no asset here
# is shell — and the one thing the first pass does NOT finish, measured end to
# end rather than argued.
ts_scaffold="$(ts_claim_repo scaffold '{"name": "@ccg-labs/scaffold", "version": "0.0.0"}')"
"$APPLY" --repo "$ts_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
ts_after_one="$(cached_audit "$ts_scaffold" |
  jq -r '"\(.stacks | join(",")) \(.results[] | select(.id == "ts.dependabot") | .status)"')"
"$APPLY" --repo "$ts_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
claim references/typescript.md '**Nothing in `assets/typescript/` is a shell script**' \
  "0 typescript" \
  "$(find "$ASSETS/typescript" -name '*.sh' | grep -c . || true) $(cached_audit "$ts_scaffold" | jq -r '.stacks | join(",")')"
claim references/typescript.md 'the `npm` ecosystem lands on the *second*' \
  "typescript fail pass" \
  "$ts_after_one $(status_of "$ts_scaffold" ts.dependabot)"

# The required rule one pass cannot clear, and the honest reason attached to
# it. Both halves, because "one required failure remains" is only acceptable
# while it advertises that nothing can apply it unattended.
claim references/typescript.md 'One pass clears every `required` TypeScript rule except **`ts.test-runner`**,' \
  "ts.test-runner manual false" \
  "$(cached_audit "$ts_scaffold" | jq -r '[.results[] | select(.stack == "typescript" and .severity == "required" and .status == "fail") | .id] | join(", ")') $(cached_audit "$ts_scaffold" | jq -r '.results[] | select(.id == "ts.test-runner") | "\(.remedy.type) \(.remedy_available)"')"

ts_no_exports="$(ts_claim_repo noexports '{"name": "x", "main": "./dist/index.js"}')"
ts_str_exports="$(ts_claim_repo strexports '{"name": "x", "exports": "./dist/index.js"}')"
claim references/typescript.md 'A package with no `exports` map **passes**' \
  "pass fail" \
  "$(status_of "$ts_no_exports" ts.exports-package-json) $(status_of "$ts_str_exports" ts.exports-package-json)"
claim references/typescript.md 'It **skips** rather than guessing whenever `origin` is not a GitHub remote' \
  "skip" "$(status_of "$ts_no_exports" ts.repository-url)"
claim references/typescript.md '| `ts.exports-package-json` | `required` | if `exports` is defined, it lists `./package.json` |' \
  "required" "$(severity_of ts.exports-package-json)"

# The boundary after `test`, from the other side: `npm t` is two characters
# away and is not accepted. Both directions in one expectation, or the fail
# could be coming from the workflow rather than from the matcher.
ts_ci_repo() { # <name> <run line> → dir
  local dir
  dir="$(ts_claim_repo "ci-$1" '{"name": "x"}')"
  mkdir -p "$dir/.github/workflows"
  {
    printf 'name: CI\non:\n  push:\n  pull_request:\n'
    printf 'permissions:\n  contents: read\njobs:\n  t:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n      - run: %s\n' "$2"
  } >"$dir/.github/workflows/ci.yml"
  printf '%s' "$dir"
}
claim references/typescript.md '`npm t`, the alias, is not accepted.' \
  "fail pass" \
  "$(status_of "$(ts_ci_repo alias 'npm t')" ts.ci-runs-tests) $(status_of "$(ts_ci_repo full 'npm test')" ts.ci-runs-tests)"

# The library gate, both halves: four queries that begin with the test, and
# five rules that are all recommended because of what it cannot decide.
claim references/typescript.md '**Each of those five rules asks whether `private` is set first, and each is' \
  "4 recommended recommended recommended recommended recommended" \
  "$(yq -r '[.rules[] | select((.check.query // "") | test("^\\(\\(\\.private // false\\)"))] | length' "$TS_MANIFEST") $(severity_of ts.exports-field) $(severity_of ts.publish-access) $(severity_of ts.publish-provenance) $(severity_of ts.files-allowlist) $(severity_of ts.repository-url)"
# ...and truthiness rather than `== true`, in both directions, because a rule
# spelled `.private == true` reports five findings against a package npm will
# not publish.
ts_priv_string="$(ts_claim_repo privstring '{"name": "@x/a", "private": "true"}')"
ts_priv_zero="$(ts_claim_repo privzero '{"name": "@x/a", "private": 0}')"
claim references/typescript.md '**The test is truthiness, not `== true`.**' \
  "pass fail" \
  "$(status_of "$ts_priv_string" ts.exports-field) $(status_of "$ts_priv_zero" ts.exports-field)"

# THE SPLIT. The required rule must not redden a tsconfig that defers to a
# base, the recommended one must be the thing that reports it, and the
# required rule's pass must be as uninformative as the argument says it is.
ts_defer="$(ts_claim_repo defer '{"name": "x"}')"
printf '{"extends": "@tsconfig/strictest/tsconfig.json"}\n' >"$ts_defer/tsconfig.json"
claim references/typescript.md '**Why a second rule rather than a softer message.** A passing `command`' \
  "pass command succeeded fail" \
  "$(status_of "$ts_defer" ts.strict) $(detail_of "$ts_defer" ts.strict) $(status_of "$ts_defer" ts.strict-explicit)"
# ...and the required rule still fails where strict is decidably off, with an
# extends present, or the row above is satisfied by a rule that cannot fail.
ts_defer_false="$(ts_claim_repo deferfalse '{"name": "x"}')"
printf '{"extends": "./base.json", "compilerOptions": {"strict": false}}\n' \
  >"$ts_defer_false/tsconfig.json"
claim references/typescript.md '| `"strict": false` (with or without `extends`) | **fail** — the local file overrides the base |' \
  "fail required" \
  "$(status_of "$ts_defer_false" ts.strict) $(severity_of ts.strict)"

# The demotion, and the population that justifies it. Three of the seven
# shapes, measured; the rest have controls in the stack's own test file.
ts_make="$(ts_ci_repo make 'make test')"
ts_turbo="$(ts_ci_repo turbo 'npx turbo run test')"
ts_env="$(ts_ci_repo env 'CI=1 npm test')"
claim references/typescript.md '**It is `recommended`, and a first draft had it at `required`.**' \
  "recommended fail fail fail" \
  "$(severity_of ts.ci-runs-tests) $(status_of "$ts_make" ts.ci-runs-tests) $(status_of "$ts_turbo" ts.ci-runs-tests) $(status_of "$ts_env" ts.ci-runs-tests)"

# The remedy that deliberately does not exist: the rule accepts either value,
# so ccg-apply must not pick one.
claim references/typescript.md '### `ts.publish-access` has no unattended remedy, deliberately' \
  "manual merge_asset no" \
  "$(id=ts.publish-access yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$TS_MANIFEST") $(id=ts.publish-provenance yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$TS_MANIFEST") $([ -f "$ASSETS/typescript/publish-access-fragment.json" ] && echo yes || echo no)"

# No pre-commit composition point for THIS stack, so core's SKIP list gains
# nothing from it. The fragment count is three because the python stack ships
# one — a hosted hook rather than a `repo: local` one, so it adds nothing to
# SKIP either, which references/python.md states and the guard below measures.
claim references/typescript.md 'There is **no `assets/typescript/precommit-fragment.yaml`**' \
  "no 3" \
  "$([ -f "$ASSETS/typescript/precommit-fragment.yaml" ] && echo yes || echo no) $(find "$ASSETS" -maxdepth 2 -name precommit-fragment.yaml | wc -l)"

echo "Testing documented claims — the python stack"

# Every sentence below is one references/python.md states about behaviour. The
# stack's own fixture assertions live in tests/baseline-python.test.sh; what is
# registered here is the PROSE.
readonly PY_MANIFEST="$BASELINE/stacks/python.yaml"

# A python repo built at run time: one *.py file plus whatever the claim needs,
# and no package.json, no *.sh and no CloudFormation, so no other stack's rule
# can be the thing a claim below is measuring.
py_claim_repo() { # <name> [pyproject.toml body] → dir
  local dir="$WORK/pyclaim-$1"
  mkdir -p "$dir"
  printf 'def main() -> None:\n    pass\n' >"$dir/main.py"
  [ "$#" -ge 2 ] && printf '%s\n' "$2" >"$dir/pyproject.toml"
  printf '%s' "$dir"
}

# THE MEASUREMENT THE WHOLE MANIFEST IS BUILT ON. yq reads TOML but re-encodes
# a .toml target as TOML, and that encoder refuses a root-level sequence — so a
# `query` returning one fails closed on a correct pyproject.toml. Both halves
# in one expectation: the refusal is only interesting beside the scalar that
# works, and the scalar is only interesting beside the refusal.
py_toml="$WORK/pyclaim-toml.toml"
printf '[project]\nname = "x"\nrequires-python = ">=3.11"\ndependencies = ["httpx"]\n' \
  >"$py_toml"
py_rc() { # <cmd...> → its exit status
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}
claim references/python.md '**Every `query` against a `.toml` path must therefore reduce to a scalar.**' \
  "x 0 1 0" \
  "$(yq -r '.project.name' "$py_toml" 2>/dev/null) $(py_rc yq -r '.project.name' "$py_toml") $(py_rc yq -r '.project.dependencies' "$py_toml") $(py_rc yq -r '.project.dependencies | length' "$py_toml")"
# ...and the one query rule in the manifest obeys it, measured by running its
# own query rather than by reading the manifest.
py_q="$(id=py.requires-python yq -r '.rules[] | select(.id == strenv(id)) | .check.query' \
  "$PY_MANIFEST")"
assert_eq "[references/python.md] ...and py.requires-python's own query is scalar-valued" "0 true" \
  "$(py_rc yq -r "$py_q" "$py_toml") $(yq -r "$py_q" "$py_toml" 2>/dev/null)"

# yq's `type` is a YAML tag, not a jq type name, which is why every non-trivial
# expression here is jq over `yq -o=json`. A query ported from the TypeScript
# stack's idiom is silently false rather than an error, which is the worst of
# the two.
# The expression is held in a variable so that ONE string is handed to both
# engines: a second copy typed out for jq could differ from the one given to
# yq, and then the claim would be comparing two different questions.
readonly PY_TYPE_TEST='.project | type == "object"'
claim references/python.md 'A query ported' \
  "!!map false true" \
  "$(yq -r '.project | type' "$py_toml" 2>/dev/null) $(yq -r "$PY_TYPE_TEST" "$py_toml" 2>/dev/null) $(yq -o=json -I=0 '.' "$py_toml" | jq -r "$PY_TYPE_TEST")"

# No rule merges into pyproject.toml, because the remedy engine writes a .toml
# destination through that same encoder. Derived from the manifest so a rule
# added later joins the guard on the commit that adds it.
claim references/python.md '**Nothing in this manifest merges into `pyproject.toml`.**' \
  " py.pyproject copy_asset" \
  "$(yq -r '[.rules[] | select(.remedy.type == "merge_asset" and .remedy.dest == "pyproject.toml") | .id] | join(", ")' "$PY_MANIFEST") $(yq -r '[.rules[] | select(.remedy.dest == "pyproject.toml") | .id + " " + .remedy.type] | join(", ")' "$PY_MANIFEST")"

# The duplicated reader. `${cmd%%<marker>*}` yields the WHOLE cmd when the
# marker is absent, so deleting the marker from one rule makes the prefixes
# differ rather than both collapse to nothing.
py_reader_of() {
  local cmd
  cmd="$(id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .check.cmd' "$PY_MANIFEST")"
  printf '%s' "${cmd%%# --- end of the shared pyproject reader*}"
}
py_distinct="$(for id in py.ruff-config py.ruff-format py.mypy-config py.mypy-strict \
  py.test-runner; do py_reader_of "$id" | md5sum; done | sort -u | grep -c .)"
claim references/python.md '**The five copies are identical, and something enforces that.**' \
  "1 5" \
  "$py_distinct $(yq -r '[.rules[] | select((.check.cmd // "") | test("end of the shared pyproject reader"))] | length' "$PY_MANIFEST")"
# ...and there is a reader there to compare. Two empty strings are identical.
assert_eq "[references/python.md] ...and the shared prefix is a real reader" "yes" \
  "$([ "$(py_reader_of py.ruff-config | wc -c)" -gt 200 ] && echo yes || echo no)"

# The honest diagnostic file_matches structurally cannot produce, beside the
# one it does. Both, because the first is only a claim in the presence of the
# second.
py_broken="$(py_claim_repo broken '[project')"
py_detail_has() { # <repo> <rule id> <needle> → yes|no
  if [[ "$(detail_of "$1" "$2")" == *"$3"* ]]; then echo yes; else echo no; fi
}
claim references/python.md 'That is still true' \
  "fail yes fail yes" \
  "$(status_of "$py_broken" py.ruff-config) $(py_detail_has "$py_broken" py.ruff-config 'cannot be read as TOML') $(status_of "$py_broken" py.requires-python) $(py_detail_has "$py_broken" py.requires-python '<query error>')"

# THE DEMOTION, and the two precedents it rests on, in one expectation.
py_make="$(py_claim_repo cimake)"
mkdir -p "$py_make/.github/workflows"
printf 'name: CI\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make test\n' \
  >"$py_make/.github/workflows/ci.yml"
claim references/python.md 'This is the one place this manifest departs from its brief' \
  "recommended fail recommended recommended" \
  "$(severity_of py.ci-runs-tests) $(status_of "$py_make" py.ci-runs-tests) $(severity_of ts.ci-runs-tests) $(severity_of quality.ci-runs-precommit)"

# py.test-runner: generous about WHERE, exact about WHAT. Both axes in one
# expectation, because either alone is satisfied by a rule that is simply
# loose.
py_poetry="$(py_claim_repo poetry '[tool.poetry.group.dev.dependencies]
pytest = "^8.0"')"
py_plugin="$(py_claim_repo plugin '[dependency-groups]
dev = ["pytest-cov>=5"]')"
claim references/python.md '**The name match is exact.**' \
  "pass fail required" \
  "$(status_of "$py_poetry" py.test-runner) $(status_of "$py_plugin" py.test-runner) $(severity_of py.test-runner)"

# py.lockfile is about a lockfile, not about uv — the judgement the brief did
# not ask for. A Poetry repository satisfies it, and a gitignored lockfile does
# not, which is the other half of the same sentence's promise.
py_lock_poetry="$(py_claim_repo lockpoetry)"
printf 'x\n' >"$py_lock_poetry/poetry.lock"
py_lock_ignored="$(py_claim_repo lockignored)"
git -C "$py_lock_ignored" init -q
printf 'x\n' >"$py_lock_ignored/uv.lock"
printf '*.lock\n' >"$py_lock_ignored/.gitignore"
claim references/python.md 'It ships as *a lockfile is committed*, accepting `uv.lock`,' \
  "pass recommended" \
  "$(status_of "$py_lock_poetry" py.lockfile) $(severity_of py.lockfile)"
py_lock_neveradded="$(py_claim_repo lockneveradded)"
git -C "$py_lock_neveradded" init -q
printf 'x\n' >"$py_lock_neveradded/uv.lock"
claim references/python.md 'is checked, not assumed** — and the test is' \
  "fail fail" \
  "$(status_of "$py_lock_ignored" py.lockfile) $(status_of "$py_lock_neveradded" py.lockfile)"

# py.no-setup-py is narrower than its name, and the extension case is why.
py_setup_meta="$(py_claim_repo setupmeta '[project]
name = "x"')"
printf 'from setuptools import setup\n\nsetup(name="x", version="1.0")\n' \
  >"$py_setup_meta/setup.py"
py_setup_ext="$(py_claim_repo setupext '[project]
name = "x"')"
printf 'from setuptools import setup, Extension\n\nsetup(name="x", version="1.0", ext_modules=[Extension("x", ["x.c"])])\n' \
  >"$py_setup_ext/setup.py"
py_setup_shim="$(py_claim_repo setupshim '[project]
name = "x"')"
printf 'from setuptools import setup\n\nsetup()\n' >"$py_setup_shim/setup.py"
claim references/python.md 'A `setup.py` **still legitimately exists in a project that builds a C or' \
  "fail pass pass" \
  "$(status_of "$py_setup_meta" py.no-setup-py) $(status_of "$py_setup_ext" py.no-setup-py) $(status_of "$py_setup_shim" py.no-setup-py)"

# THE SENTENCE THAT WAS FALSE FOR TWO OF FOUR ROWS. references/python.md
# claims every documented false-red population has a fixture; nothing used to
# construct py.pyproject's (a Bash repo with a stray *.py — the stack's own
# helper builds Python-only repos) or py.precommit-hook's (ruff in CI, no
# pre-commit config). Both are built here as well as in the stack's own file,
# because the claim is about the prose and the prose lives in this registry.
py_stray="$WORK/pyclaim-stray"
mkdir -p "$py_stray/scripts"
printf '#!/usr/bin/env bash\nset -euo pipefail\necho hi\n' >"$py_stray/scripts/deploy.sh"
printf 'print("helper")\n' >"$py_stray/scripts/gen.py"
py_ruffci="$(py_claim_repo ruffci '[tool.ruff]
line-length = 100')"
mkdir -p "$py_ruffci/.github/workflows"
printf 'name: CI\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: uv run ruff check .\n' \
  >"$py_ruffci/.github/workflows/ci.yml"
claim references/python.md 'Every row above has a fixture in `tests/baseline-python.test.sh` constructing' \
  "bash,python 4 fail" \
  "$(cached_audit "$py_stray" | jq -r '.stacks | sort | join(",")') $(cached_audit "$py_stray" | jq '[.results[] | select(.stack == "python" and .severity == "required" and .status == "fail")] | length') $(status_of "$py_ruffci" py.precommit-hook)"

# IMPORTANT 2 — the three machine-readable manifests that falsified the
# `required` justification. All three now scanned; the Pipfile one also pins
# that `-p toml` is mandatory, since a silently unparsed Pipfile would look
# identical to an absent one.
py_pipfile="$(py_claim_repo pipfile)"
printf '[dev-packages]\npytest = ">=8"\n' >"$py_pipfile/Pipfile"
py_setupcfg="$(py_claim_repo setupcfgtest)"
printf '[options.extras_require]\ntest =\n    pytest>=8\n' >"$py_setupcfg/setup.cfg"
py_hatch="$(py_claim_repo hatchtest '[tool.hatch.envs.default]
dependencies = ["pytest>=8"]')"
claim references/python.md '**Three of those were added after review**' \
  "pass pass pass 1 0" \
  "$(status_of "$py_pipfile" py.test-runner) $(status_of "$py_setupcfg" py.test-runner) $(status_of "$py_hatch" py.test-runner) $(py_rc yq -o=json '.' "$py_pipfile/Pipfile") $(py_rc yq -p toml -o=json '.' "$py_pipfile/Pipfile")"

# IMPORTANT 4 — the rival scan was green on the population it calls commonest.
py_rival_req="$(py_claim_repo rivalreq '[tool.ruff]
line-length = 100')"
printf 'black>=24\n' >"$py_rival_req/requirements-dev.txt"
claim references/python.md '**And it walks the same file set `py.test-runner` does**' \
  "fail" "$(status_of "$py_rival_req" py.ruff-format)"

# The pre-commit composition point this stack has and the TypeScript one does
# not, and the property that makes it possible: a hosted hook, so nothing joins
# core's SKIP list.
claim references/python.md '**It is a hosted hook, not `repo: local`.**' \
  " ruff-check,ruff-format" \
  "$(yq -r '[.repos[] | select(.repo == "local") | .hooks[].id] | join(",")' "$ASSETS/python/precommit-fragment.yaml") $(yq -r '[.repos[].hooks[].id] | join(",")' "$ASSETS/python/precommit-fragment.yaml")"
# ...and being hosted did NOT exempt it from core's SKIP list, which is the
# correction the reviewer forced: a hook that rewrites files fails
# `pre-commit run --all-files` whether or not pre-commit could build it.
claim references/python.md '### Both ruff hooks are in core'"'"'s `SKIP=` list, and the first draft'"'"'s argument for leaving them out was wrong' \
  "yes yes yes" \
  "$(skip_of "$ASSETS/core/baseline.yml" | grep -q 'ruff-check' && echo yes || echo no) $(skip_of "$ASSETS/core/baseline.yml" | grep -q 'ruff-format' && echo yes || echo no) $(skip_of "$ASSETS/core/baseline.yml" | grep -qE 'SKIP=[^ ]*,ruff,' && echo yes || echo no)"
# ...and it needs no path_exists gate, unlike the dependabot fragment, because
# a fragment that is a valid config on its own survives the copy-verbatim path.
py_fresh="$WORK/pyclaim-fresh"
mkdir -p "$py_fresh"
py_pch_rule="$(id=py.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$PY_MANIFEST" | jq -c '{id, remedy}')"
(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$py_pch_rule" "$py_fresh" "$ASSETS" 0 >/dev/null 2>&1
) || true
claim references/python.md '**No `path_exists` gate here, unlike Dependabot**' \
  "null true" \
  "$(id=py.precommit-hook yq -r '.rules[] | select(.id == strenv(id)) | .applies_when.path_exists' "$PY_MANIFEST") $(yq -r "$(id=py.precommit-hook yq -r '.rules[] | select(.id == strenv(id)) | .check.query' "$PY_MANIFEST")" "$py_fresh/.pre-commit-config.yaml" 2>/dev/null)"

# The resting state, measured end to end rather than argued, plus the claim it
# rests on — that no asset here is shell, so one pass is the honest headline
# for everything but the gated dependabot rule.
py_scaffold="$(py_claim_repo scaffold)"
"$APPLY" --repo "$py_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
py_after_one="$(cached_audit "$py_scaffold" |
  jq -r '"\(.stacks | join(",")) \([.results[] | select(.stack == "python" and .severity == "required" and .status == "fail")] | length) \(.results[] | select(.id == "py.dependabot") | .status)"')"
"$APPLY" --repo "$py_scaffold" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline >/dev/null 2>&1 || true
cache_reset
claim references/python.md '**Nothing in `assets/python/` is a shell script**' \
  "0 python" \
  "$(find "$ASSETS/python" -name '*.sh' | grep -c . || true) $(cached_audit "$py_scaffold" | jq -r '.stacks | join(",")')"
claim references/python.md '**One pass clears every `required` Python rule.**' \
  "python 0 fail" "$py_after_one"
claim references/python.md 'lands on the *second* `ccg-apply`.**' \
  "pass" "$(status_of "$py_scaffold" py.dependabot)"
# ...and py.lockfile is the recommended one it deliberately cannot clear.
claim references/python.md '`remedy_available: false`' \
  "fail manual false" \
  "$(status_of "$py_scaffold" py.lockfile) $(cached_audit "$py_scaffold" | jq -r '.results[] | select(.id == "py.lockfile") | "\(.remedy.type) \(.remedy_available)"')"

echo "Testing documented claims — append_unique's merge into a matched element"

# Fragments written here rather than under tests/testdata, so each claim's
# input is readable at the point the claim is made. apply_remedy takes the
# assets directory as an argument, which is all it takes to keep them local.
schema_frags="$WORK/schema-frags/core"
mkdir -p "$schema_frags"
cat >"$schema_frags/hooks.yaml" <<'YAML'
repos:
  - repo: local
    hooks:
      # a comment the fragment carries
      - id: lint-cfn
        name: lint cfn
      - id: lint-bash
        name: renamed by the fragment
YAML
printf '{"repos":[{"repo":"local","hooks":[{"id":"lint-cfn"},{"id":"lint-bash"}]}]}\n' \
  >"$schema_frags/hooks.json"
cat >"$schema_frags/hostile.yaml" <<'YAML'
repos:
  - repo: local
    'quote"and\backslash': 1
YAML

# schema_merge <repo dir> <rule json> — one remedy, in a subshell so the
# engine's own `source` cannot leak into this file's namespace. Returns the
# remedy's exit status.
schema_merge() {
  (
    # shellcheck source=bin/lib/remedies.sh
    source "$SCRIPT_DIR/../bin/lib/remedies.sh"
    apply_remedy "$2" "$1" "$WORK/schema-frags" 0 >/dev/null 2>&1
  )
}

# sm_err <repo dir> <rule> — the same remedy again, with only its stderr
# captured. Every refusal claim below measures the diagnostic and not just the
# exit status: the verify-the-write step fails a merge for its own reasons, so
# an exit-status-only assertion stays green through the deletion of the guard
# it names.
sm_err() {
  (
    # shellcheck source=bin/lib/remedies.sh
    source "$SCRIPT_DIR/../bin/lib/remedies.sh"
    { apply_remedy "$2" "$1" "$WORK/schema-frags" 0 >/dev/null; } 2>&1 || true
  )
}

schema_rule() { # <src> <dest> [extra json fields]
  printf '{"id":"t","remedy":{"type":"merge_asset","src":"%s","dest":"%s","strategy":"append_unique","path":".repos"%s}}' \
    "$1" "$2" "${3:+,$3}"
}
readonly KEYED_HOOKS='"key":"repo","subkeys":{"hooks":"id"}'

sm_yaml="$WORK/schema-yaml"
mkdir -p "$sm_yaml"
cat >"$sm_yaml/.pre-commit-config.yaml" <<'YAML'
# a comment the target already had
repos:
  - repo: local
    hooks:
      - id: lint-bash
        name: original
        onlyhere: kept by the merge
YAML
chmod 640 "$sm_yaml/.pre-commit-config.yaml"
sm_yaml_rule="$(schema_rule core/hooks.yaml .pre-commit-config.yaml "$KEYED_HOOKS")"
schema_merge "$sm_yaml" "$sm_yaml_rule"

sm_json="$WORK/schema-json"
mkdir -p "$sm_json"
printf '{"repos":[{"repo":"local","hooks":[{"id":"lint-bash"}]}]}\n' >"$sm_json/list.json"
schema_merge "$sm_json" "$(schema_rule core/hooks.json list.json "$KEYED_HOOKS")"

# The headline. Both engines, in one expectation, because the sentence is
# about append_unique and not about YAML: the *.json destination goes through
# jq and everything else through yq, and only one of the two was ever
# measured before. The joined, ORDERED pair discriminates against every
# plausible near-miss — a count of 2 is two copies of either side, and either
# id alone is satisfied by a merge that dropped one document's contribution.
claim baseline/SCHEMA.md 'whose identity is already there is merged into, not skipped**' \
  "lint-bash,lint-cfn lint-bash,lint-cfn" \
  "$(yq -r '[.repos[].hooks[].id] | join(",")' "$sm_yaml/.pre-commit-config.yaml") $(jq -r '[.repos[].hooks[].id] | join(",")' "$sm_json/list.json")"
claim baseline/SCHEMA.md 'expression text is handed to `jq` for a `*.json` destination and to `yq` for' \
  "lint-bash,lint-cfn lint-bash,lint-cfn" \
  "$(yq -r '[.repos[].hooks[].id] | join(",")' "$sm_yaml/.pre-commit-config.yaml") $(jq -r '[.repos[].hooks[].id] | join(",")' "$sm_json/list.json")"

claim baseline/SCHEMA.md '| has a different scalar | **the fragment wins**, the same convention `deep_merge` follows |' \
  "renamed by the fragment" \
  "$(yq -r '.repos[0].hooks[0].name' "$sm_yaml/.pre-commit-config.yaml")"
claim baseline/SCHEMA.md '**Nothing in the target is ever removed** — a field only the target'"'"'s copy' \
  "kept by the merge" \
  "$(yq -r '.repos[0].hooks[0].onlyhere' "$sm_yaml/.pre-commit-config.yaml")"

# Both comments, in one expectation: the target's own is what plan 1 bought
# by refusing a JSON round trip, and the fragment's is what the plan-of-path-
# pairs buys — the right-hand side of every edit is a node of the fragment
# document rather than a literal, so its comments travel with it.
claim baseline/SCHEMA.md 'fragment rides across into a YAML target** alongside the target'"'"'s own; and' \
  "yes yes" \
  "$(grep -qF '# a comment the target already had' "$sm_yaml/.pre-commit-config.yaml" && echo yes || echo no) $(grep -qF '# a comment the fragment carries' "$sm_yaml/.pre-commit-config.yaml" && echo yes || echo no)"
claim baseline/SCHEMA.md 'file mode is preserved and the write is atomic' \
  "640" "$(stat -c '%a' "$sm_yaml/.pre-commit-config.yaml")"

# Idempotence, byte for byte, on both engines. Every remedy before the bash
# stack was a copy_asset, which refuses to touch an existing file at all, so
# this is the first time the suite's idempotence assertion has been able to
# fail.
cp "$sm_yaml/.pre-commit-config.yaml" "$sm_yaml/after-one"
cp "$sm_json/list.json" "$sm_json/after-one"
schema_merge "$sm_yaml" "$sm_yaml_rule"
schema_merge "$sm_json" "$(schema_rule core/hooks.json list.json "$KEYED_HOOKS")"

# The third measurement is the "copies the file across" half, and nothing
# else in the suite can see it: after one merge a YAML target has already
# been through yq, so re-emitting it is a no-op and a round trip is
# indistinguishable from a copy. This target is indented four spaces and
# already carries everything the fragment does, so it plans no edits — and
# only a copy leaves it byte for byte.
sm_stable="$WORK/schema-stable"
mkdir -p "$sm_stable"
cat >"$sm_stable/.pre-commit-config.yaml" <<'YAML'
repos:
    - repo: local
      hooks:
          - id: lint-cfn
            name: lint cfn
          - id: lint-bash
            name: renamed by the fragment
YAML
cp "$sm_stable/.pre-commit-config.yaml" "$sm_stable/orig"
schema_merge "$sm_stable" "$sm_yaml_rule"
claim baseline/SCHEMA.md 'leaves the target byte for byte identical**: the second pass plans no edits' \
  "same same same" \
  "$(cmp -s "$sm_yaml/after-one" "$sm_yaml/.pre-commit-config.yaml" && echo same || echo differs) $(cmp -s "$sm_json/after-one" "$sm_json/list.json" && echo same || echo differs) $(cmp -s "$sm_stable/orig" "$sm_stable/.pre-commit-config.yaml" && echo same || echo differs)"

# The two refusals in the table, each measured for its exit status AND for
# the target being untouched, because a refusal that half-wrote the file
# would satisfy the first alone.
sm_nokey="$WORK/schema-nokey"
mkdir -p "$sm_nokey"
printf 'repos:\n  - repo: local\n' >"$sm_nokey/.pre-commit-config.yaml"
cp "$sm_nokey/.pre-commit-config.yaml" "$sm_nokey/orig"
nokey_rc=0
schema_merge "$sm_nokey" "$(schema_rule core/hooks.yaml .pre-commit-config.yaml)" || nokey_rc=$?

sm_nosub="$WORK/schema-nosub"
mkdir -p "$sm_nosub"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n' \
  >"$sm_nosub/.pre-commit-config.yaml"
cp "$sm_nosub/.pre-commit-config.yaml" "$sm_nosub/orig"
nosub_rc=0
schema_merge "$sm_nosub" "$(schema_rule core/hooks.yaml .pre-commit-config.yaml '"key":"repo"')" ||
  nosub_rc=$?
claim baseline/SCHEMA.md '| array of mappings | merged, element by element | refused — `is an array of mappings, so it needs an identity field` |' \
  "1 same 1 same" \
  "$nokey_rc $(cmp -s "$sm_nokey/orig" "$sm_nokey/.pre-commit-config.yaml" && echo same || echo differs) $nosub_rc $(cmp -s "$sm_nosub/orig" "$sm_nosub/.pre-commit-config.yaml" && echo same || echo differs)"

sm_scalars="$WORK/schema-scalars"
mkdir -p "$sm_scalars"
printf 'repos:\n  - local\n' >"$sm_scalars/.pre-commit-config.yaml"
cp "$sm_scalars/.pre-commit-config.yaml" "$sm_scalars/orig"
scalars_rc=0
schema_merge "$sm_scalars" "$(schema_rule core/hooks.yaml .pre-commit-config.yaml "$KEYED_HOOKS")" ||
  scalars_rc=$?
claim baseline/SCHEMA.md '| array of scalars | refused — `must be an array of mappings that each carry` | deduped by value |' \
  "1 same" \
  "$scalars_rc $(cmp -s "$sm_scalars/orig" "$sm_scalars/.pre-commit-config.yaml" && echo same || echo differs)"

# The relative-path spelling, measured by the mis-spelling it rules out. A
# subkeys entry naming `repos.hooks` — the absolute path, array level and
# all — leaves the hooks array undeclared, so the merge is refused; `hooks`
# is the spelling that works. Without the negative half the claim would pass
# on any spelling at all.
sm_relpath() {
  local d="$WORK/schema-rel-$1" rc=0
  mkdir -p "$d"
  printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n' \
    >"$d/.pre-commit-config.yaml"
  schema_merge "$d" \
    "$(schema_rule core/hooks.yaml .pre-commit-config.yaml "\"key\":\"repo\",\"subkeys\":{\"$2\":\"id\"}")" ||
    rc=$?
  printf '%s' "$rc"
}
claim baseline/SCHEMA.md 'a **relative field path: mapping field names only, array levels elided**, so' \
  "0 1" "$(sm_relpath ok hooks) $(sm_relpath abs repos.hooks)"

# A mapping key out of the fragment is spliced into the generated expression,
# so it is whitelisted rather than escaped. The fixture's key carries both a
# double quote and a backslash — the two characters that would end the string
# literal the key lands inside.
sm_hostile="$WORK/schema-hostile"
mkdir -p "$sm_hostile"
printf 'repos:\n  - repo: local\n' >"$sm_hostile/.pre-commit-config.yaml"
cp "$sm_hostile/.pre-commit-config.yaml" "$sm_hostile/orig"
#
# The DIAGNOSTIC is measured, not just the exit status, and that is the whole
# assertion: those two characters also break the generated expression, so yq
# rejects it and the remedy fails either way. Deleting the whitelist left an
# exit-status-only version of this claim green — it passed for a reason other
# than the one it names. Only the engine's own message tells the two apart.
hostile_rc=0
hostile_rule="$(schema_rule core/hostile.yaml .pre-commit-config.yaml '"key":"repo"')"
schema_merge "$sm_hostile" "$hostile_rule" || hostile_rc=$?
hostile_err="$(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$hostile_rule" "$sm_hostile" "$WORK/schema-frags" 0 2>&1 >/dev/null || true
)"
claim baseline/SCHEMA.md 'checked against `[A-Za-z0-9_.-]+` first and the' \
  "1 same names-the-field" \
  "$hostile_rc $(cmp -s "$sm_hostile/orig" "$sm_hostile/.pre-commit-config.yaml" && echo same || echo differs) $(case "$hostile_err" in *"cannot address"*) echo names-the-field ;; *) echo "$hostile_err" ;; esac)"

# The two keys a line-oriented whitelist could not see. Split on newlines,
# `a\nb` reads as two ordinary names that both match; `""` is skipped
# entirely by the emptiness guard a line reader needs. Neither could smuggle
# anything past the engine, but the sentence above says a key that does not
# match is refused, and for these two it was not.
cat >"$schema_frags/nlkey.yaml" <<'YAML'
repos:
  - repo: local
    "a\nb": 1
YAML
cat >"$schema_frags/emptykey.yaml" <<'YAML'
repos:
  - repo: local
    "": 1
YAML
sm_badkey() { # <fragment basename>
  local d="$WORK/schema-badkey-$1" rc=0
  mkdir -p "$d"
  printf 'repos:\n  - repo: local\n' >"$d/.pre-commit-config.yaml"
  schema_merge "$d" "$(schema_rule "core/$1" .pre-commit-config.yaml '"key":"repo"')" || rc=$?
  printf '%s' "$rc"
}
claim baseline/SCHEMA.md 'newline and a key that is the empty string, which a line-oriented check' \
  "1 1" "$(sm_badkey nlkey.yaml) $(sm_badkey emptykey.yaml)"

echo "Testing documented claims — the append_unique shapes that are refused"

# THE ALIAS. `yq -o=json` resolves aliases and the engine that applies the
# plan does not, so an edit aimed through an alias node was accepted, did
# nothing, and reported success — exit 0 on a file the fragment never
# reached. Three shapes, because they fail at three different points; the
# third is the plausible one, two `repo:` blocks sharing a hook list. All
# three come from the audited repository's own file, never from a fragment.
sm_alias() { # <name>; target YAML on stdin
  local d="$WORK/schema-alias-$1" rc=0
  mkdir -p "$d"
  cat >"$d/.pre-commit-config.yaml"
  cp "$d/.pre-commit-config.yaml" "$d/orig"
  schema_merge "$d" "$sm_yaml_rule" || rc=$?
  printf '%s %s' "$rc" "$(cmp -s "$d/orig" "$d/.pre-commit-config.yaml" && echo same || echo differs)"
}
alias_whole="$(
  sm_alias whole <<'YAML'
shared: &shared
  - repo: local
    hooks:
      - id: house-style
repos: *shared
YAML
)"
alias_element="$(
  sm_alias element <<'YAML'
blk: &blk
  repo: local
  hooks:
    - id: house-style
repos:
  - *blk
YAML
)"
alias_nested="$(
  sm_alias nested <<'YAML'
h: &h
  - id: house-style
repos:
  - repo: local
    hooks: *h
YAML
)"
claim baseline/SCHEMA.md 'did not land is a failure, not a success**' \
  "1 same 1 same 1 same" "$alias_whole $alias_element $alias_nested"

# An array of mappings the FRAGMENT introduces. This is the shape that was
# green on run one and red on run two: the target's element has no `hooks`,
# so nothing walks that array against anything and it is copied across whole.
sm_introduced="$WORK/schema-introduced"
mkdir -p "$sm_introduced"
printf 'repos:\n  - repo: local\n' >"$sm_introduced/.pre-commit-config.yaml"
cp "$sm_introduced/.pre-commit-config.yaml" "$sm_introduced/orig"
introduced_rc=0
schema_merge "$sm_introduced" \
  "$(schema_rule core/hooks.yaml .pre-commit-config.yaml '"key":"repo"')" || introduced_rc=$?
# ...and the same on a target that does not exist yet, which is the commonest
# one there is. The create path copies the fragment verbatim, so nothing
# planned a merge and nothing looked at the fragment at all: `created ...` on
# run one, refused on run two. Both halves are in the one expectation because
# the sentence is about the requirement, not about which path reaches it.
sm_fresh="$WORK/schema-fresh"
mkdir -p "$sm_fresh"
fresh_rc=0
schema_merge "$sm_fresh" \
  "$(schema_rule core/hooks.yaml .pre-commit-config.yaml '"key":"repo"')" || fresh_rc=$?
# The existing-target half carries its diagnostic, because the verify-the-
# write step refuses this shape too, one run later and from the other side of
# a write: without the classification the claim stays green with the
# pre-write check deleted. The fresh half needs no classification — deleting
# its check creates the file, which the expectation already reads.
introduced_err="$(sm_err "$sm_introduced" \
  "$(schema_rule core/hooks.yaml .pre-commit-config.yaml '"key":"repo"')")"
claim baseline/SCHEMA.md '**The requirement covers arrays the fragment introduces, not only arrays both' \
  "1 same pre-write 1 absent" \
  "$introduced_rc $(cmp -s "$sm_introduced/orig" "$sm_introduced/.pre-commit-config.yaml" && echo same || echo differs) $(case "$introduced_err" in *"could not be repeated"*) echo after-the-write ;; *"it needs an identity field"*) echo pre-write ;; *) echo "$introduced_err" ;; esac) $fresh_rc $([ -e "$sm_fresh/.pre-commit-config.yaml" ] && echo created || echo absent)"

# The create path's own sentence, measured in BOTH directions: a fragment the
# engine could not merge is refused before the copy, and the shipped bash
# fragment — read out of the manifest, against the real assets/ — still
# creates a fresh config. Without the second half the claim is satisfied by a
# guard that refuses everything.
sm_freshok="$WORK/schema-freshok"
mkdir -p "$sm_freshok"
freshok_rule="$(id=bash.precommit-hook yq -o=json -I=0 \
  '.rules[] | select(.id == strenv(id))' "$BASELINE/stacks/bash.yaml" | jq -c '{id, remedy}')"
freshok_rc=0
(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$freshok_rule" "$sm_freshok" "$ASSETS" 0 >/dev/null 2>&1
) || freshok_rc=$?
claim baseline/SCHEMA.md '**The create-from-scratch path is planned too.**' \
  "1 absent 0 created" \
  "$fresh_rc $([ -e "$sm_fresh/.pre-commit-config.yaml" ] && echo created || echo absent) $freshok_rc $([ -e "$sm_freshok/.pre-commit-config.yaml" ] && echo created || echo absent)"

# The second plan's ERRORS, not only its ops. Two shapes reach it, and both
# were green on run one and red on run two before it was read: a nested
# element with no value at its declared subkey, and two sharing one. The
# diagnostic is measured because "the merge did not take" and "could not be
# repeated" are different findings pointing at different files.
cat >"$schema_frags/noid.yaml" <<'YAML'
repos:
  - repo: local
    hooks:
      - id: lint-bash
      - name: no-id-here
YAML
cat >"$schema_frags/dupid.yaml" <<'YAML'
repos:
  - repo: local
    hooks:
      - id: lint-bash
        stages: [pre-commit]
      - id: lint-bash
        stages: [pre-push]
YAML
sm_unrepeatable() { # <fragment basename>
  local d="$WORK/schema-unrep-$1" rc=0 err
  mkdir -p "$d"
  printf 'repos:\n  - repo: local\n' >"$d/.pre-commit-config.yaml"
  cp "$d/.pre-commit-config.yaml" "$d/orig"
  schema_merge "$d" "$(schema_rule "core/$1" .pre-commit-config.yaml "$KEYED_HOOKS")" || rc=$?
  err="$(sm_err "$d" "$(schema_rule "core/$1" .pre-commit-config.yaml "$KEYED_HOOKS")")"
  printf '%s %s %s' "$rc" \
    "$(cmp -s "$d/orig" "$d/.pre-commit-config.yaml" && echo same || echo differs)" \
    "$(case "$err" in *"could not be repeated"*) echo unrepeatable ;; *) echo "$err" ;; esac)"
}
claim baseline/SCHEMA.md 'landed but **could not be repeated is refused** rather than reported as a' \
  "1 same unrepeatable 1 same unrepeatable" \
  "$(sm_unrepeatable noid.yaml) $(sm_unrepeatable dupid.yaml)"

# A fragment-internal alias whose anchor sits on an element that is not
# appended. The merged document then refers to an anchor nothing defines, and
# the diagnostic must name the FRAGMENT — the alias-in-the-target message
# would send the operator to the wrong file entirely.
cat >"$schema_frags/dangling.yaml" <<'YAML'
repos:
  - repo: existing
    hooks: &shared
      - id: shared-hook
  - repo: local
    hooks: *shared
YAML
sm_dangling="$WORK/schema-dangling"
mkdir -p "$sm_dangling"
printf 'repos:\n  - repo: existing\n    hooks:\n      - id: shared-hook\n' \
  >"$sm_dangling/.pre-commit-config.yaml"
cp "$sm_dangling/.pre-commit-config.yaml" "$sm_dangling/orig"
dangling_rule="$(schema_rule core/dangling.yaml .pre-commit-config.yaml "$KEYED_HOOKS")"
dangling_rc=0
schema_merge "$sm_dangling" "$dangling_rule" || dangling_rc=$?
dangling_err="$(sm_err "$sm_dangling" "$dangling_rule")"
claim baseline/SCHEMA.md 'A merged document that **cannot be read back** blames the' \
  "1 same names-the-fragment" \
  "$dangling_rc $(cmp -s "$sm_dangling/orig" "$sm_dangling/.pre-commit-config.yaml" && echo same || echo differs) $(case "$dangling_err" in *"Fix core/dangling.yaml"*) echo names-the-fragment ;; *) echo "$dangling_err" ;; esac)"

# The parked limit, measured rather than asserted, because a documented limit
# nothing measures is a documented guess. Two 23-digit integers agreeing to
# sixteen significant digits: the merge reports SUCCESS and the fragment's
# value is not there.
cat >"$schema_frags/bigint.yaml" <<'YAML'
repos:
  - repo: example
    rev: 12345678901234567890123
YAML
sm_bigint="$WORK/schema-bigint"
mkdir -p "$sm_bigint"
printf 'repos:\n  - repo: example\n    rev: 12345678901234567890999\n' \
  >"$sm_bigint/.pre-commit-config.yaml"
bigint_rc=0
schema_merge "$sm_bigint" \
  "$(schema_rule core/bigint.yaml .pre-commit-config.yaml '"key":"repo"')" || bigint_rc=$?
claim baseline/SCHEMA.md 'Measured with a 23-digit `rev:`.' \
  "0 12345678901234567890999" \
  "$bigint_rc $(yq -r '.repos[0].rev' "$sm_bigint/.pre-commit-config.yaml")"

# A fragment that gives two of its own elements the same identity value.
cat >"$schema_frags/dup.yaml" <<'YAML'
repos:
  - repo: local
    hooks:
      - id: one
  - repo: local
    hooks:
      - id: two
YAML
sm_dup="$WORK/schema-dup"
mkdir -p "$sm_dup"
printf 'repos:\n  - repo: someone-else\n' >"$sm_dup/.pre-commit-config.yaml"
cp "$sm_dup/.pre-commit-config.yaml" "$sm_dup/orig"
dup_rc=0
schema_merge "$sm_dup" "$(schema_rule core/dup.yaml .pre-commit-config.yaml "$KEYED_HOOKS")" ||
  dup_rc=$?
# The diagnostic is measured too: deleting this guard still fails the remedy,
# through the verify-the-write step, so the exit status alone does not tell
# the two apart.
dup_err="$(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$(schema_rule core/dup.yaml .pre-commit-config.yaml "$KEYED_HOOKS")" \
    "$sm_dup" "$WORK/schema-frags" 0 2>&1 >/dev/null || true
)"
claim baseline/SCHEMA.md '- the fragment gives two elements of one array the same identity value, so' \
  "1 same blames-the-fragment" \
  "$dup_rc $(cmp -s "$sm_dup/orig" "$sm_dup/.pre-commit-config.yaml" && echo same || echo differs) $(case "$dup_err" in *"the fragment gives two elements"*) echo blames-the-fragment ;; *) echo "$dup_err" ;; esac)"

# A fragment carrying content beside the array it is pointed at. Measured for
# the exit status, the target being untouched, AND the diagnostic naming both
# dropped keys — without the last, the claim would be satisfied by any
# refusal at all.
cat >"$schema_frags/outside.yaml" <<'YAML'
ci:
  autofix_prs: false
default_language_version:
  python: python3.12
repos:
  - repo: local
    hooks:
      - id: lint-cfn
YAML
sm_outside="$WORK/schema-outside"
mkdir -p "$sm_outside"
printf 'repos:\n  - repo: someone-else\n' >"$sm_outside/.pre-commit-config.yaml"
cp "$sm_outside/.pre-commit-config.yaml" "$sm_outside/orig"
outside_rc=0
outside_rule="$(schema_rule core/outside.yaml .pre-commit-config.yaml "$KEYED_HOOKS")"
schema_merge "$sm_outside" "$outside_rule" || outside_rc=$?
outside_err="$(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$outside_rule" "$sm_outside" "$WORK/schema-frags" 0 2>&1 >/dev/null || true
)"
claim baseline/SCHEMA.md '- **the fragment carries content outside `path`.**' \
  "1 same .ci .default_language_version" \
  "$outside_rc $(cmp -s "$sm_outside/orig" "$sm_outside/.pre-commit-config.yaml" && echo same || echo differs) $(case "$outside_err" in *".ci"*) echo .ci ;; *) echo missing ;; esac) $(case "$outside_err" in *".default_language_version"*) echo .default_language_version ;; *) echo missing ;; esac)"

# `path` naming something that is not an array — in either document, which is
# why both halves are measured.
cat >"$schema_frags/notarray.yaml" <<'YAML'
repos:
  a: 1
YAML
sm_notarray_target="$WORK/schema-notarray-target"
mkdir -p "$sm_notarray_target"
printf 'repos:\n  a: 1\n' >"$sm_notarray_target/.pre-commit-config.yaml"
nat_rc=0
schema_merge "$sm_notarray_target" "$sm_yaml_rule" || nat_rc=$?
sm_notarray_frag="$WORK/schema-notarray-frag"
mkdir -p "$sm_notarray_frag"
printf 'repos:\n  - repo: local\n' >"$sm_notarray_frag/.pre-commit-config.yaml"
naf_rc=0
schema_merge "$sm_notarray_frag" \
  "$(schema_rule core/notarray.yaml .pre-commit-config.yaml "$KEYED_HOOKS")" || naf_rc=$?
# The DIAGNOSTIC on both halves. Neither exit status discriminates on its
# own: an object where an array belongs makes the plan program itself error
# out, so the remedy fails whether or not this branch exists. Only the
# message says which document is wrong, and which one it is.
nat_err="$(sm_err "$sm_notarray_target" "$sm_yaml_rule")"
naf_err="$(sm_err "$sm_notarray_frag" \
  "$(schema_rule core/notarray.yaml .pre-commit-config.yaml "$KEYED_HOOKS")")"
claim baseline/SCHEMA.md '- `path` names something that is not an array, in either document;' \
  "1 target-not-an-array 1 fragment-has-no-array" \
  "$nat_rc $(case "$nat_err" in *"the target's .repos is not an array"*) echo target-not-an-array ;; *) echo "$nat_err" ;; esac) $naf_rc $(case "$naf_err" in *"the fragment has no array at .repos"*) echo fragment-has-no-array ;; *) echo "$naf_err" ;; esac)"

# A target that exists but is empty. It reads as a document of `null`, and
# `select(fi == 0)` over an empty file yields nothing at all, so the engine
# would have written an empty file over it and called that a merge.
sm_empty="$WORK/schema-empty"
mkdir -p "$sm_empty"
: >"$sm_empty/.pre-commit-config.yaml"
empty_rc=0
schema_merge "$sm_empty" "$sm_yaml_rule" || empty_rc=$?
# The diagnostic again, and for the same reason: without this guard the
# verify-the-write step catches the empty write anyway, so the exit status
# says nothing about whether the engine understood what was wrong.
empty_err="$(sm_err "$sm_empty" "$sm_yaml_rule")"
claim baseline/SCHEMA.md '- the target file exists but is empty, which reads as a document of `null`' \
  "1 0 names-the-empty-target" \
  "$empty_rc $(wc -c <"$sm_empty/.pre-commit-config.yaml") $(case "$empty_err" in *".pre-commit-config.yaml is empty"*) echo names-the-empty-target ;; *) echo "$empty_err" ;; esac)"

# The two rows of the merge table nothing measured yet: a field the target's
# element does not have, and a mapping both documents have. The element's key
# list is read in order, so one expectation pins that `added` arrived, that
# `nullfield` did NOT, and that neither displaced what was already there.
cat >"$schema_frags/fields.yaml" <<'YAML'
repos:
  - repo: local
    added: from the fragment
    nullfield: null
    meta:
      b: 2
YAML
sm_fields="$WORK/schema-fields"
mkdir -p "$sm_fields"
printf 'repos:\n  - repo: local\n    meta:\n      a: 1\n' >"$sm_fields/.pre-commit-config.yaml"
schema_merge "$sm_fields" "$(schema_rule core/fields.yaml .pre-commit-config.yaml '"key":"repo"')"
claim baseline/SCHEMA.md '| does not have the field | the fragment'"'"'s value is added, unless it is `null` |' \
  "repo,meta,added" \
  "$(yq -r '[.repos[0] | keys[]] | join(",")' "$sm_fields/.pre-commit-config.yaml")"
claim baseline/SCHEMA.md '| has a mapping, and so does the fragment | recursed into, field by field |' \
  "a,b" "$(yq -r '[.repos[0].meta | keys[]] | sort | join(",")' "$sm_fields/.pre-commit-config.yaml")"

# No bash rule reaches the network, which is the whole of the "these do not
# contradict each other" argument about branch protection.
claim references/bash.md '**These do not contradict each other**' \
  "" \
  "$(yq -r '[.rules[] | select((.applies_when.online == true) or (.applies_when.remote != null)
            or (.check.type == "gh_api")) | .id] | join(", ")' "$BASELINE/stacks/bash.yaml")"

echo "Testing documented claims — severities the reference files state"

claim references/github.md '- `gh.branch-protection`. The assertion is right for both mechanisms' \
  "recommended" "$(severity_of gh.branch-protection)"
claim references/github.md '- `gh.linear-history`, `gh.no-force-push`. A merge commit on `main` cannot be' \
  "required" "$(severity_of gh.linear-history)"
assert_eq "[references/github.md] gh.no-force-push is required too" "required" \
  "$(severity_of gh.no-force-push)"
claim references/quality.md '`quality.dependabot` is `recommended` too, and that is a demotion.' \
  "recommended" "$(severity_of quality.dependabot)"
claim baseline/core.yaml 'Promoting it to `required` would break the headline claim, because no' \
  "recommended" "$(severity_of docs.license)"

echo "Testing documented claims — the counts README.md prints"

# A count in prose is the single easiest claim to leave stale, and README.md
# has already carried a wrong one: it still said 17/18 after two rules were
# demoted. Deriving both numbers from the manifest is one line.
count_by() {
  key="$1" want="$2" yq -r \
    '[.rules[] | select(.[strenv(key)] == strenv(want))] | length' "$BASELINE/core.yaml"
}
claim README.md '16 `required`, 21 `recommended`' \
  "16 21" "$(count_by severity required) $(count_by severity recommended)"
claim README.md 'holds 37 stack-independent rules' \
  "37" "$(yq -r '.rules | length' "$BASELINE/core.yaml")"
declare -A CATEGORY_COUNTS=([docs]=8 [quality]=9 [agent]=4 [github]=16)
for cat in "${!CATEGORY_COUNTS[@]}"; do
  want="${CATEGORY_COUNTS[$cat]}"
  assert_eq "[README.md] the $cat category still has $want rules" \
    "$want" "$(count_by category "$cat")"
done

# EVERY SPELLED-OUT STACK RULE COUNT, DERIVED FROM THE MANIFEST THAT HOLDS IT.
# This is the third count-drift occurrence on this plan and the first two were
# each fixed one sentence at a time. Adding py.name-not-placeholder took
# baseline/stacks/python.yaml from twelve rules to thirteen and left three
# sentences behind — the manifest's own header, references/python.md's opening
# line, and baseline/SCHEMA.md's `command`-versus-`query` breakdown — because
# the guards above derive from core.yaml and the only stack count anything
# derived was the README table's.
#
# Every stack manifest opens with "these <numeral> rules" and every reference
# page opens with "<Numeral> rules.", so one loop over the filesystem covers
# all eight and the next stack joins the guarded set on the commit that adds it.
numeral() { # <n> → the English word this repo's prose spells it with
  case "$1" in
    1) echo one ;; 2) echo two ;; 3) echo three ;; 4) echo four ;;
    5) echo five ;; 6) echo six ;; 7) echo seven ;; 8) echo eight ;;
    9) echo nine ;; 10) echo ten ;; 11) echo eleven ;; 12) echo twelve ;;
    13) echo thirteen ;; 14) echo fourteen ;; 15) echo fifteen ;;
    16) echo sixteen ;; 17) echo seventeen ;; 18) echo eighteen ;;
    # Loud rather than silent: an unmapped count must fail the assertion that
    # reads it, not quietly match a doc that also says nothing.
    *) echo "UNMAPPED-$1" ;;
  esac
}
rules_of() { # <manifest> <jq filter over one rule> → how many rules satisfy it
  yq -o=json '.rules' "$1" | jq "[.[] | select($2)] | length"
}
stack_pages_seen=0
for _stack_file in "$BASELINE"/stacks/*.yaml; do
  stack="$(basename "$_stack_file" .yaml)"
  page="references/$stack.md"
  total="$(yq -o=json '.rules' "$_stack_file" | jq 'length')"
  word="$(numeral "$total")"
  stack_pages_seen=$((stack_pages_seen + 1))
  assert_contains "[baseline/stacks/$stack.yaml] its header still spells its own rule count \"$word\"" \
    "$(<"$_stack_file")" "these $word rules"
  assert_contains "[$page] still opens with \"${word^} rules.\"" \
    "$(<"$ROOT/$page")" "${word^} rules."
done
# ...and the loop really walked every manifest, or an empty glob asserts
# nothing at all. Both sides from the filesystem, independently.
assert_eq "every stack manifest and its reference page were checked for a stale count" \
  "$(find "$BASELINE/stacks" -maxdepth 1 -name '*.yaml' | wc -l)" "$stack_pages_seen"

# The two finer-grained Python counts, which are the two that actually went
# stale. SCHEMA.md's is a breakdown by check type, so it drifts on any rule
# added — not only on one that changes the total.
claim baseline/SCHEMA.md 'eight are `command` for this reason and' \
  "eight thirteen four" \
  "$(numeral "$(rules_of "$PY_MANIFEST" '.check.type == "command"')") $(numeral "$(yq -o=json '.rules' "$PY_MANIFEST" | jq 'length')") $(numeral "$(rules_of "$PY_MANIFEST" '.check.query != null')")"
claim references/python.md 'Thirteen rules. Four are `required`' \
  "thirteen four" \
  "$(numeral "$(yq -o=json '.rules' "$PY_MANIFEST" | jq 'length')") $(numeral "$(rules_of "$PY_MANIFEST" '.severity == "required"')")"

echo "Testing documented claims — what assets/core/gitignore actually ignores"

# quality.gitignore's rationale is about "a local secrets file", and for a
# while the asset that remedies it shipped no .env line at all.
scaffolded="$WORK/scaffolded-gitignore"
mkdir -p "$scaffolded"
git -C "$scaffolded" init -q
cp "$ROOT/assets/core/gitignore" "$scaffolded/.gitignore"
ignores() {
  if git -C "$scaffolded" -c core.excludesFile=/dev/null check-ignore -q "$1"; then
    echo yes
  else
    echo no
  fi
}
claim references/quality.md 'ignores `.env` and `.env.*` (keeping' "yes" "$(ignores .env)"
assert_eq "[references/quality.md] ...and .env.local" "yes" "$(ignores .env.local)"
assert_eq "[references/quality.md] ...but not .env.example" "no" "$(ignores .env.example)"
for path in __pycache__/m.cpython-312.pyc x.pyc dist/app.js build/out.o coverage/index.html; do
  assert_eq "[references/quality.md] the scaffolded .gitignore covers $path" "yes" "$(ignores "$path")"
done

echo "Testing documented claims — multi-stack composition and convergence"

# ONE polyglot repository, scaffolded to its fixed point, answers three of the
# README's headline sentences. Built here rather than reused from
# tests/baseline-integration.test.sh because a claim must measure the prose
# where the prose is registered — but deliberately ONE repository, because
# each pass costs two audits.
mstack="$WORK/mstack-poly"
mkdir -p "$mstack"
git -C "$mstack" init -q
printf '#!/usr/bin/env bash\necho hi\n' >"$mstack/deploy.sh"
printf '{"name": "x"}\n' >"$mstack/package.json"
printf 'def main() -> None:\n    pass\n' >"$mstack/main.py"

mstack_apply() {
  "$APPLY" --repo "$mstack" --baseline "$BASELINE" --assets "$ASSETS" --offline \
    >/dev/null 2>&1 || true
}
mstack_hash() {
  find "$mstack" -path '*/.git' -prune -o -type f -print0 |
    sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1
}
mstack_apply
mstack_one="$(mstack_hash)"
mstack_apply
mstack_two="$(mstack_hash)"
mstack_apply
mstack_three="$(mstack_hash)"
cache_reset

# Two passes, not one, and not three: the first pass is not the fixed point
# and the third writes nothing. Both halves, because "converges in two" is
# false in both directions on its own.
claim README.md '**`ccg-apply` converges in two passes, not one**' \
  "changed same" \
  "$([ "$mstack_one" = "$mstack_two" ] && echo same || echo changed) $([ "$mstack_two" = "$mstack_three" ] && echo same || echo changed)"

# The note ccg-apply prints, in both directions: the productive first pass over
# a bare repository says so, and the third pass over this converged polyglot
# — which had nothing left to apply — does not. $scaffold_out was captured
# from an apply this file already ran, several hundred lines above.
mstack_quiet="$("$APPLY" --repo "$mstack" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline 2>&1 || true)"
claim README.md '**`ccg-apply` now says so itself.**' \
  "yes no yes" \
  "$(grep -q 'run ccg-apply again' <<<"$scaffold_out" && echo yes || echo no) $(grep -q 'run ccg-apply again' <<<"$mstack_quiet" && echo yes || echo no) $(grep -q 'Re-auditing' <<<"$mstack_quiet" && echo yes || echo no)"

# The one required rule a scaffold cannot clear, anywhere in the tree.
claim README.md 'TypeScript repository rests at one required finding**' \
  "ts.test-runner false" \
  "$(cached_audit "$mstack" | jq -r '[.results[] | select(.severity == "required" and .status == "fail") | .id] | join(" ")') $(cached_audit "$mstack" | jq -r '.results[] | select(.id == "ts.test-runner") | .remedy_available')"

# The composition points, derived from the manifests rather than named, so a
# stack adding or dropping one goes red here.
stacks_merging_into() { # <dest> → the stack names whose manifest merges into it
  local dest="$1" f out=""
  for f in "$BASELINE"/stacks/*.yaml; do
    if [ "$(dest="$dest" yq -o=json '[.rules[] | select(.remedy.type == "merge_asset" and .remedy.dest == env(dest))] | length' "$f")" != "0" ]; then
      out="$out$(basename "$f" .yaml) "
    fi
  done
  printf '%s' "${out% }"
}
claim README.md '`bash`, `cloudformation` and `python` merge hooks into' \
  "bash cloudformation python|python typescript" \
  "$(stacks_merging_into .pre-commit-config.yaml)|$(stacks_merging_into .github/dependabot.yml)"

# The four stack manifests, counted from the files. The README's table states
# each of these twice — once as a total and once as a required count — and
# both halves are here.
claim README.md 'All four stacks have shipped.' \
  "7/4 6/4 16/5 13/4" \
  "$(for s in bash cloudformation typescript python; do
    printf '%s/%s ' \
      "$(yq -o=json '.rules' "$BASELINE/stacks/$s.yaml" | jq 'length')" \
      "$(yq -o=json '.rules' "$BASELINE/stacks/$s.yaml" | jq '[.[] | select(.severity == "required")] | length')"
  done | sed 's/ $//')"
for row in '| 7 — 4 `required` |' '| 6 — 4 `required` |' '| 16 — 5 `required` |' \
  '| 13 — 4 `required` |'; do
  assert_contains "[README.md] the stack table still states $row" "$(<"$ROOT/README.md")" "$row"
done

# `--force` DOES NOT REFRESH A STALE ASSET, because ccg-apply only reaches the
# remedies of FAILING rules and a stale-but-valid workflow passes. The
# migration sentence in both documents rests on this, and it is the kind of
# thing everyone assumes the other way round.
#
# Measured on a STACKLESS repository on purpose: the asset is core's, and a
# core-only audit is a third the cost of the polyglot one above.
stale_repo="$WORK/mstack-stale"
mkdir -p "$stale_repo"
git -C "$stale_repo" init -q
"$APPLY" --repo "$stale_repo" --baseline "$BASELINE" --assets "$ASSETS" --offline \
  >/dev/null 2>&1 || true
stale_wf="$stale_repo/.github/workflows/baseline.yml"
printf 'name: Baseline\non:\n  push:\n  pull_request:\npermissions:\n  contents: read\njobs:\n  b:\n    runs-on: ubuntu-latest\n    steps:\n      - run: pre-commit run --all-files\n' \
  >"$stale_wf"
stale_before="$(sha256sum "$stale_wf" | cut -d' ' -f1)"
cache_reset
stale_status="$(status_of "$stale_repo" quality.ci-workflow)"
"$APPLY" --repo "$stale_repo" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline --force >/dev/null 2>&1 || true
stale_after="$(sha256sum "$stale_wf" | cut -d' ' -f1)"
claim README.md 'where the rule still passes, `--force` does not change that.**' \
  "pass same" \
  "$stale_status $([ "$stale_before" = "$stale_after" ] && echo same || echo differs)"
claim references/quality.md '**`ccg-apply --force` does not fix this**' \
  "pass same" \
  "$stale_status $([ "$stale_before" = "$stale_after" ] && echo same || echo differs)"
# ...and the documented migration works: delete it, re-apply, get the asset.
rm "$stale_wf"
"$APPLY" --repo "$stale_repo" --baseline "$BASELINE" --assets "$ASSETS" --offline \
  >/dev/null 2>&1 || true
cache_reset
claim references/quality.md '**The migration is to delete the file and re-run `ccg-apply`**' \
  "" "$(diff "$ROOT/assets/core/baseline.yml" "$stale_wf" || echo differs)"

# THE OTHER DIRECTION, WHICH BOTH DOCUMENTS USED TO DENY. Everything above is
# about a rule that PASSES over a stale asset, and both pages generalised from
# it — references/quality.md said "the same applies to every other copy_asset
# in this baseline". It does not. Where the check tests the file's CONTENT the
# rule FAILS, the remedy IS reached, the never-overwrite guard IS consulted,
# and `--force` is the only thing that lifts it.
#
# Measured on the case the review named: a CloudFormation repository whose only
# fault is a `.cfnlintrc` with no `regions:`. Four readings, because the claim
# has four parts — the rule fails, a plain pass leaves the file alone, the
# report does not advertise a remedy it will not run, and `--force` clears it.
force_repo="$WORK/force-cfnlintrc"
mkdir -p "$force_repo/cloudformation"
git -C "$force_repo" init -q
printf 'AWSTemplateFormatVersion: "2010-09-09"\nResources: {}\n' \
  >"$force_repo/cloudformation/vpc.yaml"
printf '# our own cfn-lint config\nignore_checks:\n  - W3011\n' >"$force_repo/.cfnlintrc"
force_before="$(sha256sum "$force_repo/.cfnlintrc" | cut -d' ' -f1)"
"$APPLY" --repo "$force_repo" --baseline "$BASELINE" --assets "$ASSETS" --offline \
  >/dev/null 2>&1 || true
force_plain="$(sha256sum "$force_repo/.cfnlintrc" | cut -d' ' -f1)"
cache_reset
force_status="$(status_of "$force_repo" cfn.lintrc)"
force_available="$(cached_audit "$force_repo" |
  jq -r '.results[] | select(.id == "cfn.lintrc") | .remedy_available')"
"$APPLY" --repo "$force_repo" --baseline "$BASELINE" --assets "$ASSETS" --offline \
  --force >/dev/null 2>&1 || true
cache_reset
force_reading="$force_status $([ "$force_before" = "$force_plain" ] && echo same || echo differs) $force_available $(status_of "$force_repo" cfn.lintrc)"
claim references/quality.md '**For those rules `--force` is not a refresh, it is' \
  "fail same false pass" "$force_reading"
claim README.md 'and there `--force` is the only fix.**' \
  "fail same false pass" "$force_reading"

# "Ten rules … six of them `required`" — derived from every manifest, because a
# count in prose over a set nobody enumerates is the same defect as a stale
# rule count, and this one spans five files. The set is: a `copy_asset` remedy
# paired with a check that is not `file_exists`.
content_copy_asset() { # <jq filter over one rule> → how many rules in the whole tree
  local extra="$1" f total=0
  for f in "${MANIFESTS[@]}"; do
    total=$((total + $(yq -o=json '.rules' "$f" |
      jq "[.[] | select(.remedy.type == \"copy_asset\" and .check.type != \"file_exists\" and ($extra))] | length")))
  done
  printf '%s' "$total"
}
claim references/quality.md 'this baseline pair a `copy_asset` remedy with a check that tests the file' \
  "ten six" \
  "$(numeral "$(content_copy_asset true)") $(numeral "$(content_copy_asset '.severity == "required"')")"
claim README.md 'Ten rules pair a' \
  "ten six" \
  "$(numeral "$(content_copy_asset true)") $(numeral "$(content_copy_asset '.severity == "required"')")"
# ...and the six required ones are named in both documents, so a promotion or
# demotion cannot quietly falsify either list.
for id in quality.ci-workflow bash.semgrep-config bash.ci-job cfn.lintrc \
  cfn.ci-job ts.eslint-config; do
  assert_eq "[references/quality.md] $id is one of the six, and is still required" \
    "required" "$(severity_of "$id")"
  assert_contains "[references/quality.md] ...and is still named there" \
    "$(<"$ROOT/references/quality.md")" "\`$id\`"
done

# The JSON CONTRACT's own sentence about the field that carries all of this.
# Two repositories differing in one file, so the same rule out of the same
# manifest answers differently — which is what "reachability, not the
# manifest's remedy.type" means, and what a `remedy_available` hard-coded
# either way could not produce. Neither is scaffolded: the rule fails on both,
# so `status` is held constant too and only the field under test moves.
cfn_absent="$WORK/reach-cfn-absent"
cfn_present="$WORK/reach-cfn-present"
for d in "$cfn_absent" "$cfn_present"; do
  mkdir -p "$d/cloudformation"
  git -C "$d" init -q
  printf 'AWSTemplateFormatVersion: "2010-09-09"\nResources: {}\n' \
    >"$d/cloudformation/vpc.yaml"
done
printf '# our own cfn-lint config\nignore_checks:\n  - W3011\n' >"$cfn_present/.cfnlintrc"
reach_of() { # <dir> → "<status> <remedy.type> <remedy_available>" for cfn.lintrc
  cached_audit "$1" |
    jq -r '.results[] | select(.id == "cfn.lintrc") | "\(.status) \(.remedy.type) \(.remedy_available)"'
}
claim baseline/SCHEMA.md 'so is a `copy_asset` whose `dest` already exists, because it never overwrites' \
  "fail copy_asset true|fail copy_asset false" \
  "$(reach_of "$cfn_absent")|$(reach_of "$cfn_present")"
# ...and CCG_FORCE puts it back, which the same sentence goes on to say. Read
# through $AUDIT directly rather than the cache: the key is (repo, args) and
# does not include the environment, so a cached read here would be a hit on the
# entry the line above just made.
claim baseline/SCHEMA.md 'that last case is `true` again, since `--force` is what lifts the guard' \
  "true" \
  "$(CCG_FORCE=1 "$AUDIT" --repo "$cfn_present" --baseline "$BASELINE" --offline \
    --format json 2>/dev/null | jq -r '.results[] | select(.id == "cfn.lintrc") | .remedy_available' || true)"

echo "Testing documented claims — the monorepo root-only limitation"

# Manifest-wide rather than a property of one stack: detection walks the tree
# and every check reads the root, so a compliant project one directory down is
# detected and then reported red. TWO stacks reached from two different
# subtrees, or the claim is python's alone.
mono="$WORK/mstack-monorepo"
mkdir -p "$mono/services/api" "$mono/services/ops" "$mono/services/web"
cp "$ASSETS/python/pyproject.toml" "$mono/services/api/pyproject.toml"
printf 'def main() -> None:\n    pass\n' >"$mono/services/api/main.py"
printf '#!/usr/bin/env bash\necho hi\n' >"$mono/services/ops/deploy.sh"
printf '{"name": "web"}\n' >"$mono/services/web/package.json"
printf '{"compilerOptions": {"strict": true}}\n' >"$mono/services/web/tsconfig.json"
claim baseline/SCHEMA.md '**Detection walks the tree; every check reads the root.**' \
  "bash,python fail fail" \
  "$(cached_audit "$mono" | jq -r '.stacks | join(",")') $(status_of "$mono" py.pyproject) $(status_of "$mono" bash.lint-script)"
assert_eq "[README.md] ...and the README says the same thing" "yes" \
  "$(grep -qF '**Detection walks the tree; every check reads the root.**' "$ROOT/README.md" && echo yes || echo no)"
# THE OTHER DIRECTION, which the first version of this claim got wrong by
# assuming: services/web is a complete TypeScript project and is not detected
# at all, because that detector is root-only like the checks. Both halves in
# one expectation — absent from the tree-wide list, present when the subtree
# is audited on its own.
claim baseline/SCHEMA.md 'And `services/web/` is **not detected at all**.' \
  "no typescript" \
  "$(cached_audit "$mono" | jq -r 'if (.stacks | index("typescript")) then "yes" else "no" end') $(cached_audit "$mono/services/web" | jq -r '.stacks | join(",")')"
# THE WORKAROUND, and the half that makes the limitation a limitation rather
# than a broken fixture: the subtree audited on its own passes the very rule
# the root run reports.
claim baseline/SCHEMA.md '**The workaround is `ccg-audit --repo <dir>`**' \
  "pass pass" \
  "$(status_of "$mono/services/api" py.pyproject) $(status_of "$mono/services/web" ts.tsconfig)"

echo "Testing documented claims — SCHEMA.md's four TOML constraints"

# All four measured on whichever yq is on PATH. CI installs the pinned
# v4.44.3 and a developer machine has something newer, so where the two
# versions differ the expectation is DERIVED FROM A PROBE of this yq rather
# than hard-coded — and the probe is itself one of the documented facts.
mstack_toml="$WORK/mstack.toml"
printf '# leading comment\n[project]\nname = "example"\n\ndependencies = [\n  "httpx",\n  "rich",\n]\n\n[tool.ruff]\nline-length = 100\n' \
  >"$mstack_toml"
toml_rc() {
  local rc=0
  yq -r "$1" "$mstack_toml" >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}
# 1. The encoder refuses a non-scalar, so a query must reduce to one. A
# boolean and a length both do; the sequence itself does not, on both
# versions.
claim baseline/SCHEMA.md '**Every `query` on a `.toml` path must therefore reduce to a scalar.**' \
  "0 0 0 1" \
  "$(toml_rc '.project.name') $(toml_rc '.project.dependencies | length') $(toml_rc '((.project.name // "") | tostring) != "changeme"') $(toml_rc '.project.dependencies')"
# 2. yq's `type` is a YAML tag, so the jq idiom is silently false rather than
# an error — which is the worse of the two failure modes. One expression
# string, handed to both engines, so the claim cannot be comparing two
# different questions.
readonly MSTACK_TYPE_TEST='.project | type == "object"'
claim baseline/SCHEMA.md '**So any expression more complicated than one field read belongs in `jq` over' \
  "!!map false true" \
  "$(yq -r '.project | type' "$mstack_toml" 2>/dev/null) $(yq -r "$MSTACK_TYPE_TEST" "$mstack_toml" 2>/dev/null) $(yq -o=json -I=0 '.' "$mstack_toml" | jq -r "$MSTACK_TYPE_TEST")"
# 3. merge_asset into a .toml destination. The two versions disagree, so the
# arm is probed — `yq '.tool.ruff'` (a mapping) is exactly the encoder
# difference — and BOTH ARMS ARE PINNED: a refusal must leave the file
# untouched, and a success must have reflowed it in the two documented ways.
if yq -r '.tool.ruff' "$mstack_toml" >/dev/null 2>&1; then
  toml_arm=lenient
else
  toml_arm=strict
fi
mstack_massets="$WORK/mstack-massets/probe"
mkdir -p "$mstack_massets" "$WORK/mstack-mrepo"
printf '[tool.mypy]\nstrict = true\n' >"$mstack_massets/frag.toml"
cp "$mstack_toml" "$WORK/mstack-mrepo/pyproject.toml"
readonly MSTACK_MERGE_RULE='{"id":"probe.toml-merge","remedy":{"type":"merge_asset","src":"probe/frag.toml","dest":"pyproject.toml","strategy":"deep_merge"}}'
mstack_merge_rc=0
(
  # shellcheck source=bin/lib/remedies.sh
  source "$SCRIPT_DIR/../bin/lib/remedies.sh"
  apply_remedy "$MSTACK_MERGE_RULE" "$WORK/mstack-mrepo" "$WORK/mstack-massets" 0 \
    >/dev/null 2>&1
) || mstack_merge_rc=$?
mstack_merged="$(cat "$WORK/mstack-mrepo/pyproject.toml")"
if [ "$toml_arm" = strict ]; then
  toml_expect="1 unchanged"
else
  toml_expect="0 changed"
fi
claim baseline/SCHEMA.md '**3. `merge_asset` cannot write a `.toml` destination on the pinned yq.**' \
  "$toml_expect" \
  "$mstack_merge_rc $([ "$mstack_merged" = "$(cat "$mstack_toml")" ] && echo unchanged || echo changed)"
# The lossy half, only meaningful on the arm that writes. On the strict arm
# the file is untouched, so the same three readings describe the ORIGINAL —
# which is why the expectation flips with the arm rather than being skipped.
if [ "$toml_arm" = strict ]; then
  reflow_expect="kept kept kept"
else
  reflow_expect="kept dropped collapsed"
fi
# awk rather than a multi-line grep: `grep -E` does not read `\n` in a
# pattern as a newline, so the first version of this probe reported "dropped"
# against a file nothing had touched — a claim measuring a broken measurement.
# Caught by running the suite under the pinned yq, where the expected arm
# flips and the bug had nowhere to hide.
blank_after_name() {
  awk '/^name = "example"$/ {getline; print (NF == 0 ? "kept" : "dropped"); exit}' "$1"
}
claim baseline/SCHEMA.md 'a **blank line** between two keys of one table is dropped;' \
  "$reflow_expect" \
  "$(grep -q '^# leading comment' "$WORK/mstack-mrepo/pyproject.toml" && echo kept || echo lost) $(blank_after_name "$WORK/mstack-mrepo/pyproject.toml") $(grep -qF 'dependencies = ["httpx", "rich"]' "$WORK/mstack-mrepo/pyproject.toml" && echo collapsed || echo kept)"
# ...and the probe itself discriminates, measured on the ORIGINAL file, which
# by construction still has the blank line. Without this the assertion above
# is satisfied on the strict arm by a probe that always says "kept".
assert_eq "[baseline/SCHEMA.md] ...and the blank-line probe reads an untouched file as kept" \
  "kept" "$(blank_after_name "$mstack_toml")"
# 4. file_matches has no honest skip for an unparseable target, and a command
# check does. Both, because the first is only a limitation beside the second.
mstack_broken="$WORK/mstack-broken"
mkdir -p "$mstack_broken"
printf 'def main() -> None:\n    pass\n' >"$mstack_broken/main.py"
printf '[project\n' >"$mstack_broken/pyproject.toml"
claim baseline/SCHEMA.md '**4. A `file_matches` against an unparseable TOML file cannot skip honestly.**' \
  "fail yes fail yes" \
  "$(status_of "$mstack_broken" py.requires-python) $([[ "$(detail_of "$mstack_broken" py.requires-python)" == *"<query error>"* ]] && echo yes || echo no) $(status_of "$mstack_broken" py.ruff-config) $([[ "$(detail_of "$mstack_broken" py.ruff-config)" == *"cannot be read as TOML"* ]] && echo yes || echo no)"

echo "Testing documented claims — the two placeholder assets task 8 decided"

# ONE: assets/python/pyproject.toml ships a placeholder name, and now a rule
# says so. All three placeholder rules agree on severity and on having no
# unattended remedy, which is the coherence argument rather than a preference.
claim references/python.md '**`py.name-not-placeholder` is `recommended`, and it is the third placeholder' \
  "recommended recommended recommended manual manual" \
  "$(severity_of docs.readme-not-placeholder) $(severity_of agent.claude-md-not-placeholder) $(severity_of py.name-not-placeholder) $(id=py.name-not-placeholder yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$BASELINE/stacks/python.yaml") $(id=docs.license yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$BASELINE/core.yaml")"
# ...and the asset it polices really does still carry the placeholder, or the
# rule is guarding a value nothing ships.
assert_eq "[references/python.md] ...and the scaffolded asset still declares it" "changeme" \
  "$(yq -r '.project.name' "$ASSETS/python/pyproject.toml")"

# TWO: the TypeScript release workflow. No asset, no rule, and the design spec
# says so rather than the reference page promising a later resolution.
claim references/typescript.md '**The design spec now records this as a deliberate deviation**' \
  "no  " \
  "$(find "$ASSETS/typescript" -name 'release*' | grep -q . && echo yes || echo no) $(yq -r '[.rules[] | select((.remedy.dest // "") | test("release")) | .id] | join(" ")' "$BASELINE/stacks/typescript.yaml") $(yq -r '[.rules[] | select((.check.path // "") | test("release")) | .id] | join(" ")' "$BASELINE/stacks/typescript.yaml")"
claim docs/superpowers/specs/2026-07-31-ccg-plugin-design.md '| TypeScript `release.yml` with npm provenance | **no asset and no rule** |' \
  "node-ci.yml python-ci.yml" \
  "$(yq -r '.rules[] | select(.id == "ts.ci-runs-tests") | .remedy.dest' "$BASELINE/stacks/typescript.yaml" | sed 's|.*/||') $(yq -r '.rules[] | select(.id == "py.ci-runs-tests") | .remedy.dest' "$BASELINE/stacks/python.yaml" | sed 's|.*/||')"

echo "Testing documented claims — the registry itself"

# Everything above prevents a KNOWN claim from going stale. Nothing above
# notices a claim that was never registered, and that is the larger hole: the
# defect this file exists to catch is prose written from memory, which is
# exactly the prose nobody thought to register.
#
# Neither assertion below is airtight, and neither is meant to be. The bar is
# that an omission become noticeable at the moment it is made, which nothing
# currently does.
#
# Both read this file's own source. Every `claim` call names its document as
# the first word after `claim` at the start of a line, so the registry can be
# recovered with a grep — no second list to keep in step with the first.
# `[[:space:]]*`, not `^claim`: two claims are guarded by a `command -v`
# check, shfmt indents anything inside an `if`, and an indented claim was
# therefore invisible to this registry — unregistered and uncounted, which is
# precisely the hole this section exists to close.
readonly CLAIM_RE='^[[:space:]]*claim +[A-Za-z0-9_./-]+'
claimed_docs() {
  grep -oE "$CLAIM_RE" "$SELF" | awk '{print $2}' | sort -u
}

# (1) Coverage by file, derived from the filesystem rather than listed. Every
# reference page, the schema, the README, and the manifest are documents that
# can carry a measured claim; a document with none registered is either
# claim-free or unguarded, and only the author can tell which. This is the
# case that arises next: the per-stack tasks each add a references/*.md, and
# adding one with no `claim` call goes red here on the commit that adds it,
# rather than silently joining the guarded set with zero coverage.
uncovered_docs() {
  local doc
  for doc in README.md baseline/SCHEMA.md baseline/core.yaml "$ROOT"/references/*.md; do
    doc="${doc#"$ROOT"/}"
    grep -qxF "$doc" <<<"$(claimed_docs)" || printf '%s\n' "$doc"
  done
}
assert_eq "every guardable document has at least one registered claim" "" \
  "$(uncovered_docs | tr '\n' ' ' | sed 's/ $//')"

# (2) The count. A new documented claim inside an already-covered file is the
# case (1) misses, and there is no cheap way to detect it from the prose —
# these documents have no marker convention, and their "measured"/"verified"
# vocabulary tracks registration far too loosely to assert on. What a pinned
# count does buy is that changing the guarded surface at all is a deliberate
# edit with a number attached, which a reviewer sees. Bump it when you add a
# claim; if you are bumping it downward, say in the commit message why the
# claim stopped being measurable.
readonly REGISTERED_CLAIMS=195
assert_eq "this file registers $REGISTERED_CLAIMS documented claims (bump this when you add one)" \
  "$REGISTERED_CLAIMS" "$(grep -cE "$CLAIM_RE" "$SELF")"

finish_tests
