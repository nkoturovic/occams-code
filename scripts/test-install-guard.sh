#!/usr/bin/env bash
#
# test-install-guard.sh — hermetic guard tests for scripts/install.sh
#
# Every test runs the installer-under-test inside a scratch sandbox (fake
# HOME + OCCAM_OPENCODE_DIR + TMPDIR) with an opencode 1.18.16 shim and
# scripted bun/npm shims. No network, no real-home access, no real package
# mutation: PM "installs" are shim exit codes, and refusal tests assert the
# sandbox is byte-identical afterwards.
#
# Usage:
#   bash scripts/test-install-guard.sh
#   OCCAM_INSTALLER_UNDER_TEST=/path/to/install.sh bash scripts/test-install-guard.sh
#   (the optional override lets a parent exercise the installed live copy)
#   OCCAM_SKIP_PUBLIC_QWEN=1 — test-only escape hatch for the override above:
#   skips ONLY section 5 (the public-only Qwen preflight assertions, which an
#   installed live copy intentionally cannot satisfy) with a non-failing SKIP
#   line/count. Only the exact value 1 skips; unset or any other value runs
#   the full suite. All generic sections always run.
#
# Exit: 0 when all checks pass, 1 otherwise.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALLER="${OCCAM_INSTALLER_UNDER_TEST:-$REPO_ROOT/scripts/install.sh}"
[[ -f "$INSTALLER" ]] || { echo "installer not found: $INSTALLER" >&2; exit 1; }

BASE_PATH="$PATH"
PASS=0
FAIL=0
SKIP=0
FAILED=()
SANDBOXES=()

cleanup() { ((${#SANDBOXES[@]})) && rm -rf "${SANDBOXES[@]}"; return 0; }
trap cleanup EXIT

ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); FAILED+=("$1"); printf 'FAIL %s\n' "$1"; }
skip() { SKIP=$((SKIP + 1)); printf 'skip %s\n' "$1"; }
check() { # check <name> <expr...> — evaluates the expression as a test
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}

# ── sandbox factory ──────────────────────────────────────────────────
new_sandbox() {
  SBX="$(mktemp -d "${TMPDIR:-/tmp}/install-guard-XXXXXX")"
  SANDBOXES+=("$SBX")
  SBX_HOME="$SBX/home"
  SBX_TARGET="$SBX/opencode"
  SBX_TMP="$SBX/tmp"
  SHIM="$SBX/shim"
  PM_LOG="$SBX/pm.log"
  mkdir -p "$SBX_HOME" "$SBX_TARGET" "$SBX_TMP" "$SHIM"
  : > "$PM_LOG"
  # opencode 1.18.16 shim (version probe + managed-resolution agent list)
  cat > "$SHIM/opencode" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) printf '1.18.16\n' ;;
  agent)     printf 'orchestrator\noracle\nfixer\n' ;;
  debug)     printf 'cache      /nonexistent\n' ;;
esac
exit 0
EOF
  chmod +x "$SHIM/opencode"
  # Pre-create the obsidian-skills directory so the installer skips its
  # network `git clone` in full (non-dry-run) tests.
  mkdir -p "$SBX_HOME/.opencode/skills/obsidian-skills"
}

# write_pm_shim <name> <operational 0|1> <install-exit-code>
write_pm_shim() {
  local name="$1" operational="$2" install_rc="${3:-0}"
  cat > "$SHIM/$name" <<EOF
#!/usr/bin/env bash
echo "$name \$*" >> "$PM_LOG"
if [[ "\${1:-}" == "--version" ]]; then
  [[ "$operational" == "1" ]] && { printf '%s\n' "$name 1.0.0-test"; exit 0; }
  exit 1
fi
exit $install_rc
EOF
  chmod +x "$SHIM/$name"
}

