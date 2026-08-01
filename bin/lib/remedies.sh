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

# Resolves $repo/$dest with realpath -m (no path component needs to exist)
# and asserts it lands inside the resolved repo directory. _ccg_dest_is_safe
# only looks at the dest *string*; this catches what that can't: an in-repo
# symlinked *directory* whose target is outside the repo, which a leading
# component like "linkdir/file.md" sails through with no ".." anywhere in
# the string. Resolving both sides through realpath -m (rather than
# comparing the literal repo path) means a repo reached through a
# symlinked ancestor — e.g. macOS's /tmp -> /private/tmp — still reports
# contained, because both sides resolve through the same prefix.
_ccg_dest_is_contained() {
  local repo="$1" dest="$2" repo_real target_real
  repo_real="$(realpath -m "$repo")" || return 1
  target_real="$(realpath -m "$repo/$dest")" || return 1
  case "$target_real" in
    "$repo_real" | "$repo_real"/*) return 0 ;;
    *) return 1 ;;
  esac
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
  if ! _ccg_dest_is_contained "$repo" "$dest"; then
    echo "ccg: dest resolves outside the repo: $dest" >&2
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
  if ! mkdir -p "$(dirname "$repo/$dest")"; then
    echo "ccg: failed to create directory for $dest" >&2
    return 1
  fi
  if ! cp "$assets/$src" "$repo/$dest"; then
    echo "ccg: failed to write $dest" >&2
    return 1
  fi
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

# Reads a target's mode, dereferencing any symlink, so a merge into a
# symlinked target would restore the real file's mode rather than a
# symlink's own (typically 777) apparent mode. Broken out as its own
# function so it can be pinned directly: _ccg_remedy_merge_asset now
# refuses to merge into a symlinked target at all (see the -L check and
# _ccg_dest_is_contained above), so this line is unreachable through the
# public apply_remedy path — an end-to-end test cannot tell a `stat -Lc`
# regression from a `stat -c` one, because the guard rejects the merge
# either way before this is ever called.
_ccg_target_mode() {
  stat -Lc '%a' "$1"
}

# Returns 0 only when every element already at $path in $file is a mapping.
# A keyed append_unique dedupes objects by that key; against an array of
# scalars yq's lenient indexing makes .[key] null on every element, so every
# candidate compares equal to an existing null, nothing is appended, and the
# merge reports success on an unchanged file. Refusing up front turns that
# silent lie into a diagnostic. $path has already been validated against a
# strict dot-path pattern by the caller before it is spliced in here.
_ccg_array_is_all_mappings() {
  local file="$1" path="$2" json
  case "$file" in
    *.json) json="$(cat "$file")" || return 1 ;;
    *) json="$(yq -o=json -I=0 '.' "$file")" || return 1 ;;
  esac
  jq -e "[(${path} // [])[] | select(type != \"object\")] | length == 0" \
    <<<"$json" >/dev/null 2>&1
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
  if ! _ccg_dest_is_contained "$repo" "$dest"; then
    echo "ccg: dest resolves outside the repo: $dest" >&2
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
    if ! mkdir -p "$(dirname "$target")"; then
      echo "ccg: failed to create directory for $dest" >&2
      return 1
    fi
    if ! cp "$assets/$src" "$target"; then
      echo "ccg: failed to write $dest" >&2
      return 1
    fi
    echo "created $dest from $src"
    return 0
  fi

  # A sibling temp file keeps the final mv on the same filesystem (atomic,
  # not just "rename-if-lucky") and lets us restore the target's mode
  # before replacing it — mktemp's own 0600 must never leak onto the repo.
  mode="$(_ccg_target_mode "$target")"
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
      if [ -n "$key" ] && ! _ccg_array_is_all_mappings "$target" "$path"; then
        rm -f "$tmp"
        echo "ccg: append_unique with key '$key' needs $path in $dest to be an" \
          "array of mappings" >&2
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
