# Baseline rule schema

Normative reference for the YAML the engine reads and the JSON it emits.
Where this file and `docs/superpowers/specs/2026-07-31-ccg-plugin-design.md`
disagree, this file wins: the spec records the original design, this records
what `bin/lib/manifest.sh`, `bin/lib/checks.sh`, and `bin/lib/remedies.sh`
actually implement.

Every constraint below is enforced by `validate_rules`. A manifest that
violates any of them makes `ccg-audit` exit `2` with the offending rule ids on
stderr before a single check runs. There is no lenient mode: an unrecognized
key is a typo, and a typo that is merely ignored produces a silently green
rule.

## Files

```
baseline/
  core.yaml              stack-independent rules
  stacks/<stack>.yaml    rules loaded only when <stack> is detected
```

`<stack>` is one of `typescript`, `python`, `bash`, `cloudformation` — the
names `detect_stacks` emits. Each file is:

```yaml
version: 1
rules:
  - id: ...
```

A stack file that exists for an undetected stack is simply not loaded.

## Rule

| Key | Required | Value |
|---|---|---|
| `id` | yes | Unique across every loaded file. Dotted, e.g. `gh.branch-protection.enforce-admins`. |
| `category` | yes | `github` \| `quality` \| `agent` \| `docs` |
| `severity` | yes | `required` \| `recommended`. A failing `required` rule makes `ccg-audit` exit 1. |
| `rationale` | yes | Non-empty prose. Why the rule exists, not what it checks. |
| `check` | yes | Mapping; see below. |
| `applies_when` | no | Mapping of preconditions; see below. |
| `remedy` | no | Mapping; see below. Omit it entirely if there is nothing to apply. |

No other top-level key is accepted. `stack` appears on every rule in the
emitted JSON but is added by the loader — never author it.

## `applies_when`

All listed preconditions must hold or the rule reports `status: skip` with
detail `preconditions not met`. It is not scored either way.

| Key | Value |
|---|---|
| `remote` | Only `github`. Skips the rule unless `origin` is a GitHub remote. |
| `path_exists` | Repo-relative path. Skips the rule unless the path exists. |
| `path_absent` | Repo-relative path. Skips the rule unless the path is absent. |
| `visibility` | `public` \| `private`. Skips the rule unless the repo's GitHub visibility matches. Always skips under `--offline`, with no remote, or when the lookup fails — an unknown visibility never matches. Resolved once, before any rule runs, so every visibility-gated rule in a run sees the same answer at the cost of a single `gh api` call. |
| `online` | `true`, and no other value. Skips the rule under `--offline`. |

```yaml
applies_when: {remote: github}
```

```yaml
applies_when: {visibility: public}
```

`online: true` exists for `command` checks that reach the network. A `gh_api`
check gets offline handling for free — `_ccg_check_gh_api` returns `skip`
before it reads `path` or `jq`. A `command` check has no such exit: it can
only pass or fail, so one that shells out to `gh` scores a **vacuous pass**
under `--offline`, and on a `required` rule that is a silently green rule.
Gate it instead:

```yaml
applies_when: {remote: github, online: true}
check:
  type: command
  cmd: 'gh api ...'
```

Prefer `gh_api` whenever one endpoint and one `jq` expression can answer the
question. `online: true` is for the cases where they cannot — the three
branch rules in `baseline/core.yaml` need it because no single GitHub
endpoint reports both classic branch protection and ruleset-derived
protection, so the check has to call two and decide between them.

## `check` types

`check.type` is a closed set. Required fields must be present **and
non-empty** — `path: ""` is rejected, not treated as "the repo root".

### `file_exists`

| Field | Required | Notes |
|---|---|---|
| `path` | yes | Repo-relative. Directories count. |

```yaml
check: {type: file_exists, path: .github/workflows/ci.yml}
```

### `file_matches`

| Field | Required | Notes |
|---|---|---|
| `path` | yes | Repo-relative. A missing file is a `fail`, not an error. |
| `pattern` | exactly one of `pattern`/`query` | Extended regex, matched with `grep -Eq`. |
| `query` | exactly one of `pattern`/`query` | `jq` expression for a `*.json` path, `yq` expression otherwise. |
| `expect` | with `query` | Compared against the query's output. Rejected alongside `pattern`, which never reads it. |

The assertion is the `pattern` or the `query`, so exactly one must be present
and non-empty. Both violations are load-time errors like every other one here:
`ccg-audit` exits 2 with the rule id on stderr, before a single check runs.