# run_installer [VAR=val ...] -- [installer args ...]
# Captures combined output in $OUT, exit code in $RC. Environment is clean
# (env -i): only PATH/HOME/TMPDIR/TERM/OCCAM_OPENCODE_DIR plus the listed
# assignments reach the installer.
OUT=""
RC=0
run_installer() {
  local envs=() args=() seen=0 a
  for a in "$@"; do
    if [[ "$seen" -eq 0 ]]; then
      [[ "$a" == "--" ]] && { seen=1; continue; }
      envs+=("$a")
    else
      args+=("$a")
    fi
  done
  OUT="$(env -i PATH="$SHIM:$BASE_PATH" HOME="$SBX_HOME" TMPDIR="$SBX_TMP" \
      TERM=dumb OCCAM_OPENCODE_DIR="$SBX_TARGET" "${envs[@]+"${envs[@]}"}" \
      bash "$INSTALLER" --unattended "${args[@]+"${args[@]}"}" 2>&1)" && RC=0 || RC=$?
}

snapshot() {
  # Deterministic metadata snapshot of the sandbox: one sorted row per entry
  # with relative path, entry type, and — for regular files — mode + content
  # hash; for symlinks the target. Detects additions/removals and content,
  # mode, and symlink-target changes. Never prints file contents.
  python3 - "$SBX_HOME" "$SBX_TARGET" <<'PY'
import hashlib
import os
import sys
from pathlib import Path

rows = []
for base in sys.argv[1:]:
    base_path = Path(base)
    for dirpath, dirnames, filenames in os.walk(base_path):
        dirnames.sort()
        for name in sorted(dirnames + filenames):
            path = Path(dirpath) / name
            rel = f"{base_path.name}/{path.relative_to(base_path)}"
            if path.is_symlink():
                rows.append(f"L {rel} -> {os.readlink(path)}")
            elif path.is_dir():
                rows.append(f"D {rel}")
            elif path.is_file():
                digest = hashlib.sha256(path.read_bytes()).hexdigest()
                mode = oct(path.stat().st_mode & 0o777)
                rows.append(f"F {rel} {mode} {digest}")
for row in sorted(rows):
    print(row)
PY
}

assert_unchanged() { # assert_unchanged <prior snapshot> — path-level, non-disclosing
  local before="$1" now
  now="$(snapshot)"
  if [[ "$now" == "$before" ]]; then return 0; fi
  printf 'sandbox drift (paths only):\n' >&2
  diff <(printf '%s\n' "$before") <(printf '%s\n' "$now") \
    | grep -E '^[<>]' | awk '{print $1, $3}' >&2 || true
  return 1
}

dry_run_ok() { # asserts exit 0 and the dry-run banner
  [[ "$RC" -eq 0 ]] && grep -qF "Dry run — no changes made." <<< "$OUT"
}

write_secrets() { # write_secrets <content...>
  mkdir -p "$SBX_HOME/.config/secrets"
  printf '%s\n' "$@" > "$SBX_HOME/.config/secrets/env"
}

# Lock fixtures model the real graph: root oh-my-opencode-slim plus root
# plugin/SDK 1.18.16, and the OMO-managed nested plugin/SDK 1.18.13.
# write_package_lock <omo-version> [nested-plugin-version] [nested-sdk-version]
# A nested version of "-" omits that nested entry entirely.
write_package_lock() {
  local omo="$1" nested_plugin="${2:-1.18.13}" nested_sdk="${3:-1.18.13}"
  local extra=""
  [[ "$nested_plugin" != "-" ]] && \
    extra+=',"node_modules/oh-my-opencode-slim/node_modules/@opencode-ai/plugin":{"version":"'"$nested_plugin"'"}'
  [[ "$nested_sdk" != "-" ]] && \
    extra+=',"node_modules/oh-my-opencode-slim/node_modules/@opencode-ai/sdk":{"version":"'"$nested_sdk"'"}'
  printf '%s\n' \
    '{"lockfileVersion":3,"packages":{' \
    '"node_modules/oh-my-opencode-slim":{"version":"'"$omo"'"},' \
    '"node_modules/@opencode-ai/plugin":{"version":"1.18.16"},' \
    '"node_modules/@opencode-ai/sdk":{"version":"1.18.16"}'"$extra"'}}' \
    > "$SBX_TARGET/package-lock.json"
}

