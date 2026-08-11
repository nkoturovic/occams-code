---
name: oh-my-opencode-slim
description: Configure and improve oh-my-opencode-slim for the current user. Use when users want to tune agents, models, prompts, custom agents, skills, MCPs, presets, or plugin behavior. Also use when recurring workflow friction suggests a safe config or prompt improvement.
---

# oh-my-opencode-slim v2.2.11 Configuration Skill

Help users configure, customize, and safely improve their
oh-my-opencode-slim setup. Prefer the smallest durable change: tune models,
adjust prompts, add focused custom agents, restrict skills/MCPs, and document
restart requirements.

## When to Use

Use this skill when the user asks about or would clearly benefit from changes to:

- `~/.config/opencode/oh-my-opencode-slim.json[c]`
- `<project>/.opencode/oh-my-opencode-slim.json[c]`
- agent models, variants, presets, or provider routing
- project-local or user-level prompt overrides
- custom agents under `agents.<name>`
- custom agent `prompt` and `orchestratorPrompt` blocks
- skills, MCP access, tool behavior, or disabled agents
- background orchestration, session reuse, multiplexer panes, `/loop`, or DeepWork
- recurring workflow friction that a prompt/config change can solve

Use it proactively only with restraint. If the user repeatedly asks for the
same rule, suggest adding it to a project-local prompt/config first.

## Project-Local Customization Is First-Class

Use project files for project-specific behavior. Use user files only for global
defaults that should affect every project.

| Path | Use |
|---|---|
| `<project>/.opencode/oh-my-opencode-slim.jsonc` | Project plugin config with comments/trailing commas |
| `<project>/.opencode/oh-my-opencode-slim.json` | Project plugin config as strict JSON |
| `~/.config/opencode/oh-my-opencode-slim.jsonc` | User plugin config with comments; takes precedence over user `.json` |
| `~/.config/opencode/oh-my-opencode-slim.json` | User plugin config, often generated from `model-profile.jsonc` |
| `~/.config/opencode/opencode.json` | OpenCode core config: plugin registration, providers, MCPs, permissions |
| `.opencode/loop-history/` | Local `/loop` history/state; normally keep uncommitted |

Prompt override files can exist at both project and user scope:

| Path | Use |
|---|---|
| `.opencode/oh-my-opencode-slim/{agent}.md` | Project full prompt replacement |
| `.opencode/oh-my-opencode-slim/{agent}_append.md` | Project append-only prompt tuning |
| `.opencode/oh-my-opencode-slim/{preset}/{agent}.md` | Project preset-specific replacement |
| `.opencode/oh-my-opencode-slim/{preset}/{agent}_append.md` | Project preset-specific append |
| `~/.config/opencode/oh-my-opencode-slim/{agent}.md` | User full prompt replacement |
| `~/.config/opencode/oh-my-opencode-slim/{agent}_append.md` | User append-only prompt tuning |
| `~/.config/opencode/oh-my-opencode-slim/{preset}/{agent}.md` | User preset-specific replacement |
| `~/.config/opencode/oh-my-opencode-slim/{preset}/{agent}_append.md` | User preset-specific append |

Built-in prompt file names are exact agent names:
`orchestrator`, `oracle`, `librarian`, `explorer`, `designer`, `fixer`,
`observer`, and `council`.

Prefer `{agent}_append.md` for small behavior tuning. Use `{agent}.md` only
when the user intentionally wants to replace the bundled prompt entirely.

## Prompt Lookup Order

When a preset is active, prompt files resolve in this order:

1. Project preset directory: `.opencode/oh-my-opencode-slim/{preset}/`
2. Project root directory: `.opencode/oh-my-opencode-slim/`
3. User preset directory: `~/.config/opencode/oh-my-opencode-slim/{preset}/`
4. User root directory: `~/.config/opencode/oh-my-opencode-slim/`
5. Built-in plugin prompt from the package

