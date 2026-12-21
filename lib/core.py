# occams-core v1
"""Shared zero-dependency stdlib kernel for occams-code and occams-octet."""
from __future__ import annotations

import copy, fcntl, ipaddress, json, os, re, socket, sqlite3, stat, time
from collections.abc import Callable, Collection, Mapping, Sequence
from contextlib import suppress
from functools import reduce
from pathlib import Path
from urllib.parse import quote, urlparse

_BI = (
    ("GOOGLE_API_KEY", "GEMINI_API_KEY"), ("ALIBABA_CODING_PLAN_API_KEY", "QWEN_CODING_PLAN_API_KEY"),
    ("ALIBABA_TOKEN_PLAN_API_KEY", "QWEN_TOKEN_PLAN_API_KEY"), ("KIMI_PLATFORM_API_KEY", "MOONSHOT_API_KEY"),
    ("Z_AI_API_KEY", "ZAI_API_KEY"), ("HUGGINGFACE_API_KEY", "HF_TOKEN"), ("META_API_KEY", "META_MODEL_API_KEY"),
)
ENV_ALIASES = (
    *(p for a, b in _BI for p in ((a, b), (b, a))),
    ("GEMINI_API_KEY", "GOOGLE_GENERATIVE_AI_API_KEY"), ("GOOGLE_API_KEY", "GOOGLE_GENERATIVE_AI_API_KEY"),
    ("Z_AI_API_KEY", "ZHIPU_API_KEY"), ("ZAI_API_KEY", "ZHIPU_API_KEY"),
    ("ALIBABA_TEAM_CODING_PLAN_API_KEY", "ALIBABA_CODING_PLAN_API_KEY"),
    ("ALIBABA_TEAM_CODING_PLAN_API_KEY", "QWEN_CODING_PLAN_API_KEY"),
    ("QWEN_TOKEN_PLAN_TEAM_API_KEY", "ALIBABA_TOKEN_PLAN_API_KEY"),
    ("QWEN_TOKEN_PLAN_TEAM_API_KEY", "QWEN_TOKEN_PLAN_API_KEY"),
)
FAMILY_PATTERNS = (
    ("anthropic", ("claude", "anthropic")), ("openai", ("gpt-", "gpt4", "gpt5", "gpt6", "codex", "openai")),
    ("google", ("gemini", "gemma", "google", "vertex")), ("deepseek", ("deepseek",)), ("qwen", ("qwen", "qwq")),
    ("moonshot", ("kimi", "moonshot")), ("zai", ("glm", "zai", "zhipu")), ("meta", ("llama", "muse-", "meta")),
    ("mistral", ("mistral", "codestral", "devstral", "magistral", "pixtral")), ("xai", ("grok", "xai")),
    ("minimax", ("minimax",)), ("xiaomi", ("mimo", "xiaomi")),
)
_O_RE = re.compile(r"(?:^|[/\-_~])o[134](?:$|[\-_.\d])")
_CMT_RE = re.compile(r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*[\s\S]*?\*/')
_COMMA_RE = re.compile(r'("(?:\\.|[^"\\])*")|,(\s*[}\]])')
TOK_RE = re.compile(
    r'(?P<str>"(?:\\.|[^"\\])*")|(?P<cmt>//[^\n]*|/\*[\s\S]*?\*/)'
    r"|(?P<lit>(?:null|true|false)\b|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)|(?P<punc>[{}\[\]:,])"
)
_MID_RE = re.compile(r"^[!-~]{1,160}$")
PRESET_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")
PID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")
_TAILNET = ipaddress.ip_network("100.64.0.0/10")
_V4_PREFIXES = (ipaddress.ip_network("64:ff9b::/96"), ipaddress.ip_network("::ffff:0:0:0/96"))
_META_HOSTS = {"metadata.google.internal", "metadata.goog", "instance-data"}
_META_IPS = {ipaddress.ip_address(a) for a in ("169.254.169.254", "100.100.100.200", "fd00:ec2::254")}
_STRATA_CACHE: dict[str, tuple[float, dict | None]] = {}

def xdg_base(key: str, fb: str) -> Path:
    return Path(os.environ[key]).expanduser() if os.environ.get(key) else Path.home() / fb

def secrets_env_path() -> Path:
    return xdg_base("XDG_CONFIG_HOME", ".config") / "secrets" / "env"

def _parse_env_value(raw: str) -> str | None:
    if (raw[:1] in (" ", "\t") and raw.lstrip().startswith("#")) or not (val := raw.strip()):
        return ""
    if val[0] == "'":
        e = val.find("'", 1)
        return val[1:e] if e >= 0 and re.fullmatch(r"[ \t]*(?:#.*)?", val[e + 1:]) else None
    if val[0] == '"':
        m = re.fullmatch(r'"((?:\\.|[^"\\])*)"[ \t]*(?:#.*)?', val)
        return re.sub(r'\\(["\\])', r"\1", m.group(1)) if m else None
    return re.sub(r"\s+#.*$", "", raw).strip()

def load_secrets(path: Path, env: dict[str, str]) -> None:
    if not path.is_file():
        return
    parsed: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        ln = re.sub(r"^export[ \t]+", "", raw.strip())
        m = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", ln) if ln and not ln.startswith("#") else None
        if m and (val := _parse_env_value(m.group(2))) is not None:
            parsed[m.group(1)] = val
    for k, val in parsed.items():
        env.setdefault(k, val)

def apply_env_aliases(env: dict[str, str]) -> None:
    for src, dst in ENV_ALIASES:
        if env.get(src) and not env.get(dst):
            env[dst] = env[src]

def parse_jsonc(text: str) -> object:
    no_cmt = _CMT_RE.sub(lambda m: m.group(1) or ("\n" * n if (n := m.group(0).count("\n")) else " "), text)
    return json.loads(_COMMA_RE.sub(lambda m: m.group(1) or m.group(2), no_cmt))

def read_jsonc_obj(path: Path) -> tuple[dict, str | None]:
    try:
        data = parse_jsonc(path.read_text(encoding="utf-8"))
        return (data if isinstance(data, dict) else {}), None
    except Exception as exc:
        return {}, f"{path.name}: {exc}"

def _scan_val(toks: list[re.Match[str]], idx: int) -> int:
    s = toks[idx].group(0)
    if s in ("{", "["):
        close, d = ("}" if s == "{" else "]"), 0
        for j in range(idx, len(toks)):
            d += 1 if toks[j].group(0) == s else (-1 if toks[j].group(0) == close else 0)
            if d == 0:
                return j
        raise ValueError("Unclosed JSONC container")
    if toks[idx].group("str") or toks[idx].group("lit"):
        return idx
    raise ValueError(f"Unexpected JSONC token: {s!r}")

def _scan_obj(toks: list[re.Match[str]], open_i: int) -> tuple[dict[str, tuple], int]:
    entries, i, prev_cm, count = {}, open_i + 1, None, 0
    while i < len(toks):
        if toks[i].group(0) == "}":
            return entries, i
        if not toks[i].group("str") or i + 2 >= len(toks) or toks[i + 1].group(0) != ":":
            raise ValueError("Malformed JSONC object entry")
        key, ve = json.loads(toks[i].group(0)), _scan_val(toks, i + 2)
        cm = ve + 1 if ve + 1 < len(toks) and toks[ve + 1].group(0) == "," else None
        entries[key] = (i, i + 2, ve, cm, prev_cm, count)
        prev_cm, count, i = cm, count + 1, (cm + 1 if cm is not None else ve + 1)
    raise ValueError("Unclosed JSONC object")

def _fmt_json(val: object, ind: str) -> str:
    if isinstance(val, (dict, list)) and val:
        return json.dumps(val, indent=2, ensure_ascii=False).replace("\n", "\n" + ind)
    return json.dumps(val, ensure_ascii=False)

def _ind(text: str, pos: int) -> str:
    seg = text[text.rfind("\n", 0, pos) + 1 : pos]
    return seg[: len(seg) - len(seg.lstrip(" \t"))]

def splice_jsonc_path(
    text: str, path: tuple[str, ...], value: object = None, *, delete: bool = False,
) -> str:
    if not path or not all(isinstance(p, str) and p for p in path):
        raise ValueError("path must be a non-empty tuple of strings")
    orig, toks = parse_jsonc(text), [m for m in TOK_RE.finditer(text) if not m.group("cmt")]
    if not isinstance(orig, dict) or not toks or toks[0].group(0) != "{":
        raise ValueError("JSONC root must be an object")
    open_i, depth, rep = 0, 0, None
    entries, close_i = _scan_obj(toks, open_i)
    while depth < len(path) - 1 and (seg := path[depth]) in entries:
        ki, vs, ve, *_ = entries[seg]
        if toks[vs].group(0) != "{":
            if delete:
                raise ValueError(f"Cannot delete under non-object {seg!r}")
            nested = reduce(lambda a, k: {k: a}, reversed(path[depth + 1:]), value)
            rep = (toks[vs].start(), toks[ve].end(), _ind(text, toks[ki].start()), nested)
            break
        open_i, depth = vs, depth + 1
        entries, close_i = _scan_obj(toks, open_i)
    if rep is not None:
        upd = text[: rep[0]] + _fmt_json(rep[3], rep[2]) + text[rep[1]:]
    elif delete and (depth < len(path) - 1 or path[depth] not in entries):
        return text
    elif depth == len(path) - 1 and path[depth] in entries:
        ki, vs, ve, ci, prev_cm, order = entries[path[depth]]
        if delete:
            ks = toks[ki].start()
            nl = text.rfind("\n", 0, ks)
            full = nl >= 0 and not text[nl + 1 : ks].strip()
            s0, s1 = (nl + 1 if full else ks), toks[ci if ci is not None else ve].end()
            if full and (m := re.match(r"[ \t]*\r?\n", text[s1:])):
                s1 += m.end()
            elif not full and ci is not None and text[s1 : s1 + 1] == " ":
                s1 += 1
            last_ord = max(e[5] for e in entries.values())
            pcm = prev_cm if order == last_ord else None
            upd = (text[: toks[pcm].start()] + text[toks[pcm].end() : s0] + text[s1:]) if pcm is not None else (text[:s0] + text[s1:])
        else:
            upd = text[: toks[vs].start()] + _fmt_json(value, _ind(text, toks[ki].start())) + text[toks[ve].end():]
    else:
        oind = _ind(text, toks[open_i].start())
        fp = toks[next(iter(entries.values()))[0]].start() if entries else -1
        nl = text.rfind("\n", 0, fp) if fp >= 0 else -1
        cind = text[nl + 1 : fp] if nl >= 0 and not text[nl + 1 : fp].strip() else oind + "  "
        body = _fmt_json(reduce(lambda a, k: {k: a}, reversed(path[depth + 1:]), value), cind)
        cp = ins = toks[close_i].start()
        while ins > 0 and text[ins - 1] in (" ", "\t"):
            ins -= 1
        on_own, ks = (ins > 0 and text[ins - 1] == "\n"), json.dumps(path[depth], ensure_ascii=False)
        snip = f"{cind}{ks}: {body}\n" if on_own else f"\n{cind}{ks}: {body}\n{oind}"
        at, last = (ins if on_own else cp), (max(entries.values(), key=lambda e: e[5]) if entries else None)
        ve = toks[last[2]].end() if last and last[3] is None else -1
        upd = (text[:ve] + "," + text[ve:at] + snip + text[at:]) if ve >= 0 else (text[:at] + snip + text[at:])
    cur = orig
    for seg in path[:-1]:
        if not isinstance(cur.get(seg), dict):
            cur[seg] = {}
        cur = cur[seg]
    if delete:
        cur.pop(path[-1], None)
    else:
        cur[path[-1]] = value
    if parse_jsonc(upd) != orig:
        raise ValueError(f"JSONC splice verification failed for {'.'.join(path)}")
    return upd

def atomic_write(
    path: Path | str, content: str, *, follow_symlink: bool = True, mode: int | None = None,
    nofollow: bool = False, require_single_link: bool = False, lock: bool = True,
) -> Path:
    target = Path(path) if (nofollow or not follow_symlink) else Path(path).resolve(strict=False)
    parent = target.parent
    parent.mkdir(parents=True, exist_ok=True)
    if nofollow and mode == 0o600:
        with suppress(OSError):
            os.chmod(parent, 0o700)
    lock_fd = tmp = None
    try:
        if lock:
            lock_fd = os.open(parent / f".{target.name}.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
            fcntl.flock(lock_fd, fcntl.LOCK_EX)
        if nofollow:
            with suppress(FileNotFoundError):
                st = os.lstat(target)
                if not stat.S_ISREG(st.st_mode) or (require_single_link and st.st_nlink != 1):
                    raise OSError(f"refusing unsafe target: {target}")
        def_m = 0o600 if nofollow else ((target.stat().st_mode & 0o777) if target.exists() else 0o644)
        cand = parent / f".{target.name}.{os.getpid()}.{os.urandom(6).hex()}.tmp"
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
        fd = os.open(cand, flags, 0o600)
        tmp = cand
        with os.fdopen(fd, "wb") as fh:
            os.fchmod(fh.fileno(), def_m if mode is None else mode)
            fh.write(content.encode("utf-8"))
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, target)
        tmp = None
        with suppress(OSError):
            dfd = os.open(parent, os.O_RDONLY)
            try:
                os.fsync(dfd)
            finally:
                os.close(dfd)
    finally:
        if tmp is not None:
            with suppress(OSError):
                os.unlink(tmp)
        if lock_fd is not None:
            with suppress(OSError):
                fcntl.flock(lock_fd, fcntl.LOCK_UN)
                os.close(lock_fd)
    return target

def find_project_file(cwd: Path, subdir: str, names: tuple[str, ...]) -> Path | None:
    home, cur = Path.home().resolve(), cwd.resolve()
    for folder in (cur, *cur.parents):
        if folder != home:
            for name in names:
                if (cand := folder / subdir / name).is_file():
                    return cand
    return None

def _read_presets_file(path: Path) -> tuple[str, dict, dict]:
    raw = path.read_text(encoding="utf-8")
    data = parse_jsonc(raw)
    presets = data.get("presets") if isinstance(data, dict) else None
    if not isinstance(data, dict) or not isinstance(presets, dict):
        raise ValueError(f"No presets object in {path.name}")
    return raw, data, presets

def set_default_preset(path: Path, name: str) -> tuple[bool, str]:
    if not path.is_file():
        return False, f"config not found: {path}"
    try:
        raw = path.read_text(encoding="utf-8")
        data = parse_jsonc(raw)
        presets = data.get("presets") if isinstance(data, dict) else None
        if not isinstance(presets, dict) or not isinstance(presets.get(name), dict):
            avail = ", ".join(k for k, v in presets.items() if isinstance(v, dict)) if isinstance(presets, dict) else ""
            return False, f"unknown preset '{name}' (available: {avail or 'none'})"
        atomic_write(path, splice_jsonc_path(raw, ("preset",), name), follow_symlink=True)
        return True, name
    except (OSError, ValueError) as exc:
        return False, f"{path.name}: {exc}"

def save_preset_edit(path: Path, preset_name: str, preset_data: dict) -> None:
    upd = splice_jsonc_path(path.read_text(encoding="utf-8"), ("presets", preset_name), preset_data)
    atomic_write(path, upd, follow_symlink=True)

def rename_preset_file(path: Path, old_name: str, new_name: str, preset_data: dict) -> None:
    if not PRESET_RE.fullmatch(new_name):
        raise ValueError("Preset name must match [A-Za-z0-9][A-Za-z0-9_.-]{0,63}")
    raw, data, presets = _read_presets_file(path)
    if old_name not in presets:
        raise ValueError(f"Unknown preset '{old_name}'")
    if new_name != old_name and new_name in presets:
        raise ValueError(f"Preset '{new_name}' already exists")
    upd = splice_jsonc_path(raw, ("presets", new_name), preset_data)
    if new_name != old_name:
        upd = splice_jsonc_path(upd, ("presets", old_name), delete=True)
        if data.get("preset") == old_name:
            upd = splice_jsonc_path(upd, ("preset",), new_name)
    atomic_write(path, upd, follow_symlink=True)

def delete_preset_file(path: Path, preset_name: str) -> str:
    raw, data, presets = _read_presets_file(path)
    if preset_name not in presets:
        raise ValueError(f"Unknown preset '{preset_name}'")
    rem = [k for k in presets if k != preset_name]
    if not rem:
        raise ValueError("Cannot delete the last remaining preset")
    upd = splice_jsonc_path(raw, ("presets", preset_name), delete=True)
    if data.get("preset") == preset_name:
        upd = splice_jsonc_path(upd, ("preset",), rem[0])
    atomic_write(path, upd, follow_symlink=True)
    return rem[0]

def resolve_preset_target(
    g_path: Path, p_path: Path | None, preset: str,
) -> tuple[Path | None, str, dict | None, str | None]:
    p_data, p_err = read_jsonc_obj(p_path) if p_path else ({}, None)
    p_pres = p_data.get("presets") if isinstance(p_data, dict) else None
    in_proj = p_path is not None and isinstance(p_pres, dict) and isinstance(p_pres.get(preset), dict)
    tpath, scope = (p_path if in_proj else g_path), ("project" if in_proj else "global")
    if not tpath or not tpath.is_file():
        return None, scope, None, f"Config file not found: {tpath}"
    data, err = (p_data, p_err) if in_proj else read_jsonc_obj(tpath)
    pres = data.get("presets")
    if err or not isinstance(pres, dict) or not isinstance(pres.get(preset), dict):
        return tpath, scope, None, err or f"Preset '{preset}' not found"
    return tpath, scope, copy.deepcopy(pres[preset]), None

def validate_preset_name(path: Path, val: str, allow: str = "") -> str | None:
    if not PRESET_RE.fullmatch(val):
        return "Use letters, digits, -, _, ."
    raw_p = read_jsonc_obj(path)[0].get("presets")
    cur_p = raw_p if isinstance(raw_p, dict) else {}
    return f"Preset '{val}' already exists" if val != allow and val in cur_p else None

def load_merged_presets(
    g_path: Path, p_path: Path | None, *, preset: str | None = None, solo: bool = False, missing_label: str = "config",
) -> dict:
    g_data, g_err = read_jsonc_obj(g_path) if g_path.exists() else ({}, None if solo else f"{missing_label} not found: {g_path}")
    p_data, p_err = read_jsonc_obj(p_path) if p_path is not None else ({}, None)
    presets = {
        k: v for src in (g_data.get("presets"), p_data.get("presets"))
        if isinstance(src, dict) for k, v in src.items() if isinstance(v, dict)
    }
    names = list(presets)
    g_default = g_data.get("preset") if isinstance(g_data.get("preset"), str) else ""
    p_preset = p_data.get("preset") if isinstance(p_data.get("preset"), str) else None
    eff = p_preset or g_default
    selected = preset if preset in presets else (eff if eff in presets else (names[0] if names else ""))
    blockers = [g_err] if g_err else []
    if not solo and not selected:
        blockers.append(f"No presets configured in {g_path.name}")
    return {
        "g_data": g_data, "p_data": p_data, "presets": presets, "names": names,
        "global_default": g_default, "project_preset": p_preset, "selected": selected,
        "blockers": blockers, "notes": [p_err] if p_err else [],
    }

def model_family(ref: str) -> str:
    raw = ref.strip().lower().split("#", 1)[0]
    if not raw or raw == "-":
        return "-"
    p = raw.split("/", 2)
    prov, model = (p[1], p[2]) if raw.startswith("custom/") and len(p) == 3 else (
        raw.partition("/")[::2] if "/" in raw else ("", raw)
    )
    for probe in (model, prov):
        if probe and probe != "-":
            for fam, pats in FAMILY_PATTERNS:
                if any(pat in probe for pat in pats):
                    return fam
            if _O_RE.search(probe):
                return "openai"
    return prov or model or "-"

def check_cross_family(
    lead: Mapping[str, object], team: Sequence[Mapping[str, object]], *,
    reviewer_role: str = "reviewer", impl_role: str = "implementer",
) -> tuple[bool, str]:
    by_r = {r["role"]: r for r in team}
    rf = str((by_r.get(reviewer_role) or {}).get("family", "-"))
    lf, imf = str(lead.get("family", "-")), str((by_r.get(impl_role) or {}).get("family", "-"))
    if rf in ("", "-"):
        return True, f"No active {reviewer_role}"
    same_l, same_i = (lf not in ("", "-") and rf == lf), (imf not in ("", "-") and rf == imf)
    if same_l or same_i:
        who = f"lead & {impl_role}" if same_l and same_i else ("lead" if same_l else impl_role)
        return False, f"Same-family review: {rf} matches {who}"
    against = lf if (lf == imf or imf in ("", "-")) else (imf if lf in ("", "-") else f"{lf}/{imf}")
    return True, f"Cross-family ({rf} vs {against})"

def open_ro_sqlite(path: Path) -> sqlite3.Connection | None:
    try:
        return sqlite3.connect(f"file:{quote(str(path))}?mode=ro", uri=True, timeout=1.0) if path.is_file() else None
    except sqlite3.Error:
        return None

def fmt_age(ts: float | int | None, now: float | None = None) -> str:
    if isinstance(ts, bool) or not isinstance(ts, (int, float)) or not (0 < ts < 1e20):
        return "-"
    sec = ts / 1e9 if ts > 1e15 else (ts / 1000.0 if ts > 1e12 else float(ts))
    d = max(0, int((time.time() if now is None else now) - sec))
    if d < 60:
        return "just now"
    for lim, div, lbl in ((3600, 60, "m"), (86400, 3600, "h"), (86400 * 30, 86400, "d")):
        if d < lim:
            return f"{d // div}{lbl}"
    return time.strftime("%Y-%m-%d", time.localtime(sec))

def fmt_provider(info: Mapping[str, object]) -> str:
    prov, tag = str(info.get("provider", "-")), str(info.get("auth", ""))
    return f"{prov} ({tag})" if prov != "-" and tag else prov

def role_mark(info: Mapping[str, object]) -> str:
    return "✓" if info.get("ready") and not info.get("strata_warn") else "!"

def fmt_table(rows: Sequence[Sequence[str]], *, sep: bool = False) -> list[str]:
    if not rows:
        return []
    widths = [max(len(r[i]) for r in rows) for i in range(len(rows[0]))]
    out = ["  ".join(cell.ljust(widths[j]) for j, cell in enumerate(row)).rstrip() for row in rows]
    if sep:
        out.insert(1, "  ".join("-" * w for w in widths))
    return out

def shorten_home(path: str, home: str | None = None) -> str:
    hs = str(Path.home()) if home is None else home
    return ("~" + path[len(hs):]) if (path == hs or path.startswith(hs + os.sep)) else path

def print_doctor(checks: Sequence[tuple[str, str]]) -> int:
    for lvl, msg in checks:
        print(f"[{lvl}] {msg}")
    fails, warns = sum(lvl == "fail" for lvl, _ in checks), sum(lvl == "warn" for lvl, _ in checks)
    print(f"Summary: {fails} failed, {warns} warnings")
    return 1 if fails else 0

def _parse_ip(host: str):
    h = host.rstrip(".").lower()
    if h.startswith("[") and h.endswith("]"):
        h = h[1:-1]
    if "%" in h:
        h = h.split("%", 1)[0]
    with suppress(ValueError):
        ip = ipaddress.ip_address(h)
        if isinstance(ip, ipaddress.IPv6Address):
            if ip.ipv4_mapped:
                return ip.ipv4_mapped
            if ip.sixtofour:
                return ip.sixtofour
            if ip.teredo:
                return ip.teredo[1]
            if 1 < int(ip) <= 0xFFFFFFFF or any(ip in net for net in _V4_PREFIXES):
                return ipaddress.IPv4Address(int(ip) & 0xFFFFFFFF)
        return ip
    with suppress(OSError, ValueError):
        if h and not any(c.isspace() for c in h):
            return ipaddress.IPv4Address(socket.inet_aton(h))
    return None

def _is_meta(host: str) -> bool:
    h, ip = host.rstrip(".").lower(), _parse_ip(host)
    is_mh = h in _META_HOSTS or any(h.endswith("." + m) for m in _META_HOSTS)
    return is_mh or (ip is not None and (ip in _META_IPS or ip.is_link_local))

def is_local_url(url: str) -> bool:
    if not isinstance(url, str) or "\\" in url:
        return False
    try:
        host = (urlparse(url).hostname or "").rstrip(".").lower()
    except ValueError:
        return False
    if not host or _is_meta(host):
        return False
    if (ip := _parse_ip(host)) is not None:
        return ip.is_loopback or ip.is_private or (isinstance(ip, ipaddress.IPv4Address) and ip in _TAILNET)
    return host == "localhost" or "." not in host or host.endswith((".local", ".lan", ".internal", ".home.arpa", ".ts.net"))

def validate_model_id(ref: str) -> tuple[bool, str]:
    if not isinstance(ref, str) or not _MID_RE.fullmatch(ref):
        return False, "Model ID must be 1..160 printable non-whitespace ASCII chars"
    if "/" not in ref or "//" in ref or ref.startswith("/") or ref.endswith("/"):
        return False, "Model ID must be provider/model with non-empty segments"
    return True, ""

def validate_endpoint_url(url: str) -> tuple[bool, str]:
    if not isinstance(url, str) or not url or any(c.isspace() or ord(c) < 32 or ord(c) == 127 or c == "\\" for c in url):
        return False, "Endpoint URL must not be empty or contain spaces or backslashes"
    try:
        p = urlparse(url)
    except ValueError:
        return False, "Endpoint URL must be a valid http(s):// URL"
    if p.scheme not in ("http", "https") or not p.hostname:
        return False, "Endpoint URL must be a valid http(s):// URL"
    if p.username is not None or p.password is not None or "@" in p.netloc:
        return False, "Endpoint URL must not embed credentials"
    try:
        _ = p.port
    except ValueError:
        return False, "Endpoint URL has an invalid port"
    return (False, "Cloud metadata endpoints are blocked") if _is_meta(p.hostname) else (True, "")

def validate_pos_int(v: str, _vals: Mapping[str, str] | None = None) -> str | None:
    s = v.strip()
    return None if s.isascii() and s.isdigit() and int(s) > 0 else "Must be a positive integer"

def make_url_validator(
    existing_provs: Collection[str], pid_key: str = "pid",
) -> Callable[[str, Mapping[str, str]], str | None]:
    def _validate(v: str, av: Mapping[str, str]) -> str | None:
        if not v.strip():
            return None if av.get(pid_key, "").strip() in existing_provs else "Required for new provider"
        ok, err = validate_endpoint_url(v.strip())
        return None if ok else err
    return _validate

def probe_strata(base_url: str, ttl: float = 2.0) -> dict | None:
    try:
        p = urlparse(base_url)
    except ValueError:
        return None
    host = (p.hostname or "").lower()
    if p.scheme not in ("http", "https") or host not in ("127.0.0.1", "localhost", "::1"):
        return None
    try:
        port = p.port
    except ValueError:
        return None
    if not port:
        return None
    netloc = f"[{host}]:{port}" if ":" in host else f"{host}:{port}"
    url, now = f"{p.scheme}://{netloc}/v1/status", time.monotonic()
    if (hit := _STRATA_CACHE.get(url)) is not None and now - hit[0] < ttl:
        return hit[1]
    res = None
    with suppress(Exception):
        import urllib.request

        class _NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, req, fp, code, msg, headers, newurl):
                return None

        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())
        with opener.open(url, timeout=0.25) as resp:
            data = json.loads(resp.read(65536))
            res = data if isinstance(data, dict) and data.get("service") == "strata" else None
    _STRATA_CACHE[url] = (now, res)
    return res

