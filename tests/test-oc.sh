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
oc --help | grep -q "oc --go" || fail "oc --help missing --go"
oc --version | grep -q "^oc 2\.1\.0$" || fail "oc --version mismatch"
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

# 12. --go / -q bypass, non-TTY direct launch, subcommand -q passthrough, and TUI gate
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
PY
ok "oc --go/-q bypass, non-TTY direct launch, and TUI gate + launch planner"

# 13. Launch Card pure-data lineup builder, provider readiness, council, Solo mode, and v2.1 config fields
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
oc_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oc_mod", importlib.machinery.SourceFileLoader("oc_mod", str(oc_path)))
oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)

cdir, ddir = Path(os.environ["OPENCODE_CONFIG_DIR"]), Path(os.environ["XDG_DATA_HOME"]) / "opencode"
card_unauth = oc.build_card_data(cdir, tmp, {}, ddir, preset="balanced")
assert card_unauth["status"] == "attention" and any("openrouter" in n for n in card_unauth["notes"])

card_ready = oc.build_card_data(cdir, tmp, {"OPENROUTER_API_KEY": "sk-test"}, ddir, preset="balanced")
assert card_ready["status"] == "ready", f"unexpected card: {card_ready}"
text = "\n".join(oc.render_lineup_lines(card_ready))
assert "Mode     Team (oh-my-opencode-slim)" in text
assert "Lead     anthropic/claude-sonnet-5.5 · high · openrouter · ✓" in text
assert "Council  claude (opus-5.5) · gpt (gpt-6.2-sol) · gemini (gemini-4-hydrogen)" in text
assert f"Folder   {tmp}" in text

solo_text = "\n".join(oc.render_lineup_lines(oc.build_card_data(cdir, tmp, {}, ddir, solo=True)))
assert "Mode     Solo (native OpenCode, Slim off)" in solo_text and "Council" not in solo_text

repo_root = oc_path.parent.parent
assert oc.parse_jsonc((repo_root / "config" / "opencode.jsonc").read_text(encoding="utf-8")).get("default_agent") == "orchestrator"
assert oc.parse_jsonc((repo_root / "config" / "oh-my-opencode-slim.jsonc").read_text(encoding="utf-8")).get("freshForIndependentWork") is True
PY
ok "Launch Card lineup builder, provider readiness, Solo mode, and v2.1 config defaults"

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
assert pcard["preset"] == "proj-custom" and pcard["lead"]["fallbacks"] == 1 and pcard["status"] == "ready"
ptext = "\n".join(oc.render_lineup_lines(pcard))
assert "(+1)" in ptext and "(project preset)" in ptext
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

# 16. Doctor service status classification (stopped vs active URL vs non-zero stderr)
python3 -B - "$REPO_DIR/bin/oc" "$TMP" <<'PY'
import importlib.machinery, importlib.util, os, stat, sys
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
    assert len(svc_checks) == 1, f"expected 1 service check, got {svc_checks}"
    return svc_checks[0]

assert run_case("stopped", 'echo "stopped"; exit 0') == ("ok", "opencode service stopped")
lvl, msg = run_case("url", 'echo "http://127.0.0.1:49374"; exit 0')
assert lvl == "warn" and "http://127.0.0.1:49374" in msg and "--standalone" in msg, (lvl, msg)
lvl, msg = run_case("err", 'echo "error: socket failed" >&2; exit 1')
assert lvl == "warn" and "exited 1" in msg and "socket failed" in msg, (lvl, msg)
PY
ok "doctor service status detects active daemon URLs and non-zero errors"

echo "ALL $pass TEST GROUPS PASSED"
