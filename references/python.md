# Python stack

`baseline/stacks/python.yaml` is loaded when `detect_stacks` reports `python`
— when the repository has a `pyproject.toml` at its root **or any `*.py` file
anywhere in the tree**. That second half makes this the widest trigger in the
plan: a Bash repository with one helper script in `tools/` loads this
manifest, and two severity arguments below turn on it.

Thirteen rules. Four are `required`; the rest are `recommended`.

| id | severity | asserts |
|---|---|---|
| `py.pyproject` | `required` | `pyproject.toml` exists |
| `py.ruff-config` | `required` | ruff is configured, in any of its three locations |
| `py.test-runner` | `required` | pytest is declared as a dependency, in any spelling |
| `py.precommit-hook` | `required` | `.pre-commit-config.yaml` runs both ruff hooks |
| `py.ruff-format` | `recommended` | no second formatter is configured or declared |
| `py.mypy-config` | `recommended` | mypy is configured, in any of its four locations |
| `py.mypy-strict` | `recommended` | mypy strict mode is on |
| `py.ci-runs-tests` | `recommended` | a live step in a `push` + `pull_request` workflow runs the tests |
| `py.lockfile` | `recommended` | a lockfile is committed |
| `py.requires-python` | `recommended` | `project.requires-python` is set |
| `py.no-setup-py` | `recommended` | no `setup.py` declares metadata `pyproject.toml` supersedes |
| `py.dependabot` | `recommended` | `.github/dependabot.yml` watches `uv` or `pip` |

## `yq` and TOML — the measurement this whole manifest is built on

The engine picks its query engine by suffix: a `*.json` path is read with
`jq`, everything else with `yq`. `pyproject.toml` is neither, so before a
single rule was written the question was settled against **both** the yq
`.github/workflows/ci.yml` pins (**v4.44.3**) and a current one (**v4.53.3**).

### 1. yq reads TOML, completely

Nested tables, arrays of tables (`[[tool.mypy.overrides]]`), dotted and
hyphenated keys, inline tables, multi-line basic strings, literal strings,
offset date-times and hex integers all decode correctly, and `yq -o=json`
round-trips a realistic `pyproject.toml` exactly. A malformed file exits
non-zero. Both versions agree, so the brief's rule table survived and did not
have to be rethought.

### 2. The **encoder** is the constraint, and it is the trap

yq picks its **output** format from the filename too, so a `.toml` target is
re-encoded as TOML — and the TOML encoder refuses anything that is not a
mapping at the root. Measured:

| query | v4.53.3 | v4.44.3 |
|---|---|---|
| `.project.name` | `example` | `example` |
| `.tool.mypy.strict` | `true` | `true` |
| `.project.dependencies \| length` | `1` | `1` |
| `.project.dependencies` | **exit 1** — `TOML encoder expects a mapping at the root level` | **exit 1** — `only scalars … are supported for TOML output at the moment` |
| `.tool.ruff` (a mapping) | encodes as TOML | **exit 1** — scalars only |

`_ccg_check_file_matches` turns a non-zero query into the literal detail
`<query error>`, which is a **fail**. So `query: .project.dependencies` would
fail closed on a repository whose `pyproject.toml` is perfectly correct — the
same fail-closed shape `baseline/SCHEMA.md` records for an unquoted
`expect: false`.

**Every `query` against a `.toml` path must therefore reduce to a scalar.**
The safe intersection of both versions is *scalars only*: booleans, numbers,
strings and `null`. `py.requires-python` is the only `query` in the manifest
that reads `pyproject.toml` and it reduces to a boolean;
`tests/baseline-python.test.sh` walks every `file_matches` rule aimed at
`pyproject.toml` and asserts each one's query evaluates without error, so a
rule added later joins the guard on the commit that adds it.

### 3. yq's `type` is not jq's

`yq '.x | type'` yields `!!str`, `!!map`, `!!null` — YAML tags. A query ported
from the TypeScript stack's `if type == "object"` idiom evaluates to **false
for every value**, silently, and the rule then asserts nothing. `paths` and
`index()` do not exist in yq at all.

So **every expression in this manifest more complicated than one field read
is evaluated by `jq`, over `yq -o=json` output, inside a `command` check.**
That is not a stylistic preference against `baseline/SCHEMA.md`'s "reach for a
`query` before writing shell" — it is what the measurement leaves available.

### 4. `merge_asset` cannot write a TOML destination

