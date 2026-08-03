#!/usr/bin/env bash
# Remedy application for ccg-apply. Sourced, not executed.
#
# Provides:
#   apply_remedy <rule_json> <repo_dir> <assets_dir> <dry_run>
#     Prints a one-line description of the action. Returns 0 on success,
#     1 on failure, and 2 when the remedy declined to act because the
#     destination already exists — a distinct status because "nothing was
#     written" is not "nothing needed writing", and ccg-audit's
#     remedy_available depends on the difference.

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
  # A DESTINATION THAT ALREADY EXISTS IS A REMEDY THAT DID NOT RUN, and it
  # must not report success. `copy_asset` never overwrites — that is what
  # keeps scaffolding safe — so on a repository that brought its own copy of
  # the file this function writes nothing, on this pass and on every future
  # one.
  #
  # It returned 0 until this line, and the cost was not cosmetic. Ten rules
  # pair a `copy_asset` remedy with a check that tests the file's CONTENT
  # rather than its existence (cfn.lintrc, bash.semgrep-config,
  # ts.eslint-config, quality.ci-workflow among them), so on such a repository
  # they rest at `fail` permanently while ccg-apply reported the remedy as
  # applied and told the operator to run it again. Renaming the destination is
  # the escape core's `baseline.yml` and both `*-ci.yml` assets took; it is
  # not available to `.cfnlintrc`, `.semgrep.yml` or `eslint.config.mjs`,
  # because those are the names cfn-lint, semgrep and ESLint read.
  #
  # 2 rather than 1, so a caller can tell "declined, and re-running will
  # decline again" from a real failure — an unsafe dest, a missing asset, a
  # failed write. The one-line description still goes to stdout, because
  # ccg-apply has already printed `<rule id>: ` and a bare id is worse than a
  # wrong one.
  if [ -e "$repo/$dest" ] && [ "${CCG_FORCE:-0}" != "1" ]; then
    echo "skip $dest (already exists, and copy_asset never overwrites —" \
      "nothing was applied; use --force to replace it)"
    return 2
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

# Renders a document as JSON so the merge can be PLANNED over it. Nothing
# written back to the repository comes from this: the plan is a list of paths,
# and the values are read out of the fragment's own node by the engine that
# writes the file. That is what keeps the YAML path comment- and
# anchor-preserving while still letting one jq program decide the whole merge
# for both engines. A parse failure is reported by the exit status, which is
# why the *.json branch is `jq .` and not `cat`.
#
# $2 is the name whose suffix picks the reader, defaulting to $1. The two
# differ only when the file being read is the staged temp file, whose name is
# a mktemp template and says nothing about its format.
_ccg_doc_json() {
  local file="$1" like="${2:-$1}"
  case "$like" in
    *.json) jq -c '.' "$file" ;;
    *) yq -o=json -I=0 '.' "$file" ;;
  esac
}