At each location, `{agent}.md` is a full replacement and
`{agent}_append.md` appends to the selected base prompt.

In 2.2.11, an inline config `prompt` (available on custom agents) takes
precedence over any replacement prompt file, which in turn overrides the
bundled prompt. An `_append.md` file always applies last, after the selected
base prompt is resolved.

## v2.1.0+ Merge Rules

- Project config is loaded automatically at startup; no generator is needed.
- Project `preset` selects the active preset for that project.
- Project `presets` now deep-merge with user presets. You may override a single
  field under `presets.<preset>.<agent>` without copying the whole preset.
- Nested object overrides merge where the plugin schema supports them.
- Arrays replace when set. Top-level arrays such as `disabled_agents` and
  `disabled_mcps` do not concatenate; list the complete desired value.
- Agent-level arrays such as `skills`, `mcps`, and model fallback lists also
  replace when explicitly overridden.
- Deep-merge cannot unset inherited nested keys; choose a replacement value or
  override at the narrowest useful level.

Minimal project override:

```jsonc
{
  "preset": "openai",
  "presets": {
    "openai": {
      "fixer": {
        "model": "openai/gpt-5.6-sol",
        "variant": "xhigh",
        "temperature": 0.8
      }
    }
  }
}
```

Cross-preset built-in override:

```jsonc
{
  "agents": {
    "librarian": {
      "skills": [],
      "mcps": ["web-search-prime", "context7"]
    }
  }
}
```

## v2.2.11 Runtime and Features

- **`/preset` writes configuration; it is not a hot swap**: use the TUI
  autocomplete selection, apply the preset, then reload OpenCode or start a new
  conversation. The active conversation keeps its already-loaded agent config.

- **Council fallback chains remain supported**: a councillor's `model` field
  accepts an array
  for ordered fallback. Entries may be plain model ID strings or `{ "id", "variant" }`
  objects. The chain runs top-to-bottom; the first model that succeeds is used.
- **Council manager controls were removed**: do not configure
  `council.councillor_execution_mode`, `council.timeout`, or
  `council.councillor_retries`, and do not use `council.master`. Councillors
  dispatch in parallel through native councillor subagents; keep the synthesis
  agent under `presets.<preset>.council`.
- **Legacy top-level `tmux` was removed**: keep terminal integration under the
  supported top-level `multiplexer` object.
- **Background strategy stays schema-defaulted**: omit
  `backgroundJobs.strategy` so the default `latest` preserves current
  behavior. Do not opt into `checkpoint-compatible` without cache telemetry.
- **Background retention and idle continuation stay schema-defaulted**: also
  omit `backgroundJobs.maxRetainedSnapshots` and `backgroundJobs.continueOnIdle`.
  Omission keeps the upstream defaults — `maxRetainedSnapshots: 20` and
  `continueOnIdle: false` — which are identical in 2.2.8 and 2.2.11; omission
  never disabled retention. Do not restore the 2.2.6 default-on idle nudges.
- **New optional `backgroundJobs` fields stay omitted**: 2.2.11 adds
  `maxContextLines` (default `50000`), `wallClockTimeoutMs` (default `0`), and
  `abortGraceMs` (default `10000`). Assert the upstream defaults; add explicit
  values only if runtime evidence requires them.
- **`fallback` schema is exactly two keys** in 2.2.11: `enabled` and
  `maxRetries` (default `3`) — the number of consecutive rate-limit responses
  before the chain aborts or swaps to the next model. The legacy keys
  `timeoutMs`, `retryDelayMs`, `retry_on_empty`, and `runtimeOverride` were
  removed; 2.2.11 silently strips them before strict parsing, but they must
  not be configured — doctors reject their generated presence. There is no
  `fallback.chains` key; fallback chains are derived from agent model arrays.
- **`stripOrchestratorModel`** is optional, but is not recommended for this
  setup; leave it unset unless there is a separately validated need.