The remedy engine chooses by suffix too, so a `deep_merge` into
`pyproject.toml` goes out through yq's TOML encoder. On **v4.44.3, which CI
pins, it fails outright** with the scalars-only error and leaves the target
byte-for-byte unchanged; on v4.53.3 it succeeds and reflows the file. A remedy
that works on the author's laptop and fails on CI is worse than no remedy.

**Nothing in this manifest merges into `pyproject.toml`.** The only remedy
that writes it is `py.pyproject`'s whole-file `copy_asset`, which by contract
never overwrites — so a repository that already has a `pyproject.toml` keeps
it, and every rule reading one key out of it has a `manual` remedy that says
why. That is the single biggest shape difference between this stack and the
TypeScript one, where `ts.publish-provenance` can merge a key into
`package.json` because `package.json` is JSON.

### The honest-skip branch, and where it comes from

The TypeScript stack found that `file_matches` has no way to report "I could
not read this file": a query error becomes `<query error>` and then `fail`,
with a detail naming neither the file's problem nor a fix. That is still true
here and is measured — `py.requires-python` on a malformed `pyproject.toml`
reports exactly that.

The five `command` rules do better, and it is the shared reader that buys it:

```bash
doc='{}'
if [ -f pyproject.toml ]; then
  doc="$(yq -o=json -I=0 '.' pyproject.toml 2>/dev/null)" || doc=""
  if [ -z "$doc" ] || [ "$doc" = "null" ]; then
    echo "pyproject.toml is present but cannot be read as TOML, so nothing declared in it can be checked."
    exit 1
  fi
fi
# --- end of the shared pyproject reader; keep every copy identical ---
```

Three properties, each deliberate. A **missing** `pyproject.toml` yields `{}`
rather than an error, because ruff, mypy and pytest can all be configured
elsewhere and those rules have to keep looking. A file that **exists and does
not parse** is a hard fail with a diagnostic that says so. And nothing else —
no defaults, no guessing.

**The five copies are identical, and something enforces that.** A manifest has
no way to share a function between checks, so the reader appears verbatim in
`py.ruff-config`, `py.ruff-format`, `py.mypy-config`, `py.mypy-strict` and
`py.test-runner` down to a marker comment, and `tests/baseline-python.test.sh`
asserts that exactly one distinct copy exists across all five. Same
arrangement the TypeScript stack uses for its tsconfig reader, for the same
reason.

## Severity follows decidability

The house rule, applied unchanged. The four that are `required` and the reason
each can be:

- **`py.pyproject`** is a `file_exists`.
- **`py.ruff-config`** compares three exact filenames and one exact table
  name. There is no matcher over free text to get wrong.
- **`py.test-runner`** looks for one package name in machine-readable
  dependency metadata. It is generous about *where* and exact about *what* —
  see below, because that split is the whole reason it can be `required`.
- **`py.precommit-hook`** compares two exact hook ids, which is the same kind
  of assertion `bash.precommit-hook` and `cfn.precommit-hook` make at the same
  severity, and its remedy is a merge that clears it unattended.

### The ways a compliant repository can fail each `required` rule

Stated rather than implied, because a `required` rule that reddens a compliant
repository is the expensive failure. Each has a fixture in
`tests/baseline-python.test.sh` asserting today's verdict, so narrowing any of
them later is a visible change.

| rule | how a compliant repo fails it | why that is accepted |
|---|---|---|
| `py.pyproject` | a repository detected by **one stray `*.py`** — a helper script in a Bash or CloudFormation repo — has no `pyproject.toml`. **Four** required rules fire, not one (`py.pyproject`, `py.ruff-config`, `py.test-runner`, `py.precommit-hook`), and "one `ccg-apply` clears it" means writing a `pyproject.toml`, a Python CI workflow and two ruff hooks into a Bash repository over one helper script. | still accepted, but the price is the four rules and the scaffold, not one line. The remedies are all unattended, which is more than any other required-rule false red in this plan manages; and the finding is not really wrong — a `*.py` file that nothing lints, type-checks or tests is what this stack exists to notice. A repository that genuinely wants the helper ignored has `.ccgignore`. |
| `py.pyproject` (second population) | **a monorepo.** Compliant Python under `services/api/` makes `detect_stacks` report `python` for the whole tree, but every check here resolves from the repository root, so three or four required rules go red against a project that would pass all of them one directory down. | not fixed, and not cheap to fix: per-project auditing is an engine feature (`--repo` already exists, so `ccg-audit --repo services/api` is the workaround) rather than a manifest one. Measured with a fixture that asserts both halves — the nested project passes at its own root and fails from the top. |
| `py.ruff-config` | a repository that lints with **flake8, pylint or Black** and has never installed ruff | this is the `ts.test-runner` precedent, not the `ts.prettier` one. `ts.prettier` is `recommended` because Biome formats a repository just as well; here ruff *implements* flake8's, isort's and pyupgrade's rules rather than competing with them, so the migration is mechanical and `ruff check` over a flake8-clean repository is close to silent. The house names one tool so that one command means the same thing everywhere. |
| `py.test-runner` | a **noxfile.py** that installs pytest in a session, or a conda `environment.yml` | a noxfile is a Python program; knowing what it installs means executing it, and a conda environment is not a Python packaging manifest at all. Every *declarative* location is accepted — see the next section, which lists thirteen. |
| `py.precommit-hook` | a repository that runs ruff **only in CI** and has no pre-commit config | the remedy is a merge that always succeeds, so one `ccg-apply` clears it; and `bash.precommit-hook` and `cfn.precommit-hook` already make the same call at the same severity. |

