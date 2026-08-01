#!/usr/bin/env bash
# Fixture-based assertions for the stack-independent rules in
# baseline/core.yaml. Always --offline: every gh_api rule reports skip, and
# the suite must never need network or GitHub credentials.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly ASSETS="$SCRIPT_DIR/../assets"
readonly DATA="$SCRIPT_DIR/testdata/baseline"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

# Fixtures sit inside this repo and have no .git of their own, so git would
# resolve their remote to this repo's origin. Same guard tests/audit.test.sh uses.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

# agent.settings-local-ignored shells out to `git check-ignore`, which
# consults the user's global excludes file (~/.config/git/ignore, or
# $XDG_CONFIG_HOME/git/ignore) by default — no gitconfig setting has to
# opt into this, so `-c core.excludesFile=` cannot disable it either. A
# machine that already globally ignores .claude/settings.local.json (a
# reasonable thing for a Claude Code user to have) would make the
# "not gitignored" fixture below pass instead of fail, for a reason that
# has nothing to do with this repo's own .gitignore. Point HOME and
# XDG_CONFIG_HOME at an empty scratch directory so every git invocation in
# this file sees only the fixture's own config, never the host's.
export HOME="$WORK/home"
export XDG_CONFIG_HOME="$HOME/.config"
mkdir -p "$XDG_CONFIG_HOME"

# Prints the status of one rule id in a --offline audit of a repo.
status_of() {
  "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json |
    jq -r --arg id "$2" '.results[] | select(.id == $id) | .status'
}

echo "Testing core baseline — docs"

# The docs.* rules whose check is a plain file_exists with a copy_asset
# remedy. Tasks 3 and 4 extend this same loop shape, so it is hoisted to one
# array rather than repeated per-loop.
readonly FILE_RULE_IDS=(
  docs.readme docs.security-policy docs.contributing
  docs.pr-template docs.issue-template
  quality.gitignore quality.editorconfig quality.pre-commit-config
  quality.dependabot
  agent.claude-md agent.settings-committed
)

for id in "${FILE_RULE_IDS[@]}"; do
  assert_eq "$id fails on a bare repo" "fail" "$(status_of "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(status_of "$DATA/compliant" "$id")"
done

# Neither placeholder-detection rule has anything to check on a bare repo —
# there is no README.md or SECURITY.md yet for their command check to
# inspect — so applies_when.path_exists must skip them rather than report a
# vacuous pass (grep failing on a missing file is not the same claim as "not
# a placeholder").
assert_eq "docs.readme-not-placeholder skips on a bare repo" "skip" \
  "$(status_of "$DATA/bare" docs.readme-not-placeholder)"
assert_eq "docs.security-policy-configured skips on a bare repo" "skip" \
  "$(status_of "$DATA/bare" docs.security-policy-configured)"

# ccg-apply must take a bare repo to green on every file-based docs rule.
cp -r "$DATA/bare" "$WORK/applied"
"$APPLY" --repo "$WORK/applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
for id in "${FILE_RULE_IDS[@]}"; do
  assert_eq "$id passes after ccg-apply" "pass" "$(status_of "$WORK/applied" "$id")"
done

# The scaffolded README and SECURITY.md are deliberately placeholders, so
# both placeholder-detection rules must fail immediately after apply. This
# is the rule telling the user to finish the job, and it is the assertion
# proving each template and its rule's grep string are still in sync.
assert_eq "the scaffolded README is flagged as a placeholder" "fail" \
  "$(status_of "$WORK/applied" docs.readme-not-placeholder)"
assert_eq "the scaffolded SECURITY.md is flagged as unconfigured" "fail" \
  "$(status_of "$WORK/applied" docs.security-policy-configured)"
assert_eq "a real README is not flagged" "pass" \
  "$(status_of "$DATA/compliant" docs.readme-not-placeholder)"
assert_eq "a real SECURITY.md is not flagged" "pass" \
  "$(status_of "$DATA/compliant" docs.security-policy-configured)"

echo "Testing core baseline — quality"

# quality.ci-workflow notices the absence of any workflow at all, so unlike
# the file-based rules above it has no copy_asset remedy and is asserted on
# its own rather than folded into FILE_RULE_IDS's apply loop.
assert_eq "quality.ci-workflow fails on a bare repo" "fail" \
  "$(status_of "$DATA/bare" quality.ci-workflow)"
assert_eq "quality.ci-workflow passes on the compliant fixture" "pass" \
  "$(status_of "$DATA/compliant" quality.ci-workflow)"

# The three negative CI rules are gated on applies_when.path_exists, so a
# repo with no .github/workflows at all must skip them rather than report a
# vacuous pass.
for id in quality.ci-permissions quality.actions-sha-pinned quality.no-static-aws-keys; do
  assert_eq "$id skips when there are no workflows" "skip" \
    "$(status_of "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(status_of "$DATA/compliant" "$id")"
  assert_eq "$id fails on the bad-ci fixture" "fail" \
    "$(status_of "$DATA/bad-ci" "$id")"
