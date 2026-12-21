# occams-code — Repository Guide

Launchers, Launch Card TUIs, starter configs, and team routing for OpenCode v2 (`oc`) and Octet (`oct`), layered on [occams-agentic](https://github.com/nkoturovic/occams-agentic). This file guides work on the repository; a running harness loads `config/opencode/AGENTS.md` (OpenCode) or the contract rendered by `extensions/occams-lineup` (Octet). `README.md` owns commands, presets, and install steps.

## Map

- `lib/core.py`, `lib/tui.py` — the one stdlib kernel both launchers share. `core`: env-secrets loader and aliases, JSONC splicing, `O_NOFOLLOW` atomic writes, preset files, model families and the cross-family check, endpoint validation, the local Strata `/v1/status` probe. `tui`: `curses` widgets.
- `bin/oc`, `bin/oct` — launchers, Launch Cards with billing tags, lineup and model editors, auth handoff, `doctor`.
- `config/opencode/`, `config/octet/` — starter configs, copied only where the user has none.
- `extensions/occams-lineup/` — Octet API `0.4` stdio JSON-RPC extension: injects the resolved lineup and review contract, serves `/lineup`.
- `install.sh` — symlinks `~/.local/bin/{oc,oct}` and `~/.config/opencode/AGENTS.md`.
- `tests/test-oc.sh`, `tests/test-oct.sh` — hermetic suites.

## Invariants

- **Tests:** run `bash tests/test-oc.sh && bash tests/test-oct.sh` after every change.
- **Stdlib only, no bytecode:** Python 3.10+, no third-party imports. Keep `sys.dont_write_bytecode = True` at the top of `bin/oc`, `bin/oct`, and the extension; invoke Python as `python3 -B`; no `__pycache__` or `*.pyc` in the tree.
- **Module boundaries:** `core.py` never imports `curses` or `tui`; `tui.py` never imports `core`. Code enters `lib/` only when both launchers call it.
- **Style:** PEP 8, no `;` statement separators.
- **Launch changes nothing:** `oc` always starts OpenCode with `--standalone`, and neither launcher rewrites user config at launch (`oct` never touches `~/.octet/config.toml`). Config changes go only through the editors and `use`, as comment-preserving atomic writes.
- **Octet files stay regular files:** `~/.octet/{AGENTS.md,config.toml,credentials/custom.json}` are never symlinks; `custom.json` is mode `0600` with one link, `auth.kind` `none` or `bearer_env`, never a literal key.
- **Extension sandbox:** `occams-lineup` keeps `filesystem = "none"`, `process = false`, `network = false`.
- **Names that span files:** roles (`orchestrator`, `oracle`, `fixer`, `designer`, `explorer`, `council` for `oc`; `lead`, `explorer`, `analyst`, `implementer`, `reviewer` for `oct`) and the four billing tags (`sub`, `plan`, `local`, `api`) appear in configs, launchers, the extension, tests, and `README.md`: change them everywhere at once. Starter lineups carry no Kimi models.
- **Ownership:** shared prompts and `~/.octet/AGENTS.md` belong to occams-agentic (`bootstrap.sh --update`); this repository never installs them.