# write_bun_lock <omo-version> [nested-plugin-version] [nested-sdk-version]
# JSONC fixture: comment + trailing commas, like a real bun.lock.
write_bun_lock() {
  local omo="$1" nested_plugin="${2:-1.18.13}" nested_sdk="${3:-1.18.13}"
  local extra=""
  [[ "$nested_plugin" != "-" ]] && extra+=$(printf \
    '    "oh-my-opencode-slim/@opencode-ai/plugin": ["@opencode-ai/plugin@%s", "", {}, "sha512-np"],' \
    "$nested_plugin")
  [[ "$nested_sdk" != "-" ]] && extra+=$(printf \
    '    "oh-my-opencode-slim/@opencode-ai/sdk": ["@opencode-ai/sdk@%s", "", {}, "sha512-ns"],' \
    "$nested_sdk")
  printf '%s\n' \
    '{' \
    '  "lockfileVersion": 1,' \
    '  // test comment' \
    '  "packages": {' \
    '    "oh-my-opencode-slim": ["oh-my-opencode-slim@'"$omo"'", "", {}, "sha512-a"],' \
    '    "@opencode-ai/plugin": ["@opencode-ai/plugin@1.18.16", "", {}, "sha512-b"],' \
    '    "@opencode-ai/sdk": ["@opencode-ai/sdk@1.18.16", "", {}, "sha512-c"],' \
    "$extra" \
    '  },' \
    '}' > "$SBX_TARGET/bun.lock"
}

# ══ 1. Python < 3.10: fatal before any mutation ═══════════════════════
new_sandbox
cat > "$SHIM/python3" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then printf 'Python 3.9.18\n'; exit 0; fi
exit 1  # every -c/heredoc probe fails, simulating a < 3.10 interpreter
EOF
chmod +x "$SHIM/python3"
write_pm_shim bun 1 0
write_pm_shim npm 1 0
BEFORE="$(snapshot)"
run_installer -- --dry-run
check "python<3.10: refuses"            test "$RC" -eq 1
check "python<3.10: message"            grep -qF "python3 >= 3.10" <<< "$OUT"
check "python<3.10: zero mutation"      assert_unchanged "$BEFORE"

# ══ 2. No operational PM: fatal before any mutation ═══════════════════
new_sandbox
write_pm_shim bun 0 0   # present but not operational
write_pm_shim npm 0 0
BEFORE="$(snapshot)"
run_installer -- --dry-run
check "no-PM: refuses"                  test "$RC" -eq 1
check "no-PM: message"                  grep -qF "no operational package manager" <<< "$OUT"
check "no-PM: zero mutation"            assert_unchanged "$BEFORE"

# ══ 3. CLI flag beats env for all six booleans ════════════════════════
new_sandbox
write_pm_shim bun 1 0
write_pm_shim npm 1 0
run_installer OCCAM_INSTALL_OBSIDIAN=1 -- --dry-run --no-obsidian
check "cli>env: --no-obsidian beats OCCAM_INSTALL_OBSIDIAN=1" \
  grep -qE "Obsidian:[[:space:]]+no" <<< "$OUT"
run_installer OCCAM_INSTALL_OBSIDIAN=0 -- --dry-run
check "cli>env: env applies when flag absent (obsidian off)" \
  grep -qE "Obsidian:[[:space:]]+no" <<< "$OUT"
run_installer -- --dry-run
check "cli>env: default obsidian on" \
  grep -qE "Obsidian:[[:space:]]+yes" <<< "$OUT"
run_installer OCCAM_SETUP_CRON=1 -- --dry-run --no-cron
check "cli>env: --no-cron beats OCCAM_SETUP_CRON=1" \
  grep -qE "Cron cleanup:[[:space:]]+no" <<< "$OUT"
run_installer OCCAM_SETUP_CRON=0 -- --dry-run
check "cli>env: env applies when flag absent (cron off)" \
  grep -qE "Cron cleanup:[[:space:]]+no" <<< "$OUT"
