#!/usr/bin/env bash
# Tests bin/lib/remedies.sh and bin/ccg-apply. Every case works on a
# throwaway copy of a fixture repo so tests never mutate testdata.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly ASSETS="$SCRIPT_DIR/testdata/assets"
readonly BASELINE="$SCRIPT_DIR/../baseline"
readonly APPLY="$SCRIPT_DIR/../bin/ccg-apply"
# shellcheck source=tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=bin/lib/remedies.sh
source "$SCRIPT_DIR/../bin/lib/remedies.sh"

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT # nosemgrep: rm-rf-unguarded-variable -- the path is a readonly mktemp -d, set before this line

# Runs apply_remedy in a fresh subshell with $1 prepended to PATH, so a
# fake cp/mkdir executable placed there is used instead of the real one.
# This is a real PATH override, not a shell function named cp/mkdir in
# this script: shellcheck's SC2218 correctly flags the latter as hazardous
# (a function definition anywhere in the file makes every earlier plain
# `cp`/`mkdir` call in the same file ambiguous), so a fresh subshell with
# an isolated PATH is used instead.
run_apply_remedy_with_fake_path() {
  local fakebin="$1" rule="$2" repo="$3"
  PATH="$fakebin:$PATH" bash -c '
    source "$1"
    apply_remedy "$2" "$3" "$4" "$5"
  ' _ "$SCRIPT_DIR/../bin/lib/remedies.sh" "$rule" "$repo" "$ASSETS" 0
}

echo "Testing remedies"

# copy_asset into an empty repo
mkdir -p "$WORK/copy"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"README.md"}}'
apply_remedy "$rule" "$WORK/copy" "$ASSETS" 0 >/dev/null
assert_exit_code "copy_asset creates the file" 0 test -f "$WORK/copy/README.md"

# copy_asset must not clobber existing content
mkdir -p "$WORK/noclobber"
printf 'mine\n' >"$WORK/noclobber/README.md"
noclobber_status=0
noclobber_out="$(apply_remedy "$rule" "$WORK/noclobber" "$ASSETS" 0 2>&1)" ||
  noclobber_status=$?
assert_eq "copy_asset leaves an existing file alone" "mine" \
  "$(cat "$WORK/noclobber/README.md")"

# ...AND IT MUST SAY SO IN ITS EXIT STATUS. This returned 0 until the final
# whole-branch review, and the consequence was not cosmetic: ten rules in this
# baseline pair a copy_asset remedy with a check that tests the file's CONTENT
# rather than its existence, so on any repository that brought its own copy —
# which is every client repository — those rules rest at `fail` forever while
# ccg-apply reported the remedy applied and told the operator to run it again.
#
# 2 rather than 1, because "declined, and re-running will decline again" is a
# different fact from "the write failed", and bin/ccg-audit's reachability
# check and ccg-apply's "run me again" note both turn on the difference.
assert_eq "copy_asset declines an existing dest with status 2, not 0" "2" \
  "$noclobber_status"
# The diagnostic is CLASSIFIED, not merely non-empty: a status alone leaves an
# operator with a red rule and no idea that the file in the repository is what
# is blocking it.
assert_contains "...naming the file it declined to write" "$noclobber_out" "skip README.md"
assert_contains "...saying copy_asset never overwrites, so re-running will not help" \
  "$noclobber_out" "already exists, and copy_asset never overwrites"
assert_contains "...and naming --force as the thing that lifts it" \
  "$noclobber_out" "use --force to replace it"
# ...and that advice works, which is the half that makes the diagnostic honest.
# It is also the direction the fix above must not break: --force still writes.
CCG_FORCE=1 apply_remedy "$rule" "$WORK/noclobber" "$ASSETS" 0 >/dev/null # nosemgrep: constant-should-be-readonly -- a per-call env override on a function call, not a script constant
assert_eq "...and --force does replace it, so the advice is not advice that fails" \
  "no" "$(grep -qx mine "$WORK/noclobber/README.md" && echo yes || echo no)"

# A dest that does NOT exist must still report success, or the change above
# would have turned every working scaffold into a failure. Asserted on the
# status rather than on the file, because the file is what the first case
# above already reads.
mkdir -p "$WORK/fresh-copy"
assert_exit_code "copy_asset still reports success when it really does create the file" 0 \
  apply_remedy "$rule" "$WORK/fresh-copy" "$ASSETS" 0

# dry run writes nothing
mkdir -p "$WORK/dry"
apply_remedy "$rule" "$WORK/dry" "$ASSETS" 1 >/dev/null
assert_exit_code "dry run creates nothing" 1 test -f "$WORK/dry/README.md"

# copy_asset must refuse a dest that escapes the repo directory via a ..
# component.
mkdir -p "$WORK/escroot/inner"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"../ESCAPED.md"}}'
assert_exit_code "copy_asset rejects a dest with a .. component" 1 \
  apply_remedy "$rule" "$WORK/escroot/inner" "$ASSETS" 0
assert_exit_code "rejected dest creates nothing outside the repo" 1 \
  test -e "$WORK/escroot/ESCAPED.md"

# merge_asset gets the same .. protection (previously only pinned for
# copy_asset).
mkdir -p "$WORK/escroot2m/inner"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":"../ESCAPED.json","strategy":"deep_merge"}}'
assert_exit_code "merge_asset rejects a dest with a .. component" 1 \
  apply_remedy "$rule" "$WORK/escroot2m/inner" "$ASSETS" 0
assert_exit_code "rejected merge_asset dest creates nothing outside the repo" 1 \
  test -e "$WORK/escroot2m/ESCAPED.json"

# A dest with an embedded newline must be rejected outright: `read` only
# consumes the first line, so a naive per-component .. walk would miss a
# ".." hidden after the newline. The dest string has three "../" tokens,
# matching the coordinator's own repro, but the first fuses with "x\n"
# into one literal (non-"..") component ("x\n.."), since there is no "/"
# between them -- so only two of the three are real climbs: one back out
# of that fused component, one more past the repo dir itself. One "../"
# would land inside repo (vacuous: the assertion below would pass even
# with the guard disabled, since the file never leaves repo); two lands
# back at repo itself (still vacuous); three is the minimum that actually
# escapes, one level above "$WORK/escnl" -- verified against a standalone
# repro before wiring this in. Kept inside $WORK (not further out) so the
# escape, if the guard ever regresses, is still swept up by the trap.
mkdir -p "$WORK/escnl"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"x\n../../../PWNED.md"}}'
assert_exit_code "copy_asset rejects a dest with an embedded newline" 1 \
  apply_remedy "$rule" "$WORK/escnl" "$ASSETS" 0
