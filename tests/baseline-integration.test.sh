#!/usr/bin/env bash
# Multi-stack integration. Every other baseline-*.test.sh measures one stack
# in isolation; this file measures what happens when they meet.
#
# Five questions, and none of them can be answered by a single-stack file:
#
#   1. Does a polyglot repository load core plus exactly the detected stacks,
#      with no id collision and no rule from a stack that is not there?
#   2. Do the composition points COMPOSE? Three stacks merge hooks into one
#      `.pre-commit-config.yaml` and two merge ecosystems into one
#      `.github/dependabot.yml`, all on top of files core wrote. This is the
#      strongest idempotence evidence this project has, so the duplicate
#      detectors below are themselves negative-controlled: each is shown to
#      report a duplicate that was planted, or "no duplicates" means nothing.
#   3. How many `ccg-apply` passes does a repository need, and where does it
#      come to rest? Convergence is NOT one pass for any stack, and the
#      reasons differ per stack.
#   4. Does detection still discriminate with four stacks in play?
#   5. And the question the first four were all asked of a GREENFIELD tree:
#      where does a repository that ALREADY HAS THE FILE come to rest?
#      Three brownfield fixtures answer it — see seed_own_cfnlintrc,
#      seed_own_pyproject and seed_symlinked_cfnlintrc — because `copy_asset`
#      never overwrites and refuses a symlink outright, and until those
#      fixtures existed nothing in this suite scaffolded a repository with a
#      destination already in place.
#
# Always --offline: nothing here reaches the network, and the suite must
# never need it.
#
# Runtime note: this file scaffolds nine repositories to their fixed point,
# which is the expensive thing it does. Every scaffold is done exactly once,
# up front, and every later assertion reads a cached audit of the result.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly AUDIT="$SCRIPT_DIR/../bin/ccg-audit"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly ASSETS="$SCRIPT_DIR/../assets"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=tests/lib/audit-cache.sh
source "$SCRIPT_DIR/lib/audit-cache.sh"
# shellcheck source=bin/lib/detect.sh
source "$SCRIPT_DIR/../bin/lib/detect.sh"
# shellcheck source=bin/lib/manifest.sh
source "$SCRIPT_DIR/../bin/lib/manifest.sh"
# shellcheck source=bin/lib/remedies.sh
source "$SCRIPT_DIR/../bin/lib/remedies.sh"

# Fixtures are built under $WORK and have no .git of their own until this file
# gives them one, so git would otherwise resolve their remote to this repo's
# origin and git check-ignore would consult this machine's global excludes.
export GIT_CEILING_DIRECTORIES="$SCRIPT_DIR"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT # nosemgrep: rm-rf-unguarded-variable -- the path is a readonly mktemp -d, set before this line
cache_init "$WORK/audit-cache"

# ---------------------------------------------------------------------------
# Fixture builders. Each `seed_*` writes ONE stack's marker files, so a
# fixture's detected set is the union of the seeds it was given and a rule's
# verdict can never come from a stack the fixture did not ask for.
# ---------------------------------------------------------------------------
seed_bash() { printf '#!/usr/bin/env bash\necho hi\n' >"$1/deploy.sh"; }
seed_typescript() { printf '{"name": "x"}\n' >"$1/package.json"; }
seed_python() { printf 'def main() -> None:\n    pass\n' >"$1/main.py"; }
seed_cloudformation() {
  mkdir -p "$1/cloudformation"
  printf 'AWSTemplateFormatVersion: "2010-09-09"\nResources: {}\n' \
    >"$1/cloudformation/vpc.yaml"
}

# THE THREE BROWNFIELD SEEDS, and they are the case the four above cannot
# produce. Every seed_* so far writes a marker file and nothing else, so every
# fixture built from them is greenfield: each `copy_asset` remedy finds its
# destination absent and lands. A REPOSITORY THAT ALREADY HAS THE FILE is
# every repository this plugin is pointed at, and until these three seeds
# existed no fixture in the suite exercised it — which is how a `copy_asset`
# that returned 0 while writing nothing survived to the final review.
#
# A cfn-lint config the repository wrote itself: valid YAML, no `regions:`, so
# cfn.lintrc FAILS and its copy_asset remedy is inert. `.cfnlintrc` is the
# name cfn-lint reads, so the rename that saved core's `baseline.yml` and both
# `*-ci.yml` assets is not available here.
seed_own_cfnlintrc() {
  printf '# our own cfn-lint config\nignore_checks:\n  - W3011\n' >"$1/.cfnlintrc"
}
# A Python repository that brought its own `pyproject.toml` — the majority
# shape for any existing Python project, and NOT what seed_python produces.
# seed_python writes a `main.py`, detection goes via the `*.py` fallback, and
# py.pyproject's WHOLE-FILE copy_asset lands, satisfying py.ruff-config and
# py.test-runner as a side effect. A repository that already has the file gets
# neither, and both are `required`.
seed_own_pyproject() {
  printf '[project]\nname = "acme"\nversion = "0.1.0"\n' >"$1/pyproject.toml"
}
# THE OTHER GUARD copy_asset has, and the one the never-overwrite check cannot
# see. A DANGLING symlink at the destination reads as missing to the check — so
# the rule fails and `-e` is false — while the remedy refuses it outright, and
# `--force` does not lift a symlink refusal the way it lifts never-overwrite.
# Modelling only never-overwrite left this shape reporting a reachable remedy
# on every pass while `ccg: refusing to write through a symlink` went to stderr
# every time. This is a plausible repository, not a contrivance: a dotfile
# farm, stow, or a checkout of a config repo whose target moved.
seed_symlinked_cfnlintrc() {
  ln -s /nonexistent/ccg-fixture-target/cfnlintrc "$1/.cfnlintrc"
}

# repo_of <name> <seed...> → the directory. Each argument names a seed_*
# function above, which for the four stacks is the stack's own name and for
# the three brownfield seeds is the file they plant. A git repository, because
# core's agent.settings-local-ignored is `required` and gated on
# applies_when.path_exists: .git — on a plain directory it skips, and every
# scaffold-to-green claim below would be one required rule weaker than it reads.
repo_of() {
  local dir="$WORK/$1" stack
  shift
  mkdir -p "$dir"
  git -C "$dir" init -q
  for stack in "$@"; do "seed_$stack" "$dir"; done
  printf '%s' "$dir"
}

# tree_hash <dir> — every file in the repository except its .git. The
# convergence probe compares this before and after a pass, so a remedy that
# rewrites one line of one file counts as a change.
tree_hash() {
  find "$1" -path '*/.git' -prune -o -type f -print0 |
    sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1
}

# sorted <id...> → the same ids, sorted, space-joined. Every expectation over
# a rule-id set below goes through this, because the jq that produces the
# actual value sorts and the expectations are written in reading order.
sorted() {
  printf '%s\n' "$@" | sort | tr '\n' ' ' | sed 's/ $//'
}

