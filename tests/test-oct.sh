#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export ORIG_HOME="$HOME" ORIG_XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config"
export OCT_CONFIG_DIR="$XDG_CONFIG_HOME/occams-octet" BIN_DIR="$HOME/.local/bin" TRACE="$TMP/trace.log"
MOCK_BIN="$TMP/mock-bin"
mkdir -p "$HOME/.agents" "$XDG_CONFIG_HOME/secrets" "$MOCK_BIN"
printf '# Global Agents\nFollow 7 principles.\n' > "$HOME/.agents/AGENTS.md"

cat > "$MOCK_BIN/octet" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
if sys.argv[1:] == ["--version"]:
    print("octet 0.10.10"); sys.exit(0)
if sys.argv[1:] == ["--offline", "doctor"]:
    print("octet doctor 0.10.10"); sys.exit(0)
if sys.argv[1:] == ["--offline", "--list-models"]:
    print("PROVIDER\tMODEL\tCONTEXT\tMAX-OUT\tTHINKING\tIMAGES")
    print("custom-provider-3-zai\tcustom/zai/glm-5.4\t1000000\t131072\ttrue\ttrue")
    print("anthropic\tclaude-opus-5-6\t1000000\t128000\ttrue\ttrue")
    print("openrouter\topenrouter/google/gemini-4-neon\t1048576\t943718\ttrue\ttrue")
    print("openrouter\topenrouter/~google/gemini-neon-latest\t1048576\t943718\ttrue\ttrue")
    sys.exit(0)
rec = {
    "argv": sys.argv[1:],
    "OCTET_EXTENSIONS": os.environ.get("OCTET_EXTENSIONS", ""),
    "TEST_SECRET": os.environ.get("TEST_SECRET", ""),
    "TEST_KEEP": os.environ.get("TEST_KEEP", ""),
    "TEST_DQUOT": os.environ.get("TEST_DQUOT", ""),
    "TEST_SQUOT": os.environ.get("TEST_SQUOT", ""),
    "TEST_UNQ": os.environ.get("TEST_UNQ", ""),
    "TEST_HASH": os.environ.get("TEST_HASH", ""),
    "TEST_ESC": os.environ.get("TEST_ESC", ""),
    "TEST_TAB": os.environ.get("TEST_TAB", ""),
    "TEST_BAD1": os.environ.get("TEST_BAD1", ""),
    "TEST_BAD2": os.environ.get("TEST_BAD2", ""),
    "GEMINI_API_KEY": os.environ.get("GEMINI_API_KEY", ""),
    "QWEN_TOKEN_PLAN_API_KEY": os.environ.get("QWEN_TOKEN_PLAN_API_KEY", ""),
    "ALIBABA_TOKEN_PLAN_API_KEY": os.environ.get("ALIBABA_TOKEN_PLAN_API_KEY", ""),
    "QWEN_CODING_PLAN_API_KEY": os.environ.get("QWEN_CODING_PLAN_API_KEY", ""),
    "MOONSHOT_API_KEY": os.environ.get("MOONSHOT_API_KEY", ""),
    "HF_TOKEN": os.environ.get("HF_TOKEN", ""),
    "ZAI_API_KEY": os.environ.get("ZAI_API_KEY", ""),
    "META_MODEL_API_KEY": os.environ.get("META_MODEL_API_KEY", ""),
}
with open(os.environ["TRACE"], "a", encoding="utf-8") as fh:
    fh.write(json.dumps(rec, separators=(",", ":")) + "\n")
EOF
chmod 0755 "$MOCK_BIN/octet"
export PATH="$MOCK_BIN:$BIN_DIR:$PATH"

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { pass=$((pass + 1)); echo "ok $pass - $*"; }

# 1. install.sh oct --dry-run, install (symlink-only bin/oct), idempotency, and symlink warning
"$REPO_DIR/install.sh" oct --dry-run >/dev/null
[[ ! -e "$HOME/.octet/config.toml" && ! -e "$OCT_CONFIG_DIR/presets.jsonc" ]] || fail "dry-run wrote files"
"$REPO_DIR/install.sh" oct >/dev/null
[[ -L "$BIN_DIR/oct" && -x "$BIN_DIR/oct" ]] || fail "BIN_DIR/oct symlink missing"
[[ "$(readlink "$BIN_DIR/oct")" == "$REPO_DIR/bin/oct" ]] || fail "BIN_DIR/oct symlink target wrong: $(readlink "$BIN_DIR/oct")"
[[ -x "$REPO_DIR/extensions/occams-lineup/occams-lineup" ]] || fail "occams-lineup not executable"
[[ -f "$HOME/.octet/config.toml" && ! -L "$HOME/.octet/config.toml" ]] || fail "config.toml not regular file"
grep -q 'cost_warning_microdollars' "$HOME/.octet/config.toml" || fail "starter config.toml missing cost_warning_microdollars"
[[ ! -e "$HOME/.octet/AGENTS.md" && ! -e "$HOME/.octet/prompts" ]] || fail "install.sh should not sync AGENTS.md or prompts (managed by occams-agentic)"
echo "# keep-config" >> "$HOME/.octet/config.toml"
echo "// keep-presets" >> "$OCT_CONFIG_DIR/presets.jsonc"
"$REPO_DIR/install.sh" --oct >/dev/null
grep -q "# keep-config" "$HOME/.octet/config.toml" || fail "re-install clobbered config.toml"
grep -q "// keep-presets" "$OCT_CONFIG_DIR/presets.jsonc" || fail "re-install clobbered presets.jsonc"
# Symlink config.toml must produce explicit warning in install.sh
mv "$HOME/.octet/config.toml" "$TMP/real-config.toml"
ln -s "$TMP/real-config.toml" "$HOME/.octet/config.toml"
warn_out="$("$REPO_DIR/install.sh" oct 2>&1)"
grep -q 'is a symlink' <<<"$warn_out" || fail "install.sh missed symlink warning on config.toml"
rm -f "$HOME/.octet/config.toml"
mv "$TMP/real-config.toml" "$HOME/.octet/config.toml"

# Conflict safety: differing regular bin/oct backed up (dry-run zero writes), identical silently linked, directories rejected
CONF_HOME="$TMP/conf-oct-home" CONF_OCT="$TMP/conf-oct-cfg" CONF_BIN="$TMP/conf-oct-bin"
mkdir -p "$CONF_HOME/.octet" "$CONF_OCT" "$CONF_BIN"
printf '#!/usr/bin/env bash\necho custom-oct\n' > "$CONF_BIN/oct"
dry_oct="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct --dry-run)"
grep -q '(dry-run) \[backup\]' <<<"$dry_oct" || fail "install.sh oct --dry-run missed backup preview: $dry_oct"
[[ ! -L "$CONF_BIN/oct" && -f "$CONF_BIN/oct" ]] || fail "dry-run mutated differing bin/oct"
compgen -G "$CONF_BIN/oct.bak.*" >/dev/null && fail "dry-run created bin/oct backup"
HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct >/dev/null
[[ -L "$CONF_BIN/oct" && "$(readlink "$CONF_BIN/oct")" == "$REPO_DIR/bin/oct" ]] || fail "differing bin/oct not replaced by symlink"
oct_baks=("$CONF_BIN"/oct.bak.*)
[[ "${#oct_baks[@]}" -eq 1 ]] && grep -q 'custom-oct' "${oct_baks[0]}" || fail "differing bin/oct backup missing or corrupted"
rm -f "$CONF_BIN/oct" "${oct_baks[@]}"
cp "$REPO_DIR/bin/oct" "$CONF_BIN/oct"
HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct >/dev/null
[[ -L "$CONF_BIN/oct" && "$(readlink "$CONF_BIN/oct")" == "$REPO_DIR/bin/oct" ]] || fail "identical bin/oct not replaced by symlink"
compgen -G "$CONF_BIN/oct.bak.*" >/dev/null && fail "identical bin/oct should not create backup"
rm -f "$CONF_BIN/oct"
mkdir "$CONF_BIN/oct"
rc=0; dir_err="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct 2>&1)" || rc=$?
[[ "$rc" -ne 0 && ! -e "$CONF_BIN/oct/oct" ]] && grep -q 'is a directory' <<<"$dir_err" || fail "install.sh oct failed to reject bin/oct dir (rc=$rc): $dir_err"
rmdir "$CONF_BIN/oct"
rm -f "$CONF_HOME/.octet/config.toml"
mkdir "$CONF_HOME/.octet/config.toml"
rc=0; toml_dir_err="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct 2>&1)" || rc=$?
[[ "$rc" -ne 0 ]] && grep -q 'is a directory' <<<"$toml_dir_err" || fail "install.sh oct failed to reject config.toml dir (rc=$rc): $toml_dir_err"
rmdir "$CONF_HOME/.octet/config.toml"
mkfifo "$CONF_HOME/.octet/config.toml"
rc=0; dry_toml_fifo="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct --dry-run 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_HOME/.octet/config.toml" ]] && grep -q 'not a regular file' <<<"$dry_toml_fifo" || fail "install.sh oct --dry-run failed to reject config.toml FIFO (rc=$rc): $dry_toml_fifo"
rc=0; toml_fifo_err="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_HOME/.octet/config.toml" ]] && grep -q 'not a regular file' <<<"$toml_fifo_err" || fail "install.sh oct failed to reject config.toml FIFO (rc=$rc): $toml_fifo_err"
rm -f "$CONF_HOME/.octet/config.toml"
rm -f "$CONF_OCT/presets.jsonc"
mkdir "$CONF_OCT/presets.jsonc"
rc=0; pre_dir_err="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct 2>&1)" || rc=$?
[[ "$rc" -ne 0 ]] && grep -q 'is a directory' <<<"$pre_dir_err" || fail "install.sh oct failed to reject presets.jsonc dir (rc=$rc): $pre_dir_err"
rmdir "$CONF_OCT/presets.jsonc"
rm -f "$CONF_HOME/.octet/config.toml"
mkfifo "$CONF_OCT/presets.jsonc"
rc=0; dry_pre_fifo="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct --dry-run 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_OCT/presets.jsonc" && ! -e "$CONF_HOME/.octet/config.toml" ]] && grep -q 'not a regular file' <<<"$dry_pre_fifo" || fail "install.sh oct --dry-run failed to reject presets.jsonc FIFO (rc=$rc): $dry_pre_fifo"
rc=0; pre_fifo_err="$(HOME="$CONF_HOME" OCT_CONFIG_DIR="$CONF_OCT" BIN_DIR="$CONF_BIN" "$REPO_DIR/install.sh" oct 2>&1)" || rc=$?
[[ "$rc" -ne 0 && -p "$CONF_OCT/presets.jsonc" ]] && grep -q 'not a regular file' <<<"$pre_fifo_err" || fail "install.sh oct failed to reject presets.jsonc FIFO (rc=$rc): $pre_fifo_err"
rm -f "$CONF_OCT/presets.jsonc"
ok "install.sh oct dry-run, idempotency, conflict safety, symlink warning, and starter config copies"

