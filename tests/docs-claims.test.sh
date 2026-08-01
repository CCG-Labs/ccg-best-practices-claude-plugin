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
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly DATA="$SCRIPT_DIR/testdata/baseline"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

# Same isolation the rest of the suite uses: fixtures have no .git of their
# own, so git would otherwise resolve their remote to this repo's origin, and
# git check-ignore would otherwise consult this machine's global excludesfile.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

# claim <doc path, repo-relative> <verbatim phrase from it> <expected> <actual>
claim() {
  local doc="$1" phrase="$2" expected="$3" actual="$4"
  assert_contains "[$doc] still says: $phrase" "$(<"$ROOT/$doc")" "$phrase"
  assert_eq "[$doc] measured: $phrase" "$expected" "$actual"
}

status_of() {
  "$AUDIT" --repo "$1" --baseline "${3:-$BASELINE}" --offline --format json |
    jq -r --arg id "$2" '.results[] | select(.id == $id) | .status'
}

detail_of() {
  "$AUDIT" --repo "$1" --baseline "${3:-$BASELINE}" --offline --format json |
    jq -r --arg id "$2" '.results[] | select(.id == $id) | .detail'
}

severity_of() {
  id="$1" yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/core.yaml"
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
bare="$("$AUDIT" --repo "$DATA/bad-ci" --baseline "$BASELINE" --offline --format json |
  jq -r '[.results[] | select(.status == "fail" and .detail == "exit 1, want 0: ") | .id] | join(", ")')" || true
assert_eq "no shipped rule reports a bare 'exit 1, want 0: ' on the bad-ci fixture" "" "$bare"
bare="$("$AUDIT" --repo "$DATA/bare" --baseline "$BASELINE" --offline --format json |
  jq -r '[.results[] | select(.status == "fail" and .detail == "exit 1, want 0: ") | .id] | join(", ")')" || true
assert_eq "no shipped rule reports a bare 'exit 1, want 0: ' on the bare fixture" "" "$bare"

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

echo "Testing documented claims — severities the reference files state"

claim references/github.md '- `gh.branch-protection`. The assertion is right for both mechanisms' \
  "recommended" "$(severity_of gh.branch-protection)"
claim references/github.md '- `gh.linear-history`, `gh.no-force-push`. A merge commit on `main` cannot be' \
  "required" "$(severity_of gh.linear-history)"
assert_eq "[references/github.md] gh.no-force-push is required too" "required" \
  "$(severity_of gh.no-force-push)"
claim references/quality.md '`quality.dependabot` is `recommended` too, and that is a demotion.' \
  "recommended" "$(severity_of quality.dependabot)"
claim references/quality.md '`quality.ci-workflow` is the one rule in this group that is not `required`' \
  "recommended" "$(severity_of quality.ci-workflow)"

echo "Testing documented claims — the counts README.md prints"

# A count in prose is the single easiest claim to leave stale, and README.md
# has already carried a wrong one: it still said 17/18 after two rules were
# demoted. Deriving both numbers from the manifest is one line.
count_by() {
  key="$1" want="$2" yq -r \
    '[.rules[] | select(.[strenv(key)] == strenv(want))] | length' "$BASELINE/core.yaml"
}
claim README.md '15 `required`, 20 `recommended`' \
  "15 20" "$(count_by severity required) $(count_by severity recommended)"
claim README.md 'holds 35 stack-independent rules' \
  "35" "$(yq -r '.rules | length' "$BASELINE/core.yaml")"
declare -A CATEGORY_COUNTS=([docs]=8 [quality]=8 [agent]=3 [github]=16)
for cat in "${!CATEGORY_COUNTS[@]}"; do
  want="${CATEGORY_COUNTS[$cat]}"
  assert_eq "[README.md] the $cat category still has $want rules" \
    "$want" "$(count_by category "$cat")"
done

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

finish_tests