# The whole of append_unique's decision-making, as one jq program over the
# JSON views of the target and the fragment. It emits
# {ops: [...], errors: [...]}; a non-empty `errors` means the merge is
# refused outright and the target is not touched.
#
# An op is a PATH PAIR, never a value:
#   {kind: "append", tpath: <array>,       fpath: <fragment element>}
#   {kind: "set",    tpath: <field>,       fpath: <fragment field>}
# The caller turns each into `<tpath> += [$f<fpath>]` or `<tpath> = $f<fpath>`,
# which both jq and yq accept verbatim. Because the right-hand side is a node
# of the fragment document rather than a literal, the fragment's own comments
# ride across into a YAML target too.
#
# WHY A MATCHED ELEMENT IS MERGED RATHER THAN SKIPPED. `repo: local` is the
# only spelling pre-commit has for a hook that runs a script out of the
# repository, so every stack that ships one lands in the same namespace.
# Skipping the element on a key match meant whichever stack merged second
# contributed nothing at all, while the remedy printed success and returned 0.
#
# IDENTITY IS ALWAYS DECLARED, NEVER INFERRED. $ids maps a relative field path
# — mapping field names only, array levels elided, so `.repos[].hooks[]` is
# `hooks` — to the field that identifies an element of the array found there.
# The top-level array's entry is "" and is the remedy's own `key`. An array of
# mappings with no entry is refused: deep equality is the only identity left,
# and it stops being idempotent the moment somebody edits their copy of an
# element, at which point the fragment's version is appended beside it.
_ccg_append_unique_plan_program() {
  cat <<'JQ'
    def dotted($rel; $k): if $rel == "" then $k else $rel + "." + $k end;
    def pathstr($a): "." + ($a | map(tostring) | join("."));
    def relstr($rel): if $rel == "" then "the array at " + pathstr($p) else "." + $rel end;
    def declare($rel):
      if $rel == "" then "declare `key: <field>` on the remedy"
      else "declare `subkeys: {" + $rel + ": <field>}` on the remedy" end;
    def none: {ops: [], errors: []};
    def plus($a; $b): {ops: ($a.ops + $b.ops), errors: ($a.errors + $b.errors)};

    # An op that copies a whole fragment subtree across — an appended element,
    # or a field the target's element does not have — introduces every array
    # inside it. Those arrays are not walked by mergearr on THIS run, because
    # there is nothing in the target to walk them against, so without this the
    # first apply succeeds and the second refuses: an author who only ever
    # tests against a bare target ships a rule that fails on every repository
    # the remedy has already run on.
    def check_sub($v; $rel):
      if ($v | type) == "array" then
        ( if (([$v[] | select(type == "object")] | length) > 0)
             and (($ids[$rel] // "") == "") then
            ["\(relstr($rel)) is an array of mappings, so it needs an identity field: \(declare($rel))"]
          else [] end )
        + ([$v[] | select(type == "object") | check_sub(.; $rel)] | add // [])
      elif ($v | type) == "object" then
        ([$v | keys_unsorted[] as $k | check_sub($v[$k]; dotted($rel; $k))] | add // [])
      else [] end;

    # Every mapping key of the fragment that is not on the way to `path`.
    # append_unique reads one array and nothing else, so a fragment carrying
    # a sibling key is a fragment whose author expected more of the merge than
    # it does.
    def outside_keys:
      [ range(0; ($p | length)) as $i
        | ($p[0:$i]) as $pre
        | ($f | getpath($pre)) as $node
        | select(($node | type) == "object")
        | $node | keys_unsorted[] | select(. != $p[$i]) | pathstr($pre + [.]) ];

    def mergearr($ta; $fa; $tp; $fp; $rel):
      def mergeobj($tv; $fv; $tp2; $fp2; $rel2):
        reduce ($fv | keys_unsorted[]) as $k (none;
          . as $acc
          | ($tv[$k]) as $a
          | ($fv[$k]) as $b
          | if (($a | type) == "array" and ($b | type) == "array") then
              plus($acc; mergearr($a; $b; ($tp2 + [$k]); ($fp2 + [$k]); dotted($rel2; $k)))
            elif (($a | type) == "object" and ($b | type) == "object") then
              plus($acc; mergeobj($a; $b; ($tp2 + [$k]); ($fp2 + [$k]); dotted($rel2; $k)))
            elif $a == $b then $acc
            else
              plus($acc; {ops: [{kind: "set", tpath: ($tp2 + [$k]), fpath: ($fp2 + [$k])}],
                          errors: check_sub($b; dotted($rel2; $k))})
            end);
      ($ids[$rel] // "") as $k
      | if $k == "" and ([($ta + $fa)[] | select(type == "object")] | length) > 0 then
          {ops: [], errors: ["\(relstr($rel)) is an array of mappings, so it needs an identity field: \(declare($rel))"]}
        elif $k != "" and ([($ta + $fa)[] | select((type != "object") or (.[$k] == null))] | length) > 0 then
          {ops: [], errors: ["\(relstr($rel)) must be an array of mappings that each carry `\($k)`"]}
        elif $k != "" and (([$fa[] | .[$k]] | unique | length) != ($fa | length)) then
          {ops: [], errors: ["the fragment gives two elements of \(relstr($rel)) the same `\($k)`"]}
        else
          reduce range(0; ($fa | length)) as $i (none;
            . as $acc
            | ($fa[$i]) as $item
            | ( if $k == "" then [range(0; ($ta | length)) | select($ta[.] == $item)] | first
                else [range(0; ($ta | length)) | select($ta[.][$k] == $item[$k])] | first
                end ) as $m
            | if $m == null then
                plus($acc; {ops: [{kind: "append", tpath: $tp, fpath: ($fp + [$i])}],
                            errors: check_sub($item; $rel)})
              elif (($ta[$m] | type) == "object" and ($item | type) == "object") then
                plus($acc; mergeobj($ta[$m]; $item; ($tp + [$m]); ($fp + [$i]); $rel))
              else $acc
              end)
        end;

    outside_keys as $extra
    | ($t | getpath($p)) as $ta
    | ($f | getpath($p)) as $fa
    | if ($extra | length) > 0 then
        {ops: [], errors: ["the fragment has content outside \(pathstr($p)), which append_unique would drop: \($extra | join(", "))"]}
      elif ($fa | type) != "array" then
        {ops: [], errors: ["the fragment has no array at \(pathstr($p))"]}
      elif ($ta != null and ($ta | type) != "array") then
        {ops: [], errors: ["the target's \(pathstr($p)) is not an array"]}
      else
        mergearr(($ta // []); $fa; $p; $p; "")
      end
JQ
}

# Turns the plan's ops into the edit clauses appended to `$t`. Identical text
# is fed to jq and to yq, which is the only reason the two engines cannot
# drift apart on semantics.
_ccg_append_unique_edits() {
  jq -r '
    def comp: if type == "number" then "[\(.)]" else "[\"\(.)\"]" end;
    def pe: map(comp) | join("");
    .ops[]
    | if .kind == "append" then "| .\(.tpath | pe) += [$f\(.fpath | pe)]"
      else "| .\(.tpath | pe) = $f\(.fpath | pe)" end' <<<"$1"
}

# Every mapping key that will be spliced into that expression, NUL-terminated.
# They come out of the fragment, so they are checked against a whitelist
# before any of them reaches a jq or yq program text.
#
# NUL rather than newline, and that is not tidiness: a key spelled "a\nb"
# reached a line-oriented reader as two names that both matched the
# whitelist, and a key spelled "" was skipped by the `[ -n "$field" ]` guard
# that a line reader needs. Neither could smuggle anything past the engine —
# every line still had to match — but SCHEMA.md says a key that does not
# match is refused, and for those two it was not.
_ccg_append_unique_fields() {
  jq -j '[.ops[] | (.tpath + .fpath)[] | select(type == "string")]
         | unique | .[] | . + "\u0000"' <<<"$1"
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

# Runs the plan program over two JSON views. Callers must have validated the
# remedy's path/key/subkeys first — this only builds the arguments and runs
# it. stderr is dropped: a document this engine cannot reduce to one JSON
# value — a multi-document YAML file, most obviously — makes jq print its own
# "invalid JSON text" before the engine gets to say anything useful.
_ccg_append_unique_raw_plan() {
  local rule="$1" tjson="$2" fjson="$3" path key subkeys patharr ids
  path="$(jq -r '.remedy.path' <<<"$rule")"
  key="$(jq -r '.remedy.key // empty' <<<"$rule")"
  subkeys="$(jq -c '.remedy.subkeys // {}' <<<"$rule")"
  patharr="$(jq -Rc 'split(".")' <<<"${path#.}")"
  ids="$(jq -c --arg k "$key" '. + {"": $k}' <<<"$subkeys")"
  jq -cn --argjson t "$tjson" --argjson f "$fjson" \
    --argjson p "$patharr" --argjson ids "$ids" \
    "$(_ccg_append_unique_plan_program)" 2>/dev/null
}

# Validates the remedy's own fields, plans the merge, and reports every
# refusal. Echoes the plan JSON on success. Used twice: once for a real merge,
# and once against an empty document `{}` on the create-from-scratch path,
# where there is no target to plan against but the fragment must still be one
# a later merge could apply.
_ccg_append_unique_checked_plan() {
  local rule="$1" tjson="$2" fjson="$3" dest="$4" src="$5"
  local path key subkeys plan errors field

  path="$(jq -r '.remedy.path' <<<"$rule")"
  key="$(jq -r '.remedy.key // empty' <<<"$rule")"
  subkeys="$(jq -c '.remedy.subkeys // {}' <<<"$rule")"

  if ! [[ "$path" =~ ^\.[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$ ]]; then
    echo "ccg: invalid append_unique path: ${path:-<missing>}" >&2
    return 1
  fi
  if [ -n "$key" ] && ! [[ "$key" =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "ccg: invalid append_unique key: $key" >&2
    return 1
  fi
  # A subkeys entry is <relative field path> -> <identity field>. The path
  # names mapping fields only; array levels are elided, so the hooks array
  # inside an element of .repos is `hooks` and not `repos.hooks` or
  # `hooks[]`. A field whose own name contains a dot cannot be addressed.
  if ! jq -e 'to_entries | all(
        (.key | test("^[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)*$"))
        and ((.value | type) == "string") and (.value | test("^[A-Za-z0-9_-]+$")))' \
    <<<"$subkeys" >/dev/null 2>&1; then
    echo "ccg: invalid append_unique subkeys: $subkeys" >&2
    return 1
  fi

  if ! plan="$(_ccg_append_unique_raw_plan "$rule" "$tjson" "$fjson")"; then
    echo "ccg: append_unique failed: could not plan the merge into $dest;" \
      "it may hold more than one document" >&2
    return 1
  fi

  errors="$(jq -r '.errors[]' <<<"$plan")"
  if [ -n "$errors" ]; then
    printf 'ccg: append_unique into %s: %s\n' "$dest" "$errors" >&2
    return 1
  fi

  # The plan's mapping keys are spliced into a jq/yq program, so they are
  # checked against a whitelist first rather than escaped. A fragment is an
  # asset this plugin ships, but the check costs one loop and the failure it
  # prevents is arbitrary expression injection into the engine.
  while IFS= read -r -d '' field; do
    if ! [[ "$field" =~ ^[A-Za-z0-9_.-]+$ ]]; then
      echo "ccg: append_unique into $dest: $src has a field name this engine" \
        "cannot address: $field" >&2
      return 1
    fi
  done < <(_ccg_append_unique_fields "$plan")

  printf '%s\n' "$plan"
}

# The create-from-scratch path copies the fragment verbatim, so nothing plans
# a merge and nothing looks at the fragment at all. A fresh repository is the
# COMMONEST target there is, and a fragment the engine could not merge later
# produced `created .pre-commit-config.yaml` on the first ccg-apply and a
# refusal on the second. Planning against an empty document answers the same
# question before the copy, so run one and run two agree.
_ccg_append_unique_check_fresh() {
  local rule="$1" fragment="$2" dest="$3" src="$4" fjson
  if ! fjson="$(_ccg_doc_json "$fragment")"; then
    echo "ccg: append_unique failed: could not parse $src" >&2
    return 1
  fi
  _ccg_append_unique_checked_plan "$rule" '{}' "$fjson" "$dest" "$src" >/dev/null
}

# Plans and performs one append_unique, writing the merged document to $tmp.
# Returns 1 with a diagnostic on stderr and nothing written to $tmp's final
# destination; the caller removes $tmp and leaves the target alone, so every
# refusal below leaves the repository byte-for-byte as it was.
#
# Split out of _ccg_remedy_merge_asset because it has a dozen ways to refuse
# and each one would otherwise need its own `rm -f "$tmp"`.
_ccg_append_unique() {
  local rule="$1" target="$2" fragment="$3" dest="$4" src="$5" tmp="$6"
  local path tjson fjson plan edits program vjson vplan verrors

  path="$(jq -r '.remedy.path' <<<"$rule")"

  if ! tjson="$(_ccg_doc_json "$target")"; then
    echo "ccg: append_unique failed: could not parse $dest" >&2
    return 1
  fi
  if ! fjson="$(_ccg_doc_json "$fragment")"; then
    echo "ccg: append_unique failed: could not parse $src" >&2
    return 1
  fi
  # An empty document reads as JSON null, and `select(fi == 0)` over an empty
  # file yields nothing at all — which would write an empty $tmp over the
  # target and call it a merge.
  if [ -z "$tjson" ] || [ "$tjson" = "null" ]; then
    echo "ccg: append_unique failed: $dest is empty" >&2
    return 1
  fi

  if ! plan="$(_ccg_append_unique_checked_plan "$rule" "$tjson" "$fjson" "$dest" "$src")"; then
    return 1
  fi

  edits="$(_ccg_append_unique_edits "$plan")"
  # Nothing to do: copy the target across verbatim rather than round-tripping
  # it through the engine, so a second application is byte-for-byte identical
  # rather than merely equivalent.
  if [ -z "$edits" ]; then
    if ! cp "$target" "$tmp"; then
      echo "ccg: append_unique failed: could not stage $dest" >&2
      return 1
    fi
    return 0
  fi

  # shellcheck disable=SC2016 # $t is the engines' variable, not a bash one
  program="$(printf '%s\n' '$t' "$edits")"
  case "$dest" in
    *.json)
      if ! jq -s ".[0] as \$t | .[1] as \$f | $program" "$target" "$fragment" >"$tmp"; then
        echo "ccg: append_unique failed: could not merge $src into $dest" >&2
        return 1
      fi
      ;;
    *)
      if ! yq eval-all "select(fi == 0) as \$t | select(fi == 1) as \$f | $program" \
        "$target" "$fragment" >"$tmp"; then
        echo "ccg: append_unique failed: could not merge $src into $dest" >&2
        return 1
      fi
      ;;
  esac

  # VERIFY THE WRITE, by re-planning against what was actually written. The
  # plan is computed over a JSON view, and `yq -o=json` RESOLVES aliases — so
  # a target whose `repos:` is `*shared`, or whose element's `hooks:` is `*h`,
  # showed the planner ordinary content and got a perfectly valid op, which yq
  # then applied through the alias node and silently discarded. Exit 0, file
  # unchanged, rule still red. Every plausible shape of that (`repos: *lst`,
  # `repos: [*blk]`, `hooks: *h`) comes from the user's target rather than
  # from any fragment, so no amount of care in assets/ prevents it.
  #
  # Re-planning is the check that closes the class rather than the shape: if
  # the merge landed there is by construction nothing left to do, so a
  # non-empty plan means the write did not take, whatever the reason.
  #
  # THREE OUTCOMES, THREE DIAGNOSTICS, because they send the operator to
  # different files. The read failing means the fragment referred to an anchor
  # that did not come across with the node that used it — the fragment's
  # fault. A non-empty `errors` means the write landed but the result could
  # not be merged into again, so the SECOND ccg-apply would refuse: that is a
  # green-then-red rule, and the second plan has already computed the exact
  # reason, so it is reported rather than discarded. A non-empty `ops` means
  # the write silently did nothing, which is the alias-in-the-target case.
  if ! vjson="$(_ccg_doc_json "$tmp" "$dest" 2>/dev/null)"; then
    echo "ccg: append_unique into $dest: the merged document could not be read" \
      "back. $src uses an anchor defined outside the part of it that was" \
      "merged, so the copy refers to an anchor that is not there. Fix $src." >&2
    return 1
  fi
  if ! vplan="$(_ccg_append_unique_raw_plan "$rule" "$vjson" "$fjson")"; then
    echo "ccg: append_unique into $dest: the merged document could not be" \
      "re-planned, so the merge cannot be confirmed" >&2
    return 1
  fi
  verrors="$(jq -r '.errors[]' <<<"$vplan")"
  if [ -n "$verrors" ]; then
    printf 'ccg: append_unique into %s: the merge landed but could not be repeated, so it is refused: %s\n' \
      "$dest" "$verrors" >&2
    return 1
  fi
  if [ "$(jq '.ops | length' <<<"$vplan")" != "0" ]; then
    echo "ccg: append_unique into $dest: the merge did not take. The engine" \
      "wrote the file and the fragment is still not in it — an alias or a" \
      "merge key at $path in $dest is the usual cause. Resolve it by hand" \
      "and re-run." >&2
    return 1
  fi
}

_ccg_remedy_merge_asset() {
  local rule="$1" repo="$2" assets="$3" dry="$4"
  local src dest strategy target tmp mode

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
    # The fragment still has to be one a LATER merge could apply, and nothing
    # on this path would otherwise look at it. A fresh repository is the
    # commonest target of all, so a fragment the engine cannot merge produced
    # `created ...` here and a refusal on the next ccg-apply.
    if [ "$strategy" = "append_unique" ] &&
      ! _ccg_append_unique_check_fresh "$rule" "$assets/$src" "$dest" "$src"; then
      return 1
    fi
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
      if ! _ccg_append_unique "$rule" "$target" "$assets/$src" "$dest" "$src" "$tmp"; then
        rm -f "$tmp"
        return 1
      fi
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
