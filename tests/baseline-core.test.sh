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
# shellcheck source=tests/lib/audit-cache.sh
source "$SCRIPT_DIR/lib/audit-cache.sh"

# Fixtures sit inside this repo and have no .git of their own, so git would
# resolve their remote to this repo's origin. Same guard tests/audit.test.sh uses.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT # nosemgrep: rm-rf-unguarded-variable -- the path is a readonly mktemp -d, set before this line
cache_init "$WORK/audit-cache"

# agent.settings-local-ignored's own check now carries
# `-c core.excludesFile=/dev/null`, so the rule itself no longer trusts a
# global or system excludesfile — that fix travels with the rule into any
# environment, not just this suite. What's left for the suite to isolate is
# everything else `git init`/`git check-ignore` below could pick up from
# this host's config: GIT_CONFIG_GLOBAL points every git invocation in this
# file at an empty global config instead of ~/.gitconfig, and
# GIT_CONFIG_NOSYSTEM disables /etc/gitconfig entirely. Neither touches
# .git/info/exclude — that mechanism is per-repo, not config-based, and is
# a documented limitation of the rule itself (see baseline/core.yaml), not
# something a test environment can isolate away.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1

# Prints the status of one rule id in a --offline audit of a repo. Every
# assertion below that names a rule and a repository goes through
# cached_status, which runs the audit once per repository rather than once per
# assertion — the report does not depend on which rule is being read out of it.
#
# status_uncached exists for the one assertion that varies the ENVIRONMENT
# rather than the arguments. tests/lib/audit-cache.sh keys on (repo, args)
# only, so an audit run under a different GIT_CONFIG_GLOBAL is indistinguishable
# from one that is not, and routing it through the cache would be a false pass
# waiting for a second caller on the same fixture.
status_uncached() {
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
  assert_eq "$id fails on a bare repo" "fail" "$(cached_status "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(cached_status "$DATA/compliant" "$id")"
done

# Neither placeholder-detection rule has anything to check on a bare repo —
# there is no README.md or SECURITY.md yet for their command check to
# inspect — so applies_when.path_exists must skip them rather than report a
# vacuous pass (grep failing on a missing file is not the same claim as "not
# a placeholder").
assert_eq "docs.readme-not-placeholder skips on a bare repo" "skip" \
  "$(cached_status "$DATA/bare" docs.readme-not-placeholder)"
assert_eq "docs.security-policy-configured skips on a bare repo" "skip" \
  "$(cached_status "$DATA/bare" docs.security-policy-configured)"
assert_eq "agent.claude-md-not-placeholder skips on a bare repo" "skip" \
  "$(cached_status "$DATA/bare" agent.claude-md-not-placeholder)"

# ccg-apply must take a bare repo to green on every file-based docs rule.
cp -r "$DATA/bare" "$WORK/applied"
"$APPLY" --repo "$WORK/applied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
cache_reset
for id in "${FILE_RULE_IDS[@]}"; do
  assert_eq "$id passes after ccg-apply" "pass" "$(cached_status "$WORK/applied" "$id")"
done

# The scaffolded README and SECURITY.md are deliberately placeholders, so
# both placeholder-detection rules must fail immediately after apply. This
# is the rule telling the user to finish the job, and it is the assertion
# proving each template and its rule's grep string are still in sync.
assert_eq "the scaffolded README is flagged as a placeholder" "fail" \
  "$(cached_status "$WORK/applied" docs.readme-not-placeholder)"
assert_eq "the scaffolded SECURITY.md is flagged as unconfigured" "fail" \
  "$(cached_status "$WORK/applied" docs.security-policy-configured)"
# The third placeholder-bearing asset. assets/core/CLAUDE.md is nothing but
# headings and TODO comments, and until this rule existed a scaffolded repo
# scored green on agent.claude-md with a file that tells an agent nothing.
assert_eq "the scaffolded CLAUDE.md is flagged as a placeholder" "fail" \
  "$(cached_status "$WORK/applied" agent.claude-md-not-placeholder)"
assert_eq "a real README is not flagged" "pass" \
  "$(cached_status "$DATA/compliant" docs.readme-not-placeholder)"
assert_eq "a real SECURITY.md is not flagged" "pass" \
  "$(cached_status "$DATA/compliant" docs.security-policy-configured)"
assert_eq "a real CLAUDE.md is not flagged" "pass" \
  "$(cached_status "$DATA/compliant" agent.claude-md-not-placeholder)"

# A CLAUDE.md that cannot be read must fail loudly rather than pass through a
# shell type error. `grep -cF` on a mode-000 file exits 2 and prints nothing,
# which leaves the count empty; `[ "" -gt 0 ]` is a bash type error, and its
# non-zero status was then consumed as the `if` condition — so the rule
# reported `pass` on a file it had not read. The mode is left at 000: the
# fixture is never read again, and the EXIT trap's `rm -rf` depends on the
# directory's mode, not the file's.
if [ "$(id -u)" -ne 0 ]; then
  unreadable="$WORK/unreadable-claude-md"
  mkdir -p "$unreadable"
  printf '# CLAUDE.md\n' >"$unreadable/CLAUDE.md"
  chmod 000 "$unreadable/CLAUDE.md"
  assert_eq "agent.claude-md-not-placeholder fails on an unreadable CLAUDE.md" "fail" \
    "$(cached_status "$unreadable" agent.claude-md-not-placeholder)"
  assert_contains "...and says it could not read the file" \
    "$(cached_detail "$unreadable" agent.claude-md-not-placeholder)" "could not be read"
else
  echo "  SKIP: unreadable CLAUDE.md (running as root, where mode 000 is not enforced)"
fi

echo "Testing core baseline — quality"

# THE SPLIT. quality.ci-workflow (`required`) asserts only the decidable
# half — a workflow exists and is triggered by both push and pull_request —
# and quality.ci-runs-precommit (`recommended`) asserts the undecidable half,
# that a live step in such a workflow invokes the hooks. The severity follows
# the decidability; see the note above both rules in baseline/core.yaml.
assert_eq "quality.ci-workflow fails on a bare repo" "fail" \
  "$(cached_status "$DATA/bare" quality.ci-workflow)"
assert_eq "quality.ci-workflow passes on the compliant fixture" "pass" \
  "$(cached_status "$DATA/compliant" quality.ci-workflow)"
assert_eq "quality.ci-workflow passes after ccg-apply" "pass" \
  "$(cached_status "$WORK/applied" quality.ci-workflow)"
assert_eq "quality.ci-workflow is required, because its assertion is decidable" "required" \
  "$(yq -r '.rules[] | select(.id == "quality.ci-workflow") | .severity' "$BASELINE/core.yaml")"
assert_eq "quality.ci-runs-precommit is recommended, because its assertion is not" "recommended" \
  "$(yq -r '.rules[] | select(.id == "quality.ci-runs-precommit") | .severity' "$BASELINE/core.yaml")"

# The required rule asserts the triggers and NOTHING about content: a
# workflow that runs a full test suite and no hook satisfies it, and one
# wired to push only does not. Those two assertions are the whole rule.
assert_eq "quality.ci-workflow passes a workflow that runs tests but not pre-commit" "pass" \
  "$(cached_status "$DATA/ci-tests-only" quality.ci-workflow)"
assert_eq "quality.ci-workflow fails a workflow that omits pull_request" "fail" \
  "$(cached_status "$DATA/ci-precommit-push-only" quality.ci-workflow)"

# The required rule has residuals of its own, and they are not the matcher's.
# Its parse is exact; what it cannot do is know anything about the world the
# triggers describe. Both directions are measured here rather than left to
# the section in references/quality.md that describes them.
CI_TRIGGER_CMD="$(yq -r '.rules[] | select(.id == "quality.ci-workflow") | .check.cmd' \
  "$BASELINE/core.yaml")"
readonly CI_TRIGGER_CMD

# ci_workflow_on_triggers <whole `on:` declaration>: the required rule's
# verdict on a workflow carrying exactly that trigger block and a real step.
ci_workflow_on_triggers() {
  local dir
  dir="$(mktemp -d "$WORK/triggers.XXXXXX")"
  mkdir -p "$dir/.github/workflows"
  {
    printf 'name: CI\n%s\n' "$1"
    printf 'permissions:\n  contents: read\njobs:\n  hooks:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n      - run: pre-commit run --all-files\n'
  } >"$dir/.github/workflows/ci.yml"
  if (cd "$dir" && bash -c "$CI_TRIGGER_CMD" >/dev/null 2>&1); then
    echo pass
  else
    echo fail
  fi
}

# The two shapes the `on:` parse accepts, and the one it rejects. The
# sequence form had no case at all until now — every fixture uses the mapping
# form, so the `elif $ty == "array"` branch was unexercised.
assert_eq "quality.ci-workflow accepts the sequence trigger form" "pass" \
  "$(ci_workflow_on_triggers 'on: [push, pull_request]')"
assert_eq "quality.ci-workflow rejects a bare string trigger" "fail" \
  "$(ci_workflow_on_triggers 'on: push')"

# PASSES ANYWAY: a trigger that can never fire. Both events present, both
# filtered to a branch that does not exist — a `required` green over CI that
# will never run. No more decidable here than the `paths:` filter is for the
# companion rule.
assert_eq "quality.ci-workflow passes triggers filtered to a nonexistent branch (known gap)" \
  "pass" \
  "$(ci_workflow_on_triggers 'on:
  push:
    branches: [no-such-branch]
  pull_request:
    branches: [no-such-branch]')"

# FAILS ANYWAY: a pull-request-shaped event that is not spelt
# `pull_request`. pull_request_target failing is defensible — it runs with
# the base repository's secrets and is not a safe substitute — but
# merge_group is a real gap for a repository using a merge queue.
assert_eq "quality.ci-workflow fails push + pull_request_target (known false negative)" \
  "fail" \
  "$(ci_workflow_on_triggers 'on:
  push:
  pull_request_target:')"
assert_eq "quality.ci-workflow fails push + merge_group (known false negative)" \
  "fail" \
  "$(ci_workflow_on_triggers 'on:
  push:
  merge_group:')"

# ...and the recommended rule is the one that reads the content. The same two
# fixtures, opposite answers, which is what makes the split visible rather
# than merely declared.
assert_eq "quality.ci-runs-precommit fails a workflow that runs tests but not pre-commit" "fail" \
  "$(cached_status "$DATA/ci-tests-only" quality.ci-runs-precommit)"
assert_eq "quality.ci-runs-precommit passes vacuously when no workflow has both triggers" "pass" \
  "$(cached_status "$DATA/ci-precommit-push-only" quality.ci-runs-precommit)"
assert_eq "quality.ci-runs-precommit skips when there are no workflows at all" "skip" \
  "$(cached_status "$DATA/bare" quality.ci-runs-precommit)"
assert_eq "quality.ci-runs-precommit passes on the compliant fixture" "pass" \
  "$(cached_status "$DATA/compliant" quality.ci-runs-precommit)"
assert_eq "quality.ci-runs-precommit passes after ccg-apply" "pass" \
  "$(cached_status "$WORK/applied" quality.ci-runs-precommit)"
assert_contains "quality.ci-runs-precommit names the file it looked at" \
  "$(cached_detail "$DATA/ci-tests-only" quality.ci-runs-precommit)" \
  ".github/workflows/ci.yml"

# MENTIONING pre-commit is not RUNNING it. The first version of this check
# greped the whole file, so every fixture below scored a green while running
# no hook at all. The check extracts step `run:` and `uses:` values with jq
# and requires the words in command position, which is what separates the
# four cases below from a real invocation.
#
# ci-precommit-if-false is the sharp one: baseline/core.yaml states that a
# commented-out step must not satisfy the rule because GitHub never runs it.
# `if: false` is that same object in different syntax, and both the job-level
# and step-level forms are in the fixture.
for id_dir in ci-precommit-in-name ci-precommit-in-echo ci-precommit-in-env \
  ci-precommit-if-false; do
  assert_eq "quality.ci-runs-precommit fails a $id_dir workflow" "fail" \
    "$(cached_status "$DATA/$id_dir" quality.ci-runs-precommit)"
  assert_eq "...and quality.ci-workflow passes $id_dir, because the triggers are there" "pass" \
    "$(cached_status "$DATA/$id_dir" quality.ci-workflow)"
done

# The residuals, asserted rather than left to be discovered, and split by
# DIRECTION because that is what matters to whoever reads the finding. Every
# one of them now sits on a `recommended` rule, which is the point of the
# split: none of them can block a merge.
#
# These two pass while the hooks may not run — a green weaker than it looks.
# Neither is statically decidable.
assert_eq "quality.ci-runs-precommit passes a path-filtered workflow (known gap)" "pass" \
  "$(cached_status "$DATA/ci-precommit-paths-filtered" quality.ci-runs-precommit)"
assert_eq "quality.ci-runs-precommit passes a job gated on an if: expression (known gap)" "pass" \
  "$(cached_status "$DATA/ci-precommit-if-expression" quality.ci-runs-precommit)"

# This one FAILS on a repository that really does run the hooks. The callee
# of a reusable workflow may live in another repository entirely, so no
# static scan can follow it. Pinned rather than merely documented, so the day
# someone makes it work the documentation goes red with it.
assert_eq "quality.ci-runs-precommit fails a reusable-workflow caller (known false negative)" "fail" \
  "$(cached_status "$DATA/ci-precommit-reusable-caller" quality.ci-runs-precommit)"
assert_eq "...and quality.ci-workflow still passes it, so the required gate stays green" "pass" \
  "$(cached_status "$DATA/ci-precommit-reusable-caller" quality.ci-workflow)"

# The module spelling. `pip install pre-commit` does not always put the
# console script on PATH, so `python -m pre_commit run` is a real invocation
# of the same hooks. Note the module is pre_commit with an underscore and the
# command is pre-commit with a hyphen, so one regex does not cover both.
assert_eq "quality.ci-runs-precommit passes the python -m pre_commit spelling" "pass" \
  "$(cached_status "$DATA/ci-precommit-module-form" quality.ci-runs-precommit)"

# ...and that each of those two fixtures still contains the shape it is named
# for, the same guard the ./local and docker:// fixture carries. Without it,
# editing the module-form fixture to use the console script leaves its
# assertion green while proving nothing.
assert_contains "the module-form fixture still carries the underscore spelling" \
  "$(<"$DATA/ci-precommit-module-form/.github/workflows/ci.yml")" \
  "python3 -m pre_commit run"
assert_contains "the reusable-caller fixture still delegates instead of running a step" \
  "$(<"$DATA/ci-precommit-reusable-caller/.github/workflows/ci.yml")" \
  "uses: ./.github/workflows/hooks.yml"

# The full spelling matrix, run against the rule's OWN cmd out of the
# manifest rather than through a full audit: one audit per spelling would add
# a second and a half each to the suite's long pole, and there is no
# placeholder on this rule for the audit to contribute. Same technique
# tests/docs-claims.test.sh uses to exercise the branch rules.
#
# Every accepted spelling gets its own case, deliberately NOT folded into one
# fixture the way the sha-edge-cases good refs are: this rule passes when ANY
# step matches, so a single workflow holding all of them would stay green
# with only one still recognised.
PRECOMMIT_CMD="$(yq -r '.rules[] | select(.id == "quality.ci-runs-precommit") | .check.cmd' \
  "$BASELINE/core.yaml")"
readonly PRECOMMIT_CMD

# precommit_on_step <shell command>: the rule's verdict on a minimal
# workflow, both triggers present, whose single step runs that command.
precommit_on_step() {
  local dir
  dir="$(mktemp -d "$WORK/spelling.XXXXXX")"
  mkdir -p "$dir/.github/workflows"
  {
    printf 'name: CI\non:\n  push:\n  pull_request:\n'
    printf 'permissions:\n  contents: read\njobs:\n  hooks:\n'
    printf '    runs-on: ubuntu-latest\n    steps:\n      - run: %s\n' "$1"
  } >"$dir/.github/workflows/ci.yml"
  if (cd "$dir" && bash -c "$PRECOMMIT_CMD" >/dev/null 2>&1); then
    echo pass
  else
    echo fail
  fi
}

# Accepted: the console script, the module form, and the runner wrappers
# whose next non-option argument is the command.
while IFS= read -r spelling; do
  # Blank lines pad the groups; a leading # is a nosemgrep marker for the
  # heredoc line below it, which is data rather than a spelling.
  case "$spelling" in "" | "#"*) continue ;; esac
  assert_eq "quality.ci-runs-precommit accepts: $spelling" "pass" \
    "$(precommit_on_step "$spelling")"
