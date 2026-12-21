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
if [[ "${1:-}" == "debug" && "${2:-}" == "agents" && "${3:-}" == "--standalone" ]]; then
  echo '[{"id":"orchestrator"},{"id":"oracle"},{"id":"explorer"},{"id":"fixer"},{"id":"designer"}]'
fi
EOF
chmod +x "$MOCK_BIN/opencode"
export PATH="$MOCK_BIN:$BIN_DIR:$PATH"

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { pass=$((pass + 1)); echo "ok $pass - $*"; }

# 1. install.sh --dry-run, install, idempotency, and --migrate-v1
"$REPO_DIR/install.sh" --dry-run >/dev/null
[[ ! -e "$OPENCODE_CONFIG_DIR/opencode.jsonc" ]] || fail "dry-run wrote config"
"$REPO_DIR/install.sh" >/dev/null
[[ -L "$BIN_DIR/oc" && -x "$BIN_DIR/oc" ]] || fail "BIN_DIR/oc not installed"
echo "// keep-me" >> "$OPENCODE_CONFIG_DIR/opencode.jsonc"
"$REPO_DIR/install.sh" >/dev/null
grep -q "// keep-me" "$OPENCODE_CONFIG_DIR/opencode.jsonc" || fail "re-install overwrote config"
echo '{}' > "$OPENCODE_CONFIG_DIR/opencode.json"
"$REPO_DIR/install.sh" --migrate-v1 >/dev/null
[[ ! -e "$OPENCODE_CONFIG_DIR/opencode.json" ]] || fail "migrate-v1 left opencode.json"
ok "install.sh dry-run, idempotency, and --migrate-v1"

# 2. oc --help, --version, and presets
oc --help | grep -q "oc presets" || fail "oc --help missing presets"
oc --version | grep -q "^oc 2\.0\.0$" || fail "oc --version mismatch"
out="$(oc presets)"
grep -q '^\* balanced' <<<"$out" && grep -q 'openai' <<<"$out" && grep -q 'budget' <<<"$out" || fail "bad presets: $out"
ok "oc --help, --version, and presets"

# 3. oc use <valid> preserves comments/nested keys; <invalid> fails without modifying
oc use openai >/dev/null
grep -q '"preset": "openai"' "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc" || fail "preset not updated"
grep -q 'upstream PR #2055' "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc" || fail "comment lost"
grep -q '"default_preset": "default"' "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc" || fail "nested key altered"
before="$(sha256sum "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc")"
! oc use nonexistent 2>/dev/null || fail "invalid preset succeeded"
[[ "$before" == "$(sha256sum "$OPENCODE_CONFIG_DIR/oh-my-opencode-slim.jsonc")" ]] || fail "invalid preset mutated file"
ok "oc use valid (preserves comments) and invalid (atomic no-op)"

# 4. Secrets env parsing (no injection, inline # comments, quotes, export\t, caller precedence) + oc -p budget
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
TEST_KEEP=from-caller oc -p budget
[[ ! -e "$TMP/pwned" ]] || fail "command substitution executed"
grep -Fq 'ARGS:--standalone|PRESET:budget|DISABLE:|SEC:from-file|KEEP:from-caller|' "$TRACE" || fail "bad trace: $(cat "$TRACE")"
grep -Fq '|DQUOT:double-val|SQUOT:single-val|UNQ:unquoted-val|HASH:bar#baz|TAB:tab-val|ESC:a"b\c|BAD1:|BAD2:|' "$TRACE" || fail "bad secrets parse trace: $(cat "$TRACE")"
ok "oc -p budget + safe secrets parsing (inline comments, quotes, export+tab)"

# 5. oc run -p budget places --standalone AFTER run
: > "$TRACE"
oc run -p budget "hi"
grep -q '^ARGS:run --standalone hi|PRESET:budget|' "$TRACE" || fail "bad run trace: $(cat "$TRACE")"
ok "oc run -p budget places --standalone after run"

# 6. oc --solo and --solo/--preset + --server conflict
: > "$TRACE"
oc --solo
grep -q '^ARGS:--standalone|PRESET:|DISABLE:1|' "$TRACE" || fail "bad solo trace: $(cat "$TRACE")"
: > "$TRACE"
rc=0; oc --solo --server http://127.0.0.1:4096 2>/dev/null || rc=$?
[[ "$rc" -eq 2 && ! -s "$TRACE" ]] || fail "--solo --server should exit 2 without exec (rc=$rc)"
ok "oc --solo and --server conflict guard"