- **`image_routing`** supports `auto` and `direct`. Omission or `auto` preserves
  Observer-first image routing; select `direct` only intentionally.
- **Built-in and preset permission support** is restored. Keep overrides
  least-privileged and preserve existing permissions unless a task requires a
  change.
- **Multiplexer support** now includes cmux in addition to the existing
  supported backends.
- **v2.2.4 bundled-skill baseline**: `verification-planning` is bundled.
  `release-smoke-test` is no longer bundled, but this setup's customized local
  copy remains available and should be treated as local, not plugin-managed.
- **v2.2.5 managed-skill history**: its managed skill hashes were unchanged, so
  no bundled or customized local skill content was overwritten for that
  roll-forward.
- **v2.2.7 managed skill hashes are still unchanged**: do not overwrite
  plugin-managed bundled skill content for this roll-forward.
- **Schema pin history**: v2.2.8 schema bytes were unchanged from v2.2.7. The
  active schema URL is now pinned to 2.2.11, whose strict schema removes the
  top-level `interview` and plugin `websearch` blocks and adds `webfetch`;
  this setup keeps `webfetch` omitted/defaulted.
- **`/interview` and the delegate-retry hook are removed** in 2.2.11. A
  task-fit rejection is rerouted to a fitting agent or surfaced to the user;
  it is never blindly retried.
- **Plugin `websearch` MCP is removed** in 2.2.11. Web search is OpenCode
  1.18.16's built-in `websearch` tool backed by hosted Exa — keyless: no
  `EXA_API_KEY` required, and none is sent while it stays unset. A non-empty
  exported `EXA_API_KEY` is honored as an `exaApiKey` query parameter on the
  hosted MCP URL, so `bin/oc` unsets it after the shared env load, the
  installer refuses it pre-mutation, and the doctor flags it CRITICAL.
  Registered via `OPENCODE_ENABLE_EXA=1` and pinned
  deterministic via `OPENCODE_WEBSEARCH_PROVIDER=exa`. Per-agent permissions
  keep it least-privilege: allowed for orchestrator, oracle, designer, and
  librarian; denied for explorer, fixer, and observer; council/councillors
  remain denied by OMO's later wildcard rule.
- **Dependency graph is intentionally split**: the root config pins
  `@opencode-ai/plugin`/`@opencode-ai/sdk` exactly 1.18.16, while OMO 2.2.11
  resolves its own nested plugin/SDK exactly 1.18.13. Never assert root equals
  nested. Public source stays lock-free; installed layouts require at least
  one supported lock (`package-lock.json` or `bun.lock`) and validate every
  lock present.
- **`compactSidebar`** now defaults to `true`: the agent sidebar renders
  compactly out of the box; set it `false` to restore the old spacing.
- **Background result handling was corrected in 2.2.8**: child events are
  attributed to the actual child session, background `session.error` results
  are reported, and fallback races reconcile to the winning child result
  instead of a stale competing outcome.
- **Terminal lifecycle reconciliation is automatic**: after a terminal result is
  injected, the scheduler lifecycle-reconciles the job automatically. The
  Orchestrator must still consume and verify that result before advancing.
  `reconcile_task` was removed in v2.2.8; never attempt to call it.
- **Active task IDs cannot be resumed or amended**: `task()` with an active task
  ID or alias errors. Queue amendments until the job is terminal, then resume
  only sessions listed under **Reusable Sessions**.
- **Task history is prompt-cache stable**: while a task is running, task
  tool-result history is normalized for cache stability. Terminal results remain
  intact for consumption and verification.
- **ACP identifies its client version**: ACP requests now send
  `clientInfo.version`.
- **Manual-operation waits are process-local**: `wait_for_user` is the explicit
  boundary for user action in the current process. It is not durable state and
  must not be described as surviving a restart.
- **Task-fit rejection is deliberate**: a child that rejects an assignment as
  outside its role has not completed the task. Re-route to a fitting agent or
  surface the rejection; do not retry the same mismatched assignment as if it
  were an ordinary fallback failure.
