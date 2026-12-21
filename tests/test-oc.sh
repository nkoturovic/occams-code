#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" XDG_DATA_HOME="$TMP/home/.local/share"
export OPENCODE_CONFIG_DIR="$XDG_CONFIG_HOME/opencode" BIN_DIR="$HOME/.local/bin" TRACE="$TMP/trace.log"
MOCK_BIN="$TMP/mock-bin"
mkdir -p "$HOME/.agents" "$XDG_CONFIG_HOME/secrets" "$XDG_DATA_HOME/opencode" "$MOCK_BIN"
touch "$HOME/.agents/AGENTS.md" "$XDG_DATA_HOME/opencode/opencode.db"
chmod 600 "$XDG_DATA_HOME/opencode/opencode.db"

cat > "$MOCK_BIN/opencode" <<'EOF'
#!/usr/bin/env bash
printf 'ARGS:%s|PRESET:%s|DISABLE:%s|SEC:%s|KEEP:%s|META2:%s|HF:%s|ATP:%s|DQUOT:%s|SQUOT:%s|UNQ:%s|HASH:%s|TAB:%s|ESC:%s|BAD1:%s|BAD2:%s|GEM:%s|GGAI:%s|ZHIPU:%s\n' \
  "$*" "${OH_MY_OPENCODE_SLIM_PRESET:-}" "${OH_MY_OPENCODE_SLIM_DISABLE:-}" \
  "${TEST_SECRET:-}" "${TEST_KEEP:-}" "${META_MODEL_API_KEY:-}" "${HF_TOKEN:-}" "${ALIBABA_TOKEN_PLAN_API_KEY:-}" \
  "${TEST_DQUOT:-}" "${TEST_SQUOT:-}" "${TEST_UNQ:-}" "${TEST_HASH:-}" "${TEST_TAB:-}" "${TEST_ESC:-}" \
  "${TEST_BAD1:-}" "${TEST_BAD2:-}" "${GEMINI_API_KEY:-}" "${GOOGLE_GENERATIVE_AI_API_KEY:-}" "${ZHIPU_API_KEY:-}" >> "$TRACE"
[[ "${1:-}" == "--version" ]] && { echo "opencode v2.6.6"; exit 0; }
[[ "${1:-}" == "service" && "${2:-}" == "status" ]] && { echo "stopped"; exit 0; }
if [[ "${1:-}" == "debug" && "${2:-}" == "agents" && "${3:-}" == "--standalone" ]]; then
  echo '[{"id":"orchestrator"},{"id":"oracle"},{"id":"explorer"},{"id":"fixer"},{"id":"designer"}]'
fi
if [[ "${1:-}" == "models" && "${2:-}" == "--standalone" ]]; then
  printf 'openai/gpt-6.3-astra\ndeepseek/deepseek-flash\nalibaba-token-plan/qwen4-max\nanthropic/claude-opus-5-6\n'
fi
EOF
chmod +x "$MOCK_BIN/opencode"
export PATH="$MOCK_BIN:$BIN_DIR:$PATH"

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { pass=$((pass + 1)); echo "ok $pass - $*"; }

# 1. install.sh --dry-run, install (symlink-only), idempotency, --copy rejected, and --migrate-v1
"$REPO_DIR/install.sh" oc --dry-run >/dev/null
[[ ! -e "$OPENCODE_CONFIG_DIR/opencode.jsonc" ]] || fail "dry-run wrote config"
"$REPO_DIR/install.sh" oc >/dev/null
[[ -L "$BIN_DIR/oc" && -x "$BIN_DIR/oc" ]] || fail "BIN_DIR/oc not installed"
[[ "$(readlink "$BIN_DIR/oc")" == "$REPO_DIR/bin/oc" ]] || fail "BIN_DIR/oc symlink target wrong: $(readlink "$BIN_DIR/oc")"
[[ -L "$OPENCODE_CONFIG_DIR/AGENTS.md" && "$(readlink "$OPENCODE_CONFIG_DIR/AGENTS.md")" == "$REPO_DIR/config/opencode/AGENTS.md" ]] || fail "AGENTS.md not linked to config/opencode/AGENTS.md"
[[ ! -e "$OPENCODE_CONFIG_DIR/commands" ]] || fail "install.sh should not create commands/"
rc=0; "$REPO_DIR/install.sh" --copy >/dev/null 2>&1 || rc=$?
[[ "$rc" -eq 2 ]] || fail "install.sh --copy should be rejected with exit 2 (got $rc)"
echo "// keep-me" >> "$OPENCODE_CONFIG_DIR/opencode.jsonc"
"$REPO_DIR/install.sh" --oc >/dev/null
grep -q "// keep-me" "$OPENCODE_CONFIG_DIR/opencode.jsonc" || fail "re-install overwrote config"
echo '{}' > "$OPENCODE_CONFIG_DIR/opencode.json"
"$REPO_DIR/install.sh" oc --migrate-v1 >/dev/null
[[ ! -e "$OPENCODE_CONFIG_DIR/opencode.json" ]] || fail "migrate-v1 left opencode.json"
ok "install.sh dry-run, symlink-only layout, idempotency, --copy rejected, and --migrate-v1"

# 2. oc --help, --version, and presets
help_out="$(oc --help)"
grep -q "oc presets" <<<"$help_out" || fail "oc --help missing presets"
grep -q "oc --go" <<<"$help_out" || fail "oc --help missing --go"
[[ "$(oc --version)" == "oc 3.0.1" ]] || fail "oc --version mismatch: $(oc --version)"
out="$(env -i PATH="$PATH" HOME="$HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" XDG_DATA_HOME="$XDG_DATA_HOME" OPENCODE_CONFIG_DIR="$OPENCODE_CONFIG_DIR" oc presets)"
for p in frontier plans deepseek openrouter api-max; do
  grep -q "$p" <<<"$out" || fail "missing preset $p in: $out"
done
grep -q '^\* frontier' <<<"$out" || fail "frontier not active default: $out"
grep -q 'REVIEW' <<<"$out" || fail "oc presets missing REVIEW column: $out"
grep -Eq '^\* frontier.*! \(\+2\).*cross$' <<<"$out" || fail "oc presets missing unready ! mark: $out"
grep -Eq '^\* frontier.*cross$' <<<"$out" || fail "frontier should show cross review: $out"
grep -Eq '^  deepseek.*same!$' <<<"$out" || fail "deepseek should show same! review: $out"
out_env="$(env -i PATH="$PATH" HOME="$HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" XDG_DATA_HOME="$XDG_DATA_HOME" OPENCODE_CONFIG_DIR="$OPENCODE_CONFIG_DIR" OPENAI_API_KEY=sk-test DEEPSEEK_API_KEY=sk-ds oc presets)"
grep -Eq '^\* frontier.*openai/gpt-6\.3-astra#high \(api\) \(\+2\).*deepseek/deepseek-flash#high \(api\) \(\+2\).*cross$' <<<"$out_env" || fail "oc presets did not resolve ready fallback with billing tags: $out_env"
! grep -Fq 'api$' <<<"$out_env" || fail "oc presets should never emit api$: $out_env"
ok "oc --help, --version (3.0.1), and 5 starter presets (with billing tags, ! mark, REVIEW)"

# 3. oc use <valid> preserves comments/nested keys; <invalid> fails without modifying
oc use plans >/dev/null
grep -q '"preset": "plans"' "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc" || fail "preset not updated"
grep -q 'upstream PR #2055' "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc" || fail "comment lost"
grep -q '"default_preset": "default"' "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc" || fail "nested key altered"
before="$(sha256sum "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc")"
! oc use nonexistent 2>/dev/null || fail "invalid preset succeeded"
[[ "$before" == "$(sha256sum "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc")" ]] || fail "invalid preset mutated file"
ok "oc use valid (preserves comments) and invalid (atomic no-op)"

# 4. Secrets env parsing (no injection, inline # comments, quotes, export\t, caller precedence) + oc -p plans
cat > "$XDG_CONFIG_HOME/secrets/env" <<EOF
# comment
export TEST_SECRET="from-file"
TEST_KEEP=from-file
INJECT=\$(touch "$TMP/pwned")
export TEST_DQUOT="double-val" # inline comment with "quotes"
export TEST_SQUOT='single-val'   # inline comment
export TEST_UNQ=unquoted-val  # inline comment
export TEST_HASH="bar#baz" # trailing comment
export TEST_ESC="a\\"b\\\\c" # escaped chars
export TEST_BAD1="unclosed
export TEST_BAD2="ok" trailing-garbage
EOF
printf 'export\tTEST_TAB="tab-val" # tab after export\n' >> "$XDG_CONFIG_HOME/secrets/env"
chmod 600 "$XDG_CONFIG_HOME/secrets/env"
: > "$TRACE"
TEST_KEEP=from-caller oc -p plans
[[ ! -e "$TMP/pwned" ]] || fail "command substitution executed"
grep -Fq 'ARGS:--standalone|PRESET:plans|DISABLE:|SEC:from-file|KEEP:from-caller|' "$TRACE" || fail "bad trace: $(cat "$TRACE")"
grep -Fq '|DQUOT:double-val|SQUOT:single-val|UNQ:unquoted-val|HASH:bar#baz|TAB:tab-val|ESC:a"b\c|BAD1:|BAD2:|' "$TRACE" || fail "bad secrets parse trace: $(cat "$TRACE")"
ok "oc -p plans + safe secrets parsing (inline comments, quotes, export+tab)"

# 5. oc run -p plans places --standalone AFTER run
: > "$TRACE"
oc run -p plans "hi"
grep -q '^ARGS:run --standalone hi|PRESET:plans|' "$TRACE" || fail "bad run trace: $(cat "$TRACE")"
ok "oc run -p plans places --standalone after run"

# 6. oc --solo, --solo -p, unknown -p, and --server conflict
: > "$TRACE"
oc --solo
grep -q '^ARGS:--standalone|PRESET:|DISABLE:1|' "$TRACE" || fail "bad solo trace: $(cat "$TRACE")"
: > "$TRACE"
rc=0; oc --solo --server http://127.0.0.1:4096 2>/dev/null || rc=$?
[[ "$rc" -eq 2 && ! -s "$TRACE" ]] || fail "--solo --server should exit 2 without exec (rc=$rc)"
rc=0; oc --solo -p plans 2>/dev/null || rc=$?
[[ "$rc" -eq 2 && ! -s "$TRACE" ]] || fail "--solo -p plans should exit 2 without exec (rc=$rc)"
rc=0; oc -p nonexistent-preset 2>/dev/null || rc=$?
[[ "$rc" -eq 2 && ! -s "$TRACE" ]] || fail "unknown -p preset should exit 2 without exec (rc=$rc)"
ok "oc --solo, --solo -p, unknown -p, and --server conflict guards"

# 7. Subcommand --standalone handling (local-only vs 2-level, global flags, --completions=)
: > "$TRACE"
oc service status
oc acp
oc debug paths
oc plugin add foo
oc debug agents >/dev/null
oc --log-level=debug service status
oc --log-level=debug debug paths
oc --wizard service status
oc debug --print-logs agents >/dev/null
oc --log-level=debug debug --print-logs config >/dev/null
oc --completions=bash
grep -q '^ARGS:service status|' "$TRACE" || fail "service status injected --standalone"
grep -q '^ARGS:acp|' "$TRACE" || fail "acp injected --standalone (unsupported in opencode v2.6.6)"
grep -q '^ARGS:debug paths|' "$TRACE" || fail "debug paths injected --standalone"
grep -q '^ARGS:plugin add foo|' "$TRACE" || fail "plugin add injected --standalone"
grep -q '^ARGS:debug agents --standalone|' "$TRACE" || fail "debug agents missing --standalone"
grep -q '^ARGS:--log-level=debug service status|' "$TRACE" || fail "--log-level=debug service status injected --standalone"
grep -q '^ARGS:--log-level=debug debug paths|' "$TRACE" || fail "--log-level=debug debug paths injected --standalone"
grep -q '^ARGS:--wizard service status|' "$TRACE" || fail "--wizard service status injected --standalone"
grep -q '^ARGS:debug --print-logs agents --standalone|' "$TRACE" || fail "debug --print-logs agents misplaced --standalone"
grep -q '^ARGS:--log-level=debug debug --print-logs config --standalone|' "$TRACE" || fail "--log-level=debug debug --print-logs config misplaced --standalone"
grep -q '^ARGS:--completions=bash|' "$TRACE" || fail "--completions=bash injected --standalone"
ok "subcommand --standalone placement + global flags + --completions="

