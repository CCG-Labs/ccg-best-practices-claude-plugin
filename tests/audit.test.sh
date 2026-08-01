#!/usr/bin/env bash
# End-to-end tests for bin/ccg-audit against compliant and broken fixture
# repos. Always runs with --offline so no network or gh credentials are needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly DATA="$SCRIPT_DIR/testdata/audit"
# The one "compliant" fixture, shared with tests/baseline-core.test.sh
# rather than duplicated: this file's own end-to-end assertions below
# ("compliant repo has no required failures", "compliant repo exits 0") run
# against the live, growing baseline/ — the same real manifest
# tests/baseline-core.test.sh exercises rule-by-rule — so a fixture that
# satisfied it once needs to keep satisfying it as new required rules are
# added. Tasks 4 and 5 extend this one fixture; there is no second
# "compliant" to fall out of sync with it.
readonly COMPLIANT="$SCRIPT_DIR/testdata/baseline/compliant"
# A manifest frozen at 2 required + 2 recommended rules, used only for the
# score.* assertions below so they never again need recomputing as
# baseline/core.yaml's real rule count grows. See its own header comment.
readonly SCORE_BASELINE="$SCRIPT_DIR/testdata/baseline-score"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

# The fixture repos live inside this project's own git working tree and have
# no .git of their own, so without a discovery ceiling `git -C <fixture>
# remote get-url origin` would walk up and report *this* repo's origin
# instead of "no remote". Cap discovery at testdata/, the common ancestor of
# both testdata/audit (this file's own fixtures) and testdata/baseline (the
# shared $COMPLIANT fixture), so the fixtures behave like the remote-less
# repos they are meant to simulate. Also unset GIT_DIR/GIT_WORK_TREE: either
# would override the ceiling and point git at whatever repo a calling
# process (a hook, `git rebase --exec`, ...) had active, defeating the
# isolation for both this and the temp-repo tests below.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR/testdata"
unset GIT_DIR GIT_WORK_TREE

TMP_DIRS=()
cleanup() {
  local d
  for d in "${TMP_DIRS[@]+"${TMP_DIRS[@]}"}"; do
    rm -rf "$d"
  done
}
trap cleanup EXIT

run_audit() {
  "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json
}

run_score_audit() {
  "$AUDIT" --repo "$1" --baseline "$SCORE_BASELINE" --offline --format json
}

echo "Testing ccg-audit"

# `|| true` guards this assignment (and the score ones below) against
# set -e: without it, a required-rule failure makes ccg-audit exit non-zero,
# which aborts the whole script right here with no assertion ever printed —
# fixture drift must surface as a named failing assert_eq, not a silent
# abort of everything after this line.
ok="$(run_audit "$COMPLIANT" || true)"
assert_eq "schema version is 1" "1" "$(jq -r .schema <<<"$ok")"
assert_eq "compliant repo has no required failures" "0" \
  "$(jq -r .score.required.fail <<<"$ok")"
assert_eq "no github remote reports null repo" "null" "$(jq -r .repo <<<"$ok")"
assert_exit_code "compliant repo exits 0" 0 \
  "$AUDIT" --repo "$COMPLIANT" --baseline "$BASELINE" --offline

# Score aggregation, pinned against the frozen 2-required/2-recommended
# fixture manifest rather than the real baseline — see SCORE_BASELINE above.
score_ok="$(run_score_audit "$COMPLIANT" || true)"
assert_eq "compliant repo passes every required rule (frozen scoring fixture)" "2" \
  "$(jq -r .score.required.pass <<<"$score_ok")"
assert_eq "compliant repo passes every recommended rule (frozen scoring fixture)" "2" \
  "$(jq -r .score.recommended.pass <<<"$score_ok")"

score_bad="$(run_score_audit "$DATA/broken" || true)"
assert_eq "broken repo fails every required rule (frozen scoring fixture)" "2" \
  "$(jq -r .score.required.fail <<<"$score_bad")"
assert_eq "broken repo fails every recommended rule (frozen scoring fixture)" "2" \
  "$(jq -r .score.recommended.fail <<<"$score_bad")"

bad="$(run_audit "$DATA/broken" || true)"
assert_eq "broken repo detects the bash stack" "bash" \
  "$(jq -r '.stacks[0]' <<<"$bad")"
assert_eq "failing result carries its rationale" \
  "A repo with no README is undocumented by definition." \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .rationale' <<<"$bad")"
assert_eq "failing result advertises an available remedy" "true" \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .remedy_available' <<<"$bad")"

