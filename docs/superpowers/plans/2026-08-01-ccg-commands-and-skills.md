# CCG Commands and Skills Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put a usable surface on the engine — four `/ccg:*` commands that drive `ccg-audit` and `ccg-apply` — and retire the three personal skills this plugin replaces.

**Architecture:** The commands are Markdown prompt files. They shell out to `bin/ccg-audit --format json` and consume the JSON contract fixed in plan 1; none of them re-parses the YAML manifest. `remedy.type` is what tells `/ccg:fix-repo` whether an action needs confirmation. No engine change.

**Tech Stack:** Markdown command and skill files, `.claude-plugin` manifests, bash tests.

**Scope:** Plan 4 of 4, the last. Plans 1 (engine), 2 (core baseline) and 3 (per-stack baselines) precede it.

## The honest limit of this plan

**Command files are prompts. Their behaviour cannot be unit-tested.** There is no harness that runs a slash command and asserts what the model did. Pretending otherwise would repeat plan 2's worst pattern, where assertions implied coverage that did not exist.

What *is* testable, and what this plan therefore tests:

- **Frontmatter validity** — every command parses, has the required fields, and declares a description that will actually appear in the picker.
- **Referential integrity** — every path, binary, flag, and rule id a command mentions exists. A command telling the model to run `ccg-audit --json` when the flag is `--format json` is a real, catchable defect.
- **Embedded shell** — every fenced bash block in every command is extracted and shellcheck-clean. Commands contain the exact invocations the model will run; a quoting bug there is as real as one in `bin/`.
- **The JSON contract they depend on** — assert the fields each command branches on are present in a live report, so a future engine change that drops `remedy.type` fails here rather than in front of a user.

What is not tested, and must be said plainly in the report: whether the prompt text actually produces the intended behaviour. That is established by using them, and by the dogfooding step in task 5.

## Global Constraints

- The plugin is named `ccg`, so commands resolve as `/ccg:<name>`. Do not rename it; the namespace is in `.claude-plugin/plugin.json` and every doc.
- Commands live in `commands/*.md`, skills in `skills/<name>/SKILL.md`.
- Commands consume `ccg-audit --format json` and **nothing else**. No command may parse `baseline/*.yaml` directly — that coupling is exactly what the JSON contract exists to prevent.
- Tests never need network or credentials; always `--offline`.
- Bash in tests: `set -euo pipefail`, 2-space indent, `readonly`; passes `shellcheck bin/ccg-audit bin/ccg-apply bin/lib/*.sh tests/*.sh` and `shfmt -d -i 2 -ci`.
- All three CI steps green before every commit — lint, `bash tests/run-all.sh`, `bin/ccg-audit --offline --format text`.
- Every behavioural claim written in a command, skill, or reference must be registered in `tests/docs-claims.test.sh`. Documentation contradicted measured behaviour eight times in plan 2; the guard exists so there is no ninth.
- Conventional commits.

## Two things to establish in task 1, before anything depends on them

Both are load-bearing and neither should be assumed from memory:

1. **How a plugin command locates its own plugin's files.** The commands must invoke `bin/ccg-audit` from wherever the plugin is installed, which is not the user's working directory. Determine the supported mechanism — `${CLAUDE_PLUGIN_ROOT}` is the likely answer — by checking the current Claude Code documentation or an installed plugin that does it. Verify it works before four commands depend on it. If there is no reliable mechanism, that is a design problem worth reporting before writing the commands.
2. **The command frontmatter schema.** Which fields are required, which are optional, and how `description` and `argument-hint` surface. Read an installed plugin's `commands/*.md` rather than inferring.

Record both in `references/commands.md` and register the claims in the docs guard.

---

### Task 1: Command scaffolding and `/ccg:audit-repo`

**Files:**
- Create: `commands/audit-repo.md`, `references/commands.md`
- Create: `tests/commands.test.sh`
- Modify: `.claude-plugin/plugin.json` if it must declare commands, `tests/run-all.sh`

**Interfaces:**
- Produces: the command-file conventions and `tests/commands.test.sh`'s validators, which tasks 2-4 extend. Establishes the plugin-root mechanism every later command uses.

`/ccg:audit-repo` is read-only and therefore the right place to start: it exercises the whole JSON contract with nothing at stake.

**What it does:** runs `ccg-audit --format json` against the current repo, renders the report grouped by category, then works the `manual` results with model review — reading the `references/` pointer each one carries and forming a judgement. It never writes.

**The `manual` results are the reason this is a command and not a shell alias.** The engine deliberately cannot answer "is this IAM policy least-privilege" or "is this README actually useful"; it reports `status: manual` with a pointer. The command's job is to do that reading. A version that only pretty-prints the JSON has skipped the interesting half.

- [ ] **Step 1: Establish the two unknowns above.** Report what you found before writing the command.

- [ ] **Step 2: Write `tests/commands.test.sh`**

Four validator families, applied to every file in `commands/`:

```bash
# 1. Frontmatter parses and carries the required fields.
# 2. Every fenced bash block is shellcheck-clean.
#    Extract with awk, write to a temp file, lint, report the command file
#    and block index on failure.
# 3. Every ccg-audit / ccg-apply flag mentioned appears in that binary's
#    own usage output. This catches --json vs --format json.
# 4. Every rule id mentioned exists in the loaded manifest.
```

Validator 3 is the one that earns its place: a command referencing a flag that does not exist fails silently at the worst moment, and nothing else in the project would catch it.

For validator 2, note that a fenced block may legitimately be an example of *output* rather than a command. Decide how to distinguish them — a language tag convention is the obvious answer — and document it in `references/commands.md` so tasks 2-4 follow it.

- [ ] **Step 3: Run to verify it fails** — no `commands/` directory exists.

- [ ] **Step 4: Write `commands/audit-repo.md`.** It should: run the audit, render grouped by category with the score, then for each `manual` result read its reference and give a judgement. It must be explicit that it never writes, and it should surface `error` results prominently if any appear, since those mean the manifest is broken rather than the repo.

- [ ] **Step 5: Add a JSON-contract assertion** — the fields this command branches on (`score`, `results[].status`, `.category`, `.detail`, `.rationale`) are present in a live `--offline` report. Mutation-test by removing one from `bin/ccg-audit`'s output and confirming red.

- [ ] **Step 6: All three CI steps; commit.**

---

### Task 2: `/ccg:fix-repo`

**Files:** `commands/fix-repo.md`; modify `tests/commands.test.sh`

**What it does:** audits, presents the remediation plan, applies remedies for `fail` results, re-audits.

**The confirmation rule is the whole design, and it comes from the JSON:**

| `remedy.type` | Behaviour |
|---|---|
| `copy_asset` | Apply without asking — it never overwrites, and refuses symlinks and paths outside the repo |
| `merge_asset` | **Confirm first** if the destination already exists and this tool did not author it |
| `command` | **Confirm first** for anything that changes org-visible GitHub state |
| `manual` | Report the instruction. Never act. `remedy_available` is `false` |

**`remedy_available` means reachable, not non-`manual`.** Plan 3 changed this: it is `false` for a `manual` remedy, and also for a `copy_asset` whose destination already exists or is a symlink, because `copy_asset` never overwrites and refuses symlinks — so the remedy would decline to act. It therefore depends on whether `--force` was passed. Branch on it directly rather than on `remedy.type`, and do not assert the old equivalence.

`remedy.type` and `remedy.dest` are in the contract precisely so this command does not have to re-parse the manifest. Use them.

**Three properties to get right, each learned the hard way:**

- **The eleven `gh` remedies write to GitHub.** Plan 2 found they could target the wrong repository entirely, because the engine resolves `origin` and `gh` resolves `upstream` first. That is fixed in the manifest, but the command must still name the repository in its confirmation prompt. "Apply `gh repo edit --enable-squash-merge`?" tells the user nothing about *where*.
- **`--dry-run` exists and this command should offer it.** Presenting the plan before applying is the point.
- **A failed remedy must be visible.** `ccg-apply` continues past individual failures by design; the command must surface which ones failed rather than reporting a clean run because the process exited 0.

- [ ] **Step 1: Assertions** — extend the validators; add a contract assertion that `remedy.type` and `remedy.dest` are present, and that `remedy_available` is `false` for a `manual` remedy and for a `copy_asset` whose destination already exists. Do **not** assert it is false for exactly the `manual` remedies — plan 3 made the field mean reachability, and that assertion would fail.
- [ ] **Step 2: Run; confirm failure.**
- [ ] **Step 3: Write the command.**
- [ ] **Step 4: Mutation-test the contract assertion** — remove `remedy` from `bin/ccg-audit`'s output; confirm red.
- [ ] **Step 5: All three CI steps; commit.**

---

### Task 3: `/ccg:new-repo`

**Files:** `commands/new-repo.md`; modify `tests/commands.test.sh`

The most sequenced of the four. It asks for name, visibility, description, topics, stacks and whether it is an npm package, then:

1. `gh repo create --clone`
2. Apply every `copy_asset` and `merge_asset` remedy for core plus the selected stacks
3. SHA-pin every workflow action
4. One initial commit, pushed to `main`
5. Apply GitHub settings and branch protection
6. `ccg-audit` as the exit gate — required failures must be zero

**Step 5 comes after step 4 deliberately.** Protecting `main` before any commit exists means commit #1 fights a gate whose required CI check has never run. This is the one moment direct-to-main is legitimate, and the command should say so where a reader will see it, because it looks like a mistake otherwise.

**Two corrections from earlier plans that must not be reintroduced:**
- Step 3 was originally written as `npx pinact run`. **pinact is not an npm package** — it is a Go binary from GitHub releases. Plan 1 found this the hard way.
- Branch protection has a `manual` remedy in the baseline, not a `command` one, because `PUT .../protection` is a full replacement with four required nullable body params: a one-field update silently deletes existing protection. If this command applies protection directly it must send a complete body, and it must be a deliberate, confirmed step.