# 8. oc doctor passes cleanly, checks auth.json permissions, and warns on legacy .json coexistence
touch "$XDG_DATA_HOME/opencode/auth.json"
chmod 600 "$XDG_DATA_HOME/opencode/auth.json"
doc_ok="$(oc doctor)"
grep -q 'Summary: 0 failed, 0 warnings' <<<"$doc_ok" || fail "oc doctor failed: $doc_ok"
grep -q '\[ok\] .*auth\.json mode 0600' <<<"$doc_ok" || fail "oc doctor missed auth.json ok: $doc_ok"
chmod 644 "$XDG_DATA_HOME/opencode/auth.json"
doc_auth_warn="$(oc doctor)"
grep -q '\[warn\] .*auth\.json mode 0644' <<<"$doc_auth_warn" || fail "oc doctor missed auth.json perm warning: $doc_auth_warn"
chmod 600 "$XDG_DATA_HOME/opencode/auth.json"
echo '{}' > "$OPENCODE_CONFIG_DIR/opencode.json"
doc_warn="$(oc doctor)"
grep -q '\[warn\] legacy .*opencode\.json' <<<"$doc_warn" || fail "oc doctor missed legacy warning: $doc_warn"
ok "oc doctor healthy + auth.json perms + legacy conflict warning"

# 9. Cross-harness env var alias derivation
: > "$TRACE"
env -u META_MODEL_API_KEY -u HF_TOKEN -u GEMINI_API_KEY -u GOOGLE_GENERATIVE_AI_API_KEY -u GOOGLE_API_KEY -u Z_AI_API_KEY -u ZAI_API_KEY -u ZHIPU_API_KEY \
  META_API_KEY=meta-val HUGGINGFACE_API_KEY=hf-val QWEN_TOKEN_PLAN_API_KEY=qwen-val ALIBABA_TOKEN_PLAN_API_KEY=explicit-atp \
  GOOGLE_API_KEY=g-only ZAI_API_KEY=zai-only oc
grep -Fq '|META2:meta-val|HF:hf-val|ATP:explicit-atp|' "$TRACE" || fail "bad alias trace: $(cat "$TRACE")"
grep -Fq '|GEM:g-only|GGAI:g-only|ZHIPU:zai-only' "$TRACE" || fail "bad transitive alias trace: $(cat "$TRACE")"
ok "cross-harness env var alias derivation (incl. transitive GOOGLE_API_KEY)"

# 10. install.sh PATH auto-detection, dangling config symlink preservation, and --migrate-v1 on broken symlink
AUTO_CFG="$TMP/auto-cfg" AUTO_BIN="$TMP/auto-bin" AUTO_OCT="$TMP/auto-oct"
ISO_PATH="$TMP/iso-path"
mkdir -p "$ISO_PATH"
for tool in python3 bash dirname mkdir chmod ln cp mv rm date cmp; do
  if p="$(command -v "$tool")"; then ln -s "$p" "$ISO_PATH/$tool"; fi
done
# No opencode or octet on isolated PATH -> must fail with clear message
rc=0; no_cli_iso="$(PATH="$ISO_PATH" OPENCODE_CONFIG_DIR="$AUTO_CFG" OCT_CONFIG_DIR="$AUTO_OCT" BIN_DIR="$AUTO_BIN" "$REPO_DIR/install.sh" 2>&1)" || rc=$?
[[ "$rc" -eq 1 ]] && grep -q 'neither opencode nor octet' <<<"$no_cli_iso" || fail "isolated no-CLI check failed (rc=$rc): $no_cli_iso"
# Isolate PATH to opencode only -> auto-installs oc, not oct
ln -s "$MOCK_BIN/opencode" "$ISO_PATH/opencode"
PATH="$ISO_PATH" OPENCODE_CONFIG_DIR="$AUTO_CFG" OCT_CONFIG_DIR="$AUTO_OCT" BIN_DIR="$AUTO_BIN" "$REPO_DIR/install.sh" >/dev/null
[[ -L "$AUTO_BIN/oc" && ! -e "$AUTO_BIN/oct" ]] || fail "auto-detect with only opencode should install oc only"

ln -s /nonexistent/legacy-target "$AUTO_CFG/opencode.json"
mv "$AUTO_CFG/opencode.jsonc" "$TMP/saved-oc.jsonc"
ln -s /nonexistent/dangling-oc "$AUTO_CFG/opencode.jsonc"
keep_out="$(OPENCODE_CONFIG_DIR="$AUTO_CFG" BIN_DIR="$AUTO_BIN" "$REPO_DIR/install.sh" oc)"
grep -q '\[keep\].*opencode\.jsonc' <<<"$keep_out" || fail "install.sh should keep dangling config symlink: $keep_out"
[[ -L "$AUTO_CFG/opencode.jsonc" ]] || fail "install.sh overwrote dangling config symlink"
rm -f "$AUTO_CFG/opencode.jsonc"
mv "$TMP/saved-oc.jsonc" "$AUTO_CFG/opencode.jsonc"
dry_out="$(OPENCODE_CONFIG_DIR="$AUTO_CFG" BIN_DIR="$AUTO_BIN" "$REPO_DIR/install.sh" oc --migrate-v1 --dry-run)"
grep -q '^(dry-run) \[migrate\]' <<<"$dry_out" || fail "dry-run migrate missing (dry-run) prefix: $dry_out"
[[ -L "$AUTO_CFG/opencode.json" ]] || fail "dry-run actually moved broken symlink"
OPENCODE_CONFIG_DIR="$AUTO_CFG" BIN_DIR="$AUTO_BIN" "$REPO_DIR/install.sh" oc --migrate-v1 >/dev/null
[[ ! -L "$AUTO_CFG/opencode.json" && ! -e "$AUTO_CFG/opencode.json" ]] || fail "migrate-v1 failed to move broken symlink"

# Conflict safety: differing regular file backed up (and dry-run zero writes), identical file silently linked, directory rejected
CONF_CFG="$TMP/conf-oc-cfg" CONF_BIN="$TMP/conf-oc-bin"
mkdir -p "$CONF_CFG" "$CONF_BIN"
printf 'custom-agents-content\n' > "$CONF_CFG/AGENTS.md"
cp "$REPO_DIR/bin/oc" "$CONF_BIN/oc"
dry_bak="$(OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc --dry-run)"
grep -q '(dry-run) \[backup\]' <<<"$dry_bak" || fail "dry-run missed backup preview: $dry_bak"
[[ ! -L "$CONF_CFG/AGENTS.md" && -f "$CONF_CFG/AGENTS.md" ]] || fail "dry-run mutated differing AGENTS.md"
[[ ! -L "$CONF_BIN/oc" && -f "$CONF_BIN/oc" ]] || fail "dry-run mutated identical oc"
compgen -G "$CONF_CFG/AGENTS.md.bak.*" >/dev/null && fail "dry-run created backup file"
OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc >/dev/null
[[ -L "$CONF_CFG/AGENTS.md" && "$(readlink "$CONF_CFG/AGENTS.md")" == "$REPO_DIR/config/opencode/AGENTS.md" ]] || fail "differing AGENTS.md not replaced by symlink"
bak_list=("$CONF_CFG"/AGENTS.md.bak.*)
[[ "${#bak_list[@]}" -eq 1 && "$(cat "${bak_list[0]}")" == "custom-agents-content" ]] || fail "differing AGENTS.md backup missing or corrupted"
[[ -L "$CONF_BIN/oc" && "$(readlink "$CONF_BIN/oc")" == "$REPO_DIR/bin/oc" ]] || fail "identical oc not replaced by symlink"
compgen -G "$CONF_BIN/oc.bak.*" >/dev/null && fail "identical regular file should not produce backup"

# Existing directory at link or starter-config destination must fail cleanly with zero nested link
rm -f "$CONF_CFG/AGENTS.md"
mkdir "$CONF_CFG/AGENTS.md"
rc=0; dir_err="$(OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc 2>&1)" || rc=$?
[[ "$rc" -ne 0 && ! -e "$CONF_CFG/AGENTS.md/AGENTS.md" ]] && grep -q 'is a directory' <<<"$dir_err" || fail "install.sh oc failed to reject AGENTS.md dir (rc=$rc): $dir_err"
rmdir "$CONF_CFG/AGENTS.md"
mkfifo "$CONF_CFG/AGENTS.md"
rc=0; dry_link_fifo="$(OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc --dry-run 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_CFG/AGENTS.md" ]] && grep -q 'not a regular file' <<<"$dry_link_fifo" || fail "install.sh oc --dry-run failed to reject AGENTS.md FIFO (rc=$rc): $dry_link_fifo"
rc=0; link_fifo_err="$(OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_CFG/AGENTS.md" ]] && grep -q 'not a regular file' <<<"$link_fifo_err" || fail "install.sh oc failed to reject AGENTS.md FIFO (rc=$rc): $link_fifo_err"
rm -f "$CONF_CFG/AGENTS.md"
rm -f "$CONF_CFG/opencode.jsonc"
mkdir "$CONF_CFG/opencode.jsonc"
rc=0; cfg_dir_err="$(OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc 2>&1)" || rc=$?
[[ "$rc" -ne 0 ]] && grep -q 'is a directory' <<<"$cfg_dir_err" || fail "install.sh oc failed to reject opencode.jsonc dir (rc=$rc): $cfg_dir_err"
rmdir "$CONF_CFG/opencode.jsonc"
rm -f "$CONF_CFG/AGENTS.md"
mkfifo "$CONF_CFG/opencode.jsonc"
rc=0; dry_cfg_fifo="$(OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc --dry-run 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_CFG/opencode.jsonc" && ! -e "$CONF_CFG/AGENTS.md" && ! -L "$CONF_CFG/AGENTS.md" ]] && grep -q 'not a regular file' <<<"$dry_cfg_fifo" || fail "install.sh oc --dry-run failed to reject opencode.jsonc FIFO (rc=$rc): $dry_cfg_fifo"
rc=0; cfg_fifo_err="$(OPENCODE_CONFIG_DIR="$CONF_CFG" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oc 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_CFG/opencode.jsonc" ]] && grep -q 'not a regular file' <<<"$cfg_fifo_err" || fail "install.sh oc failed to reject opencode.jsonc FIFO (rc=$rc): $cfg_fifo_err"
rm -f "$CONF_CFG/opencode.jsonc"
ok "install.sh PATH auto-detect, dangling symlink preservation, conflict safety, and --migrate-v1"

# 11. oc use symlink-safe atomic write + null preset / null presets JSON edge cases
SYM_CFG="$TMP/sym-cfg" SYM_REAL="$TMP/sym-real"
mkdir -p "$SYM_CFG" "$SYM_REAL"
printf '{"preset": "balanced", "presets": {"balanced": {}, "openai": {}}}\n' > "$SYM_REAL/slim.jsonc"
chmod 600 "$SYM_REAL/slim.jsonc"
ln -s "$SYM_REAL/slim.jsonc" "$SYM_CFG/oh-my-opencode-slim.jsonc"
OPENCODE_CONFIG_DIR="$SYM_CFG" oc use openai >/dev/null
[[ -L "$SYM_CFG/oh-my-opencode-slim.jsonc" ]] || fail "oc use replaced symlink instead of updating target"
grep -q '"preset": "openai"' "$SYM_REAL/slim.jsonc" || fail "oc use did not update symlink target"
[[ "$(stat -c '%a' "$SYM_REAL/slim.jsonc")" == "600" ]] || fail "oc use did not preserve target permissions"

NULL_CFG="$TMP/null-cfg"
mkdir -p "$NULL_CFG"
printf '{"preset": null, "presets": {"a": {}}}\n' > "$NULL_CFG/oh-my-opencode-slim.jsonc"
OPENCODE_CONFIG_DIR="$NULL_CFG" oc use a >/dev/null
grep -q '"preset": "a"' "$NULL_CFG/oh-my-opencode-slim.jsonc" || fail "oc use failed to replace null preset"
[[ "$(grep -o '"preset"' "$NULL_CFG/oh-my-opencode-slim.jsonc" | wc -l)" -eq 1 ]] || fail "oc use duplicated preset key"