# The remedy descriptor. /ccg:fix-repo must confirm before any merge_asset
# into a file it did not author, and every command is meant to consume this
# JSON and nothing else — a bare remedy_available boolean would force the
# command to re-parse the YAML manifest to learn what it is about to do.
assert_eq "result carries the remedy type" "copy_asset" \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .remedy.type' <<<"$bad")"
assert_eq "result carries the remedy dest" "README.md" \
  "$(jq -r '.results[] | select(.id == "docs.readme") | .remedy.dest' <<<"$bad")"
assert_eq "a manual remedy reports its type and a null dest" "manual null" \
  "$(jq -r '.results[] | select(.id == "docs.license")
            | "\(.remedy.type) \(.remedy.dest)"' <<<"$bad")"
assert_eq "a manual remedy is still not an available remedy" "false" \
  "$(jq -r '.results[] | select(.id == "docs.license") | .remedy_available' <<<"$bad")"
assert_exit_code "broken repo exits 1" 1 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$BASELINE" --offline

text="$("$AUDIT" --repo "$DATA/broken" --baseline "$BASELINE" --offline --format text || true)"
assert_contains "text format names the failing rule" "$text" "docs.readme"
assert_contains "text format shows a score" "$text" "required"

assert_exit_code "unknown flag exits 2" 2 "$AUDIT" --wat
assert_exit_code "missing baseline exits 2" 2 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$SCRIPT_DIR/nope" --offline
assert_exit_code "--repo with no value exits 2" 2 "$AUDIT" --repo
assert_exit_code "--baseline with no value exits 2" 2 "$AUDIT" --baseline
assert_exit_code "--format with no value exits 2" 2 "$AUDIT" --format

# A file_matches with neither pattern nor query asserts nothing, and the
# run time cannot report that for itself: _ccg_check_file_matches answers
# "fail" for a missing target before it ever reaches the pattern/query
# test. Pointed at a file that is simply absent — the likeliest shape for a
# content rule — this used to score {"status":"fail","detail":"... is
# missing"} and, at recommended severity, exit 0: a rule that checks
# nothing, absorbed into a clean audit. It is now a load-time manifest
# error, so nothing is scored at all.
unassertable_baseline="$(mktemp -d)"
TMP_DIRS+=("$unassertable_baseline")
cat >"$unassertable_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: bad.file_matches
    category: docs
    severity: recommended
    check:
      type: file_matches
      path: DOES-NOT-EXIST.md
    remedy:
      type: manual
      text: "n/a"
    rationale: "scratch fixture: file_matches with neither pattern nor query"
EOF

unassertable_out="$("$AUDIT" --repo "$COMPLIANT" --baseline "$unassertable_baseline" \
  --offline --format json 2>/dev/null || true)"
assert_eq "a file_matches that asserts nothing scores nothing at all" "" "$unassertable_out"
unassertable_err="$("$AUDIT" --repo "$COMPLIANT" --baseline "$unassertable_baseline" \
  --offline --format json 2>&1 >/dev/null || true)"
assert_contains "a file_matches that asserts nothing names the offending rule" \
  "$unassertable_err" "bad.file_matches: check requires exactly one of pattern or query"
assert_exit_code "a file_matches that asserts nothing exits 2 rather than failing quietly" 2 \
  "$AUDIT" --repo "$COMPLIANT" --baseline "$unassertable_baseline" --offline

# With that closed, no manifest can drive a result to status: error any
# more. run_check emits it in exactly two places — an unknown check type,
# and the file_matches above — and validate_rules rejects both before a
# single check runs, as this manifest shows. The exit-2-on-error branch in
# ccg-audit is therefore defense in depth for a check type added later; the
# error status itself is covered at the unit level, in checks-file.test.sh.
unknown_type_baseline="$(mktemp -d)"
TMP_DIRS+=("$unknown_type_baseline")
cat >"$unknown_type_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: bad.checktype
    category: docs
    severity: recommended
    check:
      type: telepathy
    rationale: "scratch fixture: a check type the engine cannot run"
EOF

unknown_type_out="$("$AUDIT" --repo "$COMPLIANT" --baseline "$unknown_type_baseline" \
  --offline --format json 2>/dev/null || true)"
assert_eq "an unknown check type never reaches run_check" "" "$unknown_type_out"
assert_exit_code "an unknown check type exits 2 at load time" 2 \
  "$AUDIT" --repo "$COMPLIANT" --baseline "$unknown_type_baseline" --offline

