# TypeScript stack

`baseline/stacks/typescript.yaml` is loaded when `detect_stacks` reports
`typescript` — when the repository has a `package.json` at its root, and for
no other reason. A `package.json` three directories down does not load it, and
neither does a `.ts` file on its own.

Sixteen rules. Five are `required`; the rest are `recommended`, and five of
those are meaningless for a package that is never published.

| id | severity | asserts |
|---|---|---|
| `ts.tsconfig` | `required` | `tsconfig.json` exists |
| `ts.strict` | `required` | strict is not *decidably* off — see the split below |
| `ts.eslint-config` | `required` | one of ESLint's six flat-config filenames exists |
| `ts.test-runner` | `required` | `vitest` is a devDependency and a real `test` script exists |
| `ts.exports-package-json` | `required` | if `exports` is defined, it lists `./package.json` |
| `ts.strict-explicit` | `recommended` | `compilerOptions.strict` is `true` in this file |
| `ts.ci-runs-tests` | `recommended` | a live step in a `push` + `pull_request` workflow runs the test script |
| `ts.declaration-map` | `recommended` | `compilerOptions.declarationMap` is `true` |
| `ts.prettier` | `recommended` | Prettier is configured somewhere |
| `ts.exports-field` | `recommended` | `exports` is defined |
| `ts.publish-access` | `recommended` | a scoped package sets `publishConfig.access` |
| `ts.publish-provenance` | `recommended` | `publishConfig.provenance` is `true` |
| `ts.repository-url` | `recommended` | `repository.url` names the `origin` repository |
| `ts.files-allowlist` | `recommended` | `files` is a non-empty allowlist |
| `ts.no-install-scripts` | `recommended` | there is no `postinstall` script |
| `ts.dependabot` | `recommended` | `.github/dependabot.yml` watches the `npm` ecosystem |

## Severity follows decidability

The house rule the bash stack paid eight commits to learn, applied unchanged.
Nine of the fifteen checks are one `jq` or `yq` expression over a structured
file, or the existence of a named path; those are the ones that can be
`required` without an argument about what a matcher might mis-read.

The five that are `required` and the reason each can be:

- `ts.tsconfig` is a `file_exists`.
- `ts.test-runner`, `ts.exports-package-json` are `file_matches` with a
  `query` over `package.json`, which is strict JSON — npm rejects comments in
  it — so `jq` reads it exactly.
- `ts.strict` is a `command` check only because `tsconfig.json` is *not*
  strict JSON; see below. The assertion itself is one boolean, and the rule
  fails only where that boolean is decidably off.
- `ts.eslint-config` is a `command` check only because `file_exists` takes one
  path and ESLint looks for six filenames. It compares exact filenames, not
  free text.

Everything else is `recommended`, and none of them is recommended because it
is unimportant. `ts.strict-explicit` and `ts.ci-runs-tests` are the two a
first draft had at `required` and review corrected; both have their own
section below. `ts.declaration-map` and the five packaging rules are
`recommended` because they do not apply to every repository the manifest
loads for; `ts.prettier` because Biome and dprint are real alternatives that
write none of the files it looks for; `ts.dependabot` because Renovate is.

## The rules that only apply to a published library, and the gate used instead

`exports`, `publishConfig.access`, `publishConfig.provenance`, `files` and
`repository.url` say nothing about an application that is never published to a
registry. `applies_when` has no "is a library" predicate, and **adding one was
out of scope**, so:

**Each of those five rules asks whether `private` is set first, and each is
`recommended`.** Four are `file_matches` whose `query` begins with the test;
the fifth, `ts.repository-url`, is a `command` check for an unrelated reason —
it needs the engine's `{owner_repo}` — and makes the same test in its first
three lines.

**The test is truthiness, not `== true`.** npm reads the field with a plain
truthiness check, so `"private": "true"` and `"private": 1` keep a package off
the registry exactly as the boolean does — and a rule spelled
`.private == true` would have reported five findings against a package that
cannot be published at all. The expression is
`(.private // false) | (. != false and . != 0 and . != "")`, JavaScript's
falsiness for every value that can appear in that field, and both directions
are measured.