Every row above has a fixture in `tests/baseline-python.test.sh` constructing
that population and asserting today's verdict, and the sentence you are
reading is registered in `tests/docs-claims.test.sh` — it was false for two of
the rows when it was first written, which is why it is now measured rather
than asserted in prose.

### The demotion: `py.ci-runs-tests` is `recommended`, and the brief asked for `required`

This is the one place this manifest departs from its brief, and the argument
is one this plan has now made three times.

`bash.ci-job` and `cfn.ci-job` are `required` because they match a **path the
baseline itself scaffolds** — `scripts/ci/lint-cfn.sh` — where intent and
spelling coincide and nothing else in a workflow is spelled that way. Here
they do not coincide, and **Python is the worst stack in the plan for it**:
`tox`, `nox`, `make test`, `hatch run test`, `pdm run test`, `poetry run
pytest`, `uv run pytest`, a reusable-workflow caller and a composite action
are all correct ways to run a Python test suite. This matcher recognises
several and misses the rest, which is exactly the textual judgement core
demoted `quality.ci-runs-precommit` for and the TypeScript stack demoted
`ts.ci-runs-tests` for.

And the decidable half — a workflow triggered by `push` and `pull_request`
exists at all — is **already `required` in core** as `quality.ci-workflow`, so
this rule's marginal contribution at `required` would have been precisely the
part that is a guess.

## `py.test-runner`: generous about location, exact about the name

Those are different axes and conflating them is what would have made this rule
the expensive kind of failure. Python has no single place to declare a
development dependency, and a rule that knew only PEP 735
`[dependency-groups]` would report red on every Poetry repository, every PDM
repository, every repository with a `requirements-dev.txt` and every `tox`
setup — most of the ecosystem. Accepting all of them removes false **reds**
without weakening the assertion, which is that pytest is declared somewhere a
machine can read.

Accepted, each with its own fixture:

| location | shape |
|---|---|
| `[dependency-groups]` | PEP 735, string list |
| `[project.optional-dependencies]` | PEP 621 extras, string list |
| `[project.dependencies]` | a runtime dependency counts |
| `[tool.uv] dev-dependencies` | uv's own, string list |
| `[tool.pdm.dev-dependencies]` | PDM's, string lists |
| `[tool.hatch.envs.<name>] dependencies` / `extra-dependencies` | Hatch's, string lists |
| `[tool.poetry.group.<name>.dependencies]` | **mapping keys**, not strings |
| `[tool.poetry.dev-dependencies]` | legacy Poetry, mapping keys |
| `[tool.poetry.dependencies]` | legacy Poetry runtime, mapping keys |
| `requirements*.txt` at the root, and `requirements/*.txt` | one requirement per line |
| `setup.cfg` — `[options.extras_require]`, `install_requires` | one requirement per indented line |
| `Pipfile` — `[dev-packages]`, `[packages]` | **mapping keys**; and see below |
| `tox.ini` | anywhere in the file |

**Three of those were added after review**, and the reason is worth recording
because it is a self-contradiction rather than an omission. `Pipfile`,
`setup.cfg [options.extras_require]` and `[tool.hatch.envs.*]` are all
machine-readable manifests, so all three falsified the justification above —
which rests `required` on the residual being *only* places that are not. The
stack contradicted itself twice over: `py.lockfile` already accepted
`Pipfile.lock` and `py.ci-runs-tests` already accepted `hatch run`. Scanned
rather than argued away.

