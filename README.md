# occams-code

Minimal OpenCode v2 integration layer for [occams-agentic](https://github.com/nkoturovic/occams-agentic). Provides native v2 JSONC configs, curated `oh-my-opencode-slim@3.0.9` presets, wiki bridge slash commands, and a zero-dependency `oc` CLI helper.

## Prerequisites

- [OpenCode](https://opencode.ai) `>= 2.6.0`
- Python `3.10+`
- [occams-agentic](https://github.com/nkoturovic/occams-agentic) installed (`~/.agents/AGENTS.md`)
- At least one configured provider key via `opencode auth login` (OpenRouter unlocks `balanced` out of the box)

## Quickstart

```bash
git clone https://github.com/nkoturovic/occams-code.git && cd occams-code
./install.sh --dry-run                             # preview changes
./install.sh                                       # symlink repo + copy starter JSONC
opencode plugin add oh-my-opencode-slim@3.0.9      # warm OpenCode v2 plugin cache
oc doctor && oc presets
```

Upgrading from `occams-code v1`? Run `./install.sh --migrate-v1` to archive legacy `.json` / lockfiles so OpenCode v2 does not merge stale v1 config underneath `.jsonc`.

## `oc` CLI

`oc` launches OpenCode in `--standalone` mode (never mutating configs on launch and never poisoning a background `opencode service` daemon), optionally loads `~/.config/secrets/env` as strict `KEY=VAL` pairs without shell evaluation, and derives standard cross-harness provider env aliases (`META_MODEL_API_KEY`, `ZAI_API_KEY`, `ZHIPU_API_KEY`, `MOONSHOT_API_KEY`, `HF_TOKEN`, `ALIBABA_TOKEN_PLAN_API_KEY` ↔ `QWEN_TOKEN_PLAN_API_KEY`, etc.) without overwriting explicit variables.

| Command | Action |
|---|---|
| `oc` | Launch OpenCode in `--standalone` mode |
| `oc -p <preset>` | Launch with session override `OH_MY_OPENCODE_SLIM_PRESET=<preset>` |
| `oc --solo` | Launch with `oh-my-opencode-slim` disabled (`OH_MY_OPENCODE_SLIM_DISABLE=1`) |
| `oc presets` | Print configured presets and per-role models |
| `oc use <preset>` | Atomically switch default `"preset"` in `oh-my-opencode-slim.jsonc` (preserves comments) |
| `oc doctor` | Verify OpenCode v2, JSONC validity, file modes, and loaded agents |
| `oc init [args]` | Run `~/.agents/scripts/project-init.py` |

## Presets

`oh-my-opencode-slim@3.0.9` uses native OpenCode v2 async subagents, auto-hides built-in `explore`/`general`, and auto-registers `context7` and `gh_grep` MCPs for `explorer`.

| Preset | Auth Needed | Orchestrator | Oracle | Fixer | Designer | Explorer |
|---|---|---|---|---|---|---|
| `balanced` *(default)* | OpenRouter | `claude-sonnet-5.5` | `claude-opus-5.5` | `gpt-6.2-sol` | `gemini-4-hydrogen` | `deepseek-v4.1-flash` |
| `openai` | OpenAI | `gpt-6.2-sol` | `gpt-6.3-astra` | `gpt-6.2-sol` | `gpt-6.1-terra` | `gpt-6-luna` |
| `budget` | DeepSeek | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` |

Switch presets per session inside OpenCode with `/preset <name>`.

## Custom / Local Provider Example

Add a custom OpenAI-compatible server directly to `~/.config/opencode/opencode.jsonc` so both `oc` and bare `opencode` see it:

```jsonc
"providers": {
  "local-llm": {
    "name": "Local OpenAI-Compatible Server",
    "package": "aisdk:@ai-sdk/openai-compatible",
    "settings": { "baseURL": "http://127.0.0.1:8080/v1", "apiKey": "{file:~/.config/secrets/local-api-key}" },
    "models": {
      "my-model": {
        "modelID": "my-model",
        "limit": { "context": 131072, "output": 32768 },
        "capabilities": { "tools": true, "reasoning": { "supported": true }, "input": ["text"], "output": ["text"] }
      }
    }
  }
}
```

## Rollback

If migrating from v1, restore archived files from `~/.config/opencode/.v1-backup-*` (or your local git tag/bundle) and reinstall your previous OpenCode binary.
