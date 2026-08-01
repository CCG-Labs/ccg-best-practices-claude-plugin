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
