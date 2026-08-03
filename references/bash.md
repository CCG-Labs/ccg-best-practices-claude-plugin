# Bash stack

`baseline/stacks/bash.yaml` is loaded when `detect_stacks` reports `bash` —
when the repository holds at least one `*.sh` file outside the pruned
directories and whatever its `.ccgignore` names.

Seven rules. Four say a file or a wiring exists and are read out of the
filesystem or out of YAML; three make a judgement, run an external tool, or
cannot be satisfied by `ccg-apply`, and none of those three is `required`.

| id | severity | asserts |
|---|---|---|
| `bash.lint-script` | `required` | `scripts/ci/lint-bash.sh` exists |
| `bash.semgrep-config` | `required` | `.semgrep.yml` defines all seven house rule ids |
| `bash.precommit-hook` | `required` | a pre-commit hook runs the linter, with a `files:` scope |
| `bash.ci-job` | `required` | a live step in a `push` + `pull_request` workflow runs the linter |
| `bash.editorconfig-sh` | `recommended` | `.editorconfig` settles shfmt's five shell options for `*.sh` |
| `bash.lint-script-self-test` | `recommended` | the self-test and its two fixtures exist |
| `bash.shellcheck-clean` | `recommended` | the repository's own `*.sh` files are ShellCheck-clean |

## Severity follows decidability

Task 3 spent eight commits and six review cycles on one rule that bundled a
decidable assertion with an undecidable one. The decidable half — parsed out
of YAML — was right every time. The undecidable half — a pattern match over
free-form shell — was wrong in every cycle, alternating direction. The house
rule that came out of it is that **severity follows decidability**, and this
manifest is the first one written under it rather than corrected into it.

So `bash.semgrep-config` and `bash.precommit-hook` are `file_matches` with a
`query`: one `yq` expression, one literal, no shell and nothing to invert.
`bash.editorconfig-sh` cannot be, because `.editorconfig` is INI and the
engine picks its query engine by suffix — `yq` reads `root = true` as a plain
scalar — so it is a `command` check, and being a parser this file wrote
itself is exactly why it is `recommended`.

`bash.ci-job` is the one `required` rule whose check matches text, and the
difference from the rule task 3 demoted is the target. That rule looked for
`pre-commit` — a bare command name that appears in prose, in job names, and
behind wrappers whose next argument may be a Make target. This one looks for
`scripts/ci/lint-bash.sh`, a path with a slash and an extension that nothing
else in a workflow is called. There is no wrapper list, and no
target-versus-command ambiguity to get wrong.

## What each rule does not assert

### `bash.ci-job`

**It does not assert which files the job is given.** The compliance bar says
"over every tracked `.sh` file", and no static scan can decide that an
argument list is that set — `scripts/ci/lint-bash.sh one-file.sh` passes.
The shipped workflow does the right thing; the rule only asserts the job
exists and runs.

The invocation must be in **command position** in a live step's `run:`, so
these read as red and each has a negative control in
`tests/baseline-bash.test.sh`, because a widening that no control names is a
widening nothing can catch:

| shape | verdict | the widening it defends against |
|---|---|---|
| `echo "TODO: wire up scripts/ci/lint-bash.sh one day"` | **fail** | dropping the command-position anchor |
| the path inside a `#` comment in a `run:` block | **fail** | the same anchor, with leading text on the line |
| the invocation in a step marked `if: false` | **fail** | dropping the literal-`false` filter |
| a real invocation in a `push`-only workflow | **fail** | dropping the both-triggers requirement |
| triggers in one workflow file, the invocation in another | **fail** | reading the two files independently |

`bash`, `sh`, `sudo` and a leading `./` are accepted in front of the path.
A path-qualified or variable-indirect invocation (`"$LINT" a.sh`) is not, and
reads as red.

### `bash.editorconfig-sh`

**editorconfig cascades, and this honours it.** A value set in `[*]` applies
to `*.sh` unless `[*.sh]` overrides it, so a repository that puts
`indent_style` in `[*]` and only the shfmt-specific keys in `[*.sh]` passes.
Reading `[*.sh]` alone would have reported that repository red.

**Glob matching is not implemented.** A section spelled `[*.{sh,bash}]` is
not recognised, and such a repository reads as red. That residual is in the
fail direction, which is the more expensive one, and it is the reason this
rule is `recommended` rather than `required`.

### `bash.precommit-hook`

**It asserts that a scope exists, not that the scope is `\.sh$`.** The
shipped fragment uses `files: \.sh$`, but `\.(sh|bash)$` is equally correct
and a `required` rule must not report a repository red for choosing it. What
matters is that *some* scope is set: an unscoped `local` hook runs
`lint-bash.sh` over every changed file, so `shfmt` is handed a Markdown file
and the commit fails for a reason that has nothing to do with shell.

