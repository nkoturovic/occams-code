#!/usr/bin/env bash
#
# occams-code installer
# Interactive or unattended installation of OpenCode scripts, config, and dependencies.
#
set -euo pipefail

BOLD='\033[1m'
DIM='\033[2m'
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
RESET='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OPENCODE_DIR="${OCCAM_OPENCODE_DIR:-$HOME/.config/opencode}"
AGENTS_DIR="$HOME/.agents"

SECRETS_DIR="$HOME/.config/secrets"
SECRETS_FILE="$SECRETS_DIR/env"

# ── Defaults ─────────────────────────────────────────────────────────
UNATTENDED=0
DRY_RUN=0

# These will be filled from CLI, env vars, or interactive prompts
PROVIDERS=""
PRESET=""
INSTALL_DEFUDDLE=1
INSTALL_AGENT_BROWSER=1
INSTALL_OBSIDIAN=1
SETUP_CRON=1
SETUP_PATH=1
ENABLE_ZAI_MCPS=0
ZAI_KEY=""
SETUP_SECRETS=1
OMO_SLIM_PACKAGE="oh-my-opencode-slim@2.2.11"
OPENCODE_PLUGIN_PACKAGE="@opencode-ai/plugin@1.18.16"
OPENCODE_SDK_PACKAGE="@opencode-ai/sdk@1.18.16"
EXPECTED_NESTED_OPENCODE_VERSION="1.18.13"
EXPECTED_OPENCODE_VERSION="1.18.16"
ZAI_MCP_PACKAGE="@z_ai/mcp-server@0.1.4"

# Trap-safe cleanup for temporary generated preflight/install artifacts.
_TMP_FILES=()
_cleanup_tmp_files() {
  ((${#_TMP_FILES[@]})) && rm -rf "${_TMP_FILES[@]}"
  return 0
}
trap _cleanup_tmp_files EXIT
_mktemp() {
  # Sets $_TMP_FILE; registers the path for EXIT-trap cleanup.
  _TMP_FILE="$(mktemp "$@")"
  _TMP_FILES+=("$_TMP_FILE")
}

# Preserve-only configs are never modified when already present.
OPENCODE_CONFIG_PREEXISTED=0
SLIM_CONFIG_PREEXISTED=0
PROFILE_CONFIG_PREEXISTED=0
[[ -f "$OPENCODE_DIR/opencode.json" ]] && OPENCODE_CONFIG_PREEXISTED=1
[[ -f "$OPENCODE_DIR/oh-my-opencode-slim.json" ]] && SLIM_CONFIG_PREEXISTED=1
[[ -f "$OPENCODE_DIR/model-profile.jsonc" ]] && PROFILE_CONFIG_PREEXISTED=1

# ── Helpers ──────────────────────────────────────────────────────────
_usage() {
  echo "Usage: $0 [--unattended] [--dry-run] [--preset NAME] [--providers CSV] [--no-defuddle] [--no-agent-browser] [--no-obsidian] [--no-cron] [--no-path] [--enable-zai] [--zai-key KEY]"
}

_ask_yes_no() {
  local prompt="$1"
  local default="${2:-Y}"
  local answer
  if [[ "$default" == "Y" ]]; then
    read -rp "$prompt [Y/n] " answer < /dev/tty
    answer="${answer:-Y}"
  else
    read -rp "$prompt [y/N] " answer < /dev/tty
    answer="${answer:-N}"
  fi
  case "$answer" in
    [Yy]|[Yy][Ee][Ss]) return 0 ;;
    *) return 1 ;;
  esac
}

_ask_hidden() {
  local prompt="$1"
  local varname="$2"
  local value
  read -rsp "$prompt" value < /dev/tty
  echo "" >&2
  printf -v "$varname" '%s' "$value"
}

_ensure_profile_sources_env() {
  # Ensure ~/.profile sources the shared env file (idempotent).
  if [[ -f "$HOME/.profile" ]]; then
    if ! grep -qF '.config/secrets/env' "$HOME/.profile"; then
      printf '\n[ -f "$HOME/.config/secrets/env" ] && . "$HOME/.config/secrets/env"\n' >> "$HOME/.profile"
      echo -e "  ${GREEN}✓${RESET} Added source line to ~/.profile"
    else
      echo -e "  ${DIM}~/.profile already sources secrets/env (skipped)${RESET}"
    fi
  else
    printf '[ -f "$HOME/.config/secrets/env" ] && . "$HOME/.config/secrets/env"\n' > "$HOME/.profile"
    echo -e "  ${GREEN}✓${RESET} Created ~/.profile with secrets/env source"
  fi
}

# ── CLI argument parsing ─────────────────────────────────────────────
# Explicit CLI markers: in unattended mode an OCCAM_* env var supplies the
# default for a boolean ONLY when its CLI flag was not passed — an explicit
# flag always wins over the environment.
_CLI_DEFUDDLE=0; _CLI_AGENT_BROWSER=0; _CLI_OBSIDIAN=0
_CLI_CRON=0; _CLI_PATH=0; _CLI_ZAI=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h)         _usage; exit 0 ;;
    --unattended)      UNATTENDED=1; shift ;;
    --dry-run)         DRY_RUN=1; shift ;;
    --preset)          PRESET="$2"; shift 2 ;;
    --providers)       PROVIDERS="$2"; shift 2 ;;
    --no-defuddle)     INSTALL_DEFUDDLE=0; _CLI_DEFUDDLE=1; shift ;;
    --no-agent-browser) INSTALL_AGENT_BROWSER=0; _CLI_AGENT_BROWSER=1; shift ;;
    --no-obsidian)     INSTALL_OBSIDIAN=0; _CLI_OBSIDIAN=1; shift ;;
    --no-cron)         SETUP_CRON=0; _CLI_CRON=1; shift ;;
    --no-path)         SETUP_PATH=0; _CLI_PATH=1; shift ;;
    --enable-zai)      ENABLE_ZAI_MCPS=1; _CLI_ZAI=1; shift ;;
    --zai-key)         ZAI_KEY="$2"; shift 2 ;;
    *)
      echo -e "${RED}Unknown option: $1${RESET}" >&2
      _usage >&2
      exit 1
      ;;
  esac
done

# ── Unattended: env vars (CLI flags override env vars) ───────────────
if [[ "$UNATTENDED" -eq 1 ]]; then
  [[ -z "$PROVIDERS" ]]       && PROVIDERS="${OCCAM_PROVIDERS:-openrouter}"
  [[ -z "$PRESET" ]]          && PRESET="${OCCAM_PRESET:-balanced}"
  [[ -z "$ZAI_KEY" ]]         && ZAI_KEY="${OCCAM_ZAI_API_KEY:-}"

  # Booleans: an OCCAM_* env var is the default only when the explicit CLI
  # flag is absent; a passed flag always wins. SETUP_SECRETS policy is
  # unchanged (env applies in unattended mode; no CLI flag exists).
  [[ "$_CLI_DEFUDDLE" -eq 0 ]] && \
    INSTALL_DEFUDDLE="${OCCAM_INSTALL_DEFUDDLE:-$INSTALL_DEFUDDLE}"
  [[ "$_CLI_AGENT_BROWSER" -eq 0 ]] && \
    INSTALL_AGENT_BROWSER="${OCCAM_INSTALL_AGENT_BROWSER:-$INSTALL_AGENT_BROWSER}"
  [[ "$_CLI_OBSIDIAN" -eq 0 ]] && \
    INSTALL_OBSIDIAN="${OCCAM_INSTALL_OBSIDIAN:-$INSTALL_OBSIDIAN}"
  [[ "$_CLI_CRON" -eq 0 ]] && \
    SETUP_CRON="${OCCAM_SETUP_CRON:-$SETUP_CRON}"
  [[ "$_CLI_PATH" -eq 0 ]] && \
    SETUP_PATH="${OCCAM_SETUP_PATH:-$SETUP_PATH}"
  [[ "$_CLI_ZAI" -eq 0 ]] && \
    ENABLE_ZAI_MCPS="${OCCAM_ENABLE_ZAI_MCPS:-$ENABLE_ZAI_MCPS}"
  SETUP_SECRETS="${OCCAM_SETUP_SECRETS:-$SETUP_SECRETS}"

  if [[ "$ENABLE_ZAI_MCPS" -eq 1 && -z "$ZAI_KEY" ]]; then
    echo -e "${RED}Error: OCCAM_ZAI_API_KEY is required when OCCAM_ENABLE_ZAI_MCPS=1${RESET}" >&2
    exit 1
  fi

  # Deepseek preset needs OpenRouter for designer/observer
  if [[ "$PRESET" == "deepseek" && "$PROVIDERS" != *"openrouter"* ]]; then
    echo -e "${YELLOW}Note: deepseek preset requires OpenRouter. Adding to providers.${RESET}" >&2
    PROVIDERS="${PROVIDERS:+$PROVIDERS,}openrouter"
  fi
  if [[ "$PRESET" == "kimi" ]]; then
    if [[ "$PROVIDERS" != *"kimi"* ]]; then
      echo -e "${YELLOW}Note: kimi preset requires Kimi. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}kimi"
    fi
    if [[ "$PROVIDERS" != *"openai"* ]]; then
      echo -e "${YELLOW}Note: kimi preset uses OpenAI support roles. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}openai"
    fi
    if [[ "$PROVIDERS" != *"deepseek"* ]]; then
      echo -e "${YELLOW}Note: kimi preset uses direct DeepSeek fallbacks/council. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}deepseek"
    fi
  fi
  if [[ "$PRESET" == "qwen" ]]; then
    if [[ "$PROVIDERS" != *"qwen"* ]]; then
      echo -e "${YELLOW}Note: qwen preset requires Alibaba/Qwen. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}qwen"
    fi
    if [[ "$PROVIDERS" != *"openai"* ]]; then
      echo -e "${YELLOW}Note: qwen preset uses OpenAI support roles. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}openai"
    fi
    if [[ "$PROVIDERS" != *"deepseek"* ]]; then
      echo -e "${YELLOW}Note: qwen preset uses direct DeepSeek fallbacks/council. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}deepseek"
    fi
  fi
  if [[ "$PRESET" == "glm-alibaba" ]]; then
    if [[ "$PROVIDERS" != *"qwen"* ]]; then
      echo -e "${YELLOW}Note: glm-alibaba preset requires Alibaba/Qwen. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}qwen"
    fi
    if [[ "$PROVIDERS" != *"openai"* ]]; then
      echo -e "${YELLOW}Note: glm-alibaba preset uses OpenAI support roles. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}openai"
    fi
    if [[ "$PROVIDERS" != *"deepseek"* ]]; then
      echo -e "${YELLOW}Note: glm-alibaba preset uses direct DeepSeek fallbacks/council. Adding to providers.${RESET}" >&2
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}deepseek"
    fi
  fi