assert_exit_code "newline-embedded dest creates nothing outside the repo" 1 \
  test -e "$WORK/PWNED.md"

# Neither remedy may write through an existing symlink at dest, even with
# --force: a dotfiles repo commonly symlinks config files, and following
# the link would write outside the repo.
mkdir -p "$WORK/symlink_copy/repo"
printf 'outside content\n' >"$WORK/symlink_copy/OUTSIDE.md"
ln -s "$WORK/symlink_copy/OUTSIDE.md" "$WORK/symlink_copy/repo/README.md"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"README.md"}}'
CCG_FORCE=1 # nosemgrep: constant-should-be-readonly -- a per-call env override, not a script constant
assert_exit_code "copy_asset refuses to write through a symlink, even with --force" 1 \
  apply_remedy "$rule" "$WORK/symlink_copy/repo" "$ASSETS" 0
unset CCG_FORCE
assert_eq "the symlinked file outside the repo is left untouched" "outside content" \
  "$(cat "$WORK/symlink_copy/OUTSIDE.md")"
assert_exit_code "the copy_asset symlink itself is left in place" 0 \
  test -L "$WORK/symlink_copy/repo/README.md"

mkdir -p "$WORK/symlink_merge/repo/.claude"
printf '{"model":"opus"}\n' >"$WORK/symlink_merge/REALSETTINGS.json"
chmod 644 "$WORK/symlink_merge/REALSETTINGS.json"
ln -s "$WORK/symlink_merge/REALSETTINGS.json" "$WORK/symlink_merge/repo/.claude/settings.json"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":".claude/settings.json","strategy":"deep_merge"}}'
assert_exit_code "merge_asset refuses to write through a symlink" 1 \
  apply_remedy "$rule" "$WORK/symlink_merge/repo" "$ASSETS" 0
assert_exit_code "the merge_asset symlink itself is left in place" 0 \
  test -L "$WORK/symlink_merge/repo/.claude/settings.json"
assert_eq "the real file behind the symlink is left untouched" '{"model":"opus"}' \
  "$(cat "$WORK/symlink_merge/REALSETTINGS.json")"
assert_eq "the real file's mode is untouched (not clobbered via the link's own mode)" "644" \
  "$(stat -c '%a' "$WORK/symlink_merge/REALSETTINGS.json")"

# _ccg_target_mode is the one line that would actually restore a symlinked
# target's real mode instead of the link's own (typically 777) apparent
# mode -- but _ccg_remedy_merge_asset now refuses to merge into a
# symlinked target at all, so that call site is unreachable through
# apply_remedy: an end-to-end test cannot tell a `stat -Lc` regression
# from a `stat -c` one, because the guard rejects the merge either way
# before _ccg_target_mode would ever run. Pin the function directly.
mkdir -p "$WORK/modecheck"
printf 'real\n' >"$WORK/modecheck/REAL.txt"
chmod 644 "$WORK/modecheck/REAL.txt"
ln -s "$WORK/modecheck/REAL.txt" "$WORK/modecheck/link.txt"
assert_eq "_ccg_target_mode dereferences a symlink to the real file's mode" "644" \
  "$(_ccg_target_mode "$WORK/modecheck/link.txt")"

# An in-repo symlinked *directory* whose target lives outside the repo is a
# strictly worse escape than a symlinked leaf file: the leaf -L check does
# not fire (the leaf itself, "linkdir/whatever", is not a symlink -- only
# an ancestor component is), and with copy_asset no --force is even needed.
# realpath -m resolution is what catches this: it dereferences "linkdir"
# while resolving the still-nonexistent leaf, landing outside the repo.
mkdir -p "$WORK/dirlink/repo" "$WORK/dirlink/outside"
ln -s "$WORK/dirlink/outside" "$WORK/dirlink/repo/linkdir"

rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"linkdir/NEWPWN.md"}}'
assert_exit_code "copy_asset rejects a dest reached through a symlinked directory" 1 \
  apply_remedy "$rule" "$WORK/dirlink/repo" "$ASSETS" 0
assert_exit_code "no file is created outside the repo through the symlinked directory" 1 \
  test -e "$WORK/dirlink/outside/NEWPWN.md"

printf 'outside original\n' >"$WORK/dirlink/outside/file.md"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"linkdir/file.md"}}'
CCG_FORCE=1 # nosemgrep: constant-should-be-readonly -- a per-call env override, not a script constant
assert_exit_code "copy_asset --force still rejects a dest through a symlinked directory" 1 \
  apply_remedy "$rule" "$WORK/dirlink/repo" "$ASSETS" 0
unset CCG_FORCE
assert_eq "the existing file outside the repo is left untouched by --force" "outside original" \
  "$(cat "$WORK/dirlink/outside/file.md")"

rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":"linkdir/settings.json","strategy":"deep_merge"}}'
assert_exit_code "merge_asset rejects a dest reached through a symlinked directory" 1 \
  apply_remedy "$rule" "$WORK/dirlink/repo" "$ASSETS" 0
assert_exit_code "no file is created outside the repo via merge_asset's symlinked directory" 1 \
  test -e "$WORK/dirlink/outside/settings.json"
assert_eq "no stray .ccg-merge temp file was left outside the repo" "0" \
  "$(find "$WORK/dirlink/outside" -maxdepth 1 -name '.ccg-merge.*' | wc -l)"

# merge_asset deep_merge into existing JSON, preserving unrelated keys
mkdir -p "$WORK/merge/.claude"
printf '{"model":"opus","permissions":{"allow":["Bash(git:*)"]}}\n' \
  >"$WORK/merge/.claude/settings.json"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":".claude/settings.json","strategy":"deep_merge"}}'
apply_remedy "$rule" "$WORK/merge" "$ASSETS" 0 >/dev/null
assert_eq "deep_merge preserves unrelated keys" "opus" \
  "$(jq -r .model "$WORK/merge/.claude/settings.json")"
assert_eq "deep_merge adds the fragment value" "Bash(shellcheck:*)" \
  "$(jq -r '.permissions.allow | index("Bash(shellcheck:*)") as $i | .[$i]' \
    "$WORK/merge/.claude/settings.json")"