`entry` is matched rather than compared, so `bash scripts/ci/lint-bash.sh`
and `./scripts/ci/lint-bash.sh` are accepted. **The match is anchored to the
start of the string**, the same way `bash.ci-job` anchors to command
position and for the same reason: pre-commit runs `entry` as a command and
appends the file list, so the script has to *be* the command. Unanchored,
`entry: echo scripts/ci/lint-bash.sh` passed this `required` rule while
linting nothing.

**`require_serial: true` is part of the hook, not decoration.** pre-commit
partitions the file list across concurrent invocations of `entry` by default.
ShellCheck resolves a `source` only against files it was handed, so a
partitioned run raises SC1091 — "not following" — on every script that
sources a helper. Measured on this repository: without the flag,
`pre-commit run lint-bash --all-files` exits 1 naming ten files with nothing
wrong with them; with it, `Passed`. Upstream `shellcheck-py` sets the same
flag for the same reason. It is the batching trap described under
`bash.shellcheck-clean` below, on the other path.

### `bash.shellcheck-clean`

**It runs ShellCheck, not `scripts/ci/lint-bash.sh`,** and that is a
deliberate narrowing of the rule as briefed. Three reasons, in order of
weight:

1. **An audit must not execute code the audited repository supplies.**
   `scripts/ci/lint-bash.sh` is a file in the repository under audit. Running
   it means `ccg-audit` on a repository somebody else wrote executes their
   script. Reading files and executing them are different tools with
   different threat models, and nothing else in this baseline does the
   second.
2. **It would need four external tools.** A red because semgrep is not
   installed is a finding about the auditor's laptop.
3. **`detail` is truncated at 200 characters.** A four-tool run over a
   medium repository would arrive as an unreadable fragment of a ShellCheck
   dump, and semgrep alone is tens of seconds.

So the rule runs one tool that never touches the network and reports the
*names* of the offending files rather than the diagnostics. There is no
`CCG_OFFLINE` guard because there is nothing to guard: ShellCheck makes no
network call, and the suite that exercises this rule runs `--offline`
throughout.

**It prunes exactly what `detect_stacks` prunes, plus `testdata`.** That is
the six hardcoded vendored directories **and every prefix in the repository's
`.ccgignore`**, parsed line for line the way `_ccg_ignore_paths` parses it.
The `.ccgignore` half is not an extra: it is the mechanism this project
already documents for saying "this shell is fixture data", and it is what
decided the bash manifest should load at all. A rule pruning a different set
from the one that loaded it would report findings in files the engine had
already been told to ignore. `testdata` is added on top because every
repository this baseline scaffolds gets `scripts/ci/testdata/bash/bad.sh`,
which is designed to fail every tool.

**It is `recommended` because a missing ShellCheck cannot be reported
honestly.** A `command` check can only pass or fail; there is no
"inapplicable". A vacuous pass would be the silently-green rule this project
has already shipped twice, so the rule fails and the detail says *"shellcheck
is not installed, so this repository's shell scripts could not be checked"* —
at this severity that costs a line in a report rather than a blocked merge.

**Extensionless shell executables are not examined.** A `bin/foo` with a bash
shebang and no `.sh` suffix is invisible to this rule, to the shipped CI
job's `git ls-files '*.sh'`, and to `detect_stacks` itself. This repository
has two of them and lints them from `.github/workflows/ci.yml` instead.

**It is one ShellCheck invocation over the whole file list, and that is a
correctness choice rather than a style one.** ShellCheck resolves a `source`
only against files it was given as input, so invoking it per file raises
SC1091 — "not following" — on every script that sources a helper. Measured
over this repository: batched with `xargs -n 1 -P 12` it finishes in 1.0 s
and reports findings in **all ten** test files, not one of them real; serial
and whole, it takes 4.2 s and reports none. The slower form is the correct
one. That 4.2 s is what this rule costs, and it takes a full audit of this
repository from 2.1 s to 7.4 s — noticeable, and nowhere near the "must not
take minutes" bar.

### `bash.lint-script-self-test`

**`ccg-apply` cannot satisfy this one,** and the reason is a tooling gap
rather than a judgement. A self-test needs three files — the script and the
two fixtures it lints — and they must land together or the self-test is
broken in a new way. `copy_asset` takes a single `src` and the engine has no
`copy_tree`. Three separate rules would scaffold all three at the cost of
three findings for one concern; a `manual` remedy naming the three source
paths under `assets/bash/` is the honest shape until the engine grows a
directory remedy. `recommended` is what keeps it from blocking anything
meanwhile.