# converge <name> <dir> → the number of ccg-apply passes the repository needed.
#
# "Needed" is defined as: the pass after which **no failing rule has a remedy
# ccg-apply could carry out**. That is a proof rather than a heuristic —
# ccg-apply iterates the failing rules and applies their remedies, so a report
# in which every failing rule has `remedy_available: false` is a report on
# which the next pass provably writes nothing. It costs one audit per pass
# instead of one whole extra apply per fixture, and the empirical form (run
# another pass, hash the tree, see nothing move) is checked directly below on
# the hardest fixture.
#
# Each pass's report is kept, so the "why did it need a second pass" question
# is answered from what already ran rather than by scaffolding again.
readonly MAX_PASSES=4
converge() {
  local name="$1" dir="$2" n
  for ((n = 1; n <= MAX_PASSES; n++)); do
    "$APPLY" --repo "$dir" --baseline "$BASELINE" --assets "$ASSETS" --offline \
      >/dev/null 2>&1 || true
    "$AUDIT" --repo "$dir" --baseline "$BASELINE" --offline --format json \
      >"$WORK/pass-$name-$n.json" 2>/dev/null || true
    if [ "$(jq '[.results[] | select(.status == "fail" and .remedy_available)] | length' \
      "$WORK/pass-$name-$n.json")" = "0" ]; then
      break
    fi
  done
  printf '%s' "$n"
}

# failing_after <name> <pass> → the ids failing in that pass's stored report.
failing_after() {
  jq -r '[.results[] | select(.status == "fail") | .id] | sort | join(" ")' \
    "$WORK/pass-$1-$2.json"
}

# fixed_by_pass_two <name> → what the second pass cleared that the first left.
fixed_by_pass_two() {
  comm -23 <(failing_after "$1" 1 | tr ' ' '\n' | grep -v '^$') \
    <(failing_after "$1" 2 | tr ' ' '\n' | grep -v '^$') |
    tr '\n' ' ' | sed 's/ $//'
}

echo "Testing multi-stack integration — the polyglot fixture"

# THE BRIEF'S FIXTURE: one repository containing bash, TypeScript and Python.
poly="$(repo_of poly bash typescript python)"
# ...and one containing all four, which is where the pre-commit composition
# point is fully exercised: bash, cloudformation and python all merge into
# that file and TypeScript does not, so three stacks land in one array.
poly4="$(repo_of poly4 bash typescript python cloudformation)"

assert_eq "detect_stacks reports all three stacks of the polyglot fixture" \
  "bash python typescript" "$(detect_stacks "$poly" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "...and all four of the four-stack fixture" \
  "bash cloudformation python typescript" \
  "$(detect_stacks "$poly4" | tr '\n' ' ' | sed 's/ $//')"

# The smallest mutation that should break the line above is removing ONE
# marker file. Removing all three was caught by the assertion above; removing
# one was not, and "reports every stack" is satisfied by a detector that
# reports every stack unconditionally.
for missing in bash typescript python; do
  one_short="$WORK/one-short-$missing"
  cp -r "$poly" "$one_short"
  case "$missing" in
    bash) rm "$one_short/deploy.sh" ;;
    typescript) rm "$one_short/package.json" ;;
    python) rm "$one_short/main.py" ;;
  esac
  assert_eq "dropping the $missing marker drops exactly that stack" \
    "$(printf '%s\n' bash typescript python | grep -vx "$missing" | sort | tr '\n' ' ' | sed 's/ $//')" \
    "$(detect_stacks "$one_short" | tr '\n' ' ' | sed 's/ $//')"
done

# load_rules: core plus exactly the detected stack files. Both halves are
# derived from the filesystem, so a rule added to any manifest tomorrow does
# not need this line edited — and a stack file quietly failing to load shows
# up as a count of 0 rather than as a missing key.
manifest_count() {
  yq -o=json -I=0 '.rules' "$1" | jq 'length'
}
poly_rules="$(load_rules "$BASELINE" bash python typescript)"
assert_eq "load_rules tags every rule with the file it came from, and no other" \
  "bash core python typescript" \
  "$(jq -r '[.[].stack] | unique | join(" ")' <<<"$poly_rules")"
assert_eq "...with exactly the rule count each of those four manifests holds" \
  "$(manifest_count "$BASELINE/core.yaml") $(manifest_count "$BASELINE/stacks/bash.yaml") $(manifest_count "$BASELINE/stacks/python.yaml") $(manifest_count "$BASELINE/stacks/typescript.yaml")" \
  "$(for s in core bash python typescript; do
    printf '%s ' "$(jq --arg s "$s" '[.[] | select(.stack == $s)] | length' <<<"$poly_rules")"
  done | sed 's/ $//')"
# ...and nothing from the stack that is not there. Derived the same way, so a
# loader that ignored its arguments and read baseline/stacks/*.yaml would be
# caught here and only here.
assert_eq "...and not one rule from the undetected cloudformation manifest" "0" \
  "$(jq '[.[] | select(.stack == "cloudformation")] | length' <<<"$poly_rules")"

# NO ID COLLIDES ACROSS MANIFESTS, and the question is asked of all five
# rather than of the three loaded above: two stacks that are never detected
# together would still collide the day somebody detects them together.
all_rules="$(load_rules "$BASELINE" bash cloudformation python typescript)"
assert_eq "no rule id is used twice across core and all four stack manifests" "" \
  "$(jq -r '[group_by(.id)[] | select(length > 1) | .[0].id] | join(", ")' <<<"$all_rules")"
assert_exit_code "...and validate_rules accepts the whole tree loaded at once" 0 \
  validate_rules "$all_rules"
# The control. validate_rules has a duplicate-id check of its own, and the
# assertion above is worth nothing unless that check can fire — a
# validate_rules that returned 0 unconditionally would satisfy both lines.
collide="$(jq -c '. + [.[0]]' <<<"$all_rules")"
assert_exit_code "...and rejects the same tree with one id duplicated" 2 \
  validate_rules "$collide"

echo "Testing multi-stack integration — the audit reports every loaded stack"

# Read before any scaffolding, so this is the audit of the fixture as built.
poly_report="$(cached_audit "$poly")"
assert_eq "the audit's own stack list agrees with detect_stacks" "bash,python,typescript" \
  "$(jq -r '.stacks | join(",")' <<<"$poly_report")"
assert_eq "the report carries results from core and from every detected stack" \
  "bash core python typescript" \
  "$(jq -r '[.results[].stack] | unique | join(" ")' <<<"$poly_report")"
# One result per loaded rule, no more and no fewer: a stack whose rules all
# `skip` still appears above, so the counts are what say the manifest was
# really evaluated.
assert_eq "...one result per loaded rule, per stack" \
  "$(for s in core bash python typescript; do
    printf '%s ' "$(jq --arg s "$s" '[.[] | select(.stack == $s)] | length' <<<"$poly_rules")"
  done | sed 's/ $//')" \
  "$(for s in core bash python typescript; do
    printf '%s ' "$(jq --arg s "$s" '[.results[] | select(.stack == $s)] | length' <<<"$poly_report")"
  done | sed 's/ $//')"
