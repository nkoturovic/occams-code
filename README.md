# occams-code

Minimal OpenCode v2 integration layer for [occams-agentic](https://github.com/nkoturovic/occams-agentic). Provides native v2 JSONC configs, curated `oh-my-opencode-slim@3.0.9` presets, wiki & study-notes slash commands (`/remember`, `/wiki`, `/wiki-lint`, `/notes`), and a zero-dependency `oc` (`v2.2.0`) launcher with a native Charmer-grade `curses` Launch Card TUI and interactive lineup & custom-model editors.

## Prerequisites

- [OpenCode](https://opencode.ai) `>= 2.6.0`
- Python `3.10+`
- [occams-agentic](https://github.com/nkoturovic/occams-agentic) installed (`~/.agents/AGENTS.md`)
- At least one configured provider via `opencode auth login` (OpenAI OAuth + DeepSeek unlocks `frontier` out of the box)

## Quickstart

```bash
git clone https://github.com/nkoturovic/occams-code.git && cd occams-code
./install.sh --dry-run                             # preview changes
./install.sh                                       # symlink repo + copy starter JSONC
opencode plugin add oh-my-opencode-slim@3.0.9      # warm OpenCode v2 plugin cache
oc doctor && oc presets
```

Upgrading from `occams-code v1`? Run `./install.sh --migrate-v1` to archive legacy `.json` / lockfiles so OpenCode v2 does not merge stale v1 config underneath `.jsonc`. Use `./install.sh --copy` for a self-contained copy (`bin/oc`, `lib/{core,tui}.py`, `AGENTS.md`, and `commands/`).

## `oc` CLI & Launch Card TUI

Running bare `oc` on an interactive TTY opens a lightweight, zero-dependency `curses` **Launch Card** showing the active preset lineup (honoring nearest project `.opencode/oh-my-opencode-slim.json[c]` overrides), ordered fallback resolution to the first ready provider, cross-family review check, provider auth/billing badges (`sub`, `plan`, `local`, `api`, `api$`), live loopback Strata `/v1/status` hints (idle/busy & model-mismatch warnings), Council summary, and working folder. Non-TTY runs, `TERM=dumb`, `OC_NO_TUI=1`, `oc --go` / `oc -q`, and any command with arguments bypass the Launch Card immediately (without importing `curses`).

`oc` always launches OpenCode in `--standalone` mode (never mutating configs on launch and never poisoning a background `opencode service` daemon), optionally loads `~/.config/secrets/env` as strict `KEY=VAL` pairs without shell evaluation, and derives canonical bidirectional cross-harness provider env aliases (`GOOGLE_API_KEY` ↔ `GEMINI_API_KEY` → `GOOGLE_GENERATIVE_AI_API_KEY`, `ALIBABA_CODING_PLAN_API_KEY` ↔ `QWEN_CODING_PLAN_API_KEY`, `ALIBABA_TOKEN_PLAN_API_KEY` ↔ `QWEN_TOKEN_PLAN_API_KEY`, `KIMI_PLATFORM_API_KEY` ↔ `MOONSHOT_API_KEY`, `Z_AI_API_KEY` ↔ `ZAI_API_KEY` → `ZHIPU_API_KEY`, `HUGGINGFACE_API_KEY` ↔ `HF_TOKEN`, `META_API_KEY` ↔ `META_MODEL_API_KEY`) without overwriting explicit variables.

| Command | Action |
|---|---|
| `oc` | Open the Launch Card TUI on interactive TTY (direct `--standalone` launch if non-TTY) |
| `oc --go` / `oc -q` | Skip Launch Card and launch the default preset immediately in `--standalone` mode |
| `oc -p <preset>` | Launch immediately with session override `OH_MY_OPENCODE_SLIM_PRESET=<preset>` |
| `oc --solo` | Launch immediately with `oh-my-opencode-slim` disabled (`OH_MY_OPENCODE_SLIM_DISABLE=1`) |
| `oc presets` | Print configured presets, resolved per-role models, and cross-family review status |
| `oc use <preset>` | Atomically switch default `"preset"` in `oh-my-opencode-slim.jsonc` (preserves comments) |
| `oc doctor` | Verify OpenCode v2, JSONC validity, file modes, service status, and loaded agents |
| `oc init [args]` | Run `~/.agents/scripts/project-init.py` |

### Launch Card Keybinds

| Key | Action |
|---|---|
| `Enter` | Exit TUI cleanly and launch `opencode --standalone` with the selected preset (or Solo) |
| `Tab` / `→` / `l` | Cycle to next preset live (no disk write) |
| `Shift-Tab` / `←` / `h` | Cycle to previous preset live (no disk write) |
| `e` | Edit preset lineup: pick models (`opencode models --standalone`), variants (`←`/`→`), fallback chains (`f`), clone (`n`), rename (`r`), delete (`x`), `$EDITOR` (`Ctrl-G`), comment-preserving save (`Ctrl-S`) |
| `M` | Manage custom providers & models in `opencode.jsonc` (`a` add, `e` edit, `x` delete — merge-preserving, `{env:VAR}` / `{file:...}` / `none` only, never literal keys) |
| `a` | Run native `opencode auth login --standalone` with clean terminal handoff and immediate badge refresh |
| `d` | Save the selected preset as the global default in `oh-my-opencode-slim.jsonc` |
| `m` | Toggle Team (`oh-my-opencode-slim`) ↔ Solo (native OpenCode, Slim off) |
| `s` | Open recent root sessions (`opencode.db`, read-only) with live `/` filter; `Enter` resumes with `-s <id>` |
| `c` | Open Doctor checks (`✓` / `!` / `✗`); `r` rechecks, `Esc` returns |
| `?` | Open keybind help overlay |
| `q` / `Esc` | Quit without launching OpenCode |

## Presets & Defaults

`opencode.jsonc` sets `"default_agent": "orchestrator"` (OpenCode falls back cleanly to `build` when running `oc --solo`). `oh-my-opencode-slim@3.0.9` enables `"freshForIndependentWork": true` for native OpenCode v2 async subagents, auto-hides built-in `explore`/`general`, and auto-registers `context7` and `gh_grep` MCPs for `explorer`.

| Preset | Auth Needed | Orchestrator | Oracle | Fixer | Designer | Explorer |
|---|---|---|---|---|---|---|
| `frontier` *(default)* | OpenAI OAuth (`sub`) + DeepSeek / Z.AI | `gpt-6.3-astra` *(+5)* | `glm-5.4` *(+3)* | `gpt-6.3-astra` *(+2)* | `gpt-6.1-terra` *(+3)* | `deepseek-flash` *(+2)* |
| `plans` | Alibaba + Z.AI + Kimi (`plan`) + DeepSeek / Meta | `qwen4-max` *(+1)* | `glm-5.4` *(+3)* | `deepseek-v4.1-flash` *(+1)* | `qwen3.8-flash` *(+3)* | `glm-5.3-flash` *(+3)* |
| `deepseek` | DeepSeek API key (`api`) | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` |
| `openrouter` | OpenRouter API key (`api$`) | `~claude-sonnet-latest` | `~gpt-sol-latest` | `~deepseek-flash-latest` | `~gemini-flash-latest` | `~deepseek-flash-latest` *(+1)* |
| `api-max` | Anthropic + OpenAI + OpenRouter + DeepSeek (`api$`) | `claude-opus-5-5` *(+2)* | `gpt-6.3-astra` *(+2)* | `claude-sonnet-5-5` *(+2)* | `~gemini-neon-latest` *(+1)* | `deepseek-flash` *(+2)* |

Switch presets per session inside OpenCode with `/preset <name>`.

## Slash Commands

Installed into `~/.config/opencode/commands/`:

- `/remember` — capture session knowledge into persistent wiki
- `/wiki` — query and maintain `~/.agents/wiki` or project `.agents/wiki`
- `/wiki-lint` — audit wiki links, stale pages, and structure
- `/notes` — run the structured `take-notes` audio/video study-notes pipeline

## Custom / Local Provider Example

Add custom OpenAI-compatible servers interactively via `M` inside `oc` or directly in `~/.config/opencode/opencode.jsonc`:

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
