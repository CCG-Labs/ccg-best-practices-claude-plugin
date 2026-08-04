# ccg

A Claude Code plugin from CCG Labs.

## Install

```bash
/plugin marketplace add CCG-Labs/ccg-best-practices-claude-plugin
/plugin install ccg
```

## Layout

```
.claude-plugin/plugin.json       plugin manifest
.claude-plugin/marketplace.json  marketplace manifest
commands/                        slash commands (*.md)
agents/                          subagents (*.md)
skills/                          skills (<name>/SKILL.md)
hooks/                           hooks (hooks.json)
```