fi

# ── Keyless hosted Exa guard (pre-mutation, zero side effects) ─────────
# OpenCode 1.18.16's built-in hosted Exa websearch needs no API key, but a
# non-empty EXA_API_KEY is honored: the host appends it to the Exa MCP URL
# as ?exaApiKey=<key>, breaking the keyless hosted mode this installer
# manages. Refuse before any mutation when a key is inherited from the
# environment or actively assigned in the managed env file. The managed
# file is never sourced, the value is never printed, and nothing is
# modified or deleted — unset the variable or remove the line, then re-run.
#
# Managed env file grammar: blank lines, # comments, and plain line-based
# '[export] VAR=value' assignments only — no shell expressions. Pass 1
# handles the supported grammar and refuses an active non-empty EXA_API_KEY
# assignment. Pass 2 (conservative) refuses ANY remaining non-blank,
# non-comment line that merely contains EXA_API_KEY (compound commands,
# spaced 'EXA_API_KEY = ...', expansions, ...) with a static message only:
# no lexing, no execution, no value disclosure.
_exa_refuse=0
if [[ -n "${EXA_API_KEY:-}" ]]; then
  echo -e "${RED}Error: EXA_API_KEY is set in this shell's environment.${RESET}" >&2
  echo "  OpenCode $EXPECTED_OPENCODE_VERSION's hosted Exa websearch is keyless; a non-empty" >&2
  echo "  EXA_API_KEY is appended to the Exa MCP URL as ?exaApiKey=<key>." >&2
  echo "  Fix: unset EXA_API_KEY — then re-run this installer." >&2
  _exa_refuse=1
fi
if [[ -f "$SECRETS_FILE" ]]; then
  # Supported assignment: [export] EXA_API_KEY=<value> with an optional
  # trailing comment; <value> is empty, double-quoted, single-quoted, or a
  # bare whitespace-free token.
  _exa_assign_re="^[[:space:]]*(export[[:space:]]+)?EXA_API_KEY=(\"[^\"]*\"|'[^']*'|[^[:space:]#]*)?([[:space:]]+#.*)?\$"
  _exa_blank_re='^[[:space:]]*$'
  _exa_comment_re='^[[:space:]]*#'
  _exa_file_key=0
  _exa_bad_grammar=0
  while IFS= read -r _exa_line || [[ -n "$_exa_line" ]]; do
    # Pass 1: supported assignment grammar with a non-empty value.
    if [[ "$_exa_line" =~ $_exa_assign_re ]]; then
      _exa_value="${BASH_REMATCH[2]:-}"
      if [[ ${#_exa_value} -ge 2 ]]; then
        case "$_exa_value" in
          \"*\"|\'*\') _exa_value="${_exa_value:1:${#_exa_value}-2}" ;;
        esac
      fi
      [[ -n "$_exa_value" ]] && _exa_file_key=1
      continue
    fi
    # Pass 2: outside the supported grammar — only blank/comment lines may
    # mention EXA_API_KEY at all.
    [[ "$_exa_line" =~ $_exa_blank_re || "$_exa_line" =~ $_exa_comment_re ]] && continue
    [[ "$_exa_line" == *EXA_API_KEY* ]] && _exa_bad_grammar=1
  done < "$SECRETS_FILE"
  if [[ "$_exa_file_key" -eq 1 ]]; then
    echo -e "${RED}Error: $SECRETS_FILE actively assigns EXA_API_KEY a non-empty value.${RESET}" >&2
    echo "  Your shell sources this file, so every session exports the key and OpenCode" >&2
    echo "  $EXPECTED_OPENCODE_VERSION appends it to the Exa MCP URL as ?exaApiKey=<key>." >&2
    echo "  Fix: remove the 'export EXA_API_KEY=...' line from $SECRETS_FILE" >&2
    echo "  (the installer never prints, sources, or deletes it) — then re-run." >&2
    _exa_refuse=1
  fi
  if [[ "$_exa_bad_grammar" -eq 1 ]]; then
    echo -e "${RED}Error: $SECRETS_FILE mentions EXA_API_KEY outside the supported grammar.${RESET}" >&2
    echo "  The managed env file supports only blank lines, # comments, and plain" >&2
    echo "  'export VAR=value' assignments. Remove or comment out that line, then re-run." >&2
    _exa_refuse=1
  fi
fi
[[ "$_exa_refuse" -eq 1 ]] && exit 1
unset _exa_refuse _exa_assign_re _exa_blank_re _exa_comment_re \
      _exa_file_key _exa_bad_grammar _exa_line _exa_value

# ── Header ───────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}  Occam's Code installer${RESET}"
echo -e "  ${DIM}───────────────────${RESET}"
echo ""

# ── Dependency checks ────────────────────────────────────────────────
for cmd in python3 jq curl git; do
  if ! command -v "$cmd" &>/dev/null; then
    echo -e "${RED}Error: $cmd is required but not installed.${RESET}" >&2
    exit 1
  fi
done

# Python >= 3.10 (fatal, pre-mutation): the doctor and generator use 3.10+
# typing syntax; an older interpreter would fail mid-install.
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info[:2] >= (3, 10) else 1)' 2>/dev/null; then
  echo -e "${RED}Error: python3 >= 3.10 is required (doctor/generator use 3.10+ syntax).${RESET}" >&2
  echo "  Detected: $(python3 --version 2>&1 || echo 'unreadable'). Upgrade python3, then re-run." >&2
  exit 1
fi

# OpenCode host: must be operational and exactly $EXPECTED_OPENCODE_VERSION.
# Every later step — debug paths, agent list, built-in Exa search, and the
# per-agent websearch permission semantics — is pinned to this host version.
# Runs before any config/skill/package/profile mutation and applies to both
# real and dry-run execution.
if ! command -v opencode &>/dev/null; then
  echo -e "${RED}Error: opencode executable not found in PATH.${RESET}" >&2
  echo "  Install OpenCode $EXPECTED_OPENCODE_VERSION first: https://opencode.ai/docs/install" >&2
  exit 1
fi
# Probe inside a throwaway isolation root: even `opencode --version` creates
# ~/.cache/opencode, ~/.config/opencode, and ~/.local/{share,state} under the
# caller's HOME. Redirect every state root into a _mktemp directory (removed
# by the EXIT trap on every success/failure path) so the version probe —
# including dry-runs — leaves the caller's HOME untouched.
_mktemp -d "${TMPDIR:-/tmp}/occams-opencode-probe-XXXXXX"
_opencode_probe_root="$_TMP_FILE"
mkdir -p "$_opencode_probe_root/tmp"
_opencode_version=""
if ! _opencode_version="$(
    env -i PATH="$PATH" HOME="$_opencode_probe_root" \
      XDG_CACHE_HOME="$_opencode_probe_root/cache" \
      XDG_CONFIG_HOME="$_opencode_probe_root/config" \
      XDG_DATA_HOME="$_opencode_probe_root/data" \
      XDG_STATE_HOME="$_opencode_probe_root/state" \
      TMPDIR="$_opencode_probe_root/tmp" \
      OPENCODE_CONFIG_DIR="$_opencode_probe_root/opencode-config" \
      OPENCODE_DISABLE_PROJECT_CONFIG=1 \
      opencode --version 2>/dev/null)"; then
  echo -e "${RED}Error: 'opencode --version' failed — the opencode binary is present but not operational.${RESET}" >&2
  echo "  Repair or reinstall OpenCode $EXPECTED_OPENCODE_VERSION, then re-run." >&2
  exit 1
fi
if [[ "$_opencode_version" != "$EXPECTED_OPENCODE_VERSION" ]]; then
  echo -e "${RED}Error: opencode $_opencode_version detected; exactly $EXPECTED_OPENCODE_VERSION is required.${RESET}" >&2
  echo "  Upgrade/downgrade OpenCode to $EXPECTED_OPENCODE_VERSION, then re-run." >&2
  exit 1
fi
unset _opencode_version _opencode_probe_root

# Bash version check (installer works on 3.2+, but bin/oc requires 4+)
if [[ "${BASH_VERSINFO[0]:-0}" -lt 4 ]]; then
  echo -e "${YELLOW}Warning: bash ${BASH_VERSION} detected. bin/oc requires bash 4.0+.${RESET}" >&2
  echo -e "  The installer will succeed, but you must run oc with bash 5:" >&2
  echo -e "  macOS: /opt/homebrew/bin/bash ~/.config/opencode/bin/oc" >&2
  echo "" >&2
fi

# ── Package-manager selection (read-only, pre-mutation) ──────────────
# Selection is deterministic and side-effect free: an existing lock owns the
# graph (package-lock.json → npm, bun.lock → bun); with no lock, the first
# operational PM by documented preference (bun, then npm) wins. With BOTH
# locks present, each must already pin the exact target graph — a stale or
# ambiguous pair is refused here, because installing through one PM would
# leave the other lock stale. Once a package command has begun mutating
# state there is NO cross-PM fallback: a selected-PM failure stops the
# install with actionable output, and no pre-existing lock is ever deleted
# or overwritten to enable a fallback.
_pm_operational() {
  # Probe real operability, not just PATH presence — a present-but-broken
  # bun can SIGILL on hosts whose CPU lacks required instructions.
  local pm="$1"
  command -v "$pm" &>/dev/null || return 1
  "$pm" --version &>/dev/null
}

_pm_install() {
  # PM-specific exact-save install; npm defaults to caret ranges without
  # --save-exact and would rewrite even pre-existing exact pins, while Bun
  # writes exact specs via `bun add --exact` (no --save-exact flag exists).
  local pm="$1"
  case "$pm" in
    bun)
      (cd "$OPENCODE_DIR" && bun add --exact \
        "$OMO_SLIM_PACKAGE" "$OPENCODE_PLUGIN_PACKAGE" "$OPENCODE_SDK_PACKAGE")
      ;;
    npm)
      (cd "$OPENCODE_DIR" && npm install --save-exact \
        "$OMO_SLIM_PACKAGE" "$OPENCODE_PLUGIN_PACKAGE" "$OPENCODE_SDK_PACKAGE")
      ;;
    *) return 1 ;;
  esac
}