**Also:** plan 3 makes `gh.branch-protection` and friends read whichever mechanism the repo uses. A newly created repo has neither, so all three will fail until step 5. Sequence and message accordingly.

- [ ] **Step 1: Assertions** — validators, plus a check that every `gh` subcommand and flag the command names exists in the installed `gh`'s help output. This is the command most likely to rot as `gh` changes.
- [ ] **Step 2-4: Write it; verify; commit.** No repository may be created during testing — validation is static.

---

### Task 4: `/ccg:audit-org` and the `github-org-review` skill

**Files:** `commands/audit-org.md`, `skills/github-org-review/SKILL.md`; modify `tests/commands.test.sh`

The org-level counterpart: GitHub Organization settings rather than a single repo. The design spec says `github-org-review` migrates "unchanged in scope".

**Read `~/.claude/skills/github-org-review/SKILL.md` first and port it faithfully.** Where its checks overlap the `gh.*` rules, decide deliberately: does the org command defer to `ccg-audit` for per-repo settings and cover only org-level ones, or does it sweep repos too? A sweep across an org is the more useful tool and the org census in plan 2 showed why — 13 of 16 CCG-Labs repos turned out to be ruleset-protected in a way the baseline originally misread. Say what you chose.

If it does sweep, it must consume `ccg-audit --format json` per repo rather than reimplementing any check.

- [ ] **Step 1-5:** assertions, write the command and the skill, verify referential integrity against the real `gh api` org endpoints read-only, all three CI steps, commit.

**No write calls during development.** Read-only GETs only.

---

### Task 5: Skill migration, dogfooding, and retirement

**Files:** `skills/quality-baseline/SKILL.md`, `README.md`, `.claude-plugin/*`; delete the three personal skills

The last task. It makes the plugin installable and retires what it replaces.

**The migration map, from the design spec:**

| Personal skill | Fate |
|---|---|
| `create-repo` | **Does not survive.** Its mechanical settings became `baseline/core.yaml` rules, its rationale became `references/github.md`, its sequencing became `commands/new-repo.md`. Verify all three landings before deleting it. |
| `quality-baseline` | Becomes `skills/quality-baseline/SKILL.md`, rewritten to drive `ccg-audit`/`ccg-apply` rather than reimplementing detection and remediation |
| `github-org-review` | Migrated in task 4 |

- [ ] **Step 1: Verify the `create-repo` landing.** For each substantive item in `~/.claude/skills/create-repo/SKILL.md`, point at where it now lives — a rule id, a reference section, or a command step. Produce that mapping as a table in your report. **Anything with no landing is a gap**: either add it or record it deliberately. Do not delete the source until this table is complete.

- [ ] **Step 2: Write `skills/quality-baseline/SKILL.md`.** The original detected stacks, read per-stack reference docs, reported gaps, and filled them. All four of those are now engine behaviour. The skill becomes thin: run the audit, interpret it, drive `ccg-apply`. Resist porting the old logic — a skill that reimplements detection is a second source of truth and the thing this project was built to eliminate.

- [ ] **Step 3: Install the plugin from this repo and use it.** This is the only real test the commands get.

```bash
/plugin marketplace add CCG-Labs/ccg-best-practices-claude-plugin
/plugin install ccg
```

Then run `/ccg:audit-repo` against this repo and at least one other, and `/ccg:fix-repo --dry-run` against a scratch repo. Record what actually happened, including anything that read badly or produced a confusing prompt. **This step's output is the deliverable** — everything before it is static validation.

- [ ] **Step 4: Update `README.md`** with installation and a short description of each command.

- [ ] **Step 5: Retire the personal skills.** Only after step 1's table is complete and step 3 succeeded:

```bash
rm -rf ~/.claude/skills/create-repo \
       ~/.claude/skills/quality-baseline \
       ~/.claude/skills/github-org-review
```

`eval-dependency` and `expert-review` stay personal — out of scope by the original decision, though `eval-dependency` is arguably a repo-practice skill and could move later.

**Confirm with the user before deleting.** These are their personal skills, deletion is outside this repo, and the plugin must be demonstrably working first.

- [ ] **Step 6: Final verification** — all three CI steps, the full suite, and a last read of the four commands as a set: do they use consistent language, does each say what it will and will not do, and would someone who has never seen this project understand what `/ccg:audit-repo` is going to do to their repo?

---

## After this plan

The plugin is complete against the original design. Open items recorded across plans 1-3 and not addressed here live in `.superpowers/sdd/*/progress.md` and the project memory — chiefly the engine-side `{owner_repo}` substitution in `remedy.cmd`, the `docs-claims` guard's phrase-versus-semantics limitation, and whatever plan 3's integration task surfaces.