# End to end, the case that motivated the per-check-type required-field
# table: a file_exists with an empty path used to resolve to the repo
# directory itself and score {"status":"pass","detail":" exists"}, so the
# whole audit exited 0 and the rule was silently green. It must now be
# rejected as a manifest error, with nothing scored at all.
empty_path_baseline="$(mktemp -d)"
TMP_DIRS+=("$empty_path_baseline")
cat >"$empty_path_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: bad.emptypath
    category: docs
    severity: required
    check:
      type: file_exists
      path: ""
    rationale: "scratch fixture: file_exists with an empty path"
EOF

empty_path_out="$("$AUDIT" --repo "$COMPLIANT" --baseline "$empty_path_baseline" \
  --offline --format json 2>/dev/null || true)"
assert_eq "an empty check.path scores nothing at all" "" "$empty_path_out"
assert_exit_code "an empty check.path exits 2 rather than passing" 2 \
  "$AUDIT" --repo "$COMPLIANT" --baseline "$empty_path_baseline" --offline

# A rule with no remedy at all must report remedy: null, not an object with
# null fields — consumers branch on the whole descriptor being absent.
no_remedy_baseline="$(mktemp -d)"
TMP_DIRS+=("$no_remedy_baseline")
cat >"$no_remedy_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: docs.noremedy
    category: docs
    severity: recommended
    check:
      type: file_exists
      path: NOPE.md
    rationale: "scratch fixture: a rule with no remedy block"
EOF

no_remedy_report="$("$AUDIT" --repo "$COMPLIANT" --baseline "$no_remedy_baseline" \
  --offline --format json)"
assert_eq "a rule with no remedy reports a null remedy" "null" \
  "$(jq -c '.results[0].remedy' <<<"$no_remedy_report")"
assert_eq "a rule with no remedy has no available remedy" "false" \
  "$(jq -r '.results[0].remedy_available' <<<"$no_remedy_report")"

# --offline only skips gh_api checks; a command check still runs and can
# still reach the network. CCG_OFFLINE=1 in the command environment is the
# documented contract that lets a rule author opt out, so pin that it is
# actually exported — and that it is absent without --offline, or the
# convention would be indistinguishable from a hardcoded 1.
offline_baseline="$(mktemp -d)"
TMP_DIRS+=("$offline_baseline")
cat >"$offline_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: quality.sees-offline
    category: quality
    severity: recommended
    check:
      type: command
      cmd: 'echo "${CCG_OFFLINE:-unset}"'
      expect: "1"
    rationale: "scratch fixture: does a command check see CCG_OFFLINE?"
EOF

offline_report="$("$AUDIT" --repo "$COMPLIANT" --baseline "$offline_baseline" \
  --offline --format json)"
assert_eq "--offline exports CCG_OFFLINE=1 into command checks" "pass" \
  "$(jq -r '.results[0].status' <<<"$offline_report")"
online_report="$("$AUDIT" --repo "$COMPLIANT" --baseline "$offline_baseline" \
  --format json || true)"
assert_contains "without --offline the variable is unset" \
  "$(jq -r '.results[0].detail' <<<"$online_report")" "unset"

# A visibility-gated rule cannot be evaluated without asking GitHub, so
# --offline must skip it rather than guess.
vis_baseline="$(mktemp -d)"
TMP_DIRS+=("$vis_baseline")
cat >"$vis_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: vis.public-only
    category: github
    severity: required
    applies_when: {visibility: public}
    check: {type: file_exists, path: NOPE.md}
    rationale: "gated on visibility"
EOF

out="$("$AUDIT" --repo "$DATA/broken" --baseline "$vis_baseline" --offline --format json)"
assert_eq "visibility rule skips when offline" "skip" \
  "$(jq -r '.results[] | select(.id == "vis.public-only") | .status' <<<"$out")"
assert_eq "a skipped visibility rule is not scored" "0" \
  "$(jq -r '.score.required.fail' <<<"$out")"
assert_exit_code "a skipped required rule still exits 0" 0 \
  "$AUDIT" --repo "$DATA/broken" --baseline "$vis_baseline" --offline

# The visibility lookup must be resolved once per run, not once per
# visibility-gated rule: gh api is a network round trip, and if it were
# repeated, a rate limit or transient failure partway through could make
# rules within the *same* report see different answers to "is this repo
# public?" A single-rule --offline run can't tell a cache hit from a cache
# miss (the answer is "" either way), so this pins the call count directly
# with a fake `gh` on PATH, ahead of the real one, against a baseline with
# three visibility-gated rules and a repo with a real github remote (no
# --offline, so the lookup is actually attempted).
vis_count_dir="$(mktemp -d)"
TMP_DIRS+=("$vis_count_dir")
vis_gh_calls="$vis_count_dir/gh-calls"
: >"$vis_gh_calls"
cat >"$vis_count_dir/gh" <<EOF
#!/usr/bin/env bash
echo call >>"$vis_gh_calls"
echo public
EOF
chmod +x "$vis_count_dir/gh"