done <<'SPELLINGS'
pre-commit run --all-files
pre-commit run
set -e && pre-commit run --all-files
python -m pre_commit run --all-files
python3 -m pre_commit run --all-files
py -m pre_commit run --all-files
uv run pre-commit run --all-files
uvx pre-commit run --all-files
poetry run pre-commit run --all-files
pipenv run pre-commit run --all-files
pipx run pre-commit run --all-files
pdm run pre-commit run --all-files
hatch run pre-commit run --all-files
rye run pre-commit run --all-files
uv run --frozen pre-commit run --all-files
uv run --no-sync pre-commit run --all-files
uv tool run pre-commit run --all-files
pipx run --spec pre-commit pre-commit run --all-files
uvx --from pre-commit pre-commit run --all-files
pipx run --spec pre-commit==3.7.1 pre-commit run --all-files
uvx --from pre-commit@3.7.1 pre-commit run --all-files
# nosemgrep: constant-should-be-readonly -- heredoc data: a pre-commit invocation spelling, not an assignment
SKIP=no-commit-to-branch pre-commit run --all-files
# nosemgrep: constant-should-be-readonly -- heredoc data: a pre-commit invocation spelling, not an assignment
SKIP=a,b PRE_COMMIT_COLOR=never pre-commit run --all-files
# nosemgrep: constant-should-be-readonly -- heredoc data: a pre-commit invocation spelling, not an assignment
SKIP=no-commit-to-branch uv run pre-commit run --all-files
env SKIP=no-commit-to-branch pre-commit run --all-files
env SKIP=x python3 -m pre_commit run --all-files
SPELLINGS