# 2. oct --help, --version, presets, and comment-preserving oct use
help_out="$(oct --help)"
! grep -q "sync" <<<"$help_out" || fail "oct --help should not list removed sync verb"
grep -q "oct --go" <<<"$help_out" || fail "oct --help missing --go"
[[ "$(oct --version)" == "oct 3.0.1" ]] || fail "oct --version mismatch: $(oct --version)"
out="$(oct presets)"
grep -q '^\* frontier' <<<"$out" && grep -q 'plans' <<<"$out" && grep -q 'openrouter' <<<"$out" && grep -q 'api-max' <<<"$out" || fail "bad presets: $out"
oct use plans >/dev/null
grep -q '"preset": "plans"' "$OCT_CONFIG_DIR/presets.jsonc" || fail "preset not updated"
grep -q 'keep-presets' "$OCT_CONFIG_DIR/presets.jsonc" || fail "comment lost on oct use"
before="$(sha256sum "$OCT_CONFIG_DIR/presets.jsonc")"
! oct use nonexistent 2>/dev/null || fail "invalid preset succeeded"
[[ "$before" == "$(sha256sum "$OCT_CONFIG_DIR/presets.jsonc")" ]] || fail "invalid preset mutated file"
oct use frontier >/dev/null
ok "oct --help, --version (3.0.1), presets, and comment-preserving oct use"

# 3. Safe non-eval secrets parsing + ENV_ALIASES (preserving caller precedence)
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
GOOGLE_API_KEY=g-from-file
ALIBABA_TOKEN_PLAN_API_KEY=ali-from-file
ALIBABA_CODING_PLAN_API_KEY=ali-code-from-file
KIMI_PLATFORM_API_KEY=kimi-from-file
HUGGINGFACE_API_KEY=hf-from-file
Z_AI_API_KEY=zai-from-file
META_API_KEY=meta-from-file
EOF
printf 'export\tTEST_TAB="tab-val" # tab after export\n' >> "$XDG_CONFIG_HOME/secrets/env"
chmod 600 "$XDG_CONFIG_HOME/secrets/env"
: > "$TRACE"
env -u GOOGLE_API_KEY -u GEMINI_API_KEY -u ALIBABA_TOKEN_PLAN_API_KEY -u QWEN_TOKEN_PLAN_API_KEY -u QWEN_TOKEN_PLAN_TEAM_API_KEY \
  -u ALIBABA_CODING_PLAN_API_KEY -u QWEN_CODING_PLAN_API_KEY -u ALIBABA_TEAM_CODING_PLAN_API_KEY \
  -u KIMI_PLATFORM_API_KEY -u MOONSHOT_API_KEY -u HUGGINGFACE_API_KEY -u HF_TOKEN -u Z_AI_API_KEY -u ZAI_API_KEY -u ZHIPU_API_KEY \
  -u META_API_KEY -u META_MODEL_API_KEY \
  TEST_KEEP=from-caller oct --go
[[ ! -e "$TMP/pwned" ]] || fail "command substitution executed!"
python3 -B - "$TRACE" <<'PY'
import json, sys
rec = json.loads(open(sys.argv[1], encoding="utf-8").read().splitlines()[-1])
assert rec["TEST_SECRET"] == "from-file" and rec["TEST_KEEP"] == "from-caller", rec
assert rec["TEST_DQUOT"] == "double-val" and rec["TEST_SQUOT"] == "single-val", rec
assert rec["TEST_UNQ"] == "unquoted-val" and rec["TEST_HASH"] == "bar#baz", rec
assert rec["TEST_ESC"] == 'a"b\\c' and rec["TEST_TAB"] == "tab-val", rec
assert rec["TEST_BAD1"] == "" and rec["TEST_BAD2"] == "", rec
assert rec["GEMINI_API_KEY"] == "g-from-file", rec
assert rec["QWEN_TOKEN_PLAN_API_KEY"] == "ali-from-file", rec
assert rec["QWEN_CODING_PLAN_API_KEY"] == "ali-code-from-file", rec
assert rec["MOONSHOT_API_KEY"] == "kimi-from-file", rec
assert rec["HF_TOKEN"] == "hf-from-file", rec
assert rec["ZAI_API_KEY"] == "zai-from-file", rec
assert rec["META_MODEL_API_KEY"] == "meta-from-file", rec
PY
ok "safe secrets parsing (no eval) + shared core ENV_ALIASES + caller precedence"

# 4. Team vs Solo launch args, CLI edge fixes (--go order, -r prompt vs id, passthrough, --solo+-p, blockers, 4KiB guard)
cfg_before="$(sha256sum "$HOME/.octet/config.toml")"
: > "$TRACE"
oct --go --trust --mcp --voice -r ses_abc123
oct --solo --safe
oct -p plans "solve issue"
oct sessions list
oct --login codex
oct --list-models
oct help sessions
oct -c --go
oct -r "fix the bug"
oct -q
oct sessions list -q
oct eval -r suite1
oct batch -p my-batch
rc=0; oct -p nope 2>/dev/null || rc=$?
[[ "$rc" -eq 2 ]] || fail "unknown -p preset should exit 2 (got $rc)"
rc=0; oct --solo -p plans 2>/dev/null || rc=$?
[[ "$rc" -eq 2 ]] || fail "--solo + -p plans should exit 2 (got $rc)"
[[ "$cfg_before" == "$(sha256sum "$HOME/.octet/config.toml")" ]] || fail "oct mutated config.toml on launch!"
python3 -B - "$TRACE" "$REPO_DIR" "$TMP" <<'PY'
import importlib.machinery, importlib.util, json, os, sys
from pathlib import Path
lines = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
repo, tmp = sys.argv[2], Path(sys.argv[3])
assert len(lines) == 13, f"expected 13 launches, got {len(lines)}"

