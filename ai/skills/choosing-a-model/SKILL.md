---
name: choosing-a-model
description: Use when delegating work to a subagent or a new agent session, writing `model:` or `effort:` in agent or skill frontmatter, choosing `/model` or `/effort`, or deciding whether to escalate after a wrong or shallow result. Covers Claude Fable, Opus, Sonnet and Haiku tiers and effort levels.
---

# Choosing a model

The model sets **how capable** Claude is. Effort sets **how thorough** it is. Pick the model per task, and leave effort at its default.

## Current models: look them up, don't recall them

Model IDs, prices and default effort levels change with every release. Don't quote them from memory.
- For IDs, prices and defaults, read the **Current Models** table in the built-in `claude-api` skill.
- For what each alias is for, read https://code.claude.com/docs/en/model-config.
- In this skill, tiers are named by alias: `fable`, `opus`, `sonnet`, `haiku`. Aliases resolve to the newest version.

## Task to tier

| The work | Tier |
|---|---|
| Lookups, grep and list, running tests, mechanical edits fully specified (renames, bulk replace) | `haiku` |
| Scoped implementation from a clear spec (including UI from a written spec or mockup), writing, everyday coding | `sonnet` |
| Planning, code review, verification, debugging a known area, research synthesis, unfamiliar code | `opus` |
| Ambiguous or long-running work: root cause of an outage with unclear evidence, multi-day builds, architecture calls, work where a mistake is costly (billing, auth, prod data, security) | `fable` |

- **A checker is never weaker than the maker.** Review or verify a `sonnet` result with `opus` or above. Give the checker the work, not your conclusion.
- **Trivial work needs no routing.** If it's a handful of tool calls, do it yourself.
- **Fable costs the most.** It may also draw on usage credits. Use it where the table says, not as a default.

## Effort

- **Leave effort at the model's default.** Don't set `effort` on a subagent unless the user asks for it.
- **Treat effort as a standing preference, not a per-task knob.** Anthropic's guidance is to start from the default and tune it for the type of work.
- `ultrathink` in a prompt raises effort for a single turn.

## Subagents inherit unless pinned

The model is resolved in this order:
1. the per-call `model` alias
2. the agent file's `model:` field, including `inherit`
3. the `CLAUDE_CODE_SUBAGENT_MODEL` environment variable
4. the main session's model

So when the main session switches with `/model`, every inheriting subagent switches too. To keep a cheap agent cheap, pin it: pass `model: "haiku"` on the call, or set `model:` in its file.

## When a result is wrong

Ask whether it **didn't know enough** or **didn't try hard enough**.

| Symptom | Change |
|---|---|
| It had the context, clearly tried, and was still wrong. Or it was confidently wrong about something subtle | Use a larger **model** |
| It skipped a file, didn't run the tests, or stopped early | Raise the **effort** one level (only if it was below the default) |
| The brief was vague or missing context | Fix the **prompt** first |

Change one thing at a time. Otherwise you can't tell what fixed it.

## Sources

Check these again when `claude-api` shows a new model family:
- Anthropic blog, "Choosing a Claude model and effort level in Claude Code" (2026-07-07): https://claude.com/blog/claude-model-and-effort-level-in-claude-code
- Model configuration: https://code.claude.com/docs/en/model-config
- Subagents, model resolution order: https://code.claude.com/docs/en/sub-agents