NULL_PRESETS_CFG="$TMP/null-presets-cfg"
mkdir -p "$NULL_PRESETS_CFG"
printf '{"preset": "a", "presets": null}\n' > "$NULL_PRESETS_CFG/oh-my-opencode-slim.jsonc"
! OPENCODE_CONFIG_DIR="$NULL_PRESETS_CFG" oc use a 2>/dev/null || fail "oc use should fail cleanly when presets is null"
ok "oc use symlink-safe atomic write + null JSON edge cases"

# 12. --go / -q bypass, non-TTY direct launch, lazy curses check, and TUI gate
rm -f "$OPENCODE_CONFIG_DIR/opencode.json"
: > "$TRACE"
oc --go
oc -q
oc --go --auto
oc run -q "hi"
oc -- -q
oc
grep -q '^ARGS:--standalone|PRESET:|DISABLE:|' "$TRACE" || fail "--go/-q/non-TTY bare oc failed: $(cat "$TRACE")"
grep -q '^ARGS:--standalone --auto|' "$TRACE" || fail "--go --auto failed: $(cat "$TRACE")"
grep -q '^ARGS:run --standalone -q hi|' "$TRACE" || fail "oc run -q swallowed -q: $(cat "$TRACE")"
grep -q '^ARGS:--standalone -- -q|' "$TRACE" || fail "oc -- -q swallowed -q: $(cat "$TRACE")"
[[ "$(wc -l < "$TRACE")" -eq 6 ]] || fail "expected 6 launches in trace, got $(wc -l < "$TRACE")"
python3 -B - "$REPO_DIR/bin/oc" <<'PY'
import importlib.machinery, importlib.util, sys
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", sys.argv[1]))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)
assert "curses" not in sys.modules and "tui" not in sys.modules, "non-TUI import loaded curses/tui"
assert oc.should_launch_tui([], {"TERM": "xterm-256color"}, True) is True
assert oc.should_launch_tui([], {"TERM": "dumb"}, True) is False
assert oc.should_launch_tui([], {"TERM": "xterm-256color", "OC_NO_TUI": "1"}, True) is False
assert oc.should_launch_tui([], {"TERM": "xterm-256color"}, False) is False
assert oc.should_launch_tui(["--go"], {"TERM": "xterm-256color"}, True) is False
assert oc.should_launch_tui(["-q"], {"TERM": "xterm-256color"}, True) is False
assert oc.should_launch_tui(["-p", "balanced"], {"TERM": "xterm-256color"}, True) is False
assert oc.should_launch_tui(["--solo"], {"TERM": "xterm-256color"}, True) is False
assert oc.plan_launch_args([], session_id="ses_abc123") == ["--standalone", "-s", "ses_abc123"]
assert oc.apply_launch_env({"OH_MY_OPENCODE_SLIM_DISABLE": "1"}, preset="openai", solo=False, from_tui=True) == {"OH_MY_OPENCODE_SLIM_PRESET": "openai"}
assert oc.apply_launch_env({"OH_MY_OPENCODE_SLIM_PRESET": "openai"}, preset=None, solo=True, from_tui=True) == {"OH_MY_OPENCODE_SLIM_DISABLE": "1"}
# CLI -p clears inherited DISABLE; CLI --solo clears inherited PRESET; bare --go preserves inherited env
assert oc.apply_launch_env({"OH_MY_OPENCODE_SLIM_DISABLE": "1"}, preset="plans", solo=False, from_tui=False) == {"OH_MY_OPENCODE_SLIM_PRESET": "plans"}
assert oc.apply_launch_env({"OH_MY_OPENCODE_SLIM_PRESET": "plans"}, preset=None, solo=True, from_tui=False) == {"OH_MY_OPENCODE_SLIM_DISABLE": "1"}
assert oc.apply_launch_env({"OH_MY_OPENCODE_SLIM_DISABLE": "1"}, preset=None, solo=False, from_tui=False) == {"OH_MY_OPENCODE_SLIM_DISABLE": "1"}
PY
ok "oc --go/-q bypass, lazy curses check, and TUI gate + launch planner"

# 13. Launch Card pure-data lineup builder, provider readiness, council (deepseek-flash), Solo mode
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
oc_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", str(oc_path)))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)

cdir, ddir = Path(os.environ["OPENCODE_CONFIG_DIR"]), Path(os.environ["XDG_DATA_HOME"]) / "opencode"
card_unauth = oc.build_card_data(cdir, tmp, {}, ddir, preset="frontier")
assert card_unauth["status"] == "attention" and any("openai" in n and "deepseek" in n for n in card_unauth["notes"])

card_ready = oc.build_card_data(cdir, tmp, {"OPENAI_API_KEY": "sk-test", "DEEPSEEK_API_KEY": "sk-ds"}, ddir, preset="frontier")
assert card_ready["status"] == "ready", f"unexpected card: {card_ready}"
assert card_ready["team"][0]["provider"] == "deepseek" and card_ready["team"][0]["variant"] == "high" and card_ready["team"][0]["fallback_index"] == 0, card_ready["team"][0]
text = "\n".join(oc.render_lineup_lines(card_ready))
assert "Mode     Team (oh-my-opencode-slim)" in text
assert "Lead     gpt-6.3-astra · high · openai (api) (+2) · ✓" in text, text
assert "deepseek (api) ✓" in text, text
assert "Review   ✓ Cross-family (deepseek vs openai)" in text, text
assert "api$" not in text and "pay-per-token" not in text, text
assert "Council  gpt (gpt-6.3-astra) · qwen (qwen4-max) · deepseek (flash)" in text, text
assert f"Folder   {tmp}" in text

card_frontier_meta = oc.build_card_data(cdir, tmp, {"META_API_KEY": "k"}, ddir, preset="frontier")
assert card_frontier_meta["team"][0]["provider"] == "meta" and card_frontier_meta["team"][0]["model"] == "muse-spark-1.3" and card_frontier_meta["team"][0]["ready"] is True, card_frontier_meta["team"][0]
assert card_frontier_meta["team"][3]["provider"] == "meta" and card_frontier_meta["team"][3]["model"] == "muse-ember-1.1" and card_frontier_meta["team"][3]["ready"] is True, card_frontier_meta["team"][3]

card_plans = oc.build_card_data(cdir, tmp, {"ALIBABA_TOKEN_PLAN_API_KEY": "k", "Z_AI_API_KEY": "k", "DEEPSEEK_API_KEY": "k"}, ddir, preset="plans")
assert card_plans["status"] == "ready", f"unexpected plans card: {card_plans}"
plans_text = "\n".join(oc.render_lineup_lines(card_plans))
assert "Lead     qwen4-max · xhigh · alibaba-token-plan (plan) (+2) · ✓" in plans_text, plans_text
assert "zai-coding-plan (plan) ✓" in plans_text, plans_text
assert "glm-5.3-flash (+2)" in plans_text, plans_text
assert "Review   ✓ Cross-family (zai vs qwen/deepseek)" in plans_text, plans_text
assert "api$" not in plans_text, plans_text

card_same = oc.build_card_data(cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, ddir, preset="deepseek")
assert card_same["status"] == "attention" and card_same["cross_family"] is False, card_same
assert any("Same-family" in n for n in card_same["notes"]), card_same["notes"]
same_text = "\n".join(oc.render_lineup_lines(card_same))
assert "Review   ! Same-family review: deepseek matches lead & fixer" in same_text, same_text

solo_text = "\n".join(oc.render_lineup_lines(oc.build_card_data(cdir, tmp, {}, ddir, solo=True)))
assert "Mode     Solo (native OpenCode, Slim off)" in solo_text and "Council" not in solo_text
PY
ok "Launch Card lineup builder, provider readiness, council (deepseek-flash), and Solo mode"

# 14. Project .opencode/oh-my-opencode-slim.jsonc discovery & override (ignoring $HOME/.opencode)
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
oc_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", str(oc_path)))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)

cdir, ddir = Path(os.environ["OPENCODE_CONFIG_DIR"]), Path(os.environ["XDG_DATA_HOME"]) / "opencode"
proj, nested = tmp / "myproj", tmp / "myproj" / "src" / "pkg"
(proj / ".opencode").mkdir(parents=True); nested.mkdir(parents=True)
(proj / ".opencode" / "oh-my-opencode-slim.jsonc").write_text('''{
  // Project override
  "preset": "proj-custom",
  "presets": {
    "proj-custom": {
      "orchestrator": { "model": ["openai/gpt-6.2-sol", "deepseek/deepseek-flash"], "variant": "high" },
      "oracle": { "model": "openai/gpt-6.3-astra", "variant": "xhigh" },
      "fixer": { "model": "deepseek/deepseek-flash", "variant": "high" },
      "designer": { "model": "openai/gpt-6.1-terra" },
      "explorer": { "model": "deepseek/deepseek-flash", "variant": "low" }
    }
  }
}''', encoding="utf-8")
assert oc.find_project_slim(nested) == (proj / ".opencode" / "oh-my-opencode-slim.jsonc").resolve()
home_oc = Path.home() / ".opencode"
home_oc.mkdir(parents=True, exist_ok=True)
(home_oc / "oh-my-opencode-slim.jsonc").write_text('{"preset": "bad"}', encoding="utf-8")
assert oc.find_project_slim(Path.home()) is None

pcard = oc.build_card_data(cdir, nested, {"OPENAI_API_KEY": "k", "DEEPSEEK_API_KEY": "k"}, ddir)
assert pcard["preset"] == "proj-custom" and pcard["lead"]["fallbacks"] == 1 and pcard["status"] == "attention" and pcard["cross_family"] is False
ptext = "\n".join(oc.render_lineup_lines(pcard))
assert "(+1)" in ptext and "(project preset)" in ptext and "Review   ! Same-family" in ptext
PY
ok "project .opencode/oh-my-opencode-slim.jsonc discovery and fallback rendering"

# 15. Read-only SQLite session_v2 listing, cwd priority, child/archived filtering, and credential readiness
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import importlib.machinery, importlib.util, os, sqlite3, sys, time
from pathlib import Path
oc_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", str(oc_path)))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)

cdir = Path(os.environ["OPENCODE_CONFIG_DIR"])
nested = tmp / "myproj" / "src" / "pkg"
db_v2 = tmp / "test_v2.db"
conn = sqlite3.connect(db_v2)
conn.execute("""CREATE TABLE session_v2 (
    id TEXT PRIMARY KEY, parent_id TEXT, title TEXT, directory TEXT,
    time_created INTEGER, time_updated INTEGER, time_archived INTEGER
)""")
conn.execute("CREATE TABLE credential (id TEXT PRIMARY KEY, integration_id TEXT, label TEXT, value TEXT)")
conn.execute("INSERT INTO credential VALUES ('c1', 'openai', 'OAuth', 'secret-never-read')")
now_ms = int(time.time() * 1000)
conn.executemany("INSERT INTO session_v2 VALUES (?, ?, ?, ?, ?, ?, ?)", [
    ("ses_other_new", None, "Other Repo Newer", "/tmp/other", now_ms - 60_000, now_ms - 30_000, None),
    ("ses_cwd_older", None, "Current CWD Session", str(nested), now_ms - 3_600_000, now_ms - 3_600_000, None),
    ("ses_child", "ses_cwd_older", "Subagent Child", str(nested), now_ms - 10_000, now_ms - 10_000, None),
    ("ses_archived", None, "Archived Root", str(nested), now_ms - 5_000, now_ms - 5_000, now_ms - 1_000),
])
conn.commit(); conn.close()
os.chmod(db_v2, 0o600)

sessions = oc.list_sessions(db_v2, nested, limit=20, now=now_ms / 1000.0)
assert [s["id"] for s in sessions] == ["ses_cwd_older", "ses_other_new"], f"bad sessions: {sessions}"
assert sessions[0]["in_cwd"] is True and sessions[0]["age"] == "1h"
assert sessions[1]["in_cwd"] is False and sessions[1]["age"] == "just now"

db_dir = tmp / "db-ready-data"
db_dir.mkdir()
(db_dir / "opencode.db").write_bytes(db_v2.read_bytes())
assert "openai" in oc.detect_ready_providers({}, cdir, db_dir)

db_v1 = tmp / "test_v1.db"
conn1 = sqlite3.connect(db_v1)
conn1.execute("CREATE TABLE session (id TEXT PRIMARY KEY, parent_id TEXT, title TEXT, directory TEXT, time_updated INTEGER)")
conn1.execute("INSERT INTO session VALUES ('ses_legacy', NULL, 'Legacy Title', ?, ?)", (str(nested), int(now_ms / 1000) - 7200))
conn1.commit(); conn1.close()
s_legacy = oc.list_sessions(db_v1, nested, now=now_ms / 1000.0)
assert len(s_legacy) == 1 and s_legacy[0]["id"] == "ses_legacy" and s_legacy[0]["age"] == "2h"
PY
ok "read-only SQLite session_v2 listing, cwd priority, and credential readiness"