# ...and every stack actually reached a VERDICT, rather than contributing a
# column of skips. Without this, deleting the body of a stack manifest's
# checks would leave every assertion above green.
assert_eq "every detected stack contributes at least one pass-or-fail verdict" \
  "yes yes yes yes" \
  "$(for s in core bash python typescript; do
    printf '%s ' "$(jq -r --arg s "$s" '[.results[] | select(.stack == $s and (.status == "pass" or .status == "fail"))] | length | if . > 0 then "yes" else "no" end' <<<"$poly_report")"
  done | sed 's/ $//')"

echo "Testing multi-stack integration — convergence"

# CONVERGENCE IS TWO PASSES, EVERYWHERE, and the reason differs per stack.
# Measured, then asserted per fixture with the reason named, because "two"
# arrived at for the wrong reason is still two.
mono_bash="$(repo_of mono-bash bash)"
mono_cfn="$(repo_of mono-cfn cloudformation)"
mono_ts="$(repo_of mono-ts typescript)"
mono_py="$(repo_of mono-py python)"
# The two brownfield fixtures, scaffolded on exactly the same terms as the six
# greenfield ones so the difference between them is the seed and nothing else.
brown_cfn="$(repo_of brown-cfn cloudformation own_cfnlintrc)"
brown_py="$(repo_of brown-py own_pyproject)"
brown_link="$(repo_of brown-link cloudformation symlinked_cfnlintrc)"

declare -A PASSES=()
for name in bash cfn ts py poly poly4 browncfn brownpy brownlink; do
  case "$name" in
    bash) dir="$mono_bash" ;;
    cfn) dir="$mono_cfn" ;;
    ts) dir="$mono_ts" ;;
    py) dir="$mono_py" ;;
    poly) dir="$poly" ;;
    poly4) dir="$poly4" ;;
    browncfn) dir="$brown_cfn" ;;
    brownpy) dir="$brown_py" ;;
    brownlink) dir="$brown_link" ;;
  esac
  PASSES["$name"]="$(converge "$name" "$dir")"
done
cache_reset

assert_eq "every stack alone, and both polyglot fixtures, converge in two ccg-apply passes" \
  "2 2 2 2 2 2" \
  "${PASSES[bash]} ${PASSES[cfn]} ${PASSES[ts]} ${PASSES[py]} ${PASSES[poly]} ${PASSES[poly4]}"
# ...and so do the two brownfield fixtures, which is worth measuring rather
# than assuming: converge() stops when no failing rule has a REACHABLE remedy,
# and a repository whose copy_asset destinations already exist reaches that
# state with `required` rules still red. Two, not one, because the
# CloudFormation remedy still writes a *.sh on pass one and still loads the
# whole bash manifest for pass two.
assert_eq "...and so do all three brownfield fixtures, in two passes and not one" "2 2 2" \
  "${PASSES[browncfn]} ${PASSES[brownpy]} ${PASSES[brownlink]}"

# THE PROBE BEFORE THE CLAIM IT CARRIES. tree_hash is the sole empirical
# backstop for the convergence proof below, and it had no control: replacing
# its whole body with `printf 'constant'` left this file green, so "a third
# pass writes nothing at all" passed for a reason other than the one it names.
# Both directions a remedy can move a tree — an edited file and an added one —
# because a hash over a FIXED file list would see the first and miss the
# second, and the pass being probed writes new files.
th_control="$WORK/tree-hash-control"
mkdir -p "$th_control/sub"
printf 'a\n' >"$th_control/sub/f"
th_base="$(tree_hash "$th_control")"
printf 'b\n' >>"$th_control/sub/f"
th_edited="$(tree_hash "$th_control")"
printf 'c\n' >"$th_control/sub/g"
th_added="$(tree_hash "$th_control")"
assert_eq "tree_hash sees a file's contents change, and a file being added" \
  "differs differs" \
  "$([ "$th_base" = "$th_edited" ] && echo same || echo differs) $([ "$th_edited" = "$th_added" ] && echo same || echo differs)"
# ...and it reads an untouched tree as unchanged, or "differs differs" above is
# satisfied by a probe that never reports `same` at all — which is the other
# way to pass this pair for the wrong reason.
assert_eq "...and reads an untouched tree as unchanged" "same" \
  "$([ "$th_added" = "$(tree_hash "$th_control")" ] && echo same || echo differs)"

# The empirical form of the same claim, on the hardest fixture. converge()
# stops on a proof — no failing rule has a remedy left to apply — and this is
# the check that the proof matches reality: one more real pass over the
# four-stack repository must not move a byte.
before_extra="$(tree_hash "$poly4")"
"$APPLY" --repo "$poly4" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null 2>&1 || true
assert_eq "a third pass over the four-stack repository writes nothing at all" "same" \
  "$([ "$before_extra" = "$(tree_hash "$poly4")" ] && echo same || echo differs)"

# WHY the second pass exists, per fixture, so that "2" cannot be satisfied by
# a second pass doing something else. Each list is the set of rules that were
# failing after one pass and passing after two, and each is a rule the first
# pass could not have reached: three of them are gated on a file core's own
# remedies create, and the CloudFormation one is a whole manifest that did not
# load until the first pass wrote a *.sh.
assert_eq "bash needs a second pass for the .editorconfig section core's first pass created" \
  "bash.editorconfig-sh" "$(fixed_by_pass_two bash)"
assert_eq "cloudformation needs one because its remedy writes a *.sh, which loads the bash manifest" \
  "bash.ci-job bash.editorconfig-sh bash.lint-script bash.precommit-hook bash.semgrep-config" \
  "$(fixed_by_pass_two cfn)"
assert_eq "typescript needs one for the dependabot file core's first pass created" \
  "ts.dependabot" "$(fixed_by_pass_two ts)"
assert_eq "python needs one for the same reason" \
  "py.dependabot" "$(fixed_by_pass_two py)"
assert_eq "the polyglot needs one for the union of those reasons, and no more" \
  "bash.editorconfig-sh py.dependabot ts.dependabot" "$(fixed_by_pass_two poly)"
# The brownfield pair, on the same terms. The cloudformation one needs its
# second pass for the same reason its greenfield twin does — the *.sh the remedy
# wrote loads the bash manifest — and `cfn.lintrc` is conspicuously NOT in the
# list, because no pass clears it. The Python one needs one for the dependabot
# file core's first pass created, exactly like the greenfield fixture.
assert_eq "the brownfield cloudformation fixture's second pass clears the bash manifest, and not cfn.lintrc" \
  "bash.ci-job bash.editorconfig-sh bash.lint-script bash.precommit-hook bash.semgrep-config" \
  "$(fixed_by_pass_two browncfn)"
assert_eq "the brownfield python fixture's second pass clears the dependabot merge" \
  "py.dependabot" "$(fixed_by_pass_two brownpy)"
