# Two-Repo Sync Runbook: Live Setup ↔ occams-code + occams-agentic

> **Purpose:** Guide an AI agent through syncing changes between a live setup and the two repos (occams-code for OpenCode layer, occams-agentic for universal framework).
>
> **This is not automatic.** It requires judgment — personal data must be scrubbed, intentional differences preserved.

## Two-Repo Architecture

The setup is split across two repos:

- **[occams-agentic](https://github.com/nkoturovic/occams-agentic)** — Harness-agnostic framework deployed to `~/.agents/` (skills, scripts, wiki template, AGENTS.md schema, conventions)
- **occams-code** (this repo) — OpenCode integration layer deployed to `~/.config/opencode/` (launcher, presets, MCPs, agent config, OpenCode-specific skills/scripts)

There are three directions:
- **Live → occams-agentic:** Universal improvements to the framework. Sync skills/scripts/wiki-template.
- **Live → occams-code:** OpenCode-specific changes. Sync config/AGENTS.md/commands.
- **Repo → Live:** Either repo got improvements. Backport to live setup.

## occams-code File Map

### Files that SYNC (identical content, both directions)

| File | Live location | Repo location | Notes |
|------|--------------|---------------|-------|
| Launcher | `~/.config/opencode/bin/oc` | `bin/oc` | ~409 lines |
| OpenCode scripts | `~/.config/opencode/scripts/` | `scripts/` | 5 synced files: model-profile.py, doctor-model-check.py, project-init.py (compat wrapper), detect-project-state.py, cleanup-logs.sh. Installer: scripts/install.sh (repo source for interactive setup, synced to live) |
| Commands | `~/.config/opencode/commands/*.md` | `commands/*.md` | 6 files: model-switch.md, permissions.md, preset.md, remember.md, wiki.md, wiki-lint.md |
| OpenCode skills | `~/.config/opencode/skills/` | `skills/` | 3 OpenCode-specific skills: codemap, clonedeps, simplify |
| model-profile.jsonc | `~/.config/opencode/model-profile.jsonc` | `config/model-profile.jsonc` | Model assignment source of truth (default preset = `balanced` in repo). Live stays at root for backward compat with `oc --sync-profile`; repo uses `config/` subdir for cleaner structure — both are valid and intentionally different. |
| opencode.json | `~/.config/opencode/opencode.json` | `config/opencode.json` | Copied as-is (no generation step) |

### Files that SYNC with SCRUBBING (live → repo only)

| File | Live location | Repo location | What to scrub |
|------|--------------|---------------|---------------|
| AGENTS.md | `~/.config/opencode/AGENTS.md` | `AGENTS.md` | See scrubbing checklist below |
| oh-my-opencode-slim.json | `~/.config/opencode/oh-my-opencode-slim.json` | `config/oh-my-opencode-slim.json` | Default preset (`balanced`), subscription paths → OpenRouter prefixes, observer skills/temp |

### Files that DO NOT SYNC (occams-code)

| File | Why | Lives where |
|------|-----|-------------|
| `auth.json` | API keys — NEVER share | Live only |
| `budget.json` | Personal spending data | Live only |
| `package.json` / `package-lock.json` / `bun.lock` | Live-only root package surfaces — no public counterpart. Independent version contract: root pins `@opencode-ai/plugin`/`@opencode-ai/sdk` 1.18.16, while oh-my-opencode-slim 2.2.11 resolves its own nested plugin/SDK 1.18.13. Never assert root equals nested. | Live only |
| `backups/`, `logs/` | Personal session data | Live only |
| Wiki content (`~/.agents/wiki/`) | Personal knowledge base | Live only |
| `README.md`, `INSTALL.md`, `LICENSE`, `CLAUDE.md` | Repo documentation | Repo only |

### occams-agentic files (synced separately)

Universal files that live in `~/.agents/` and sync to the occams-agentic repo:
- Skills: agent-browser, audio-analysis, code-review, lecture-notes, pr-integration, video-analysis
- Scripts: analyze-video.py, transcribe, lecture-scenes.py, lecture-fusion.py, lecture-clips.py, project-init.py, wiki-lint.py, repo-ingest.py
- AGENTS.md (tool-agnostic schema) → occams-agentic root
- wiki-template/ → occams-agentic
- conventions/ → occams-agentic

See occams-agentic repo for its sync conventions.

## Intentional Differences

These differences are **deliberate** — do not "fix" them:

| Aspect | Live Setup | Repo |
|--------|-----------|------|
| Default preset | Your chosen default (e.g., `custom`) | `balanced` |
| Fallback chain order | Your preference (e.g., subscription-first) | OpenRouter-first (broadest compatibility) |
| Workflow Principles intro | May mention your preset/subscription | Generic (no preset-specific text) |
| Council default | Your preset | `balanced` |
| Providers table order | Your primary first | openrouter first |
| Auth paths | May have personal paths (e.g., `~/.local/share/opencode/auth.json`) | Generic `auth.json` |
| Presets | May use a different active default | 10 (`balanced`, `cheap`, `deepseek`, `premium`, `custom`, `openai`, `openai-fast`, `kimi`, `qwen`, `glm-alibaba`) — default remains `balanced`; OpenAI recommends normal `openai` |
| Per-project config | `.opencode/oh-my-opencode-slim.jsonc` (preferred) or `.json` with personal overrides | Same file, plugin reads natively, deep-merges |
| Direct provider routing | e.g., `anthropic/claude-sonnet-4-6` (no OpenRouter markup) | OpenRouter for general presets/chains; `custom` may keep subscription providers |
| Agent workspace | `~/.agents/` | Managed by occams-agentic (bootstrap.sh); occams-code references it |

## Scrubbing Checklist

When copying live → repo, check for and remove ALL of these:

### Personal references
- [ ] `/home/<username>/` or `$HOME` with specific paths → replace with generic or remove
- [ ] Your GitHub username / real name / org name
- [ ] Personal project names in examples or defaults
- [ ] Personal auth paths (e.g., `~/.local/share/opencode/auth.json` → `auth.json`)

### Preset/subscription context
- [ ] Lines mentioning your specific preset as "active" → change to `balanced (default)`
- [ ] "subscription-based" / "subscription APIs are slower" / "compensate with parallelism" → remove
- [ ] "concurrency mitigates subscription latency" → simplify to just "parallel"
- [ ] Your provider listed first → reorder to openrouter-first
- [ ] Default preset in repo must stay `balanced` (custom can remain available)

### Config-specific
- [ ] **`balanced` preset must be OOB-usable with OpenRouter-only API key** — primary models all `openrouter/*` (no direct `deepseek/`, `anthropic/`, `kimi-for-coding/`, `zai-coding-plan/` references in primary `model` fields). Same for `cheap`.
- [ ] General preset/fallback chains should use OpenRouter equivalents (custom may keep subscription models)
- [ ] Council default pointing to your preset → point to `balanced`
- [ ] Default preset must be `balanced`
- [ ] omo-slim core/TUI pins and generated schema are exact `2.2.11`; top-level `tmux`, `council.master`, and removed council manager controls are absent; `multiplexer` and preset-scoped council synthesis remain; omit `backgroundJobs.strategy`, `backgroundJobs.maxRetainedSnapshots`, and `backgroundJobs.continueOnIdle` so the upstream defaults (`latest`, 20 retained snapshots, `false`) stay active — omission never disabled retention; the default was already 20 in 2.2.8 and remains 20 in 2.2.11
- [ ] Installer package specs stay exact: `oh-my-opencode-slim@2.2.11` and generated Z.AI local MCP `@z_ai/mcp-server@0.1.4`
- [ ] 2.2.11 task lifecycle guidance is active: terminal jobs auto-reconcile after result injection but results are consumed and verified; removed `reconcile_task` is never called; active task IDs/aliases reject `task()` reuse; amendments wait until terminal; only **Reusable Sessions** resume; running task result history is prompt-cache normalized while terminal results remain intact; ACP sends `clientInfo.version`; `/preset`, process-local `wait_for_user`, council, attribution, fallback/error handling, and task-fit rejection remain unchanged
- [ ] Package/lock contract: public source stays lock-free (no `package.json` or lockfiles committed). Installed layouts must have at least one supported lock (`package-lock.json` or `bun.lock`), and every lock present must validate against the exact pins — root `oh-my-opencode-slim` 2.2.11 and `@opencode-ai/plugin`/`@opencode-ai/sdk` 1.18.16 with OMO-managed nested 1.18.13; never assert root equals nested. The installer selects the PM read-only before any mutation (lock ownership; no lock → bun then npm preference; both locks must already be exact or it refuses with upkeep guidance) and never falls back across PMs once a package command has begun mutating state
- [ ] Managed plugin cache contract: discover the cache with `opencode debug paths` (parse the unique `cache` line, then append `packages`; never hardcode a platform path), force non-LLM resolution with `OPENCODE_DISABLE_PROJECT_CONFIG=1 opencode --print-logs --log-level INFO agent list` from an empty directory and assert the OMO agents appear (plugin load is fail-open, so exit code alone is insufficient), validate only the active exact-version cache directory, retain older exact caches as rollback state, and remove only a corrupt active exact directory. `opencode debug config` alone is weak evidence because it can print the configured spec after a fail-open load
- [ ] Prompt precedence (omo-slim 2.2.11): inline config `prompt` (custom agents) takes precedence over a replacement prompt file, which overrides the bundled prompt; an append file (`{agent}_append.md`) always applies last
- [ ] 2.2.11 removals stay removed: no `/interview`, no delegate-retry hook (a task-fit rejection is rerouted, not blindly retried), and no plugin `websearch` MCP — web search is OpenCode 1.18.16's built-in hosted Exa (keyless: no `EXA_API_KEY` required and none sent while unset; a non-empty exported `EXA_API_KEY` is honored as an `exaApiKey` MCP-URL query parameter, so `bin/oc` unsets it after the shared env load, the installer refuses it pre-mutation, and the doctor flags it CRITICAL) with both `OPENCODE_ENABLE_EXA=1` and `OPENCODE_WEBSEARCH_PROVIDER=exa` set. The fallback schema is exactly `enabled` + `maxRetries`; `timeoutMs`, `retryDelayMs`, `retry_on_empty`, and `runtimeOverride` are absent
- [ ] No claim that live and public Qwen installer helpers are aligned: the live installer intentionally lacks public's focused Qwen availability preflight, and script realignment is explicitly deferred — never copy one side's installer helpers over the other to "fix" the drift. The public preflight accepts the public lead layout only (Qwen xhigh orchestrator + GPT-5.5 Fast xhigh Oracle); a preserved private live-layout config refuses safely before any mutation
- [ ] `openai-fast` stays opt-in and OAuth-specific, with `openai` parity; describe about 1.5× generation speed and increased usage without claiming an unpublished GPT-5.6 multiplier
- [ ] `kimi` uses local intrinsic-max selector `kimi-for-coding/kimi-k3-1m`, mapped to canonical direct wire ID `k3` (never `k3[1m]`), for the orchestrator; its declared 1M/128K metadata is expected for entitled plans, but no >262K request has been locally proven; every GPT route uses Fast/Priority, including Sol Fast high for the fixer and the dedicated Sol Fast-high orchestrator fallback; the repo default remains `balanced`
- [ ] `qwen` structurally matches public `kimi` except direct lead/reviewer substitutions: exact built-in selector `alibaba-token-plan/qwen3.8-max-preview` at explicit `xhigh`, no explicit lead temperature, no nonexistent stable alias; GPT-5.5 Fast oracle, Sol Fast support/chair, Kimi/OpenRouter Kimi fallbacks, skills/MCPs, and DeepSeek council route stay unchanged
- [ ] Qwen stays built-in: OpenCode 1.18.16's built-in catalog (`models.opencode.ai`) supplies the preferred OpenAI-compatible adapter/base URL, 1,000,000 context, 131,072 output, text/image/video modalities, and low/medium/xhigh variants; 983,616 is only a manual-client cap. `/connect` writes provider-keyed credentials to `~/.local/share/opencode/auth.json`; do not add `provider.alibaba-token-plan` or any Qwen secret. Do not copy the official manual `@ai-sdk/anthropic` + `/compatible-mode/v1` recipe over the built-in path: it conflicts with Qwen's protocol-specific endpoint table and creates a separate provider. Keep direct-role temperature omitted because the server default/clamp yields 0.6 and role temperature propagates to fallbacks. The minimal live empty-directory `--pure` xhigh canary accepted the exact preview ID and returned `QWEN_CANARY_OK`, proving stored auth, built-in routing, ID acceptance, and response—but not long context, vision/video, tools, or large reasoning consumption. The repo default remains `balanced`
- [ ] **Z.AI MCPs (zai_vision + web-search-prime): no hardcoded keys** — default `config/opencode.json` may ship them enabled, but only with `{env:Z_AI_API_KEY}` / inherited env placeholders. Never commit a real key. The installer can also inject user-specific MCP blocks when opted in.
- [ ] `opencode.json.instructions` should include `"~/.agents/AGENTS.md"` (provided by occams-agentic bootstrap.sh)
- [ ] Observer skills: `["video-analysis", "lecture-notes", "audio-analysis"]` in all presets — keep `audio-analysis` (resolves AGENTS.md inconsistency).
- [ ] Custom model table in AGENTS.md → replace with pointer to oh-my-opencode-slim.json
- [ ] Per-project overrides in `.opencode/oh-my-opencode-slim.jsonc` → strip personal models
- [ ] **Hardcoded API keys in opencode.json `mcp.*.environment` / `mcp.*.headers`**: live may have real Z.AI keys baked in. Repo never has real keys. `{env:Z_AI_API_KEY}` is safe and should be preserved; literal key values must be removed.
- [ ] Do NOT commit `oh-my-opencode-slim.json` to repo root — only `config/oh-my-opencode-slim.json`
- [ ] Do NOT add a repo-owned copy of occams-agentic's root AGENTS.md — it is managed separately
- [ ] Do NOT sync wiki-template/ — now in occams-agentic repo
- [ ] Trim unreferenced models from provider model tables, stale OpenRouter entries not used by any agent/fallback, and redundant direct-provider duplicates
- [ ] Keep `deepseek-v4-flash` declared (useful Flash-tier option for direct DeepSeek users editing model-profile)

### Verification
After scrubbing, run these to confirm clean state:

```bash
cd /path/to/occams-code

# 1. No personal data leaked
rg -l 'personal_username|/home/[a-zA-Z]|specific_project_name' . --type-not binary || echo "✓ no personal paths"

# 2. No real API keys leaked
rg -l '[a-f0-9]{32}\.[A-Za-z0-9]{16,22}' . --type-not binary || echo "✓ no leaked keys"

# 3. JSON validity
jq empty config/opencode.json && jq empty config/oh-my-opencode-slim.json && echo "✓ JSON valid"

# 3a. Generated config matches the public source (never copy live generated JSON)
python3 scripts/model-profile.py config/model-profile.jsonc /tmp/occams-code-generated.json
cmp -s config/oh-my-opencode-slim.json /tmp/occams-code-generated.json

# 4. balanced preset is OOB-usable with OpenRouter-only key
jq -r '.presets.balanced | to_entries[] | "\(.key): \(.value.model)"' config/oh-my-opencode-slim.json
# All values should start with 'openrouter/'

# 5. Z.AI MCPs contain no hardcoded keys
jq '.. | strings | select(test("[a-f0-9]{32}\\.[A-Za-z0-9]{16,22}"))' config/opencode.json
# Should print nothing

# 6. install.sh syntax + help output
bash -n scripts/install.sh && bash scripts/install.sh --help | head -5
```

## Step-by-Step: Live → Repo Sync

### occams-agentic sync (universal layer)

Sync `~/.agents/` files to the occams-agentic repo:
```bash
diff ~/.agents/scripts/ /path/to/occams-agentic/scripts/
diff ~/.agents/skills/ /path/to/occams-agentic/skills/
diff ~/.agents/AGENTS.md /path/to/occams-agentic/AGENTS.md
```

### occams-code sync (OpenCode layer)

#### 1. Detect changes
```bash
diff ~/.config/opencode/bin/oc /path/to/occams-code/bin/oc
diff ~/.config/opencode/commands/ /path/to/occams-code/commands/
diff ~/.config/opencode/AGENTS.md /path/to/occams-code/AGENTS.md
diff ~/.config/opencode/oh-my-opencode-slim.json /path/to/occams-code/config/oh-my-opencode-slim.json
diff ~/.config/opencode/opencode.json /path/to/occams-code/config/opencode.json
# OpenCode-specific scripts only
diff ~/.config/opencode/scripts/model-profile.py /path/to/occams-code/scripts/model-profile.py
diff ~/.config/opencode/scripts/doctor-model-check.py /path/to/occams-code/scripts/doctor-model-check.py
diff ~/.config/opencode/scripts/project-init.py /path/to/occams-code/scripts/project-init.py
diff ~/.config/opencode/scripts/detect-project-state.py /path/to/occams-code/scripts/detect-project-state.py
diff ~/.config/opencode/scripts/cleanup-logs.sh /path/to/occams-code/scripts/cleanup-logs.sh
# OpenCode-specific skills only
diff ~/.config/opencode/skills/codemap/SKILL.md /path/to/occams-code/skills/codemap/SKILL.md
diff ~/.config/opencode/skills/clonedeps/SKILL.md /path/to/occams-code/skills/clonedeps/SKILL.md
diff ~/.config/opencode/skills/simplify/SKILL.md /path/to/occams-code/skills/simplify/SKILL.md
```

### 2. Review each diff
For each changed file, ask: **"Is this a personal customization or a general improvement?"**
- General improvement → copy to repo (scrub if needed)
- Personal customization → skip, it's an intentional difference

### 3. Copy and scrub
For files in the "SYNC with SCRUBBING" category:
1. Copy the file
2. Apply the scrubbing checklist
3. Verify no personal data leaked

For files in the "SYNC" category:
1. Copy directly — no scrubbing needed

For `opencode.json`:
1. Copy from live to `config/opencode.json` as-is
2. Check for personal MCP paths — strip or generalize if present

### 4. Verify
```bash
# No personal data in repo
grep -rn "your_username\|/home/your_username\|specific_project" /path/to/occams-code/

# Repo files are valid
python3 -c "import json; json.load(open('config/oh-my-opencode-slim.json'))"

# Line count reasonable
wc -l AGENTS.md  # Should be ~100 lines
wc -l bin/oc     # Should be ~387 lines
```

### 5. Commit and push
```bash
cd /path/to/occams-code
git add -A
git diff --cached --stat
# Review the staged changes
git commit -m "Sync: <description of what changed>"
git push
```

## Step-by-Step: Repo → Live Sync

### 1. Detect changes
Same diff commands as above, reversed.

### 2. Copy files
For "SYNC" files: copy directly.
For "SYNC with SCRUBBING" files: copy, then **restore personal context**:
- Re-add your preset as active
- Re-add subscription latency notes
- Re-add personal auth paths
- Re-order providers with your primary first
- Re-add your live-only preset to oh-my-opencode-slim.json

### 3. Verify
```bash
# Live setup still works
~/.config/opencode/bin/oc --help

# Personal bits intact
grep "your_preset.*active\|subscription" ~/.config/opencode/AGENTS.md
```

### 4. Commit to live repo (if tracked)
```bash
cd ~/.config/opencode
git add -A
git commit -m "Sync from occams-code repo: <description>"
```

## Safety Rules

1. **Never copy `auth.json`, `budget.json`, or `mcp-oauth.json`** — secrets
2. **Never copy wiki content** — personal knowledge base
3. **Always verify after sync** — diff both ways to confirm intentional state
4. **When in doubt, ask the user** — don't guess if something is personal or general
5. **Test the live setup after repo→live sync** — run `oc --help` to verify
6. **Check `opencode.json` for personal MCP paths** before copying to repo