- **Council is still native and parallel**: it remains compatible with
  `subagent_depth: 1`. Councillor rows are hidden from the sidebar, while their
  tasks and multiplexer panes remain operational.
- **Established behavior otherwise remains unchanged**: `/preset`,
  process-local `wait_for_user`, council execution, child attribution,
  fallback/error handling, and task-fit rejection retain their established
  semantics.
- **Foreground fallback and Kimi routing are unchanged from 2.2.4**: preserve
  current fallback chains and the canonical direct Kimi wire ID `k3`.

Configure runtime fallback behavior under the top-level `fallback` object.
Configure a councillor's ordered fallback chain in that councillor's `model`
array; there is no per-councillor `fallback` object.

Plugin or configuration changes require an OpenCode restart.

### GPT-5.6 reasoning and OAuth limits

- OpenAI hides raw chain-of-thought by design. OpenCode already requests
  reasoning summaries and encrypted multi-turn continuity; do not duplicate
  those options in agent config.
- OpenCode 1.18.16 is the pinned host. Provider effort handling and
  context-overflow recognition improvements (introduced in 1.18.4) remain in
  effect. This setup still
  keeps its explicit, tested OAuth-safe `limit` values (`context: 500000`,
  `input: 372000`, `output: 128000`) and explicit `max` variants. Keep fallback
  effort in model-level `options` so cross-provider agent fallback arrays do
  not leak OpenAI-specific settings.
- Pro serialization is now supported, but do not change this setup's current
  Sol route speculatively. Evaluate any Pro route separately before adopting it.
- `subagent_depth` support (default `1`, introduced in OpenCode 1.18.4) remains;
  this setup explicitly sets `"subagent_depth": 1` in `opencode.json`.
- Do not confuse the OMO background scheduler ("V2") with the experimental
  OpenCode v2: OpenCode v2 lacks required runtime parity, is deferred, and is
  not installed. Recursive peer delegation is a separate nested-safe OMO
  project; keep `subagent_depth: 1` until that project lands.

### Direct Kimi K3 routing

- Keep the local selector `kimi-for-coding/kimi-k3-1m`, but map it to the
  canonical direct API wire ID `k3`; `k3[1m]` is not a valid direct wire ID.
- `options.effort: "max"` is intrinsic. OpenCode may serialize
  `thinking: {"type":"adaptive","display":"summarized"}` alongside
  `output_config.effort: "max"`. The request must still omit `temperature`,
  `budgetTokens`, `budget_tokens`, and `reasoningEffort`.
- The local 1M context / 128K output values (1,048,576 / 131,072 tokens) are
  declared metadata expected for entitled plans. No successful request above
  262K tokens has been locally proven.

## Common Customizations

- **Switch presets**: use `/preset` autocomplete to write the selected generated
  or custom preset, then reload or start a new conversation; it does not hot
  swap the active conversation.
- **Tune models**: assign different models/variants per agent.
- **Limit costs**: use cheaper models for `explorer`, `librarian`, and `fixer`.
- **Improve quality**: use stronger models for `orchestrator`, `oracle`, or
  design-heavy `designer` work.
- **Control skills**: set `skills` per agent with `["*"]`, explicit names, or
  exclusions like `["*", "!codemap"]`.
- **Control MCPs**: set `mcps` per agent with the same allow/exclude style.
- **Enable optional agents**: remove agents from `disabled_agents` and configure
  an appropriate model, such as a vision-capable `observer`.
- **Add custom agents**: define focused specialists under `agents.<name>`.
- **Tune prompts**: override or extend prompts for project or user workflow
  preferences.
- **Guide delegation**: add `orchestratorPrompt` for custom agents so the
  Orchestrator knows when to call them and when not to.

## Schema Boundaries

- Built-in agents (`orchestrator`, `oracle`, `librarian`, `explorer`,
  `designer`, `fixer`, `observer`, `council`) can set models, variants, skills,
  MCPs, options, permissions, and display names in config.