`private` is used because it is a fact the package
states about itself rather than a guess: npm refuses to publish a package
carrying it, so a package declaring it is definitionally not a library on a
registry. Nothing about the repository's shape is inferred — no "does it have
a `bin`", no "is there a Dockerfile", none of which is decidable and all of
which would be wrong for somebody.

**The residual is in the fail direction and it is deliberate.** An application
that simply omits `private` collects five `recommended` findings. That is not
a false positive worth engineering away, because the first of the five is the
one worth acting on: a package with no `private: true` is one `npm publish`
away from being on a public registry, and npm's own guidance is to set it.

`ts.exports-package-json` is **not** gated that way, and the difference is the
point of the rule. `ERR_PACKAGE_PATH_NOT_EXPORTED` is thrown by the resolver,
so a private package's own monorepo tooling hits it exactly as hard as a
consumer would.

`ts.declaration-map` is the sixth library-shaped rule and it has no gate at
all: `private: true` does not mean "emits no declarations", and a private
package in a monorepo is precisely where go-to-definition into source matters
most. Its rationale states when it does not apply — a package that emits no
declarations gains nothing — and it costs one line in a report.

## `tsconfig.json` is not JSON, and that is why two rules are `command` checks

The engine picks its query engine by suffix: a `*.json` path is read with
`jq`, everything else with `yq`. TypeScript accepts **JSONC** in
`tsconfig.json` — `//` and `/* */` comments, trailing commas — and `tsc
--init` emits a file full of them, which makes commented JSON the commonest
shape a real repository has.

**Measured**, against a `tsc --init`-shaped file with jq 1.8.1 and yq v4.53.3:

| reader | result |
|---|---|
| `jq -r '.compilerOptions.strict'` | exit **5**, `Invalid numeric literal` |
| `yq -r '.compilerOptions.strict'` | exit **1**, `invalid character / as token` |

`_ccg_check_file_matches` turns a failed query into the literal detail
`<query error>`, which is a **fail**. So a `file_matches` `query` on
`tsconfig.json` would fail closed on a repository whose file says
`"strict": true` in as many words — at `required` severity, with a detail that
names neither the real problem nor the fix. That is the same fail-closed shape
`baseline/SCHEMA.md` records for an unquoted `expect: false`, and it is the
whole reason `ts.strict`, `ts.strict-explicit` and `ts.declaration-map` are
exceptions to this stack's "use a `query`" rule.

**The reader tries `jq` first.** An ordinary JSON `tsconfig.json` is parsed
exactly, by jq, and nothing approximate happens to it. Only when jq refuses
does an `awk` comment-stripper run, and it is a **character scanner rather
than a regex**: it tracks string state and backslash escapes, so
`"url": "https://x/y//z"` and `"s": "/* not a comment */"` survive it intact.
The trailing-comma pass after it is a regex, and it could in principle drop a
comma inside a string — which is harmless, because every value these three
rules read is a boolean.

**The three copies are identical, and something enforces that.** A manifest
has no way to share a function between checks, so the reader appears verbatim
in `ts.strict`, `ts.strict-explicit` and `ts.declaration-map` down to a marker
comment, and `tests/docs-claims.test.sh` asserts that exactly one distinct
copy exists across all three.

### The `ts.strict` / `ts.strict-explicit` split

A `tsconfig.json` with no `strict` and an `extends` is the case this pair
exists for. The base config may well turn strict on, so a `required` rule that
reddened it would block a repository doing the right thing through a mechanism
the audit cannot see; but the base may equally turn it *off*, so passing it
silently would be a green `required` rule asserting nothing.

**`ts.strict`, `required`, fails only where strict is decidably off:**

| tsconfig.json | verdict |
|---|---|
| `"strict": true` | pass |
| `"strict": false` (with or without `extends`) | **fail** — the local file overrides the base |
| no `strict`, no `extends` | **fail** — tsc's own default is off, so this is decided |
| no `strict`, an `extends` (string or array) | pass |
| unreadable as JSON or JSONC | **fail** |

**`ts.strict-explicit`, `recommended`, fails wherever this file does not say
`"strict": true` itself**, and names the base when there is one. The two
overlap deliberately on the explicit `false` and the unreadable file.