run_installer OCCAM_SETUP_PATH=1 -- --dry-run --no-path
check "cli>env: --no-path beats OCCAM_SETUP_PATH=1" \
  grep -qE "PATH setup:[[:space:]]+no" <<< "$OUT"
run_installer OCCAM_INSTALL_DEFUDDLE=1 -- --dry-run --no-defuddle
check "cli>env: --no-defuddle beats OCCAM_INSTALL_DEFUDDLE=1" \
  grep -qE "defuddle:[[:space:]]+no" <<< "$OUT"
run_installer OCCAM_INSTALL_AGENT_BROWSER=1 -- --dry-run --no-agent-browser
check "cli>env: --no-agent-browser beats OCCAM_INSTALL_AGENT_BROWSER=1" \
  grep -qE "agent-browser:[[:space:]]+no" <<< "$OUT"
run_installer OCCAM_ENABLE_ZAI_MCPS=0 OCCAM_ZAI_API_KEY=dummy -- --dry-run --enable-zai
check "cli>env: --enable-zai beats OCCAM_ENABLE_ZAI_MCPS=0" \
  grep -qE "Z.AI MCPs:[[:space:]]+enabled" <<< "$OUT"
run_installer OCCAM_ENABLE_ZAI_MCPS=1 OCCAM_ZAI_API_KEY=dummy -- --dry-run
check "cli>env: env applies when flag absent (zai on)" \
  grep -qE "Z.AI MCPs:[[:space:]]+enabled" <<< "$OUT"
run_installer OCCAM_SETUP_SECRETS=0 -- --dry-run
check "cli>env: SETUP_SECRETS env policy unchanged" \
  grep -qE "Secrets setup:[[:space:]]+no" <<< "$OUT"

# ══ 4. Secrets grammar matrix (sentinel non-disclosure) ═══════════════
SENT="GUARD_SENTINEL_7x4q"
secret_case() { # secret_case <name> <expect-rc> [line ...]
  local name="$1" want_rc="$2"; shift 2
  new_sandbox
  write_pm_shim bun 1 0
  write_pm_shim npm 1 0
  if [[ "$#" -gt 0 ]]; then write_secrets "$@"; fi
  local before; before="$(snapshot)"
  run_installer -- --dry-run
  if [[ "$want_rc" -eq 0 ]]; then
    check "secrets[$name]: accepted" dry_run_ok
  else
    check "secrets[$name]: refuses" test "$RC" -eq 1
    check "secrets[$name]: zero mutation" assert_unchanged "$before"
  fi
  check "secrets[$name]: sentinel undisclosed" \
    test "$(grep -c "$SENT" <<< "$OUT" || true)" = "0"
}

secret_case "absent" 0
secret_case "comment" 0 "# export EXA_API_KEY=\"$SENT\""
secret_case "blank" 0 'export EXA_API_KEY='
secret_case "quoted-blank" 0 'export EXA_API_KEY=""'
secret_case "squoted-blank" 0 "export EXA_API_KEY=''"
secret_case "trailing-comment-blank" 0 'export EXA_API_KEY= # none'
secret_case "non-empty" 1 "export EXA_API_KEY=\"$SENT\""
secret_case "bare-non-empty" 1 "export EXA_API_KEY=$SENT"
secret_case "value-trailing-comment" 1 "export EXA_API_KEY=\"$SENT\" # note"
secret_case "duplicates-blank" 0 'export EXA_API_KEY=' 'export EXA_API_KEY=""'
secret_case "duplicates-blank-then-key" 1 'export EXA_API_KEY=' "export EXA_API_KEY=\"$SENT\""
secret_case "duplicates-key-twice" 1 "export EXA_API_KEY=$SENT" "export EXA_API_KEY=$SENT"
secret_case "unsupported-compound" 1 "EXA_API_KEY=$SENT echo hi"
secret_case "unsupported-spaced" 1 "export EXA_API_KEY = $SENT"
secret_case "unsupported-expansion-ref" 1 'echo "$EXA_API_KEY"'