# ...and the first pass really did leave work behind, or every line above is
# comparing two empty sets. The cloudformation fixture is the extreme case:
# five rules from a manifest that was not even loaded on pass one.
assert_eq "the first pass left a non-empty failing set on every fixture" \
  "yes yes yes yes yes yes yes" \
  "$(for n in bash cfn ts py poly browncfn brownpy; do
    printf '%s ' "$([ -n "$(failing_after "$n" 1)" ] && echo yes || echo no)"
  done | sed 's/ $//')"

echo "Testing multi-stack integration — composed remedies"

# The three merges landed in ONE file, on top of core's. `repo: local` is the
# only spelling pre-commit has for a hook that runs a script out of the
# repository, so bash and cloudformation land on the SAME element and must be
# merged into it rather than beside it.
readonly PC4="$poly4/.pre-commit-config.yaml"
readonly DEP4="$poly4/.github/dependabot.yml"

assert_eq "the composed pre-commit config carries core's hooks and every stack's" \
  "pre-commit-hooks gitleaks local ruff-pre-commit" \
  "$(yq -o=json '.' "$PC4" | jq -r '[.repos[].repo | sub("^.*/"; "")] | join(" ")')"
assert_eq "...with bash and cloudformation merged INTO the one local element, not beside it" \
  "1 lint-bash lint-cfn" \
  "$(yq -o=json '.' "$PC4" | jq -r '[.repos[] | select(.repo == "local")] | length') $(yq -o=json '.' "$PC4" | jq -r '[.repos[] | select(.repo == "local") | .hooks[].id] | sort | join(" ")')"
assert_eq "...and core's own five hooks are untouched underneath" \
  "check-executables-have-shebangs check-json check-yaml end-of-file-fixer trailing-whitespace" \
  "$(yq -o=json '.' "$PC4" | jq -r '[.repos[] | select(.repo | test("pre-commit-hooks$")) | .hooks[].id] | sort | join(" ")')"
assert_eq "the composed dependabot config carries core's two ecosystems and both stacks'" \
  "github-actions npm pre-commit uv" \
  "$(yq -o=json '.' "$DEP4" | jq -r '[.updates[]["package-ecosystem"]] | sort | join(" ")')"
# Both files are still the documents they were, not fragments that replaced
# them: the top-level key a fragment is forbidden to carry is still there, and
# so is the comment core wrote.
assert_eq "both merged files keep the top-level keys and comments core wrote" \
  "2 yes yes" \
  "$(yq -r '.version' "$DEP4") $(grep -q '^# Two ecosystems, because this baseline pins' "$DEP4" && echo yes || echo no) $(grep -qF 'is a full commit SHA, not a tag' "$PC4" && echo yes || echo no)"
# ...and both still parse, which nothing above establishes: every read here
# goes through yq, so a file yq cannot read would have produced empty strings
# rather than a failure.
assert_exit_code "the composed pre-commit config is still readable YAML" 0 \
  yq -e '.repos | length > 0' "$PC4"
assert_exit_code "the composed dependabot config is still readable YAML" 0 \
  yq -e '.updates | length > 0' "$DEP4"

echo "Testing multi-stack integration — no duplicates, and the detectors that would say so"