vis_count_repo="$(mktemp -d)"
TMP_DIRS+=("$vis_count_repo")
git -C "$vis_count_repo" init -q
git -C "$vis_count_repo" remote add origin "git@github.com:Example-Org/vis-count-repo.git"

vis_count_baseline="$(mktemp -d)"
TMP_DIRS+=("$vis_count_baseline")
cat >"$vis_count_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: vis.count-1
    category: github
    severity: recommended
    applies_when: {visibility: public}
    check: {type: file_exists, path: "."}
    rationale: "call-counter fixture rule 1"
  - id: vis.count-2
    category: github
    severity: recommended
    applies_when: {visibility: public}
    check: {type: file_exists, path: "."}
    rationale: "call-counter fixture rule 2"
  - id: vis.count-3
    category: github
    severity: recommended
    applies_when: {visibility: public}
    check: {type: file_exists, path: "."}
    rationale: "call-counter fixture rule 3"
EOF

PATH="$vis_count_dir:$PATH" "$AUDIT" --repo "$vis_count_repo" \
  --baseline "$vis_count_baseline" --format json >/dev/null
assert_eq "visibility is resolved once per run, not once per gated rule" "1" \
  "$(wc -l <"$vis_gh_calls" | tr -d '[:space:]')"

# ...and the other half of the same guarantee: a baseline that carries no
# applies_when.visibility rule at all must never call gh, even for a
# GitHub-remote repo audited without --offline. Moving the resolution after
# load_rules/validate_rules and gating it on whether any loaded rule
# actually asks for it is what makes that true — resolving it unconditionally
# alongside slug would make every non-offline run against a GitHub repo pay a
# network round trip for a feature the manifest never uses.
: >"$vis_gh_calls"
vis_no_gate_baseline="$(mktemp -d)"
TMP_DIRS+=("$vis_no_gate_baseline")
cat >"$vis_no_gate_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: novis.plain
    category: github
    severity: recommended
    check: {type: file_exists, path: "."}
    rationale: "no applies_when.visibility anywhere in this manifest"
EOF

PATH="$vis_count_dir:$PATH" "$AUDIT" --repo "$vis_count_repo" \
  --baseline "$vis_no_gate_baseline" --format json >/dev/null
assert_eq "no gh call at all when no loaded rule gates on visibility" "0" \
  "$(wc -l <"$vis_gh_calls" | tr -d '[:space:]')"

# _ccg_repo_slug parsing: exercised end-to-end via git-init'ed temp repos with
# each remote form it needs to handle, since it is a private function inside
# the ccg-audit executable rather than a sourceable library function.
ssh_repo="$(mktemp -d)"
TMP_DIRS+=("$ssh_repo")
git -C "$ssh_repo" init -q
git -C "$ssh_repo" remote add origin "git@github.com:Example-Org/example-repo.git"
ssh_report="$(run_audit "$ssh_repo" || true)"
assert_eq "ssh github remote parses to owner/repo" "Example-Org/example-repo" \
  "$(jq -r .repo <<<"$ssh_report")"

https_repo="$(mktemp -d)"
TMP_DIRS+=("$https_repo")
git -C "$https_repo" init -q
git -C "$https_repo" remote add origin "https://github.com/Example-Org/example-repo"
https_report="$(run_audit "$https_repo" || true)"
assert_eq "https github remote parses to owner/repo" "Example-Org/example-repo" \
  "$(jq -r .repo <<<"$https_report")"

https_git_repo="$(mktemp -d)"
TMP_DIRS+=("$https_git_repo")
git -C "$https_git_repo" init -q
git -C "$https_git_repo" remote add origin "https://github.com/Example-Org/example-repo.git"
https_git_report="$(run_audit "$https_git_repo" || true)"
assert_eq "https github remote strips .git suffix" "Example-Org/example-repo" \
  "$(jq -r .repo <<<"$https_git_report")"

non_github_repo="$(mktemp -d)"
TMP_DIRS+=("$non_github_repo")
git -C "$non_github_repo" init -q
git -C "$non_github_repo" remote add origin "git@gitlab.com:Example-Org/example-repo.git"
non_github_report="$(run_audit "$non_github_repo" || true)"
assert_eq "non-github remote reports null repo" "null" \
  "$(jq -r .repo <<<"$non_github_report")"

finish_tests