# 16. Doctor service status classification
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
oc_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", str(oc_path)))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)

cdir = Path(os.environ["OPENCODE_CONFIG_DIR"])
ddir = Path(os.environ["XDG_DATA_HOME"]) / "opencode"
sec_env = Path(os.environ["XDG_CONFIG_HOME"]) / "secrets" / "env"

def run_case(name: str, svc_body: str) -> tuple[str, str]:
    bdir = tmp / f"svc-bin-{name}"
    bdir.mkdir(exist_ok=True)
    stub = bdir / "opencode"
    stub.write_text(
        "#!/usr/bin/env bash\n"
        'if [ "$1" = "--version" ]; then echo "2.6.6"; exit 0; fi\n'
        f'if [ "$1" = "service" ] && [ "$2" = "status" ]; then {svc_body}; fi\n'
        'if [ "$1" = "debug" ] && [ "$2" = "agents" ]; then echo \'[{"id":"orchestrator"},{"id":"oracle"},{"id":"fixer"},{"id":"designer"},{"id":"explorer"}]\'; exit 0; fi\n'
        "exit 0\n",
        encoding="utf-8",
    )
    stub.chmod(0o755)
    old_path = os.environ.get("PATH", "")
    os.environ["PATH"] = f"{bdir}:{old_path}"
    try:
        checks = oc.collect_doctor_checks(cdir, ddir, sec_env)
    finally:
        os.environ["PATH"] = old_path
    svc_checks = [(lvl, msg) for lvl, msg in checks if msg.startswith("opencode service")]
    assert len(svc_checks) == 1
    return svc_checks[0]

assert run_case("stopped", 'echo "stopped"; exit 0') == ("ok", "opencode service stopped")
lvl, msg = run_case("url", 'echo "http://127.0.0.1:49374"; exit 0')
assert lvl == "warn" and "http://127.0.0.1:49374" in msg and "--standalone" in msg
lvl, msg = run_case("err", 'echo "error: socket failed" >&2; exit 1')
assert lvl == "warn" and "exited 1" in msg and "socket failed" in msg

seen_timeouts = {}
orig_run = oc.subprocess.run
def _rec_run(cmd, *args, **kwargs):
    seen_timeouts[tuple(cmd[1:])] = kwargs.get("timeout")
    return orig_run(cmd, *args, **kwargs)
oc.subprocess.run = _rec_run
try:
    oc.collect_doctor_checks(cdir, ddir, sec_env)
finally:
    oc.subprocess.run = orig_run
assert seen_timeouts.get(("--version",), 0) >= 10, seen_timeouts
assert seen_timeouts.get(("service", "status"), 0) >= 10, seen_timeouts
PY
ok "doctor service status detects active daemon URLs and non-zero errors"

# 17. detect_provider_auth() four billing tags ((sub)/(plan)/(local)/(api)) + OpenRouter OAuth -> api + dual OpenAI notice
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import importlib.machinery, importlib.util, json, os, sqlite3, sys
from pathlib import Path
oc_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", str(oc_path)))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)

cdir = tmp / "auth-cfg"
cdir.mkdir()
local_key = tmp / "local-key"
local_key.write_text("dummy\n", encoding="utf-8")
(cdir / "opencode.jsonc").write_text(json.dumps({
    "providers": {
        "lan-gpu-local": {"settings": {"baseURL": "http://gpu-01.ts.example.internal:8010/v1", "apiKey": f"{{file:{local_key}}}"}},
        "loopback-llm": {"settings": {"baseURL": "http://127.0.0.1:8080/v1"}},
        "unready-local": {"settings": {"baseURL": "http://127.0.0.1:8081/v1", "apiKey": f"{{file:{tmp / 'missing-key'}}}"}},
        "override-only": {"models": {"m1": {"modelID": "m1"}}},
        "together-custom": {"settings": {"baseURL": "https://api.together.xyz/v1"}},
    }
}), encoding="utf-8")
(cdir / "oh-my-opencode-slim.jsonc").write_text(
    (oc_path.parent.parent / "config" / "opencode" / "oh-my-opencode-slim.jsonc").read_text(encoding="utf-8"),
    encoding="utf-8",
)

ddir_sub = tmp / "auth-db-sub"
ddir_sub.mkdir()
conn = sqlite3.connect(ddir_sub / "opencode.db")
conn.execute("CREATE TABLE credential (id TEXT PRIMARY KEY, integration_id TEXT, label TEXT, value TEXT)")
conn.executemany("INSERT INTO credential VALUES (?, ?, ?, ?)", [
    ("c1", "openai", "OAuth", "never-read"),
    ("c2", "anthropic", "API key", "never-read"),
    ("c3", "openrouter", "OAuth", "never-read"),
    ("c4", "alibaba-token-plan", "API key", "never-read"),
    ("c5", "zai-coding-plan", "API key", "never-read"),
    ("c6", "kimi-coding", "API key", "never-read"),
    ("c7", "deepseek", "API key", "never-read"),
    ("c8", "meta", "API key", "never-read"),
    ("c9", "google-ai-plan", "Subscription", "never-read"),
    ("c10", "codex", "Session", "never-read"),
    ("c11", "kimi-code-plan-global", "API key", "never-read"),
    ("c12", "kimi-code-plan-cn", "API key", "never-read"),
])
conn.commit(); conn.close()
os.chmod(ddir_sub / "opencode.db", 0o600)

auth = oc.detect_provider_auth({"GROQ_API_KEY": "k", "HF_TOKEN": "k", "XAI_API_KEY": "k", "MISTRAL_API_KEY": "k", "GOOGLE_API_KEY": "k"}, cdir, ddir_sub)
assert set(auth.values()) <= {"sub", "plan", "local", "api"}, auth
assert auth["openai"] == "sub", auth
assert auth["google-ai-plan"] == "sub", auth
assert auth["codex"] == "sub", auth
assert auth["anthropic"] == "api" and auth["openrouter"] == "api" and auth["google"] == "api"
assert auth["xai"] == "api" and auth["mistral"] == "api"
assert auth["alibaba-token-plan"] == "plan" and auth["zai-coding-plan"] == "plan"
assert auth["kimi-coding"] == "plan" and auth["kimi-code-plan-global"] == "plan" and auth["kimi-code-plan-cn"] == "plan"
assert auth["deepseek"] == "api" and auth["meta"] == "api" and auth["groq"] == "api" and auth["huggingface"] == "api"
assert auth["lan-gpu-local"] == "local" and auth["loopback-llm"] == "local" and auth["together-custom"] == "api"
assert "unready-local" not in auth and "override-only" not in auth

ddir_aj = tmp / "auth-json-only"
ddir_aj.mkdir()
(ddir_aj / "auth.json").write_text(json.dumps({"openai": {"type": "oauth"}, "openrouter": {"type": "oauth"}, "anthropic": {"type": "api"}, "kimi-code-plan-global": {"type": "api"}}), encoding="utf-8")
os.chmod(ddir_aj / "auth.json", 0o600)
auth_aj = oc.detect_provider_auth({}, cdir, ddir_aj)
assert auth_aj["openai"] == "sub" and auth_aj["openrouter"] == "api" and auth_aj["anthropic"] == "api" and auth_aj["kimi-code-plan-global"] == "plan"

card_sub = oc.build_card_data(cdir, tmp, {}, ddir_sub, preset="frontier")
assert card_sub["status"] == "ready", card_sub
txt_sub = "\n".join(oc.render_lineup_lines(card_sub))
assert "Lead     gpt-6.3-astra · high · openai (sub) (+2) · ✓" in txt_sub, txt_sub
assert "openai (sub) ✓" in txt_sub and "deepseek (api) ✓" in txt_sub
assert "Review   ✓ Cross-family (deepseek vs openai)" in txt_sub, txt_sub
assert "api$" not in txt_sub and "pay-per-token" not in txt_sub
assert "OPENAI_API_KEY also set alongside openai OAuth" not in txt_sub

# Dual openai OAuth (sub) + OPENAI_API_KEY env var -> non-blocking Launch Card notice!
card_dual = oc.build_card_data(cdir, tmp, {"OPENAI_API_KEY": "sk-env"}, ddir_sub, preset="frontier")
assert card_dual["status"] == "ready", card_dual
txt_dual = "\n".join(oc.render_lineup_lines(card_dual))
assert "Note: OPENAI_API_KEY also set alongside openai OAuth" in txt_dual, txt_dual
card_dual_solo = oc.build_card_data(cdir, tmp, {"OPENAI_API_KEY": "sk-env"}, ddir_sub, solo=True)
assert card_dual_solo["status"] == "ready", card_dual_solo
assert "Note: OPENAI_API_KEY also set alongside openai OAuth" in "\n".join(oc.render_lineup_lines(card_dual_solo))

card_api = oc.build_card_data(cdir, tmp, {}, ddir_sub, preset="api-max")
txt_api = "\n".join(oc.render_lineup_lines(card_api))
assert "Lead     claude-opus-5-6 · high · anthropic (api) (+2) · ✓" in txt_api, txt_api
assert "api$" not in txt_api and "pay-per-token" not in txt_api
PY
ok "detect_provider_auth() four billing tags ((sub)/(plan)/(local)/(api)) + OpenRouter OAuth -> api"

# 18. lib/core.py comprehensive unit tests (JSONC splicer, atomic_write, aliases, model_family, SSRF, probe_strata)
python3 -B - "$REPO_DIR/lib" "$TMP" <<'PY'
import http.server, json, os, socket, stat, sys, threading
from pathlib import Path

sys.path.insert(0, sys.argv[1])
import core
tmp = Path(sys.argv[2])

# JSONC nested splicing + comment preservation + deletion + empty object + trailing comments
sample = '''{
  // Top comment
  "preset": "frontier",
  /* Multi-line
     comment */
  "presets": {
    "frontier": {
      "orchestrator": { "model": ["openai/gpt-6.3-astra", "deepseek/deepseek-flash"], "variant": "high", "temperature": 0.7 },
      "oracle": { "model": "openai/gpt-6.3-astra" } // inline cmt
    }
  },
  "acpAgents": { "gemini": { "command": "/usr/bin/gemini" } }
}
'''
# Replace nested array/object
u1 = core.splice_jsonc_path(sample, ("presets", "frontier", "oracle"), {"model": "deepseek/deepseek-flash", "variant": "high"})
assert "// Top comment" in u1 and "/* Multi-line" in u1 and "// inline cmt" in u1
d1 = core.parse_jsonc(u1)
assert d1["presets"]["frontier"]["oracle"] == {"model": "deepseek/deepseek-flash", "variant": "high"}
assert d1["presets"]["frontier"]["orchestrator"]["temperature"] == 0.7
assert d1["acpAgents"] == {"gemini": {"command": "/usr/bin/gemini"}}

# Insert new sibling into object with inline comment and no trailing comma
u2 = core.splice_jsonc_path(u1, ("presets", "custom"), {"orchestrator": {"model": "deepseek/deepseek-flash"}})
assert "// Top comment" in u2 and "// inline cmt" in u2
assert "custom" in core.parse_jsonc(u2)["presets"] and "frontier" in core.parse_jsonc(u2)["presets"]

# Insert deep non-existent path (providers.my-local.models.m1)
u3 = core.splice_jsonc_path(u2, ("providers", "my-local", "models", "m1"), {"modelID": "m1"})
assert core.parse_jsonc(u3)["providers"]["my-local"]["models"]["m1"] == {"modelID": "m1"}
assert core.parse_jsonc(u3)["acpAgents"] == {"gemini": {"command": "/usr/bin/gemini"}}

# Delete last entry (removes previous comma cleanly, preserves comments)
u4 = core.splice_jsonc_path(u3, ("presets", "custom"), delete=True)
assert "custom" not in core.parse_jsonc(u4)["presets"] and "frontier" in core.parse_jsonc(u4)["presets"]
assert "// Top comment" in u4 and "// inline cmt" in u4

# Delete absent key is idempotent no-op
assert core.splice_jsonc_path(u4, ("presets", "missing"), delete=True) == u4