# 7. Subcommand --standalone handling (local-only vs 2-level, global flags, --completions=)
: > "$TRACE"
oc service status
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

# 9. Cross-harness env var alias derivation (including transitive GOOGLE_API_KEY -> GEMINI_API_KEY -> GOOGLE_GENERATIVE_AI_API_KEY)
: > "$TRACE"
env -u META_MODEL_API_KEY -u HF_TOKEN -u GEMINI_API_KEY -u GOOGLE_GENERATIVE_AI_API_KEY -u GOOGLE_API_KEY -u Z_AI_API_KEY -u ZAI_API_KEY -u ZHIPU_API_KEY \
  META_API_KEY=meta-val HUGGINGFACE_API_KEY=hf-val QWEN_TOKEN_PLAN_API_KEY=qwen-val ALIBABA_TOKEN_PLAN_API_KEY=explicit-atp \
  GOOGLE_API_KEY=g-only ZAI_API_KEY=zai-only oc
grep -Fq '|META2:meta-val|HF:hf-val|ATP:explicit-atp|' "$TRACE" || fail "bad alias trace: $(cat "$TRACE")"
grep -Fq '|GEM:g-only|GGAI:g-only|ZHIPU:zai-only' "$TRACE" || fail "bad transitive alias trace: $(cat "$TRACE")"
ok "cross-harness env var alias derivation (incl. transitive GOOGLE_API_KEY)"

# 10. install.sh symlink -> --copy transition and --migrate-v1 --dry-run with broken symlink
COPY_CFG="$TMP/copy-cfg" COPY_BIN="$TMP/copy-bin"
OPENCODE_CONFIG_DIR="$COPY_CFG" BIN_DIR="$COPY_BIN" "$REPO_DIR/install.sh" >/dev/null
[[ -L "$COPY_CFG/bin/oc" && -L "$COPY_CFG/AGENTS.md" ]] || fail "default install did not create symlinks"
OPENCODE_CONFIG_DIR="$COPY_CFG" BIN_DIR="$COPY_BIN" "$REPO_DIR/install.sh" --copy >/dev/null
[[ ! -L "$COPY_CFG/bin/oc" && -f "$COPY_CFG/bin/oc" && -x "$COPY_CFG/bin/oc" ]] || fail "--copy did not replace bin/oc symlink with executable file"
[[ ! -L "$COPY_CFG/AGENTS.md" && -f "$COPY_CFG/AGENTS.md" ]] || fail "--copy did not replace AGENTS.md symlink with regular file"
[[ ! -L "$COPY_CFG/commands/wiki.md" && -f "$COPY_CFG/commands/wiki.md" ]] || fail "--copy did not replace commands symlink with regular file"
ln -s /nonexistent/legacy-target "$COPY_CFG/opencode.json"
dry_out="$(OPENCODE_CONFIG_DIR="$COPY_CFG" BIN_DIR="$COPY_BIN" "$REPO_DIR/install.sh" --migrate-v1 --dry-run)"
grep -q '^(dry-run) \[migrate\]' <<<"$dry_out" || fail "dry-run migrate missing (dry-run) prefix: $dry_out"
[[ -L "$COPY_CFG/opencode.json" ]] || fail "dry-run actually moved broken symlink"
OPENCODE_CONFIG_DIR="$COPY_CFG" BIN_DIR="$COPY_BIN" "$REPO_DIR/install.sh" --migrate-v1 >/dev/null
[[ ! -L "$COPY_CFG/opencode.json" && ! -e "$COPY_CFG/opencode.json" ]] || fail "migrate-v1 failed to move broken symlink"
OPENCODE_CONFIG_DIR="$COPY_CFG" BIN_DIR="$COPY_BIN" "$REPO_DIR/install.sh" --migrate-v1 >/dev/null
ok "install.sh symlink->--copy transition and --migrate-v1 broken symlink"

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
[[ "$(grep -o '"preset"' "$NULL_CFG/oh-my-opencode-slim.jsonc" | wc -l)" -eq 1 ]] || fail "oc use duplicated preset key on null value"

NULL_PRESETS_CFG="$TMP/null-presets-cfg"
mkdir -p "$NULL_PRESETS_CFG"
printf '{"preset": "a", "presets": null}\n' > "$NULL_PRESETS_CFG/oh-my-opencode-slim.jsonc"
! OPENCODE_CONFIG_DIR="$NULL_PRESETS_CFG" oc use a 2>/dev/null || fail "oc use should fail cleanly when presets is null"
ok "oc use symlink-safe atomic write + null JSON edge cases"

echo "ALL $pass TEST GROUPS PASSED"