_OMO_VERSION="${OMO_SLIM_PACKAGE##*@}"
_pm_lock_state="$(
  python3 - "$OPENCODE_DIR" "$_OMO_VERSION" "$EXPECTED_OPENCODE_VERSION" \
      "$EXPECTED_NESTED_OPENCODE_VERSION" <<'PY'
import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
omo_version, root_version, nested_version = (
    sys.argv[2], sys.argv[3], sys.argv[4],
)
plugin_sdk = ("@opencode-ai/plugin", "@opencode-ai/sdk")


def strip_jsonc(text: str) -> str:
    # bun.lock is JSONC: strip // and /* */ comments plus trailing commas.
    comments = re.compile(
        r'"(?:\\.|[^"\\])*"|//.*?$|/\*[\s\S]*?\*/', re.MULTILINE,
    )
    text = comments.sub(
        lambda m: " " if m.group(0).startswith("/") else m.group(0), text,
    )
    trailing = re.compile(r'"(?:\\.|[^"\\])*"|,(?=\s*[}\]])', re.MULTILINE)
    return trailing.sub(
        lambda m: m.group(0) if m.group(0).startswith('"') else "", text,
    )


def package_lock_exact(path: Path) -> bool:
    try:
        packages = json.loads(path.read_text(encoding="utf-8"))["packages"]
        if packages["node_modules/oh-my-opencode-slim"]["version"] != omo_version:
            return False
        if any(
            packages[f"node_modules/{p}"]["version"] != root_version
            for p in plugin_sdk
        ):
            return False
        # The OMO-managed nested plugin/SDK graph is an independent contract.
        for package in plugin_sdk:
            nested = packages.get(
                f"node_modules/oh-my-opencode-slim/node_modules/{package}", {}
            )
            if not isinstance(nested, dict) or nested.get("version") != nested_version:
                return False
        return True
    except Exception:
        return False


def bun_lock_exact(path: Path) -> bool:
    try:
        packages = json.loads(strip_jsonc(path.read_text(encoding="utf-8")))["packages"]
    except Exception:
        return False

    def version_of(key: str):
        entry = packages.get(key) if isinstance(packages, dict) else None
        if isinstance(entry, list) and entry and isinstance(entry[0], str):
            return entry[0].rpartition("@")[2] or None
        return None

    if version_of("oh-my-opencode-slim") != omo_version:
        return False
    if any(version_of(p) != root_version for p in plugin_sdk):
        return False
    # Nested OMO plugin/SDK resolutions must record the exact nested graph.
    return all(
        version_of(f"oh-my-opencode-slim/{p}") == nested_version
        for p in plugin_sdk
    )


has_npm = (root / "package-lock.json").is_file()
has_bun = (root / "bun.lock").is_file()
if has_npm and has_bun:
    both_exact = package_lock_exact(root / "package-lock.json") and bun_lock_exact(
        root / "bun.lock"
    )
    print("both-exact" if both_exact else "both-stale")
elif has_npm:
    print("npm")
elif has_bun:
    print("bun")
else:
    print("none")
PY
)"
case "$_pm_lock_state" in
  both-stale)
    echo -e "${RED}Error: both package-lock.json and bun.lock exist in $OPENCODE_DIR but do not both pin the exact target graph.${RESET}" >&2
    echo "  Expected in each lock: $OMO_SLIM_PACKAGE, root @opencode-ai/plugin/@opencode-ai/sdk $EXPECTED_OPENCODE_VERSION, nested OMO plugin/SDK $EXPECTED_NESTED_OPENCODE_VERSION." >&2
    echo "  Ambiguous dual-lock state is never auto-corrected: one PM would rewrite its lock" >&2
    echo "  while the other stays stale. Keep a single owning PM — delete one lock and re-run" >&2
    echo "  its exact install — or refresh BOTH locks to the exact pins (see skills/upkeep)," >&2
    echo "  then re-run this installer." >&2
    exit 1
    ;;
esac
case "$_pm_lock_state" in
  npm)        _pm_candidates=(npm);      _pm_basis="package-lock.json ownership" ;;
  bun)        _pm_candidates=(bun);      _pm_basis="bun.lock ownership" ;;
  both-exact) _pm_candidates=(bun npm);  _pm_basis="dual exact locks, preference" ;;
  *)          _pm_candidates=(bun npm);  _pm_basis="no lock, preference" ;;
esac
_PM=""
for _candidate in "${_pm_candidates[@]}"; do
  if _pm_operational "$_candidate"; then
    _PM="$_candidate"
    break
  fi
done
if [[ -z "$_PM" ]]; then
  case "$_pm_lock_state" in
    npm|bun)
      echo -e "${RED}Error: $_pm_lock_state owns the existing lock in $OPENCODE_DIR but is not operational.${RESET}" >&2
      echo "  Install or repair $_pm_lock_state, or remove its lock to switch package managers, then re-run." >&2
      ;;
    *)
      echo -e "${RED}Error: no operational package manager (bun/npm) found.${RESET}" >&2
      echo "  Install bun (https://bun.sh) or npm (https://nodejs.org), then re-run." >&2
      ;;
  esac
  exit 1
fi

# ── Preserved-config OMO pin check (read-only, pre-mutation) ─────────
# A preserved opencode.json still pinning an old plugin must stop the
# install explicitly — never claim success on a stale configuration.
if [[ -f "$OPENCODE_DIR/opencode.json" ]]; then
  _omo_pin=""
  if ! _omo_pin="$(jq -r '[.plugin[]? | select(type == "string" and startswith("oh-my-opencode-slim"))] | .[0] // ""' "$OPENCODE_DIR/opencode.json" 2>/dev/null)"; then
    echo -e "  ${RED}Error: cannot parse $OPENCODE_DIR/opencode.json (invalid JSON or jq failure).${RESET}" >&2
    echo "  The installer preserves an existing opencode.json but must read its oh-my-opencode-slim plugin pin." >&2
    echo "  Fix or remove the malformed file, then re-run." >&2
    exit 1
  fi
  if [[ "$_omo_pin" != "$OMO_SLIM_PACKAGE" ]]; then
    echo -e "  ${RED}Error: $OPENCODE_DIR/opencode.json pins '${_omo_pin:-none}', expected exactly '$OMO_SLIM_PACKAGE'.${RESET}" >&2
    echo "  The installer preserves an existing opencode.json and does not rewrite it." >&2
    echo "  Merge or update its oh-my-opencode-slim plugin pin to $OMO_SLIM_PACKAGE, then re-run." >&2
    exit 1
  fi
  unset _omo_pin
fi