**A `Pipfile` has no extension**, so yq's format auto-detection picks YAML and
the parse fails. `-p toml` is mandatory there and it is the only place in this
manifest that needs it — measured on both yq versions, with a fixture.

**Poetry's dependencies are mapping keys rather than strings**, which is the
half a scan written over string values misses entirely — `pytest = "^8.0"`.
Both shapes are collected, by the same jq `py.ruff-format` uses for its rival
scan.

**The name match is exact.** `^pytest([^A-Za-z0-9._-]|$)` accepts `pytest`,
`pytest>=8`, `pytest[testing] >=8.0,<9`, and **rejects `pytest-cov`** — a
repository with only a pytest plugin declared has not declared pytest. There
is a control for it, because a boundary loosened to a prefix match looks
harmless.

## `py.ci-runs-tests`: what it accepts, and what it does not

In command position and nowhere else:

```
pytest | py.test | tox | nox
(python|python3|py) -m pytest
(uv|uvx|poetry|pdm|hatch|pipenv|rye) run [-options...] [python -m] pytest|tox|nox
```

**The option slot accepts options and nothing else** — `(-[^ ]* )*`. That is
narrower than it could be on purpose: `uv run --python 3.12 pytest` is
therefore not recognised, because `3.12` is an option's *value* and a slot
loose enough to swallow it is a slot loose enough to swallow
`uv run echo pytest`. Core hit exactly this on
`quality.ci-runs-precommit` and resolved it the same way. Both shapes have
controls, in both directions.

### What it does not recognise, and fails anyway

Measured; every one of these genuinely runs the tests and is reported red.

| shape |
|---|
| a reusable-workflow caller (`uses: ./.github/workflows/reusable.yml`) |
| a composite action (`uses: ./.github/actions/test`) |
| `make test` |
| `uv run --python 3.12 pytest` — an option's value in the slot |
| `hatch run test:run` — a hatch script rather than a command |
| `CI=1 pytest` — an environment prefix, which core's pre-commit rule does accept |

### What it cannot decide, and passes anyway

A `run:` **heredoc body** counts as command position, so
`cat <<'EOF' … pytest … EOF` passes although the text is data rather than a
command. The matcher is line-oriented and shell is not; `bash.ci-job`,
`cfn.ci-job` and `ts.ci-runs-tests` have the same residual.

### The widening controls

Each contains the words its widening would newly admit, because a control that
fails for an unrelated reason cannot catch a loosening.

| shape | verdict | the widening it defends against |
|---|---|---|
| `echo "TODO: wire up pytest one day"` | **fail** | dropping the command-position anchor |
| `pytest` in a `#` comment inside a `run:` block | **fail** | the same anchor, with leading text |
| a real invocation in a step marked `if: false` | **fail** | dropping the literal-`false` filter |
| a real invocation in a `push`-only workflow | **fail** | dropping the both-triggers requirement |
| triggers in one workflow file, the invocation in another | **fail** | reading the two files independently |
| `pytest-cov --version` | **fail** | loosening the word boundary after `pytest` |
| `uv run echo pytest` | **fail** | loosening the option slot |

## `py.lockfile` is about a lockfile, not about uv

**The judgement, stated.** The brief spells this rule "`uv.lock` is
committed". It ships as *a lockfile is committed*, accepting `uv.lock`,
`poetry.lock`, `pdm.lock`, `Pipfile.lock` and `requirements.lock`.

The value being protected is a reproducible install, and a Poetry repository
with a committed `poetry.lock` has that property in full. A rule that reddened
it would be enforcing a **tool choice** under the banner of reproducibility —
and at `recommended`, where it could not be the place such a choice is
enforced anyway. Nothing else in this manifest requires uv either:
`py.test-runner` accepts every dependency spelling and `py.ci-runs-tests`
accepts every runner. **The scaffold is uv-based; the rules are about
properties, not products.** The rationale is written to match the check rather
than the other way round.

**"Committed" is checked, not assumed** — and the test is
`git ls-files --error-unmatch`, not `git check-ignore`. The first version
asked only whether the lockfile was *ignored*, which made the claim half true:
it caught `*.lock` in a `.gitignore`, and it passed a lockfile that was
present, not ignored, and simply never `git add`ed — which is the commonest
way a lockfile is uncommitted and exactly what a fresh `uv lock` leaves
behind. Tracking subsumes both.

Three states, three verdicts, and the two failures are worded differently
because the fixes differ — `git add` versus editing `.gitignore`:

| state | verdict |
|---|---|
| tracked by git | pass |
| present, not ignored, never added | **fail** — `present but never git-added` |
| present and matched by `.gitignore` | **fail** — `ignored by .gitignore` |
| absent | **fail** — names all five filenames |

`-c core.excludesFile=/dev/null` is kept so one developer's global ignore file
cannot change a verdict, the way core's `agent.settings-local-ignored` does
it. A repository with no `.git` at all cannot be asked, so it treats presence
as enough — the only honest answer available there, and what keeps the five
filename-acceptance fixtures meaningful, since none of them is a git
repository.

## `py.no-setup-py` is narrower than its name, deliberately

**The judgement, stated.** The brief spells this "`path_absent` `setup.py` —
`pyproject.toml` supersedes it". That rule would be wrong for a real
population and this one is narrowed.

A `setup.py` **still legitimately exists in a project that builds a C or
Cython extension**: `ext_modules=[Extension(...)]` is setuptools' only
interface for declaring one, and `pyproject.toml` does not supersede it —
`pyproject.toml` names setuptools as the *backend* and setuptools then reads
`setup.py` for the extension list. A rule spelled "no `setup.py`" reports
every such project red for doing the only thing available to it.

So the assertion is narrowed to the thing `pyproject.toml` genuinely does
supersede: **a `setup.py` that declares packaging metadata**.

| `setup.py` | verdict |
|---|---|
| absent | pass |
| declares an extension — `ext_modules`, `Extension(`, `cythonize(`, `build_ext`, `pybind11`, `CMakeExtension` | pass |
| no metadata assignment at all — the bare `setup()` shim, which **delegates** to `pyproject.toml` rather than superseding it | pass |
| declares `name=`, `version=`, `install_requires=`, `packages=` or `entry_points=` with no extension marker | **fail** |

**The two exemptions are independent pass-conditions**, so their order in the
script does not matter — both branches `exit 0`, and swapping them changes no
verdict. That is measured rather than assumed, because an earlier draft of
this page claimed the ordering was load-bearing and it is not. What is
load-bearing is that the extension exemption **is not defeated by the metadata
test**: an extension-building `setup.py` normally declares `name=` and
`version=` too, so every extension fixture in
`tests/baseline-python.test.sh` carries both, and those are the assertions
doing the work.

**`recommended` is right, and would be right even without the narrowing.**
Even the narrowed rule cannot tell a metadata-carrying `setup.py` that some
script in this repository's own release pipeline still invokes from one that
is simply left over, and the fix is a migration rather than a one-line change.
The cost of being wrong is one line in a report.

## What each rule does not assert

### `py.ruff-config` and `py.mypy-config`: configured, not clean

Neither rule runs the tool. The bash stack drew this line once already and the
reasons carry over: running the repository's linter means resolving and
installing the repository's own dependency tree, which this audit must never
do — every test here is offline and installs nothing.

So a repository with `[tool.ruff]` and an empty `select` passes. What the rule
buys is that ruff runs **on a decided configuration** rather than on whatever
default the version somebody happened to install ships with.

### `py.ruff-format` is a purely negative assertion

The rule's name says "rather than a second formatter" and that is exactly and
only what it checks. There is no positive half available: `ruff format` needs
no configuration whatsoever, so the absence of a `[tool.ruff.format]` table is
not evidence of anything, and asserting one would fail a repository that
formats with ruff on its defaults. `py.ruff-config` asserts ruff is set up at
all.

**Both halves of "a second formatter is here" are checked**: a `[tool.black]`,
`[tool.yapf]`, `[tool.autopep8]` or `[tool.blue]` table, **and** the package
named in dependency metadata. The second is the one that matters — Black's
whole selling point is that it needs no configuration, so the commonest way to
have two formatters is `black` in a dev group and no table anywhere. A rule
that only read tables would have passed that repository while reporting the
rare case.

**And it walks the same file set `py.test-runner` does**, which is a fix
rather than a flourish. The first version read only `pyproject.toml` while its
sibling forty lines away — with the same jq — also walked `requirements*.txt`
and `tox.ini`. So `black>=24` in a `requirements-dev.txt` with no
`[tool.black]` table anywhere scored a **pass**: the rule was green on
precisely the population the paragraph above calls commonest. It now reads
`requirements*.txt`, `requirements/*.txt`, `setup.cfg`, `tox.ini` and
`Pipfile` as well, and names the file it found the rival in.

**One fixture per jq leg**, thirteen of them, because an aggregate verdict
cannot say which leg produced it. The first version had four fixtures against
nine legs and deleting `((.project?.dependencies? // []) | strs),` from the
scan was caught by nothing — the test's own wording, "the four dependency
spellings", was the tell.