# Rejected, each for a stated reason, and two groups matter.
#
# The target runners (make, npm, tox, nox, just) name a TARGET, and a
# target's name says nothing about what it runs, so accepting them would be
# the `name: pre-commit run` false green again.
# `uv run --frozen my-script pre-commit run` is the control for the value
# slot itself: widen it to accept any hyphenated word and this flips to pass
# with nothing else in the suite noticing.
#
# The last four are KNOWN FALSE NEGATIVES rather than defects to fix — a
# runner option whose value is not a pre-commit spec. They are asserted as
# rejections so the documented limitation is pinned, and they are tolerable
# only because this rule is `recommended`: as `required` each one was a
# blocked merge on a repository doing exactly the right thing.
while IFS= read -r spelling; do
  # Blank lines pad the groups; a leading # is a nosemgrep marker for the
  # heredoc line below it, which is data rather than a spelling.
  case "$spelling" in "" | "#"*) continue ;; esac
  assert_eq "quality.ci-runs-precommit rejects: $spelling" "fail" \
    "$(precommit_on_step "$spelling")"
done <<'SPELLINGS'
echo "we should add pre-commit run someday"
make lint
npm run pre-commit
tox -e lint
nox -s pre-commit
just pre-commit run
pre-commit install
python -m pre-commit run
pre-commit runner --all-files
uv run --frozen make lint
pipx run --spec pre-commit make lint
poetry run --no-root make lint
poetry run echo pre-commit run
# nosemgrep: constant-should-be-readonly -- heredoc data: a pre-commit invocation spelling, not an assignment
FOO=bar make lint
# nosemgrep: constant-should-be-readonly -- heredoc data: a pre-commit invocation spelling, not an assignment
FOO=bar poetry run make lint
# nosemgrep: constant-should-be-readonly -- heredoc data: a pre-commit invocation spelling, not an assignment
FOO=bar echo pre-commit run
uv run --frozen echo pre-commit run
poetry run --no-root echo pre-commit run
poetry run --no-root just pre-commit run
uv run --frozen make pre-commit run
uv run --frozen make lint pre-commit run
pipx run --spec pre-commit pre-commit pre-commit run
npm run pre-commit run
tox run pre-commit run
.venv/bin/pre-commit run --all-files
bash -c "pre-commit run --all-files"
git ls-files | xargs pre-commit run --files
if true; then pre-commit run --all-files; fi
# nosemgrep: constant-should-be-readonly -- heredoc data: a pre-commit invocation spelling, not an assignment
SKIP="a b" pre-commit run --all-files
uv run --frozen my-script pre-commit run
uv run --python 3.12 pre-commit run --all-files
uvx --from pre-commit --python 3.12 pre-commit run --all-files
poetry run --directory subdir pre-commit run --all-files
pipx run --spec 'pre-commit[toml]' pre-commit run --all-files
SPELLINGS