**Why a split rather than a gate.** `applies_when`'s key set is closed and has
no JSON-content predicate, and `_ccg_check_command` emits only `pass` or
`fail` — never `skip`. So "skip when `extends` is present" could only be an
in-`cmd` guard producing a **pass**, which `baseline/SCHEMA.md`'s authoring
notes name as the wrong shape, and which is worse here than usual because the
base can set `strict: false`. `quality.ci-workflow` had the same problem and
was resolved the same way: split the decidable half from the judgement.

**Why a second rule rather than a softer message.** A passing `command`
check's detail is the fixed string `command succeeded`. A `ts.strict` that
passed a deferring tsconfig would have no way to tell an operator "I did not
read your base config" — they would see a green line and nothing else. The
detail is asserted in `tests/baseline-typescript.test.sh`, because it is the
whole argument for the split.

### Neither rule follows `extends`, and what following it would take

`extends` may be a relative path, a bare package specifier
(`@tsconfig/strictest`) needing node module resolution against an **installed**
`node_modules` this audit must never require, or — since TypeScript 5.0 — an
array of either.

**The honest remainder, recorded as a follow-up rather than done here:**
following the chain when *every* link is a relative path that resolves inside
the repository is decidable offline, needs no installed tree, and would catch
the one case this pair currently cannot — a local base that turns `strict`
off, which `ts.strict` passes today. It needs a depth cap and a cycle guard.
It is not done now because it would be a **fourth** copy of a reader that is
already duplicated three times, and the manifest has no way to share one.

## What each rule does not assert

### `ts.eslint-config` and `ts.prettier`: configured, not clean

Neither rule runs the tool. The bash stack drew this line once already and the
reasons carry over unchanged: running the repository's linter means executing
configuration the audited repository supplies, in a config format that is
*executable JavaScript*; it needs a resolved `node_modules`; and the finding
would be a 200-character fragment of an ESLint dump. `bash.shellcheck-clean`
is `recommended` and runs one tool directly for exactly those reasons — there
is no equivalent here, because ESLint cannot be run without the repository's
own config and plugins.

So a repository with a flat config full of `rules: {}` passes. What the rule
buys is that ESLint **runs at all**: with no config file it exits with
"couldn't find a configuration file", so a `lint` script in a repository with
no config has never examined a line of code.

`ts.eslint-config` deliberately does **not** accept an `.eslintrc*` file, and
says so in its finding when it sees one. ESLint 9 does not read that format
without `ESLINT_USE_FLAT_CONFIG=false`, so accepting it would mean passing a
repository whose linter does not run.

### `ts.test-runner`, and npm's placeholder

`npm init -y` writes `"test": "echo \"Error: no test specified\" && exit 1"`.
That satisfies "a `test` script exists" while doing the opposite of running
tests, so the query rejects it explicitly. Without that third clause the rule
would report green on a repository with no tests at all — the silently-green
shape this baseline exists to prevent.

It asserts nothing about coverage, and nothing about tests existing: a
`vitest run` over a repository with no test files exits 1 and CI reports it,
which is a better place for that conversation than a static audit.

### `ts.ci-runs-tests`, and why it is `recommended`

**The decidable half only.** It does not assert that the tests pass, that they
cover anything, or that the job is a required status check.

**It is `recommended`, and a first draft had it at `required`.** The
`bash.ci-job` precedent does not transfer: that rule matches
`scripts/ci/lint-bash.sh`, a path the baseline itself scaffolds, so intent and
spelling coincide and nothing else in a workflow is spelled that way. Here
they do not coincide — there are many correct ways to run a repository's
tests, and this rule recognises a few of them. That is the same textual
judgement core demoted `quality.ci-runs-precommit` for, citing
reusable-workflow callers by name. And the decidable half — a workflow
triggered by `push` and `pull_request` exists at all — is already `required`
in core as `quality.ci-workflow`, so this rule's marginal contribution at
`required` would have been exactly the judgement.

#### What it does not recognise, and fails anyway

Measured; every one of these genuinely runs the tests and is reported red,
and each has a control in `tests/baseline-typescript.test.sh` asserting
today's verdict, so narrowing the population later is a visible change:

| shape |
|---|
| a reusable-workflow caller (`uses: ./.github/workflows/reusable.yml`) |
| `make test` |
| `npx turbo run test` |
| `npx nx run-many -t test` |
| `pnpm -r test` |
| `yarn workspaces foreach run test` |
| `CI=1 npm test` — an environment prefix, which core's pre-commit rule does accept |