### `py.mypy-strict` reads config files, not command lines

The ini files are **grepped, not parsed**, and the pattern is not
section-aware. `strict` is only meaningful under `[mypy]` — mypy rejects it in
a per-module `[mypy-*]` section — so the ambiguity a section-aware reader
would resolve cannot arise in a file mypy accepts. All four ini spellings of
true (`true`, `yes`, `on`, `1`) are accepted, because configparser's
`getboolean` reads all of them and a rule that only knew `True` would report a
strict repository red.

**The documented residual, in the fail direction:** a repository that runs
`mypy --strict` on a CI command line rather than declaring it in a config file
*is* strict and reads as red. That is a judgement about a command line, which
is the thing this plan demotes rules for, so it is not asserted — it is
documented, with a control.

`py.mypy-config` and `py.mypy-strict` **overlap deliberately** on a repository
that configures no mypy at all: both statements are true of it, and an
operator reading one line should not have to infer the other. Same overlap
`ts.strict` and `ts.strict-explicit` have.

## The two composition points, and this stack uses both

### Dependabot: gated, so the fragment cannot create a broken file

`assets/python/dependabot-fragment.yml` is merged into
`.github/dependabot.yml` with `append_unique` over `.updates`, keyed on
`package-ecosystem`. **The fragment has no `version: 2` line and cannot have
one**: `append_unique` reads one array and writes one array, and a fragment
carrying a key outside `path` is refused outright rather than having that key
silently dropped. The engine also copies a fragment **verbatim** when the
destination does not exist — which for this fragment would write a
`dependabot.yml` GitHub rejects.

`applies_when: {path_exists: .github/dependabot.yml}` closes that, exactly as
it does for `ts.dependabot`. **The cost is stated rather than hidden: on a
repository that had no `.github/dependabot.yml` at all, the `uv` ecosystem
lands on the *second* `ccg-apply`.**

**`uv` or `pip` is accepted, and the fragment ships `uv`.** Dependabot's `pip`
ecosystem covers requirements files, Pipenv, PDM and Poetry; `uv` is a
separate ecosystem that updates `uv.lock`. Both are in Dependabot's own
schema. Which is correct depends on how the repository manages dependencies,
so demanding `uv` alone would redden a Poetry repository whose config is
exactly right — the same judgement `py.lockfile` makes.

### pre-commit: used, and this is the stack that can

`references/typescript.md` gives three reasons that stack has **no**
pre-commit composition point. `assets/python/precommit-fragment.yaml` answers
all three:

1. **The mirror is not deprecated.** `astral-sh/ruff-pre-commit` is the ruff
   authors' own repository and is released alongside ruff itself, unlike
   `pre-commit/mirrors-eslint` and `pre-commit/mirrors-prettier`, which their
   authors archived.
2. **It is a hosted hook, not `repo: local`.** So it needs no
   `scripts/ci/*.sh` and it does not turn every Python repository into a Bash
   repository. It does **not** follow that a hosted hook is exempt from
   `SKIP=` — see the section below, which is the one thing this stack got
   wrong first time.
3. `py.precommit-hook` owns it, so the remedy has a rule to hang off.

**No `path_exists` gate here, unlike Dependabot**, and the difference is what
the fragment is: a pre-commit config needs nothing but a top-level `repos:`,
so this fragment is a valid config on its own and the copy-verbatim path
produces a working file.

**`subkeys: {hooks: id}` is required**, because `.repos[].hooks` is an array
of mappings nested inside a matched element. Without it the engine refuses the
merge outright rather than dedupe by whole-value equality — which would
duplicate the hook block for any repository that had customised it. Both
directions are measured: a repository that added `args: [--fix]` keeps it and
gets no second entry, and dropping `subkeys` is refused with the target left
unchanged.

### Both ruff hooks are in core's `SKIP=` list, and the first draft's argument for leaving them out was wrong

`assets/core/baseline.yml` runs
`SKIP=lint-bash,lint-cfn,ruff,ruff-check,ruff-format pre-commit run --all-files …`.

The first version of this stack left them out, reasoning that `SKIP=` exists
to stop core's stack-independent Baseline job from needing a stack's
toolchain, and that a hosted hook builds its own environment so the reason
does not apply. **That reasoning is correct on its own axis and reaches the
wrong answer**, because a missing toolchain is not the only way a hook fails
that job:

`pre-commit run --all-files` **exits 1 with `files were modified by this
hook`** whenever a hook rewrites a file. `ruff-format` is such a hook, and
`ruff-check` under the `select = ["E", "F", "I", "UP", "B"]` and
`line-length = 100` this stack scaffolds has a hit rate close to 1 on code
that has never been linted — which is exactly the population `copy_asset`
lands this scaffold in, since it never overwrites an existing
`pyproject.toml`. So core's Baseline job would have gone red on the next push
in **every** scaffolded Python repository.

**The gitleaks analogy the first draft leaned on does not hold.** Core does
run gitleaks unskipped, but gitleaks fires only on a real secret: its rate on
a clean repository is 0, and when it fires there is a defect. A formatter's
rate on unformatted code is 1, and when it fires there is a style difference.
A defect detector may gate that job; a style gate may not.

**Nothing is lost by skipping**, which is what makes this cheap rather than a
trade: `assets/python/ci-workflow.yml` already runs `uv run ruff check .` and
`uv run ruff format --check .`, the same two tools in their non-rewriting
form, on the same triggers. This is exactly the "the gate is not lost, it
moves" pattern core's own comment describes for bash and CloudFormation, at
zero coverage cost. A developer running `pre-commit run` locally sets no
`SKIP` and gets the real hooks, which is where a rewriting hook belongs.

`ruff` — upstream's legacy alias — is in the list too, because
`py.precommit-hook` accepts a repository that pinned the old id and core must
not break that repository either. An id in `SKIP=` that no hook uses is
ignored.

**The completeness guard was widened to match.** It walked `repo: local`
hooks only, which encoded the bash stack's reason as though it were the only
one and would have waved these two through; `tests/docs-claims.test.sh` now
derives the required set from **every** hook id in every
`assets/*/precommit-fragment.yaml`.

**`ruff-check` rather than `ruff`:** upstream renamed the linting hook and
keeps `ruff` as a documented legacy alias. The rule accepts either id, so a
repository that pinned the old name is not reddened for it; the fragment ships
the current one. The two hooks are asserted **separately** rather than as "a
ruff hook exists", because `ruff check` and `ruff format` are two different
tools sharing one binary and a config with only the linter merges unformatted
code.

**No `args: [--fix]`**, though upstream's own example uses it. A fragment is
merged into somebody else's config and a hook that rewrites source files is
not a default to hand a repository unasked. A repository that wants it adds
it, and the merge preserves it.

## Scaffolding this stack does not make the repository a Bash repository

The CloudFormation stack's honest headline is two `ccg-apply` passes, because
its first pass writes `scripts/ci/lint-cfn.sh` and `detect_stacks` reports
`bash` for any repository holding a `*.sh` file.

**Nothing in `assets/python/` is a shell script**, so that does not happen
here: after `ccg-apply` on a bare Python repository the detected stack list is
still `python` alone. `tests/baseline-python.test.sh` asserts it in both
directions, because it is the kind of property that quietly stops being true
the first time somebody adds a helper script to the stack.

### The resting state after one `ccg-apply`

**One pass clears every `required` Python rule.** That is better than the
TypeScript stack manages, and the reason is the shape of the remedies rather
than any virtue: `py.pyproject`'s `copy_asset` writes a file that satisfies
`py.ruff-config`, `py.ruff-format`, `py.mypy-config`, `py.mypy-strict`,
`py.test-runner` and `py.requires-python` at once, and `py.precommit-hook`'s
merge always succeeds.

Two findings remain:

- **`py.lockfile`**, `recommended`, with a `manual` remedy and therefore
  `remedy_available: false`. Producing a lockfile means resolving the
  dependency graph against a package index, which is a network operation this
  audit does not perform, and a hand-written lockfile is worse than none.
- **`py.dependabot`**, on the first pass only, for the `path_exists` reason
  above. It passes on the second.

## The scaffolded `pyproject.toml`

`copy_asset` never overwrites, so this file only ever lands in a repository
that had none — which, given the `*.py` half of the detector, is usually a
repository with a script or two and no packaging at all.

**There is no `[build-system]` table, deliberately.** uv reads a `[project]`
with no build backend as an *application* rather than a distributable package.
Declaring a backend would make `uv sync` try to build and install the project
itself, which fails on a repository whose source is not laid out as an
importable package — i.e. on most of the repositories this scaffold lands in.
A repository that publishes to PyPI adds the four lines its backend wants.

### `name = "changeme"`, and the rule that now catches it