# ── Interactive questions ────────────────────────────────────────────
if [[ "$UNATTENDED" -eq 0 ]]; then
  echo -e "${BOLD}Interactive setup${RESET} (press Enter for defaults)"
  echo ""

  # Q1: API providers
  echo "Q1. Which API providers will you use?"
  echo "  1) OpenRouter"
  echo "  2) DeepSeek"
  echo "  3) Anthropic"
  echo "  4) Z.AI"
  echo "  5) Kimi"
  echo "  6) OpenAI (ChatGPT Plus OAuth via /connect)"
  echo "  7) Alibaba/Qwen Token Plan (auth via /connect)"
  read -rp "  Enter space-separated numbers [1]: " _q1 < /dev/tty
  _q1="${_q1:-1}"
  PROVIDERS=""
  for n in $_q1; do
    case "$n" in
      1) PROVIDERS="${PROVIDERS:+$PROVIDERS,}openrouter" ;;
      2) PROVIDERS="${PROVIDERS:+$PROVIDERS,}deepseek" ;;
      3) PROVIDERS="${PROVIDERS:+$PROVIDERS,}anthropic" ;;
      4) PROVIDERS="${PROVIDERS:+$PROVIDERS,}zai" ;;
      5) PROVIDERS="${PROVIDERS:+$PROVIDERS,}kimi" ;;
      6) PROVIDERS="${PROVIDERS:+$PROVIDERS,}openai" ;;
      7) PROVIDERS="${PROVIDERS:+$PROVIDERS,}qwen" ;;
    esac
  done
  [[ -z "$PROVIDERS" ]] && PROVIDERS="openrouter"
  echo -e "  ${GREEN}→${RESET} $PROVIDERS"
  echo ""

  # Auto-recommend preset
  _rec="balanced"
  if [[ "$PROVIDERS" == *"qwen"* ]]; then
    _rec="qwen"
  elif [[ "$PROVIDERS" == *"kimi"* && "$PROVIDERS" == *"openai"* && "$PROVIDERS" == *"deepseek"* ]]; then
    _rec="kimi"
  elif [[ "$PROVIDERS" == *"openai"* ]]; then
    _rec="openai"
  elif [[ "$PROVIDERS" == *"anthropic"* ]]; then
    _rec="premium"
  elif [[ "$PROVIDERS" == *"deepseek"* && "$PROVIDERS" != *"openrouter"* ]]; then
    _rec="deepseek"
  elif [[ "$PROVIDERS" == *"kimi"* && "$PROVIDERS" == *"zai"* ]]; then
    _rec="custom"
  fi

  # Q2: Default preset
  case "$_rec" in
    cheap)     _def_num=2 ;;
    deepseek)  _def_num=3 ;;
    premium)   _def_num=4 ;;
    custom)    _def_num=5 ;;
    openai)    _def_num=6 ;;
    kimi)      _def_num=8 ;;
    qwen)      _def_num=9 ;;
    glm-alibaba) _def_num=10 ;;
    *)         _def_num=1 ;;
  esac

  echo "Q2. Select default preset:"
  echo "  1) balanced  $([[ "$_rec" == "balanced" ]] && echo -e "${GREEN}(recommended)${RESET}" || echo "")"
  echo "  2) cheap"
  echo "  3) deepseek"
  echo "  4) premium   $([[ "$_rec" == "premium" ]] && echo -e "${GREEN}(recommended)${RESET}" || echo "")"
  echo "  5) custom    $([[ "$_rec" == "custom" ]] && echo -e "${GREEN}(recommended)${RESET}" || echo "")"
  echo "  6) openai     $([[ "$_rec" == "openai" ]] && echo -e "${GREEN}(recommended)${RESET}" || echo "") (ChatGPT Plus OAuth via /connect)"
  echo "  7) openai-fast (opt-in OAuth Fast/Priority; increased usage)"
  echo "  8) kimi       $([[ "$_rec" == "kimi" ]] && echo -e "${GREEN}(recommended)${RESET}" || echo "") (K3 1M + OpenAI support roles)"
  echo "  9) qwen       $([[ "$_rec" == "qwen" ]] && echo -e "${GREEN}(recommended)${RESET}" || echo "") (Qwen 3.8 Max Preview xhigh + OpenAI support roles)"
  echo " 10) glm-alibaba $([[ "$_rec" == "glm-alibaba" ]] && echo -e "${GREEN}(recommended)${RESET}" || echo "") (GLM-5.2 via Alibaba Token Plan + OpenAI support roles)"
  read -rp "  Enter number [$_def_num]: " _q2 < /dev/tty
  _q2="${_q2:-$_def_num}"
  case "$_q2" in
    2) PRESET="cheap" ;;
    3) PRESET="deepseek" ;;
    4) PRESET="premium" ;;
    5) PRESET="custom" ;;
    6) PRESET="openai" ;;
    7) PRESET="openai-fast" ;;
    8) PRESET="kimi" ;;
    9) PRESET="qwen" ;;
    10) PRESET="glm-alibaba" ;;
    *) PRESET="balanced" ;;
  esac
  echo -e "  ${GREEN}→${RESET} $PRESET"

  # Warn if deepseek preset needs OpenRouter but it's not in providers
  if [[ "$PRESET" == "deepseek" && "$PROVIDERS" != *"openrouter"* ]]; then
    echo -e "  ${YELLOW}⚠${RESET} The deepseek preset uses OpenRouter for designer/observer. Adding openrouter to providers."
    PROVIDERS="${PROVIDERS:+$PROVIDERS,}openrouter"
  fi
  if [[ "$PRESET" == "kimi" ]]; then
    if [[ "$PROVIDERS" != *"kimi"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The kimi preset requires Kimi. Adding kimi to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}kimi"
    fi
    if [[ "$PROVIDERS" != *"openai"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The kimi preset uses OpenAI support roles. Adding openai to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}openai"
    fi
    if [[ "$PROVIDERS" != *"deepseek"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The kimi preset uses direct DeepSeek fallbacks/council. Adding deepseek to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}deepseek"
    fi
  fi
  if [[ "$PRESET" == "qwen" ]]; then
    if [[ "$PROVIDERS" != *"qwen"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The qwen preset requires Alibaba/Qwen. Adding qwen to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}qwen"
    fi
    if [[ "$PROVIDERS" != *"openai"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The qwen preset uses OpenAI support roles. Adding openai to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}openai"
    fi
    if [[ "$PROVIDERS" != *"deepseek"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The qwen preset uses direct DeepSeek fallbacks/council. Adding deepseek to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}deepseek"
    fi
  fi
  if [[ "$PRESET" == "glm-alibaba" ]]; then
    if [[ "$PROVIDERS" != *"qwen"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The glm-alibaba preset requires Alibaba/Qwen. Adding qwen to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}qwen"
    fi
    if [[ "$PROVIDERS" != *"openai"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The glm-alibaba preset uses OpenAI support roles. Adding openai to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}openai"
    fi
    if [[ "$PROVIDERS" != *"deepseek"* ]]; then
      echo -e "  ${YELLOW}⚠${RESET} The glm-alibaba preset uses direct DeepSeek fallbacks/council. Adding deepseek to providers."
      PROVIDERS="${PROVIDERS:+$PROVIDERS,}deepseek"
    fi
  fi
  echo ""

  # Q3: Z.AI MCPs
  if [[ "$PROVIDERS" == *"zai"* ]]; then
    if _ask_yes_no "Q3. Enable Z.AI MCPs (zai_vision + web-search-prime)?" "N"; then
      ENABLE_ZAI_MCPS=1
      _ask_hidden "  Enter Z.AI API key: " ZAI_KEY
      echo -e "  ${GREEN}→${RESET} enabled"
    else
      ENABLE_ZAI_MCPS=0
      echo -e "  ${DIM}→ skipped${RESET}"
    fi
    echo ""
  fi

  # Q4: Optional CLIs
  echo "Q4. Optional CLIs:"
  if _ask_yes_no "  Install defuddle (HTML-to-markdown)?" "Y"; then
    INSTALL_DEFUDDLE=1
  else
    INSTALL_DEFUDDLE=0
  fi
  if _ask_yes_no "  Install agent-browser (web browsing)?" "Y"; then
    INSTALL_AGENT_BROWSER=1
  else
    INSTALL_AGENT_BROWSER=0
  fi
  if _ask_yes_no "  Install Obsidian (wiki viewer)?" "Y"; then
    INSTALL_OBSIDIAN=1
  else
    INSTALL_OBSIDIAN=0
  fi
  echo ""

  # Q5: Weekly cron
  if _ask_yes_no "Q5. Set up weekly log cleanup cron job?" "Y"; then
    SETUP_CRON=1
  else
    SETUP_CRON=0
  fi
  echo ""

  # Q6: PATH setup
  if _ask_yes_no "Q6. Add oc to your shell PATH (~/.bashrc / ~/.zshrc)?" "Y"; then
    SETUP_PATH=1
  else
    SETUP_PATH=0
  fi
  echo ""

  # Q7: Shared env-secrets
  if _ask_yes_no "Q7. Set up API keys in ~/.config/secrets/env?" "Y"; then
    SETUP_SECRETS=1
  else
    SETUP_SECRETS=0
  fi
  echo ""
fi

# Validate preset before summary/dry-run.
if [[ -n "${PRESET:-}" ]]; then
  case "$PRESET" in
    custom|balanced|cheap|premium|deepseek|openai|openai-fast|kimi|qwen|glm-alibaba) ;;
    *) echo -e "${RED}Error: unknown preset '$PRESET'${RESET}" >&2; exit 1 ;;
  esac
fi

_bundled_config() {
  local name="$1"
  if [[ -f "$REPO_ROOT/config/$name" ]]; then
    printf '%s\n' "$REPO_ROOT/config/$name"
  elif [[ -f "$REPO_ROOT/$name" ]]; then
    printf '%s\n' "$REPO_ROOT/$name"
  else
    return 1
  fi
}

_effective_config() {
  local name="$1"
  if [[ -f "$OPENCODE_DIR/$name" ]]; then
    printf '%s\n' "$OPENCODE_DIR/$name"
  else
    _bundled_config "$name"
  fi
}

_fast_config_error() {
  echo -e "${RED}Error: openai-fast is unavailable in the effective configuration.${RESET}" >&2
  echo "  Upgrade or merge opencode.json, oh-my-opencode-slim.json, and model-profile.jsonc, then retry; no files were changed." >&2
  exit 1
}

if [[ "$PRESET" == "openai-fast" ]]; then
  _fast_core="$(_effective_config opencode.json)" || _fast_config_error
  _fast_slim="$(_effective_config oh-my-opencode-slim.json)" || _fast_config_error
  _fast_profile="$(_effective_config model-profile.jsonc)" || _fast_config_error
  _fast_doctor="$REPO_ROOT/scripts/doctor-model-check.py"
  _fast_generator="$REPO_ROOT/scripts/model-profile.py"

  [[ -f "$_fast_doctor" && -f "$_fast_generator" ]] || _fast_config_error

  if ! python3 "$_fast_doctor" \
      --core-config "$_fast_core" \
      --slim-config "$_fast_slim" \
      --require-openai-fast \
      --skip-auth-check \
      --skip-package-check \
      --quiet; then
    _fast_config_error
  fi

  if ! python3 "$_fast_generator" "$_fast_profile" 2>/dev/null |
      python3 "$_fast_doctor" \
        --core-config "$_fast_core" \
        --slim-config /dev/stdin \
        --require-openai-fast \
        --skip-auth-check \
        --skip-package-check \
        --quiet; then
    _fast_config_error
  fi
fi

_kimi_config_error() {
  echo -e "${RED}Error: kimi is unavailable in the effective configuration.${RESET}" >&2
  echo "  Upgrade or merge opencode.json, oh-my-opencode-slim.json, and model-profile.jsonc, then retry; no files were changed." >&2
  exit 1
}

if [[ "$PRESET" == "kimi" ]]; then
  _kimi_core="$(_effective_config opencode.json)" || _kimi_config_error
  _kimi_slim="$(_effective_config oh-my-opencode-slim.json)" || _kimi_config_error
  _kimi_profile="$(_effective_config model-profile.jsonc)" || _kimi_config_error
  _kimi_doctor="$REPO_ROOT/scripts/doctor-model-check.py"
  _kimi_generator="$REPO_ROOT/scripts/model-profile.py"

  [[ -f "$_kimi_doctor" && -f "$_kimi_generator" ]] || _kimi_config_error

  if ! python3 "$_kimi_doctor" \
      --core-config "$_kimi_core" \
      --slim-config "$_kimi_slim" \
      --skip-auth-check \
      --skip-package-check \
      --quiet; then
    _kimi_config_error
  fi

  if ! python3 "$_kimi_generator" "$_kimi_profile" 2>/dev/null |
      python3 "$_kimi_doctor" \
        --core-config "$_kimi_core" \
        --slim-config /dev/stdin \
        --skip-auth-check \
        --skip-package-check \
        --quiet; then
    _kimi_config_error
  fi
fi

_qwen_config_error() {
  echo -e "${RED}Error: qwen is unavailable in the effective configuration.${RESET}" >&2
  echo "  The public installer accepts the public qwen lead layout only; a preserved" >&2
  echo "  private live-layout configuration is refused safely before any change." >&2
  echo "  Upgrade or merge opencode.json, oh-my-opencode-slim.json, and model-profile.jsonc, then retry; no files were changed." >&2
  exit 1
}

_qwen_preset_available() {
  python3 - "$1" "$2" <<'PY'
import json
import sys

QWEN = "alibaba-token-plan/qwen3.8-max-preview"
SOL_FAST = "openai/gpt-5.6-sol-fast"
GPT55_FAST = "openai/gpt-5.5-fast"
MISSING = object()

with open(sys.argv[1], encoding="utf-8") as core_file:
    core = json.load(core_file)
with open(sys.argv[2], encoding="utf-8") as slim_file:
    slim = json.load(slim_file)

providers = core.get("provider", {})
if not isinstance(providers, dict) or "alibaba-token-plan" in providers:
    raise SystemExit(1)

valid_models = {QWEN}
for provider_name, provider in providers.items():
    models = provider.get("models", {}) if isinstance(provider, dict) else {}
    if isinstance(models, dict):
        valid_models.update(f"{provider_name}/{model_name}" for model_name in models)

presets = slim.get("presets", {})
council_presets = slim.get("council", {}).get("presets", {})
qwen = presets.get("qwen", {}) if isinstance(presets, dict) else {}
qwen_council = (
    council_presets.get("qwen", {}) if isinstance(council_presets, dict) else {}
)
expected_roles = {
    "orchestrator", "oracle", "librarian", "explorer", "fixer",
    "designer", "observer", "council",
}
if not isinstance(qwen, dict) or set(qwen) != expected_roles:
    raise SystemExit(1)

def model_refs(value):
    if isinstance(value, str):
        return [value]
    if isinstance(value, list):
        return [ref for item in value for ref in model_refs(item)]
    if isinstance(value, dict):
        model_id = value.get("id")
        return [model_id] if isinstance(model_id, str) else []
    return []

def signature(role):
    entry = qwen.get(role, {})
    refs = model_refs(entry.get("model")) if isinstance(entry, dict) else []
    primary = refs[0] if refs else None
    temperature = entry["temperature"] if "temperature" in entry else MISSING
    return primary, entry.get("variant"), temperature

public_leads = (
    (QWEN, "xhigh", MISSING),
    (GPT55_FAST, "xhigh", 0.2),
)
# Public-only acceptance: the private live lead layout is intentionally not
# fingerprinted here — a preserved private live config must refuse safely.
lead_layout = (signature("orchestrator"), signature("oracle"))
if lead_layout != public_leads:
    raise SystemExit(1)

shared_roles = {
    "librarian": (SOL_FAST, "high", 0.2),
    "explorer": (SOL_FAST, "high", 0.1),
    "fixer": (SOL_FAST, "high", 0.2),
    "designer": (SOL_FAST, "high", 0.4),
    "observer": (SOL_FAST, "high", 0.2),
    "council": (SOL_FAST, "high", 0.2),
}
if any(signature(role) != expected for role, expected in shared_roles.items()):
    raise SystemExit(1)

expected_council = {
    "reviewer-1": {"model": QWEN, "variant": "xhigh"},
    "reviewer-2": {"model": GPT55_FAST, "variant": "xhigh"},
    "reviewer-3": {"model": "deepseek/deepseek-v4-pro", "variant": "max"},
}
if qwen_council != expected_council:
    raise SystemExit(1)

all_refs = []
for entry in qwen.values():
    all_refs.extend(model_refs(entry.get("model")) if isinstance(entry, dict) else [])
for entry in qwen_council.values():
    all_refs.extend(model_refs(entry.get("model")) if isinstance(entry, dict) else [])
if any(ref not in valid_models for ref in all_refs):
    raise SystemExit(1)
if sum(ref == QWEN for ref in all_refs) != 2:
    raise SystemExit(1)
if any(
    ref.startswith("alibaba-token-plan/") and ref != QWEN
    for ref in all_refs
):
    raise SystemExit(1)
if any(ref.startswith("openai/gpt-") and "-fast" not in ref for ref in all_refs):
    raise SystemExit(1)
PY
}

if [[ "$PRESET" == "qwen" ]]; then
  _qwen_core="$(_effective_config opencode.json)" || _qwen_config_error
  _qwen_slim="$(_effective_config oh-my-opencode-slim.json)" || _qwen_config_error
  _qwen_profile="$(_effective_config model-profile.jsonc)" || _qwen_config_error
  _qwen_generator="$REPO_ROOT/scripts/model-profile.py"

  [[ -f "$_qwen_generator" ]] || _qwen_config_error

  if ! _qwen_preset_available "$_qwen_core" "$_qwen_slim"; then
    _qwen_config_error
  fi

  _mktemp "${TMPDIR:-/tmp}/occams-qwen-preflight.XXXXXX"
  _qwen_generated="$_TMP_FILE"
  if ! python3 "$_qwen_generator" "$_qwen_profile" "$_qwen_generated" \
      >/dev/null 2>&1 ||
      ! _qwen_preset_available "$_qwen_core" "$_qwen_generated"; then
    rm -f "$_qwen_generated"
    _qwen_config_error
  fi
  rm -f "$_qwen_generated"
fi

# ── Summary ──────────────────────────────────────────────────────────
echo -e "${BOLD}Summary${RESET}"
echo "  Providers:       $PROVIDERS"
echo "  Preset:          $PRESET"
echo "  omo-slim:        $OMO_SLIM_PACKAGE"
echo "  OpenCode graph:  $OPENCODE_PLUGIN_PACKAGE + $OPENCODE_SDK_PACKAGE (nested OMO graph $EXPECTED_NESTED_OPENCODE_VERSION)"
echo "  Package manager: $_PM ($_pm_basis)"
echo "  Built-in search: OPENCODE_ENABLE_EXA=1 + OPENCODE_WEBSEARCH_PROVIDER=exa (non-secret; managed in ~/.config/secrets/env — existing active values win — even when API-secret setup is disabled)"
echo "  Z.AI MCPs:       $([[ $ENABLE_ZAI_MCPS -eq 1 ]] && echo "enabled" || echo "disabled")"
[[ "$ENABLE_ZAI_MCPS" -eq 1 ]] && echo "  Z.AI MCP package: $ZAI_MCP_PACKAGE"
[[ -n "$ZAI_KEY" ]] && echo "  Z.AI key:        ***set***"
echo "  defuddle:        $([[ $INSTALL_DEFUDDLE -eq 1 ]] && echo "yes" || echo "no")"
echo "  agent-browser:   $([[ $INSTALL_AGENT_BROWSER -eq 1 ]] && echo "yes" || echo "no")"
echo "  Obsidian:        $([[ $INSTALL_OBSIDIAN -eq 1 ]] && echo "yes" || echo "no")"
echo "  Cron cleanup:    $([[ $SETUP_CRON -eq 1 ]] && echo "yes" || echo "no")"
echo "  PATH setup:      $([[ $SETUP_PATH -eq 1 ]] && echo "yes" || echo "no")"
echo "  Secrets setup:   $([[ $SETUP_SECRETS -eq 1 ]] && echo "yes" || echo "no")"
echo ""

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo -e "${YELLOW}Dry run — no changes made.${RESET}"
  exit 0
fi

if [[ "$UNATTENDED" -eq 0 ]]; then
  if ! _ask_yes_no "Proceed with installation?" "Y"; then
    echo -e "${YELLOW}Aborted.${RESET}"
    exit 0
  fi
  echo ""
fi

# ── Create directories ───────────────────────────────────────────────
mkdir -p "$OPENCODE_DIR"/{bin,scripts,commands,skills}
mkdir -p "$SECRETS_DIR"
mkdir -p "$HOME/.local/bin"

echo -e "Source: ${GREEN}$REPO_ROOT${RESET}"
echo -e "Target: ${GREEN}$OPENCODE_DIR${RESET}"
echo ""

# ── Copy files ───────────────────────────────────────────────────────
echo -e "${BOLD}Copying files...${RESET}"

# bin/oc — always overwrite
cp "$REPO_ROOT/bin/oc" "$OPENCODE_DIR/bin/oc"
chmod +x "$OPENCODE_DIR/bin/oc"
echo -e "  ${GREEN}✓${RESET} bin/oc"

# Scripts — always overwrite
if ls "$REPO_ROOT"/scripts/*.py &>/dev/null; then
  cp "$REPO_ROOT"/scripts/*.py "$OPENCODE_DIR/scripts/"
  echo -e "  ${GREEN}✓${RESET} scripts/*.py ($(ls "$REPO_ROOT"/scripts/*.py 2>/dev/null | wc -l) files)"
fi
if [[ -f "$REPO_ROOT/scripts/cleanup-logs.sh" ]]; then
  cp "$REPO_ROOT/scripts/cleanup-logs.sh" "$OPENCODE_DIR/scripts/cleanup-logs.sh"
  chmod +x "$OPENCODE_DIR/scripts/cleanup-logs.sh"
  echo -e "  ${GREEN}✓${RESET} cleanup-logs.sh"
fi

# Commands — always overwrite
if ls "$REPO_ROOT"/commands/*.md &>/dev/null; then
  cp "$REPO_ROOT"/commands/*.md "$OPENCODE_DIR/commands/"
  echo -e "  ${GREEN}✓${RESET} commands/ ($(ls "$REPO_ROOT"/commands/*.md 2>/dev/null | wc -l) files)"
fi

# Config files — preserve if exist
_preserve_copy() {
  local src="$1"
  local dst="$2"
  local label="$3"
  if [[ -f "$src" ]]; then
    if [[ ! -f "$dst" ]]; then
      cp "$src" "$dst"
      echo -e "  ${GREEN}✓${RESET} $label"
    else
      echo -e "  ${YELLOW}⊙${RESET} $label (already exists, skipped)"
    fi
  else
    echo -e "  ${YELLOW}⚠${RESET} $label not found in source"
  fi
}

_preserve_bundled_config() {
  local name="$1"
  local src
  if src="$(_bundled_config "$name")"; then
    _preserve_copy "$src" "$OPENCODE_DIR/$name" "$name"
  else
    echo -e "  ${YELLOW}⚠${RESET} $name not found in source"
  fi
}

_preserve_bundled_config "opencode.json"
_preserve_bundled_config "oh-my-opencode-slim.json"
_preserve_copy "$REPO_ROOT/AGENTS.md" "$OPENCODE_DIR/AGENTS.md" "AGENTS.md"
# Note: ~/.agents/AGENTS.md is managed by occams-agentic bootstrap.sh.
_preserve_bundled_config "model-profile.jsonc"

# ── Set preset in config files ───────────────────────────────────
if [[ -n "${PRESET:-}" ]]; then
  # Update oh-my-opencode-slim.json (preset + council.default_preset)
  if [[ -f "$OPENCODE_DIR/oh-my-opencode-slim.json" ]]; then
    if [[ "$SLIM_CONFIG_PREEXISTED" -eq 0 ]]; then
      _mktemp "${TMPDIR:-/tmp}/oc-slim-XXXXXX"
      jq --arg p "$PRESET" '.preset = $p | .council.default_preset = $p' \
        "$OPENCODE_DIR/oh-my-opencode-slim.json" > "$_TMP_FILE" \
        && mv "$_TMP_FILE" "$OPENCODE_DIR/oh-my-opencode-slim.json"
      echo -e "  ${GREEN}✓${RESET} preset set to '$PRESET' in oh-my-opencode-slim.json"
    else
      echo -e "  ${YELLOW}⊙${RESET} existing oh-my-opencode-slim.json preserved; preset unchanged"
    fi
  fi

  # Update model-profile.jsonc (sed preserves JSONC comments)
  if [[ -f "$OPENCODE_DIR/model-profile.jsonc" ]]; then
    if [[ "$PROFILE_CONFIG_PREEXISTED" -eq 0 ]]; then
      # Portable across GNU/BSD sed: no `sed -i` (its no-arg form is
      # GNU-only); write to a registered temp file, then atomic mv.
      _mktemp "${TMPDIR:-/tmp}/oc-profile-XXXXXX"
      sed 's/"preset": "[^"]*"/"preset": "'"$PRESET"'"/' \
        "$OPENCODE_DIR/model-profile.jsonc" > "$_TMP_FILE" \
        && mv "$_TMP_FILE" "$OPENCODE_DIR/model-profile.jsonc"
      echo -e "  ${GREEN}✓${RESET} preset set to '$PRESET' in model-profile.jsonc"
    else
      echo -e "  ${YELLOW}⊙${RESET} existing model-profile.jsonc preserved; preset unchanged"
    fi
  fi
fi

# ── Z.AI MCP injection ───────────────────────────────────────────────
if [[ "$ENABLE_ZAI_MCPS" -eq 1 && -n "$ZAI_KEY" && -f "$OPENCODE_DIR/opencode.json" ]]; then
  if [[ "$OPENCODE_CONFIG_PREEXISTED" -eq 1 ]]; then
    echo -e "  ${YELLOW}⊙${RESET} existing opencode.json preserved; merge Z.AI MCPs manually"
  else
    _mktemp "${TMPDIR:-/tmp}/oc-json-XXXXXX"
    jq --arg zai_mcp_package "$ZAI_MCP_PACKAGE" '
    .mcp.zai_vision = {
      "type": "local",
      "command": ["npx", "-y", $zai_mcp_package],
      "environment": { "Z_AI_API_KEY": "{env:Z_AI_API_KEY}", "Z_AI_MODE": "ZAI" },
      "enabled": true,
      "timeout": 600000
    } |
    .mcp["web-search-prime"] = {
      "type": "remote",
      "url": "https://api.z.ai/api/mcp/web_search_prime/mcp",
      "headers": { "Authorization": "Bearer {env:Z_AI_API_KEY}" },
      "enabled": true,
      "timeout": 60000
    }
    ' "$OPENCODE_DIR/opencode.json" > "$_TMP_FILE" \
      && mv "$_TMP_FILE" "$OPENCODE_DIR/opencode.json"
    echo -e "  ${GREEN}✓${RESET} Z.AI MCPs added to opencode.json (key via {env:Z_AI_API_KEY} placeholder)"
  fi
fi

# ── Wiki (managed by occams-agentic) ──────────────────────────────────
if [[ -f "$AGENTS_DIR/AGENTS.md" ]]; then
  echo -e "  ${GREEN}✓${RESET} occams-agentic framework detected (wiki via bootstrap.sh)"
else
  echo -e "  ${YELLOW}⚠${RESET} occams-agentic not found at $AGENTS_DIR"
  echo -e "  ${DIM}  Install it first: git clone occams-agentic && ./bin/bootstrap.sh${RESET}"
fi

# ── Install local skills ─────────────────────────────────────────────
echo ""
echo -e "${BOLD}Installing local skills...${RESET}"
SKILLS_DIR="$OPENCODE_DIR/skills"
mkdir -p "$SKILLS_DIR"

for skill in codemap simplify clonedeps; do
  if [[ -d "$REPO_ROOT/skills/$skill" ]]; then
    if [[ ! -d "$SKILLS_DIR/$skill" ]]; then
      cp -r "$REPO_ROOT/skills/$skill" "$SKILLS_DIR/$skill"
      echo -e "  ${GREEN}✓${RESET} $skill skill installed"
    else
      echo -e "  ${DIM}$skill already installed (skipped)${RESET}"
    fi
  fi
done

# ── Install obsidian-skills plugin ───────────────────────────────────
echo ""
echo -e "${BOLD}Installing obsidian-skills plugin...${RESET}"
OBSIDIAN_SKILLS_DIR="$HOME/.opencode/skills"
mkdir -p "$OBSIDIAN_SKILLS_DIR"
if [[ ! -d "$OBSIDIAN_SKILLS_DIR/obsidian-skills" ]]; then
  if command -v git &>/dev/null; then
    git clone https://github.com/kepano/obsidian-skills "$OBSIDIAN_SKILLS_DIR/obsidian-skills"
    echo -e "  ${GREEN}✓${RESET} obsidian-skills cloned"
  else
    echo -e "  ${YELLOW}⚠${RESET} git not found. Clone https://github.com/kepano/obsidian-skills manually to $OBSIDIAN_SKILLS_DIR/obsidian-skills"
  fi
else
  echo -e "  ${DIM}obsidian-skills already installed (skipped)${RESET}"
fi

# ── Install oh-my-opencode-slim + root OpenCode plugin/SDK graph ──────
# Root plugin/SDK (1.18.16) and the nested graph inside OMO 2.2.11 (1.18.13)
# are intentionally different contracts; the post-install check verifies both
# sides independently and never equates them. The package manager was already
# selected pre-mutation (lock ownership / operability preference); a failure
# here stops the install — there is no cross-PM fallback once a package
# command has begun mutating state.
echo ""
echo -e "${BOLD}Installing oh-my-opencode-slim plugin...${RESET}"
echo -e "  ${DIM}package manager: $_PM ($_pm_basis)${RESET}"

if ! _pm_install "$_PM"; then
  echo -e "  ${RED}Error: $_PM failed to install $OMO_SLIM_PACKAGE + root OpenCode plugin/SDK graph.${RESET}" >&2
  echo "  No fallback was attempted: switching package managers after a package command" >&2
  echo "  began mutating state risks split locks. Fix the $_PM failure above, then re-run." >&2
  exit 1
fi
echo -e "  ${GREEN}✓${RESET} Installed via $_PM"

# Independent post-install resolution check: installed root manifests must
# match the exact requested pins before any managed-cache resolution.
if ! python3 - "$OPENCODE_DIR" "$OMO_SLIM_PACKAGE" \
    "$OPENCODE_PLUGIN_PACKAGE" "$OPENCODE_SDK_PACKAGE" <<'PY'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
expectations = []
for arg in sys.argv[2:]:
    name, _, version = arg.rpartition("@")
    expectations.append((root / "node_modules" / name / "package.json", name, version))

for manifest_path, name, expected in expectations:
    try:
        resolved = json.loads(manifest_path.read_text(encoding="utf-8"))["version"]
    except Exception:
        sys.exit(f"post-install check failed: unreadable {manifest_path}")
    if resolved != expected:
        sys.exit(
            f"post-install check failed: {name} resolved {resolved}, "
            f"expected {expected}"
        )
PY
then
  echo -e "  ${RED}Error: installed package graph failed independent verification.${RESET}" >&2
  exit 1
fi
echo -e "  ${GREEN}✓${RESET} Installed package graph verified ($OMO_SLIM_PACKAGE + root OpenCode 1.18.16)"

# Force OpenCode-managed plugin resolution from a temporary empty directory
# (no LLM). Plugin loading is fail-open, so `opencode agent list` showing the
# OMO orchestrator proves the runtime resolved and loaded the plugin.
_mktemp -d "${TMPDIR:-/tmp}/occams-omo-resolve-XXXXXX"
_omo_resolve_dir="$_TMP_FILE"
if ! command -v opencode &>/dev/null; then
  echo -e "  ${RED}Error: opencode executable not found; cannot force managed plugin resolution.${RESET}" >&2
  exit 1
fi
_agent_list=""
if ! _agent_list="$(cd "$_omo_resolve_dir" && \
    OPENCODE_DISABLE_PROJECT_CONFIG=1 OPENCODE_CONFIG_DIR="$OPENCODE_DIR" \
    opencode agent list 2>/dev/null)"; then
  echo -e "  ${RED}Error: opencode agent list failed during managed plugin resolution.${RESET}" >&2
  exit 1
fi
if ! grep -q "orchestrator" <<< "$_agent_list"; then
  echo -e "  ${RED}Error: OMO agents missing after managed resolution (orchestrator must be listed; plugin loading is fail-open).${RESET}" >&2
  exit 1
fi
echo -e "  ${GREEN}✓${RESET} Managed plugin resolution verified (orchestrator agent loaded)"

# ── Optional CLIs: defuddle, agent-browser ───────────────────────────
# Package operations run BEFORE the single final strict doctor so the doctor
# validates the final graph. The pre-selected PM is used exclusively — no
# cross-PM fallback once package commands have begun mutating state. CLIs
# stay optional: a failure warns and never aborts the install.
_install_optional_cli() {
  local pkg="$1"
  local bin="$2"
  if (cd "$OPENCODE_DIR" && "$_PM" install "$pkg" &>/dev/null) && \
      ln -sf "$OPENCODE_DIR/node_modules/.bin/$bin" "$HOME/.local/bin/$bin" 2>/dev/null; then
    echo -e "  ${GREEN}✓${RESET} $bin installed ($_PM)" && return 0
  fi
  echo -e "  ${YELLOW}⚠${RESET} $bin: $_PM install failed (optional CLI skipped)"
  return 1
}

if [[ "$INSTALL_DEFUDDLE" -eq 1 ]]; then
  echo ""
  echo -e "${BOLD}Installing defuddle...${RESET}"
  _install_optional_cli "defuddle" "defuddle" || true
fi

if [[ "$INSTALL_AGENT_BROWSER" -eq 1 ]]; then
  echo ""
  echo -e "${BOLD}Installing agent-browser...${RESET}"
  _install_optional_cli "agent-browser" "agent-browser" || true
fi

# Strict doctor gate: package/runtime checks active, runtime cache required.
# Runs once, after ALL package operations (graph + optional CLIs), so it
# validates the final graph; every lock present is validated. Failure is
# fatal before any success banner.
if ! python3 "$REPO_ROOT/scripts/doctor-model-check.py" \
    --core-config "$OPENCODE_DIR/opencode.json" \
    --slim-config "$OPENCODE_DIR/oh-my-opencode-slim.json" \
    --require-runtime-cache \
    --skip-auth-check; then
  echo -e "  ${RED}Error: strict post-install doctor failed; see findings above.${RESET}" >&2
  exit 1
fi
echo -e "  ${GREEN}✓${RESET} Strict post-install doctor passed (root 1.18.16, nested 1.18.13, runtime $OMO_SLIM_PACKAGE)"

# ── Install Obsidian ─────────────────────────────────────────────────
if [[ "$INSTALL_OBSIDIAN" -eq 1 ]]; then
  echo ""
  echo -e "${BOLD}Obsidian (wiki viewer/editor)${RESET}"
  _obsidian_installed() {
    command -v obsidian &>/dev/null && return 0
    [[ -f /Applications/Obsidian.app/Contents/MacOS/Obsidian ]] && return 0
    [[ -f "${XDG_BIN_HOME:-$HOME/.local/bin}/Obsidian.AppImage" ]] && return 0
    return 1
  }
  if _obsidian_installed; then
    echo -e "  ${DIM}Already installed (skipped)${RESET}"
  else
    echo -e "  ${YELLOW}Not found. Install from https://obsidian.md${RESET}"
    if [[ "$(uname -s)" == "Darwin" ]]; then
      echo -e "  ${DIM}macOS: brew install --cask obsidian${RESET}"
    elif grep -qi microsoft /proc/version 2>/dev/null; then
      echo -e "  ${DIM}WSL: download from https://obsidian.md and install on Windows${RESET}"
    else
      echo -e "  ${DIM}Linux: flatpak install flathub md.obsidian.Obsidian${RESET}"
      echo -e "  ${DIM}    or: download AppImage from https://obsidian.md${RESET}"
    fi
    echo -e "  ${DIM}Then open ~/.agents/wiki/ as a vault${RESET}"
  fi
  unset -f _obsidian_installed 2>/dev/null || true
fi

# ── Cron setup ───────────────────────────────────────────────────────
if [[ "$SETUP_CRON" -eq 1 ]]; then
  echo ""
  echo -e "${BOLD}Setting up weekly cron job...${RESET}"
  _CRON_CMD="0 0 * * 0 $OPENCODE_DIR/scripts/cleanup-logs.sh"
  if command -v crontab &>/dev/null; then
    if crontab -l 2>/dev/null | grep -qF "cleanup-logs.sh"; then
      echo -e "  ${DIM}Cron job already exists (skipped)${RESET}"
    else
      (crontab -l 2>/dev/null; echo "$_CRON_CMD") | crontab -
      echo -e "  ${GREEN}✓${RESET} Weekly cron job added"
    fi
  else
    echo -e "  ${YELLOW}⚠${RESET} crontab not found. Add manually:"
    echo "    $_CRON_CMD"
  fi
  unset _CRON_CMD
fi

# ── PATH setup ───────────────────────────────────────────────────────
if [[ "$SETUP_PATH" -eq 1 ]]; then
  echo ""
  echo -e "${BOLD}Setting up PATH...${RESET}"
  _PATH_EXPORT='export PATH="$HOME/.config/opencode/bin:$PATH"'
  for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
    if [[ -f "$rc" ]]; then
      if grep -qF "$HOME/.config/opencode/bin" "$rc"; then
        echo -e "  ${DIM}Already in $rc (skipped)${RESET}"
      else
        echo "$_PATH_EXPORT" >> "$rc"
        echo -e "  ${GREEN}✓${RESET} Added to $rc"
      fi
    fi
  done
  unset _PATH_EXPORT
fi

# ── Secrets setup ────────────────────────────────────────────────────
if [[ "$SETUP_SECRETS" -eq 1 ]]; then
  echo ""
  echo -e "${BOLD}Setting up API secrets...${RESET}"

  # Build secrets file content
  _secrets=""
  _prompt_for_key() {
    local var_name="$1"
    local display_name="$2"
    local key_value=""
    _ask_hidden "  $display_name API key (Enter to skip): " key_value
    if [[ -n "$key_value" ]]; then
      _secrets="${_secrets}export $var_name=\"$key_value\"\n"
    fi
  }

  if [[ "$UNATTENDED" -eq 1 ]]; then
    # In unattended mode, use env vars directly
    [[ -n "${OCCAM_OPENROUTER_KEY:-}" ]] && _secrets="${_secrets}export OPENROUTER_API_KEY=\"$OCCAM_OPENROUTER_KEY\"\n"
    [[ -n "${OCCAM_DEEPSEEK_KEY:-}" ]]   && _secrets="${_secrets}export DEEPSEEK_API_KEY=\"$OCCAM_DEEPSEEK_KEY\"\n"
    [[ -n "${OCCAM_ANTHROPIC_KEY:-}" ]]  && _secrets="${_secrets}export ANTHROPIC_API_KEY=\"$OCCAM_ANTHROPIC_KEY\"\n"
    [[ -n "${OCCAM_KIMI_KEY:-}" ]]       && _secrets="${_secrets}export KIMI_API_KEY=\"$OCCAM_KIMI_KEY\"\n"
    [[ -n "$ZAI_KEY" ]]                  && _secrets="${_secrets}export Z_AI_API_KEY=\"$ZAI_KEY\"\n"
    [[ -n "${OCCAM_HF_TOKEN:-}" ]]       && _secrets="${_secrets}export HF_TOKEN=\"$OCCAM_HF_TOKEN\"\n"
  else
    # Interactive mode: prompt for each selected provider
    if [[ "$PROVIDERS" == *"openrouter"* ]]; then
      _prompt_for_key "OPENROUTER_API_KEY" "OpenRouter"
    fi
    if [[ "$PROVIDERS" == *"deepseek"* ]]; then
      _prompt_for_key "DEEPSEEK_API_KEY" "DeepSeek"
    fi
    if [[ "$PROVIDERS" == *"anthropic"* ]]; then
      _prompt_for_key "ANTHROPIC_API_KEY" "Anthropic"
    fi
    if [[ "$PROVIDERS" == *"zai"* ]]; then
      _prompt_for_key "Z_AI_API_KEY" "Z.AI"
    fi
    if [[ "$PROVIDERS" == *"kimi"* ]]; then
      _prompt_for_key "KIMI_API_KEY" "Kimi"
    fi
    # Optional keys
    _opt_hf=""
    read -rp "  HuggingFace token (optional, for model downloads): " _opt_hf < /dev/tty
    [[ -n "$_opt_hf" ]] && _secrets="${_secrets}export HF_TOKEN=\"$_opt_hf\"\n"
  fi

  if [[ -n "$_secrets" ]]; then
    # Write secrets file (never overwrite existing — append new vars)
    if [[ -f "$SECRETS_FILE" ]]; then
      # Append only new variables (match active export assignments only —
      # a commented-out '# export VAR=...' must not suppress a real export)
      while IFS= read -r line; do
        if [[ -n "$line" && "$line" == export\ * ]]; then
          _varname="${line#export }"
          _varname="${_varname%%=*}"
          if ! grep -qE "^[[:space:]]*export[[:space:]]+${_varname}=" "$SECRETS_FILE"; then
            printf '%s\n' "$line" >> "$SECRETS_FILE"
          fi
        fi
      done < <(echo -e "$_secrets")
      echo -e "  ${GREEN}✓${RESET} Updated $SECRETS_FILE (new keys appended)"
    else
      echo -e "# Occam's Code — shared API secrets\n# Generated by install.sh\n#\n$_secrets" > "$SECRETS_FILE"
      chmod 600 "$SECRETS_FILE"
      echo -e "  ${GREEN}✓${RESET} Created $SECRETS_FILE (mode 600)"
    fi

    _ensure_profile_sources_env
  else
    echo -e "  ${DIM}No secrets provided (skipped)${RESET}"
  fi

  unset _secrets _varname _opt_hf
fi

# ── Built-in websearch defaults (OpenCode 1.18.16 hosted Exa) ─────────
# OMO 2.2.11 removed the plugin-provided websearch MCP (and its EXA/TAVILY
# API-key handling); OpenCode's built-in `websearch` tool replaces it.
# OPENCODE_ENABLE_EXA=1 registers the hosted Exa search (no API key; no key
# material is sent while EXA_API_KEY stays unset — a non-empty value would
# be appended to the MCP URL as ?exaApiKey=<key>, which the pre-mutation
# guard above refuses). OPENCODE_WEBSEARCH_PROVIDER=exa pins deterministic
# routing — without it the host selects Exa or Parallel by session-ID hash.
# This block
# ALWAYS runs, even when API-secret setup is disabled: these are non-secret
# operational defaults, not credentials. Detection matches only active export
# assignments (commented lines never suppress a real export), existing active
# values are preserved, and no duplicates are written.
echo ""
echo -e "${BOLD}Configuring built-in websearch defaults...${RESET}"
_search_env_added=0
if [[ ! -f "$SECRETS_FILE" ]]; then
  printf "# Occam's Code — shared env\n# Generated by install.sh\n#\nexport OPENCODE_ENABLE_EXA=1\nexport OPENCODE_WEBSEARCH_PROVIDER=exa\n" > "$SECRETS_FILE"
  chmod 600 "$SECRETS_FILE"
  _search_env_added=1
else
  for _search_export in \
    "export OPENCODE_ENABLE_EXA=1" \
    "export OPENCODE_WEBSEARCH_PROVIDER=exa"; do
    _varname="${_search_export#export }"
    _varname="${_varname%%=*}"
    if ! grep -qE "^[[:space:]]*export[[:space:]]+${_varname}=" "$SECRETS_FILE"; then
      printf '%s\n' "$_search_export" >> "$SECRETS_FILE"
      _search_env_added=1
    fi
  done
fi
if [[ "$_search_env_added" -eq 1 ]]; then
  echo -e "  ${GREEN}✓${RESET} OPENCODE_ENABLE_EXA=1 + OPENCODE_WEBSEARCH_PROVIDER=exa persisted in $SECRETS_FILE"
else
  echo -e "  ${DIM}Built-in websearch defaults already active in $SECRETS_FILE (existing values preserved)${RESET}"
fi
_ensure_profile_sources_env
unset _search_env_added _search_export _varname

# ── Done ─────────────────────────────────────────────────────────────
# The strict package/runtime doctor gate above was fatal-on-failure, so
# reaching this banner unambiguously means the core/runtime contract passed.
# Remaining diagnostics (auth, wiki, environment) belong to `oc --doctor`.
echo ""
echo -e "${GREEN}Installation complete — core/runtime contract verified!${RESET}"
echo ""
echo "Next steps:"
[[ "$SETUP_PATH" -eq 1 ]] && echo "  1. Reload your shell: source ~/.profile  (or open a new terminal)"
echo "  2. Run: oc --doctor (auth, wiki, and environment diagnostics)"
echo "  3. Open ~/.agents/wiki/ in Obsidian"
echo "  4. Launch: oc"
echo ""