#### What it cannot decide, and passes anyway

A `run:` **heredoc body** counts as command position, so
`cat <<'EOF' … npm test … EOF` passes although the text is data rather than a
command. The matcher is line-oriented and shell here is not; `bash.ci-job` and
`cfn.ci-job` have the same residual. There is a control asserting the current
verdict.

The matcher is wider than `bash.ci-job`'s, which looks for one path with a
slash in it. It is narrowed in the two ways that matter — the invocation must
be in **command position**, and the script name must be `test`, or `test:` and
a suffix, and nothing else. Accepted:

```
npm|pnpm|yarn|bun [run] test[:suffix]
[npx |pnpm exec |bunx ]vitest
```

Every widening has its own negative control in
`tests/baseline-typescript.test.sh`, because a control that fails for an
unrelated reason cannot catch a loosening:

| shape | verdict | the widening it defends against |
|---|---|---|
| `echo "TODO: run npm test one day"` | **fail** | dropping the command-position anchor |
| `npm test` in a `#` comment inside a `run:` block | **fail** | the same anchor, with leading text |
| a real invocation in a step marked `if: false` | **fail** | dropping the literal-`false` filter |
| a real invocation in a `push`-only workflow | **fail** | dropping the both-triggers requirement |
| triggers in one workflow file, the invocation in another | **fail** | reading the two files independently |
| `npm run testbuild` | **fail** | loosening the word boundary after `test` |

`npm t`, the alias, is not accepted. It is two characters from `npm test` and
adding it would widen the boundary that keeps `npm run testbuild` out.

### `ts.exports-package-json` is vacuous without `exports`, on purpose

The plan's table spells its applicability as "`applies_when` `exports` is
defined". `applies_when` cannot read a JSON value, so the condition is the
query's first clause — visible in the manifest rather than hidden in a shell
guard. A package with no `exports` map **passes**, and that is the right
answer: nothing is blocked, because nothing is being resolved through an
exports map.

**Two shapes review found in the first version.** A `null` target is how
`exports` *blocks* a subpath, so `{"./package.json": null}` still throws and
the test is on the value rather than on the key being present. And the
identity wildcard `{"./*": "./*"}` genuinely does export `package.json`, so
failing it was a false red — it is accepted, and only in that form:
`{"./*": "./dist/*"}` maps `package.json` to `dist/package.json` and is still
the defect. Both have controls.

**A string `exports` is the defect too.** `"exports": "./index.js"` is
shorthand for the `.` subpath and blocks every other path exactly as an object
with no `./package.json` key does. The query tests the type before calling
`has`, which matters for a reason beyond correctness: jq's `has` errors on a
string, the engine turns a query error into a fail, and a rule written without
the type test would have reported the right verdict for the wrong reason —
green the day somebody made it defensive.

### `ts.repository-url`

It **skips** rather than guessing whenever `origin` is not a GitHub remote,
which includes every run of this repository's own offline test suite against a
fixture with no `.git`. The slug it compares against is the engine's
`{owner_repo}`; the check does not run `git remote get-url origin` itself,
which `references/github.md` states as a rule and `tests/docs-claims.test.sh`
enforces across every manifest.

The comparison is **case-sensitive**, deliberately: GitHub redirects a
differently-cased URL, so `github.com/ccg-labs/thing` opens the right page in
a browser and still is not the string the publishing workflow reports about
itself.

Six spellings are normalised before the comparison — `git+` prefixes, a `.git`
suffix, `https://`, `http://`, `ssh://git@`, `git://`, `git@github.com:` and
npm's `github:owner/name` shorthand. Anything else is reported as
unrecognisable, naming the string, rather than compared and failed.

### `ts.no-install-scripts` covers `postinstall` and nothing else

`preinstall` and `install` are the same footgun and are deliberately **not**
asserted. The plan's rule table says `postinstall`; a baseline that quietly
widens its own requirements acquires ones its author cannot defend, which is
the call `references/cloudformation.md` records against the `reason`-presence
check and `references/bash.md` against the unported `PostToolUse` line. Both
are recorded here as candidates for a later task.

`prepare` is **not** covered and should not be: it runs at pack and publish
time and on a git install, not on an ordinary `npm install` of the published
package, and the `create-repo` material this stack ports uses it deliberately
so that `npm install CCG-Labs/<name>` builds.