# merge_asset append_unique is idempotent
mkdir -p "$WORK/precommit"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: other\n' \
  >"$WORK/precommit/.pre-commit-config.yaml"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/precommit-fragment.yaml",
  "dest":".pre-commit-config.yaml","strategy":"append_unique","path":".repos","key":"repo",
  "subkeys":{"hooks":"id"}}}'
apply_remedy "$rule" "$WORK/precommit" "$ASSETS" 0 >/dev/null
apply_remedy "$rule" "$WORK/precommit" "$ASSETS" 0 >/dev/null
assert_eq "append_unique does not duplicate on a second run" "1" \
  "$(yq '[.repos[] | select(.repo == "local")] | length' \
    "$WORK/precommit/.pre-commit-config.yaml")"

# merge_asset append_unique appends a genuinely new entry (the idempotence
# check above would pass even if append_unique silently did nothing), and
# preserves the target's existing comment and file mode. A JSON round trip
# would destroy the comment, which is why append_unique must merge YAML
# targets with a yq-native expression instead.
mkdir -p "$WORK/append"
printf '# managed by ccg\nrepos:\n  - repo: existing\n    hooks:\n      - id: x\n' \
  >"$WORK/append/.pre-commit-config.yaml"
chmod 644 "$WORK/append/.pre-commit-config.yaml"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/precommit-fragment-new.yaml",
  "dest":".pre-commit-config.yaml","strategy":"append_unique","path":".repos","key":"repo",
  "subkeys":{"hooks":"id"}}}'
apply_remedy "$rule" "$WORK/append" "$ASSETS" 0 >/dev/null
assert_eq "append_unique appends a genuinely new entry" "2" \
  "$(yq '.repos | length' "$WORK/append/.pre-commit-config.yaml")"
assert_eq "append_unique keeps the new entry's repo value" "newthing" \
  "$(yq '.repos[1].repo' "$WORK/append/.pre-commit-config.yaml")"
assert_contains "append_unique preserves an existing comment" \
  "$(cat "$WORK/append/.pre-commit-config.yaml")" "# managed by ccg"
assert_eq "append_unique preserves the target's file mode" "644" \
  "$(stat -c '%a' "$WORK/append/.pre-commit-config.yaml")"

# append_unique also handles a JSON destination (previously it always wrote
# YAML, corrupting a .json target) and dedupes correctly there too.
#
# The target's kept "weight": 1.50 is the actual discriminator for the
# *.json branch: both a pretty multi-line fixture AND a single-line one
# survive a yq-native merge as syntactically valid JSON (yq keeps JSON-ish
# flow style for a .json-named file regardless of layout), so neither
# "still parses as JSON" nor "still has the right values" tells jq's path
# apart from yq's. But yq's engine renormalizes float literals it touches
# during the merge (1.50 -> 1.5) while jq passes an untouched number
# through with its original text — so grep'ing the raw file for the exact
# "1.50" text does distinguish the branches (verified against both engines
# directly before wiring this in).
mkdir -p "$WORK/jsonlist"
cat >"$WORK/jsonlist/list.json" <<'EOF'
{
  "items": [
    {
      "id": "a",
      "note": "orig",
      "kept": "target-only",
      "weight": 1.50
    }
  ]
}
EOF
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/list-fragment.json",
  "dest":"list.json","strategy":"append_unique","path":".items","key":"id"}}'
apply_remedy "$rule" "$WORK/jsonlist" "$ASSETS" 0 >/dev/null
assert_exit_code "append_unique JSON destination stays valid JSON" 0 \
  jq -e . "$WORK/jsonlist/list.json"
assert_eq "append_unique on JSON keeps a field only the target has" "target-only" \
  "$(jq -r '.items[] | select(.id=="a") | .kept' "$WORK/jsonlist/list.json")"
assert_eq "append_unique on JSON lets the fragment win a scalar conflict" \
  "from fragment, wins the scalar conflict" \
  "$(jq -r '.items[] | select(.id=="a") | .note' "$WORK/jsonlist/list.json")"
assert_eq "append_unique on JSON adds the new distinct item" "new" \
  "$(jq -r '.items[] | select(.id=="b") | .note' "$WORK/jsonlist/list.json")"
assert_exit_code "append_unique on JSON used jq, not yq (1.50 stayed 1.50, not 1.5)" 0 \
  grep -q '1\.50' "$WORK/jsonlist/list.json"

# append_unique with no key dedupes an array of scalars by value.
mkdir -p "$WORK/scal"
printf 'tags:\n  - alpha\n  - beta\n' >"$WORK/scal/tags.yaml"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/tags-fragment.yaml",
  "dest":"tags.yaml","strategy":"append_unique","path":".tags"}}'
apply_remedy "$rule" "$WORK/scal" "$ASSETS" 0 >/dev/null
assert_eq "append_unique dedupes a scalar array without a key" "3" \
  "$(yq '.tags | length' "$WORK/scal/tags.yaml")"
assert_eq "append_unique on scalars adds the new distinct value" "gamma" \
  "$(yq '.tags[2]' "$WORK/scal/tags.yaml")"

# A keyed append_unique against an array of scalars must fail, not claim a
# merge it did not perform. yq indexes leniently, so `.["id"]` is null on
# every scalar element, every candidate compares equal to an existing null,
# nothing is appended -- and the remedy printed "merged ... (append_unique)"
# and returned 0 while the file was byte-for-byte unchanged. That is worse
# than a plain no-op: ccg-apply reported a fix and the re-audit immediately
# reported the same rule still failing. Plan 2 uses append_unique for
# .pre-commit-config.yaml and dependabot.yml, where a mistyped key or a
# target that legitimately holds scalars lands exactly here.
mkdir -p "$WORK/keyscal"
printf 'tags:\n  - alpha\n' >"$WORK/keyscal/tags.yaml"
cp "$WORK/keyscal/tags.yaml" "$WORK/keyscal/tags.yaml.orig"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/tags-fragment.yaml",
  "dest":"tags.yaml","strategy":"append_unique","path":".tags","key":"id"}}'
assert_exit_code "keyed append_unique against a scalar array returns non-zero" 1 \
  apply_remedy "$rule" "$WORK/keyscal" "$ASSETS" 0
