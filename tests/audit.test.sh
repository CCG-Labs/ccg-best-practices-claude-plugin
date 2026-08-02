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

TMP_DIRS=() # nosemgrep: constant-should-be-readonly -- accumulated throughout the run by design
cleanup() {
  local d
  for d in "${TMP_DIRS[@]+"${TMP_DIRS[@]}"}"; do
    rm -rf "$d" # nosemgrep: rm-rf-unguarded-variable -- every element of TMP_DIRS is a mktemp -d this file created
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

# nosemgrep: constant-should-be-readonly -- a one-command PATH override, not a script constant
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

# nosemgrep: constant-should-be-readonly -- a one-command PATH override, not a script constant
PATH="$vis_count_dir:$PATH" "$AUDIT" --repo "$vis_count_repo" \
  --baseline "$vis_no_gate_baseline" --format json >/dev/null
assert_eq "no gh call at all when no loaded rule gates on visibility" "0" \
  "$(wc -l <"$vis_gh_calls" | tr -d '[:space:]')"

# _ccg_slug_from_url parsing: exercised end-to-end via git-init'ed temp repos with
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

# ssh:// is a legitimate GitHub remote form — it is what `git clone ssh://...`
# and several credential helpers write. Before this it yielded an empty slug,
# and an empty slug takes the whole github category out at once:
# applies_when.remote skips every one of the sixteen rules, silently.
for url in \
  "ssh://git@github.com/CCG-Labs/thing.git" \
  "ssh://git@github.com/CCG-Labs/thing"; do
  d="$(mktemp -d)"
  TMP_DIRS+=("$d")
  git -C "$d" init -q
  git -C "$d" remote add origin "$url"
  assert_eq "ssh:// origin resolves ($url)" "CCG-Labs/thing" \
    "$(jq -r .repo <<<"$(run_audit "$d" || true)")"
done

# ...and the same origin must actually drive the category, not merely
# populate .repo. That is the half of the debt that mattered: .repo was null
# AND all sixteen github rules skipped as "no remote", and only the second
# was expensive. Pinned against the https form rather than a count, so it
# stays true as the category grows.
github_shape() {
  "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json |
    jq -c '[.results[] | select(.category == "github") | {id, status, detail}]'
}
ssh_url_repo="$(mktemp -d)"
TMP_DIRS+=("$ssh_url_repo")
git -C "$ssh_url_repo" init -q
git -C "$ssh_url_repo" remote add origin "ssh://git@github.com/CCG-Labs/thing.git"
assert_eq "an ssh:// origin drives the github category exactly as an https one does" \
  "$(github_shape "$https_git_repo")" "$(github_shape "$ssh_url_repo")"

# A github.com origin the parser cannot turn into owner/name must say so on
# stderr. Silence here is the worst outcome: the operator sees sixteen skips
# and nothing that explains them. "Looks like GitHub" is defined narrowly —
# the origin's *host* is github.com — so the warning cannot be satisfied by
# any old URL with the word "github" in it.
unparseable_repo="$(mktemp -d)"
TMP_DIRS+=("$unparseable_repo")
git -C "$unparseable_repo" init -q
git -C "$unparseable_repo" remote add origin "git://github.com/CCG-Labs/thing.git"
assert_eq "a github.com origin the parser cannot handle still yields a null repo" "null" \
  "$(jq -r .repo <<<"$(run_audit "$unparseable_repo" || true)")"
assert_eq "a github.com origin the parser cannot handle warns, once, naming the URL" \
  "ccg-audit: origin is a github.com URL this engine cannot parse into owner/name, so every github rule will skip: git://github.com/CCG-Labs/thing.git" \
  "$("$AUDIT" --repo "$unparseable_repo" --baseline "$BASELINE" --offline \
    --format json 2>&1 >/dev/null || true)"

# A host that merely contains the word "github" is not github.com, and the
# engine has nothing to say about it — exactly as it has nothing to say about
# gitlab.com. If this ever starts warning, the "looks like GitHub" test has
# decayed into a substring match.
foreign_repo="$(mktemp -d)"
TMP_DIRS+=("$foreign_repo")
git -C "$foreign_repo" init -q
git -C "$foreign_repo" remote add origin "https://github.example.invalid/o/r.git"
assert_eq "an unparseable origin still yields a null repo" "null" \
  "$(jq -r .repo <<<"$(run_audit "$foreign_repo" || true)")"
assert_eq "a host that is not github.com is not warned about" "" \
  "$("$AUDIT" --repo "$foreign_repo" --baseline "$BASELINE" --offline \
    --format json 2>&1 >/dev/null || true)"
assert_eq "a gitlab origin is not warned about either" "" \
  "$("$AUDIT" --repo "$non_github_repo" --baseline "$BASELINE" --offline \
    --format json 2>&1 >/dev/null || true)"

# A slug outside GitHub's own owner/name character set is not a slug. It is
# also about to be interpolated into a `command` check's shell string, so
# "unparseable" is the only safe reading of it.
hostile_repo="$(mktemp -d)"
TMP_DIRS+=("$hostile_repo")
git -C "$hostile_repo" init -q
git -C "$hostile_repo" remote add origin 'https://github.com/o/r";id;"x'
assert_eq "a slug outside GitHub's character set is not accepted" "null" \
  "$(jq -r .repo <<<"$(run_audit "$hostile_repo" || true)")"

# ...and the character set alone is not the whole test, because it admits
# `.` and `..`. `gh api "repos/../.."` is normalised server-side to `GET /`,
# which answers 200 — so a traversal slug does not fail loudly, it produces a
# rule scoring the API root as a finding about the repository under audit.
for traversal in "https://github.com/../.." "https://github.com/owner/.." \
  "https://github.com/./repo"; do
  d="$(mktemp -d)"
  TMP_DIRS+=("$d")
  git -C "$d" init -q
  git -C "$d" remote add origin "$traversal"
  assert_eq "a path-traversal slug is not accepted ($traversal)" "null" \
    "$(jq -r .repo <<<"$(run_audit "$d" || true)")"
done
# The guard rejects the segments `.` and `..`, not every dot: GitHub repo
# names contain them constantly, and a rule that skipped `owner/repo.js`
# would be worse than the hole it closed.
dotted_repo="$(mktemp -d)"
TMP_DIRS+=("$dotted_repo")
git -C "$dotted_repo" init -q
git -C "$dotted_repo" remote add origin "https://github.com/o.rg/re.po.js"
assert_eq "a slug with dots inside its segments is still accepted" "o.rg/re.po.js" \
  "$(jq -r .repo <<<"$(run_audit "$dotted_repo" || true)")"

# --- {default_branch} -----------------------------------------------------
#
# The same guarantee applies_when.visibility carries, for the same reasons:
# resolved once per run, only when a loaded rule actually asks for it, never
# guessed. The call counting is not optional detail — the visibility version
# of this shipped twice broken (a cache inside a $() subshell, then an eager
# resolve) and only a PATH-injected gh that counts invocations caught either.

db_bin="$(mktemp -d)"
TMP_DIRS+=("$db_bin")
db_calls="$db_bin/gh-calls"
: >"$db_calls"
# Answers `.default_branch` with "trunk" and echoes the requested path back
# for anything else, so a gh_api check's own call proves what path it built.
cat >"$db_bin/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$db_calls"
case "\$*" in
  *"--jq .default_branch") echo trunk ;;
  *) printf '%s\n' "\$2" ;;