### `ts.publish-access` has no unattended remedy, deliberately

The rule accepts `public` **or** `restricted`: it asserts that the decision was
made, not which way it went, because a rule demanding `public` would report a
deliberately private scoped package red. A remedy that wrote `access: public`
unattended would therefore be `ccg-apply` making a publication-visibility
decision for a repository that has never stated one — so the remedy is
`manual` and names both values.

`ts.publish-provenance` keeps its `merge_asset` because the two values are not
alike: `provenance: true` has one correct setting for a package published from
CI, and setting it changes nothing about who may install the package.

## Scaffolding this stack does not make the repository a Bash repository

The CloudFormation stack's honest headline is two `ccg-apply` passes, because
its first pass writes `scripts/ci/lint-cfn.sh` and `detect_stacks` reports
`bash` for any repository holding a `*.sh` file.

**Nothing in `assets/typescript/` is a shell script**, so that does not happen
here: after `ccg-apply` on a bare TypeScript repository the detected stack
list is still `typescript` alone. `tests/baseline-typescript.test.sh` asserts
it, in both directions, because it is the kind of property that quietly stops
being true the first time somebody adds a helper script to the stack.

### The resting state after one `ccg-apply`

One pass clears every `required` TypeScript rule except **`ts.test-runner`**,
which has a `manual` remedy and therefore `remedy_available: false`. Adding
`vitest` means resolving a version and updating a lockfile, which is a package
manager's job; and writing the `test` script would silently replace whatever
the repository runs today. The finding names both halves.

Four `recommended` rules are also left for a human, all for the same class of
reason — the value is a decision, not a default: `ts.exports-field` (which
subpaths are public *is* the API), `ts.files-allowlist` (guessing wrong
publishes an empty package), `ts.publish-access` (a publication-visibility
decision, per the section above), and
`ts.strict-explicit`/`ts.declaration-map` on a repository that already had a
`tsconfig.json` the remedy would not overwrite.

## The two composition points, one of which this stack does not use

### Dependabot: used, and gated so the fragment cannot create a broken file

`assets/typescript/dependabot-fragment.yml` is merged into
`.github/dependabot.yml` with `append_unique` over `.updates`, keyed on
`package-ecosystem`. Core's `assets/core/dependabot.yml` ships the
`github-actions` and `pre-commit` ecosystems — the two things the core
baseline itself pins — and core's own `quality.dependabot` rationale says in
as many words that the per-stack manifests add the rest.

**The fragment has no `version: 2` line, and cannot have one.**
`append_unique` reads one array and writes one array, and a fragment carrying
a key outside `path` is refused outright by the engine rather than having that
key silently dropped. The engine also copies a fragment **verbatim** when the
destination does not exist — which for this fragment would write a
`dependabot.yml` GitHub rejects for having no `version:`.

`applies_when: {path_exists: .github/dependabot.yml}` is what closes that. The
rule does not apply until the file exists, so the merge only ever appends to a
document that already has its `version:`, and core's `quality.dependabot` is
the rule that reports the missing file — one problem, one finding.