**The fixtures are files rather than heredocs inside the test script.**
`testdata/bash/bad.sh` is designed to fail every tool `lint-bash.sh` runs, so
it must be excluded from the lint sweep, and a file is the only unit the
pre-commit `exclude:` and the CI job's file list can both name. Inlining it
would move six deliberate violations into a file that *is* linted: semgrep's
generic-mode rules match text, not syntax, so a heredoc hides nothing from
them.

## Where this differs from the ported material

The source is the personal `quality-baseline` skill. Two patterns changed
because porting them verbatim would have produced a rule this repository
itself could not satisfy — complying is the point of shipping a baseline you
are subject to. One is a defect the port inherited and the source still has.
One requirement is deliberately not ported, and one asset line is redundant.
All five are listed, including the omission.

### `no-backticks` is anchored to the start of the line

The ported pattern was a bare `` `[^`]+` ``. Measured over this baseline's own
shell corpus it produced **253 findings, of which zero were command
substitutions**: every one was a markdown code span inside a comment. A rule
with that signal-to-noise is not a rule, it is a reason to stop reading
semgrep output.

The shipped pattern requires the backtick pair to be the first quoting
character on its line, which takes this repository to zero while still
flagging `` files=`ls $DIR` ``. The cost is a false negative — a pair that
follows a quote or a `#` on the same line, `` if [ "`cmd`" = x ] `` — and
nothing is lost by it: **ShellCheck's SC2006 flags exactly that construct
with a real parser**, and `scripts/ci/lint-bash.sh` runs ShellCheck over
every file it runs semgrep over. The semgrep rule is the cheap pre-filter;
SC2006 is the sound backstop.

### `binary_next_line` and `space_redirects` are pinned to `false`

The source `.editorconfig` set both to `true`. The five keys are what makes a
bare `shfmt -d` deterministic — and `scripts/ci/lint-bash.sh` passes shfmt no
formatting flags precisely so that this one section, rather than a command
line buried in CI, is the single declaration of the format. Which way the two
booleans point is house style, and **pinning them to `true` would have
rewritten 1715 lines of this repository** in a task about adding a manifest.
The set of keys is unchanged; the values are CCG Labs'.

### `semgrep scan` is invoked with `--error`

The ported script ran `semgrep scan … || status=1`. **`semgrep scan` exits 0
when it finds things unless `--error` is passed** — the findings are printed
and marked "Blocking", and the status is still 0 — so `|| status=1` never
fired and all seven house rules gated nothing, in this port and in the source
skill it came from. Measured on semgrep 1.172.0: a file that is shfmt-clean,
ShellCheck-clean and gitleaks-clean but contains `eval "$user_input"` and a
piped installer scored a **clean run**, and `pre-commit run lint-bash
--all-files` over it reported **Passed**.

It survived review twice because the `bad.sh` fixture trips shfmt and
ShellCheck as well, so `assert_exit_code "file with issues fails" 1` was
green with the semgrep leg contributing nothing at all.

**The structural fix is the fixtures, not the flag.** `testdata/bash/` now
carries `only-shfmt.sh`, `only-shellcheck.sh` and `only-semgrep.sh`, each
clean to the other three tools, and the self-test asserts each one exits 1.
A leg that stops contributing now turns exactly one assertion red. The
gitleaks leg is checked the same way but with a credential assembled at run
time in a temp directory — a fixture carrying one would be flagged by the
gitleaks hook the core baseline installs, here and in every repository this
baseline scaffolds.

`bash.lint-script-self-test` lists all six files for the same reason: a rule
that asserted only the script's presence would accept a repository whose
self-test cannot run.

### The source bar's third wiring requirement is not ported

The skill this stack came from lists a third item under "Required wiring":

> `.claude/settings.json` must include a `PostToolUse` hook that runs
> `scripts/ci/lint-bash.sh` (warn-only, non-blocking) against any `.sh` file
> touched by `Edit` or `Write`.

**No rule here asserts it, and none is planned in this task.** The plan's
rule table has seven rows and none covers it, and inventing an eighth rule
against a spec nobody had reviewed is how a baseline acquires requirements
its author cannot defend. It is recorded here rather than dropped, because a
document presenting itself as this stack's compliance bar that silently omits
a line from the bar it was ported from is worse than one that says which line
it omitted.

Three things a later task should weigh before adding it:

- The hook would run **repo-supplied code from an agent session**, and it
  needs the four tools. That is the same trade `bash.shellcheck-clean`
  resolved by not doing it; the answer may differ for a hook the user
  installs in their own checkout, but it is the same question.
