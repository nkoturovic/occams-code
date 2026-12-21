# OpenCode Harness Rules (`occams-code`)

Adds to `~/.agents/AGENTS.md`, which `opencode.jsonc` loads beside this file. The `subagent` tool already describes each agent, so only what it omits is here.

- **One shared checkout.** Every agent works in the same `cwd`, with no isolation. Touch only the files your brief names, never revert or reformat another agent's edits, and give parallel writers (`fixer`, `designer`) disjoint file scopes.
- **Review gate** — this harness's form of the Adversarial Review Invariant. Before finalising a non-trivial change, `orchestrator` starts a fresh, read-only `oracle` review (omit `sessionID`) of the actual diff or paths. Verdict: `APPROVE` or `REVISE`. On `REVISE`, return the verified `MUST-FIX` findings to the same `fixer` session and re-review fresh; after 2 rounds, report what is still open instead of looping.
- **Independence.** When `oracle` shares a model family with `orchestrator` or `fixer`, or the change is security-sensitive or high-stakes, review with `council` (multi-model, read-only) or label the verdict `same-family (reduced independence)`. `/preset <name>` switches the lineup for the session.
- **Solo mode.** Under `oc --solo` these agents do not exist: apply the global invariant with any fresh subagent.
