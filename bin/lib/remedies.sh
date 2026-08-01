#!/usr/bin/env bash
# Remedy application for ccg-apply. Sourced, not executed.
#
# Provides:
#   apply_remedy <rule_json> <repo_dir> <assets_dir> <dry_run>
#     Prints a one-line description of the action. Returns 1 on failure.

# Rejects a dest that is absolute, contains a newline, or has a ".."
# component, so a malicious or malformed manifest entry cannot write
# outside the repo. The .. check is a substring match on the whole string
# (padded with slashes) rather than a `read`-based component walk: `read`
# only consumes the first line, so a ".." hidden after an embedded newline
# would sail through a per-component loop undetected.
_ccg_dest_is_safe() {
  local dest="$1"
  case "$dest" in
    "" | /*) return 1 ;;
    *$'\n'*) return 1 ;;
  esac
  case "/$dest/" in
    */../*) return 1 ;;
  esac
  return 0
}

_ccg_remedy_copy_asset() {
  local rule="$1" repo="$2" assets="$3" dry="$4" src dest
  src="$(jq -r '.remedy.src' <<<"$rule")"
  dest="$(jq -r '.remedy.dest' <<<"$rule")"

  if ! _ccg_dest_is_safe "$dest"; then
    echo "ccg: unsafe dest (absolute, contains .., or has a newline): $dest" >&2
    return 1
  fi
  if [ -L "$repo/$dest" ]; then
    echo "ccg: refusing to write through a symlink: $dest" >&2
    return 1
  fi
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

# Builds the jq program for append_unique against a JSON target. $path is
# spliced in (already validated against a strict dot-path pattern by the
# caller); $key is passed as jq data via --arg, never spliced. An empty key
# means "dedupe array elements by their own value" (scalar arrays).
_ccg_append_unique_jq_program() {
  local path="$1" key="$2"
  if [ -n "$key" ]; then
    printf '%s\n' "
      .[0] as \$t | .[1] as \$f
      | (\$t${path} // []) as \$existing
      | (\$f${path} // []) as \$newitems
      | (\$existing + [\$newitems[]
           | select(. as \$item | ([\$existing[][\$key]]) | index(\$item[\$key]) | not)]) as \$merged
      | \$t | ${path} = \$merged
    "
  else
    printf '%s\n' "
      .[0] as \$t | .[1] as \$f
      | (\$t${path} // []) as \$existing
      | (\$f${path} // []) as \$newitems
      | (\$existing + [\$newitems[]
           | select(. as \$item | (\$existing | index(\$item)) | not)]) as \$merged
      | \$t | ${path} = \$merged
    "
  fi
}

# Same semantics as _ccg_append_unique_jq_program, but as a yq-native
# expression so YAML comments and anchors survive the merge (a JSON round
# trip loses them). $key is passed via env(CCG_MERGE_KEY), never spliced.
# Equality is used instead of yq's contains(), which does substring
# matching on strings and would wrongly treat "app" as already present
# when "apple" exists.
_ccg_append_unique_yq_program() {
  local path="$1" key="$2"
  if [ -n "$key" ]; then
    printf '%s\n' "
      select(fi == 0) as \$t | select(fi == 1) as \$f
      | \$t | ${path} = ((${path} // []) + [\$f${path}[]
          | select(. as \$item
              | ([\$t${path}[]? | select(.[env(CCG_MERGE_KEY)] == \$item[env(CCG_MERGE_KEY)])]
                 | length == 0))])
    "
  else
    printf '%s\n' "
      select(fi == 0) as \$t | select(fi == 1) as \$f
      | \$t | ${path} = ((${path} // []) + [\$f${path}[]
          | select(. as \$item
              | ([\$t${path}[]? | select(. == \$item)] | length == 0))])
    "
  fi
}

_ccg_remedy_merge_asset() {
  local rule="$1" repo="$2" assets="$3" dry="$4"
  local src dest strategy path key target tmp mode program

  src="$(jq -r '.remedy.src' <<<"$rule")"
  dest="$(jq -r '.remedy.dest' <<<"$rule")"
  strategy="$(jq -r '.remedy.strategy // "deep_merge"' <<<"$rule")"

  if ! _ccg_dest_is_safe "$dest"; then
    echo "ccg: unsafe dest (absolute, contains .., or has a newline): $dest" >&2
    return 1
  fi
  target="$repo/$dest"

  if [ -L "$target" ]; then
    echo "ccg: refusing to write through a symlink: $dest" >&2
    return 1
  fi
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

  # A sibling temp file keeps the final mv on the same filesystem (atomic,
  # not just "rename-if-lucky") and lets us restore the target's mode
  # before replacing it — mktemp's own 0600 must never leak onto the repo.
  mode="$(stat -Lc '%a' "$target")"
  tmp="$(mktemp "$(dirname "$target")/.ccg-merge.XXXXXX")"

  case "$strategy" in
    deep_merge)
      case "$dest" in
        *.json)
          if ! jq -s '.[0] * .[1]' "$target" "$assets/$src" >"$tmp"; then
            rm -f "$tmp"
            echo "ccg: deep_merge failed: could not parse $dest or $src as JSON" >&2
            return 1
          fi
          ;;
        *)
          # shellcheck disable=SC2016 # yq expression syntax, not a bash expansion
          if ! yq eval-all '. as $i ireduce ({}; . * $i)' "$target" "$assets/$src" >"$tmp"; then
            rm -f "$tmp"
            echo "ccg: deep_merge failed: could not parse $dest or $src as YAML" >&2
            return 1
          fi
          ;;
      esac
      ;;
    append_unique)
      path="$(jq -r '.remedy.path' <<<"$rule")"
      key="$(jq -r '.remedy.key // empty' <<<"$rule")"

      if ! [[ "$path" =~ ^\.[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$ ]]; then
        rm -f "$tmp"
        echo "ccg: invalid append_unique path: ${path:-<missing>}" >&2
        return 1
      fi
      if [ -n "$key" ] && ! [[ "$key" =~ ^[A-Za-z0-9_-]+$ ]]; then
        rm -f "$tmp"
        echo "ccg: invalid append_unique key: $key" >&2
        return 1
      fi

      case "$dest" in
        *.json)
          program="$(_ccg_append_unique_jq_program "$path" "$key")"
          if ! jq -s --arg key "$key" "$program" "$target" "$assets/$src" >"$tmp"; then
            rm -f "$tmp"
            echo "ccg: append_unique failed: could not parse $dest or $src as JSON" >&2
            return 1
          fi
          ;;
        *)
          program="$(_ccg_append_unique_yq_program "$path" "$key")"
          if ! CCG_MERGE_KEY="$key" yq eval-all --inplace=false "$program" \
            "$target" "$assets/$src" >"$tmp"; then
            rm -f "$tmp"
            echo "ccg: append_unique failed: could not parse $dest or $src as YAML" >&2
            return 1
          fi
          ;;
      esac
      ;;
    *)
      rm -f "$tmp"
      echo "ccg: unknown merge strategy: $strategy" >&2
      return 1
      ;;
  esac

  if ! chmod "$mode" "$tmp"; then
    rm -f "$tmp"
    echo "ccg: failed to set mode on merged $dest" >&2
    return 1
  fi
  if ! mv "$tmp" "$target"; then
    rm -f "$tmp"
    echo "ccg: failed to write merged $dest" >&2
    return 1
  fi
  echo "merged $src into $dest ($strategy)"
}

_ccg_remedy_command() {
  local rule="$1" repo="$2" dry="$3" cmd out status
  cmd="$(jq -r '.remedy.cmd' <<<"$rule")"
  if [ "$dry" = "1" ]; then
    echo "would run: $cmd"
    return 0
  fi
  status=0
  out="$(cd "$repo" && bash -c "$cmd" 2>&1)" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "ccg: remedy command failed: $cmd" >&2
    printf '%s\n' "$out" >&2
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