- `agent.settings-committed` (core) already asserts `.claude/settings.json`
  exists, and its remedy is a `copy_asset` of `assets/core/settings.json`.
  A stack rule that needed a key inside that file would be the second
  `merge_asset` into a core-owned asset, with `deep_merge` this time.
- "Warn-only, non-blocking" is not decidable from the file: whether a
  `PostToolUse` hook blocks depends on its exit status at run time.

### gitleaks is not re-declared in the pre-commit fragment

`assets/core/pre-commit-config.yaml` already ships it. A second entry with the
same `repo` value is now merged into the first rather than dropped, so
re-declaring it here would mean shipping a second copy of the `rev` core
already pins — one that goes stale on its own schedule and, being the
fragment's, wins the scalar conflict. One declaration, in core.

## Core's Baseline job must survive this stack's toolchain

`assets/core/baseline.yml` runs `pre-commit run --all-files` and installs
pre-commit and nothing else — it is the workflow a *stack-independent*
baseline can honestly write. The hook this stack merges in shells out to
shfmt, semgrep and gitleaks. Left alone, the two compose into a red Baseline
job in every repository the bash stack is added to, over tools that workflow
was never meant to have. Simulated on a runner PATH carrying ShellCheck but
not the other three: three `command not found`, hook exit 1.

**The decision: core's Baseline job skips every hook the stacks merge in, by
id, and the stack's own workflow is the gate.** `assets/core/baseline.yml`
now runs `SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format pre-commit run --all-files …`.

The list started as "the project-local hooks", which encoded *this* stack's
reason — a missing toolchain — as though it were the only one. The python
stack falsified that: its ruff hooks are **hosted**, so pre-commit builds
their environment itself and the toolchain argument does not touch them, and
they break the job anyway because `pre-commit run --all-files` exits 1 with
`files were modified by this hook` the moment a formatter rewrites something.
Whether pre-commit can *build* a hook is a different question from whether
the hook can *fail* this job, and only the second one decides membership of
this list. The completeness guard in `tests/docs-claims.test.sh` now walks
every hook id in every `assets/*/precommit-fragment.yaml`.

Why this shape and not the alternatives:

- **Not "let the script exit 0 when its tools are missing".** That is the
  vacuous-green class, and it is the failure this whole baseline exists to
  prevent. `scripts/ci/lint-bash.sh` now has a preflight and a **dedicated
  exit status 3** for it — `0` clean, `1` findings, `2` usage, `3` a required
  tool is not installed — because "nothing was checked" and "nothing was
  found" must never look alike to whatever reads the status. Its self-test
  asserts all four, and — see below — one case per tool as well.
- **Not "have the script tolerate a `CCG_*` opt-out env var".** That is the
  same silence wearing a flag, and it puts the decision inside the script,
  where a stack workflow could inherit it by accident.
- **`SKIP` is pre-commit's own documented mechanism and it is loud.** The
  Baseline log prints `lint-bash....Skipped` on its own line. An id in `SKIP`
  that no hook uses is ignored, so the list is safe on a repository with no
  stack hooks at all — verified.
- **The gate is not lost, it moves.** `.github/workflows/bash-lint.yml`
  installs the toolchain and runs the same script over the same files, and a
  developer running `pre-commit run` locally sets no `SKIP` and gets the real
  hook. Verified both ways on this repository: `pre-commit run --all-files`
  passes with the tools installed, and passes with the hook `Skipped` on a
  runner PATH without them.

The cost is that core's asset names the stacks' hook ids. That is data rather
than logic, it is visible in the file, and the alternative — core knowing
nothing while every bash repository's CI is red — is worse. It is also
**guarded**: `tests/docs-claims.test.sh` asserts that every `repo: local`
hook id across `assets/*/precommit-fragment.yaml` appears in that `SKIP`
list, so a later stack that ships a local hook and forgets core's asset goes
red here rather than in a client's CI. `lint-cfn` is already listed ahead of
task 5 for that reason.

### Migrating a repository scaffolded before this change

`copy_asset` never overwrites, so an existing repository keeps its old
`.github/workflows/baseline.yml` and its Baseline job will fail on the first
push after the bash stack is added — loudly, with
`lint-bash.sh: not installed: shfmt semgrep gitleaks` and exit 3 in the log,
which is the failure mode this design chose over a silent pass. Two ways
out, either is fine:

- add `SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format ` in front of the `pre-commit run` line by
  hand; or
- `CCG_FORCE=1 ccg-apply` (or `ccg-apply --force`), which lets `copy_asset`
  overwrite the workflow with the current asset. Check the diff first: force
  overwrites *every* copy_asset target, not only this one.