# THE DUPLICATE DETECTORS. Every "no duplicates" assertion in this section is
# worth exactly what these two functions can see, so each is negative-
# controlled below against a file with a duplicate planted in it. Without the
# controls, `printf ''` satisfies every one of them.
pc_duplicates() { # <file> → duplicated repo urls and duplicated hook ids, or ""
  yq -o=json '.' "$1" | jq -r '
    ([.repos[].repo] | group_by(.) | map(select(length > 1) | .[0]))
    + ([.repos[] | ((.hooks // []) | group_by(.id) | map(select(length > 1) | .[0].id))] | add // [])
    | sort | join(" ")'
}
dep_duplicates() { # <file> → duplicated package-ecosystem values, or ""
  yq -o=json '.' "$1" |
    jq -r '[.updates[]["package-ecosystem"]] | group_by(.) | map(select(length > 1) | .[0]) | sort | join(" ")'
}
assert_eq "the composed pre-commit config has no duplicate repo and no duplicate hook id" "" \
  "$(pc_duplicates "$PC4")"
assert_eq "the composed dependabot config has no duplicate ecosystem" "" \
  "$(dep_duplicates "$DEP4")"

# The controls. Each plants exactly the duplicate a broken `append_unique`
# would produce — a second `repo: local` element, a repeated hook id inside
# the one that is there, and a second `uv` ecosystem — and the detector must
# name it. A `yq '.repos += [...]'` is precisely what append_unique must not
# degenerate into.
dup_pc_repo="$WORK/dup-pc-repo.yaml"
yq -o=json '.' "$PC4" | jq '.repos += [{repo: "local", hooks: [{id: "lint-bash"}]}]' |
  yq -P '.' >"$dup_pc_repo"
dup_pc_hook="$WORK/dup-pc-hook.yaml"
yq -o=json '.' "$PC4" |
  jq '(.repos[] | select(.repo == "local") | .hooks) += [{id: "lint-cfn"}]' |
  yq -P '.' >"$dup_pc_hook"
dup_dep="$WORK/dup-dep.yml"
yq -o=json '.' "$DEP4" | jq '.updates += [{"package-ecosystem": "uv", directory: "/"}]' |
  yq -P '.' >"$dup_dep"
assert_eq "a planted duplicate repo element is named by the detector" "local" \
  "$(pc_duplicates "$dup_pc_repo")"
assert_eq "a planted duplicate hook id inside one element is named too" "lint-cfn" \
  "$(pc_duplicates "$dup_pc_hook")"
assert_eq "a planted duplicate ecosystem is named by the dependabot detector" "uv" \
  "$(dep_duplicates "$dup_dep")"

echo "Testing multi-stack integration — idempotence of the composed merges"

# THE LIVE IDEMPOTENCE ASSERTION. A second `ccg-apply` over a converged repo
# runs no merge at all — the rules pass, so their remedies are never
# reached — which makes "run it twice and diff" a vacuous test of the merge
# itself. So every merge_asset rule in every stack manifest is re-applied
# DIRECTLY, twice, onto the already-composed files, and the file must come
# back byte for byte identical each time.
merge_rules_of() { # <manifest> → one compact rule JSON per line, merge_asset only
  yq -o=json -I=0 '[.rules[] | select(.remedy.type == "merge_asset")]' "$1" |
    jq -c '.[]'
}
merge_total=0
merge_ids=""
for manifest in "$BASELINE"/stacks/*.yaml; do
  while IFS= read -r rule; do
    [ -n "$rule" ] || continue
    id="$(jq -r '.id' <<<"$rule")"
    dest="$(jq -r '.remedy.dest' <<<"$rule")"
    merge_total=$((merge_total + 1))
    merge_ids="$merge_ids $id"
    before="$(sha256sum "$poly4/$dest" | cut -d' ' -f1)"
    rc1=0
    apply_remedy "$rule" "$poly4" "$ASSETS" 0 >/dev/null 2>&1 || rc1=$?
    once="$(sha256sum "$poly4/$dest" | cut -d' ' -f1)"
    rc2=0
    apply_remedy "$rule" "$poly4" "$ASSETS" 0 >/dev/null 2>&1 || rc2=$?
    twice="$(sha256sum "$poly4/$dest" | cut -d' ' -f1)"
    assert_eq "re-applying $id to the composed $dest succeeds twice and changes nothing" \
      "0 0 same same" \
      "$rc1 $rc2 $([ "$before" = "$once" ] && echo same || echo differs) $([ "$once" = "$twice" ] && echo same || echo differs)"
  done < <(merge_rules_of "$manifest")
done
# ...and the loop really walked every merge rule there is. An empty glob, a
# manifest that stopped declaring one, or a `continue` swallowing the body
# would leave the block above asserting nothing at all.
assert_eq "every merge_asset rule in every stack manifest was re-applied" \
  "$(yq -o=json '[.rules[] | select(.remedy.type == "merge_asset") | .id]' "$BASELINE"/stacks/*.yaml |
    jq -s -r 'add | sort | join(" ")')" \
  "$(printf '%s' "$merge_ids" | tr ' ' '\n' | sort | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
# Six rules over three destinations, and the third destination is the one
# worth naming: ts.publish-provenance merges into package.json, which is JSON
# rather than YAML, so this loop also exercises the jq half of the merge
# engine. The two SHARED destinations are the interesting ones — three stacks
# into .pre-commit-config.yaml, two into .github/dependabot.yml — and both
# counts are pinned so a stack dropping its composition point is visible.
merge_dests="$(yq -o=json '[.rules[] | select(.remedy.type == "merge_asset") | .remedy.dest]' \
  "$BASELINE"/stacks/*.yaml | jq -s -r 'add')"
assert_eq "...which is six rules over three destinations, two of them shared" "6 3 2" \
  "$merge_total $(jq -r 'unique | length' <<<"$merge_dests") $(jq -r '[group_by(.)[] | select(length > 1)] | length' <<<"$merge_dests")"
# And the composed files still hold no duplicate after four extra merges, read
# by the same negative-controlled detectors.
assert_eq "the composed files still hold no duplicate after the re-application" " " \
  "$(pc_duplicates "$PC4") $(dep_duplicates "$DEP4")"

# ORDER-INDEPENDENCE. The three pre-commit merges are applied to a fresh copy
# of core's config in reverse order; the content must be the same set. If
# `append_unique` were sensitive to which stack got there first — which is
# exactly what the "merge into the matched element" rule exists to prevent —
# this is where it would show.
reverse="$WORK/reverse-order"
mkdir -p "$reverse"
cp "$ASSETS/core/pre-commit-config.yaml" "$reverse/.pre-commit-config.yaml"
for id in py.precommit-hook cfn.precommit-hook bash.precommit-hook; do
  manifest="$BASELINE/stacks/$(printf '%s' "${id%%.*}" |
    sed -e 's/^py$/python/' -e 's/^cfn$/cloudformation/').yaml"
  rule="$(id="$id" yq -o=json -I=0 '.rules[] | select(.id == strenv(id))' "$manifest")"
  apply_remedy "$rule" "$reverse" "$ASSETS" 0 >/dev/null 2>&1 || true
done
assert_eq "merging the three pre-commit fragments in reverse order yields the same content" \
  "$(yq -o=json '.' "$PC4" | jq -r '[.repos[].repo] | sort | join(" ")')|$(yq -o=json '.' "$PC4" | jq -r '[.repos[] | select(.repo == "local") | .hooks[].id] | sort | join(" ")')" \
  "$(yq -o=json '.' "$reverse/.pre-commit-config.yaml" | jq -r '[.repos[].repo] | sort | join(" ")')|$(yq -o=json '.' "$reverse/.pre-commit-config.yaml" | jq -r '[.repos[] | select(.repo == "local") | .hooks[].id] | sort | join(" ")')"
assert_eq "...and no duplicate in the reverse-order result either" "" \
  "$(pc_duplicates "$reverse/.pre-commit-config.yaml")"

echo "Testing multi-stack integration — scaffold to green"

# THE RESTING STATE of every fixture, after convergence. Two assertions per
# fixture, and the second is the one that matters: a remaining `required`
# failure is only acceptable if `ccg-apply` genuinely cannot clear it, which
# means `remedy_available: false` AND a detail that says something.
resting_required() { # <dir> → the ids of the required rules still failing
  cached_audit "$1" |
    jq -r '[.results[] | select(.severity == "required" and .status == "fail") | .id] | sort | join(" ")'
}
resting_dishonest() { # <dir> → required failures that claim a remedy, or have no detail
  cached_audit "$1" | jq -r '
    [.results[]
     | select(.severity == "required" and .status == "fail")
     | select(.remedy_available or ((.detail // "") == ""))
     | .id] | join(" ")'
}
readonly GREENFIELD=("$mono_bash" "$mono_cfn" "$mono_ts" "$mono_py" "$poly" "$poly4")
readonly BROWNFIELD=("$brown_cfn" "$brown_py" "$brown_link")

assert_eq "greenfield bash, cloudformation and python reach zero required failures" "  " \
  "$(resting_required "$mono_bash") $(resting_required "$mono_cfn") $(resting_required "$mono_py")"
assert_eq "greenfield typescript rests at one, and it is ts.test-runner" "ts.test-runner" \
  "$(resting_required "$mono_ts")"
assert_eq "the three-stack polyglot inherits exactly that one" "ts.test-runner" \
  "$(resting_required "$poly")"
assert_eq "...and so does the four-stack one, so no stack breaks another" "ts.test-runner" \
  "$(resting_required "$poly4")"

# THE RESTING STATE OF A REPOSITORY THAT BROUGHT ITS OWN FILE, which is a
# different and larger number, and the reason differs between the two fixtures.
#
# cfn.lintrc: `copy_asset` never overwrites, so the remedy is INERT — it prints
# skip and writes nothing, on this pass and on every future one. `--force` is
# the only thing that clears it.
#
# py.ruff-config and py.test-runner: both are satisfied by py.pyproject's
# whole-file copy_asset on a greenfield repository, and neither has a remedy of
# its own that can write into a `pyproject.toml` that already exists —
# merge_asset cannot write TOML on the yq CI pins, which assets/python/
# pyproject.toml states, so their remedies are `manual` and honestly so.
#
# The two are NOT the same defect. Python's is an artefact of the ecosystem's
# file format; CloudFormation's was an engine defect, and this fixture is what
# pins the fix.
assert_eq "a cloudformation repo that brought its own .cfnlintrc rests at that one rule" \
  "cfn.lintrc" "$(resting_required "$brown_cfn")"
assert_eq "a python repo that brought its own pyproject.toml rests at two, not zero" \
  "py.ruff-config py.test-runner" "$(resting_required "$brown_py")"
# The third brownfield shape: the destination is a DANGLING SYMLINK. Same
# resting rule as $brown_cfn and a different guard behind it — `-e` is false for
# a dangling link, so the never-overwrite check cannot see this at all, and
# copy_asset's symlink refusal is what makes the remedy unreachable.
assert_eq "a cloudformation repo whose .cfnlintrc is a dangling symlink rests at the same one rule" \
  "cfn.lintrc" "$(resting_required "$brown_link")"
# ...and the same stack seeded the greenfield way rests at zero, which is what
# makes the line above a statement about the repository rather than the stack.
assert_eq "...and the same python stack seeded with a *.py rests at zero, so the seed is the difference" \
  "" "$(resting_required "$mono_py")"

# The honesty half, over every fixture at once. A required failure carrying
# `remedy_available: true` after convergence would mean ccg-apply declined to
# run a remedy it says it has.
assert_eq "no remaining required failure claims an unattended remedy or an empty detail" \
  "        " \
  "$(for d in "${GREENFIELD[@]}" "${BROWNFIELD[@]}"; do
    printf '%s ' "$(resting_dishonest "$d")"
  done | sed 's/ $//')"

# THE HONESTY PROBE'S TWO CONTROLS, one per direction, because its expected
# value is empty on every fixture above and an empty expectation proves nothing
# on its own.
#
# Direction one, which is the one that already existed: a repository BEFORE any
# remedy has run, where required failures with working remedies are normal.
fresh_ts="$(repo_of fresh-ts typescript)"
assert_eq "the honesty probe does report required failures that do have a remedy" "yes" \
  "$([ -n "$(resting_dishonest "$fresh_ts")" ] && echo yes || echo no)"
# Direction two, which is the one the six greenfield fixtures could not
# exercise and which the final review found open: a remedy that will NEVER run,
# because its destination is already there. The probe reads `remedy_available`,
# and until that field answered reachability rather than the manifest's
# `remedy.type`, cfn.lintrc on $brown_cfn came back `true` — a `required` rule
# at rest, claiming an unattended fix, five passes running.
#
# The control is the OLD predicate, spelled out here, applied to the same
# converged fixture: it selects cfn.lintrc and the current one does not.
manifest_only_dishonest() { # <dir> → required failures whose remedy type is merely not "manual"
  cached_audit "$1" | jq -r '
    [.results[]
     | select(.severity == "required" and .status == "fail")
     | select(((.remedy // null) != null) and .remedy.type != "manual")
     | .id] | sort | join(" ")'
}
assert_eq "the pre-existing-destination fixture is exactly what the old manifest-only rule got wrong" \
  "cfn.lintrc " \
  "$(manifest_only_dishonest "$brown_cfn") $(resting_dishonest "$brown_cfn")"
# ...and the field really is reachability: the same rule, on the same manifest,
# reports `true` on a repository that has no `.cfnlintrc` and `false` on one
# that has. Read from two fixtures rather than by re-deriving the predicate, so
# a `remedy_available` hard-coded either way fails one of the two.
assert_eq "remedy_available follows the destination, not the manifest's remedy type" \
  "copy_asset false copy_asset true" \
  "$(cached_audit "$brown_cfn" | jq -r '.results[] | select(.id == "cfn.lintrc") | "\(.remedy.type) \(.remedy_available)"') $(cached_audit "$(repo_of fresh-cfn cloudformation)" | jq -r '.results[] | select(.id == "cfn.lintrc") | "\(.remedy.type) \(.remedy_available)"')"

# ts.test-runner is `required` with a `manual` remedy, and that is the single
# rule a GREENFIELD scaffold cannot clear. Pinned by name and by shape,
# because promoting or demoting anything nearby changes the headline claim in
# README.md.
assert_eq "ts.test-runner is required, its remedy is manual, and no asset satisfies it" \
  "required manual false" \
  "$(id=ts.test-runner yq -r '.rules[] | select(.id == strenv(id)) | .severity' "$BASELINE/stacks/typescript.yaml") $(id=ts.test-runner yq -r '.rules[] | select(.id == strenv(id)) | .remedy.type' "$BASELINE/stacks/typescript.yaml") $(cached_audit "$mono_ts" | jq -r '.results[] | select(.id == "ts.test-runner") | .remedy_available')"
# ...and on a greenfield fixture it is the only one, derived from every fixture
# rather than asserted about one.
assert_eq "no other required rule survives convergence on any greenfield fixture" "ts.test-runner" \
  "$(for d in "${GREENFIELD[@]}"; do resting_required "$d"; done |
    tr ' ' '\n' | sort -u | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
# THE CORRECTED UNIVERSAL. Restricted to greenfield above, because it is false
# of a repository that brings its own files and the six greenfield fixtures
# were the only evidence for it. Over every fixture here the set is four, and
# the three additions are all `copy_asset`-never-overwrites rules — which is
# the sentence README.md now carries.
assert_eq "over every fixture, greenfield and brownfield, the surviving set is these four" \
  "cfn.lintrc py.ruff-config py.test-runner ts.test-runner" \
  "$(for d in "${GREENFIELD[@]}" "${BROWNFIELD[@]}"; do resting_required "$d"; done |
    tr ' ' '\n' | sort -u | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
# ...and `--force` is what clears the one of those four that an engine flag can
# clear, which is the claim references/quality.md used to deny. Measured on a
# COPY, so the fixture the assertions above read stays as it was.
force_cfn="$WORK/brown-cfn-forced"
cp -r "$brown_cfn" "$force_cfn"
"$APPLY" --repo "$force_cfn" --baseline "$BASELINE" --assets "$ASSETS" --offline \
  --force >/dev/null 2>&1 || true
assert_eq "ccg-apply --force rewrites the stuck .cfnlintrc and the rule goes green" \
  "fail pass" \
  "$(cached_audit "$brown_cfn" | jq -r '.results[] | select(.id == "cfn.lintrc") | .status') $(cached_audit "$force_cfn" | jq -r '.results[] | select(.id == "cfn.lintrc") | .status')"
# ...and a plain re-run does not, or the line above is measuring a repository
# that would have gone green anyway.
plain_cfn="$WORK/brown-cfn-plain"
cp -r "$brown_cfn" "$plain_cfn"
"$APPLY" --repo "$plain_cfn" --baseline "$BASELINE" --assets "$ASSETS" --offline \
  >/dev/null 2>&1 || true
assert_eq "...and a plain re-run leaves it byte-for-byte as the repository wrote it" \
  "fail same" \
  "$(cached_audit "$plain_cfn" | jq -r '.results[] | select(.id == "cfn.lintrc") | .status') $(cmp -s "$brown_cfn/.cfnlintrc" "$plain_cfn/.cfnlintrc" && echo same || echo differs)"

# ...and `--force` is NOT what clears the symlink shape, which is the whole
# reason it needs a guard of its own rather than sharing never-overwrite's.
# copy_asset refuses a symlinked dest whether or not --force was passed, so a
# forced pass over $brown_link leaves the rule red and the link in place, and
# the refusal names the symlink.
force_link="$WORK/brown-link-forced"
cp -a "$brown_link" "$force_link"
force_link_out="$("$APPLY" --repo "$force_link" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline --force 2>&1 || true)"
assert_eq "ccg-apply --force does NOT clear a symlinked .cfnlintrc, and says why" \
  "fail link yes" \
  "$(cached_audit "$force_link" | jq -r '.results[] | select(.id == "cfn.lintrc") | .status') $([ -L "$force_link/.cfnlintrc" ] && echo link || echo file) $(grep -qF 'refusing to write through a symlink: .cfnlintrc' <<<"$force_link_out" && echo yes || echo no)"
# THE ASSERTION THAT PLACES THE -L CHECK, and the only one that can tell the two
# guards apart. Under CCG_FORCE the never-overwrite guard lifts and the
# pre-existing-destination fixture reports a reachable remedy again; the symlink
# refusal does not lift, so that fixture must still report false. Moving the -L
# check after the CCG_FORCE conjunct — the plausible way to write it — passes
# every other assertion here and fails this one.
#
# Run through $AUDIT directly rather than cached_audit: the cache key is
# (repo, args) and does not include the environment, so a cached read would
# serve the un-forced entry these fixtures already have.
forced_reach() { # <dir> → cfn.lintrc's remedy_available under CCG_FORCE=1
  CCG_FORCE=1 "$AUDIT" --repo "$1" --baseline "$BASELINE" --offline --format json 2>/dev/null |
    jq -r '.results[] | select(.id == "cfn.lintrc") | .remedy_available' || true
}
assert_eq "--force makes the never-overwrite guard reachable again, and never the symlink refusal" \
  "true false" \
  "$(forced_reach "$brown_cfn") $(forced_reach "$brown_link")"
# ...and a LIVE symlink is refused too, so the guard is about the symlink and
# not about the target being absent. `-e` is true here, which means the
# never-overwrite guard would also catch it — this is the reading that would
# stay green if -L were dropped entirely, so it is asserted alongside the
# dangling case rather than instead of it.
live_link="$WORK/live-link-cfn"
mkdir -p "$live_link/cloudformation"
git -C "$live_link" init -q
printf 'AWSTemplateFormatVersion: "2010-09-09"\nResources: {}\n' \
  >"$live_link/cloudformation/vpc.yaml"
printf 'ignore_checks:\n  - W3011\n' >"$live_link/cfnlintrc.shared"
ln -s cfnlintrc.shared "$live_link/.cfnlintrc"
assert_eq "a live symlinked .cfnlintrc is unreachable too, and forcing does not change it" \
  "fail false false" \
  "$(cached_audit "$live_link" | jq -r '.results[] | select(.id == "cfn.lintrc") | "\(.status) \(.remedy_available)"') $(forced_reach "$live_link")"

# The recommended residue, per fixture, so a stack that starts leaving new
# findings behind has to say so here. These are the four core placeholders
# every scaffold leaves, plus each stack's own.
resting_recommended() {
  cached_audit "$1" |
    jq -r '[.results[] | select(.severity == "recommended" and .status == "fail") | .id] | sort | join(" ")'
}
readonly CORE_RESIDUE=(
  agent.claude-md-not-placeholder docs.license docs.readme-not-placeholder
  docs.security-policy-configured
)
assert_eq "the bash resting state is core's four placeholders plus its self-test" \
  "$(sorted "${CORE_RESIDUE[@]}" bash.lint-script-self-test)" \
  "$(resting_recommended "$mono_bash")"
assert_eq "the cloudformation resting state adds both self-tests, because it is a bash repo too" \
  "$(sorted "${CORE_RESIDUE[@]}" bash.lint-script-self-test cfn.lint-script-self-test)" \
  "$(resting_recommended "$mono_cfn")"
assert_eq "the typescript resting state adds the two package.json rules no asset can write" \
  "$(sorted "${CORE_RESIDUE[@]}" ts.exports-field ts.files-allowlist)" \
  "$(resting_recommended "$mono_ts")"
assert_eq "the python resting state adds the lockfile and the scaffolded package name" \
  "$(sorted "${CORE_RESIDUE[@]}" py.lockfile py.name-not-placeholder)" \
  "$(resting_recommended "$mono_py")"
assert_eq "the polyglot resting state is the union of its stacks', and nothing new" \
  "$(sorted "${CORE_RESIDUE[@]}" bash.lint-script-self-test py.lockfile \
    py.name-not-placeholder ts.exports-field ts.files-allowlist)" \
  "$(resting_recommended "$poly")"
# The brownfield pair, on the same terms. The cloudformation one is IDENTICAL
# to its greenfield twin — the file it brought only moves a `required` rule —
# and the Python one is where the difference shows: three mypy and
# requires-python findings that py.pyproject's whole-file copy cleared on the
# greenfield fixture, and no py.name-not-placeholder, because the name in the
# repository's own pyproject.toml is not the scaffold's placeholder.
assert_eq "the brownfield cloudformation resting recommended set matches its greenfield twin" \
  "$(resting_recommended "$mono_cfn")" "$(resting_recommended "$brown_cfn")"
assert_eq "...and so does the symlinked one, so only the required rule moved" \
  "$(resting_recommended "$mono_cfn")" "$(resting_recommended "$brown_link")"
assert_eq "the brownfield python resting state adds the three findings the scaffold's own file cleared" \
  "$(sorted "${CORE_RESIDUE[@]}" py.lockfile py.mypy-config py.mypy-strict py.requires-python)" \
  "$(resting_recommended "$brown_py")"
# ...and core's four are really core's, rather than four ids that happen to be
# in every list above: measured on a repository with no stack at all.
core_only="$(repo_of core-only)"
core_passes="$(converge core-only "$core_only")"
assert_eq "core's four placeholder findings are what a stackless scaffold rests at" \
  "$(sorted "${CORE_RESIDUE[@]}")" "$(resting_recommended "$core_only")"
# ...and a stackless repository is the one case that DOES converge in a single
# pass, which is what makes "two" a statement about the stacks rather than
# about ccg-apply.
assert_eq "a repository with no stack converges in one pass, unlike every stack" "1 0" \
  "$core_passes $(cached_audit "$core_only" | jq -r '.score.required.fail')"

# ccg-apply SAYS "run me again", and only when there was something to apply.
# Both directions on one repository, because the note is only meaningful if
# a converged repository does not get it.
hint_repo="$(repo_of hint-repo)"
hint_first="$("$APPLY" --repo "$hint_repo" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline 2>&1 || true)"
hint_second="$("$APPLY" --repo "$hint_repo" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline 2>&1 || true)"
assert_eq "a productive ccg-apply pass tells the operator to run it again" "yes no" \
  "$(grep -q 'run ccg-apply again' <<<"$hint_first" && echo yes || echo no) $(grep -q 'run ccg-apply again' <<<"$hint_second" && echo yes || echo no)"
# ...and the second pass really was the converged one, or "no" above is just
# a pass that crashed before printing anything.
assert_eq "...and the pass that stays quiet is the one that re-audited cleanly" "yes" \
  "$(grep -q 'Re-auditing' <<<"$hint_second" && echo yes || echo no)"

# THE THIRD STATE THAT NOTE HAS, and the one that made it an actively false
# instruction: a repository with `required` rules still FAILING and no remedy
# that can reach them. Both fixtures above are converged-and-green or
# has-work-to-do; this one is stuck. "Run ccg-apply again" was printed on every
# one of five consecutive passes over exactly this repository, each of which
# wrote nothing.
# On a COPY, so the fixture every assertion above reads is not touched and no
# cached report of it can go stale.
stuck_cfn="$WORK/brown-cfn-stuck"
cp -r "$brown_cfn" "$stuck_cfn"
stuck_out="$("$APPLY" --repo "$stuck_cfn" --baseline "$BASELINE" --assets "$ASSETS" \
  --offline 2>&1 || true)"
assert_eq "a pass whose only remaining remedies are inert does not tell the operator to run it again" \
  "no yes" \
  "$(grep -q 'run ccg-apply again' <<<"$stuck_out" && echo yes || echo no) $(grep -q 'Re-auditing' <<<"$stuck_out" && echo yes || echo no)"
# ...and it really was stuck rather than clean: a `required` rule is still red,
# and the remedy it declined to run said why.
assert_eq "...on a pass that still reports a required failure, and says why it declined" \
  "yes yes" \
  "$(grep -qE 'required: +[0-9]+ pass, 1 fail' <<<"$stuck_out" && echo yes || echo no) $(grep -qF 'skip .cfnlintrc (already exists, and copy_asset never overwrites' <<<"$stuck_out" && echo yes || echo no)"

echo "Testing multi-stack integration — detection precision with four stacks"

# A VENDORED node_modules CARRYING EVERY OTHER STACK'S MARKER. Plan 1 tests the
# prune list; it has never been tested against four stacks at once, and the
# failure it prevents is a Node repo being told to install cfn-lint because one
# dependency ships a template.
vendored="$WORK/vendored"
mkdir -p "$vendored/node_modules/dep/cloudformation"
seed_typescript "$vendored"
printf 'def main() -> None:\n    pass\n' >"$vendored/node_modules/dep/setup.py"
printf '#!/usr/bin/env bash\necho\n' >"$vendored/node_modules/dep/install.sh"
printf 'AWSTemplateFormatVersion: "2010-09-09"\nResources: {}\n' \
  >"$vendored/node_modules/dep/cloudformation/t.yaml"
assert_eq "a vendored node_modules full of other stacks' markers detects typescript alone" \
  "typescript" "$(detect_stacks "$vendored" | tr '\n' ' ' | sed 's/ $//')"
# ...and the marker files really are there, so the line above is not passing
# because a `cp` silently did nothing.
assert_eq "...and the vendored markers exist to have been pruned" "3" \
  "$(find "$vendored/node_modules" -type f \( -name '*.py' -o -name '*.sh' -o -name '*.yaml' \) | wc -l)"

# EVERY pruned directory, each holding a Python and a Bash marker, and nothing
# at the root. `node_modules` alone was the only one any fixture covered.
pruned="$WORK/pruned"
for d in node_modules vendor .venv dist build; do
  mkdir -p "$pruned/$d/x"
  printf 'def main() -> None:\n    pass\n' >"$pruned/$d/x/m.py"
  printf '#!/usr/bin/env bash\necho\n' >"$pruned/$d/x/s.sh"
done
assert_eq "all five always-pruned directories are pruned, not just node_modules" "" \
  "$(detect_stacks "$pruned" | tr '\n' ' ' | sed 's/ $//')"
# The control: the same tree under a directory that is NOT on the prune list
# must detect both stacks, or the assertion above is satisfied by a detector
# that finds nothing anywhere.
unpruned="$WORK/unpruned"
mkdir -p "$unpruned/samples/x"
printf 'def main() -> None:\n    pass\n' >"$unpruned/samples/x/m.py"
printf '#!/usr/bin/env bash\necho\n' >"$unpruned/samples/x/s.sh"
assert_eq "...and the same files under an unpruned directory do detect both stacks" \
  "bash python" "$(detect_stacks "$unpruned" | tr '\n' ' ' | sed 's/ $//')"

# .ccgignore AGAINST ALL FOUR STACKS AT ONCE. The root package.json is
# deliberately outside the ignored subtree: it is what makes the "before"
# reading four rather than three, and it is what proves .ccgignore suppresses
# the subtree rather than switching detection off.
ignored="$WORK/ccgignored"
mkdir -p "$ignored/examples/cloudformation"
seed_typescript "$ignored"
printf 'def main() -> None:\n    pass\n' >"$ignored/examples/m.py"
printf '#!/usr/bin/env bash\necho\n' >"$ignored/examples/d.sh"
printf 'AWSTemplateFormatVersion: "2010-09-09"\nResources: {}\n' \
  >"$ignored/examples/cloudformation/t.yaml"
assert_eq "four stacks are detected from an examples/ tree with no .ccgignore" \
  "bash cloudformation python typescript" \
  "$(detect_stacks "$ignored" | tr '\n' ' ' | sed 's/ $//')"
printf '# fixture data\nexamples/\n' >"$ignored/.ccgignore"
assert_eq "...and one .ccgignore entry suppresses three of them, leaving the root package.json" \
  "typescript" "$(detect_stacks "$ignored" | tr '\n' ' ' | sed 's/ $//')"

# THE ONE DETECTION PATH .ccgignore COULD NOT SUPPRESS, found by this file and
# fixed in bin/lib/detect.sh: _ccg_is_cloudformation short-circuits on a root
# `cloudformation/` or `infrastructure/` directory, and that test used to run
# before the ignore list was read. Both directories, both directions.
for dir in cloudformation infrastructure; do
  cfn_dir="$WORK/cfndir-$dir"
  mkdir -p "$cfn_dir/$dir"
  printf 'notes\n' >"$cfn_dir/$dir/README.txt"
  assert_eq "a root $dir/ directory detects cloudformation on its own" \
    "cloudformation" "$(detect_stacks "$cfn_dir" | tr '\n' ' ' | sed 's/ $//')"
  printf '%s\n' "$dir" >"$cfn_dir/.ccgignore"
  assert_eq "...and .ccgignore suppresses it, which it could not before this file" \
    "" "$(detect_stacks "$cfn_dir" | tr '\n' ' ' | sed 's/ $//')"
  # The control: an unrelated entry must not suppress it, or the line above is
  # satisfied by a .ccgignore that disables the directory test outright.
  printf 'something-else\n' >"$cfn_dir/.ccgignore"
  assert_eq "...and an unrelated .ccgignore entry does not" \
    "cloudformation" "$(detect_stacks "$cfn_dir" | tr '\n' ' ' | sed 's/ $//')"
done

finish_tests