- Built-in agent `prompt` and `orchestratorPrompt` fields are not supported in
  `oh-my-opencode-slim.json[c]`; use markdown prompt files instead.
- Unknown keys under top-level `agents` are custom agents. Custom agents may use
  `prompt` and `orchestratorPrompt` directly in config.

## Custom Agent Pattern

Custom agents work best when they are narrow, repeatable, and easy to route.
Constrain `skills` and `mcps` explicitly, often to `[]`, and rely on the
runtime permission scaffolding derived from those fields. Do not add a new
`permissions`/`permission` field for custom agents.

```jsonc
{
  "agents": {
    "api-reviewer": {
      "model": "openai/gpt-5.6-sol",
      "variant": "high",
      "prompt": "You review API design, compatibility, error semantics, and migration risk. Return concise findings with file references.",
      "orchestratorPrompt": "Delegate to @api-reviewer for API contract changes, public SDK changes, backwards-compatibility questions, or migration-risk review. Do not use it for routine implementation.",
      "skills": [],
      "mcps": []
    }
  }
}
```

Good custom agents have:

- a specific job;
- clear trigger and non-use conditions in `orchestratorPrompt`;
- only the skills and MCPs they actually need;
- a model appropriate to the task's judgment/cost needs.

Avoid duplicating existing specialists:

- codebase scouting → `explorer`
- external docs/research → `librarian`
- architecture/debugging/review → `oracle`
- UI/UX polish → `designer`
- scoped mechanical implementation → `fixer`

## Loops and Multi-Phase Work

- Use the official `/loop` command for quick user-facing execute/verify loops.
- Keep `.opencode/loop-history/` local; it should normally stay uncommitted.
- Prefer DeepWork for broad, risky, or multi-phase work that needs a persistent
  plan and verification gates.
- Do not replace `/loop` or DeepWork with ad hoc prompt machinery unless the
  user explicitly asks for plugin development.

## Safe Improvement Rules

Configuration changes affect future agent behavior, so treat them as user-owned.

1. Ask before changing config or prompts unless the user explicitly requested
   the exact edit.
2. Prefer project-local files for project-only behavior.
3. Prefer narrow changes; do not rewrite prompts when an append rule solves it.
4. Preserve existing settings and comments where practical.
5. Mention cost, permission, or delegation changes before applying them.
6. Tell the user whether OpenCode needs a restart or next run to apply changes.

## Configuration Workflow

When making or proposing changes:

1. Inspect the active user and project config files.
2. Identify active `preset` and relevant agent blocks.
3. Choose the smallest useful config or prompt change.
4. Ask for confirmation unless already explicitly authorized.
5. Apply the edit carefully and preserve unrelated settings.
6. Validate that JSON/JSONC remains parseable or run the available config check.
7. Explain activation: "Reload OpenCode or start a new conversation after
   applying this change."

## Prompt Tuning Pattern

Prompt edits are best for recurring behavior that should happen across many
sessions.

Good reasons to tune a prompt:

- The Orchestrator repeatedly delegates too much or too little.
- A specialist repeatedly misses a project-specific convention.
- The user wants a stable communication or verification style.
- The team has a recurring review checklist or deployment rule.

Poor reasons to tune a prompt:

- A one-off task failed once.
- Normal session instructions solve the current problem.
- The change would make the agent worse for general use.

When suggesting a prompt improvement, say:

```text
I noticed this is recurring. I can add a small rule to <agent/config path> so
future runs handle it automatically. Want me to make that config change?
```

## Final Checklist

- [ ] Did the user confirm config/prompt edits, unless explicitly requested?
- [ ] Did the edit preserve existing settings?
- [ ] Is the active preset still valid?
- [ ] Are skill/MCP/tool permissions intentional and minimal?
- [ ] Did you mention reload/new-conversation behavior?
