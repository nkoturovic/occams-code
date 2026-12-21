# Occams Code Repository Guide (`occams-code`)

> **Scope note:** This file is the **repository development guide** when working inside `occams-code`. Runtime harness instructions live in `config/opencode/AGENTS.md` (symlinked to `~/.config/opencode/AGENTS.md`) and `~/.octet/AGENTS.md` (managed as a regular file by `occams-agentic`'s `bootstrap.sh --update`).

Unified launcher, Launch Card TUI, starter configs, and team-routing layer for **OpenCode v2 (`oc`)** and **Octet (`oct`)**, paired with [occams-agentic](https://github.com/nkoturovic/occams-agentic).

## Repository Layout

- **`lib/{core,tui}.py`**: Single zero-dependency Python 3.10+ stdlib kernel shared by `oc` and `oct` (JSONC AST splicing, `O_NOFOLLOW` atomic writes, safe env secrets loader, model-family taxonomy, local Strata `/v1/status` probing, and `curses` widgets). Keep `lib/core.py` free of `curses`/`tui` imports and `lib/tui.py` free of `core` imports.
- **`bin/oc`**: OpenCode v2 (`--standalone`) launcher, Launch Card TUI, interactive lineup editor (`e`), custom models editor (`M`), auth handoff (`a`), and `oc doctor`.
- **`bin/oct`**: Octet (`>= 0.10.0`) launcher, Launch Card TUI, interactive lineup editor (`e`), `custom.json` editor (`M`), native OAuth handoff (`a`), and `oct doctor`. Never mutates `~/.octet/config.toml` at launch.
- **`config/opencode/`**: Starter `opencode.jsonc`, `oh-my-opencode-slim.jsonc`, and runtime `AGENTS.md`.
- **`config/octet/`**: Starter `config.toml`, `presets.jsonc`, and `custom.json.example`.
- **`extensions/occams-lineup/`**: Minimal Octet API `0.4` stdio JSON-RPC 2.0 extension (`filesystem = "none"`, `process = false`, `network = false`) injecting the sanitized team routing contract (`context/collect`) and `/lineup`.
- **`install.sh`**: Symlink-only installer (`~/.local/bin/{oc,oct}` and `~/.config/opencode/AGENTS.md`), copying starter configs only when missing. Targets: `oc`, `oct` (auto-detected from `PATH` when omitted). Shared slash commands/prompts and `~/.octet/AGENTS.md` live in `occams-agentic`.
- **`tests/{test-oc.sh,test-oct.sh}`**: End-to-end and unit test suites for both harnesses.

## Harness Role Maps

- **OpenCode (`oc`, `oh-my-opencode-slim`)**: `orchestrator` (lead), `oracle` (deep reasoning / independent review), `explorer` (read-only discovery), `fixer` (implementation), `designer` (UI/UX), `council` (multi-model read-only escalation).
- **Octet (`oct`, `octet-subagents` + `occams-lineup`)**: `lead` (parent session, full host scope), `explorer` (`explore`, read-only), `analyst` (`research`, read-only), `implementer` (`test-analysis`, scoped writes), `reviewer` (`review`, fresh-context adversarial review).

## Development & Guardrails

- **Tests:** Run `bash tests/test-oc.sh && bash tests/test-oct.sh` after every change.
- **Zero external deps & zero bytecode:** Python 3.10+ stdlib only; keep `sys.dont_write_bytecode = True` at the top of `bin/oc`, `bin/oct`, and `extensions/occams-lineup/occams-lineup`, and always invoke Python with `python3 -B`. Zero `__pycache__` or `*.pyc` files in the repo.
- **Code style:** Clean PEP-8 Python with zero `;` statement separators and strict module boundaries (`core.py` ↔ `tui.py` decoupled).
- **Octet regular-file invariants:** `~/.octet/{AGENTS.md,config.toml,credentials/custom.json}` must remain regular files (never symlinks); `custom.json` must stay mode `0600` (`nlink == 1`, `auth.kind` in `none` / `bearer_env` only, never literal keys).