esac
EOF
chmod +x "$db_bin/gh"

db_resolutions() { grep -c -- '--jq .default_branch' "$db_calls" || true; }

db_repo="$(mktemp -d)"
TMP_DIRS+=("$db_repo")
git -C "$db_repo" init -q
git -C "$db_repo" remote add origin "git@github.com:Example-Org/db-repo.git"

db_baseline="$(mktemp -d)"
TMP_DIRS+=("$db_baseline")
cat >"$db_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: db.count-1
    category: github
    severity: recommended
    applies_when: {remote: github}
    check: {type: command, cmd: 'test -n "{default_branch}"'}
    rationale: "call-counter fixture rule 1"
  - id: db.count-2
    category: github
    severity: recommended
    applies_when: {remote: github}
    check: {type: command, cmd: 'test -n "{default_branch}"'}
    rationale: "call-counter fixture rule 2"
  - id: db.count-3
    category: github
    severity: recommended
    applies_when: {remote: github}
    check: {type: command, cmd: 'test -n "{default_branch}"'}
    rationale: "call-counter fixture rule 3"
EOF

: >"$db_calls"
# nosemgrep: constant-should-be-readonly -- a one-command PATH override, not a script constant
PATH="$db_bin:$PATH" "$AUDIT" --repo "$db_repo" \
  --baseline "$db_baseline" --format json >/dev/null
