# ccg

CCG Labs repository best practices, packaged as a Claude Code plugin.

The plugin ships skills and commands that tell Claude what a well-set-up CCG
Labs repo looks like and how to get one there. Claude reads them and does the
work — there is no engine, no manifest, and no compliance score.

## Install

```bash
/plugin marketplace add CCG-Labs/ccg-best-practices-claude-plugin
/plugin install ccg
```

## What's in it

Nothing yet. The skeleton is in place and the content gets added one piece at
a time.

## Layout

```
.claude-plugin/plugin.json       plugin manifest
.claude-plugin/marketplace.json  marketplace manifest
commands/                        slash commands (*.md)
agents/                          subagents (*.md)
skills/                          skills (<name>/SKILL.md)
hooks/                           hooks (hooks.json)
```

## Developing

Point Claude Code at a local checkout to try changes before pushing:

```bash
/plugin marketplace add /path/to/ccg-best-practices-claude-plugin
/plugin install ccg
```

Bump `version` in both `.claude-plugin/plugin.json` and
`.claude-plugin/marketplace.json` together — they are read separately and
drift between them is invisible until someone installs.
