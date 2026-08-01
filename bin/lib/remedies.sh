#!/usr/bin/env bash
# Remedy application for ccg-apply. Sourced, not executed.
#
# Provides:
#   apply_remedy <rule_json> <repo_dir> <assets_dir> <dry_run>
#     Prints a one-line description of the action. Returns 1 on failure.

_ccg_remedy_copy_asset() {
  local rule="$1" repo="$2" assets="$3" dry="$4" src dest
  src="$(jq -r '.remedy.src' <<<"$rule")"
  dest="$(jq -r '.remedy.dest' <<<"$rule")"

  if [ ! -f "$assets/$src" ]; then
    echo "ccg: asset not found: $assets/$src" >&2
    return 1
  fi
  if [ -e "$repo/$dest" ] && [ "${CCG_FORCE:-0}" != "1" ]; then
    echo "skip $dest (already exists; use --force to overwrite)"
    return 0
  fi
  if [ "$dry" = "1" ]; then
    echo "would create $dest from $src"
    return 0
  fi
  mkdir -p "$(dirname "$repo/$dest")"
  cp "$assets/$src" "$repo/$dest"
  echo "created $dest"
}

_ccg_remedy_merge_asset() {
  local rule="$1" repo="$2" assets="$3" dry="$4"
  local src dest strategy path key target tmp t_json f_json merged_json
  src="$(jq -r '.remedy.src' <<<"$rule")"
  dest="$(jq -r '.remedy.dest' <<<"$rule")"
  strategy="$(jq -r '.remedy.strategy // "deep_merge"' <<<"$rule")"
  target="$repo/$dest"

  if [ ! -f "$assets/$src" ]; then
    echo "ccg: asset not found: $assets/$src" >&2
    return 1
  fi
  if [ "$dry" = "1" ]; then
    echo "would $strategy $src into $dest"
    return 0
  fi
  if [ ! -f "$target" ]; then
    mkdir -p "$(dirname "$target")"
    cp "$assets/$src" "$target"
    echo "created $dest from $src"
    return 0
  fi

  tmp="$(mktemp)"
  case "$strategy" in
    deep_merge)
      case "$dest" in
        *.json)
          jq -s '.[0] * .[1]' "$target" "$assets/$src" >"$tmp"
          ;;
        *)
          # shellcheck disable=SC2016 # yq expression syntax, not a bash expansion
          yq eval-all '. as $i ireduce ({}; . * $i)' "$target" "$assets/$src" >"$tmp"
          ;;
      esac
      ;;
    append_unique)
      # yq's eval-all cross-document $t/$f binding proved unreliable here
      # (a `.` rebind across a `|` inside select() indexed the wrong value).
      # Convert to JSON, dedupe with jq, convert back — the brief permits
      # this as an equivalent when the eval-all expression misbehaves.
      path="$(jq -r '.remedy.path' <<<"$rule")"
      key="$(jq -r '.remedy.key' <<<"$rule")"
      t_json="$(yq -o=json '.' "$target")"
      f_json="$(yq -o=json '.' "$assets/$src")"
      merged_json="$(jq -n --arg key "$key" --argjson t "$t_json" --argjson f "$f_json" "
        (\$t${path} // []) as \$existing
        | (\$f${path} // []) as \$newitems
        | (\$existing + [\$newitems[]
             | select(. as \$item | [\$existing[][\$key]] | index(\$item[\$key]) | not)]) as \$merged
        | \$t | ${path} = \$merged
      ")"
      yq -P <<<"$merged_json" >"$tmp"
      ;;
    *)
      rm -f "$tmp"
      echo "ccg: unknown merge strategy: $strategy" >&2
      return 1
      ;;
  esac

  mv "$tmp" "$target"
  echo "merged $src into $dest ($strategy)"
}

_ccg_remedy_command() {
  local rule="$1" repo="$2" dry="$3" cmd
  cmd="$(jq -r '.remedy.cmd' <<<"$rule")"
  if [ "$dry" = "1" ]; then
    echo "would run: $cmd"
    return 0
  fi
  if ! (cd "$repo" && bash -c "$cmd" >/dev/null 2>&1); then
    echo "ccg: remedy command failed: $cmd" >&2
    return 1
  fi
  echo "ran: $cmd"
}

apply_remedy() {
  local rule="$1" repo="$2" assets="$3" dry="$4" type
  type="$(jq -r '.remedy.type // "none"' <<<"$rule")"
  case "$type" in
    copy_asset) _ccg_remedy_copy_asset "$rule" "$repo" "$assets" "$dry" ;;
    merge_asset) _ccg_remedy_merge_asset "$rule" "$repo" "$assets" "$dry" ;;
    command) _ccg_remedy_command "$rule" "$repo" "$dry" ;;
    manual) jq -r '"manual: " + (.remedy.text // "see references/")' <<<"$rule" ;;
    none)
      echo "no remedy defined"
      return 1
      ;;
    *)
      echo "ccg: unknown remedy type: $type" >&2
      return 1
      ;;
  esac
}