assert_eq "the default branch is resolved once per run, not once per rule" "1" \
  "$(db_resolutions)"

: >"$db_calls"
# nosemgrep: constant-should-be-readonly -- a one-command PATH override, not a script constant
PATH="$db_bin:$PATH" "$AUDIT" --repo "$db_repo" \
  --baseline "$vis_no_gate_baseline" --format json >/dev/null
assert_eq "no gh call at all when no loaded rule uses {default_branch}" "0" \
  "$(db_resolutions)"

# The gate must match the substitution exactly, and the substitution only
# touches a gh_api check.path and a command check.cmd. `path` is also a
# file_exists/file_matches field, where nothing is expanded — so a gate that
# read `.check.path` for every type bought a network round trip for a rule
# that then went on to test a repo-relative path with the literal token
# still in it.
db_wrong_field_baseline="$(mktemp -d)"
TMP_DIRS+=("$db_wrong_field_baseline")
cat >"$db_wrong_field_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: db.not-a-placeholder-field
    category: docs
    severity: recommended
    check: {type: file_exists, path: "docs/{default_branch}.md"}
    rationale: "the token in a field no substitution reaches"
EOF
: >"$db_calls"
db_wrong_field="$(PATH="$db_bin:$PATH" "$AUDIT" --repo "$db_repo" \
  --baseline "$db_wrong_field_baseline" --format json || true)"
assert_eq "no gh call for a token in a field that is never substituted" "0" \
  "$(db_resolutions)"
assert_eq "...and that rule is still evaluated, against the literal path" \
  "docs/{default_branch}.md is missing" \
  "$(jq -r '.results[0].detail' <<<"$db_wrong_field")"

: >"$db_calls"
# nosemgrep: constant-should-be-readonly -- a one-command PATH override, not a script constant
PATH="$db_bin:$PATH" "$AUDIT" --repo "$db_repo" \
  --baseline "$db_baseline" --offline --format json >/dev/null
assert_eq "no gh call at all under --offline" "0" "$(db_resolutions)"

# Offline the branch is unknowable, and a rule that needs it must say so
# rather than run against a guess. A `command` check has no offline exit of
# its own, so without this it would run with the placeholder still in it.
db_offline="$(PATH="$db_bin:$PATH" "$AUDIT" --repo "$db_repo" \
  --baseline "$db_baseline" --offline --format json)"
assert_eq "a rule needing the default branch skips when it is unknown" "skip" \
  "$(jq -r '.results[] | select(.id == "db.count-1") | .status' <<<"$db_offline")"
assert_eq "...and says which value it was missing" "default branch unknown" \
  "$(jq -r '.results[] | select(.id == "db.count-1") | .detail' <<<"$db_offline")"