new_sandbox   # inherited environment key (no file)
write_pm_shim bun 1 0
write_pm_shim npm 1 0
BEFORE="$(snapshot)"
run_installer "EXA_API_KEY=$SENT" -- --dry-run
check "secrets[inherited-env]: refuses" test "$RC" -eq 1
check "secrets[inherited-env]: unset message" \
  grep -qF "unset EXA_API_KEY" <<< "$OUT"
check "secrets[inherited-env]: sentinel undisclosed" \
  test "$(grep -c "$SENT" <<< "$OUT" || true)" = "0"
check "secrets[inherited-env]: zero mutation" assert_unchanged "$BEFORE"

# ══ 5. Qwen preflight: public pass / non-public drift refusal ═════════
# Test-only escape hatch: OCCAM_SKIP_PUBLIC_QWEN=1 skips ONLY this section's
# public Qwen assertions (4 checks) — e.g. when OCCAM_INSTALLER_UNDER_TEST
# points at an installed live copy this public-only preflight cannot satisfy.
# Only the exact value 1 skips; default behavior runs every assertion.
if [[ "${OCCAM_SKIP_PUBLIC_QWEN:-}" == "1" ]]; then
  skip "section 5: public Qwen preflight assertions (4 checks skipped; OCCAM_SKIP_PUBLIC_QWEN=1)"
else
new_sandbox
write_pm_shim bun 1 0
write_pm_shim npm 1 0
cp "$REPO_ROOT/config/opencode.json" "$SBX_TARGET/opencode.json"
cp "$REPO_ROOT/config/oh-my-opencode-slim.json" "$SBX_TARGET/oh-my-opencode-slim.json"
cp "$REPO_ROOT/config/model-profile.jsonc" "$SBX_TARGET/model-profile.jsonc"
run_installer -- --dry-run --preset qwen
check "qwen public layout: accepted" dry_run_ok

new_sandbox
write_pm_shim bun 1 0
write_pm_shim npm 1 0
cp "$REPO_ROOT/config/opencode.json" "$SBX_TARGET/opencode.json"
cp "$REPO_ROOT/config/model-profile.jsonc" "$SBX_TARGET/model-profile.jsonc"
# Generic non-public lead drift derived from the public fixture: flip the
# public oracle variant. No private layout is named or reconstructed.
jq '.presets.qwen.oracle.variant = "high"' \
  "$REPO_ROOT/config/oh-my-opencode-slim.json" > "$SBX_TARGET/oh-my-opencode-slim.json"
BEFORE="$(snapshot)"
run_installer -- --dry-run --preset qwen
check "qwen non-public drift: refuses" test "$RC" -eq 1
check "qwen non-public drift: public-only message" \
  grep -qF "public qwen lead layout only" <<< "$OUT"
check "qwen non-public drift: zero mutation" assert_unchanged "$BEFORE"
fi

# ══ 6. PM preflight from lock ownership ═══════════════════════════════
pm_case() { # pm_case <name> <locks> <bun-op> <npm-op> <want-rc> [want-pm]
  local name="$1" locks="$2" bun_op="$3" npm_op="$4" want_rc="$5" want_pm="${6:-}"
  new_sandbox
  write_pm_shim bun "$bun_op" 0
  write_pm_shim npm "$npm_op" 0
  case "$locks" in
    npm)        write_package_lock 2.2.11 ;;
    bun)        write_bun_lock 2.2.11 ;;
    both-exact) write_package_lock 2.2.11; write_bun_lock 2.2.11 ;;
    both-stale) write_package_lock 2.2.11; write_bun_lock 2.2.8 ;;
    both-npm-nested-stale)
      write_package_lock 2.2.11 1.18.12; write_bun_lock 2.2.11 ;;
    both-npm-nested-missing)
      write_package_lock 2.2.11 1.18.13 -; write_bun_lock 2.2.11 ;;
    both-bun-nested-stale)
      write_package_lock 2.2.11; write_bun_lock 2.2.11 1.18.12 ;;
    both-bun-nested-missing)
      write_package_lock 2.2.11; write_bun_lock 2.2.11 1.18.13 - ;;
  esac
  local before; before="$(snapshot)"
  run_installer -- --dry-run
  if [[ "$want_rc" -eq 0 ]]; then
    check "pm[$name]: accepted" dry_run_ok
    [[ -n "$want_pm" ]] && check "pm[$name]: selects $want_pm" \
      grep -qE "Package manager:[[:space:]]+$want_pm " <<< "$OUT"
    return 0
  fi
  check "pm[$name]: refuses" test "$RC" -eq 1
  check "pm[$name]: zero mutation" assert_unchanged "$before"
}

