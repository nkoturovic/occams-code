# OpenCode Harness Instructions (`occams-code`)

Inherits universal principles, skills, and wiki conventions from `~/.agents/AGENTS.md` (loaded via `opencode.jsonc`). Project `AGENTS.md` / `CLAUDE.md` files override these defaults.

## Agent Roles (`oh-my-opencode-slim`)

`opencode.jsonc` sets `"default_agent": "orchestrator"` (falls back to `build` under `oc --solo`), and `oh-my-opencode-slim.jsonc` enables `"freshForIndependentWork": true` so independent delegated tasks start clean subagent sessions while same-deliverable follow-ups resume cleanly.

| Agent | Role |
|---|---|
| `orchestrator` | Primary coordinator; decomposes work into verifiable steps and delegates to specialists |
| `oracle` | Deep reasoning, architecture trade-offs, and independent adversarial review (read-only) |
| `explorer` | Codebase discovery and external docs/code search (`context7` and `gh_grep` MCPs, read-only) |
| `fixer` | Focused implementation, refactors, and bug fixes (writer, shared `cwd`) |
| `designer` | UI/UX layout, styling, and visual polish (writer, shared `cwd`) |
| `council` | Multi-model read-only consensus for high-stakes or same-family review escalation |

## Delegation & Review Contract

- **Inline vs fan-out:** Handle small, single-file edits inline when context is already held; fan out parallel read-only `explorer` calls for discovery/docs (`context7`, `gh_grep`); use `oracle` for deep architecture or root-cause judgment.
- **Disjoint writers:** Both `fixer` and `designer` write to the shared `cwd`. Assign strictly disjoint file scopes to parallel writers and pass exact file paths plus concrete verification commands in every brief.
- **Adversarial review:** Before finalizing non-trivial changes, run a fresh `oracle` review (omit `sessionID`) on the actual diff/paths requiring `MUST-FIX`/`SHOULD-FIX`/`NIT` + `APPROVE`/`REVISE`; return verified `MUST-FIX` findings to `fixer` and re-verify (cap 2 rounds).
- **Cross-family escalation:** When the active preset's `oracle` shares a model family with `orchestrator` or `fixer`, or on high-stakes/security changes, escalate to `council` (multi-model read-only seats) or explicitly label the review `same-family (reduced independence)`.

## Controls & Commands

- **Session preset & workflows:** `/preset <name>` (session-scoped switch without editing global config), `/deepwork` (phased workflow skill).
- **Web search & subagents:** Native OpenCode `websearch` (Exa) and native async `subagent` delegation (`task_status`, `task_cancel`, `task_reply`, `task_report`).
- **Bridge commands:** `/wiki` (project context), `/remember` (log durable outcomes), `/wiki-lint` (health check), `/notes` (structured audio/video study notes).