## The `repo: local` namespace, and what tasks 5-7 inherit

`bash.precommit-hook`'s remedy is the first live `merge_asset` in this
project: `append_unique` over `.repos`, keyed on `repo`, with
`subkeys: {hooks: id}`. It is idempotent, YAML comments and the target's file
mode survive it, and an existing `.repos` that is an array of scalars is a
hard failure rather than a merge that silently did nothing.

**Every stack that ships a project-local hook uses the single namespace
`repo: local`,** because that is the only spelling pre-commit has for a hook
that runs a script out of the repository. For as long as `append_unique`
skipped an element whose key already matched, that meant a repository holding
*any* `local` block kept it and silently did not gain `lint-bash`: the remedy
reported success and the rule stayed red. Two stacks would have been worse
than one — whichever of bash and CloudFormation merged second would have been
dropped in full.

**The engine merges into the matched element now,** so the namespace is
shared rather than contested: merging this fragment into a config whose only
`local` block runs some other hook leaves that hook in place and adds
`lint-bash` beside it. `subkeys: {hooks: id}` is what makes that safe — it
tells the engine that a hook is identified by its `id`, so a repository that
has added `verbose: true` to its copy of `lint-bash` keeps that and has the
fragment's own fields merged over the top, rather than collecting a second
`lint-bash` hook beside the first. Without the `subkeys` line the
engine refuses the merge rather than guess; see `baseline/SCHEMA.md`, which
is the normative statement and which tasks 5-7 should read before writing a
fragment of their own.

**Dropping `key` is still not the workaround**, and it is the first thing
anyone will try. It is now refused outright rather than merely
ill-advised: an array of mappings with no declared identity field fails the
remedy and leaves the target unchanged.

## Dependabot has no bash ecosystem

The shared task text specifies two composition points per stack, one of them
a `dependabot-fragment.yml`. There is no `bash` package ecosystem for
Dependabot to watch, and the only pinned dependencies this stack introduces
are the `uses:` refs in its own workflow, which core's `github-actions`
ecosystem already covers. No fragment is shipped, and this stack's
`merge_asset` evidence comes from the pre-commit composition point alone.

## Two `ccg-apply` passes, for one recommended rule

`bash.editorconfig-sh` is gated on `applies_when: {path_exists: .editorconfig}`
so that a repository with no `.editorconfig` at all collects core's
`quality.editorconfig` finding and not two findings for one missing file. On
a repository that has neither, the consequence is visible: the first
`ccg-apply` audits before any remedy runs, sees no `.editorconfig`, and
records `skip` — so no remedy is chosen for it, even though core's
`copy_asset` creates the file moments later. **The rule is red at the end of
the first `ccg-apply` and green after the second.** Every `required` rule in
this stack is satisfied by the first.

## The CI job's name, and live branch protection

The compliance bar this stack was ported from says the lint job's name is
*intended* to become a required status check on the default branch, but that
enabling it is a deliberate, human-confirmed operational step — and that a
file-based audit must neither query live branch protection nor treat its
absence as a gap.

`baseline/core.yaml`'s `gh.branch-protection`, `gh.linear-history` and
`gh.no-force-push` do query it. **These do not contradict each other**, and a
reader arriving from the ported document should know why:

- Those three are `github`-category rules gated on
  `applies_when: {remote: github, online: true}`. They are part of the
  *GitHub* audit, they skip entirely under `--offline` and on a repository
  with no GitHub origin, and none of them has an automatic remedy —
  `remedy_available` is `false` on all three, so `/ccg:fix-repo` never
  changes branch protection unattended.
- Nothing in `baseline/stacks/bash.yaml` reads the network, and no rule here
  asserts anything about a status check being required. `bash.ci-job` asserts
  only that the workflow exists and runs the linter, which is decidable from
  the files.

So the instruction "do not treat missing branch protection as a bash
compliance gap" holds exactly as written: no bash rule does.

## Tool versions

Pinned in `assets/bash/lint-workflow.yml`, each binary verified against a
sha256 before it is installed, because a release asset is mutable by its
owner and a bare download is an unpinned dependency.

| tool | version | hash source |
|---|---|---|
| shfmt | v3.12.0 | upstream `sha256sums.txt` |
| ShellCheck | v0.10.0 | computed from the artifact — koalaman publishes no checksum file |
| Semgrep | 1.172.0 | pip, version-pinned |
| gitleaks | v8.18.4 | upstream `gitleaks_8.18.4_checksums.txt` |

The ShellCheck line is the weak one and is called out rather than glossed: a
self-computed hash pins the asset against later mutation but cannot attest to
the original upload.