# Accepted, and the reason the documentation has to say so: this rule asserts
# INVOCATION, not GATING. All three of these run the hooks and none of them
# can fail the job, so a green here does not mean a hook failure blocks the
# pull request.
while IFS= read -r spelling; do
  # Blank lines pad the groups; a leading # is a nosemgrep marker for the
  # heredoc line below it, which is data rather than a spelling.
  case "$spelling" in "" | "#"*) continue ;; esac
  assert_eq "quality.ci-runs-precommit passes ungated invocation: $spelling" "pass" \
    "$(precommit_on_step "$spelling")"
done <<'SPELLINGS'
pre-commit run --all-files || true
echo $(pre-commit run)
SPELLINGS

# The deliberate risk in restoring `required`: the remedy scaffolds a
# workflow, and that immediately activates three other `required` rules
# against an asset this suite cannot execute. A mistake in it is a red CI in
# every client repo on the day it is scaffolded. The fixture is built by
# copying the shipped asset rather than by hand, so it cannot drift from what
# ccg-apply actually writes.
asset_wf="$WORK/asset-workflow"
mkdir -p "$asset_wf/.github/workflows"
cp "$ASSETS/core/baseline.yml" "$asset_wf/.github/workflows/baseline.yml"
for id in quality.ci-workflow quality.ci-runs-precommit quality.ci-permissions \
  quality.actions-sha-pinned quality.no-static-aws-keys; do
  assert_eq "$id passes against the shipped assets/core/baseline.yml" "pass" \
    "$(cached_status "$asset_wf" "$id")"