assert_exit_code "the scalar-array target is left byte-for-byte unchanged" 0 \
  cmp "$WORK/keyscal/tags.yaml.orig" "$WORK/keyscal/tags.yaml"
assert_eq "no stray .ccg-merge temp file is left behind" "0" \
  "$(find "$WORK/keyscal" -maxdepth 1 -name '.ccg-merge.*' | wc -l)"

# The JSON branch gets the same guard. jq is strict enough that indexing a
# string raises an error, so this already failed -- but with a message
# blaming the parser ("could not parse ... as JSON") rather than the real
# cause, and only by accident of jq's strictness.
mkdir -p "$WORK/keyscaljson"
printf '{"items":["alpha"]}\n' >"$WORK/keyscaljson/list.json"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/list-fragment.json",
  "dest":"list.json","strategy":"append_unique","path":".items","key":"id"}}'
err="$(apply_remedy "$rule" "$WORK/keyscaljson" "$ASSETS" 0 2>&1 >/dev/null || true)"
assert_contains "keyed append_unique on a scalar JSON array names the real cause" \
  "$err" "array of mappings"

echo ""
echo "Testing append_unique merging INTO an element its key already matched"

# THE COLLISION. `repo: local` is the only spelling pre-commit has for a hook
# that runs a script out of the repository, so every stack that ships one
# lands in the same namespace. Skipping the whole element on a key match
# dropped the second stack's hook in full and returned 0.
#
# The assertion is the JOINED, ORDERED list of hook ids rather than a count
# or a membership test. A count of 2 is satisfied by two copies of either
# side; "lint-cfn is present" is satisfied by a merge that threw the
# target's own hook away; and "lint-bash is present" is satisfied by a merge
# that did nothing at all — which is exactly the defect. Only the exact pair
# requires both sides to have survived.
collide_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/precommit-fragment-collide.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos","key":"repo","subkeys":{"hooks":"id"}}}'
mkdir -p "$WORK/collide"
printf '# managed by ccg\nrepos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n        name: lint bash\n' \
  >"$WORK/collide/.pre-commit-config.yaml"
chmod 640 "$WORK/collide/.pre-commit-config.yaml"
apply_remedy "$collide_rule" "$WORK/collide" "$ASSETS" 0 >/dev/null
assert_eq "a keyed append_unique merges into the element it matched" "lint-bash,lint-cfn" \
  "$(yq -r '[.repos[].hooks[].id] | join(",")' "$WORK/collide/.pre-commit-config.yaml")"
assert_eq "...without adding a second element carrying the same key" "1" \
  "$(yq '[.repos[] | select(.repo == "local")] | length' "$WORK/collide/.pre-commit-config.yaml")"
assert_contains "...and the target's comment survives the merge into the element" \
  "$(cat "$WORK/collide/.pre-commit-config.yaml")" "# managed by ccg"
assert_eq "...and the target's file mode survives it" "640" \
  "$(stat -c '%a' "$WORK/collide/.pre-commit-config.yaml")"

# Idempotence, byte for byte. This is the property plan 2's assertion has
# never been able to fail: every remedy before the bash stack was a
# copy_asset, and copy_asset refuses to touch an existing file at all.
cp "$WORK/collide/.pre-commit-config.yaml" "$WORK/collide/after-one"
apply_remedy "$collide_rule" "$WORK/collide" "$ASSETS" 0 >/dev/null
assert_exit_code "a second merge leaves the file byte-for-byte unchanged" 0 \
  cmp "$WORK/collide/after-one" "$WORK/collide/.pre-commit-config.yaml"

# The same collision against a *.json destination, which goes through jq
# rather than yq. Both engines need the behaviour, and until this pair
# existed only one of them was measured at all.
mkdir -p "$WORK/collidejson"
printf '{"items":[{"id":"a","hooks":[{"id":"lint-bash"}]}]}\n' \
  >"$WORK/collidejson/list.json"
collide_json_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/list-fragment-collide.json","dest":"list.json",
  "strategy":"append_unique","path":".items","key":"id","subkeys":{"hooks":"id"}}}'
apply_remedy "$collide_json_rule" "$WORK/collidejson" "$ASSETS" 0 >/dev/null
assert_eq "the jq engine merges into the matched element too" "lint-bash,lint-cfn" \
  "$(jq -r '[.items[].hooks[].id] | join(",")' "$WORK/collidejson/list.json")"
assert_eq "...without adding a second item carrying the same key" "1" \
  "$(jq '.items | length' "$WORK/collidejson/list.json")"
cp "$WORK/collidejson/list.json" "$WORK/collidejson/after-one"
apply_remedy "$collide_json_rule" "$WORK/collidejson" "$ASSETS" 0 >/dev/null
assert_exit_code "the jq engine's second merge changes nothing either" 0 \
  cmp "$WORK/collidejson/after-one" "$WORK/collidejson/list.json"

# A nested element the fragment RE-DECLARES, with one field changed and one
# the target does not carry. `id` is the declared subkey, so this is one hook
# merged rather than two hooks appended — the nested half of the same defect.
# All four assertions are needed: the count says it did not duplicate, the
# target-only field says it did not overwrite the element wholesale, the
# changed scalar says the fragment wins, and the array union says a nested
# array is unioned rather than replaced or appended blindly.
mkdir -p "$WORK/drift"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n        name: lint bash\n        exclude: (^|/)testdata/\n        args: ["-x", "-z"]\n' \
  >"$WORK/drift/.pre-commit-config.yaml"
drift_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/precommit-fragment-drift.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos","key":"repo","subkeys":{"hooks":"id"}}}'
apply_remedy "$drift_rule" "$WORK/drift" "$ASSETS" 0 >/dev/null
assert_eq "a re-declared nested element is merged, not appended" "1" \
  "$(yq '[.repos[].hooks[] | select(.id == "lint-bash")] | length' \
    "$WORK/drift/.pre-commit-config.yaml")"
assert_eq "...keeping a field only the target's copy has" '(^|/)testdata/' \
  "$(yq -r '.repos[0].hooks[0].exclude' "$WORK/drift/.pre-commit-config.yaml")"
assert_eq "...letting the fragment win a scalar conflict" "lint-bash (renamed upstream)" \
  "$(yq -r '.repos[0].hooks[0].name' "$WORK/drift/.pre-commit-config.yaml")"