**`py.name-not-placeholder` is `recommended`, and it is the third placeholder
rule in this baseline rather than the first.** Core ships two
placeholder-bearing assets and polices both — `docs.readme-not-placeholder`
and `agent.claude-md-not-placeholder`. This stack ships the third and, until
task 8, policed nothing: a scaffolded `pyproject.toml` scored green on
`py.pyproject` while declaring a distribution literally called `changeme`.
Task 7 recorded the rule as a candidate on the grounds that the plan's table
had no row for it; task 8 reads the whole `baseline/` tree as one standard,
and "two of three placeholders are policed" is the kind of incoherence no
per-stack review could see.

It is a **`query`, not a `command`**, and this is the one shape that makes
that legal against a TOML target: `!=` over a single field reduces to a
**boolean**, which is a scalar, so yq's TOML encoder has nothing to refuse.
Everything above about `command` checks applies to expressions that do not
reduce that far.

| `pyproject.toml` | verdict |
|---|---|
| absent | **skip** — `applies_when: {path_exists: pyproject.toml}`; `py.pyproject` is the rule that reports a missing file |
| `name = "changeme"` | **fail** |
| any other `name` | pass |
| no `[project]` table at all | pass — `// ""` makes an absent name a non-placeholder, and nothing here asks a repository to declare packaging metadata it does not have |
| present but unparseable | fail, with `<query error>` — the same `file_matches` limitation `py.requires-python` has, and for the same reason |

**`recommended` is structural, not a judgement about severity.** The remedy
can only be `manual`: nothing can invent a project's distribution name. A
`required` rule whose only remedy is `manual` is a rule no `ccg-apply` can
clear, so it would take every scaffolded Python repository *out* of
scaffold-to-green on the very pass that created the file. Core's two
placeholder rules are `recommended` for exactly that reason, and this one
follows them.

The two other candidate rules recorded by this plan are **not** added.
`references/typescript.md` records the call against `preinstall` and
`references/cloudformation.md` against the `reason`-presence check; both are
about *widening what the baseline demands*, whereas this one is about the
baseline keeping its own scaffold honest.

## The scaffolded CI workflow

`assets/python/ci-workflow.yml` lands at `.github/workflows/python-ci.yml` —
**not** `ci.yml`, because `copy_asset` never overwrites and a repository that
already has that very common filename would get
`skip ci.yml (already exists, and copy_asset never overwrites ...)` and stay
red until somebody passes `--force` or edits the file by hand; and not
`baseline.yml`, which belongs to the core baseline.

**`uv sync` rather than `uv sync --locked`**, and this is the one place the
file is deliberately less strict than its TypeScript counterpart. `npm ci`
fails outright without a `package-lock.json`; `--locked` would do the same
without a `uv.lock`, and `py.lockfile`'s remedy is `manual` because running
`uv lock` is a package manager's job this audit must not do. So a scaffolded
repository has a **green pipeline on the first push** and one `recommended`
finding telling it to commit a lockfile — rather than a red pipeline about a
file the scaffold could not create. Once `uv.lock` is committed, change it to
`uv sync --locked`.

**No `python-version` input.** uv reads `requires-python` out of
`pyproject.toml` and downloads a matching interpreter itself, so the version
lives in one place instead of two that can disagree. `py.requires-python` is
the rule that makes sure that one place is filled in.

**ruff runs twice**, because `ruff check` and `ruff format` are two different
tools sharing one binary: the first reports lint violations and says nothing
about layout, the second the reverse. A pipeline running only the first is the
commonest way to have ruff installed and still merge unformatted code.

## Versions pinned in this stack's assets

| what | version | where |
|---|---|---|
| `actions/checkout` | `11d5960a326750d5838078e36cf38b85af677262` (v4.4.0) | `assets/python/ci-workflow.yml` |
| `astral-sh/setup-uv` | `c771a70e6277c0a99b617c7a806ffedaca235ff9` (v9.0.0) | `assets/python/ci-workflow.yml` |
| `astral-sh/ruff-pre-commit` | `39d9ac5938dadb73df0564a45f163e25ff9fa6e2` (v0.16.1) | `assets/python/precommit-fragment.yaml` |

Both `uses:` refs are full commit SHAs with the tag in a trailing comment,
because `quality.actions-sha-pinned` is `required` and evaluates this file the
moment it lands in a repository. The `rev:` is pinned the same way and for the
same reason — `pre-commit autoupdate --freeze` writes and maintains that exact
form. The `uv` Dependabot ecosystem this stack adds watches none of them;
core's `github-actions` and `pre-commit` ecosystems do.