done

# ...and this repository complies with its own required rule by applying that
# remedy, not by exempting itself. Byte-identical, so an edit to the asset
# that would break a client repo breaks this repo's CI in the same push.
assert_eq "this repo ships the shipped asset as its own baseline workflow" "" \
  "$(diff "$ASSETS/core/baseline.yml" "$SCRIPT_DIR/../.github/workflows/baseline.yml" || echo differs)"

# The three negative CI rules are gated on applies_when.path_exists, so a
# repo with no .github/workflows at all must skip them rather than report a
# vacuous pass.
for id in quality.ci-permissions quality.actions-sha-pinned quality.no-static-aws-keys; do
  assert_eq "$id skips when there are no workflows" "skip" \
    "$(cached_status "$DATA/bare" "$id")"
  assert_eq "$id passes on the compliant fixture" "pass" \
    "$(cached_status "$DATA/compliant" "$id")"
  assert_eq "$id fails on the bad-ci fixture" "fail" \
    "$(cached_status "$DATA/bad-ci" "$id")"
done

# A repo with no CI collects exactly one finding about it, not four. An
# explicit id list, not a prefix/equality guess: an earlier version of this
# filter (startswith("quality.ci") or . == "quality.actions-sha-pinned")
# quietly never matched quality.no-static-aws-keys at all, so it happened
# to give the right count only because that rule is never the one that
# fails on a bare repo — it would have kept passing even if the filter
# were wrong in a way that mattered.
readonly CI_FINDING_IDS='["quality.ci-workflow","quality.ci-runs-precommit","quality.ci-permissions","quality.actions-sha-pinned","quality.no-static-aws-keys"]'
assert_eq "a CI-less repo reports one workflow finding" "1" \
  "$(cached_audit "$DATA/bare" |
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
  "$(cached_status "$DATA/sha-edge-cases" quality.actions-sha-pinned)"

# Bad forms that must be flagged, each in its own fixture so a regression
# that stops catching exactly one of them cannot hide behind the others.
for id_dir in tag-quoted-double tag-quoted-single tag-prerelease tag-suffix; do
  assert_eq "actions-sha-pinned fails a $id_dir uses: ref" "fail" \
    "$(cached_status "$DATA/$id_dir" quality.actions-sha-pinned)"
done

# A commented-out step is not a dependency GitHub will ever resolve, so it is
# not an unpinned one. Measured before the fix:
# `# - uses: actions/setup-node@v4` in an otherwise fully pinned workflow
# failed this `required` rule, which is a CI gate tripped by the ordinary act
# of temporarily disabling a step.
assert_eq "actions-sha-pinned ignores a commented-out uses: line" "pass" \
  "$(cached_status "$DATA/commented-uses" quality.actions-sha-pinned)"

# The two refs with no `@`. Both pass, and references/quality.md records why
# they are different cases — ./local is intended, docker:// is a named gap.
# tests/docs-claims.test.sh is what keeps that prose honest; this asserts the
# behaviour it describes.
assert_eq "actions-sha-pinned does not flag ./local or docker:// refs" "pass" \
  "$(cached_status "$DATA/local-and-docker-uses" quality.actions-sha-pinned)"

# quality.ci-permissions used to grep for the key rather than read its value,
# which got both of the inputs that matter wrong, in opposite directions.
# Neither shape had a fixture, which is why it shipped.
assert_eq "ci-permissions rejects permissions: write-all" "fail" \
  "$(cached_status "$DATA/permissions-write-all" quality.ci-permissions)"
assert_eq "ci-permissions accepts job-level-only permissions" "pass" \
  "$(cached_status "$DATA/permissions-job-level" quality.ci-permissions)"

# Every failing CI rule must name the offending file and the reason rather
# than only inverting an exit status — the convention baseline/SCHEMA.md
# prescribes, and the one these three broke. A bare `!` yields the detail
# "exit 1, want 0: ", which names neither. These are the rules most likely to
# be the thing blocking someone's build, so the detail is the whole product.
assert_contains "ci-permissions names the offending file" \
  "$(cached_detail "$DATA/bad-ci" quality.ci-permissions)" ".github/workflows/ci.yml"
assert_contains "ci-permissions names the offending job" \
  "$(cached_detail "$DATA/bad-ci" quality.ci-permissions)" "deploy"
assert_contains "actions-sha-pinned names the offending ref" \
  "$(cached_detail "$DATA/bad-ci" quality.actions-sha-pinned)" "actions/checkout@v4"
assert_contains "no-static-aws-keys names the offending file" \
  "$(cached_detail "$DATA/bad-ci" quality.no-static-aws-keys)" ".github/workflows/ci.yml"