assert_eq "...and unioning a nested scalar array rather than replacing it" "-x,-z,-y" \
  "$(yq -r '.repos[0].hooks[0].args | join(",")' "$WORK/drift/.pre-commit-config.yaml")"

# An anchor and its alias outside the merged region must survive. Plan 1
# bought comment survival with a yq-native expression; the recursion must
# not quietly reintroduce the JSON round trip that destroyed both.
mkdir -p "$WORK/anchor"
printf 'defaults: &d\n  language: script\nrepos:\n  - repo: local\n    hooks:\n      - id: lint-bash\nalias_user: *d\n' \
  >"$WORK/anchor/.pre-commit-config.yaml"
apply_remedy "$collide_rule" "$WORK/anchor" "$ASSETS" 0 >/dev/null
assert_contains "an anchor definition survives the merge" \
  "$(cat "$WORK/anchor/.pre-commit-config.yaml")" "&d"
assert_contains "...and so does the alias that refers to it" \
  "$(cat "$WORK/anchor/.pre-commit-config.yaml")" "*d"

echo ""
echo "Testing the append_unique shapes that must fail loudly"

# A nested array of mappings with no declared identity field. Deep equality
# is the only identity left, and it makes the merge non-idempotent the moment
# a user edits their copy of the element: the fragment's version no longer
# compares equal, so it is appended beside the edited one. Refusing says so
# at the moment the manifest is applied, naming the field to add.
mkdir -p "$WORK/nosub"
printf 'repos:\n  - repo: local\n    hooks:\n      - id: lint-bash\n' \
  >"$WORK/nosub/.pre-commit-config.yaml"
cp "$WORK/nosub/.pre-commit-config.yaml" "$WORK/nosub/orig"
nosub_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/precommit-fragment-collide.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos","key":"repo"}}'
assert_exit_code "an undeclared nested array of mappings returns non-zero" 1 \
  apply_remedy "$nosub_rule" "$WORK/nosub" "$ASSETS" 0
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$WORK/nosub/orig" "$WORK/nosub/.pre-commit-config.yaml"
nosub_err="$(apply_remedy "$nosub_rule" "$WORK/nosub" "$ASSETS" 0 2>&1 >/dev/null || true)"
assert_contains "...and names the subkeys entry the manifest is missing" \
  "$nosub_err" "subkeys"
assert_contains "...and names the array it is missing it for" "$nosub_err" "hooks"
assert_eq "...and leaves no stray .ccg-merge temp file" "0" \
  "$(find "$WORK/nosub" -maxdepth 1 -name '.ccg-merge.*' | wc -l)"

# Keyless append_unique over an array of mappings. It was non-idempotent —
# yq answers false for two structurally identical mapping nodes, so the file
# grew by one entry per ccg-apply. Deep equality in the plan would make it
# idempotent for free; it is refused anyway, because identity-by-whole-value
# duplicates the moment the target's copy is edited, and `key` is the
# expression that says what identity actually is.
mkdir -p "$WORK/keylessmap"
printf 'repos:\n  - repo: https://example.com/a\n    rev: abc\n' \
  >"$WORK/keylessmap/.pre-commit-config.yaml"
cp "$WORK/keylessmap/.pre-commit-config.yaml" "$WORK/keylessmap/orig"
keylessmap_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/precommit-fragment-collide.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos"}}'
assert_exit_code "keyless append_unique over an array of mappings returns non-zero" 1 \
  apply_remedy "$keylessmap_rule" "$WORK/keylessmap" "$ASSETS" 0
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$WORK/keylessmap/orig" "$WORK/keylessmap/.pre-commit-config.yaml"
keylessmap_err="$(apply_remedy "$keylessmap_rule" "$WORK/keylessmap" "$ASSETS" 0 2>&1 >/dev/null || true)"
assert_contains "...and says a key is what the array needs" "$keylessmap_err" "key"

# A fragment element with no value at the declared key matches any target
# element that also lacks it, so it would be silently dropped into the wrong
# place — or silently dropped altogether.
mkdir -p "$WORK/nokeyval"
printf 'items:\n  - id: a\n' >"$WORK/nokeyval/list.yaml"
cp "$WORK/nokeyval/list.yaml" "$WORK/nokeyval/orig"
nokeyval_rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/keyless-element.yaml",
  "dest":"list.yaml","strategy":"append_unique","path":".items","key":"id"}}'
assert_exit_code "a fragment element with no value at the key returns non-zero" 1 \
  apply_remedy "$nokeyval_rule" "$WORK/nokeyval" "$ASSETS" 0
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$WORK/nokeyval/orig" "$WORK/nokeyval/list.yaml"

# A fragment that gives two of its own elements the same key. Each is matched
# against the target's contents as they were before the merge, so both are
# appended — and the pair is then unresolvable, because the next merge cannot
# tell which of the two duplicates it should merge into.
mkdir -p "$WORK/dupkey"
printf 'repos:\n  - repo: other\n' >"$WORK/dupkey/.pre-commit-config.yaml"
cp "$WORK/dupkey/.pre-commit-config.yaml" "$WORK/dupkey/orig"
dupkey_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/duplicate-key-fragment.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos","key":"repo","subkeys":{"hooks":"id"}}}'
assert_exit_code "a fragment with two elements sharing a key returns non-zero" 1 \
  apply_remedy "$dupkey_rule" "$WORK/dupkey" "$ASSETS" 0
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$WORK/dupkey/orig" "$WORK/dupkey/.pre-commit-config.yaml"
# The DIAGNOSTIC, because the exit status alone does not discriminate:
# deleting this guard entirely still fails the remedy, via the verify-the-
# write step further down, and reports a merge that did not take. Only the
# message says the fragment is the thing that is wrong.
dupkey_err="$(apply_remedy "$dupkey_rule" "$WORK/dupkey" "$ASSETS" 0 2>&1 >/dev/null || true)"
assert_contains "...and blames the fragment rather than the write" \
  "$dupkey_err" "the fragment gives two elements"

