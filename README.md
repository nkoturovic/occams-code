# occams-code

Unified OpenCode v2 (`oc`) and Octet (`oct`) integration layer for [occams-agentic](https://github.com/nkoturovic/occams-agentic). Provides a single shared zero-dependency Python stdlib kernel (`lib/{core,tui}.py`), native Charmer-grade `curses` Launch Card TUIs, interactive lineup and custom-model editors, starter configs for both harnesses, and the bundled `occams-lineup` Octet API `0.4` extension.

Shared slash commands/prompts (`/wiki`, `/remember`, `/wiki-lint`, `/notes`) and `~/.octet/AGENTS.md` are managed by [occams-agentic](https://github.com/nkoturovic/occams-agentic) (`bootstrap.sh --update`).

## Prerequisites

- Python `3.10+` (standard library only)
- [occams-agentic](https://github.com/nkoturovic/occams-agentic) installed (`~/.agents/AGENTS.md`)
- One or both harnesses:
  - [OpenCode](https://opencode.ai) `>= 2.6.0` (for `oc`)
  - [Octet](https://octet.skaft.org/) `>= 0.10.0` (for `oct`; install `octet-subagents` for Team mode, optional `octet-mcp` / `octet-voice`)
- At least one configured provider via `opencode auth login`, `octet --login codex`, env vars (`~/.config/secrets/env`), or custom local endpoints

## Quickstart

```bash
git clone https://github.com/nkoturovic/occams-code.git && cd occams-code
./install.sh --dry-run                             # preview planned links and starter copies
./install.sh                                       # auto-detect installed harnesses on PATH
./install.sh oc                                    # or target OpenCode only (--oc also accepted)
./install.sh oct                                   # or target Octet only (--oct also accepted)
```

`install.sh` is symlink-only: it symlinks `~/.local/bin/oc -> <repo>/bin/oc`, `~/.local/bin/oct -> <repo>/bin/oct`, and `~/.config/opencode/AGENTS.md -> <repo>/config/opencode/AGENTS.md`. Starter configs (`~/.config/opencode/{opencode,oh-my-opencode-slim}.jsonc`, `~/.config/occams-octet/presets.jsonc`, `~/.octet/config.toml`) are copied only when missing (never clobbering existing user configs; `~/.octet/config.toml` stays a regular file).

After installing:

```bash
# OpenCode
opencode plugin add oh-my-opencode-slim@3.0.9      # warm OpenCode v2 plugin cache
oc doctor && oc presets

# Octet
octet extension install octet-subagents            # enable Team mode subagent delegation
oct doctor && oct presets
```

Upgrading OpenCode from `occams-code v1`? Run `./install.sh oc --migrate-v1` to archive legacy `.json` / lockfiles so OpenCode v2 does not merge stale v1 config underneath `.jsonc`.

## Shared Capabilities (`lib/{core,tui}.py`)

Both `oc` and `oct` share a single stdlib kernel:
- **Launch Card TUI**: interactive TTY launch opens the `curses` Launch Card showing resolved fallback models, cross-family review status, auth/billing badges (`sub`, `plan`, `local`, `api`, `api$`), live loopback Strata `/v1/status` hints (loaded model, idle/busy slots, mismatch warnings), and workspace context. Non-TTY runs, `TERM=dumb`, `OC_NO_TUI=1` / `OCT_NO_TUI=1`, `--go` / `-q`, and invocations with arguments bypass the TUI without importing `curses`.
- **Interactive editors**: `e` edits role lineups/variants/reasoning/fallbacks with comment-preserving JSONC splicing (`Ctrl-S` save, `n` clone, `r` rename, `x` delete, `Ctrl-G` `$EDITOR`); `M` manages custom providers/models (`opencode.jsonc` or `~/.octet/credentials/custom.json`, never storing literal API keys); `a` hands off to native auth login; `s` browses recent sessions; `c` runs inline Doctor checks; `?` opens keybind help.
- **Safe secrets & aliases**: reads `~/.config/secrets/env` as strict `KEY=VAL` pairs without shell evaluation and derives canonical cross-harness env aliases (`GOOGLE_API_KEY` ↔ `GEMINI_API_KEY` → `GOOGLE_GENERATIVE_AI_API_KEY`, `ALIBABA_CODING_PLAN_API_KEY` ↔ `QWEN_CODING_PLAN_API_KEY`, `ALIBABA_TOKEN_PLAN_API_KEY` ↔ `QWEN_TOKEN_PLAN_API_KEY`, `KIMI_PLATFORM_API_KEY` ↔ `MOONSHOT_API_KEY`, `Z_AI_API_KEY` ↔ `ZAI_API_KEY` → `ZHIPU_API_KEY`, `HUGGINGFACE_API_KEY` ↔ `HF_TOKEN`, `META_API_KEY` ↔ `META_MODEL_API_KEY`) without overwriting explicit variables.

## `oc` — OpenCode v2 Launcher

`oc` always launches OpenCode in `--standalone` mode (never mutating configs on launch and never poisoning a background `opencode service` daemon) and honors nearest project `.opencode/oh-my-opencode-slim.json[c]` overrides.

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

## `oct` — Octet Launcher & `occams-lineup` Extension

`oct` launches Octet via `os.execvpe` without mutating `~/.octet/config.toml`, honors nearest project `.octet/occams-presets.jsonc` overrides (skipping `$HOME/.octet`), resolves fallback chains once at launch by credential readiness (preferring cross-family reviewers), and passes `--extension-dir <repo>/extensions`, `--model`, `--reasoning`, and `--occams-lineup-json` in Team mode (or `--no-extensions` in Solo mode).

| Command | Action |
|---|---|
| `oct` | Open Launch Card TUI on interactive TTY (direct launch if non-TTY) |
| `oct --go` / `oct -q` | Skip TUI and launch the default preset immediately |
| `oct -p <preset>` | Launch Team mode with the named preset (pass `-- --print` for Octet print mode) |
| `oct --solo` | Launch pure native Octet with `--no-extensions` |
| `oct --trust` / `--safe` | Pass `--workspace-trusted` or `--safe-mode` |
| `oct --mcp` / `--browser` / `--voice` | Include `octet-mcp` and/or `octet-voice` in `OCTET_EXTENSIONS` |
| `oct -c` / `oct -r [id]` | Continue latest workspace session or resume session picker / ID |
| `oct presets` | Print presets, resolved fallback models with billing tags, and cross-family review status |
| `oct use <preset>` | Atomically switch default `"preset"` in `presets.jsonc` (preserves comments) |
| `oct doctor` | Check Octet, regular-file `AGENTS.md` sync drift, `config.toml`, `custom.json`, extensions, and `octet --offline doctor` |
| `oct init [args]` | Run `~/.agents/scripts/project-init.py` |

## Starter Presets

Starter configs live in [config/opencode/oh-my-opencode-slim.jsonc](config/opencode/oh-my-opencode-slim.jsonc) and [config/octet/presets.jsonc](config/octet/presets.jsonc). Run `oc presets` or `oct presets` to inspect the resolved models, billing badges, and cross-family review status for your active credentials.

### OpenCode (`oc`)

| Preset | Auth Needed | Orchestrator | Oracle | Fixer | Designer | Explorer |
|---|---|---|---|---|---|---|
| `frontier` *(default)* | OpenAI OAuth (`sub`) + DeepSeek / Z.AI | `gpt-6.3-astra` *(+5)* | `glm-5.4` *(+3)* | `gpt-6.3-astra` *(+2)* | `gpt-6.1-terra` *(+3)* | `deepseek-flash` *(+2)* |
| `plans` | Alibaba + Z.AI + Kimi (`plan`) + DeepSeek / Meta | `qwen4-max` *(+1)* | `glm-5.4` *(+3)* | `deepseek-v4.1-flash` *(+1)* | `qwen3.8-flash` *(+3)* | `glm-5.3-flash` *(+3)* |
| `deepseek` | DeepSeek API key (`api`) | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` | `deepseek-flash` |
| `openrouter` | OpenRouter API key (`api$`) | `~claude-sonnet-latest` | `~gpt-sol-latest` | `~deepseek-flash-latest` | `~gemini-flash-latest` | `~deepseek-flash-latest` *(+1)* |
| `api-max` | Anthropic + OpenAI + OpenRouter + DeepSeek (`api$`) | `claude-opus-5-5` *(+2)* | `gpt-6.3-astra` *(+2)* | `claude-sonnet-5-5` *(+2)* | `~gemini-neon-latest` *(+1)* | `deepseek-flash` *(+2)* |

### Octet (`oct`)

| Preset | Billing Tier | Primary Focus | Cross-Family Review |
|---|---|---|---|
| `frontier` *(default)* | `sub` → `plan` → `api` | Subscription-first flagship (Codex OAuth → coding plans → DeepSeek) | Yes (dynamic cross-family) |
| `plans` | `plan` → `api` | Flat-rate coding/token plans (Qwen Token Plan, Kimi Coding) + DeepSeek | Yes |
| `deepseek` | `api` | Single-key Pareto DeepSeek lineup across all roles | Same-family (flagged `!`) |
| `openrouter` *(opt-in)* | `api$` | Single-key OpenRouter multi-family lineup | Yes |
| `api-max` *(opt-in)* | `api$` | Opt-in pay-per-token flagship APIs (Anthropic, OpenAI, OpenRouter) | Yes |

## Custom / Local Providers

- **OpenCode (`oc`)**: press `M` inside `oc` or edit `~/.config/opencode/opencode.jsonc` (`{env:VAR}`, `{file:...}`, or `none` only).
- **Octet (`oct`)**: press `M` inside `oct` or edit `~/.octet/credentials/custom.json` (mode `0600`, single link, `none` or `bearer_env` only; see [config/octet/custom.json.example](config/octet/custom.json.example)) and reference models as `custom/<provider-id>/<model>[:reasoning]`.
- Note: `models` in `~/.octet/config.toml` is a comma-separated string (not a TOML array).

## Rollback

If migrating OpenCode from v1, restore archived files from `~/.config/opencode/.v1-backup-*` (or your local git tag/bundle) and reinstall your previous OpenCode binary.