assert_contains "ci-workflow says what is missing" \
  "$(cached_detail "$DATA/bare" quality.ci-workflow)" \
  ".github/workflows/"

# All five workflow rules restrict their search to *.yml/*.yaml files
# directly under .github/workflows/, so a README or a colocated helper
# script cannot be misread as a workflow. Two shapes worth pinning down: a
# workflows/ directory holding only documentation (must still fail
# quality.ci-workflow — there is no real workflow — while the four content
# rules pass vacuously, since there is nothing of theirs to inspect), and a
# real, compliant workflow sitting alongside a README and a nested script
# that would have tripped the old bare `grep -r` (must pass all five).
assert_eq "ci-workflow fails when the directory holds only a README" "fail" \
  "$(cached_status "$DATA/workflows-readme-only" quality.ci-workflow)"
for id in quality.ci-runs-precommit quality.ci-permissions quality.actions-sha-pinned \
  quality.no-static-aws-keys; do
  assert_eq "$id passes vacuously when the directory holds only a README" "pass" \
    "$(cached_status "$DATA/workflows-readme-only" "$id")"
done

for id in quality.ci-workflow quality.ci-runs-precommit quality.ci-permissions \
  quality.actions-sha-pinned quality.no-static-aws-keys; do
  assert_eq "$id ignores a colocated README and helper script" "pass" \
    "$(cached_status "$DATA/workflows-with-extras" "$id")"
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
  "$(cached_status "$DATA/bare" agent.settings-local-ignored)"

# git check-ignore needs a real repo, so this case builds one.
ignored="$WORK/ignored"
mkdir -p "$ignored"
git -C "$ignored" init -q
printf '.claude/settings.local.json\n' >"$ignored/.gitignore"
assert_eq "settings-local-ignored passes when gitignored" "pass" \
  "$(cached_status "$ignored" agent.settings-local-ignored)"

notignored="$WORK/notignored"
mkdir -p "$notignored"
git -C "$notignored" init -q
assert_eq "settings-local-ignored fails when not gitignored" "fail" \
  "$(cached_status "$notignored" agent.settings-local-ignored)"

# The rule's subject is whether the REPO protects the file, not whether the
# machine running the audit happens to. Simulate exactly the leak this
# repo's own dev machine has: a global excludesfile that covers the path,
# pointed at from a fake global config passed only to this one
# status_uncached call (the suite-wide GIT_CONFIG_GLOBAL=/dev/null above must not itself be
# the thing proving this — that would test the harness, not the rule's own
# `-c core.excludesFile=/dev/null`). A repo with zero .gitignore must still
# fail: a pass here would mean this required, CI-blocking rule is green for
# every teammate who lacks the auditor's personal global ignore.
noconfig="$WORK/noconfig"
mkdir -p "$noconfig"
git -C "$noconfig" init -q
fake_global_cfg="$WORK/fake-global.gitconfig"
fake_global_ignore="$WORK/fake-global-ignore"
printf '.claude/settings.local.json\n' >"$fake_global_ignore"
git config -f "$fake_global_cfg" core.excludesFile "$fake_global_ignore"
assert_eq "settings-local-ignored fails on an unprotected repo even under a global ignore that covers the path" \
  "fail" \
  "$(GIT_CONFIG_GLOBAL="$fake_global_cfg" GIT_CONFIG_NOSYSTEM=1 status_uncached "$noconfig" agent.settings-local-ignored)"

# ccg-apply must take a git repo all the way to green on the one required
# agent rule, not just skip it the way the bare (non-git) apply fixture
# above does. assets/core/gitignore ships the .claude/settings.local.json
# line (pinned here), so applying quality.gitignore's remedy into a git
# repo with none also satisfies this rule as a side effect.
gitapplied="$WORK/gitapplied"
mkdir -p "$gitapplied"
git -C "$gitapplied" init -q
assert_eq "settings-local-ignored fails before ccg-apply on a fresh git repo" "fail" \
  "$(cached_status "$gitapplied" agent.settings-local-ignored)"
"$APPLY" --repo "$gitapplied" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
# The one place in this file where a fixture is audited, mutated, and audited
# again. Without this reset the second assertion below reads the report taken
# before the apply and passes on a repository state that no longer exists.
cache_reset
assert_eq "settings-local-ignored passes after ccg-apply on a git repo" "pass" \
  "$(cached_status "$gitapplied" agent.settings-local-ignored)"

echo "Testing core baseline — github (structure only; gh_api cannot run offline)"

# There are exactly three honest things to assert about the gh.* rules here.
# Every one of them is a gh_api check against the live GitHub REST API, and
# this suite must never need network or credentials — so nothing below
# exercises a single API path or jq expression. A wrong path or a wrong jq
# surfaces at run time as a "fail" indistinguishable from a real finding
# about the user's repo; the only defences against that are the doc URLs
# recorded per rule in references/github.md and the by-hand non-offline
# smoke test. Do not add assertions here that imply more coverage than this.
#
# Validation coverage does come free: tests/manifest.test.sh asserts the real
# baseline passes validate_rules, so a malformed gh_api rule (unknown key,
# empty path, bad category) fails there.
# The `|| true` that used to guard this assignment now lives inside
# cached_audit, which is where every audit in this file is run: ccg-audit
# exits 1 whenever a required rule fails, which it always does on the bare
# fixture, and an assignment's status IS the substitution's, so under `set -e`
# the unguarded form aborts the whole file silently before a single github
# assertion runs — no output, no failure message, exit 1. Anywhere the report
# is spent as an *argument* the status is discarded and it never mattered;
# here it would have, which is why the guard had to move rather than go away.
gh_ids="$(cached_audit "$DATA/bare" |
  jq -r '.results[] | select(.category == "github") | .id')"