done

# A repo with no CI collects exactly one finding about it, not four. An
# explicit id list, not a prefix/equality guess: an earlier version of this
# filter (startswith("quality.ci") or . == "quality.actions-sha-pinned")
# quietly never matched quality.no-static-aws-keys at all, so it happened
# to give the right count only because that rule is never the one that
# fails on a bare repo — it would have kept passing even if the filter
# were wrong in a way that mattered.
readonly CI_FINDING_IDS='["quality.ci-workflow","quality.ci-permissions","quality.actions-sha-pinned","quality.no-static-aws-keys"]'
assert_eq "a CI-less repo reports one workflow finding" "1" \
  "$("$AUDIT" --repo "$DATA/bare" --baseline "$BASELINE" --offline --format json |
    jq --argjson ids "$CI_FINDING_IDS" \
      '[.results[] | select(.category == "quality" and .status == "fail" and (.id as $i | $ids | index($i)))] | length')"

# quality.actions-sha-pinned has been wrong in both directions (see the
# comment above the rule in baseline/core.yaml), so its regex is pinned
# down here with one fixture per shape rather than folded into the
# three-rule loop above, which only proves "at least one bad ref in the
# file was caught" — not that each individual syntax form still is.
#
# Good forms that must NOT be flagged: a digit-leading SHA, a
# letter-leading SHA, and both quote styles, all in one fixture — if a
# future edit re-narrows the regex, any one of these being wrongly flagged
# fails the file as a whole.
assert_eq "actions-sha-pinned passes a digit-leading, letter-leading, and quoted SHA" "pass" \
  "$(status_of "$DATA/sha-edge-cases" quality.actions-sha-pinned)"

# Bad forms that must be flagged, each in its own fixture so a regression
# that stops catching exactly one of them cannot hide behind the others.
for id_dir in tag-quoted-double tag-quoted-single tag-prerelease tag-suffix; do
  assert_eq "actions-sha-pinned fails a $id_dir uses: ref" "fail" \
    "$(status_of "$DATA/$id_dir" quality.actions-sha-pinned)"
done

# All four workflow-content rules restrict their search to *.yml/*.yaml
# files directly under .github/workflows/, so a README or a colocated
# helper script cannot be misread as a workflow. Two shapes worth pinning
# down: a workflows/ directory holding only documentation (must still fail
# quality.ci-workflow — there is no real workflow — while the three content
# rules pass vacuously, since there is nothing of theirs to inspect), and a
# real, compliant workflow sitting alongside a README and a nested script
# that would have tripped the old bare `grep -r` (must pass all four).
assert_eq "ci-workflow fails when the directory holds only a README" "fail" \
  "$(status_of "$DATA/workflows-readme-only" quality.ci-workflow)"
for id in quality.ci-permissions quality.actions-sha-pinned quality.no-static-aws-keys; do
  assert_eq "$id passes vacuously when the directory holds only a README" "pass" \
    "$(status_of "$DATA/workflows-readme-only" "$id")"
done

for id in quality.ci-workflow quality.ci-permissions quality.actions-sha-pinned quality.no-static-aws-keys; do
  assert_eq "$id ignores a colocated README and helper script" "pass" \
    "$(status_of "$DATA/workflows-with-extras" "$id")"
done

echo "Testing core baseline — agent"

# agent.settings-local-ignored asserts via `git check-ignore`, which requires
# a real .git to resolve ignore rules against. Outside a git repository it
# exits 128 ("fatal: not a git repository"), not the ordinary 1 — a
# command-check failure for the wrong reason, with a detail that talks about
# git discovery instead of the actual finding. applies_when.path_exists: .git
# turns that into an honest "skip: preconditions not met" instead of a
# misleading fail, which is why $DATA/bare (not a git repo, like every other
# fixture in this suite) is asserted here as a skip rather than folded into
# the fail/pass/apply loop above.
assert_eq "settings-local-ignored skips on a non-git repo" "skip" \
  "$(status_of "$DATA/bare" agent.settings-local-ignored)"

# git check-ignore needs a real repo, so this case builds one.
ignored="$WORK/ignored"
mkdir -p "$ignored"
git -C "$ignored" init -q
printf '.claude/settings.local.json\n' >"$ignored/.gitignore"
assert_eq "settings-local-ignored passes when gitignored" "pass" \
  "$(status_of "$ignored" agent.settings-local-ignored)"

notignored="$WORK/notignored"
mkdir -p "$notignored"
git -C "$notignored" init -q
assert_eq "settings-local-ignored fails when not gitignored" "fail" \
  "$(status_of "$notignored" agent.settings-local-ignored)"

finish_tests
