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
trap 'rm -rf "$WORK"' EXIT

echo "Testing remedies"

# copy_asset into an empty repo
mkdir -p "$WORK/copy"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"README.md"}}'
apply_remedy "$rule" "$WORK/copy" "$ASSETS" 0 >/dev/null
assert_exit_code "copy_asset creates the file" 0 test -f "$WORK/copy/README.md"

# copy_asset must not clobber existing content
mkdir -p "$WORK/noclobber"
printf 'mine\n' >"$WORK/noclobber/README.md"
apply_remedy "$rule" "$WORK/noclobber" "$ASSETS" 0 >/dev/null || true
assert_eq "copy_asset leaves an existing file alone" "mine" \
  "$(cat "$WORK/noclobber/README.md")"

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
# ".." hidden after the newline. Kept shallow (one ..) so the escape, if
# the guard ever regresses, still lands inside $WORK.
mkdir -p "$WORK/escnl/inner"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"x\n../PWNED.md"}}'
assert_exit_code "copy_asset rejects a dest with an embedded newline" 1 \
  apply_remedy "$rule" "$WORK/escnl/inner" "$ASSETS" 0
assert_exit_code "newline-embedded dest creates nothing outside the repo" 1 \
  test -e "$WORK/escnl/PWNED.md"

# Neither remedy may write through an existing symlink at dest, even with
# --force: a dotfiles repo commonly symlinks config files, and following
# the link would write outside the repo.
mkdir -p "$WORK/symlink_copy/repo"
printf 'outside content\n' >"$WORK/symlink_copy/OUTSIDE.md"
ln -s "$WORK/symlink_copy/OUTSIDE.md" "$WORK/symlink_copy/repo/README.md"
rule='{"id":"t","remedy":{"type":"copy_asset","src":"core/README.md","dest":"README.md"}}'
CCG_FORCE=1
assert_exit_code "copy_asset refuses to write through a symlink, even with --force" 1 \
  apply_remedy "$rule" "$WORK/symlink_copy/repo" "$ASSETS" 0
unset CCG_FORCE
assert_eq "the symlinked file outside the repo is left untouched" "outside content" \
  "$(cat "$WORK/symlink_copy/OUTSIDE.md")"
assert_exit_code "the symlink itself is left in place" 0 \
  test -L "$WORK/symlink_copy/repo/README.md"

mkdir -p "$WORK/symlink_merge/repo/.claude"
printf '{"model":"opus"}\n' >"$WORK/symlink_merge/REALSETTINGS.json"
chmod 644 "$WORK/symlink_merge/REALSETTINGS.json"
ln -s "$WORK/symlink_merge/REALSETTINGS.json" "$WORK/symlink_merge/repo/.claude/settings.json"
rule='{"id":"t","remedy":{"type":"merge_asset","src":"core/settings-fragment.json",
  "dest":".claude/settings.json","strategy":"deep_merge"}}'
assert_exit_code "merge_asset refuses to write through a symlink" 1 \
  apply_remedy "$rule" "$WORK/symlink_merge/repo" "$ASSETS" 0
assert_exit_code "the symlink itself is left in place" 0 \
  test -L "$WORK/symlink_merge/repo/.claude/settings.json"
assert_eq "the real file behind the symlink is left untouched" '{"model":"opus"}' \
  "$(cat "$WORK/symlink_merge/REALSETTINGS.json")"
assert_eq "the real file's mode is untouched (not clobbered via the link's own mode)" "644" \
  "$(stat -c '%a' "$WORK/symlink_merge/REALSETTINGS.json")"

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
  "dest":".pre-commit-config.yaml","strategy":"append_unique","path":".repos","key":"repo"}}'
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
  "dest":".pre-commit-config.yaml","strategy":"append_unique","path":".repos","key":"repo"}}'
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
assert_eq "append_unique on JSON keeps the pre-existing item's fields" "orig" \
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

finish_tests