# Delete entry following empty-string key (prev_k is not None)
u_empty_k = core.splice_jsonc_path('{\n  "": 1,\n  "tail": 2\n}\n', ("tail",), delete=True)
assert core.parse_jsonc(u_empty_k) == {"": 1}, u_empty_k

# Insert into empty object
u_empty = core.splice_jsonc_path("{}", ("a", "b"), 42)
assert core.parse_jsonc(u_empty) == {"a": {"b": 42}}

# atomic_write: symlink-preserving mode vs nofollow (rejects symlink & hardlink)
real_f = tmp / "aw-real.json"
real_f.write_text("old", encoding="utf-8")
os.chmod(real_f, 0o640)
sym_f = tmp / "aw-link.json"
sym_f.symlink_to(real_f)
core.atomic_write(sym_f, "new-data", follow_symlink=True)
assert sym_f.is_symlink() and real_f.read_text(encoding="utf-8") == "new-data"
assert (real_f.stat().st_mode & 0o777) == 0o640

try:
    core.atomic_write(sym_f, "bad", nofollow=True)
    raise AssertionError("nofollow allowed symlink")
except OSError:
    pass

priv_dir = tmp / "priv-creds"
priv_f = priv_dir / "custom.json"
core.atomic_write(priv_f, '{"ok":true}\n', nofollow=True, mode=0o600, require_single_link=True)
assert (priv_f.stat().st_mode & 0o777) == 0o600 and (priv_dir.stat().st_mode & 0o777) == 0o700
hl_f = priv_dir / "custom-hardlink.json"
os.link(priv_f, hl_f)
try:
    core.atomic_write(priv_f, "blocked", nofollow=True, mode=0o600, require_single_link=True)
    raise AssertionError("require_single_link allowed nlink=2")
except OSError:
    pass

# ENV_ALIASES (coding plan + token plan + google + kimi + zai + hf + meta)
e1 = {"ALIBABA_CODING_PLAN_API_KEY": "acp", "KIMI_PLATFORM_API_KEY": "kp", "GEMINI_API_KEY": "gk", "Z_AI_API_KEY": "zk", "HF_TOKEN": "hf", "META_MODEL_API_KEY": "mk"}
core.apply_env_aliases(e1)
assert e1["QWEN_CODING_PLAN_API_KEY"] == "acp" and e1["MOONSHOT_API_KEY"] == "kp"
assert e1["GOOGLE_API_KEY"] == "gk" and e1["GOOGLE_GENERATIVE_AI_API_KEY"] == "gk"
assert e1["ZAI_API_KEY"] == "zk" and e1["ZHIPU_API_KEY"] == "zk"
assert e1["HUGGINGFACE_API_KEY"] == "hf" and e1["META_API_KEY"] == "mk"
e2 = {"ALIBABA_TEAM_CODING_PLAN_API_KEY": "team"}
core.apply_env_aliases(e2)
assert e2["ALIBABA_CODING_PLAN_API_KEY"] == "team" and e2["QWEN_CODING_PLAN_API_KEY"] == "team"

# model_family weights-vendor (model checked before provider!)
assert core.model_family("local-gpu-local/deepseek-v4.1-flash") == "deepseek"
assert core.model_family("alibaba-token-plan/glm-5.4") == "zai"
assert core.model_family("alibaba-token-plan/kimi-k3.1-pro") == "moonshot"
assert core.model_family("meta/muse-ember-1.1") == "meta"
assert core.model_family("meta/muse-spark-1.3") == "meta"
assert core.model_family("openrouter/~anthropic/claude-sonnet-latest") == "anthropic"
assert core.model_family("openai/o3-mini") == "openai"
assert core.model_family("custom/lab-box/pro3-model") == "lab-box"
assert core.model_family("xiaomi/mimo-v2") == "xiaomi"

# Simplified unified check_cross_family
assert core.check_cross_family({"family": "openai"}, []) == (True, "No active reviewer")
assert core.check_cross_family({"family": "openai"}, [], reviewer_role="oracle", impl_role="fixer") == (True, "No active oracle")
assert core.check_cross_family({"family": "deepseek"}, [{"role": "oracle", "family": "deepseek"}, {"role": "fixer", "family": "deepseek"}], reviewer_role="oracle", impl_role="fixer") == (False, "Same-family review: deepseek matches lead & fixer")
assert core.check_cross_family({"family": "qwen"}, [{"role": "reviewer", "family": "zai"}, {"role": "implementer", "family": "deepseek"}]) == (True, "Cross-family (zai vs qwen/deepseek)")

# fmt_age sec / ms / ns + non-numeric / NaN guards
now_s = 1_790_000_000
assert core.fmt_age(now_s - 30, now_s) == "just now"
assert core.fmt_age((now_s - 3600) * 1000, now_s) == "1h"
assert core.fmt_age((now_s - 7200) * 1_000_000_000, now_s) == "2h"
assert core.fmt_age("2026-01-01", now_s) == "-" and core.fmt_age(float("nan"), now_s) == "-" and core.fmt_age(True, now_s) == "-"

# load_secrets last-line-wins within file (while preserving caller precedence)
rot_env = tmp / "rot-env"
rot_env.write_text('export K1="old"\nexport K1="new"\nexport K2="file"\n', encoding="utf-8")
env_rot = {"K2": "caller"}
core.load_secrets(rot_env, env_rot)
assert env_rot == {"K1": "new", "K2": "caller"}, env_rot

# parse_jsonc single-line comment spacing + duplicate-key splice + set_default_preset error contract + resolve_preset_target non-dict
try:
    core.parse_jsonc("[1/*c*/2]")
    raise AssertionError("single-line block comment glued tokens")
except ValueError:
    pass
u_dup = core.splice_jsonc_path('{"a": 1, "b": 2, "a": 3}', ("c",), 4)
assert core.parse_jsonc(u_dup) == {"a": 3, "b": 2, "c": 4}, u_dup
u_dup_del = core.splice_jsonc_path('{"a": 1, "b": 2, "a": 3,}', ("b",), delete=True)
assert core.parse_jsonc(u_dup_del) == {"a": 3}, u_dup_del
bad_dp = tmp / "corrupt-presets.jsonc"
bad_dp.write_text("{broken", encoding="utf-8")
ok_dp, err_dp = core.set_default_preset(bad_dp, "a")
assert ok_dp is False and "corrupt-presets.jsonc" in err_dp, (ok_dp, err_dp)
ok_dir, err_dir = core.set_default_preset(tmp, "a")
assert ok_dir is False and "config not found" in err_dir, (ok_dir, err_dir)
gp_t, pp_t = tmp / "g-pres.jsonc", tmp / "p-pres.jsonc"
gp_t.write_text('{"preset": "foo", "presets": {"foo": {"orchestrator": {"model": "a/b"}}}}', encoding="utf-8")
pp_t.write_text('{"presets": {"foo": null}}', encoding="utf-8")
tp_r, sc_r, pd_r, er_r = core.resolve_preset_target(gp_t, pp_t, "foo")
assert tp_r == gp_t and sc_r == "global" and isinstance(pd_r, dict) and er_r is None, (tp_r, sc_r, pd_r, er_r)

# is_local_url + validate_model_id + validate_endpoint_url SSRF (incl. WHATWG backslash, 6to4/Teredo/NAT64/SIIT, metadata subdomain, malformed IPv6)
assert core.is_local_url("http://127.0.0.1:18010/v1") is True
assert core.is_local_url("http://localhost:8080/v1") is True
assert core.is_local_url("http://100.64.12.34:8000/v1") is True
assert core.is_local_url("http://192.168.1.50:8000/v1") is True
assert core.is_local_url("http://gpu-01.ts.net:8010/v1") is True
assert core.is_local_url("http://box.lan:8010/v1") is True
for meta_u in (
    "http://169.254.169.254/latest", "http://100.100.100.200/latest",
    "http://metadata.google.internal/v1", "http://sub.metadata.google.internal/v1",
    "http://169.254.169.254\\latest\\meta-data", "http://169.254.169.254\\foo.local",
    "http://metadata.google.internal\\computeMetadata\\v1", "http://[bad/v1",
    "http://[2002:a9fe:a9fe::1]/v1", "http://[64:ff9b::169.254.169.254]/v1",
    "http://[::ffff:0:169.254.169.254]/v1", "http://[2001:0:4136:e378:8000:63bf:5601:5601]/v1",
    "http://2852039166/latest/meta-data",
    "http://0xa9fea9fe/latest/meta-data", "http://0251.0376.0251.0376/latest/meta-data",
    "http://169.254.43518/latest/meta-data", "http://[::169.254.169.254]/v1",
    "http://[fe80::1]/v1", "http://[fe80::1%25eth0]/v1",
):
    assert core.is_local_url(meta_u) is False, f"is_local_url should block {meta_u}"
assert core.is_local_url("https://api.openai.com/v1") is False

assert core.validate_model_id("openai/gpt-6.3-astra")[0] is True
assert core.validate_model_id("openrouter/~anthropic/claude-sonnet-latest")[0] is True
assert core.validate_model_id("noslash")[0] is False
assert core.validate_model_id("a//b")[0] is False
assert core.validate_model_id("a/b c")[0] is False

assert core.validate_endpoint_url("http://127.0.0.1:18010/v1")[0] is True
assert core.validate_endpoint_url("https://api.example.com/v1")[0] is True
for bad_u in (
    "ftp://127.0.0.1/v1", "http://user:pw@127.0.0.1:8000/v1",
    "http://169.254.169.254/latest/meta-data", "http://100.100.100.200/v1",
    "http://metadata.google.internal/computeMetadata/v1", "http://sub.metadata.google.internal/v1",
    "http://169.254.169.254\\latest\\meta-data", "http://metadata.google.internal\\computeMetadata\\v1",
    "http://[bad/v1", "http://[2002:a9fe:a9fe::1]/v1",
    "http://[64:ff9b::169.254.169.254]/v1", "http://[::ffff:0:169.254.169.254]/v1",
    "http://[2001:0:4136:e378:8000:63bf:5601:5601]/v1", "http://[fd00:ec2::254]/v1",
    "http://[::ffff:169.254.169.254]/v1", "http://2852039166/latest/meta-data",
    "http://0xa9fea9fe/latest/meta-data", "http://0251.0376.0251.0376/latest/meta-data",
    "http://169.254.43518/latest/meta-data", "http://[::169.254.169.254]/v1",
    "http://[fe80::1]/v1", "http://[fe80::1%25eth0]/v1",
):
    assert core.validate_endpoint_url(bad_u)[0] is False, f"should block {bad_u}"
assert core.probe_strata("http://[bad/v1") is None
assert core.eval_strata([{"role": "lead", "provider": "p", "model": "m"}], {"p": "http://[bad/v1"}) == ([], [])

# probe_strata mock loopback server (idle / busy / mismatch / no-redirect / scheme / offline)
payload = {"service": "strata", "model": "qwen3.8-flash-next-unsloth-ud-q6_k_xl", "loaded": True,
           "concurrency": {"serving": 1}, "activity": {"in_flight": 0}, "context": {"max_positions": 524288}}