def strata_match(live_model: str, req_model: str) -> bool:
    return bool(live_model and req_model) and (live_model == req_model or live_model.startswith(req_model + "-"))

def strata_short_name(live_model: str) -> str:
    return re.split(r"-(?:\d{4}|unsloth|ista)(?:-|$)", live_model, maxsplit=1)[0]

def _safe_int(val: object, default: int, *, min_val: int = 0) -> int:
    if isinstance(val, bool) or val is None:
        return default
    try:
        n = int(val)  # type: ignore[arg-type]
    except (TypeError, ValueError, OverflowError):
        return default
    return n if n >= min_val else default

def eval_strata(roles: list[dict], custom_urls: Mapping[str, str]) -> tuple[list[str], list[str]]:
    strata_lines, notes, by_prov = [], [], {}
    for r in roles:
        if (prov := r.get("provider", "-")) in custom_urls:
            with suppress(ValueError):
                p = urlparse(custom_urls[prov])
                if p.scheme in ("http", "https") and (p.hostname or "").lower() in ("127.0.0.1", "localhost", "::1") and p.port:
                    by_prov.setdefault(prov, (p, []))[1].append(r)
    for prov, (p, rlist) in by_prov.items():
        url = custom_urls[prov]
        host = prov.removeprefix("custom/").removesuffix("-local")
        st = probe_strata(url)
        if st is None or not st.get("loaded"):
            hp = f"[{p.hostname}]:{p.port}" if p.hostname and ":" in p.hostname else f"{p.hostname}:{p.port}"
            notes.append(f"{host} offline ({hp})" if st is None else f"{host} model unloaded (auto-loads on request)")
            for r in rlist:
                r["strata_warn"] = True
            continue
        lf, ls = str(st.get("model") or ""), strata_short_name(str(st.get("model") or ""))
        act = st.get("activity") if isinstance(st.get("activity"), Mapping) else {}
        conc = st.get("concurrency") if isinstance(st.get("concurrency"), Mapping) else {}
        ctx_obj = st.get("context") if isinstance(st.get("context"), Mapping) else {}
        inf = _safe_int(act.get("in_flight"), 0)
        srv = _safe_int(conc.get("serving"), 1, min_val=1)
        mp = _safe_int(ctx_obj.get("max_positions"), 0)
        ctx = f" ({mp // 1024}K)" if mp >= 1024 else ""
        strata_lines.append(f"{host} · {ls} · {'busy' if inf > 0 else 'idle'} {inf}/{srv}{ctx}")
        for r in rlist:
            r["strata_slots"] = srv
            if not strata_match(lf, r["model"]):
                msg = f"{host} serves {ls} (not {r['model']})"
                if msg not in notes:
                    notes.append(msg)
                r["strata_warn"] = True
    return strata_lines, notes