pm_case "npm-only"        npm        1 1 0 npm
pm_case "bun-only"        bun        1 1 0 bun
pm_case "no-lock"         none       1 1 0 bun
pm_case "no-lock-bun-off" none       0 1 0 npm
pm_case "both-exact"      both-exact 1 1 0 bun
pm_case "both-stale"      both-stale 1 1 1
check "pm[both-stale]: upkeep guidance" \
  grep -qF "Ambiguous dual-lock state" <<< "$OUT"
pm_case "both-npm-nested-stale"   both-npm-nested-stale   1 1 1
pm_case "both-npm-nested-missing" both-npm-nested-missing 1 1 1
pm_case "both-bun-nested-stale"   both-bun-nested-stale   1 1 1
pm_case "both-bun-nested-missing" both-bun-nested-missing 1 1 1
check "pm[nested-negative]: upkeep guidance" \
  grep -qF "Ambiguous dual-lock state" <<< "$OUT"
pm_case "npm-owner-broken" npm       1 0 1
check "pm[npm-owner-broken]: ownership message" \
  grep -qF "owns the existing lock" <<< "$OUT"

# ══ 7. Selected-PM mutating failure: no cross-PM fallback ═════════════
new_sandbox
write_pm_shim bun 1 1   # operational, install fails
write_pm_shim npm 1 0   # operational, would succeed — must never be called
run_installer --        # full run (no --dry-run)
check "pm-fail[bun]: stops" test "$RC" -eq 1
check "pm-fail[bun]: bun attempted" grep -qF "bun add" "$PM_LOG"
check "pm-fail[bun]: npm never called" test "$(grep -c '^npm ' "$PM_LOG" || true)" = "0"
check "pm-fail[bun]: no-fallback message" grep -qF "No fallback was attempted" <<< "$OUT"
check "pm-fail[bun]: no lock created" \
  test ! -e "$SBX_TARGET/package-lock.json" -a ! -e "$SBX_TARGET/bun.lock"

new_sandbox
write_package_lock 2.2.11
cp "$SBX_TARGET/package-lock.json" "$SBX/package-lock.ref"
write_pm_shim bun 1 0   # operational, would succeed — must never be called
write_pm_shim npm 1 1   # owner, install fails
run_installer --
check "pm-fail[npm-owner]: stops" test "$RC" -eq 1
check "pm-fail[npm-owner]: npm attempted" grep -qF "npm install" "$PM_LOG"
check "pm-fail[npm-owner]: bun never called" test "$(grep -c '^bun ' "$PM_LOG" || true)" = "0"
check "pm-fail[npm-owner]: pre-existing lock byte-identical" \
  cmp -s "$SBX_TARGET/package-lock.json" "$SBX/package-lock.ref"
check "pm-fail[npm-owner]: no bun.lock created" test ! -e "$SBX_TARGET/bun.lock"

# ══ 8. No GNU-only sed -i in the installer ════════════════════════════
check "portable sed: no GNU-only 'sed -i' usage" \
  test -z "$(grep -nE '^[[:space:]]*sed[[:space:]]+-i' "$INSTALLER" || true)"

# ══ summary ═══════════════════════════════════════════════════════════
echo ""
echo "passed: $PASS, failed: $FAIL, skipped: $SKIP"
if [[ "$FAIL" -gt 0 ]]; then
  printf 'failed: %s\n' "${FAILED[@]}"
  exit 1
fi
exit 0