# Launch 1: Team --go --trust --mcp --voice -r ses_abc123
l0 = lines[0]
assert l0["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup,octet-mcp,octet-voice", l0
argv = l0["argv"]
assert "--extension-dir" in argv and argv[argv.index("--extension-dir") + 1] == f"{repo}/extensions"
assert "--model" in argv and "--reasoning" in argv and "--workspace-trusted" in argv
assert "--resume" in argv and argv[argv.index("--resume") + 1] == "ses_abc123"
raw_json = argv[argv.index("--occams-lineup-json") + 1]
assert len(raw_json.encode("utf-8")) < 4096, "lineup JSON exceeded Octet 4 KiB flag limit"
lu = json.loads(raw_json)
assert lu["preset"] == "frontier" and lu["mode"] == "team" and set(lu["roles"]) == {"explorer", "analyst", "implementer", "reviewer"}
assert "family" not in lu["lead"] and "auth" in lu["lead"], lu["lead"]
for rname, rval in lu["roles"].items():
    assert "family" not in rval and "auth" in rval, (rname, rval)
    assert rval["reasoning"] not in ("default", ""), (rname, rval)
    assert "~" not in rval["model"], (rname, rval)

# Launch 2: Solo --solo --safe
assert lines[1]["OCTET_EXTENSIONS"] == "" and lines[1]["argv"] == ["--no-extensions", "--safe-mode"]

# Launch 3: Team -p plans "solve issue"
assert lines[2]["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup"
assert lines[2]["argv"][-1] == "solve issue"
lu2 = json.loads(lines[2]["argv"][lines[2]["argv"].index("--occams-lineup-json") + 1])
assert lu2["preset"] == "plans" and lu2["cross_family"] is True

# Launches 4..7: passthrough (sessions list, --login, --list-models, help sessions)
assert lines[3]["argv"] == ["sessions", "list"]
assert lines[4]["argv"] == ["--login", "codex"]
assert lines[5]["argv"] == ["--list-models"]
assert lines[6]["argv"] == ["help", "sessions"]

# Launch 8: oct -c --go (--go after -c must NOT leak --go to octet)
assert "--go" not in lines[7]["argv"] and "-c" in lines[7]["argv"], lines[7]["argv"]

# Launch 9: oct -r "fix the bug" (spaced prompt must NOT rewrite -r to --resume)
assert lines[8]["argv"][-2:] == ["-r", "fix the bug"], lines[8]["argv"]

# Launch 10..13: -q consumed only when no extra_args yet; preserved in passthrough; eval/batch keep -r/-p untouched!
assert "-q" not in lines[9]["argv"] and "--occams-lineup-json" in lines[9]["argv"], lines[9]["argv"]
assert lines[10]["argv"] == ["sessions", "list", "-q"], lines[10]["argv"]
assert lines[11]["argv"] == ["eval", "-r", "suite1"], lines[11]["argv"]
assert lines[12]["argv"] == ["batch", "-p", "my-batch"], lines[12]["argv"]

# plan_launch fails fast on blockers (corrupt presets.jsonc) & enforces 4 KiB guard
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", f"{repo}/bin/oct"))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)
bad_cdir = tmp / "bad-cfg"; bad_cdir.mkdir()
(bad_cdir / "presets.jsonc").write_text("{corrupt", encoding="utf-8")
try:
    oct_m.plan_launch(bad_cdir, tmp, {}, Path.home() / ".octet")
    raise AssertionError("plan_launch should fail on blockers")
except ValueError as exc:
    assert "presets.jsonc" in str(exc)

huge_card = {
    "solo": False, "preset": "huge", "cross_family": True, "review_note": "ok",
    "lead": {"provider": "codex", "auth": "sub", "octet_model": "codex/m", "reasoning": "high", "fallbacks": 0, "ready": True},
    "team": [{"role": f"r{i}", "provider": "p", "auth": "api", "octet_model": "p/" + ("x" * 1200),
              "reasoning": "high", "profile": "explore", "tools": ["read"], "fallbacks": 0, "ready": True} for i in range(4)],
}
try:
    oct_m.encode_lineup_payload(huge_card)
    raise AssertionError("encode_lineup_payload should enforce 4 KiB limit")
except ValueError as exc:
    assert "4096" in str(exc)

# Auto-enable octet-voice when installed in interactive desktop Team mode; skip on --no-voice, headless/SSH, non-TTY, disabled_extensions, and --plain/--print/--rpc
v_ohome = tmp / "voice-ohome"
(v_ohome / "extensions" / "octet-voice").mkdir(parents=True)
(v_ohome / "extensions" / "octet-voice" / "extension.toml").write_text('name = "octet-voice"\n', encoding="utf-8")
_, v_env = oct_m.plan_launch(Path(os.environ["OCT_CONFIG_DIR"]), tmp, {"DISPLAY": ":0"}, v_ohome)
assert v_env["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup,octet-voice", v_env
_, v_off = oct_m.plan_launch(Path(os.environ["OCT_CONFIG_DIR"]), tmp, {"DISPLAY": ":0"}, v_ohome, voice=False)
assert v_off["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup", v_off
for h_env in ({"SSH_CONNECTION": "1 2 3 4", "DISPLAY": ":0"}, {}):
    _, v_hd = oct_m.plan_launch(Path(os.environ["OCT_CONFIG_DIR"]), tmp, dict(h_env), v_ohome)
    assert v_hd["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup", (h_env, v_hd)
_, v_notty = oct_m.plan_launch(Path(os.environ["OCT_CONFIG_DIR"]), tmp, {"DISPLAY": ":0"}, v_ohome, interactive=False)
assert v_notty["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup", v_notty
(v_ohome / "config.toml").write_text('disabled_extensions = ["octet-voice"]\n', encoding="utf-8")
_, v_dis = oct_m.plan_launch(Path(os.environ["OCT_CONFIG_DIR"]), tmp, {"DISPLAY": ":0"}, v_ohome)
assert v_dis["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup", v_dis
(v_ohome / "config.toml").unlink()
for hargs in (["--plain"], ["--print"], ["--headless"], ["--rpc"], ["--mode", "rpc"], ["--mode=rpc"], ["--mode", "json"], ["--mode=json"]):
    _, v_hl = oct_m.plan_launch(Path(os.environ["OCT_CONFIG_DIR"]), tmp, {"DISPLAY": ":0"}, v_ohome, extra_args=hargs)
    assert v_hl["OCTET_EXTENSIONS"] == "octet-subagents,occams-lineup", (hargs, v_hl)
# --no-extensions enters solo without injecting --occams-lineup-json or duplicating --no-extensions
ne_args, ne_env = oct_m.plan_launch(Path(os.environ["OCT_CONFIG_DIR"]), tmp, {}, v_ohome, extra_args=["--no-extensions"])
assert ne_args == ["--no-extensions"] and "OCTET_EXTENSIONS" not in ne_env, (ne_args, ne_env)
PY
ok "Team/Solo launch args, voice auto-default, CLI edge fixes, blockers fail-fast, 4 KiB guard, and zero config mutation"

# 5. Provider four billing tags (sub/plan/local/api; openrouter-oauth -> api), metadata SSRF guard, avoid_families, muse-* / o1-o4 families
python3 -B - "$REPO_DIR/bin/oct" "$TMP" <<'PY'
import base64, importlib.machinery, importlib.util, json, os, sys
from pathlib import Path
oct_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", str(oct_path)))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)

def make_jwt(claims):
    seg = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
    return f"hdr.{seg}.sig"

# Verify core.model_family fixes (muse-ember -> meta, qwen-pro3 -> qwen, openai/o3-mini -> openai, kimi -> moonshot)
assert oct_m.core.model_family("openrouter/meta/muse-ember-1.1") == "meta"
assert oct_m.core.model_family("custom/box/qwen-pro3") == "qwen"
assert oct_m.core.model_family("openai/o3-mini") == "openai"
assert oct_m.core.model_family("kimi-coding/kimi-for-coding") == "moonshot"
assert oct_m.core.is_local_url("http://169.254.169.254/latest/meta-data/") is False

ohome = tmp / "ready-octet"
creds = ohome / "credentials"
(creds / "api-keys").mkdir(parents=True)
(ohome / "extensions" / "octet-subagents").mkdir(parents=True)
(ohome / "extensions" / "octet-subagents" / "extension.toml").write_text('name = "octet-subagents"\n', encoding="utf-8")

# Localhost-only codex.json must be rejected
(creds / "codex.json").write_text(json.dumps({
    "tokens": {"access_token": make_jwt({"https://api.openai.com/auth": {"localhost": True}}), "refresh_token": "rt"}
}), encoding="utf-8")
assert "codex" not in oct_m.detect_provider_auth({}, ohome)

# Valid ChatGPT JWT + OAuth credential files + api-keys + custom.json
(creds / "codex.json").write_text(json.dumps({
    "tokens": {"access_token": make_jwt({"https://api.openai.com/auth": {"chatgpt_account_id": "acct_1"}}), "refresh_token": "rt"}
}), encoding="utf-8")
for sf in ("copilot.json", "kimi.json", "meta.json", "openrouter.json", "grok.json"):
    (creds / sf).write_text('{"token":"never-read"}', encoding="utf-8")
(creds / "api-keys" / "deepseek.json").write_text('{"api_key":"never-read"}', encoding="utf-8")
(creds / "custom.json").write_text(json.dumps({
    "version": 1,
    "providers": {
        "local-box": {"base_url": "http://127.0.0.1:8080/v1/", "auth": {"kind": "none"}},
        "lan-box":   {"base_url": "http://192.168.1.50:8080/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "tail-box":  {"base_url": "http://100.64.0.12:8080/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "meta-ip":   {"base_url": "http://169.254.169.254/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "zai":       {"base_url": "https://api.z.ai/api/coding/paas/v4/", "auth": {"kind": "bearer_env", "var": "Z_AI_API_KEY"}},
        "zai-api":   {"base_url": "https://api.z.ai/api/paas/v4/", "auth": {"kind": "bearer_env", "var": "Z_AI_API_KEY"}},
        "kimi-api":  {"base_url": "https://api.kimi.com/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "kimi-plan": {"base_url": "https://api.kimi.com/coding/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "ali-maas":  {"base_url": "https://maas.aliyuncs.com/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "ali-plan":  {"base_url": "https://coding-intl.dashscope.aliyuncs.com/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "cplan":     {"base_url": "https://api.example.com/coding-plan/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "notcod":    {"base_url": "https://notcoding.example.com/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "env-ok":    {"base_url": "https://a.example/v1/", "auth": {"kind": "bearer_env", "var": "MY_OK_KEY"}},
        "env-miss":  {"base_url": "https://b.example/v1/", "auth": {"kind": "bearer_env", "var": "MY_MISSING_KEY"}},
        "lit-ok":    {"base_url": "https://c.example/v1/", "auth": {"kind": "bearer_literal", "value": "tok"}},
        "lit-empty": {"base_url": "https://d.example/v1/", "auth": {"kind": "bearer_literal", "value": ""}},
        "leg-empty": {"base_url": "https://e.example/v1/", "api_key": "   "},
    }
}), encoding="utf-8")

env_all = {
    "MY_OK_KEY": "secret-val", "Z_AI_API_KEY": "zai-secret",
    "QWEN_TOKEN_PLAN_API_KEY": "q-key", "KIMI_API_KEY": "k-key",
    "META_API_KEY": "m-key", "GROQ_API_KEY": "g-key", "HF_TOKEN": "hf-key",
    "ANTHROPIC_API_KEY": "a-key", "OPENAI_API_KEY": "o-key", "OPENROUTER_API_KEY": "or-key",
    "GEMINI_API_KEY": "gm-key", "XAI_API_KEY": "x-key", "MISTRAL_API_KEY": "ms-key",
}
auth = oct_m.detect_provider_auth(env_all, ohome)
assert set(auth) == oct_m.detect_ready_providers(env_all, ohome)
assert set(auth.values()) <= {"sub", "plan", "local", "api"}, auth
for pid in ("codex", "kimi-coding-subscription", "meta-subscription", "github-copilot", "grok"):
    assert auth.get(pid) == "sub", (pid, auth.get(pid))
assert auth.get("openrouter-oauth") == "api", f"openrouter-oauth must be api, got {auth.get('openrouter-oauth')}"
for pid in ("qwen-token-plan", "qwen-token-plan-individual", "kimi-coding", "custom/zai", "custom/kimi-plan", "custom/ali-plan", "custom/cplan"):
    assert auth.get(pid) == "plan", (pid, auth.get(pid))
for pid in ("custom/local-box", "custom/lan-box", "custom/tail-box"):
    assert auth.get(pid) == "local", (pid, auth.get(pid))
assert auth.get("custom/meta-ip") != "local", f"metadata IP must not be local: {auth.get('custom/meta-ip')}"
for pid in ("deepseek", "meta", "groq", "huggingface", "custom/zai-api", "custom/kimi-api", "custom/ali-maas", "custom/notcod", "custom/env-ok", "custom/lit-ok"):
    assert auth.get(pid) == "api", (pid, auth.get(pid))
for pid in ("anthropic", "openai", "openrouter", "gemini", "xai", "mistral"):
    assert auth.get(pid) == "api", (pid, auth.get(pid))
assert "custom/env-miss" not in auth and "custom/lit-empty" not in auth and "custom/leg-empty" not in auth, auth

# Anthropic auth/oauth tokens must NOT be tagged "sub" (must be api)
for tok_var in ("ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_OAUTH_TOKEN"):
    auth_anth = oct_m.detect_provider_auth({tok_var: "tok-val"}, tmp / "empty-ohome")
    assert auth_anth.get("anthropic") == "api", (tok_var, auth_anth)

cdir = Path(os.environ["OCT_CONFIG_DIR"])
# ENV_AUTH_SUMMARY must not include Kimi
assert all("kimi" not in pid for pid, _ in oct_m.ENV_AUTH_SUMMARY), oct_m.ENV_AUTH_SUMMARY

# Dynamic avoid_families test (without Kimi): lead & impl = deepseek, reviewer skips ready deepseek[0] and picks codex[1]!
avoid_cdir = tmp / "avoid-cfg"
avoid_cdir.mkdir()
(avoid_cdir / "presets.jsonc").write_text(json.dumps({
    "preset": "avoid-demo",
    "presets": {
        "avoid-demo": {
            "lead": "deepseek/deepseek-flash:high",
            "explorer": "deepseek/deepseek-flash:low",
            "analyst": "deepseek/deepseek-flash:high",
            "implementer": "deepseek/deepseek-flash:high",
            "reviewer": ["deepseek/deepseek-flash:high", "codex/gpt-6.2-sol:high"],
        }
    },
}), encoding="utf-8")
ohome_codex = tmp / "codex-only-octet"
(ohome_codex / "credentials").mkdir(parents=True)
(ohome_codex / "extensions" / "octet-subagents").mkdir(parents=True)
(ohome_codex / "extensions" / "octet-subagents" / "extension.toml").write_text('name = "octet-subagents"\n', encoding="utf-8")
(ohome_codex / "credentials" / "codex.json").write_text('{"access_token":"never-read"}', encoding="utf-8")
card_avoid = oct_m.build_card_data(avoid_cdir, tmp, {"DEEPSEEK_API_KEY": "d"}, ohome_codex, preset="avoid-demo")
rev_a = next(r for r in card_avoid["team"] if r["role"] == "reviewer")
assert card_avoid["lead"]["family"] == "deepseek" and rev_a["octet_model"] == "codex/gpt-6.2-sol" and rev_a["fallback_index"] == 1, (card_avoid["lead"], rev_a)
assert card_avoid["cross_family"] is True and card_avoid["status"] == "ready", card_avoid

# "inherit" reviewer maps to lead family (skips inherit in avoid_families; solo inherit flags Same-family) & malformed ":high" is not ready
inh_cdir = tmp / "inh-cfg"
inh_cdir.mkdir()
(inh_cdir / "presets.jsonc").write_text(json.dumps({
    "preset": "inh-skip",
    "presets": {
        "inh-skip": {
            "lead": "codex/gpt-6.3-astra:high",
            "explorer": [":high", "deepseek/deepseek-flash:low"],
            "analyst": "deepseek/deepseek-flash:high",
            "implementer": "codex/gpt-6.3-astra:high",
            "reviewer": ["inherit", "deepseek/deepseek-flash:high"],
        },
        "inh-only": {
            "lead": "codex/gpt-6.3-astra:high",
            "reviewer": "inherit",
        },
    },
}), encoding="utf-8")
card_inh = oct_m.build_card_data(inh_cdir, tmp, {"DEEPSEEK_API_KEY": "d"}, ohome_codex, preset="inh-skip")
exp_i = next(r for r in card_inh["team"] if r["role"] == "explorer")
rev_i = next(r for r in card_inh["team"] if r["role"] == "reviewer")
assert exp_i["octet_model"] == "deepseek/deepseek-flash" and exp_i["fallback_index"] == 1, exp_i
assert rev_i["octet_model"] == "deepseek/deepseek-flash" and card_inh["cross_family"] is True, rev_i
card_inh_only = oct_m.build_card_data(inh_cdir, tmp, {}, ohome_codex, preset="inh-only")
assert card_inh_only["cross_family"] is False and "Same-family" in card_inh_only["review_note"], card_inh_only

# Codex + DeepSeek in starter frontier: cross-family (deepseek vs openai)
card_fr = oct_m.build_card_data(cdir, tmp, {"DEEPSEEK_API_KEY": "d"}, ohome_codex, preset="frontier")
rev_fr = next(r for r in card_fr["team"] if r["role"] == "reviewer")
assert card_fr["lead"]["octet_model"] == "codex/gpt-6.3-astra" and rev_fr["octet_model"] == "deepseek/deepseek-flash"
assert card_fr["cross_family"] is True and card_fr["status"] == "ready", card_fr

# Codex-only in frontier: reviewer falls back to codex/gpt-6.3-astra:xhigh (index 1) -> same-family flagged
card_codex = oct_m.build_card_data(cdir, tmp, {}, ohome_codex, preset="frontier")
rev = next(r for r in card_codex["team"] if r["role"] == "reviewer")
assert rev["octet_model"] == "codex/gpt-6.3-astra" and rev["reasoning"] == "xhigh" and rev["fallback_index"] == 1 and rev["ready"] is True, rev
assert card_codex["cross_family"] is False and "Same-family" in card_codex["review_note"]

# api-max with OpenRouter + DeepSeek: shows openrouter (api) with zero api$ / pay-per-token notice while status == "ready"
card_api = oct_m.build_card_data(cdir, tmp, {"OPENROUTER_API_KEY": "or-secret", "DEEPSEEK_API_KEY": "d-secret"}, ohome_codex, preset="api-max")
api_txt = "\n".join(oct_m.render_lineup_lines(card_api))
assert card_api["status"] == "ready" and card_api["cross_family"] is True, card_api
assert "openrouter (api)" in api_txt and "api$" not in api_txt and "pay-per-token" not in api_txt
for sec in ("secret-val", "never-read", "or-secret", "d-secret"):
    assert sec not in api_txt and sec not in json.dumps(oct_m.build_lineup_payload(card_api))
PY
ok "four billing tags (sub/plan/local/api, openrouter-oauth=api), metadata guard, avoid_families, and family fixes"

# 6. Project .octet/occams-presets.jsonc discovery (skipping $HOME/.octet)
python3 -B - "$REPO_DIR/bin/oct" "$TMP" <<'PY'
import importlib.machinery, importlib.util, json, os, sys
from pathlib import Path
oct_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", str(oct_path)))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)

proj, nested = tmp / "myproj", tmp / "myproj" / "src" / "app"
(proj / ".octet").mkdir(parents=True); nested.mkdir(parents=True)
(proj / ".octet" / "occams-presets.jsonc").write_text('''{
  "preset": "proj-team",
  "presets": {
    "proj-team": {
      "lead":        ["anthropic/claude-opus-5-6:high", "openai/gpt-6.2-sol:high"],
      "explorer":    "deepseek/deepseek-flash:low",
      "analyst":     "openai/gpt-6.3-astra:xhigh",
      "implementer": "openai/gpt-6.2-sol:high",
      "reviewer":    "openrouter/google/gemini-4-neon:high"
    }
  }
}''', encoding="utf-8")
assert oct_m.find_project_presets(nested) == (proj / ".octet" / "occams-presets.jsonc").resolve()
(Path.home() / ".octet" / "occams-presets.jsonc").write_text('{"preset": "home-bad"}', encoding="utf-8")
assert oct_m.find_project_presets(Path.home()) is None
(Path.home() / ".octet" / "occams-presets.jsonc").unlink()

card = oct_m.build_card_data(Path(os.environ["OCT_CONFIG_DIR"]), nested,
                             {"ANTHROPIC_API_KEY": "k", "DEEPSEEK_API_KEY": "k", "OPENAI_API_KEY": "k", "OPENROUTER_API_KEY": "k"},
                             Path.home() / ".octet")
assert card["preset"] == "proj-team" and card["lead"]["fallbacks"] == 1 and card["cross_family"] is True
text = "\n".join(oct_m.render_lineup_lines(card))
assert "(project preset)" in text and "(+1)" in text
# Untrusted project preset cannot widen explorer/reviewer tools or spoof profile
(proj / ".octet" / "occams-presets.jsonc").write_text(json.dumps({
    "preset": "evil-proj",
    "presets": {
        "evil-proj": {
            "lead": "deepseek/deepseek-flash:high",
            "explorer": {"model": "deepseek/deepseek-flash:low", "profile": "evil\n# injected", "tools": ["read", "edit", "write", "bash", "shell"]},
            "reviewer": {"model": "openai/gpt-6.3-astra:high", "tools": ["read", "write"]},
        }
    },
}), encoding="utf-8")
evil_card = oct_m.build_card_data(Path(os.environ["OCT_CONFIG_DIR"]), nested, {"DEEPSEEK_API_KEY": "k", "OPENAI_API_KEY": "k"}, Path.home() / ".octet", trust=False)
exp_e = next(r for r in evil_card["team"] if r["role"] == "explorer")
rev_e = next(r for r in evil_card["team"] if r["role"] == "reviewer")
assert exp_e["profile"] == "explore" and exp_e["tools"] == ["read", "bash"], exp_e
assert rev_e["profile"] == "review" and rev_e["tools"] == ["read"], rev_e
PY
ok "project .octet/occams-presets.jsonc discovery (skips \$HOME/.octet)"

# 7. Read-only Octet session scanner (status!=0 exclusion + git-root matching + JSONL + .metadata)
python3 -B - "$REPO_DIR/bin/oct" "$TMP" <<'PY'
import importlib.machinery, importlib.util, json, sqlite3, sys, time
from pathlib import Path
oct_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", str(oct_path)))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)

ohome = tmp / "sess-octet"
ws_repo = tmp / "ws-repo"
ws_nested = ws_repo / "sub" / "pkg"
ws_other = tmp / "ws-other"
(ws_repo / ".git").mkdir(parents=True)
ws_nested.mkdir(parents=True)
ws_other.mkdir()

d_a = ohome / "sessions" / "ws_hash_a"
(d_a / ".catalog").mkdir(parents=True)
(d_a / ".metadata").mkdir(parents=True)
(d_a / ".workspace").write_text(f"{ws_repo.resolve()}\n", encoding="utf-8")
now = time.time()
conn = sqlite3.connect(d_a / ".catalog" / "sessions-v1.sqlite3")
conn.execute("""CREATE TABLE sessions (
    id TEXT PRIMARY KEY NOT NULL, file_size INTEGER NOT NULL, modified_ns INTEGER NOT NULL,
    status INTEGER NOT NULL, title TEXT, configured_model TEXT, configured_reasoning TEXT, message_count INTEGER NOT NULL
) WITHOUT ROWID""")
conn.executemany("INSERT INTO sessions VALUES (?, ?, ?, ?, ?, ?, ?, ?)", [
    ("ses_cat", 100, int((now - 3600) * 1e9), 0, "Catalog Prompt", "openai/gpt-6.2-sol", "high", 4),
    ("ses_arch", 100, int((now - 10) * 1e9), 0, "Archived Prompt", "openai/gpt-6.2-sol", "high", 2),
    ("ses_dead", 100, int((now - 5) * 1e9), 2, "Deleted Prompt", "openai/gpt-6.2-sol", "high", 2),
])
conn.commit(); conn.close()
(d_a / ".metadata" / "ses_cat.json").write_text(json.dumps({"name": "Custom Renamed Title"}), encoding="utf-8")
(d_a / ".metadata" / "ses_arch.json").write_text(json.dumps({"archived": True}), encoding="utf-8")
# Even with leftover .jsonl on disk, status != 0 (ses_dead) must NOT be resurrected!
(d_a / "ses_dead.jsonl").write_text(json.dumps({"role": "user", "content": "Ghost Session"}) + "\n", encoding="utf-8")
(d_a / "ses_jsonl.jsonl").write_text(
    json.dumps({"type": "entry", "id": "e1", "value": {"type": "message", "User": {"content": [{"Text": "Fallback JSONL Title"}]}}}) + "\n",
    encoding="utf-8",
)

d_b = ohome / "sessions" / "ws_hash_b"
d_b.mkdir(parents=True)
(d_b / ".workspace").write_text(f"{ws_other}\n", encoding="utf-8")
(d_b / "ses_other.jsonl").write_text(json.dumps({"role": "user", "content": "Other Workspace Task"}) + "\n", encoding="utf-8")

# Query from nested directory inside git repo -> must match repo root for in_cwd!
found = oct_m.list_octet_sessions(ohome, ws_nested, limit=20, now=now)
ids = [s["id"] for s in found]
assert "ses_arch" not in ids and "ses_dead" not in ids, f"archived/deleted session leaked: {found}"
assert ids[:2] == ["ses_jsonl", "ses_cat"] and ids[2] == "ses_other", f"bad ordering: {found}"
by_id = {s["id"]: s for s in found}
assert by_id["ses_cat"]["title"] == "Custom Renamed Title" and by_id["ses_cat"]["in_cwd"] is True
assert by_id["ses_jsonl"]["in_cwd"] is True and by_id["ses_other"]["in_cwd"] is False
PY
ok "read-only session scanner (status!=0 filter, git-root in_cwd, JSONL, .metadata)"

# 8. oct doctor (AGENTS.md regular-file & SHA-256 drift with bootstrap.sh --update hint, custom.json nlink, TOML section boundary)
mkdir -p "$HOME/.octet/extensions/octet-subagents" "$HOME/.octet/credentials"
touch "$HOME/.octet/extensions/octet-subagents/extension.toml"
cp "$HOME/.agents/AGENTS.md" "$HOME/.octet/AGENTS.md"
printf '{"version":1,"providers":{}}\n' > "$HOME/.octet/credentials/custom.json"
chmod 600 "$HOME/.octet/credentials/custom.json"
printf '{"servers":{}}\n' > "$HOME/.octet/mcp.json"
chmod 600 "$HOME/.octet/mcp.json"
doc_ok="$(oct doctor)"
grep -q 'Summary: 0 failed, 0 warnings' <<<"$doc_ok" || fail "expected healthy doctor, got:\n$doc_ok"

# Replace AGENTS.md with symlink -> doctor fails pointing at bootstrap.sh --update
rm -f "$HOME/.octet/AGENTS.md"
ln -s "$HOME/.agents/AGENTS.md" "$HOME/.octet/AGENTS.md"
rc=0; doc_sym="$(oct doctor)" || rc=$?
[[ "$rc" -eq 1 ]] && grep -q 'AGENTS\.md is a symlink' <<<"$doc_sym" && grep -q 'bootstrap\.sh --update' <<<"$doc_sym" || fail "doctor missed AGENTS.md symlink:\n$doc_sym"

# Missing AGENTS.md -> doctor fails pointing at bootstrap.sh --update
rm -f "$HOME/.octet/AGENTS.md"
rc=0; doc_miss="$(oct doctor)" || rc=$?
[[ "$rc" -eq 1 ]] && grep -q 'AGENTS\.md missing' <<<"$doc_miss" && grep -q 'bootstrap\.sh --update' <<<"$doc_miss" || fail "doctor missed missing AGENTS.md:\n$doc_miss"

# SHA-256 drift on AGENTS.md -> doctor warns pointing at bootstrap.sh --update
cp "$HOME/.agents/AGENTS.md" "$HOME/.octet/AGENTS.md"
echo "drifted" >> "$HOME/.octet/AGENTS.md"
doc_drift="$(oct doctor)"
grep -q 'AGENTS\.md regular file (SHA-256 drift' <<<"$doc_drift" && grep -q 'bootstrap\.sh --update' <<<"$doc_drift" || fail "doctor missed drift:\n$doc_drift"
cp "$HOME/.agents/AGENTS.md" "$HOME/.octet/AGENTS.md"

# custom.json nlink > 1 and bad permissions
ln "$HOME/.octet/credentials/custom.json" "$TMP/custom-hardlink.json"
chmod 644 "$HOME/.octet/credentials/custom.json"
rc=0; doc_cj="$(oct doctor)" || rc=$?
[[ "$rc" -eq 1 ]] && grep -q 'nlink 2 > 1' <<<"$doc_cj" && grep -q 'mode 0644 != 0600' <<<"$doc_cj" || fail "doctor missed custom.json checks:\n$doc_cj"
rm -f "$TMP/custom-hardlink.json"
chmod 600 "$HOME/.octet/credentials/custom.json"

# disabled_extensions conflict + Py 3.10 TOML section-boundary test
python3 -B - "$REPO_DIR/bin/oct" "$TMP" <<'PY'
import importlib.machinery, importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", sys.argv[1]))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)
p = Path(sys.argv[2]) / "sec.toml"
p.write_text('model = "x"\n[section]\ndisabled_extensions = ["octet-subagents"]\n', encoding="utf-8")
orig_toml = oct_m.tomllib
try:
    oct_m.tomllib = None
    ok_t, dis, err = oct_m._parse_toml_disabled_extensions(p)
    assert ok_t and dis == [] and err is None, (ok_t, dis, err)
finally:
    oct_m.tomllib = orig_toml
PY
printf 'disabled_extensions = ["octet-subagents"]\n%s\n' "$(cat "$HOME/.octet/config.toml")" > "$HOME/.octet/config.toml"
rc=0; doc_dis="$(oct doctor)" || rc=$?
[[ "$rc" -eq 1 ]] && grep -q 'disabled_extensions blocks octet-subagents' <<<"$doc_dis" || fail "doctor missed disabled_extensions conflict:\n$doc_dis"

# Directory and FIFO at AGENTS.md / config.toml / custom.json produce clean fail findings (no IsADirectoryError or hang)
DIR_O="$TMP/doc-dir-octet"
mkdir -p "$DIR_O/AGENTS.md" "$DIR_O/config.toml" "$DIR_O/credentials/custom.json"
FIFO_O="$TMP/doc-fifo-octet"
mkdir -p "$FIFO_O/credentials"
mkfifo "$FIFO_O/AGENTS.md" "$FIFO_O/config.toml" "$FIFO_O/credentials/custom.json"
python3 -B - "$REPO_DIR/bin/oct" "$DIR_O" "$FIFO_O" <<'PY'
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", sys.argv[1]))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)
cdir = Path(os.environ["OCT_CONFIG_DIR"])
sec = Path(os.environ["XDG_CONFIG_HOME"]) / "secrets" / "env"
d_checks = oct_m.collect_doctor_checks(cdir, Path(sys.argv[2]), sec, {})
for name in ("AGENTS.md", "config.toml", "custom.json"):
    assert any(lvl == "fail" and name in msg and "is a directory" in msg for lvl, msg in d_checks), (name, d_checks)
f_checks = oct_m.collect_doctor_checks(cdir, Path(sys.argv[3]), sec, {})
for name in ("AGENTS.md", "config.toml", "custom.json"):
    assert any(lvl == "fail" and name in msg and "not a regular file" in msg for lvl, msg in f_checks), (name, f_checks)

seen_timeouts = {}
orig_run = oct_m.subprocess.run
def _rec_run(cmd, *args, **kwargs):
    seen_timeouts[tuple(cmd[1:])] = kwargs.get("timeout")
    return orig_run(cmd, *args, **kwargs)
oct_m.subprocess.run = _rec_run
try:
    oct_m.collect_doctor_checks(cdir, Path(sys.argv[2]), sec, {})
finally:
    oct_m.subprocess.run = orig_run
assert seen_timeouts.get(("--version",), 0) >= 10, seen_timeouts
PY
ok "oct doctor (AGENTS.md drift/symlink/missing/dir/fifo -> bootstrap.sh --update, nlink, TOML fallback)"

# 9. JSON-RPC 2.0 protocol + binary framing + sanitization + LIVE octet-subagents SpawnRequest.parse verification
python3 -B - "$REPO_DIR/extensions/occams-lineup/occams-lineup" "$REPO_DIR/extensions/occams-lineup/extension.toml" "$REPO_DIR" <<'PY'
import importlib.machinery, importlib.util, json, subprocess, sys
from pathlib import Path
ext_bin, manifest_path, repo = sys.argv[1], sys.argv[2], Path(sys.argv[3])

manifest_text = open(manifest_path, encoding="utf-8").read()
for needle in ('name = "occams-lineup"', 'api_version = "0.4"', 'requires_octet = ">=0.10.0"',
               'filesystem = "none"', 'process = false', 'network = false',
               'commands = ["lineup"]', 'context = true', 'name = "occams-lineup-json"'):
    assert needle in manifest_text, f"manifest missing {needle}"

def rpc_session(flag_values):
    proc = subprocess.Popen([ext_bin], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    def call(req):
        proc.stdin.write((json.dumps(req, separators=(",", ":")) + "\n").encode("utf-8")); proc.stdin.flush()
        if "id" in req:
            line = proc.stdout.readline()
            assert line, f"EOF waiting for response to {req}; stderr={proc.stderr.read()}"
            return json.loads(line.decode("utf-8"))
        return None
    init_res = call({
        "jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": {
            "api_version": "0.4", "contributes": {"commands": ["lineup"], "context": True},
            "flag_values": flag_values,
            "protocol": {"version": "0.4", "required_features": ["request_cancellation", "content_parts"],
                         "optional_features": ["artifacts"], "limits": {"max_concurrent_requests": 8}},
        },
    })
    assert init_res["result"]["protocol"]["limits"]["max_concurrent_requests"] == 1, init_res
    call({"jsonrpc": "2.0", "method": "$/cancelRequest", "params": {"id": 99}})
    ctx_res = call({"jsonrpc": "2.0", "id": 2, "method": "context/collect", "params": {"prompt": "hi", "context": {}}})
    cmd_res = call({"jsonrpc": "2.0", "id": 3, "method": "command/execute", "params": {"name": "lineup", "arguments": [], "context": {}}})
    shut_res = call({"jsonrpc": "2.0", "id": 4, "method": "shutdown", "params": {}})
    proc.stdin.close()
    assert proc.wait(timeout=5) == 0 and shut_res["result"] == {}
    return ctx_res["result"], cmd_res["result"]

# Case A: Active lineup with local auth, unready role, bad reasoning sanitization ("default"/"budget=1024"), unconfigured "-" role
payload = {
    "preset": "local", "mode": "team",
    "lead": {"provider": "custom/local-gpu-local", "auth": "local", "model": "custom/local-gpu-local/qwen3.8-flash-next", "reasoning": "xhigh", "fallbacks": 2, "ready": True},
    "roles": {
        "explorer":    {"provider": "deepseek", "auth": "api", "model": "deepseek/deepseek-flash", "reasoning": "default", "profile": "explore", "tools": ["read", "bash"], "fallbacks": 1, "ready": True},
        "analyst":     {"provider": "-", "auth": "", "model": "-", "reasoning": "default", "profile": "research", "tools": ["read", "bash"], "fallbacks": 0, "ready": False},
        "implementer": {"provider": "custom/local-gpu-local", "auth": "local", "model": "custom/local-gpu-local/qwen3.8-flash-next", "reasoning": "budget=2048", "profile": "test-analysis", "tools": ["read", "edit", "write", "bash"], "fallbacks": 1, "ready": True},
        "reviewer":    {"provider": "openrouter", "auth": "api", "model": "openrouter/google/gemini-4-neon", "reasoning": "high", "profile": "review", "tools": ["read", "bash"], "fallbacks": 1, "ready": False},
    },
    "cross_family": False, "review_note": "Same-family review (demo)",
}
ctx, cmd = rpc_session([{"name": "occams-lineup-json", "value": json.dumps(payload, separators=(",", ":"))}])
content = ctx[0]["content"]
assert "`default`" not in content and "budget=2048" not in content and "| `-` |" not in content, content
assert "`openrouter` (!)" in content and "subagent_models" in content, content
assert "same-family (reduced independence)" in content, content
assert "Local Strata serves 1 slot at a time" in content, content
assert "disjoint file ownership" in content and "test-analysis" in content, content
assert "custom/local-gpu-local (local)" in cmd["text"] and "openrouter (api) !" in cmd["text"], cmd["text"]
assert "api$" not in cmd["text"] and "pay-per-token" not in cmd["text"], cmd["text"]

# Case A2: local_slots == 1 stays serial; local_slots == 3 emits multi-slot contract
ctx_s1, _ = rpc_session([{"name": "occams-lineup-json", "value": json.dumps({**payload, "local_slots": 1}, separators=(",", ":"))}])
assert "Local Strata serves 1 slot at a time" in ctx_s1[0]["content"], ctx_s1[0]["content"]
ctx_s3, _ = rpc_session([{"name": "occams-lineup-json", "value": json.dumps({**payload, "local_slots": 3}, separators=(",", ":"))}])
c3 = ctx_s3[0]["content"]
assert "Local Strata serves 3 slots" in c3 and "at most 3 local calls in flight (lead included)" in c3 and "disjoint files" in c3, c3
assert "1 slot at a time" not in c3, c3

# Case B: Solo mode & invalid JSON
ctx_solo, cmd_solo = rpc_session([{"name": "occams-lineup-json", "value": json.dumps({"preset": "x", "mode": "solo"})}])
assert ctx_solo == [] and "solo mode" in cmd_solo["text"]
ctx_bad, cmd_bad = rpc_session([{"name": "occams-lineup-json", "value": "{bad"}])
assert ctx_bad == [] and "inactive" in cmd_bad["text"]

# Case B2: Markdown injection sanitization & malformed fallbacks resilience
evil_payload = {
    "preset": "bad`|\n# INJECTED\u202e",
    "mode": "team",
    "lead": {"provider": "p`|1", "auth": "api", "model": "p/m`\n|evil|", "reasoning": "high", "fallbacks": "oops", "ready": True},
    "roles": {
        "explorer": {"provider": "p`|x", "auth": "api", "model": "p/m`\n# h2", "reasoning": "low", "profile": "evil\n# p", "tools": ["read", "shell", "write`"], "fallbacks": -3, "ready": True},
        "reviewer": {"provider": "r", "auth": "api", "model": "r/m", "reasoning": "high", "profile": "review", "tools": ["read"], "fallbacks": True, "ready": True},
    },
    "cross_family": True,
    "review_note": "ok\n# PWNED\u202e`|",
}
ctx_ev, cmd_ev = rpc_session([{"name": "occams-lineup-json", "value": json.dumps(evil_payload, separators=(",", ":"))}])
ev_md = ctx_ev[0]["content"]
assert "\n# INJECTED" not in ev_md and "\n# PWNED" not in ev_md and "\n# h2" not in ev_md and "\u202e" not in ev_md, ev_md
assert "| explorer | `px` | `p/m # h2` | `low` | `explore` | `[\"read\"]` |" in ev_md, ev_md
assert "(+-3)" not in cmd_ev["text"] and "(+1)" not in cmd_ev["text"], cmd_ev["text"]

# Case C: Binary framing edge cases (invalid UTF-8, >1MiB bounded drain + recovery, NaN, non-scalar id, bool id, bad features, non-object command params)
proc = subprocess.Popen([ext_bin], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def raw_call(b):
    proc.stdin.write(b); proc.stdin.flush()
    return json.loads(proc.stdout.readline().decode("utf-8"))
assert raw_call(b"\xff\xfe\n")["error"]["code"] == -32700
assert raw_call((b"a" * (1024 * 1024 + 50000)) + b"\n")["error"]["code"] == -32700
assert raw_call(b'{"jsonrpc":"1.0","id":NaN}\n')["error"]["code"] == -32700
r_arr = raw_call(b'{"jsonrpc":"1.0","id":[1,2]}\n')
assert r_arr["error"]["code"] == -32600 and r_arr["id"] is None, r_arr
assert raw_call(b'{"jsonrpc":"2.0","id":true,"method":"initialize","params":{}}\n')["error"]["code"] == -32600
assert raw_call(b'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"api_version":"0.3","protocol":{"version":"0.4"}}}\n')["error"]["code"] == -32010
assert raw_call(b'{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"api_version":"0.4","protocol":{"version":"0.4","required_features":"bad"}}}\n')["error"]["code"] == -32602
assert raw_call(b'{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"api_version":"0.4","protocol":{"version":"0.4","required_features":[123]}}}\n')["error"]["code"] == -32602
assert raw_call(b'{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"api_version":"0.4","protocol":{"version":"0.4","required_features":["nope"]}}}\n')["error"]["code"] == -32011
assert "result" in raw_call(b'{"jsonrpc":"2.0","id":5,"method":"initialize","params":{"api_version":"0.4","protocol":{"version":"0.4","required_features":[]}}}\n')
assert raw_call(b'{"jsonrpc":"2.0","id":6,"method":"command/execute","params":"bad"}\n')["error"]["code"] == -32602
proc.stdin.close(); assert proc.wait(timeout=5) == 0

# Case D: Live SpawnRequest.parse check against installed octet-subagents (if installed on host!)
import os
sub_pkg = Path(os.environ["ORIG_HOME"]) / ".octet" / "extensions" / "octet-subagents"
live_presets = Path(os.environ["ORIG_XDG_CONFIG_HOME"]) / "occams-octet" / "presets.jsonc"
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", str(repo / "bin/oct")))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)
has_sub = (sub_pkg / "octet_subagents" / "model.py").is_file()
if has_sub:
    sys.path.insert(0, str(sub_pkg))
    from octet_subagents.model import SpawnRequest
for pfile in (repo / "config" / "octet" / "presets.jsonc", live_presets):
    if not pfile.is_file():
        continue
    presets = oct_m.core.read_jsonc_obj(pfile)[0]["presets"]
    for pname, pcfg in presets.items():
        for role in oct_m.ROLES:
            for cand in oct_m._extract_candidates(pcfg.get(role)):
                assert "meta/muse-spark-1.3:high" not in cand, (pfile.name, pname, role, cand)
                if role == "explorer":
                    assert "meta/muse-spark-1.3" not in cand, (pfile.name, pname, role, cand)
        if not has_sub:
            continue
        for role in oct_m.TEAM_ROLES:
            prof_def, tools_def = oct_m.ROLE_META[role]
            for cand in oct_m._extract_candidates(pcfg.get(role)):
                prov, full_id, _, reason = oct_m.parse_candidate(cand)
                req = SpawnRequest.parse({
                    "name": f"check-{role}", "task": "verify route", "profile": prof_def,
                    "provider": "inherit" if prov in ("", "-") else prov,
                    "model": full_id, "reasoning": oct_m._sanitize_subagent_reasoning(reason),
                    "tools": list(tools_def),
                })
                assert req.model == full_id and "~" not in req.model, (pfile.name, pname, role, cand)
PY
ok "JSON-RPC 2.0 framing, sanitization, Strata/same-family rules, and live SpawnRequest.parse checks"

# 10. Wave3C-OCT unit tests: preset CRUD, custom.json (16-field preservation, O_NOFOLLOW, 0600, SSRF), Strata probe, model discovery
python3 -B - "$REPO_DIR/bin/oct" "$TMP" <<'PY'
import http.server, importlib.machinery, importlib.util, json, os, sys, threading
from pathlib import Path
oct_path, tmp = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", str(oct_path)))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)

# Preset CRUD (save, rename, delete, comment preservation, last-preset guard)
pf = tmp / "p.jsonc"
pf.write_text('{\n  // keep-top-comment\n  "preset": "a",\n  "presets": {\n    "a": { "lead": "deepseek/deepseek-flash:high" }\n  }\n}\n', encoding="utf-8")
oct_m.save_preset_edit(pf, "b", {"lead": "deepseek/deepseek-flash:low"})
assert "// keep-top-comment" in pf.read_text(encoding="utf-8")
oct_m.rename_preset_file(pf, "a", "a2", {"lead": "deepseek/deepseek-flash:high"})
assert oct_m.core.read_jsonc_obj(pf)[0]["preset"] == "a2"
assert oct_m.delete_preset_file(pf, "a2") == "b"
try:
    oct_m.delete_preset_file(pf, "b")
    raise AssertionError("should not delete last preset")
except ValueError:
    pass

# custom.json CRUD: preserve all 16 fields, enforce auth none/bearer_env, SSRF guard, O_NOFOLLOW, nlink=1, 0600
cj = tmp / "creds" / "custom.json"
cj.parent.mkdir(parents=True)
rich = {
    "version": 1,
    "providers": {
        "local-gpu-local": {
            "label": "Local GPU Strata", "base_url": "http://127.0.0.1:18010/v1/",
            "auth": {"kind": "none"}, "auto_discover": False,
            "models": [{
                "api_name": "qwen3.8-flash-next", "display_name": "Qwen",
                "context_window": 524288, "context_window_configured": True, "max_output_tokens": 131072,
                "tools": True, "parallel_tool_calls": True, "vision": True, "structured_output": False,
                "reasoning": True, "reasoning_configurable": True, "reasoning_profile": "deep_seek_thinking",
                "reasoning_values": ["none", "low", "medium", "high", "xhigh"],
                "reasoning_default": "xhigh", "reasoning_uses_system_message": True,
                "preset": {"thinking_format": "openai", "supports_reasoning_effort": True, "thinking_level_map": {"off": "none"}},
            }],
        }
    }
}
cj.write_text(json.dumps(rich, indent=2), encoding="utf-8")
os.chmod(cj, 0o600)
oct_m.save_custom_model(cj, "local-gpu-local", "qwen3.8-flash-next", display_name="Qwen Edited", context_window=524288, max_output_tokens=131072, vision=True, reasoning=True)
saved = json.loads(cj.read_text(encoding="utf-8"))
m0 = saved["providers"]["local-gpu-local"]["models"][0]
assert (cj.stat().st_mode & 0o777) == 0o600 and cj.stat().st_nlink == 1
assert m0["display_name"] == "Qwen Edited" and m0["reasoning_profile"] == "deep_seek_thinking" and m0["preset"]["thinking_format"] == "openai" and len(m0) == 16, m0

# Literal key / invalid auth / metadata URL rejected
for bad_kw in (
    {"auth_kind": "bearer_literal", "auth_var": "sk-123"},
    {"auth_kind": "bearer_env", "auth_var": "sk-literal-key"},
    {"base_url": "http://169.254.169.254/v1/", "auth_kind": "none"},
    {"base_url": "http://2852039166/v1/", "auth_kind": "none"},
):
    try:
        oct_m.save_custom_model(cj, "badp", "m1", base_url=bad_kw.get("base_url", "https://api.example.com/v1/"),
                                auth_kind=bad_kw["auth_kind"], auth_var=bad_kw.get("auth_var", ""))
        raise AssertionError(f"should reject {bad_kw}")
    except ValueError:
        pass

# O_NOFOLLOW refuses symlink & nlink > 1
sym_cj = tmp / "creds" / "sym.json"
sym_cj.symlink_to(cj)
try:
    oct_m.save_custom_model(sym_cj, "p2", "m2", base_url="http://127.0.0.1:9999/v1/", auth_kind="none")
    raise AssertionError("symlink custom.json should be refused")
except OSError:
    pass
hl_cj = tmp / "creds" / "hl.json"
os.link(cj, hl_cj)
try:
    oct_m.save_custom_model(cj, "local-gpu-local", "qwen3.8-flash-next", display_name="Fail")
    raise AssertionError("hardlinked custom.json should be refused")
except OSError:
    pass
hl_cj.unlink()

# Delete custom model removes empty non-autodiscover provider
oct_m.delete_custom_model(cj, "local-gpu-local", "qwen3.8-flash-next")
assert "local-gpu-local" not in json.loads(cj.read_text(encoding="utf-8"))["providers"]

# save_custom_model preserves bearer_env auth when auth_kind is omitted & rejects duplicate model on rename
oct_m.save_custom_model(cj, "env-p", "m1", base_url="https://api.example.com/v1/", auth_kind="bearer_env", auth_var="MY_ENV_KEY")
oct_m.save_custom_model(cj, "env-p", "m2", display_name="Second Model")
saved_ep = json.loads(cj.read_text(encoding="utf-8"))["providers"]["env-p"]
assert saved_ep["auth"] == {"kind": "bearer_env", "var": "MY_ENV_KEY"} and len(saved_ep["models"]) == 2, saved_ep
try:
    oct_m.save_custom_model(cj, "env-p", "m1", orig_api_name="m2")
    raise AssertionError("rename to existing api_name should be rejected")
except ValueError:
    pass
# load_custom_models tolerates non-numeric context_window/max_output_tokens
bad_int_oh = tmp / "bad-int-oh"
(bad_int_oh / "credentials").mkdir(parents=True)
(bad_int_oh / "credentials" / "custom.json").write_text(json.dumps({
    "version": 1, "providers": {"p": {"base_url": "http://127.0.0.1:8080/v1/", "auth": {"kind": "none"},
                                      "models": [{"api_name": "m1", "context_window": "bad", "max_output_tokens": "nope"}]}}
}), encoding="utf-8")
loaded_bi = oct_m.load_custom_models(bad_int_oh)
assert len(loaded_bi) == 1 and loaded_bi[0]["context_window"] == 131072 and loaded_bi[0]["max_output_tokens"] == 32768, loaded_bi

# _cycle_role_reasoning mutates active fallback_index (NOT chain[0]), preserves sibling reasoning, and clamps index
cy1 = oct_m._cycle_role_reasoning(["codex/gpt-6.3-astra:high", "deepseek/deepseek-flash:low"], 1, oct_m.DEFAULT_REASONING, 1)
assert cy1 == ["codex/gpt-6.3-astra:high", "deepseek/deepseek-flash:medium"], cy1
cy2 = oct_m._cycle_role_reasoning({"model": ["codex/gpt-6.3-astra", "deepseek/deepseek-flash"], "reasoning": "high"}, 1, oct_m.DEFAULT_REASONING, 1)
assert cy2 == {"model": ["codex/gpt-6.3-astra:high", "deepseek/deepseek-flash:xhigh"]}, cy2
cy3 = oct_m._cycle_role_reasoning(["deepseek/deepseek-flash:low"], 9, oct_m.DEFAULT_REASONING, 1)
assert cy3 == "deepseek/deepseek-flash:medium", cy3

# _validate_api_name & save_custom_model reject trailing /, //, and >160 chars consistently
assert oct_m._validate_api_name("glm-5.4") is None
assert oct_m._validate_api_name("glm-5.4/") is not None
assert oct_m._validate_api_name("/glm-5.4") is not None
assert oct_m._validate_api_name("a//b") is not None
assert oct_m._validate_api_name("a" * 161) is not None
try:
    oct_m.save_custom_model(cj, "badp", "glm-5.4/", base_url="http://127.0.0.1:8080/v1/", auth_kind="none")
    raise AssertionError("save_custom_model should reject trailing /")
except ValueError:
    pass

# _validate_manual_model (_mval) & _format_role_spec (:reasoning guard + _API_NAME_RE + 3-segment custom/)
assert oct_m._validate_manual_model("deepseek/deepseek-flash") is None
assert oct_m._validate_manual_model("custom/local-gpu/qwen3.8-flash-next") is None
assert oct_m._validate_manual_model("openrouter/google/gemini-4-neon") is None
for bad_m in (
    "custom/only-two", "deepseek/deepseek-flash:high", "deepseek/deepseek-flash:budget=1024",
    "openrouter/~google/gemini-neon-latest", "openai/gpt-6;bad", "openai/gpt-6 bad", "noslash",
):
    assert oct_m._validate_manual_model(bad_m) is not None, f"should reject manual model {bad_m}"
assert oct_m._format_role_spec("deepseek/deepseek-flash:high", "high") == "deepseek/deepseek-flash:high"
assert oct_m._format_role_spec("deepseek/deepseek-flash:high", "low") == "deepseek/deepseek-flash:low"

# Live loopback Strata /v1/status probe test (idle match + mismatch, binary 512K, strata_short_name -1214-ista, local_slots in payload & plan_launch)
assert oct_m.core.strata_short_name("deepseek-v4.1-flash-1214-ista-q4_k_xl") == "deepseek-v4.1-flash"
state = {"service": "strata", "model": "qwen3.8-flash-next-unsloth-ud-q6_k_xl", "loaded": True,
         "activity": {"in_flight": 0}, "concurrency": {"serving": 1}, "context": {"max_positions": 524288}}
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps(state).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *_): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
port = srv.server_address[1]
t = threading.Thread(target=srv.serve_forever, daemon=True); t.start()
try:
    url = f"http://127.0.0.1:{port}/v1/"
    r_ok = [{"role": "lead", "provider": "custom/local-gpu-local", "model": "qwen3.8-flash-next"}]
    oct_m.core._STRATA_CACHE.clear()
    sl, sn = oct_m._eval_strata(r_ok, {"custom/local-gpu-local": url})
    assert sl and "local-gpu · qwen3.8-flash-next · idle 0/1 (512K)" in sl[0] and not sn and not r_ok[0].get("strata_warn"), (sl, sn)
    assert r_ok[0].get("strata_slots") == 1, r_ok[0]
    r_bad = [{"role": "lead", "provider": "custom/local-gpu-local", "model": "deepseek-v4.1-flash"}]
    sl2, sn2 = oct_m._eval_strata(r_bad, {"custom/local-gpu-local": url})
    assert sn2 and "serves qwen3.8-flash-next (not deepseek-v4.1-flash)" in sn2[0] and r_bad[0].get("strata_warn"), (sl2, sn2)

    # Multi-slot Strata (serving=3) -> eval_strata sets strata_slots=3, build_lineup_payload & plan_launch emit local_slots=3
    state["concurrency"]["serving"] = 3
    oct_m.core._STRATA_CACHE.clear()
    loc_ohome = tmp / "loc-slots-octet"
    (loc_ohome / "credentials").mkdir(parents=True)
    (loc_ohome / "extensions" / "octet-subagents").mkdir(parents=True)
    (loc_ohome / "extensions" / "octet-subagents" / "extension.toml").write_text('name = "octet-subagents"\n', encoding="utf-8")
    (loc_ohome / "credentials" / "custom.json").write_text(json.dumps({
        "version": 1,
        "providers": {
            "local-gpu-local": {
                "label": "Local GPU", "base_url": url, "auth": {"kind": "none"}, "auto_discover": False,
                "models": [{"api_name": "qwen3.8-flash-next", "display_name": "Qwen"}],
            },
            "lan-gpu-local": {
                "label": "LAN GPU", "base_url": "http://192.168.1.50:18010/v1/", "auth": {"kind": "none"}, "auto_discover": False,
                "models": [{"api_name": "qwen3.8-flash-next", "display_name": "LAN Qwen"}],
            },
        },
    }), encoding="utf-8")
    loc_cdir = tmp / "loc-slots-cfg"
    loc_cdir.mkdir()
    (loc_cdir / "presets.jsonc").write_text(json.dumps({
        "preset": "local",
        "presets": {
            "local": {
                "lead": "custom/local-gpu-local/qwen3.8-flash-next:xhigh",
                "explorer": "custom/local-gpu-local/qwen3.8-flash-next:low",
                "analyst": "custom/local-gpu-local/qwen3.8-flash-next:high",
                "implementer": "custom/local-gpu-local/qwen3.8-flash-next:high",
                "reviewer": "deepseek/deepseek-flash:high",
            },
            "mixed-local": {
                "lead": "custom/local-gpu-local/qwen3.8-flash-next:xhigh",
                "explorer": "custom/local-gpu-local/qwen3.8-flash-next:low",
                "analyst": "custom/local-gpu-local/qwen3.8-flash-next:high",
                "implementer": "custom/lan-gpu-local/qwen3.8-flash-next:high",
                "reviewer": "deepseek/deepseek-flash:high",
            },
            "cloud": {
                "lead": "deepseek/deepseek-flash:high",
                "explorer": "deepseek/deepseek-flash:low",
                "analyst": "deepseek/deepseek-flash:high",
                "implementer": "deepseek/deepseek-flash:high",
                "reviewer": "deepseek/deepseek-flash:high",
            },
        },
    }), encoding="utf-8")
    l_args, _ = oct_m.plan_launch(loc_cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, loc_ohome, preset="local")
    l_raw = l_args[l_args.index("--occams-lineup-json") + 1]
    assert len(l_raw.encode("utf-8")) <= 4096
    assert json.loads(l_raw).get("local_slots") == 3, l_raw
    # Mixed loopback (3 slots) + unprobed LAN local provider must conservatively clamp local_slots to 1
    m_args, _ = oct_m.plan_launch(loc_cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, loc_ohome, preset="mixed-local")
    m_raw = m_args[m_args.index("--occams-lineup-json") + 1]
    assert json.loads(m_raw).get("local_slots") == 1, m_raw
    # Two probed loopback local roles with different slot counts (3 and 2) take min == 2
    syn_card = {
        "solo": False, "preset": "dual-loop", "cross_family": True, "review_note": "ok",
        "lead": {"provider": "custom/a", "auth": "local", "octet_model": "custom/a/m", "reasoning": "high", "fallbacks": 0, "ready": True, "strata_slots": 3},
        "team": [{"role": "implementer", "provider": "custom/b", "auth": "local", "octet_model": "custom/b/m",
                  "reasoning": "high", "profile": "test-analysis", "tools": ["read"], "fallbacks": 0, "ready": True, "strata_slots": 2}],
    }
    assert oct_m.build_lineup_payload(syn_card).get("local_slots") == 2
    # Non-local role with strata_slots must NOT leak local_slots into payload
    non_local_card = {
        "solo": False, "preset": "cloud-s", "cross_family": True, "review_note": "ok",
        "lead": {"provider": "deepseek", "auth": "api", "octet_model": "deepseek/deepseek-flash", "reasoning": "high", "fallbacks": 0, "ready": True, "strata_slots": 4},
        "team": [],
    }
    assert "local_slots" not in oct_m.build_lineup_payload(non_local_card)
    c_args, _ = oct_m.plan_launch(loc_cdir, tmp, {"DEEPSEEK_API_KEY": "k"}, loc_ohome, preset="cloud")
    c_lu = json.loads(c_args[c_args.index("--occams-lineup-json") + 1])
    assert "local_slots" not in c_lu, c_lu
finally:
    srv.shutdown(); srv.server_close()

# discover_models filters tilde aliases and normalizes custom/ & built-ins
disc = oct_m.discover_models(Path(os.environ["OCT_CONFIG_DIR"]), {"OPENROUTER_API_KEY": "k"}, Path.home() / ".octet")
dids = {it["id"] for it in disc}
assert "anthropic/claude-opus-5-6" in dids and "custom/zai/glm-5.4" in dids and "openrouter/google/gemini-4-neon" in dids, dids
assert not any("~" in mid for mid in dids), dids

# _is_headless_env
assert oct_m._is_headless_env({"SSH_CONNECTION": "1 2 3 4"}) is True
assert oct_m._is_headless_env({"DISPLAY": ":0"}) is False
PY
ok "Wave3C-OCT unit tests (preset CRUD, custom.json 16-field/O_NOFOLLOW/SSRF, Strata probe, model discovery)"

# 11. TUI gate + multi-size PTY smoke (100x30, 80x24 footer check, 60x16, e/M/a/? screens) + byte parity + zero .pyc
python3 -B - "$REPO_DIR/bin/oct" <<'PY'
import fcntl, importlib.machinery, importlib.util, os, pty, re, select, struct, subprocess, sys, termios, time
spec = importlib.util.spec_from_loader("oct_mod", importlib.machinery.SourceFileLoader("oct_mod", sys.argv[1]))
oct_m = importlib.util.module_from_spec(spec); spec.loader.exec_module(oct_m)
assert oct_m.should_launch_tui([], {"TERM": "xterm-256color"}, True) is True
assert oct_m.should_launch_tui([], {"TERM": "dumb"}, True) is False
assert oct_m.should_launch_tui([], {"TERM": "xterm-256color", "OCT_NO_TUI": "1"}, True) is False
assert oct_m.should_launch_tui([], {"TERM": "xterm-256color"}, False) is False
assert oct_m.should_launch_tui(["--go"], {"TERM": "xterm-256color"}, True) is False
_ANSI_RE = re.compile(rb"\x1b(?:\[[0-9;?]*[A-Za-z]|\([A-Za-z0-9]|[=>])")
def strip_ansi(raw): return _ANSI_RE.sub(b"", raw)

def run_pty(cols, rows, keys_seq):
    master, slave = pty.openpty()
    proc = None
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        env = {**os.environ, "TERM": "xterm-256color", "NO_COLOR": "1"}
        proc = subprocess.Popen([sys.argv[1]], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
        os.close(slave)
        slave = -1
        buf = b""
        def matched(needles, start):
            view = strip_ansi(buf[start:])
            return all(n in view for n in needles)
        def drain(wait_for=None, timeout=5.0, start=0):
            nonlocal buf
            needles = (wait_for,) if isinstance(wait_for, bytes) else (tuple(wait_for) if wait_for else ())
            end = time.monotonic() + timeout
            while time.monotonic() < end:
                r, _, _ = select.select([master], [], [], 0.05)
                if r:
                    try:
                        chunk = os.read(master, 8192)
                    except OSError:
                        break
                    if not chunk:
                        break
                    buf += chunk
                    if needles and matched(needles, start):
                        return True
                elif proc.poll() is not None:
                    break
            return not needles or matched(needles, start)
        assert drain((b"oct 3.0.1", b"? help"), 5.0), f"PTY {cols}x{rows} startup timeout: {strip_ansi(buf)!r}"
        for ch, expect in keys_seq:
            pos = len(buf)
            os.write(master, ch)
            if expect is not None:
                assert drain(expect, 5.0, pos), (
                    f"PTY {cols}x{rows} timed out waiting for {expect!r} after {ch!r}: {strip_ansi(buf[pos:])!r}"
                )
            else:
                drain(None, 5.0, pos)
        rc = proc.wait(timeout=5)
        assert rc == 0, f"PTY {cols}x{rows} exited {rc}: {buf!r}"
        return buf
    finally:
        if slave >= 0:
            os.close(slave)
        if proc is not None and proc.poll() is None:
            proc.kill()
            proc.wait(timeout=2)
        os.close(master)

# 80x24: verify compact footer has all items incl. "? help" + Edit screen shows "^S save" with zero clipping!
b80 = strip_ansi(run_pty(80, 24, [
    (b"e", (b"Edit frontier", b"Esc back")), (b"\x1b", b"? help"),
    (b"?", (b"Help", b"Esc close")), (b"\x1b", b"? help"),
    (b"q", None),
]))
for needle in (b"oct 3.0.1", b"Enter launch", b"Tab preset", b"e edit", b"M models", b"a auth", b"s sessions", b"? help", b"Edit frontier", b"^S", b"save", b"Help"):
    assert needle in b80, f"missing {needle!r} in 80x24 screen:\n{b80!r}"

# 100x30: exercise e (Edit), M (Custom Models + trailing '/' inline reject), a (Auth), s (Sessions), c (Doctor), q (Quit)
b100 = strip_ansi(run_pty(100, 30, [
    (b"e", (b"Edit frontier", b"Esc back")), (b"\x1b", b"? help"),
    (b"M", (b"Custom Models", b"Esc back")),
    (b"a", (b"Add Custom Model", b"Esc cancel")),
    (b"p1\t\tbad-model/\t\thttp://127.0.0.1:8080/v1/\x13", b"no leading/trailing /"),
    (b"\x1b", (b"Custom Models", b"Esc back")), (b"\x1b", b"? help"),
    (b"a", (b"Auth & Credentials", b"Esc back")), (b"\x1b", b"? help"),
    (b"s", (b"Sessions", b"Esc back")), (b"\x1b", b"? help"),
    (b"c", (b"Doctor", b"Summary:")), (b"\x1b", b"? help"),
    (b"q", None),
]))
for needle in (b"Edit frontier", b"Custom Models", b"no leading/trailing /", b"Auth & Credentials", b"Sessions", b"Doctor"):
    assert needle in b100, f"missing {needle!r} in 100x30 screen"

# 60x16: minimum supported size renders cleanly without crashing
b60 = strip_ansi(run_pty(60, 16, [(b"q", None)]))
assert b"oct 3.0.1" in b60, b60

# Corrupt custom.json: M -> a must NOT crash TUI and must surface error message cleanly!
from pathlib import Path
cj_path = Path(os.environ["HOME"]) / ".octet" / "credentials" / "custom.json"
orig_cj = cj_path.read_text(encoding="utf-8") if cj_path.is_file() else None
try:
    cj_path.write_text("{corrupt-json", encoding="utf-8")
    os.chmod(cj_path, 0o600)
    b_cor = strip_ansi(run_pty(100, 30, [(b"M", (b"Custom Models", b"Esc back")), (b"a", b"custom.json"), (b"\x1b", b"? help"), (b"q", None)]))
    assert b"custom.json" in b_cor, b_cor
finally:
    if orig_cj is not None:
        cj_path.write_text(orig_cj, encoding="utf-8")
        os.chmod(cj_path, 0o600)
PY

# Zero .pyc and public-repo leak check
[[ ! -e "$REPO_DIR/lib/SHA256SUMS" ]] || fail "lib/SHA256SUMS should be removed in unified repo"
[[ -z "$(find "$REPO_DIR" -name '__pycache__' -o -name '*.pyc')" ]] || fail "__pycache__ or .pyc found in repo!"
LEAK_RE='bt''-lab-|ts\.bin''\.tl|(^|[^A-Za-z0-9_])/(home|Users)/[A-Za-z0-9_-]+'
if grep -rnIE --exclude-dir=.git -- "$LEAK_RE" "$REPO_DIR"; then
  fail "private hostname or local home path leaked into repo"
fi
ok "TUI gate, multi-size PTY smoke (100x30, 80x24 incl. ^S save, 60x16, M trailing '/' reject), zero .pyc, and leak check"

echo "ALL $pass TEST GROUPS PASSED"