**Neither** is the shape to watch for, because nothing downstream catches it.
The run time answers `fail` for a missing target before it reaches the
pattern/query test, so a content rule aimed at a file that is legitimately
absent scored a plausible `{"status": "fail", "detail": "... is missing"}` and
the audit exited 0 on a rule that asserts nothing at all.

**Both** is rejected as ambiguous rather than resolved by precedence. The run
time would take `pattern` and drop `query` and its `expect` in silence, and no
rule needs both — a rule carrying both is a half-finished edit.

`expect` must be written out whenever `query` is used. The run time defaults it
to `""`, which passes whenever the query happens to produce nothing; write
`expect: ""` explicitly if that is the assertion you mean.

```yaml
check: {type: file_matches, path: .github/workflows/ci.yml, pattern: 'permissions:'}
check: {type: file_matches, path: package.json, query: .private, expect: "true"}
check: {type: file_matches, path: package.json, query: '.scripts.postinstall // empty', expect: ""}
```

### `command`

| Field | Required | Notes |
|---|---|---|
| `cmd` | yes | Run with `bash -c` from the repo root. stdout and stderr are merged. Placeholders are substituted first — see [Placeholders](#placeholders). |
| `expect_exit` | no | Exit status that counts as a pass. Defaults to `0`. |
| `expect` | no | Exact match against combined output. Omit to compare exit status only. |

```yaml
check: {type: command, cmd: "git config --get core.hooksPath", expect: ".githooks"}
```

`--offline` exports `CCG_OFFLINE=1` into the environment of every `command`
check. It does **not** stop a `command` check from reaching the network — the
engine only skips `gh_api` checks on its own. A `command` check that shells out
to `gh`, `npx`, or `npm audit` must honor the variable itself:

```yaml
check:
  type: command
  cmd: '[ "${CCG_OFFLINE:-0}" = 1 ] || npm audit --audit-level=high'
```

### `gh_api`

| Field | Required | Notes |
|---|---|---|
| `path` | yes | API path passed to `gh api`. Placeholders are substituted first — see [Placeholders](#placeholders). |
| `jq` | no | Passed as `gh api --jq`. Defaults to `.`. |
| `expect` | no | Compared against the output. Defaults to `""`. |

Skipped with `status: skip` when `--offline` is set or `origin` is not a GitHub
remote. A non-zero `gh` exit is a `fail`, not an error, so a rule pointed at a
path that does not exist looks like a legitimate finding — get the path right.

`expect` behaves as it does for a `file_matches` `query`: omitting it compares
the output against `""`, which passes only when the output is empty. Write
`expect` on every `gh_api` rule — unlike `file_matches`, `validate_rules` does
not enforce it here.

```yaml
applies_when: {remote: github}
check:
  type: gh_api
  path: repos/{owner_repo}/branches/{default_branch}/protection
  jq: .enforce_admins.enabled
  expect: "true"
```

### `manual`

| Field | Required | Notes |
|---|---|---|
| `reference` | no | Pointer shown as the detail. Defaults to `see references/`. |

Always reports `status: manual`. Never scored as pass or fail.

```yaml
check: {type: manual, reference: "references/github.md#secret-scanning"}
```

## Placeholders

Two values the engine resolves once per run and substitutes into a
`gh_api` `check.path` and a `command` `check.cmd`.

| Placeholder | Expands to | Read from |
|---|---|---|
| `{owner_repo}` | the whole `owner/name` slug — there is no separate `{owner}` or `{repo}` | the `origin` remote |
| `{default_branch}` | the repository's default branch name | `GET /repos/{owner}/{repo}` |

Those two fields and no others. In particular a `remedy.cmd` is **not**
substituted; it reaches `bash -c` exactly as written, so a remedy that needs
the slug has to derive it itself, and every one in `baseline/core.yaml` does.
See `references/github.md` for why they cannot simply let `gh` work it out.

**An unresolved placeholder is never expanded to a stand-in.** A check whose
string names one this run could not resolve reports `status: skip` with detail
`no github remote` or `default branch unknown`, and is scored as neither pass
nor fail.

That is the bug `{default_branch}` exists to fix, not defensiveness about it.
The three branch rules used to hard-code `main`, and
`GET /repos/{o}/{r}/rules/branches/<branch>` answers `[]` with exit 0 for a
branch that does not exist — indistinguishable from a real branch carrying no
rules. A `master`-default repository was therefore told `main is unprotected`,
twice at `required` severity, and nothing downstream could tell the guess from
a finding. Skipping says the one true thing available.

`{default_branch}` costs one `gh api` call per run, and only when a loaded
rule actually contains the token: a manifest that never writes
`{default_branch}` makes no call and does not need `gh` on `PATH` at all. It
is unresolvable under `--offline`, with no GitHub `origin`, when the call
fails, and when the branch name falls outside `[A-Za-z0-9._/-]` — git permits
`"`, `$` and `(` in a refname and this value lands inside a shell string.

### The `origin` forms the engine recognises

`{owner_repo}`, `applies_when: {remote: github}` and the report's `repo` field
all come from one parse of `git remote get-url origin`, which accepts exactly
three shapes, with or without a trailing `.git`:

```
git@github.com:owner/repo.git
https://github.com/owner/repo.git
ssh://git@github.com/owner/repo.git
```

Both halves of the slug must match `[A-Za-z0-9_.-]+`, and
neither half may be the segment `.` or `..`: a slug of `../..` is a path
traversal rather than a repository, and `gh api "repos/../.."` is normalised
server-side to `GET /`, which answers 200. Dots *inside* a segment are fine —
`o.rg/re.po.js` parses.

Any other origin — no remote at all, GitLab, a GitHub Enterprise host, a URL
shape not in that list — yields an empty slug, which reports `"repo": null`
and skips every rule carrying `applies_when: {remote: github}`.

One case is not silent. When the origin's **host is `github.com`** and the
parse still yields nothing, `ccg-audit` writes a single line to stderr naming
the URL, because an entire category quietly skipping is otherwise
indistinguishable from a repository with nothing wrong.

## `remedy` types

Omit `remedy` when there is nothing to apply. `remedy.type` is a closed set.

### `copy_asset`

| Field | Required | Notes |
|---|---|---|
| `src` | yes | Path under `assets/`. |
| `dest` | yes | Repo-relative destination. |

Never overwrites an existing file unless `ccg-apply --force` is passed, and
refuses outright to write through a symlink or to any path that resolves
outside the repo. An existing `dest` makes the remedy **decline**: it prints
`skip <dest> (already exists…)` and returns 2, and the audit reports
`remedy_available: false` for the rule.

**Weigh that before pairing a `copy_asset` with a check that tests the file's
CONTENT.** Such a rule is unfixable on any repository that brought its own
copy of the file, and the only escapes are `--force`, editing by hand, or
choosing a `dest` the ecosystem does not already occupy — which is why core's
workflow is `baseline.yml` and the stack workflows are `bash-lint.yml`,
`cfn-lint.yml`, `node-ci.yml` and `python-ci.yml` rather than `ci.yml`. Ten
rules in this baseline are in that position, six of them `required`, and for
`.cfnlintrc`, `.semgrep.yml` and `eslint.config.mjs` the rename is not
available: those are the names the tools read. A rule whose remedy must be
able to change a file the repository already has wants `merge_asset`.

```yaml
remedy: {type: copy_asset, src: core/gitignore, dest: .gitignore}
```

### `merge_asset`

| Field | Required | Notes |
|---|---|---|
| `src` | yes | Path under `assets/`. |
| `dest` | yes | Repo-relative destination. If absent it is created from `src` verbatim. |
| `strategy` | no | `deep_merge` (default) \| `append_unique` |
| `path` | with `append_unique` | Dot-path to the array, e.g. `.repos`. Matches `^\.[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$`. |
| `key` | no | Field that identifies an element of the array at `path`. |
| `subkeys` | no | Mapping of relative field path to identity field, one entry per array nested inside a matched element. `append_unique` only. |

The destination's suffix picks the engine: `*.json` is merged with `jq`,
everything else with `yq`, so YAML comments and anchors survive. The target's
file mode is preserved and the write is atomic.

**`deep_merge`** recursively overlays the fragment onto the target. Fragment
values win on conflict; unrelated keys are untouched.

> Every `src:` in the three `merge_asset` examples in this section is
> **hypothetical** — none of these assets exists, and none is a file any task
> is expected to create. They illustrate the shape of a fragment path, not
> the contents of `assets/`. The real `.claude/settings.json` remedy is a
> `copy_asset` of `core/settings.json`.

```yaml
remedy:
  type: merge_asset
  src: typescript/settings-fragment.json   # hypothetical
  dest: .claude/settings.json
  strategy: deep_merge
```

**`append_unique`** unions the fragment's array at `path` into the target's.
An element whose identity is not already there is appended. **An element
whose identity is already there is merged into, not skipped** — that is the
whole of the strategy, and skipping was a data-loss bug rather than a
policy: `repo: local` is the only spelling pre-commit has for a hook that
runs a script out of the repository, so every stack that ships one lands on
the same element, and whichever merged second used to contribute nothing at
all while the remedy printed success and exited 0.

```yaml
remedy:
  type: merge_asset
  src: core/precommit-fragment.yaml   # hypothetical
  dest: .pre-commit-config.yaml
  strategy: append_unique
  path: .repos
  key: repo
  subkeys: {hooks: id}
```

#### Identity is declared, never inferred

`key` names the field that identifies an element of the array at `path`.
`subkeys` names it for each array nested inside a matched element, written as
a **relative field path: mapping field names only, array levels elided**, so
the `hooks` array inside an element of `.repos` is `hooks` and the `args`
array inside one of those hooks is `hooks.args`. A field whose own name
contains a dot cannot be addressed this way.

Inference was the alternative and it is worse. Deduping a nested array on
`id` "when the elements look like they have one" is right for pre-commit
hooks and wrong for a Dependabot `allow:` list, whose elements are keyed on
`dependency-type`, and an author reading the manifest cannot see which rule
applied. One extra line says it instead.

**An array of mappings must have a declared identity field, and an array of
scalars must not have one.** Both violations are refused with a non-zero
exit and the target left byte-for-byte unchanged:

| shape | with an identity field | without one |
|---|---|---|
| array of scalars | refused — `must be an array of mappings that each carry` | deduped by value |
| array of mappings | merged, element by element | refused — `is an array of mappings, so it needs an identity field` |

**The requirement covers arrays the fragment introduces, not only arrays both
documents already have.** An array the target has no counterpart for is
copied across whole, so nothing walks it on that run — and without this the
first apply succeeds and the second refuses, which is a rule that passes for
its author and fails on every repository the remedy has already run on.

Five more shapes are refused the same way — non-zero, nothing written:

- the fragment gives two elements of one array the same identity value, so
  the second merge could not tell which of the two to merge into;
- **the fragment carries content outside `path`.** `append_unique` reads one
  array and writes one array; a fragment with a sibling key — pre-commit
  really does have top-level `ci:` and `default_language_version:` — would
  have that key silently dropped and be told the merge succeeded. Split it
  into a second remedy, or use `deep_merge`;
- `path` names something that is not an array, in either document;
- the target file exists but is empty, which reads as a document of `null`
  and would otherwise be overwritten wholesale;
- the fragment carries a mapping key outside `[A-Za-z0-9_.-]+` (see below).

Refusing the keyless mapping array is a choice rather than a limitation: the engine plans
the merge in `jq`, where deep equality over two mapping nodes works fine, so
keyless dedupe of mappings could have been made idempotent for nothing.
Identity-by-whole-value stops being identity the moment somebody edits their
copy of an element — the fragment's version no longer compares equal and is
appended beside the edited one — so the engine insists the manifest say what
identity actually is.

#### What merging into a matched element does

For each field the fragment's element carries:

| the target's element | result |
|---|---|
| does not have the field | the fragment's value is added, unless it is `null` |
| has an array, and so does the fragment | unioned by these same rules, recursively |
| has a mapping, and so does the fragment | recursed into, field by field |
| has a different scalar | **the fragment wins**, the same convention `deep_merge` follows |

**Nothing in the target is ever removed** — a field only the target's copy
carries survives the merge untouched. And **applying the same fragment twice
leaves the target byte for byte identical**: the second pass plans no edits
at all and copies the file across rather than round-tripping it through the
engine.

Keyless `append_unique` over an array of scalars is unchanged, and is what
`subkeys` is not needed for:

```yaml
remedy:
  type: merge_asset
  src: core/topics-fragment.yaml       # hypothetical
  dest: .github/settings.yml
  strategy: append_unique
  path: .topics
```

#### How the merge is carried out, and why it is shaped that way

One `jq` program reads a JSON view of both documents and emits a **plan: a
list of path pairs, never values**. Each pair becomes `<target path> +=
[$f<fragment path>]` or `<target path> = $f<fragment path>`, and that same
expression text is handed to `jq` for a `*.json` destination and to `yq` for
every other one.

Two things fall out of that and both are load-bearing. The right-hand side is
a node of the fragment *document*, not a literal, so **a comment in the
fragment rides across into a YAML target** alongside the target's own; and
one program decides the whole merge, so the two engines cannot drift apart on
what `append_unique` means. A mapping key from the fragment is spliced into
that expression, so it is checked against `[A-Za-z0-9_.-]+` first and the
merge is refused if it does not match — including a key with an embedded
newline and a key that is the empty string, which a line-oriented check
waves through.

#### The write is verified before it is kept

The JSON view the plan is computed over **resolves YAML aliases**, and the
engine that applies the plan does not: an edit aimed through an alias node is
accepted and then does nothing. So after the merged document is staged, the
plan is **re-computed against what was actually written**, and **a merge that
did not land is a failure, not a success** — if the fragment is already in
the file there is by construction nothing left to plan, so a non-empty second
plan means the write did not take.

That is a verify-the-write step rather than a fix for aliases specifically,
and it is deliberately the broader one: the three shapes that reach it
(`repos: *lst`, `repos: [*blk]`, and one element's `hooks: *h`) all come from
the audited repository's own file rather than from any fragment, so no care
in `assets/` prevents them, and the next engine quirk of the same kind will
be caught by the same check.

**The second plan's errors are read as well as its ops**, and that is where
two more green-on-run-one/red-on-run-two shapes are caught: a fragment whose
nested array holds an element with no value at its declared subkey, or two
elements sharing one. Both are copied across whole on the first run, because
there is nothing in the target to walk them against, and refused on the
second. The second plan has already computed that refusal, so a merge that
landed but **could not be repeated is refused** rather than reported as a
success the next run will contradict.

**The create-from-scratch path is planned too.** When `dest` does not exist
the fragment is copied verbatim and nothing there would otherwise look at it,
so the fragment is planned against an empty document first. A fresh
repository is the commonest target there is, and it now gets the same answer
as an already-scaffolded one.

Three outcomes, three diagnostics, because they send the operator to
different files. A merged document that **cannot be read back** blames the
fragment: it used an anchor that did not come across with the node using it.
A non-empty `errors` blames the fragment's shape. A non-empty `ops` blames an
alias or a merge key **in the target**.

#### One known limit: integers above 2^53

The planner compares values through a JSON view, and `yq -o=json` renders a
YAML integer as a JSON number. Two integers above 2^53 that differ only below
the sixteenth significant digit therefore **compare equal to the planner**, so
a fragment that changes one plans no edit at all and the remedy reports
success with the fragment's value absent. Measured with a 23-digit `rev:`.

**Verify does not catch this, and cannot.** Verify asks "did the write take",
and the planner's answer was that there was nothing to write — the failure is
that the planner could not see the difference, one layer earlier.

It is recorded rather than fixed. Nothing in `assets/` comes near it: a
pre-commit `rev:` is a 40-character hex string, which is a *string*, and yq's
own marshaller rejects a 20-digit integer outright, so the window is
17-to-19-digit integers differing in their low digits.

### `command`

| Field | Required | Notes |
|---|---|---|
| `cmd` | yes | Run with `bash -c` from the repo root. A non-zero exit fails the remedy. |

```yaml
remedy: {type: command, cmd: "gh repo edit --enable-issues"}
```

### `manual`

| Field | Required | Notes |
|---|---|---|
| `text` | yes | Instruction printed for a human. |

Applies nothing. `remedy_available` is `false` for a `manual` remedy — though
`manual` is not the only way it comes out `false`; see the JSON contract table
below.

```yaml
remedy: {type: manual, text: "Add a LICENSE file. MIT unless the contract says otherwise."}
```

## Authoring notes

Four sets of constraints that are not visible in the tables above. The first
three were learned by writing `baseline/core.yaml` and each one is capable of
producing a rule that scores green while asserting nothing; the fourth was
learned by writing `baseline/stacks/python.yaml` and is about TOML.

### Negative assertions on plain text need a `command` check

**A structured target does not need one.** `query` + `expect` compares the
query's output against a literal, so the negative assertion is just the other
literal — no shell, no inversion. Verified against `{"private": false}` and
`{"private": true}`:

```yaml
check: {type: file_matches, path: package.json, query: .private, expect: "false"}
```

passes on the first and fails on the second, with the honest detail
`package.json: .private is true, want false`. **This is the preferred shape
for any `*.json` or YAML target** — reach for it before writing shell. The
same works for "this key must be absent" (`query: '.scripts.postinstall //
empty', expect: ""`) and for anything else `jq`/`yq` can reduce to a string.

The gap is `pattern`, which only ever says "this regex is present": there is
no `not` key and no `expect: false` for it (`expect` alongside `pattern` is a
load-time error, because the run time never reads it). So a "must not
contain" rule **against a plain-text target** is a `command` check whose
`cmd` does the negation in the shell:

```yaml
check:
  type: command
  cmd: |
    if grep -qF "TODO: describe this project" README.md; then
      echo "README.md is still the scaffolded template."
      exit 1
    fi
```

Prefer this explicit `if`/`exit 1` form over a bare `! grep -q ...` when the
rule has something to say. A bare `!` inverts the exit status and prints
nothing, so the operator gets `detail: "exit 1, want 0: "` — technically
non-empty, and useless: it names neither the file nor the reason. The `if`
form prints the finding, and stdout is what lands in `results[].detail`.
Every `command` check in `baseline/core.yaml` follows this; the CI rules in
particular loop over the workflow files and name the offending one, because
they are the rules most likely to be the thing blocking someone's build.

The same applies to "no file under this glob contains X", which cannot be a
`file_matches` at all — it is a `command` that iterates.

### Make a rule vacuous with `applies_when.path_exists`, not a shell guard

A `command` check whose target is missing does not fail cleanly. `grep`
against a nonexistent file exits `2`; `git check-ignore` outside a repository
exits `128`. Under a leading `!` — the shape every negative assertion
naturally takes — both invert to `0`, and the rule reports **`pass` on the
repo that is furthest from compliant**. `! grep -qF "REPO_NAME" SECURITY.md`
is green on a repo with no `SECURITY.md` at all.

Gate the rule instead:

```yaml
applies_when: {path_exists: SECURITY.md}
```

Now the answer is `skip: preconditions not met`, which is scored as neither
pass nor fail and reads honestly. Let a separate `file_exists` rule report the
missing file — that is the finding, and one rule should not report two.

Do not write the guard into the `cmd` (`[ -f SECURITY.md ] || exit 0`). It
works, but the precondition then lives in a shell string nothing validates,
it is invisible in the emitted JSON, and it turns "not applicable" into
`pass`, inflating the score with rules that examined nothing.

Note the asymmetry: `file_matches` needs no such gate. Its run time answers
`fail` for a missing target before the pattern is ever tested. Only `command`
inverts.

### `gh_api` rules are structurally validated only

`validate_rules` checks that a `gh_api` rule has a non-empty `path` and no
unknown keys. Nothing checks that the path exists, that the `jq` expression
matches the response shape, or that `expect` matches the value's JSON
rendering — and no test in this repository can, because the suite always runs
`--offline`, where every `gh_api` check reports `skip` by construction.

A wrong path or a wrong `jq` therefore surfaces only at run time, against a
real repository, as a `fail` that is indistinguishable from a legitimate
finding. `gh` exits non-zero on a 404 and the engine reports that as `fail`,
not `error`.

The same is true, for the same reason, of a `command` check gated on
`applies_when: {online: true}` — it is skipped offline, so the suite never
runs it either. Both kinds are verified by hand and the outputs recorded.

So verify by hand at authoring time, against the live REST documentation, and
record the doc URL beside the rule in `references/github.md`. Two specifics
worth knowing before writing one:

- **Quote `expect`.** The loader is `yq -o=json`, so an unquoted YAML
  `expect: false` reaches the run time as a JSON boolean, and the run time
  reads it with `jq -r '.check.expect // ""'` — where `//` treats `false` as
  absent. `expect: false` therefore becomes `expect: ""` in silence, and the
  rule then passes only when the field is empty — which for a boolean field
  is never. Measured, an unquoted `expect: false` rule **fails on every
  repository, including a fully compliant one**: against `{"private":
  false}` it reports `.private is false, want ` and against `{"private":
  true}` it reports `.private is true, want `. It does not silently miss a
  misconfiguration; it fails closed, permanently, with a detail whose `want`
  is blank — and on a `required` rule that is a CI gate nobody can ever get
  past, with the only clue being the empty half of one line of output.
  `expect: "false"` is the assertion you mean. (`expect: true` survives
  unquoted, because `//` only discards `false` and `null`. That asymmetry is
  the trap: half your boolean rules tolerate the missing quotes and half are
  bricked by them, so the habit of omitting them is reinforced right up until
  it is not.)
- `expect` defaults to `""`, and `validate_rules` does not require it here
  the way it does for a `file_matches` `query`. Omitting it produces a rule
  that passes only when the field is empty. Write it on every rule.

### TOML targets: four constraints, all measured on both yq versions

`file_matches` picks its engine from the destination suffix — `jq` for
`*.json`, `yq` for everything else — so a rule aimed at `pyproject.toml` is a
`yq` rule. **yq reads TOML completely**: nested tables, arrays of tables,
dotted and hyphenated keys, inline tables, multi-line strings, offset
date-times and hex integers all decode, and `yq -o=json` round-trips the
document. Four things about *writing* and *evaluating* do not follow from
that, and each has produced or would produce a rule that fails on a correct
repository.

Every row below is measured against **both** yq builds this project cares
about: `v4.44.3`, the version `.github/workflows/ci.yml` pins and installs,
and `v4.53.3`, a current release. Where they differ, the manifests are
written to the intersection — a rule that works on the author's laptop and
fails in CI is worse than no rule.

**1. The encoder, not the parser, is the constraint.** yq picks its *output*
format from the filename too, so a `.toml` path is re-encoded as TOML, and
that encoder refuses non-scalar output:

| `query` | v4.44.3 (CI's) | v4.53.3 |
|---|---|---|
| `.project.name` | `example` | `example` |
| `.project.dependencies \| length` | `2` | `2` |
| `.project.dependencies` (a sequence) | **exit 1** — `only scalars … are supported for TOML output` | **exit 1** — `TOML encoder expects a mapping at the root level` |
| `.tool.ruff` (a mapping) | **exit 1** — scalars only | encodes as TOML |

`_ccg_check_file_matches` turns a non-zero query into `<query error>`, which
is a **fail**. So `query: .project.dependencies` **fails closed on a
repository whose `pyproject.toml` is perfectly correct** — the same shape as
an unquoted `expect: false`, reached from a different direction.

**Every `query` on a `.toml` path must therefore reduce to a scalar.** A
boolean counts, which is what makes the useful shape legal:

```yaml
check:
  type: file_matches
  path: pyproject.toml
  query: '((.project.name // "") | tostring) != "changeme"'
  expect: "true"
```

**2. yq's `type` is not jq's.** `yq '.x | type'` yields a **YAML tag** —
`!!str`, `!!map`, `!!null` — so the `if type == "object"` idiom that
`baseline/stacks/typescript.yaml` uses over `jq` evaluates to `false` for
every value in yq, silently, and the rule then asserts nothing. `paths` and
`index()` do not exist in yq at all.

**So any expression more complicated than one field read belongs in `jq` over
`yq -o=json`, inside a `command` check.** That is a deliberate departure from
"reach for a `query` before writing shell" above, and it applies to TOML
targets specifically, on measurement rather than taste. Of
`baseline/stacks/python.yaml`'s rules, eight are `command` for this reason and
its four `query` rules are the exceptions, each a single scalar or a YAML
target — thirteen in all.

**3. `merge_asset` cannot write a `.toml` destination on the pinned yq.** The
remedy engine chooses by suffix too. Measured by running `apply_remedy` with a
two-line `[tool.mypy]` fragment against a real `pyproject.toml`:

| | v4.44.3 (CI's) | v4.53.3 |
|---|---|---|
| exit | **1** | 0 |
| target | **byte-for-byte unchanged** | rewritten |
| diagnostic | `only scalars … are supported for TOML output`, then `ccg: deep_merge failed: could not parse pyproject.toml or …frag.toml as YAML` | `merged … (deep_merge)` |

Two things follow. **No rule may merge into a `.toml` destination** — on CI's
yq it fails outright, so the remedy is a remedy that does not work. And the
refusal's second line **blames the wrong file**: it says the documents could
not be parsed as YAML when the parse succeeded and the *encode* failed, so an
author who hits this will go looking at their fragment's syntax. Nothing in
`assets/` merges into TOML, and `references/python.md` records the reasoning
where a Python author will find it.

A yq bump does not make this safe, it makes it **silently possible** — and
lossy in *formatting*, though not in content. On v4.53.3 the same merge
lands, the file's leading comment survives, and:

- a **blank line** between two keys of one table is dropped;
- a **multi-line array** (`dependencies = [\n  "httpx",\n  "rich",\n]`) is
  collapsed onto one line.

That is a diff nobody asked for on a file the repository's owner formats by
hand, which is a second reason not to reach for it if the pin ever moves.

**4. A `file_matches` against an unparseable TOML file cannot skip honestly.**
`file_matches` has no skip branch: a `pyproject.toml` truncated to `[project`
reports `fail` with detail `… is <query error>, want true`, naming neither the
file's problem nor a fix. A `command` check can do better, and
`baseline/stacks/python.yaml` does — it carries a shared five-line reader,
duplicated verbatim into every `command` check that needs the document, which
distinguishes *absent* (keep looking at `ruff.toml`, `mypy.ini`, `tox.ini`)
from *present and unparseable* (a hard fail that says exactly that).

## One thing every check has in common: they are all rooted at the repo root

**Detection walks the tree; every check reads the root.** `detect_stacks`
finds a stack from a file anywhere under the repository — one `*.py` under
`services/api/` makes the whole repository a Python repository — while
`file_exists`, `file_matches`, and every `command` check's working directory
are the repository root and nothing else.

For a monorepo the two do not meet, and they miss in **both** directions. A
repository laid out as

```
services/api/     pyproject.toml, ruff config, tests — fully compliant
services/ops/     deploy.sh and its linter — fully compliant
services/web/     package.json, tsconfig.json — fully compliant
```

detects as `python` and `bash` — from files three directories down — and then
**fails almost every rule in both stacks**, because there is no
`pyproject.toml` and no `scripts/ci/lint-bash.sh` at the root. The findings
are not wrong about the root; they are answering a question nobody asked.

And `services/web/` is **not detected at all**. The `typescript` detector is
`[ -f "$repo/package.json" ]` — root-only, like the checks — so the one stack
whose marker is a single well-known filename is invisible in a monorepo
rather than misreported. Two of the four detectors work this way: `python`
also accepts a root `pyproject.toml`, but falls back to *any* `*.py` in the
tree, which is what makes `services/api/` visible above.

This is **manifest-wide, not a property of any one stack**, and it is not
fixed. Fixing it means a per-subtree notion of "the repository", which is
engine-shaped work: detection, `applies_when`, every check's working
directory, and the report's shape would all have to learn about it.

**The workaround is `ccg-audit --repo <dir>`**, one invocation per project
directory, each scoring the subtree as its own repository. It is exact rather
than approximate — `services/api/` really is a Python project — at the cost of
one run per directory, and the core `docs`/`agent`/`github` rules then report
against the subtree rather than the repository, which is usually wrong for
them. Audit the root once for those and each project directory for its stack.

## JSON contract

`ccg-audit --format json` writes one document to stdout. Every `/ccg:*`
command consumes this and nothing else.

```json
{
  "schema": 1,
  "repo": "CCG-Labs/foo",
  "stacks": ["bash", "typescript"],
  "score": {
    "required":    {"pass": 18, "fail": 3},
    "recommended": {"pass": 5,  "fail": 4}
  },
  "results": [
    {
      "id": "docs.readme",
      "status": "fail",
      "severity": "required",
      "category": "docs",
      "stack": "core",
      "detail": "README.md is missing",
      "rationale": "A repo with no README is undocumented by definition.",
      "remedy": {"type": "copy_asset", "dest": "README.md"},
      "remedy_available": true
    }
  ]
}
```

| Field | Notes |
|---|---|
| `repo` | `owner/name`, or `null` when there is no GitHub `origin`. |
| `stacks` | Detected stacks, sorted. Honors the repo's `.ccgignore`. |
| `score` | Counts `pass` and `fail` only. `skip` and `manual` are in neither. |
| `results[].status` | `pass` \| `fail` \| `skip` \| `manual` \| `error`. `error` is defensive: `run_check` emits it for an unknown check type and for a `file_matches` with neither `pattern` nor `query`, and `validate_rules` rejects both when the manifest loads, so no manifest can currently produce one. |
| `results[].stack` | `core`, or the stack file the rule came from. |
| `results[].remedy` | `{type, dest}`, or `null` when the rule has no remedy. `dest` is `null` for `command` and `manual` remedies. |
| `results[].remedy_available` | `true` only when `ccg-apply` can carry the remedy out unattended **on this repository**. That is reachability, not the manifest's `remedy.type`: `manual` and a missing `remedy` are `false`, and so is a `copy_asset` whose `dest` already exists, because it never overwrites and would write nothing. Under `ccg-apply --force` (`CCG_FORCE=1`) that last case is `true` again, since `--force` is what lifts the guard. |

`remedy` is the descriptor to branch on. `/ccg:fix-repo` must confirm before
any `merge_asset` into a file it did not author, and `remedy.type` plus
`remedy.dest` is what tells it that without re-parsing the manifest.

Exit status: `0` when no `required` rule failed, `1` when one did, `2` for a
usage error, an invalid manifest, or any `status: error` result.

## `.ccgignore`

A repo-root `.ccgignore` lists repo-relative path prefixes that must not drive
stack detection — newline-separated, `#` comments and blank lines ignored,
trailing slashes optional. Entries are pruned on top of the always-pruned
`node_modules`, `vendor`, `.git`, `.venv`, `dist`, and `build`.

Use it for fixture data. A repo with sample CloudFormation templates under
`tests/` is not a CloudFormation repo, and nothing else in the tree says so.

```
# not production source
tests/testdata
examples/
```
