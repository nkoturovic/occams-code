# OpenCode Harness Instructions (`occams-code`)

Inherits universal principles, skills, and wiki conventions from `~/.agents/AGENTS.md` (loaded via `opencode.jsonc`). Project `AGENTS.md` / `CLAUDE.md` files override these defaults.

## Agent Roles (`oh-my-opencode-slim`)

| Agent | Role |
|---|---|
| `orchestrator` | Primary coordinator; breaks work into verifiable steps and delegates to specialists |
| `oracle` | Deep reasoning, architecture trade-offs, and independent adversarial review |
| `explorer` | Codebase discovery and external docs/code search (`context7` and `gh_grep` MCPs) |
| `fixer` | Focused implementation, refactors, and bug fixes |
| `designer` | UI/UX layout, styling, and visual polish |
| `council` | Optional multi-model consensus when invoked explicitly |

## Controls & Commands

- **Session preset switch:** `/preset <name>` (binds subagent models for the current session without editing global config).
- **Structured execution:** `/deepwork` (bundled phased workflow skill).
- **Web search & subagents:** Native OpenCode `websearch` (Exa) and native async `subagent` delegation (`task_status`, `task_cancel`, `task_reply`, `task_report`).
- **Wiki bridge commands:** `/wiki` (project context), `/remember` (log durable outcomes), `/wiki-lint` (health check).

## `oc` CLI

- `oc presets` — list configured presets and per-role models
- `oc use <preset>` — switch the global default preset in `oh-my-opencode-slim.jsonc`
- `oc doctor` — verify OpenCode v2, config JSONC, permissions, and loaded agents
- `oc init [args]` — initialize a project `.agents/` workspace via `~/.agents/scripts/project-init.py`
- `oc [-p <preset>] [--solo] [opencode args...]` — launch OpenCode cleanly in `--standalone` mode