# AN ALIAS ANYWHERE IN THE MERGE PATH. The plan is computed over a JSON view,
# and `yq -o=json` RESOLVES aliases, so the planner saw ordinary content and
# emitted a perfectly valid op — which yq then applied through the alias node
# and silently discarded. The remedy printed "merged", exited 0, left the file
# untouched, and the rule stayed red.
#
# Three shapes, because they fail at three different points: the whole array
# is an alias, one element of it is, and one element's nested array is. The
# last is the plausible one — two `repo:` blocks sharing a hook list. None of
# them comes from a fragment; they come from the user's target, so no care in
# assets/ prevents any of them.
#
# Each is measured for its exit status AND for the target being untouched: a
# no-op that reports failure is correct, a no-op that reports success is the
# bug, and a partial write would be worse than either.
alias_target() {
  local dir="$WORK/alias-$1"
  mkdir -p "$dir"
  cat >"$dir/.pre-commit-config.yaml"
  cp "$dir/.pre-commit-config.yaml" "$dir/orig"
  printf '%s' "$dir"
}
alias_whole="$(
  alias_target whole <<'YAML'
shared: &shared
  - repo: local
    hooks:
      - id: house-style
repos: *shared
YAML
)"
alias_element="$(
  alias_target element <<'YAML'
blk: &blk
  repo: local
  hooks:
    - id: house-style
repos:
  - *blk
YAML
)"
alias_nested="$(
  alias_target nested <<'YAML'
h: &h
  - id: house-style
repos:
  - repo: local
    hooks: *h
YAML
)"
for alias_case in "whole:$alias_whole" "element:$alias_element" "nested:$alias_nested"; do
  alias_dir="${alias_case#*:}"
  assert_exit_code "an alias at the merge path (${alias_case%%:*}) returns non-zero" 1 \
    apply_remedy "$collide_rule" "$alias_dir" "$ASSETS" 0
  assert_exit_code "...and leaves the ${alias_case%%:*} target byte-for-byte unchanged" 0 \
    cmp "$alias_dir/orig" "$alias_dir/.pre-commit-config.yaml"
  assert_eq "...and leaves no stray .ccg-merge temp file behind it" "0" \
    "$(find "$alias_dir" -maxdepth 1 -name '.ccg-merge.*' | wc -l)"
done
alias_err="$(apply_remedy "$collide_rule" "$alias_nested" "$ASSETS" 0 2>&1 >/dev/null || true)"
assert_contains "...and says the merge did not take rather than blaming the parser" \
  "$alias_err" "the merge did not take"

# An array of mappings the FRAGMENT introduces needs its identity declared
# too, and this is the case that used to be green on run one and red on run
# two. The target's element has no `hooks` at all, so mergearr never walks
# that array against anything; the whole thing is copied across by a set op.
# An author who only ever tested against a bare target shipped a rule that
# failed on every repository the remedy had already run on.
#
# The DIAGNOSTIC is part of both expectations, and it is what makes them
# discriminate. The verify-the-write step refuses these too, one run later
# and from the other side of a write — so an exit-status-only assertion stays
# green with the pre-write check deleted, which is precisely the trap this
# task has now fallen into three times. `pre-write` means the engine knew
# before it touched anything.
refused_before_the_write() { # <repo dir>
  local err
  err="$({ apply_remedy "$nosub_rule" "$1" "$ASSETS" 0 >/dev/null; } 2>&1 || true)"
  case "$err" in
    *"could not be repeated"*) echo after-the-write ;;
    *"it needs an identity field"*) echo pre-write ;;
    *) printf '%s' "$err" ;;
  esac
}
mkdir -p "$WORK/newarray"
printf 'repos:\n  - repo: local\n' >"$WORK/newarray/.pre-commit-config.yaml"
cp "$WORK/newarray/.pre-commit-config.yaml" "$WORK/newarray/orig"
assert_exit_code "an array of mappings the fragment introduces is refused on the FIRST run" 1 \
  apply_remedy "$nosub_rule" "$WORK/newarray" "$ASSETS" 0
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$WORK/newarray/orig" "$WORK/newarray/.pre-commit-config.yaml"
assert_eq "...having decided that before writing anything at all" "pre-write" \
  "$(refused_before_the_write "$WORK/newarray")"

# ...and the same for an element appended wholesale into an array the target
# does have, which is the other op that copies fragment structure across
# without walking it.
mkdir -p "$WORK/newelem"
printf 'repos:\n  - repo: someone-else\n' >"$WORK/newelem/.pre-commit-config.yaml"
cp "$WORK/newelem/.pre-commit-config.yaml" "$WORK/newelem/orig"
assert_exit_code "an appended element's own array of mappings is refused too" 1 \
  apply_remedy "$nosub_rule" "$WORK/newelem" "$ASSETS" 0
assert_exit_code "...and leaves that target byte-for-byte unchanged" 0 \
  cmp "$WORK/newelem/orig" "$WORK/newelem/.pre-commit-config.yaml"
assert_eq "...also before writing anything" "pre-write" \
  "$(refused_before_the_write "$WORK/newelem")"

# Two field names a line-oriented whitelist could not see. Neither could
# smuggle anything past the engine — every line still had to match — but
# SCHEMA.md says a key that does not match is refused, and for these two it
# was not.
unaddressable() { # <fragment src>
  local dir="$WORK/field-$2"
  mkdir -p "$dir"
  printf 'repos:\n  - repo: local\n' >"$dir/.pre-commit-config.yaml"
  {
    apply_remedy "{\"id\":\"t\",\"remedy\":{\"type\":\"merge_asset\",\"src\":\"$1\",
      \"dest\":\".pre-commit-config.yaml\",\"strategy\":\"append_unique\",
      \"path\":\".repos\",\"key\":\"repo\"}}" "$dir" "$ASSETS" 0 >/dev/null
  } 2>&1 || true
}
assert_contains "a field name with an embedded newline is refused" \
  "$(unaddressable core/newline-field-fragment.yaml newline)" "cannot address"
assert_contains "a field name that is the empty string is refused" \
  "$(unaddressable core/empty-field-fragment.yaml empty)" "cannot address"

# append_unique reads one array and nothing else, so a fragment carrying a
# sibling key had that key dropped and the remedy reported success. pre-commit
# really does have top-level `ci:` and `default_language_version:`, so this is
# the shape a stack author writes by accident.
mkdir -p "$WORK/extrakeys"
printf 'repos:\n  - repo: someone-else\n' >"$WORK/extrakeys/.pre-commit-config.yaml"
cp "$WORK/extrakeys/.pre-commit-config.yaml" "$WORK/extrakeys/orig"
extrakeys_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/extra-keys-fragment.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos","key":"repo","subkeys":{"hooks":"id"}}}'
assert_exit_code "a fragment with content outside path returns non-zero" 1 \
  apply_remedy "$extrakeys_rule" "$WORK/extrakeys" "$ASSETS" 0
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$WORK/extrakeys/orig" "$WORK/extrakeys/.pre-commit-config.yaml"
extrakeys_err="$(apply_remedy "$extrakeys_rule" "$WORK/extrakeys" "$ASSETS" 0 2>&1 >/dev/null || true)"
assert_contains "...and names the keys it would have dropped" "$extrakeys_err" ".ci"
assert_contains "...both of them" "$extrakeys_err" ".default_language_version"