assert_contains "the github category is populated" "$gh_ids" "gh.branch-protection"

assert_eq "every github rule skips when offline" "0" \
  "$(cached_audit "$DATA/bare" |
    jq '[.results[] | select(.category == "github" and .status != "skip")] | length')"

assert_eq "no github rule is scored when skipped" "0" \
  "$(cached_audit "$DATA/bare" |
    jq '[.results[] | select(.category == "github")
           | select(.status == "pass" or .status == "fail")] | length')"

# The three assertions above are all made against $DATA/bare, which has no
# origin at all — so applies_when.remote short-circuits every gh.* rule
# before _ccg_check_gh_api is ever entered. They prove the precondition gate
# works, but --offline is inert for them: all three would still pass if the
# CCG_OFFLINE early return were deleted outright, which is the one thing
# standing between this suite and sixteen live API calls per run.
#
# This fixture closes that. A github origin (fake — pointing it at
# example/example is the point: nothing may touch the network) makes
# applies_when.remote hold, so the rules reach _ccg_check_gh_api and must be
# turned back by its offline check specifically.
#
# Both assertions are deliberately count-free. Rule counts are decoupled
# everywhere else in this suite and hard-coding "13 offline, 3 precondition"
# here would re-couple them, and would also break the moment a rule moved
# between the gated and ungated groups for a reason having nothing to do
# with offline behaviour.
ghremote="$WORK/ghremote"
mkdir -p "$ghremote"
git -C "$ghremote" init -q
git -C "$ghremote" remote add origin https://github.com/example/example.git

# The load-bearing one: with a github remote present, --offline must still
# keep every gh_api check from producing a verdict. Delete the CCG_OFFLINE
# early return and this goes red with a fail per ungated rule.
assert_eq "no github rule reaches a verdict offline, even with a github remote" "0" \
  "$(cached_audit "$ghremote" |
    jq '[.results[] | select(.category == "github")
           | select(.status == "pass" or .status == "fail")] | length')"

# And that it is an offline gate doing it, not an unrelated precondition.
# Without this the assertion above could be satisfied by a rule skipping for
# any reason at all.
#
# There are two offline gates now, and both have to be checked, because a
# rule that fell out of one and into neither would still look like a skip.
# The gh_api rules are turned back inside _ccg_check_gh_api and report
# "offline mode"; the three branch rules are `command` checks turned back by
# applies_when.online and report "preconditions not met". The second group is
# the dangerous one: a `command` check has no skip of its own, so a branch
# rule that lost its `online: true` would run `gh` for real from a suite that
# must never touch the network — and would score a vacuous pass in CI, where
# there are no credentials for it to fail with.
assert_eq "the offline gate itself is what stops the gh_api rules" "true" \
  "$(cached_audit "$ghremote" |
    jq '[.results[] | select(.category == "github")] | any(.detail == "offline mode")')"

online_ids="$(yq -r '[.rules[] | select(.applies_when.online == true) | .id] | join(" ")' \
  "$BASELINE/core.yaml")"
assert_eq "the three branch rules are the ones gated on online: true" \
  "gh.branch-protection gh.linear-history gh.no-force-push" "$online_ids"
for id in $online_ids; do
  assert_eq "$id skips offline even with a github remote present" "skip" \
    "$(cached_status "$ghremote" "$id")"
done
assert_eq "every online-gated rule is a command check that shells out to gh" "" \
  "$(yq -r '[.rules[] | select(.applies_when.online == true)
    | select(.check.type != "command" or (.check.cmd | test("gh api") | not))
    | .id] | join(",")' "$BASELINE/core.yaml")"

# Regression guard for the remedy-targeting bug. The engine derives its slug
# strictly from `origin`; gh resolves `upstream` ahead of `origin` and a
# GH_REPO in the environment ahead of both. A command remedy that does not
# name its target therefore writes to whichever repo gh picks — which on any
# fork clone is the parent, a repo the audit never examined — while the
# /ccg:fix-repo prompt shows a command naming no repository at all.
#
# Structural only: it reads the manifest rather than running anything, so it
# cannot prove the derived slug is correct (that needs network, and is
# recorded in references/github.md instead). What it does prove is that no
# github command remedy has been "simplified" back to the bare form, which
# is a change that looks harmless and tests clean on a maintainer's clone
# whose only remote is origin.
unpinned="$(yq -r '[.rules[] | select(.category == "github")
  | select(.remedy.type == "command")
  | select(.remedy.cmd | test("remote get-url origin") | not)
  | .id] | join(",")' "$BASELINE/core.yaml")"
assert_eq "every github command remedy pins its target to origin" "" "$unpinned"

echo "Testing core baseline — end to end"

# The headline claim of the whole project: an empty repo, one apply, zero
# required failures. Nothing here may touch the network — the repo below has
# no remote at all, so every gh.* rule is turned back by applies_when.remote
# before --offline even matters.
#
# This is the assertion that keeps the manifest and assets honest as a set.
# Any rule that is `required` and cannot be carried out by ccg-apply shows up
# here as a scaffolded repo that fails its own baseline on the day it is
# created. When it goes red, the manifest or the asset is wrong, not this.
fresh="$WORK/fresh"
mkdir -p "$fresh"
git -C "$fresh" init -q