redir_hits = []
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps(payload).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
class TargetH(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        redir_hits.append(self.path)
        body = json.dumps(payload).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
port = srv.server_address[1]
t = threading.Thread(target=srv.serve_forever, daemon=True); t.start()
tsrv = http.server.HTTPServer(("127.0.0.1", 0), TargetH)
tport = tsrv.server_address[1]
threading.Thread(target=tsrv.serve_forever, daemon=True).start()
class RedirH(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(302); self.send_header("Location", f"http://127.0.0.1:{tport}/v1/status"); self.end_headers()
    def log_message(self, *a): pass
rsrv = http.server.HTTPServer(("127.0.0.1", 0), RedirH)
rport = rsrv.server_address[1]
threading.Thread(target=rsrv.serve_forever, daemon=True).start()
try:
    core._STRATA_CACHE.clear()
    st_idle = core.probe_strata(f"http://127.0.0.1:{port}/v1", ttl=0.0)
    assert st_idle and st_idle["activity"]["in_flight"] == 0
    assert core.strata_match(st_idle["model"], "qwen3.8-flash-next") is True
    assert core.strata_match(st_idle["model"], "deepseek-v4.1-flash") is False
    assert core.strata_short_name(st_idle["model"]) == "qwen3.8-flash-next"
    assert core.strata_short_name("deepseek-v4.1-flash-1017-q6") == "deepseek-v4.1-flash"
    assert core.strata_short_name("deepseek-v4.1-flash-1214-ista-q4_k_xl") == "deepseek-v4.1-flash"
    assert core.strata_short_name("qwen3.8-flash-ista-q6_k") == "qwen3.8-flash"
    payload["concurrency"]["serving"] = 3
    core._STRATA_CACHE.clear()
    probe_roles = [{"role": "orchestrator", "provider": "local-gpu-local", "model": "qwen3.8-flash-next"}]
    sl_m, sn_m = core.eval_strata(probe_roles, {"local-gpu-local": f"http://127.0.0.1:{port}/v1"})
    assert probe_roles[0].get("strata_slots") == 3 and "idle 0/3" in sl_m[0] and not sn_m, (probe_roles, sl_m, sn_m)
    # Malformed Strata JSON fields (strings, bools, non-dict containers, negatives) degrade gracefully
    for bad_fields in (
        {"activity": {"in_flight": "oops"}, "concurrency": {"serving": "many"}, "context": {"max_positions": "big"}},
        {"activity": {"in_flight": True}, "concurrency": {"serving": True}, "context": {"max_positions": True}},
        {"activity": "bad", "concurrency": ["bad"], "context": 42},
        {"activity": {"in_flight": -5}, "concurrency": {"serving": -3}, "context": {"max_positions": -1}},
    ):
        payload.update(bad_fields)
        core._STRATA_CACHE.clear()
        bad_roles = [{"role": "orchestrator", "provider": "local-gpu-local", "model": "qwen3.8-flash-next"}]
        sl_b, sn_b = core.eval_strata(bad_roles, {"local-gpu-local": f"http://127.0.0.1:{port}/v1"})
        assert sl_b and "idle 0/1" in sl_b[0] and bad_roles[0].get("strata_slots") == 1 and not sn_b, (bad_fields, sl_b, bad_roles)
    payload.update({"activity": {"in_flight": 1}, "concurrency": {"serving": 1}, "context": {"max_positions": 524288}})
    st_busy = core.probe_strata(f"http://127.0.0.1:{port}/v1", ttl=0.0)
    assert st_busy and st_busy["activity"]["in_flight"] == 1
    assert core.probe_strata("https://api.openai.com/v1") is None
    assert core.probe_strata(f"file://127.0.0.1:{port}/v1") is None
    assert core.probe_strata(f"http://127.0.0.1:{rport}/v1", ttl=0.0) is None
    assert redir_hits == [], f"probe_strata followed redirect: {redir_hits}"
finally:
    srv.shutdown(); srv.server_close()
    rsrv.shutdown(); rsrv.server_close()
    tsrv.shutdown(); tsrv.server_close()
# Closed port -> offline (None)
with socket.socket() as s:
    s.bind(("127.0.0.1", 0)); closed_port = s.getsockname()[1]
assert core.probe_strata(f"http://127.0.0.1:{closed_port}/v1", ttl=0.0) is None
PY
ok "lib/core.py unit suite (JSONC splice, atomic_write, aliases, family, SSRF, probe_strata)"

# 19. lib/tui.py fake-Window unit tests (wide chars, UTF-8 + invalid reset, ESC/paste drain, 60x16, <56x14, LC_ALL=C, pinned help, Form/List/Picker)
python3 -B - "$REPO_DIR/lib" <<'PY'
import curses, os, sys
sys.path.insert(0, sys.argv[1])
import tui

class FakeWin:
    _fake = True
    def __init__(self, rows, cols, keys=()):
        self.rows, self.cols = rows, cols
        self.queue = list(keys)
        self.drawn = []
        self.timeouts = []
    def getmaxyx(self): return self.rows, self.cols
    def erase(self): self.drawn.clear()
    def refresh(self): pass
    def timeout(self, ms): self.timeouts.append(ms)
    def addstr(self, y, x, s, attr=0):
        assert 0 <= y < self.rows and 0 <= x < self.cols - 1, f"OOB write ({y},{x}) in {self.rows}x{self.cols}"
        assert x + tui.cells(s) <= self.cols - 1, f"Right overflow x={x} w={tui.cells(s)} cols={self.cols}: {s!r}"
        self.drawn.append((y, x, s, attr))
    def getch(self):
        return self.queue.pop(0) if self.queue else -1
    def text(self):
        return "\n".join(s for _, _, s, _ in self.drawn)

# cells() wide chars + combining marks + zero-width Cf/Mn/Me
assert tui.cells("界") == 2 and tui.cells("a界b") == 4 and tui.cells("e\u0301") == 1 and tui.cells("e\ufe0f\u200d") == 1
assert tui.clip("a界界b", 5) == "a界…"

# Incremental UTF-8 split across -1 & KEY_RESIZE + invalid byte recovery + Backspace/Delete/Ctrl-U/Ctrl-W + CSI/bracketed-paste drain
utf8_bytes = list("界".encode("utf-8"))
seq = [
    utf8_bytes[0], -1, curses.KEY_RESIZE, utf8_bytes[1], utf8_bytes[2],  # split UTF-8 across Resize!
    0xFF, ord("x"),                                                      # invalid byte resets decoder!
    8, 127, curses.KEY_BACKSPACE, curses.KEY_DC, 19, 7, 21, 23,          # control/edit keys
    27, ord("["), ord("1"), ord(";"), ord("2"), ord("C"),                # Shift+Right CSI drain
    27, ord("["), ord("2"), ord("0"), ord("0"), ord("~"), ord("h"), ord("i"), 27, ord("["), ord("2"), ord("0"), ord("1"), ord("~"),  # bracketed paste
    27, -1,                                                              # lone Esc
]
f = tui.Frame(FakeWin(24, 80, seq), no_color=True)
got = [f.key() for _ in range(14)]
assert got == ["Resize", "界", "x", "Backspace", "Backspace", "Backspace", "Delete", "Ctrl-S", "Ctrl-G", "Ctrl-U", "Ctrl-W", "h", "i", "Esc"], got
# Double-Esc returns Esc (does not swallow both)
f_dbl = tui.Frame(FakeWin(24, 80, [27, 27, ord("x")]), no_color=True)
assert f_dbl.key() == "Esc" and f_dbl.key() == "x"

# TextInput edit operations
ti = tui.TextInput("hello world")
assert ti.handle("Ctrl-W") and ti.value == "hello "
assert ti.handle("Backspace") and ti.value == "hello"
assert ti.handle("Home") and ti.handle("Delete") and ti.value == "ello"
assert ti.handle("End") and ti.handle("Ctrl-U") and ti.value == ""

# Pinned `? help` at 80x24 and 60x16 + tiny terminal (<56x14) blind-action guard
footer = [("Enter", "launch"), ("Tab", "preset"), ("e", "edit"), ("M", "models"), ("a", "auth"), ("s", "sessions"), ("?", "help")]
w80 = FakeWin(24, 80)
f80 = tui.Frame(w80, no_color=True)
iw, ih = f80.chrome("oc 3.0.1 · frontier", "✓ Ready", 0, footer)
assert (iw, ih) == (76, 18) and "?" in w80.text() and "help" in w80.text()

w60 = FakeWin(16, 60)
f60 = tui.Frame(w60, no_color=True)
iw60, ih60 = f60.chrome("oc 3.0.1 · frontier", "✓ Ready", 0, footer)
assert (iw60, ih60) == (58, 12) and "?" in w60.text() and "help" in w60.text()

w_tiny = FakeWin(12, 50, [10, ord("d"), ord("e"), ord("M"), ord("a"), ord("q")])
f_tiny = tui.Frame(w_tiny, no_color=True)
assert f_tiny.chrome("oc", "✓ Ready", 0, footer) == (0, 0)
assert f_tiny.read_safe(0) == "q"  # blocked Enter/d/e/M/a!

# LC_ALL=C ASCII fallback + NO_COLOR
old_utf8 = tui._UTF8
try:
    tui._UTF8 = False
    os.environ["NO_COLOR"] = "1"
    wc = FakeWin(24, 80)
    fc = tui.Frame(wc)
    assert fc.colors == {}
    fc.chrome("oc · test", "✓ Ready", 0, footer, message="✗ error")
    txt_c = wc.text()
    assert all(ord(ch) < 128 for ch in txt_c), f"non-ASCII leaked: {txt_c!r}"
    assert "ok Ready" in txt_c and "x error" in txt_c
finally:
    tui._UTF8 = old_utf8
    os.environ.pop("NO_COLOR", None)

# List `/` filter + Esc clear + Enter lock
lst = tui.List([("openai/gpt-6.3-astra", "sub"), ("deepseek/deepseek-flash", "api")], header=("MODEL", "TAG"))
assert lst.handle("/") and lst.editing
for ch in "deep":
    lst.handle(ch)
assert lst.matches == [1] and lst.selected == 1
assert lst.handle("Enter") and not lst.editing and lst.selected == 1
assert lst.handle("/") and lst.handle("Esc") and len(lst.matches) == 2
# List.select() clears locked / filter on Esc before exiting, and List.draw(height=1) with filter stays in bounds
lst_sel = tui.List([("alpha",), ("beta",)])
sel_win = FakeWin(24, 80, [ord("/"), ord("z"), ord("z"), 10, 27, -1, 10])  # /zz Enter (0 matches), Esc clears, Enter selects 0
assert lst_sel.select(tui.Frame(sel_win, no_color=True), "Pick") == 0
lst_h1 = tui.List([("alpha",)])
lst_h1.filter = tui.TextInput("zzz")
lst_h1.draw(FakeWin(4, 40), 2, 0, 38, 1)  # would OOB-assert if writing row 3

# Picker Tab toggle, Left/Right variant cycle, Enter select, variant_label parameterization, Esc clears locked filter
items = [
    {"id": "openai/gpt-6.3-astra", "provider": "openai", "badge": "sub", "ready": True, "detail": ""},
    {"id": "anthropic/claude-opus-5-6", "provider": "anthropic", "badge": "api", "ready": False, "detail": ""},
]
pk_win = FakeWin(24, 80, [9, ord("j"), curses.KEY_RIGHT, curses.KEY_RIGHT, 10])  # Tab -> All, j -> anthropic, Right*2 -> medium, Enter
pk_f = tui.Frame(pk_win, no_color=True)
pk = tui.Picker(items)
assert pk.ready_only is True and len(pk.visible) == 1
picked = pk.run(pk_f, "Pick Model")
assert picked == ("anthropic/claude-opus-5-6", "medium"), picked

pk_esc_win = FakeWin(24, 80, [ord("/"), ord("z"), 10, 27, -1, 10])  # locked /z -> Esc clears -> Enter picks openai
assert tui.Picker(items).run(tui.Frame(pk_esc_win, no_color=True), "Pick") == ("openai/gpt-6.3-astra", "")

pk_r_win = FakeWin(24, 80, [ord("q")])
pk_r = tui.Picker(items, variant_label="reason")
assert pk_r.run(tui.Frame(pk_r_win, no_color=True), "Pick Model") is None
assert "REASON" in pk_r_win.text() and "reason" in pk_r_win.text(), pk_r_win.text()

# Blind-action guard (<56x14): Form & Picker (even when lst.editing=True) must NOT mutate hidden text on q!
tiny_form = tui.Form([{"key": "f0", "label": "Field 0", "value": "keep"}])
assert tiny_form.run(tui.Frame(FakeWin(12, 50, [ord("q")]), no_color=True), "Tiny Form") is None
assert tiny_form.values["f0"] == "keep", tiny_form.values

tiny_pk = tui.Picker(items)
tiny_pk.lst.editing = True
tiny_pk.lst.filter = tui.TextInput("keep")
assert tiny_pk.run(tui.Frame(FakeWin(12, 50, [ord("q")]), no_color=True), "Tiny Picker") is None
assert tiny_pk.lst.filter.value == "keep", tiny_pk.lst.filter.value

# Scrollable Form at 60x16 (9 fields -> scrolls smoothly, choice toggles, inline validation, Ctrl-S submit)
fields = [
    {"key": f"f{i}", "label": f"Field {i}", "value": "val" if i > 0 else "", "validator": (lambda v, _: None if v else "required") if i == 0 else None}
    for i in range(8)
] + [{"key": "vis", "label": "Vision", "value": "no", "choices": ("no", "yes")}]
form_keys = [19, ord("o"), ord("k")] + [9] * 8 + [ord(" "), 19]  # Ctrl-S fails f0, type "ok", Tab*8 to vis, Space -> yes, Ctrl-S submit!
fm_win = FakeWin(16, 60, form_keys)
fm_f = tui.Frame(fm_win, no_color=True)
res = tui.Form(fields).run(fm_f, "Test Form")
assert res is not None and res["f0"] == "ok" and res["vis"] == "yes", res

# edit_lineup: ^S save visible at 56x14 and 80x24 + both notes fit at 56x14 without clipping
roles_5 = ("orchestrator", "oracle", "fixer", "designer", "explorer")
rows_5 = [(r, "m", "high", "p ✓") for r in roles_5]
for rows_sz, cols_sz in ((14, 56), (24, 80)):
    ew = FakeWin(rows_sz, cols_sz, [ord("q")])
    ef = tui.Frame(ew, no_color=True)
    tui.edit_lineup(
        ef, "oc 3.0.1", "frontier", "global", "slim.jsonc", roles_5, "variant", {},
        render_fn=lambda: (rows_5, False, "Same-family review: deepseek matches lead", ["openai"]),
        on_edit=lambda *_: False, validate_name=lambda *_: None, save_fn=lambda *_: None,
        can_delete=lambda: True, on_delete=lambda n: n, on_reload=lambda _: False,
    )
    et = ew.text()
    assert "^S" in et and "save" in et, f"^S save clipped at {cols_sz}x{rows_sz}: {et!r}"
    assert "Review:" in et and "Missing auth: openai" in et and "api$" not in et, f"notes clipped at {cols_sz}x{rows_sz}: {et!r}"
PY
ok "lib/tui.py fake-Window suite (cells, UTF-8, ESC drain, 60x16, <56x14, LC_ALL=C, Picker, List, Form, edit_lineup 56x14)"

# 20. bin/oc v2.2.0 features: fallback walk, cross-family, lineup edit/rename/delete, custom models CRUD, Strata card
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import http.server, importlib.machinery, importlib.util, json, os, socket, sys, threading
from pathlib import Path

oc_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", str(oc_path)))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)

cdir = tmp / "v22-cfg"
ddir = tmp / "v22-data"
cdir.mkdir(); ddir.mkdir()
slim_file = cdir / "oh-my-opencode-slim.jsonc"
oc_file = cdir / "opencode.jsonc"

slim_file.write_text('''{
  // Keep top comment!
  "preset": "frontier",
  "disabled_hooks": ["apply-patch"],
  "presets": {
    "frontier": {
      "orchestrator": { "model": ["openai/gpt-6.3-astra", "alibaba-token-plan/qwen4-max"], "variant": "high", "temperature": 0.9 },
      "oracle":       { "model": ["openai/gpt-6.3-astra", "deepseek/deepseek-flash"], "variant": "xhigh" },
      "fixer":        { "model": "deepseek/deepseek-flash", "variant": "high" },
      "designer":     { "model": "alibaba-token-plan/qwen3.8-flash", "variant": "high" },
      "explorer":     { "model": "deepseek/deepseek-flash", "variant": "low" }
    },
    "backup": {
      "orchestrator": { "model": "deepseek/deepseek-flash", "variant": "high" },
      "oracle":       { "model": "deepseek/deepseek-flash", "variant": "high" },
      "fixer":        { "model": "deepseek/deepseek-flash", "variant": "high" },
      "designer":     { "model": "deepseek/deepseek-flash", "variant": "high" },
      "explorer":     { "model": "deepseek/deepseek-flash", "variant": "low" }
    }
  },
  "council": { "default_preset": "default", "presets": { "default": { "gpt": { "model": "openai/gpt-6.3-astra" } } } },
  // Keep ACP agents!
  "acpAgents": { "gemini": { "command": "/usr/bin/gemini", "args": ["--acp"] } }
}
''', encoding="utf-8")

# Fallback walk: openai NOT ready, alibaba-token-plan & deepseek READY -> walks to index 1!
card_fb = oc.build_card_data(cdir, tmp, {"ALIBABA_TOKEN_PLAN_API_KEY": "k", "DEEPSEEK_API_KEY": "k"}, ddir, preset="frontier")
assert card_fb["status"] == "attention", card_fb
assert card_fb["lead"]["provider"] == "alibaba-token-plan" and card_fb["lead"]["model"] == "qwen4-max" and card_fb["lead"]["fallback_index"] == 1
assert card_fb["team"][0]["provider"] == "deepseek" and card_fb["team"][0]["fallback_index"] == 1
# Cross-family check: oracle=deepseek matches fixer=deepseek -> Same-family surfaces ! Attention
assert card_fb["cross_family"] is False and "Same-family" in card_fb["review_note"]
assert any("Same-family" in n for n in card_fb["notes"]), card_fb["notes"]
assert "Review   ! Same-family" in "\n".join(oc.render_lineup_lines(card_fb))

# Explicit {id, variant} fallback array parsing preserves per-model variant on fallback!
obj_ent = {"model": [{"id": "openai/gpt-6.3-astra", "variant": "xhigh"}, {"id": "deepseek/deepseek-flash", "variant": "high"}]}
assert oc.parse_candidates(obj_ent) == [("openai", "gpt-6.3-astra", "xhigh", "openai/gpt-6.3-astra"), ("deepseek", "deepseek-flash", "high", "deepseek/deepseek-flash")]
r_obj = oc.resolve_role("oracle", obj_ent, {"deepseek": "api"})
assert r_obj["model"] == "deepseek-flash" and r_obj["variant"] == "high" and r_obj["fallback_index"] == 1 and r_obj["fallbacks"] == 1, r_obj

# _cycle_role_variant mutates active fallback_index (NOT chain[0]) and clamps out-of-range index
cy_obj = oc._cycle_role_variant(
    {"model": [{"id": "openai/gpt-6.3-astra", "variant": "high"}, {"id": "deepseek/deepseek-flash", "variant": "low"}]},
    1, oc.DEFAULT_VARIANTS, 1,
)
assert cy_obj["model"][0] == {"id": "openai/gpt-6.3-astra", "variant": "high"}, cy_obj
assert cy_obj["model"][1] == {"id": "deepseek/deepseek-flash", "variant": "medium"}, cy_obj
cy_str = oc._cycle_role_variant({"model": ["openai/gpt-6.3-astra", "deepseek/deepseek-flash"], "variant": "high"}, 1, oc.DEFAULT_VARIANTS, 1)
assert cy_str["model"][0] == "openai/gpt-6.3-astra" and cy_str["model"][1] == {"id": "deepseek/deepseek-flash", "variant": "xhigh"}, cy_str
cy_clamp = oc._cycle_role_variant({"model": [{"id": "deepseek/deepseek-flash", "variant": "low"}]}, 9, oc.DEFAULT_VARIANTS, 1)
assert cy_clamp["model"][0]["variant"] == "medium", cy_clamp
# Fallback variant preservation in _set_role_primary and _cycle_role_variant (plus blank-entry index alignment & 2->1 scalar collapse)
sp_dict = oc._set_role_primary(
    {"model": ["openai/gpt-6.3-astra", {"id": "meta/muse-spark-1.3", "variant": "low"}, "deepseek/deepseek-flash"], "variant": "high"},
    "anthropic/claude-opus-5-6", "xhigh",
)
assert oc.parse_candidates(sp_dict) == [
    ("anthropic", "claude-opus-5-6", "xhigh", "anthropic/claude-opus-5-6"),
    ("meta", "muse-spark-1.3", "low", "meta/muse-spark-1.3"),
    ("deepseek", "deepseek-flash", "high", "deepseek/deepseek-flash"),
], sp_dict
sp_col = oc._set_role_primary({"model": ["openai/a", "deepseek/b"], "variant": "high"}, "deepseek/b", "low")
assert sp_col == {"model": "deepseek/b", "variant": "low"}, sp_col
cy_dict_dv = oc._cycle_role_variant({"model": [{"id": "openai/a"}, {"id": "deepseek/b"}], "variant": "high"}, 0, oc.DEFAULT_VARIANTS, 1)
assert oc.parse_candidates(cy_dict_dv) == [("openai", "a", "xhigh", "openai/a"), ("deepseek", "b", "high", "deepseek/b")], cy_dict_dv
cy_blank = oc._cycle_role_variant({"model": ["", "deepseek/deepseek-flash"], "variant": "low"}, 0, oc.DEFAULT_VARIANTS, 1)
assert oc.parse_candidates(cy_blank) == [("deepseek", "deepseek-flash", "medium", "deepseek/deepseek-flash")], cy_blank
# _append_fallback preserves non-empty picked[1] variant even on string-only chain
assert oc._append_fallback(["openai/gpt-6.3-astra"], "deepseek/deepseek-flash", "low") == {"id": "deepseek/deepseek-flash", "variant": "low"}
assert oc._append_fallback(["openai/gpt-6.3-astra"], "deepseek/deepseek-flash", "") == "deepseek/deepseek-flash"

# Cross-family check positive: openai ready -> oracle=openai vs lead=qwen(if changed) or lead=openai; test true cross-family:
oc.save_preset_edit(slim_file, "cross", {
    "orchestrator": {"model": "alibaba-token-plan/qwen4-max", "variant": "xhigh", "temperature": 1.0},
    "oracle": {"model": "openai/gpt-6.3-astra", "variant": "xhigh"},
    "fixer": {"model": "deepseek/deepseek-flash", "variant": "high"},
    "designer": {"model": "alibaba-token-plan/qwen3.8-flash", "variant": "high"},
    "explorer": {"model": "deepseek/deepseek-flash", "variant": "low"},
})
card_cf = oc.build_card_data(cdir, tmp, {"OPENAI_API_KEY": "k", "ALIBABA_TOKEN_PLAN_API_KEY": "k", "DEEPSEEK_API_KEY": "k"}, ddir, preset="cross")
assert card_cf["cross_family"] is True and "Cross-family (openai vs qwen/deepseek)" in card_cf["review_note"], card_cf["review_note"]

# Rename & Delete presets preserving comments, acpAgents, council, disabled_hooks, temperature!
oc.rename_preset_file(slim_file, "cross", "cross-renamed", oc.parse_jsonc(slim_file.read_text())["presets"]["cross"])
oc.delete_preset_file(slim_file, "backup")
raw_after = slim_file.read_text(encoding="utf-8")
assert "// Keep top comment!" in raw_after and "// Keep ACP agents!" in raw_after
parsed_after = oc.parse_jsonc(raw_after)
assert "cross-renamed" in parsed_after["presets"] and "cross" not in parsed_after["presets"] and "backup" not in parsed_after["presets"]
assert parsed_after["acpAgents"]["gemini"]["command"] == "/usr/bin/gemini"
assert parsed_after["council"]["default_preset"] == "default"
assert parsed_after["disabled_hooks"] == ["apply-patch"]
assert parsed_after["presets"]["frontier"]["orchestrator"]["temperature"] == 0.9

# Refuse deleting last remaining preset
oc.delete_preset_file(slim_file, "cross-renamed")
try:
    oc.delete_preset_file(slim_file, "frontier")
    raise AssertionError("allowed deleting last preset")
except ValueError:
    pass

# Custom Models & Providers CRUD (merge-preserving + literal key rejection + SSRF rejection)
oc_file.write_text('''{
  // Keep opencode comment!
  "plugins": ["oh-my-opencode-slim@3.0.9"],
  "permissions": [{ "action": "external_directory", "resource": "*", "effect": "ask" }],
  "providers": {
    "local-gpu-local": {
      "name": "Local GPU Strata",
      "package": "aisdk:@ai-sdk/openai-compatible",
      "settings": { "baseURL": "http://127.0.0.1:18010/v1", "apiKey": "strata-local", "chunkTimeout": 240000, "timeout": false },
      "models": {
        "qwen3.8-flash-next": {
          "modelID": "qwen3.8-flash-next",
          "name": "Qwen3.8",
          "limit": { "context": 524288, "output": 131072 },
          "compatibility": { "reasoningField": "reasoning_content" },
          "capabilities": { "tools": true, "temperature": true, "reasoning": { "supported": true }, "input": ["text", "image"], "output": ["text"] },
          "variants": [{ "id": "xhigh", "body": { "chat_template_kwargs": { "reasoning_effort": "xhigh" } } }]
        }
      }
    }
  }
}
''', encoding="utf-8")

# Reject literal API key and metadata SSRF
for bad_kw in (
    {"auth": "sk-literal-secret-key", "base_url": "http://127.0.0.1:8080/v1"},
    {"auth": "none", "base_url": "http://169.254.169.254/v1"},
):
    try:
        oc.save_custom_model(oc_file, "new-prov", "m1", **bad_kw)
        raise AssertionError(f"should reject {bad_kw}")
    except ValueError:
        pass

# Edit existing model merge-preserving compatibility, variants, temperature, chunkTimeout, comments!
oc.save_custom_model(oc_file, "local-gpu-local", "qwen3.8-flash-next", name="Qwen3.8 Updated", base_url="http://127.0.0.1:18010/v1", auth="none", context=524288, output=131072, vision=True, reasoning=True)
# Add new provider with {env:LOCAL_KEY}
oc.save_custom_model(oc_file, "my-box", "llama-4", name="Llama 4", base_url="http://127.0.0.1:9000/v1", auth="{env:MY_BOX_KEY}", context=131072, output=32768, vision=False, reasoning=True)
raw_oc = oc_file.read_text(encoding="utf-8")
assert "// Keep opencode comment!" in raw_oc
d_oc = oc.parse_jsonc(raw_oc)
assert d_oc["plugins"] == ["oh-my-opencode-slim@3.0.9"] and len(d_oc["permissions"]) == 1
q_m = d_oc["providers"]["local-gpu-local"]["models"]["qwen3.8-flash-next"]
assert q_m["name"] == "Qwen3.8 Updated"
assert q_m["compatibility"] == {"reasoningField": "reasoning_content"}
assert q_m["variants"][0]["id"] == "xhigh" and q_m["capabilities"]["temperature"] is True
assert d_oc["providers"]["local-gpu-local"]["settings"]["chunkTimeout"] == 240000
assert d_oc["providers"]["my-box"]["settings"]["apiKey"] == "{env:MY_BOX_KEY}"
# Clearing auth to "" removes {env:...} apiKey; editing removes stale camelCase baseUrl; orig_mid renames preserving compatibility
oc.save_custom_model(oc_file, "my-box", "llama-4", base_url="http://127.0.0.1:9000/v1", auth="", context=131072, output=32768)
assert "apiKey" not in oc.parse_jsonc(oc_file.read_text())["providers"]["my-box"]["settings"]
oc.save_custom_model(oc_file, "local-gpu-local", "qwen3.8-renamed", orig_mid="qwen3.8-flash-next", name="Qwen Renamed", base_url="http://127.0.0.1:18010/v1", auth="none", context=524288, output=131072, vision=True, reasoning=True)
d_ren = oc.parse_jsonc(oc_file.read_text())["providers"]["local-gpu-local"]["models"]
assert "qwen3.8-renamed" in d_ren and "qwen3.8-flash-next" not in d_ren and d_ren["qwen3.8-renamed"]["compatibility"] == {"reasoningField": "reasoning_content"}
oc.save_custom_model(oc_file, "local-gpu-local", "qwen3.8-flash-next", orig_mid="qwen3.8-renamed", name="Qwen3.8 Updated", base_url="http://127.0.0.1:18010/v1", auth="none", context=524288, output=131072, vision=True, reasoning=True)
# Doctor handles non-list plugins & non-string preset cleanly without crashing
bad_doc_dir = tmp / "bad-doc-cfg"
bad_doc_dir.mkdir()
(bad_doc_dir / "opencode.jsonc").write_text('{"plugins": null}', encoding="utf-8")
(bad_doc_dir / "oh-my-opencode-slim.jsonc").write_text('{"preset": [], "presets": {"a": null}}', encoding="utf-8")
bad_chk = oc.collect_doctor_checks(bad_doc_dir, ddir, tmp / "no-sec")
assert any(lvl == "fail" and "opencode.jsonc" in msg for lvl, msg in bad_chk), bad_chk
assert any(lvl == "fail" and "oh-my-opencode-slim.jsonc" in msg for lvl, msg in bad_chk), bad_chk

# Delete custom model + verify find_model_references
assert oc.find_model_references(cdir, tmp, "deepseek/deepseek-flash")
oc.delete_custom_model(oc_file, "my-box", "llama-4")
assert "llama-4" not in oc.parse_jsonc(oc_file.read_text())["providers"]["my-box"]["models"]

# Add custom model to starter opencode.jsonc (which has no "providers" key yet)
starter_oc = tmp / "starter-opencode.jsonc"
starter_oc.write_text((oc_path.parent.parent / "config" / "opencode" / "opencode.jsonc").read_text(encoding="utf-8"), encoding="utf-8")
oc.save_custom_model(starter_oc, "local-llm", "m1", name="My Local", base_url="http://127.0.0.1:8080/v1", auth="none", context=65536, output=16384, vision=False, reasoning=True)
assert "// Universal instructions" in starter_oc.read_text(encoding="utf-8")
assert oc.parse_jsonc(starter_oc.read_text())["providers"]["local-llm"]["models"]["m1"]["limit"]["context"] == 65536

# cmd_presets malformed JSONC returns exit 1 with clean error: (no traceback) and guards non-dict agents
bad_pdir = tmp / "bad-presets-cfg"
bad_pdir.mkdir()
(bad_pdir / "oh-my-opencode-slim.jsonc").write_text("{corrupt-jsonc", encoding="utf-8")
old_cdir = os.environ.get("OPENCODE_CONFIG_DIR")
os.environ["OPENCODE_CONFIG_DIR"] = str(bad_pdir)
try:
    import io, contextlib
    err_buf = io.StringIO()
    with contextlib.redirect_stderr(err_buf):
        rc_bad = oc.cmd_presets()
    assert rc_bad == 1 and "error:" in err_buf.getvalue() and "Traceback" not in err_buf.getvalue(), (rc_bad, err_buf.getvalue())
    (bad_pdir / "oh-my-opencode-slim.jsonc").write_text('{"preset": "p1", "presets": {"p1": {"agents": null}, "bad": null}}', encoding="utf-8")
    out_buf = io.StringIO()
    with contextlib.redirect_stdout(out_buf):
        rc_null = oc.cmd_presets()
    assert rc_null == 0 and "* p1" in out_buf.getvalue(), (rc_null, out_buf.getvalue())
finally:
    if old_cdir is not None:
        os.environ["OPENCODE_CONFIG_DIR"] = old_cdir

# Live Strata Launch Card integration (idle, busy, mismatch, offline)
state = {"service": "strata", "model": "qwen3.8-flash-next-unsloth-ud-q6_k_xl", "loaded": True,
         "concurrency": {"serving": 1}, "activity": {"in_flight": 0}, "context": {"max_positions": 524288}}
class SH(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b = json.dumps(state).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), SH)
sp = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()
try:
    oc.save_custom_model(oc_file, "local-gpu-local", "qwen3.8-flash-next", name="Qwen3.8", base_url=f"http://127.0.0.1:{sp}/v1", auth="none", context=524288, output=131072, vision=True, reasoning=True)
    oc.save_preset_edit(slim_file, "local", {
        "orchestrator": {"model": "local-gpu-local/qwen3.8-flash-next", "variant": "xhigh"},
        "oracle": {"model": "deepseek/deepseek-flash", "variant": "high"},
        "fixer": {"model": "local-gpu-local/qwen3.8-flash-next", "variant": "high"},
        "designer": {"model": "local-gpu-local/qwen3.8-flash-next", "variant": "high"},
        "explorer": {"model": "local-gpu-local/qwen3.8-flash-next", "variant": "low"},
    })
    oc.core._STRATA_CACHE.clear()
    c_idle = oc.build_card_data(cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, ddir, preset="local", probe_local=True)
    assert c_idle["status"] == "ready" and "local-gpu · qwen3.8-flash-next · idle 0/1 (512K)" in c_idle["strata"], c_idle
    state["activity"]["in_flight"] = 1
    oc.core._STRATA_CACHE.clear()
    c_busy = oc.build_card_data(cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, ddir, preset="local", probe_local=True)
    assert "local-gpu · qwen3.8-flash-next · busy 1/1 (512K)" in c_busy["strata"], c_busy
    state["model"] = "deepseek-v4.1-flash-1017-q6"
    oc.core._STRATA_CACHE.clear()
    c_mis = oc.build_card_data(cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, ddir, preset="local", probe_local=True)
    assert c_mis["status"] == "attention" and any("local-gpu serves deepseek-v4.1-flash (not qwen3.8-flash-next)" in n for n in c_mis["notes"]), c_mis
finally:
    srv.shutdown(); srv.server_close()
oc.core._STRATA_CACHE.clear()
c_off = oc.build_card_data(cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, ddir, preset="local", probe_local=True)
assert c_off["status"] == "attention" and any("local-gpu offline" in n for n in c_off["notes"]), c_off
PY
ok "bin/oc fallback walk, cross-family, lineup CRUD, custom models CRUD, and Strata Launch Card"

# 21. Real PTY Launch Card smoke at 100x30, 80x24, 60x16 + zero __pycache__/*.pyc in repo
python3 -B - "$BIN_DIR/oc" <<'PY'
import fcntl, os, pty, select, struct, subprocess, sys, termios, time

oc_bin = sys.argv[1]
for rows, cols in ((30, 100), (24, 80), (16, 60)):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    env = {**os.environ, "TERM": "xterm-256color"}
    env.pop("OC_NO_TUI", None)
    p = subprocess.Popen([oc_bin], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
    os.close(slave)
    buf = b""
    deadline = time.monotonic() + 3.0
    sent_q = False
    while time.monotonic() < deadline:
        r, _, _ = select.select([master], [], [], 0.15)
        if r:
            try:
                chunk = os.read(master, 4096)
                if not chunk:
                    break
                buf += chunk
            except OSError:
                break
        if not sent_q and b"oc 3.0.1" in buf:
            os.write(master, b"q")
            sent_q = True
        if p.poll() is not None:
            break
    if p.poll() is None:
        os.write(master, b"q")
        p.wait(timeout=2)
    os.close(master)
    assert p.returncode == 0, f"PTY {cols}x{rows} failed rc={p.returncode}"
    assert b"oc 3.0.1" in buf and b"help" in buf, f"PTY {cols}x{rows} missing expected chrome: {buf[:400]!r}"

# Interactive PTY navigation walk-through: Tab -> h (prev preset, NOT Doctor!) -> c (Doctor) -> Esc -> ? -> Esc -> e -> Esc -> M -> Esc -> q
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
env = {**os.environ, "TERM": "xterm-256color"}
env.pop("OC_NO_TUI", None)
p = subprocess.Popen([oc_bin], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
os.close(slave)
buf = b""
def _drain(sec):
    global buf
    end = time.monotonic() + sec
    while time.monotonic() < end:
        r, _, _ = select.select([master], [], [], 0.08)
        if r:
            try:
                c = os.read(master, 4096)
                if not c: break
                buf += c
            except OSError:
                break
_drain(0.35)
os.write(master, b"\t")
_drain(0.22)
os.write(master, b"h")
_drain(0.22)
assert b"Doctor" not in buf, f"h should cycle prev preset, not open Doctor: {buf[-400:]!r}"
for key in (b"c", b"\x1b", b"?", b"\x1b", b"e", b"\x1b", b"M", b"\x1b", b"q"):
    os.write(master, key)
    _drain(0.25)
p.wait(timeout=3)
os.close(master)
assert p.returncode == 0, f"PTY navigation failed rc={p.returncode}"
assert b"Doctor" in buf and b"Edit " in buf and b"^S" in buf and b"save" in buf and b"Custom Models" in buf and b"Help" in buf, f"PTY nav missed screens/^S save: {buf[-600:]!r}"
PY
py_junk="$(find "$REPO_DIR" -name '__pycache__' -o -name '*.pyc')"
[[ -z "$py_junk" ]] || fail "bytecode files left in repo: $py_junk"
ok "PTY Launch Card smoke (100x30, 80x24 incl. ^S save, 60x16) and zero __pycache__/*.pyc in repo"

# 22. Single unified lib/ and public-repo private-name leak check
[[ ! -e "$REPO_DIR/lib/SHA256SUMS" ]] || fail "lib/SHA256SUMS should be removed in unified repo"
LEAK_RE='bt''-lab-|ts\.bin''\.tl|(^|[^A-Za-z0-9_])/(home|Users)/[A-Za-z0-9_-]+'
if grep -rnIE --exclude-dir=.git -- "$LEAK_RE" "$REPO_DIR"; then
  fail "private hostname or local home path leaked into repo"
fi
ok "single unified lib/ and public-repo leak check"

echo "ALL $pass TEST GROUPS PASSED"