# Substitution, in both places it applies. The expectations are exact
# strings, so a placeholder left unexpanded — or expanded to the wrong
# value — is a fail rather than a pass.
db_subst_baseline="$(mktemp -d)"
TMP_DIRS+=("$db_subst_baseline")
cat >"$db_subst_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: db.in-cmd
    category: github
    severity: recommended
    applies_when: {remote: github}
    check:
      type: command
      cmd: 'echo "{owner_repo} {default_branch}"'
      expect: "Example-Org/db-repo trunk"
    rationale: "both placeholders inside a command check's cmd"
  - id: db.in-path
    category: github
    severity: recommended
    applies_when: {remote: github}
    check:
      type: gh_api
      path: "repos/{owner_repo}/branches/{default_branch}/protection"
      jq: "."
      expect: "repos/Example-Org/db-repo/branches/trunk/protection"
    rationale: "both placeholders inside a gh_api check's path"
EOF

db_subst="$(PATH="$db_bin:$PATH" "$AUDIT" --repo "$db_repo" \
  --baseline "$db_subst_baseline" --format json || true)"
assert_eq "{owner_repo} and {default_branch} expand inside a command cmd" "pass" \
  "$(jq -r '.results[] | select(.id == "db.in-cmd") | .status' <<<"$db_subst")"
assert_eq "{owner_repo} and {default_branch} expand inside a gh_api path" "pass" \
  "$(jq -r '.results[] | select(.id == "db.in-path") | .status' <<<"$db_subst")"

# {owner_repo} in a command check with no GitHub remote is the same class of
# unknown, and gets the same answer.
db_no_remote_repo="$(mktemp -d)"
TMP_DIRS+=("$db_no_remote_repo")
git -C "$db_no_remote_repo" init -q
db_no_remote_baseline="$(mktemp -d)"
TMP_DIRS+=("$db_no_remote_baseline")
cat >"$db_no_remote_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: db.slugless
    category: github
    severity: required
    check: {type: command, cmd: 'echo {owner_repo}'}
    rationale: "a command check wanting a slug this repo has not got"
EOF
db_no_remote="$("$AUDIT" --repo "$db_no_remote_repo" --baseline "$db_no_remote_baseline" \
  --offline --format json)"
assert_eq "a command check needing {owner_repo} skips without a github remote" "skip" \
  "$(jq -r '.results[0].status' <<<"$db_no_remote")"
assert_eq "...naming that as the reason" "no github remote" \
  "$(jq -r '.results[0].detail' <<<"$db_no_remote")"

# The three ways the lookup can come back unusable. None of them may become a
# guess, and none may become a branch literally named "null".
db_bad_bin="$(mktemp -d)"
TMP_DIRS+=("$db_bad_bin")
db_bad_status() {
  printf '#!/usr/bin/env bash\n%s\n' "$1" >"$db_bad_bin/gh"
  chmod +x "$db_bad_bin/gh"
  PATH="$db_bad_bin:$PATH" "$AUDIT" --repo "$db_repo" --baseline "$db_baseline" \
    --format json 2>/dev/null |
    jq -r '.results[] | select(.id == "db.count-1") | .status'
}
assert_eq "a failed default-branch lookup skips rather than guessing main" "skip" \
  "$(db_bad_status 'exit 1')"
assert_eq "a missing default_branch field is unknown, not a branch named null" "skip" \
  "$(db_bad_status 'echo null')"
assert_eq "a branch name outside git's safe character set is refused" "skip" \
  "$(db_bad_status "echo 'a\";id;\"b'")"

# A required rule skipped for an unknown default branch must not fail the run:
# skip is scored as neither pass nor fail, and pretending otherwise would make
# every credential-less run a red CI gate.
db_required_baseline="$(mktemp -d)"
TMP_DIRS+=("$db_required_baseline")
cat >"$db_required_baseline/core.yaml" <<'EOF'
version: 1
rules:
  - id: db.required
    category: github
    severity: required
    applies_when: {remote: github}
    check: {type: command, cmd: 'false # {default_branch}'}
    rationale: "a required rule that cannot be evaluated without the branch"
EOF
assert_exit_code "a required rule skipped for an unknown branch still exits 0" 0 \
  "$AUDIT" --repo "$db_repo" --baseline "$db_required_baseline" --offline

finish_tests
