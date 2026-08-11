# Occam's Code

> OpenCode integration layer for [occams-agentic](https://github.com/nkoturovic/occams-agentic) — sharpened by Occam's Razor.
> *The simplest solution that fully solves the problem is the correct solution.*

The OpenCode-specific configuration layer for the [occams-agentic](https://github.com/nkoturovic/occams-agentic) AI framework. Provides multi-model orchestration, a smart launcher (`oc`), and curated agent presets on top of the universal skills, scripts, and wiki from occams-agentic.

**The default `balanced` and budget `cheap` presets work fully with just an OpenRouter API key.** Other presets unlock additional capabilities if you have Anthropic / DeepSeek / Z.AI / Kimi keys, OpenAI OAuth, or Alibaba Qwen `/connect` auth, but you don't need them to start.

## Quick Start

```bash
# 1. Install occams-agentic (universal layer)
git clone https://github.com/nkoturovic/occams-agentic.git && cd occams-agentic
./bin/bootstrap.sh

# 2. Install occams-code (OpenCode layer)
cd .. && git clone https://github.com/nkoturovic/occams-code.git && cd occams-code
./scripts/install.sh                                    # interactive
```

## What's Included

- **`oc` launcher** (`bin/oc`) — Interactive preset picker, project initialization, health checks, and permission toggles
- **10 presets** — `balanced` (default) and `cheap` are OpenRouter-only; `deepseek`, `premium`, `custom`, `openai`, opt-in `openai-fast`, `kimi`, `qwen`, and `glm-alibaba` use additional providers
- **6 OpenCode scripts** — Config generator, model health check, project init, state detection, log cleanup, interactive installer
- **Slash commands** — Repository-provided commands are tracked under `commands/`. Installed oh-my-opencode-slim may also expose prompt commands such as `/deepwork`, `/loop`, and `/reflect`; these inject workflow prompts rather than providing execution engines or automatic continuation.
- **oh-my-opencode-slim** plugin — 7 agent roles with curated models, fallback chains, and council multi-LLM consensus
- **model-profile.jsonc** — Model-mapping source of truth. Edit, run `oc --sync-profile` to regenerate oh-my-opencode-slim.json, restart. Per-agent MCP/skill assignments live in oh-my-opencode-slim.json (committed preset). Plus per-project overrides via `.opencode/oh-my-opencode-slim.jsonc`
- **MCP servers** — Plugin MCPs from oh-my-opencode-slim 2.2.11: context7 (library docs) and gh_grep (grep.app code search). Opt-in Z.AI MCPs: zai_vision (image analysis) and web-search-prime (Z.AI web search) — these remain separate and require `Z_AI_API_KEY`. Web search is not a plugin MCP: OpenCode 1.18.16's built-in `websearch` uses hosted Exa (see [MCP Servers](#mcp-servers)).
- **OpenCode skills** — OpenCode-specific skills are tracked under `skills/`; universal skills such as audio-analysis, video-analysis, and lecture-notes come from occams-agentic.

### Prerequisites

- [**occams-agentic**](https://github.com/nkoturovic/occams-agentic) — must be installed first (provides `~/.agents/` with skills, scripts, and wiki)
- [OpenCode](https://opencode.ai) exactly 1.18.16 — install via the official path at <https://opencode.ai/docs/install>
- Python 3.10+, Bash 4.0+, [jq](https://stedolan.github.io/jq/), git, curl
- `npm` or `bun` (for installing the exact plugin + root OpenCode graph)
- An OpenRouter API key for the out-of-box `balanced` or `cheap` preset; additional providers are optional

<details>
<summary>Platform-specific notes</summary>

- **Linux:** bash 4+ is default. `sudo apt install python3 jq git curl` (Debian/Ubuntu) / `brew install jq` (others)
- **macOS:** `brew install bash jq` — system bash 3.2 won't run `oc`. After install, run with `/opt/homebrew/bin/bash` or `chsh -s /opt/homebrew/bin/bash`.
- **Windows:** Use WSL2 — same as Linux from inside WSL.

</details>

### Install

```bash
git clone https://github.com/nkoturovic/occams-code.git && cd occams-code
./scripts/install.sh                                          # interactive (recommended)
```

The installer:

1. Copies OpenCode-specific scripts, commands, configs, AGENTS.md to `~/.config/opencode/`
2. Installs the exact direct graph: `oh-my-opencode-slim@2.2.11` plus root `@opencode-ai/plugin@1.18.16` and `@opencode-ai/sdk@1.18.16` (OMO's managed nested plugin/SDK remain 1.18.13 — intentionally different contracts)
3. Sets up API keys (interactively, shell-visible in `~/.config/secrets/env`)

> **Note:** `~/.agents/` (skills, scripts, wiki) is set up by occams-agentic's `bootstrap.sh` — run that first.

Set up your API keys in `~/.local/share/opencode/auth.json` and `~/.config/secrets/env`. See [INSTALL.md](INSTALL.md) for the full reference and manual install instructions.

### First Launch

```bash
oc --doctor              # Verify config + wiki health
oc                       # Interactive: pick preset, launch
oc --preset cheap        # Skip prompts, use the cheap preset
oc --sync-profile        # Regenerate oh-my-opencode-slim.json from model-profile.jsonc
```

## Usage

### The `oc` Launcher

```
oc                  Interactive launch (first run picks preset)
oc --quick          Skip prompts, use project/global config directly
oc --no-init        Skip project config setup and workspace init
oc --preset <name>  Set preset, create project config, launch
oc --doctor         Run diagnostics (config, wiki, lint)
oc --sync-profile    Regenerate config from model-profile.jsonc
oc --init-project   Create project wiki page + AGENTS.md + project .agents workspace
oc --ingest-repo URL  Snapshot GitHub repo into wiki
oc -c               Continue last session
```

Project workspace init (`AGENTS.md` + `.agents/` + wiki page) asks for confirmation in interactive mode. It defaults to yes (`[Y/n]`) for normal directories, including empty folders with sensible names, and defaults to no (`[y/N]`) only for obvious temp/scratch dirs. `--quick` keeps non-prompting auto-init behavior when a project config already exists; `--no-init` disables both project config setup and workspace init.

### Permissions

By default `opencode.json` ships with `"permission": "allow"` — the agent auto-approves every tool call. This is good for trusted local work; not great for code you didn't write yourself.

- `oc --safe` — temporarily switches to permission prompts for the current session (restored on exit).
- To make prompts the persistent default, remove `"permission": "allow"` from `~/.config/opencode/opencode.json`. Then use `oc --unsafe` for one-off auto-approve sessions.

### The Wiki

The wiki at `~/.agents/wiki/` follows Karpathy's LLM Wiki pattern:

- **`raw/`** — Immutable source documents (articles, repos, papers). Never modify.
- **topic directories** — LLM-generated knowledge base (`concepts/`, `patterns/`, `projects/`, etc.)
- **`AGENTS.md`** — Schema that tells the LLM how to maintain the wiki

Open `~/.agents/wiki/` in [Obsidian](https://obsidian.md) for the best experience. The LLM maintains all content — you provide sources and curate.

### Presets

| Preset | Use case | Primary-route access | Notes |
|--------|----------|----------------------|-------|
| `balanced` | **Default** — daily development | OpenRouter only | DeepSeek V4 Pro (orchestrator/oracle/fixer/council), Nemotron Free (explorer/librarian), Gemini 3.5 Flash (designer/observer); all fallbacks also use OpenRouter |
| `cheap` | Exploration, bulk tasks | OpenRouter only | Qwen3-Coder Free (orchestrator/fixer), DeepSeek V4 Pro (oracle), Nemotron Free (explorer/librarian/council), Gemini 3.5 Flash (designer/observer); all fallbacks also use OpenRouter |
| `deepseek` | DeepSeek-heavy reasoning | DeepSeek API + Z.AI + OpenRouter | DeepSeek V4 Pro (orchestrator/oracle/librarian/council), GLM-5.2 (explorer/fixer), Gemini 3.5 Flash (designer/observer) |
| `premium` | Complex architecture, debugging | Anthropic + OpenRouter | Claude Opus 4.7 (orchestrator/oracle/council), Claude Sonnet 4.6 (explorer/librarian/fixer), Gemini 3.5 Flash (designer/observer) |
| `custom` | Subscription-based | Z.AI + OpenAI OAuth + Kimi + DeepSeek | GLM-5.2 (orchestrator/librarian/fixer), GPT-5.6 Sol (oracle), GPT-5.6 Terra (explorer), Kimi K3 1M (designer/observer), DeepSeek V4 Pro (council) |
| `openai` | OpenAI-first via OAuth | OpenAI OAuth (`/connect`) | GPT-5.6 Sol (orchestrator/oracle/fixer/council), GPT-5.6 Terra (explorer/librarian/designer/observer) |
| `openai-fast` | Opt-in faster OpenAI route | OpenAI OAuth (`/connect`) | Fast/Priority transport with the same GPT-5.6 Sol/Terra role configuration as `openai` |
| `kimi` | K3-first coding | Kimi + OpenAI OAuth (`/connect`) + DeepSeek | Intrinsic-max Kimi K3 1M (orchestrator), GPT-5.5 Fast xhigh (oracle), GPT-5.6 Sol Fast high (fixer/support roles/chair), K3 + GPT-5.5 Fast + DeepSeek council reviewers |
| `qwen` | Qwen-first coding | Alibaba Qwen (`/connect`) + OpenAI OAuth (`/connect`) + DeepSeek | Qwen 3.8 Max Preview xhigh (orchestrator), GPT-5.5 Fast xhigh (oracle), GPT-5.6 Sol Fast high (fixer/support roles/chair), Qwen xhigh + GPT-5.5 Fast xhigh + DeepSeek V4 Pro max council reviewers |
| `glm-alibaba` | GLM-first on Alibaba billing | Alibaba Qwen (`/connect`) + OpenAI OAuth (`/connect`) + DeepSeek | GLM-5.2 via Alibaba Token Plan (orchestrator/librarian), GPT-5.6 Sol (oracle/fixer), GPT-5.6 Terra (explorer/designer/observer), DeepSeek V4 Pro (council) |

**The default `balanced` and budget `cheap` presets work fully with just an OpenRouter key.** The other presets require additional API keys or subscriptions for their primary routes.

`openai-fast` is the opt-in ChatGPT OAuth Fast/Priority sibling of `openai`. Its roles, capabilities, reasoning effort, fallbacks, and council configuration are identical. The released Codex catalog describes about 1.5× generation speed with increased usage; the exact GPT-5.6 usage multiplier is unpublished. In the interactive installer, choosing OpenAI recommends normal `openai`; unattended installs default to `balanced` unless a preset is specified.

`kimi` keeps the local selector `kimi-for-coding/kimi-k3-1m` but maps it to the canonical direct API wire model `k3`; `k3[1m]` is not a valid direct wire ID. K3 uses intrinsic max effort, text+image input, and no temperature. Its 1,048,576-token context and 131,072-token output are declared metadata expected for entitled plans; no successful request above 262,144 tokens has been locally proven. Every GPT route in the preset and council uses Fast/Priority transport. The K3 orchestrator's first fallback is the dedicated GPT-5.6 Sol Fast-high alias; the fixer uses GPT-5.6 Sol Fast high with K3 and DeepSeek fallbacks. The repository default remains `balanced`.

`qwen` is the public/source Qwen counterpart to `kimi`: only the direct Kimi lead and council reviewer are replaced. It uses the exact built-in selector `alibaba-token-plan/qwen3.8-max-preview` at explicit `xhigh` reasoning with no explicit temperature; there is no stable `qwen3.8-max` alias. OpenCode 1.18.16's built-in catalog (`models.opencode.ai`) supplies the OpenAI-compatible adapter, base URL, 1,000,000-token context, 131,072-token output, text/image/video input, and low/medium/xhigh variants, so `config/opencode.json` intentionally has no Alibaba provider block. The built-in `alibaba-token-plan` path is preferred for OpenCode; do not copy the official manual `@ai-sdk/anthropic` + `/compatible-mode/v1` recipe over it because that recipe conflicts with Qwen's protocol-specific endpoint table and creates a separate provider. `/connect` writes provider-keyed credentials to `~/.local/share/opencode/auth.json`, outside this repository; no Qwen secret belongs in the repo or installer prompts. One minimal live empty-directory `--pure` canary with the exact preview ID and `--variant xhigh` identified `qwen3.8-max-preview` and returned exactly `QWEN_CANARY_OK`, proving stored `/connect` auth, built-in routing, preview-ID acceptance, and a response. It did not test long context, vision/video, tools, or large reasoning consumption. Qwen's direct-role temperature remains omitted because the server default/clamp yields 0.6 and a role temperature would propagate to fallback models. The built-in limit remains 1,000,000 context / 131,072 output; 983,616 is a manual-client cap, not the built-in model limit. The inherited Kimi and OpenRouter Kimi fallbacks, public skills/MCPs, GPT-5.5 Fast xhigh oracle, Sol Fast support roles/chair, and DeepSeek V4 Pro max council reviewer remain unchanged. The repository default remains `balanced`.

`glm-alibaba` uses the same GLM-5.2 model as `custom` for its lead roles but bills it through Alibaba Token Plan (`alibaba-token-plan/glm-5.2` via `/connect`) instead of Z.AI (`zai-coding-plan/glm-5.2`) — same model, different provider. OpenAI OAuth GPT-5.6 Sol/Terra covers the oracle, fixer, explorer, designer, and observer support roles, and DeepSeek V4 Pro remains the council route. It is opt-in (the interactive installer never auto-recommends it); selecting it adds the Alibaba Qwen, OpenAI, and DeepSeek provider routes. The repository default remains `balanced`.

`/preset` uses TUI autocomplete to select a preset and writes that choice to
configuration. It does not hot-swap the active conversation; reload OpenCode or
start a new conversation after applying it.

### Per-Project Config

The `oc` launcher creates `.opencode/oh-my-opencode-slim.jsonc` (preferred, supports comments) or `.json` in your project root on first run. Override preset or individual agent models:

Switch preset:
```jsonc
{ "preset": "cheap" }
```

Switch one agent's model (recommended — explicit temperature):
```jsonc
{
  "agents": {
    "orchestrator": {
      "model": "deepseek/deepseek-v4-pro",
      "variant": "max",
      "temperature": 1.0
    }
  }
}
```

**Important:** Always set `temperature` explicitly when switching models — otherwise the preset's temperature (tuned for the original model) leaks through. See the annotated template in this repo for full documentation.

**Deep-merge gotchas:**
- Omitted keys inherit from global config — set only what you want to change
- Arrays (`skills`, `mcps`, `disabled_agents`) are **replaced entirely**, not appended — list all desired values
- Nested objects (`options`) merge recursively — you cannot unset keys by omission
- oh-my-opencode-slim v2.1.0 deep-merges project `presets` with user presets, so project configs can override a single preset/agent without redefining every preset

The plugin deep-merges project config with global config. Edit the file directly — no wizard needed. `.opencode/` is gitignored.

### Continuing Old Sessions After Config Changes

> ⚠️ When you continue an old session (via startup prompt or `/sessions`), OpenCode restores the model from the session's **last user message**, overriding your current config. Subagents are unaffected — they always use the current config.

**Workaround:** After continuing an old session, use `/models` to select the correct model. Temperature and options are always from the current config — only the model ID needs fixing. Alternatively, start a new session instead.

### Scripts

OpenCode-specific scripts (universal scripts like `project-init.py`, `transcribe`, `analyze-video.py`, `wiki-lint.py`, `lecture-*.py`, and `repo-ingest.py` are provided by occams-agentic at `~/.agents/scripts/`):

| Script | Purpose |
|--------|---------|
| `model-profile.py` | **Config generator** — regenerates model assignments in oh-my-opencode-slim.json from model-profile.jsonc (per-agent MCP/skill config is in the committed preset) |
| `doctor-model-check.py` | Model health check — verifies API connectivity and model availability (used by `--doctor`) |
| `project-init.py` | Compatibility wrapper → `~/.agents/scripts/project-init.py` |
| `detect-project-state.py` | Project state detection (reads `.opencode/` — used by `--doctor`) |
| `cleanup-logs.sh` | Weekly cleanup for OpenCode core and oh-my-opencode-slim logs |
| `install.sh` | Interactive installer for the occams-code layer |

### Agents

1 orchestrator + 6 specialist agents, each with curated models per preset:

| Agent | Role | Delegation trigger |
|-------|------|--------------------|
| **orchestrator** | Main agent, delegates to specialists | — (this is you) |
| **@oracle** | Architecture, code review, complex debugging | High-stakes decisions, persistent bugs |
| **@fixer** | Fast implementation, test writing | Bounded tasks, multi-file changes |
| **@observer** | Visual analysis: images, PDFs, video → text facts | File-on-disk visual content |
| **@designer** | UI/UX, responsive layouts, visual polish | User-facing interfaces |
| **@explorer** | Parallel codebase search | Finding files before reading them |
| **@librarian** | Library docs, API references | Version-specific behavior, unfamiliar APIs |

### Council

Multi-LLM consensus for high-stakes decisions. Runs multiple models in parallel and synthesizes their responses.

omo-slim 2.2.11 keeps council native and parallel with `subagent_depth: 1`.
Councillor rows are hidden from the sidebar, while their tasks and multiplexer
panes remain operational. Release 2.2.8 also corrected child attribution,
background `session.error` reporting, and fallback-race reconciliation. A
task-fit rejection is not successful completion: re-route the assignment or
surface the rejection instead of retrying the same mismatched child. 2.2.11
also removed the `/interview` command and the delegate-retry hook.

Terminal jobs automatically lifecycle-reconcile after their result is injected,
but the Orchestrator must still consume and verify the result. The
`reconcile_task` tool was removed in 2.2.8 and must not be called. Calling
`task()` with an active task ID or alias errors: queue amendments until terminal,
then resume only sessions listed under **Reusable Sessions**. Running task
tool-result history is normalized for prompt-cache stability while terminal
results remain intact. ACP requests now include `clientInfo.version`.
`wait_for_user` remains an explicit process-local manual-operation boundary, not
durable restart state; `/preset`, council, attribution, fallback/error handling,
and task-fit rejection retain their established semantics.

Current config uses supported `multiplexer` and preset-scoped council synthesis;
removed top-level `tmux` and `council.master` keys are invalid. Keep
`backgroundJobs.strategy` omitted so the schema default `latest` remains active;
also omit `backgroundJobs.maxRetainedSnapshots` and
`backgroundJobs.continueOnIdle` — omission keeps the upstream defaults, which are
identical in 2.2.8 and 2.2.11 (`maxRetainedSnapshots: 20`,
`continueOnIdle: false`). Do not adopt `checkpoint-compatible` without cache
telemetry.

### MCP Servers

**Plugin MCPs (from oh-my-opencode-slim 2.2.11, always enabled):**

| Server | Purpose |
|--------|---------|
| **context7** | Remote library documentation lookup |
| **gh_grep** | Search code across open-source repos via grep.app |

**Built-in web search (not an MCP):** OpenCode 1.18.16 provides a built-in
`websearch` tool backed by hosted Exa — it requires no API key and, while
`EXA_API_KEY` stays unset, sends no key material. A non-empty exported
`EXA_API_KEY` *is* honored (OpenCode appends it to the hosted Exa MCP URL as
`?exaApiKey=<key>`), so keyless mode requires it unset: the `oc` launcher
unsets it after the shared env load, the installer refuses to run while it
is set in the environment or actively assigned in `~/.config/secrets/env`,
and the doctor flags a non-empty value as CRITICAL. The launcher/install
environment sets `OPENCODE_ENABLE_EXA=1` (registers hosted Exa search) and
`OPENCODE_WEBSEARCH_PROVIDER=exa` (pins deterministic routing; without the
override, OpenCode selects per session between hosted providers). Per-role
access is preserved: orchestrator, oracle, designer, and librarian may use
`websearch`; explorer, fixer, and observer are denied; council/councillors
remain denied by OMO role permissions.

**Opt-in Z.AI MCPs (only if you set `Z_AI_API_KEY`):**

| Server | Purpose |
|--------|---------|
| **zai_vision** | Image analysis, UI-to-code, OCR, technical diagrams, video |
| **web-search-prime** | Z.AI web search (alternative to Exa websearch) |

Both ship in the default `opencode.json` as enabled, but require `Z_AI_API_KEY` to be set in your environment (the config uses `{env:Z_AI_API_KEY}` template). Without the key, they fail silently. The agent-config `mcps` lists in `oh-my-opencode-slim.json` reference these names harmlessly regardless.

### Setting Up Z.AI

The Z.AI MCPs ship in the default config. To activate them, set `Z_AI_API_KEY` in your environment:

```bash
# Add to ~/.config/secrets/env (or ~/.profile)
export Z_AI_API_KEY="your-key-here"
source ~/.profile
```

The installer also offers to set this up during interactive install.

## Workflow Principles

See [AGENTS.md](AGENTS.md) for the complete agent rules, delegation table, pipeline workflows, and specialist instructions.

## Directory Structure

```
~/.config/opencode/              ← occams-code (OpenCode integration layer)
├── AGENTS.md                    # OpenCode-specific agent rules and workflows
├── opencode.json                # Core config (providers, MCPs, LSPs)
├── oh-my-opencode-slim.json     # Presets, agents, fallback chains, council
├── model-profile.jsonc          # Model-mapping source of truth (regenerated into oh-my-opencode-slim.json)
├── bin/oc                       # Launcher script
├── scripts/                     # OpenCode-specific scripts
├── commands/                    # Slash command definitions
└── skills/                      # OpenCode skills (codemap, simplify, clonedeps)

~/.agents/                       ← occams-agentic (harness-agnostic framework)
├── AGENTS.md                    # Tool-agnostic workspace schema
├── repos/                       # Cloned repos, outside the wiki vault
├── scratch/                     # Ephemeral agent workspace
├── skills/                      # Universal skills (audio-analysis, video-analysis, lecture-notes, etc.)
├── scripts/                     # Universal scripts (transcribe, analyze-video.py, lecture-*.py, etc.)
└── wiki/                        # Karpathy-style LLM Wiki (Obsidian-compatible)
    ├── AGENTS.md                # Wiki schema (LLM follows these rules)
    ├── index.md                 # Master routing table
    ├── log.md                   # Append-only activity log
    ├── raw/                     # Immutable source documents
    │   ├── articles/ papers/ docs/ forums/ assets/ user/ _inbox/
    │   └── repos -> ../../repos # Symlink to cloned repos outside vault
    └── projects/ domain/ languages/ patterns/ concepts/ entities/ sources/ comparisons/
```

## License

MIT — see [LICENSE](LICENSE).