# THE VERIFY STEP'S SECOND PLAN CARRIES ERRORS, NOT JUST OPS, and reading
# only the ops threw away the answer to two more green-on-run-1/red-on-run-2
# shapes. Both are nested arrays the target has no counterpart for, so
# check_sub's identity check passes them (the identity IS declared) and
# nothing walks their contents until the second merge does.
#
# Each is measured for the exit status, the target being untouched, AND the
# diagnostic — because "the merge did not take" and "could not be repeated"
# are different findings and the operator has to be able to tell them apart.
unrepeatable() { # <fragment src> <name>
  local dir="$WORK/unrep-$2"
  mkdir -p "$dir"
  printf 'repos:\n  - repo: local\n' >"$dir/.pre-commit-config.yaml"
  cp "$dir/.pre-commit-config.yaml" "$dir/orig"
  local rule="{\"id\":\"t\",\"remedy\":{\"type\":\"merge_asset\",\"src\":\"$1\",
    \"dest\":\".pre-commit-config.yaml\",\"strategy\":\"append_unique\",
    \"path\":\".repos\",\"key\":\"repo\",\"subkeys\":{\"hooks\":\"id\"}}}"
  local rc=0
  apply_remedy "$rule" "$dir" "$ASSETS" 0 >/dev/null 2>&1 || rc=$?
  local err
  err="$({ apply_remedy "$rule" "$dir" "$ASSETS" 0 >/dev/null; } 2>&1 || true)"
  printf '%s %s %s' "$rc" \
    "$(cmp -s "$dir/orig" "$dir/.pre-commit-config.yaml" && echo same || echo differs)" \
    "$(case "$err" in *"could not be repeated"*) echo unrepeatable ;; *) echo "$err" ;; esac)"
}
assert_eq "a nested element with no value at its subkey is refused on the FIRST run" \
  "1 same unrepeatable" "$(unrepeatable core/unrepeatable-noid-fragment.yaml noid)"
assert_eq "two nested elements sharing one subkey value are too" \
  "1 same unrepeatable" "$(unrepeatable core/unrepeatable-dupid-fragment.yaml dupid)"

# THE CREATE-FROM-SCRATCH PATH. It copies the fragment verbatim, so nothing
# planned a merge and nothing looked at the fragment — `created ...` on run 1,
# refused on run 2, on the commonest target there is.
mkdir -p "$WORK/fresh"
assert_exit_code "a fragment the engine could not merge is refused on a fresh target" 1 \
  apply_remedy "$nosub_rule" "$WORK/fresh" "$ASSETS" 0
assert_exit_code "...and no file is created" 1 test -e "$WORK/fresh/.pre-commit-config.yaml"
fresh_err="$({ apply_remedy "$nosub_rule" "$WORK/fresh" "$ASSETS" 0 >/dev/null; } 2>&1 || true)"
assert_contains "...and the diagnostic is the planner's, not a copy failure" \
  "$fresh_err" "it needs an identity field"

# ...and the shipped bash fragment still creates cleanly on a fresh target,
# so the guard above is not simply refusing everything.
mkdir -p "$WORK/freshok"
freshok_rule="$(jq -c '{id, remedy}' <<<"$(yq -o=json -I=0 \
  '.rules[] | select(.id == "bash.precommit-hook")' "$BASELINE/stacks/bash.yaml")")"
assert_exit_code "the shipped bash fragment still creates a fresh config" 0 \
  apply_remedy "$freshok_rule" "$WORK/freshok" "$SCRIPT_DIR/../assets" 0
assert_exit_code "...and the file is there" 0 test -f "$WORK/freshok/.pre-commit-config.yaml"

# A FRAGMENT-INTERNAL ALIAS whose anchor sits on an element that is not
# appended. The merged document then refers to an anchor nothing defines, and
# the diagnostic has to name the FRAGMENT: the target is blameless, and the
# alias-in-the-target message would send the operator to the wrong file.
mkdir -p "$WORK/dangling"
printf 'repos:\n  - repo: existing\n    hooks:\n      - id: shared-hook\n' \
  >"$WORK/dangling/.pre-commit-config.yaml"
cp "$WORK/dangling/.pre-commit-config.yaml" "$WORK/dangling/orig"
dangling_rule='{"id":"t","remedy":{"type":"merge_asset",
  "src":"core/dangling-alias-fragment.yaml","dest":".pre-commit-config.yaml",
  "strategy":"append_unique","path":".repos","key":"repo","subkeys":{"hooks":"id"}}}'
assert_exit_code "a fragment-internal alias with no anchor to follow returns non-zero" 1 \
  apply_remedy "$dangling_rule" "$WORK/dangling" "$ASSETS" 0
assert_exit_code "...and leaves the target byte-for-byte unchanged" 0 \
  cmp "$WORK/dangling/orig" "$WORK/dangling/.pre-commit-config.yaml"
dangling_err="$({ apply_remedy "$dangling_rule" "$WORK/dangling" "$ASSETS" 0 >/dev/null; } 2>&1 || true)"
assert_contains "...and blames the fragment rather than the target" \
  "$dangling_err" "Fix core/dangling-alias-fragment.yaml"

# A malformed YAML target must fail the same way a malformed JSON one does.
# The deep_merge case has been pinned since plan 1; append_unique now reads
# the target itself to plan the merge, so it has its own way to get this
# wrong.
mkdir -p "$WORK/badyaml"
printf 'repos:\n  - repo: local\n   hooks: [\n' >"$WORK/badyaml/.pre-commit-config.yaml"
cp "$WORK/badyaml/.pre-commit-config.yaml" "$WORK/badyaml/orig"
assert_exit_code "a malformed YAML append_unique target returns non-zero" 1 \
  apply_remedy "$collide_rule" "$WORK/badyaml" "$ASSETS" 0