**The cost is stated rather than hidden: on a repository that had no
`.github/dependabot.yml` at all, the `npm` ecosystem lands on the *second*
`ccg-apply`.** The first pass writes the file (core's remedy) with
`ts.dependabot` still skipped, and the second appends to it. On a repository
that already had a `dependabot.yml` — which is every repository this baseline
has already been run against once — one pass is enough.

### pre-commit: deliberately not used

There is **no `assets/typescript/precommit-fragment.yaml`**, and the plan's
rule table has no `ts.precommit-hook` row. Three reasons, in the order they
matter:

1. **The upstream mirrors are deprecated.** `pre-commit/mirrors-eslint` and
   `pre-commit/mirrors-prettier` are both archived by their authors; wiring a
   baseline to an archived hook repository is a pin that will never move
   again.
2. **A `repo: local` hook would need a shell script.** That is how the bash
   and CloudFormation stacks do it, and the cost there is a `scripts/ci/*.sh`
   asset, an entry in core's `SKIP=` list in `assets/core/baseline.yml`, and —
   the part that is specific to this stack — turning **every** TypeScript
   repository into a Bash repository, with four more `required` rules and a
   second `ccg-apply` pass.
3. Nothing in the rule table asks for it, so there would be no rule to attach
   the remedy to, and a remedy with no rule cannot be audited.

Because no fragment ships, this stack adds nothing to core's `SKIP=` list and
the completeness guard in `tests/docs-claims.test.sh` — every `repo: local`
hook id across `assets/*/precommit-fragment.yaml` must appear in that list —
has nothing new to walk.

## The fifteenth rule

The plan's table for this task has fourteen rows and this manifest has
fifteen. `ts.dependabot` is the extra one, and it is not an invention against
an unreviewed spec:

- the shared section of the same plan specifies a `dependabot-fragment.yml`
  composition point for every stack, with the exact `merge_asset` shape;
- core's `quality.dependabot` rationale already states that per-stack
  manifests add their ecosystems;
- the `create-repo` material this stack ports specifies
  `package-ecosystem: "npm"`, `interval: monthly`,
  `open-pull-requests-limit: 5` — which is exactly what the fragment ships.

A composition point needs a rule to own it, because `ccg-apply` applies the
remedies of *failing rules*. `recommended` rather than `required` because
Renovate does the same job and writes none of this.

## The publishing workflow is not scaffolded

The design spec's stack table mentions `release.yml` with npm provenance, and
`ts.publish-provenance` recommends a setting that only works when the publish
happens in CI. No workflow is shipped for it, and no rule asserts one:

- the plan's rule table has no row for it, and whether a repository publishes
  to npm **at all** is not decidable from its files — a public, non-`private`
  package published by hand from a maintainer's laptop is an ordinary thing;
- an asset no remedy writes is an asset nothing keeps honest.

**The design spec now records this as a deliberate deviation**, which is how
task 8 resolved it: no rule owns `release.yml`, and
`docs/superpowers/specs/2026-07-31-ccg-plugin-design.md` carries a
*Deviations from the table above* section saying so, alongside the three other
places the shipped stacks differ from the original table. The alternative —
inventing a rule so the table could stay unamended — is the shape this plan
has rejected everywhere else: a rule exists because a repository is worse
without it, not because a table has a row.

What a repository that does publish needs is short enough to state here. The
publishing workflow must declare `id-token: write` (OIDC, which is what
generates the attestation) alongside `contents: write` (to create the GitHub
Release), and it must run on a tag push rather than on a branch. **Setting
`publishConfig.provenance: true` without that is not free**: a laptop
`npm publish` of a package declaring provenance fails rather than publishing
unattested, which is why that rule is `recommended` and says so.

## `npm audit` is in the scaffolded CI job, and that is a deliberate trade

`assets/typescript/ci-workflow.yml` ends with `npm audit --audit-level=high`,
which **will** turn a pull request red on a day nobody touched the
repository. `references/cloudformation.md` rejects exactly that property for
an unpinned linter, so the distinction is worth stating: an unpinned tool
changes *its own verdicts* about unchanged code, whereas a new advisory is a
new fact about a dependency this repository actually ships, and the correct
response is to bump it. `high` rather than `moderate`, because a gate that
fires constantly is a gate people learn to delete.

The same file assumes **npm and a committed `package-lock.json`** — `cache: npm`
and `npm ci` both fail without one, and neither speaks pnpm or yarn. A
repository on another package manager edits three run lines, and
`ts.ci-runs-tests` accepts the pnpm, yarn and bun spellings, so the edited copy
still satisfies the rule that scaffolded it.

## Versions pinned in this stack's assets

| what | version | where |
|---|---|---|
| `actions/checkout` | `11d5960a326750d5838078e36cf38b85af677262` (v4.4.0) | `assets/typescript/ci-workflow.yml` |
| `actions/setup-node` | `49933ea5288caeca8642d1e84afbd3f7d6820020` (v4.4.0) | `assets/typescript/ci-workflow.yml` |
| Node | 20 | `assets/typescript/ci-workflow.yml` |

Both `uses:` refs are full commit SHAs with the tag in a trailing comment,
because `quality.actions-sha-pinned` is `required` and evaluates this file the
moment it lands in a repository. The `npm` Dependabot ecosystem this stack
adds does not watch them; core's `github-actions` ecosystem does.