# Asserting the exit code is how the apply gets run — no bare `|| true`. A
# ccg-apply that cannot take an empty repo to green exits 1 from its own
# closing re-audit, and that is a failure worth naming rather than swallowing.
assert_exit_code "ccg-apply takes an empty git repo to a clean audit" 0 \
  "$APPLY" --repo "$fresh" --baseline "$BASELINE" --assets "$ASSETS" --offline
cache_reset

# cached_audit carries the `|| true` this assignment needs; see the gh_ids
# note above for why an assignment is the one shape where it matters.
report="$(cached_audit "$fresh")"

assert_eq "a scaffolded repo has no required failures" "0" \
  "$(jq -r .score.required.fail <<<"$report")"
assert_exit_code "a scaffolded repo audits clean" 0 \
  "$AUDIT" --repo "$fresh" --baseline "$BASELINE" --offline

# Every remaining finding must be one a machine genuinely cannot fix. The id
# list goes in the description rather than being asserted on, so a red here
# names both the rule that is unexpectedly auto-fixable and the company it
# was keeping.
unfixed="$(jq -r '[.results[] | select(.status == "fail") | .id] | join(", ")' <<<"$report")"
assert_eq "every remaining failure has no automatic remedy (remaining: ${unfixed:-none})" "" \
  "$(jq -r '[.results[] | select(.status == "fail" and .remedy_available == true) | .id] | join(", ")' <<<"$report")"

# A status of "error" is only reachable through a manifest bug that
# validate_rules failed to reject, and it is invisible to the score
# assertions above because `error` is scored as neither pass nor fail.
assert_eq "no rule errors on a scaffolded repo" "" \
  "$(jq -r '[.results[] | select(.status == "error") | .id] | join(", ")' <<<"$report")"

# The resting state: four rules fail on a freshly scaffolded repo by design,
# and every one of them stays out of the exit gate only because it is
# `recommended`. Asserting the severity, not just the status, is the point:
# promoting any of these to `required` would break the claim above, and the
# failure message should say which rule did it rather than leaving a bare
# "expected 0, got 1".
#
#   docs.license                     the choice of licence is not a machine's
#   docs.readme-not-placeholder      assets/core/README.md ships the TODO line
#   docs.security-policy-configured  assets/core/SECURITY.md ships REPO_NAME
#   agent.claude-md-not-placeholder  assets/core/CLAUDE.md is all TODO comments
#
# Three of the four are templates telling the user to finish the job;
# copy_asset cannot interpolate a project description, a repo name, or an
# architecture summary. docs.license is the one with a `manual` remedy: MIT is
# the CCG Labs default but the client contract can say otherwise, so writing
# one unattended would answer a legal question on the user's behalf.
#
# The set is asserted whole, not just rule by rule, because a rule dropping
# OUT of it is as much a regression as one joining: quality.ci-workflow left
# this list when its assertion was narrowed to something ccg-apply can
# satisfy, and nothing but an exhaustive comparison would have noticed if it
# had silently stayed.
readonly RESTING_FINDINGS="agent.claude-md-not-placeholder docs.license docs.readme-not-placeholder docs.security-policy-configured"
assert_eq "a scaffolded repo rests on exactly the four findings a machine cannot close" \
  "$RESTING_FINDINGS" \
  "$(jq -r '[.results[] | select(.status == "fail") | .id] | sort | join(" ")' <<<"$report")"
for id in $RESTING_FINDINGS; do
  assert_eq "$id fails on a freshly scaffolded repo, by design" "fail" \
    "$(jq -r --arg id "$id" '.results[] | select(.id == $id) | .status' <<<"$report")"
  assert_eq "$id is recommended, so failing by design cannot break the exit gate" "recommended" \
    "$(jq -r --arg id "$id" '.results[] | select(.id == $id) | .severity' <<<"$report")"
done

# Hashes every file in the tree, .git excluded, as one sorted list.
#
# -print0/sort -z/xargs -0 rather than the newline-delimited form: a path
# containing a space would otherwise be split into two arguments and
# sha256sum would report two missing files instead of hashing one.
#
# `xargs -r` is the load-bearing flag. Without it an empty file list still
# runs sha256sum once, with no operands, and sha256sum with no operands reads
# *stdin* — which it inherits from this script. Run from a terminal that
# blocks the suite indefinitely; run under CI with stdin on /dev/null or a
# pipe it is worse than a hang, because both snapshots quietly become the
# same digest of the same empty stream (`e3b0c442...  -`) and the idempotence
# assertion below passes having hashed nothing at all.
#
# `sort` at all because find walks directories in readdir order, which is not
# a guarantee of anything; LC_ALL=C so the ordering is byte-wise and does not
# depend on the caller's locale.
snapshot_tree() {
  (cd "$1" && find . -path ./.git -prune -o -type f -print0 |
    LC_ALL=C sort -z | xargs -0r sha256sum)
}

# Applying twice must not change anything the first apply produced. Every
# copy_asset remedy already refuses to overwrite without --force, so the real
# subject here is the rules that are not copy_asset: a `command` or
# `merge_asset` remedy that re-runs on an already-compliant repo, or a rule
# whose check does not recognise the state its own remedy just produced.
tree_before="$(snapshot_tree "$fresh")"
assert_exit_code "a second ccg-apply on a compliant repo still exits clean" 0 \
  "$APPLY" --repo "$fresh" --baseline "$BASELINE" --assets "$ASSETS" --offline
cache_reset
tree_after="$(snapshot_tree "$fresh")"
assert_eq "ccg-apply is idempotent" "$tree_before" "$tree_after"

finish_tests