assert_exit_code "...and is left byte-for-byte unchanged, not truncated" 0 \
  cmp "$WORK/badyaml/orig" "$WORK/badyaml/.pre-commit-config.yaml"

# A merge target the parser cannot read must be left byte-for-byte
# untouched and must return non-zero — not silently truncated to empty
# with a reported success (the exact failure mode this task's review found).
mkdir -p "$WORK/bad/.claude"
printf '{not valid json' >"$WORK/bad/.claude/settings.json"
cp "$WORK/bad/.claude/settings.json" "$WORK/bad/.claude/settings.json.orig"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":".claude/settings.json","strategy":"deep_merge"}}'
assert_exit_code "malformed merge target returns non-zero" 1 \
  apply_remedy "$rule" "$WORK/bad" "$ASSETS" 0
assert_exit_code "malformed merge target is left byte-for-byte unchanged" 0 \
  cmp "$WORK/bad/.claude/settings.json.orig" "$WORK/bad/.claude/settings.json"

# cp/mkdir failures are the same unchecked-write class the merge
# invocations above were fixed for. Each fake bin dir below contains only
# one of the two commands, so the other keeps its real behavior and the
# call fails at the exact line under test rather than one step earlier.
mkdir -p "$WORK/fakebin_cp" "$WORK/fakebin_mkdir"
printf '#!/bin/sh\nexit 1\n' >"$WORK/fakebin_cp/cp"
chmod +x "$WORK/fakebin_cp/cp"
printf '#!/bin/sh\nexit 1\n' >"$WORK/fakebin_mkdir/mkdir"
chmod +x "$WORK/fakebin_mkdir/mkdir"

mkdir -p "$WORK/cpfail"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"README.md"}}'
assert_exit_code "copy_asset surfaces a cp failure instead of reporting success" 1 \
  run_apply_remedy_with_fake_path "$WORK/fakebin_cp" "$rule" "$WORK/cpfail"
assert_exit_code "a failed copy_asset cp leaves no file behind" 1 \
  test -e "$WORK/cpfail/README.md"

mkdir -p "$WORK/mkdirfail"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"newdir/README.md"}}'
assert_exit_code "copy_asset surfaces an mkdir failure instead of reporting success" 1 \
  run_apply_remedy_with_fake_path "$WORK/fakebin_mkdir" "$rule" "$WORK/mkdirfail"
assert_exit_code "a failed copy_asset mkdir leaves no file behind" 1 \
  test -e "$WORK/mkdirfail/newdir/README.md"

mkdir -p "$WORK/mergecpfail"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":"settings.json","strategy":"deep_merge"}}'
assert_exit_code "merge_asset's create path surfaces a cp failure instead of reporting success" 1 \
  run_apply_remedy_with_fake_path "$WORK/fakebin_cp" "$rule" "$WORK/mergecpfail"
assert_exit_code "a failed merge_asset create-path cp leaves no file behind" 1 \
  test -e "$WORK/mergecpfail/settings.json"

# command remedy
mkdir -p "$WORK/cmd"
rule='{"id":"t","remedy":{"type":"command","cmd":"touch made-by-command"}}'
apply_remedy "$rule" "$WORK/cmd" "$ASSETS" 0 >/dev/null
assert_exit_code "command remedy runs in the repo" 0 test -f "$WORK/cmd/made-by-command"

# manual remedy acts on nothing but reports
mkdir -p "$WORK/man"
rule='{"id":"t","remedy":{"type":"manual","text":"do it yourself"}}'
out="$(apply_remedy "$rule" "$WORK/man" "$ASSETS" 0)"
assert_contains "manual remedy reports its text" "$out" "do it yourself"

echo ""
echo "Testing ccg-apply end to end"

mkdir -p "$WORK/e2e"
printf '#!/usr/bin/env bash\necho hi\n' >"$WORK/e2e/script.sh"
"$APPLY" --repo "$WORK/e2e" --baseline "$BASELINE" --assets "$ASSETS" --offline >/dev/null || true
assert_exit_code "apply fixes the required README rule" 0 test -f "$WORK/e2e/README.md"

# An audit that failed outright is not a clean audit. With an invalid
# manifest or a missing baseline directory ccg-audit exits 2 having written
# nothing to stdout; ccg-apply discarded that, found no failing ids in the
# empty report, printed "Nothing to fix — no failing rules", and only then
# exited non-zero from the re-audit. The user was told the repo was fine.
mkdir -p "$WORK/badmanifest"
bad_out="$("$APPLY" --repo "$WORK/badmanifest" --baseline "$SCRIPT_DIR/testdata/baseline-bad" \
  --assets "$ASSETS" --offline 2>&1 || true)"
assert_eq "an invalid manifest never claims there is nothing to fix" "0" \
  "$(grep -c 'Nothing to fix' <<<"$bad_out" || true)"
assert_contains "an invalid manifest produces a diagnostic" "$bad_out" "ccg-apply:"
assert_exit_code "an invalid manifest exits 2" 2 \
  "$APPLY" --repo "$WORK/badmanifest" --baseline "$SCRIPT_DIR/testdata/baseline-bad" \
  --assets "$ASSETS" --offline
assert_exit_code "an invalid manifest applies nothing" 1 test -e "$WORK/badmanifest/README.md"
# --dry-run returns before the re-audit, so it used to exit 0 outright:
# the run reported a clean repo and a success status on a manifest the
# engine could not even load.
assert_exit_code "an invalid manifest exits 2 even under --dry-run" 2 \
  "$APPLY" --repo "$WORK/badmanifest" --baseline "$SCRIPT_DIR/testdata/baseline-bad" \
  --assets "$ASSETS" --offline --dry-run

mkdir -p "$WORK/nobaseline"
missing_out="$("$APPLY" --repo "$WORK/nobaseline" --baseline "$SCRIPT_DIR/nope" \
  --assets "$ASSETS" --offline 2>&1 || true)"
assert_eq "a missing baseline never claims there is nothing to fix" "0" \
  "$(grep -c 'Nothing to fix' <<<"$missing_out" || true)"
assert_exit_code "a missing baseline directory exits 2" 2 \
  "$APPLY" --repo "$WORK/nobaseline" --baseline "$SCRIPT_DIR/nope" \
  --assets "$ASSETS" --offline
assert_exit_code "a missing baseline applies nothing" 1 test -e "$WORK/nobaseline/README.md"

finish_tests
