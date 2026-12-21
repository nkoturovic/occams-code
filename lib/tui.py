# occams-tui v1
"""Shared zero-dependency stdlib curses kernel for occams-code and occams-octet."""
from __future__ import annotations

import codecs, locale, os, re, shlex, subprocess, sys, termios, unicodedata
from collections.abc import Callable, Mapping, Sequence
from contextlib import ExitStack, contextmanager, suppress
from itertools import zip_longest

try:
    import curses
except ImportError:
    curses = None  # type: ignore[assignment]

A_BOLD, A_DIM = (curses.A_BOLD, curses.A_DIM) if curses else (0, 0)
A_REVERSE, A_UNDERLINE = (curses.A_REVERSE, curses.A_UNDERLINE) if curses else (0, 0)
STATUS_BADGES = {"ready": "✓ Ready", "attention": "! Attention", "blocked": "✗ Blocked"}
_ui: Frame | None = None
_saved_termios: dict[int, list] = {}
_CTRL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f\u200e\u200f\u202a-\u202e\u2066-\u2069]")
_ASCII = str.maketrans({
    "✓": "ok", "✗": "x", "─": "-", "·": "-", "↑": "^", "↓": "v",
    "←": "<", "→": ">", "…": "~", "┌": "+", "┐": "+", "└": "+", "┘": "+",
    "│": "|", "●": "*", "○": "o", "×": "x", "›": ">",
})

def _is_utf8_locale() -> bool:
    with suppress(LookupError):
        return codecs.lookup(locale.getpreferredencoding(False) or "utf-8").name == "utf-8"
    return False

_UTF8 = _is_utf8_locale()
DEFAULT_VARIANTS = ("", "low", "medium", "high", "xhigh", "max")
_KEYS: dict[int, str] = {
    1: "Home", 5: "End", 7: "Ctrl-G", 8: "Backspace", 9: "Tab", 10: "Enter",
    13: "Enter", 19: "Ctrl-S", 21: "Ctrl-U", 23: "Ctrl-W", 127: "Backspace",
}
if curses is not None:
    _KEYS.update({
        curses.KEY_BACKSPACE: "Backspace", curses.KEY_DC: "Delete",
        curses.KEY_UP: "Up", curses.KEY_DOWN: "Down", curses.KEY_LEFT: "Left",
        curses.KEY_RIGHT: "Right", curses.KEY_HOME: "Home", curses.KEY_END: "End",
        curses.KEY_PPAGE: "PgUp", curses.KEY_NPAGE: "PgDn",
        curses.KEY_BTAB: "Shift-Tab", curses.KEY_ENTER: "Enter", curses.KEY_RESIZE: "Resize",
    })

def clean(text: object, newlines: bool = False) -> str:
    s = str(text).replace("\t", " ")
    return _CTRL_RE.sub("", s if newlines else s.replace("\r", " ").replace("\n", " "))

def cells(text: str) -> int:
    return sum(
        0 if unicodedata.category(c) in ("Mn", "Me", "Cf") else (2 if unicodedata.east_asian_width(c) in ("W", "F") else 1)
        for c in text
    )

def to_text(value: object, newlines: bool = False) -> str:
    s = clean(value, newlines=newlines)
    return s if _UTF8 else s.translate(_ASCII).encode("ascii", "replace").decode()

def _prefix(text: str, width: int) -> str:
    for i, ch in enumerate(text):
        width -= cells(ch)
        if width < 0:
            return text[:i]
    return text

def clip(text: str, max_cells: int) -> str:
    if max_cells <= 0:
        return ""
    if cells(text) <= max_cells:
        return text
    return _prefix(text, 1) if max_cells == 1 else _prefix(text, max_cells - 1) + to_text("…")

def inset(rows: int, cols: int) -> tuple[int, int, int, int]:
    px = 2 if cols >= 80 else (1 if cols >= 60 else 0)
    py = 1 if rows >= 18 else 0
    return px, py, max(1, cols - max(1, 2 * px)), max(0, rows - 2 * py - 4)

def card_title(app: str, version: str, card: Mapping[str, object]) -> str:
    if card.get("solo"):
        return f"{app} {version} · solo"
    names, sel = list(card.get("presets") or ()), str(card.get("preset") or "")
    if names and sel in names:
        star = " [*default]" if sel == card.get("global_default") else ""
        return f"{app} {version} · {sel} ({names.index(sel) + 1} of {len(names)}){star}"
    return f"{app} {version} · no presets"

def _wrap(text: str, width: int) -> list[str]:
    out, w = [], max(1, width)
    for line in to_text(text, newlines=True).split("\n"):
        while (part := _prefix(line, w)) != line:
            cut = part.rfind(" ")
            cut = cut if cut > 0 else max(1, len(part))
            out.append(line[:cut])
            line = line[cut:].lstrip()
        out.append(line)
    return out

def _put(win: object, y: int, x: int, text: str, attr: int = 0, width: int | None = None) -> None:
    rows, cols = win.getmaxyx()  # type: ignore[attr-defined]
    lim = cols - x - 1 if width is None else min(width, cols - x - 1)
    if 0 <= y < rows and 0 <= x < cols - 1 and lim > 0:
        with suppress(curses.error if curses else Exception):
            win.addstr(y, x, clip(to_text(text), lim), attr)  # type: ignore[attr-defined]

def _move(key: str, index: int, last: int, page: int) -> int | None:
    steps = {"Up": -1, "k": -1, "Down": 1, "j": 1, "Home": -last, "End": last, "PgUp": -page, "PgDn": page}
    return max(0, min(last, index + steps[key])) if last >= 0 and key in steps else None

def _disable_ixon() -> None:
    with suppress(termios.error, OSError):
        a = termios.tcgetattr(0)
        a[0] &= ~termios.IXON
        termios.tcsetattr(0, termios.TCSANOW, a)

def run(fn: Callable[[Frame], object], *, no_color: bool = False) -> object:
    global _ui, _UTF8
    if curses is None:
        raise RuntimeError("curses unavailable")
    with suppress(locale.Error):
        locale.setlocale(locale.LC_ALL, "")
        _UTF8 = _is_utf8_locale()

    def _start(win: object) -> object:
        global _ui
        with suppress(Exception):
            if "ESCDELAY" not in os.environ:
                curses.set_escdelay(25)
        _disable_ixon()
        with suppress(curses.error):
            curses.def_prog_mode()
        _ui = Frame(win, no_color=no_color)
        return fn(_ui)

    def _restore_termios(fd: int, attrs: list) -> None:
        with suppress(termios.error, OSError):
            termios.tcsetattr(fd, termios.TCSANOW, attrs)

    with ExitStack() as restore:
        _saved_termios.clear()
        for fd in (0, 1):
            with suppress(termios.error, OSError):
                _saved_termios[fd] = termios.tcgetattr(fd)
                restore.callback(_restore_termios, fd, _saved_termios[fd])
        try:
            return curses.wrapper(_start)
        finally:
            _ui = None
            _saved_termios.clear()

@contextmanager
def suspended(prompt_return: bool = True):
    if _ui is None or curses is None:
        yield
        return
    with suppress(curses.error):
        curses.def_prog_mode()
        curses.endwin()
    for fd, saved in _saved_termios.items():
        with suppress(termios.error, OSError):
            termios.tcsetattr(fd, termios.TCSANOW, saved)
    try:
        yield
        if prompt_return:
            print("Press Enter to return...", file=sys.stderr, flush=True)
            with suppress(KeyboardInterrupt, EOFError):
                sys.stdin.readline()
    finally:
        _disable_ixon()
        with suppress(Exception):
            curses.reset_prog_mode()
            curses.update_lines_cols()
            with suppress(curses.error):
                curses.curs_set(0)
            _ui.win.clearok(True)  # type: ignore[attr-defined]
            _ui.win.refresh()  # type: ignore[attr-defined]

def open_editor(path: object, env: Mapping[str, str]) -> None:
    ed = (env.get("VISUAL") or env.get("EDITOR") or os.environ.get("VISUAL") or os.environ.get("EDITOR") or "vi").strip()
    try:
        cmd = [ed] if os.path.isfile(ed) else (shlex.split(ed) or ["vi"])
    except ValueError:
        cmd = [ed or "vi"]
    with suspended(prompt_return=False), suppress(KeyboardInterrupt, OSError):
        subprocess.run([*cmd, str(path)], env=dict(env))

class Frame:
    def __init__(self, win: object, no_color: bool = False) -> None:
        self.win, self.colors = win, {}
        self.decoder = codecs.getincrementaldecoder("utf-8")()
        self.px = self.py = self.inner_w = self.inner_h = 0
        with suppress(Exception):
            win.timeout(100)  # type: ignore[attr-defined]
        if curses is not None:
            with suppress(curses.error):
                curses.curs_set(0)
            if not no_color and not os.getenv("NO_COLOR"):
                with suppress(curses.error, ValueError):
                    curses.use_default_colors()
                    spec = (("ok", "✓", curses.COLOR_GREEN), ("warn", "!", curses.COLOR_YELLOW), ("err", "✗", curses.COLOR_RED))
                    for i, (n, m, fg) in enumerate(spec, 1):
                        curses.init_pair(i, fg, -1)
                        self.colors[n] = self.colors[m] = curses.color_pair(i)

    def color(self, name: str) -> int:
        return self.colors.get(name, 0)

    def key(self) -> str:
        check_tty = not getattr(self.win, "_fake", False)
        while True:
            code = self.win.getch()  # type: ignore[attr-defined]
            if code == -1:
                if check_tty and not os.isatty(0):
                    raise (curses.error("disconnected") if curses else OSError("disconnected"))
                continue
            if code == 3:
                raise KeyboardInterrupt
            if code == 27:
                with suppress(Exception):
                    self.win.timeout(0)  # type: ignore[attr-defined]
                try:
                    nxt = self.win.getch()  # type: ignore[attr-defined]
                    if nxt in (-1, 27):
                        return "Esc"
                    if nxt == 3:
                        raise KeyboardInterrupt
                    if nxt == ord("["):
                        for _ in range(32):
                            c = self.win.getch()  # type: ignore[attr-defined]
                            if c == -1 or 0x40 <= c <= 0x7E:
                                break
                    elif nxt == ord("O"):
                        self.win.getch()  # type: ignore[attr-defined]
                finally:
                    with suppress(Exception):
                        self.win.timeout(100)  # type: ignore[attr-defined]
                continue
            if code in _KEYS:
                return _KEYS[code]
            if 32 <= code <= 255:
                try:
                    if ch := self.decoder.decode(bytes([code])):
                        return ch
                except UnicodeDecodeError:
                    self.decoder.reset()

    def read_safe(self, height: int) -> str:
        while True:
            k = self.key()
            if height > 0 or k in ("Resize", "Esc", "q"):
                return k

    def chrome(
        self, title: str, badge: str = "", badge_attr: int = 0,
        keys: Sequence[tuple[str, str]] = (), *, message: str = "", min_size: tuple[int, int] = (56, 14),
    ) -> tuple[int, int]:
        rows, cols = self.win.getmaxyx()  # type: ignore[attr-defined]
        self.win.erase()  # type: ignore[attr-defined]
        if cols < min_size[0] or rows < min_size[1]:
            self.px = self.py = self.inner_w = self.inner_h = 0
            for i, ln in enumerate((f"Resize >= {min_size[0]}x{min_size[1]}", f"(now {cols}x{rows}) · Esc/q")):
                t = clip(to_text(ln), max(1, cols - 1))
                _put(self.win, max(0, rows // 2 - 1 + i), max(0, (cols - cells(t)) // 2), t, A_BOLD if i == 0 else A_DIM)
            self.win.refresh()  # type: ignore[attr-defined]
            return 0, 0
        px, py, width, height = inset(rows, cols)
        self.px, self.py, self.inner_w, self.inner_h = px, py, width, height
        b_txt = clip(to_text(badge), max(1, width // 2)) if badge else ""
        b_w = cells(b_txt)
        _put(self.win, py, px, title, A_BOLD, max(1, width - b_w - bool(b_txt)))
        if b_txt:
            _put(self.win, py, px + width - b_w, b_txt, (badge_attr or self.color(badge[:1])) | A_BOLD, b_w)
        _put(self.win, py + 1, px, "─" * width, A_DIM, width)
        if message:
            my = rows - 2 - py
            _put(self.win, my, px, message, 0, width)
            if message[:1] in self.colors:
                tok = to_text(message[:1])
                _put(self.win, my, px, tok, self.colors[message[:1]] | A_BOLD, cells(tok))
        if keys:
            fy, (*leading, pinned) = rows - 1 - py, keys
            pk, pl = to_text(pinned[0]), to_text(pinned[1])
            pin_w, x = cells(f"{pk} {pl}"), px
            for k, lbl in leading:
                kt, lt = to_text(k), to_text(lbl)
                iw = cells(f"{kt} {lt}  ")
                if x + iw + pin_w > px + width:
                    break
                _put(self.win, fy, x, kt, A_BOLD, px + width - x)
                _put(self.win, fy, x + cells(kt), f" {lt}  ", A_DIM, px + width - x - cells(kt))
                x += iw
            if x + pin_w <= px + width:
                _put(self.win, fy, x, pk, A_BOLD, px + width - x)
                _put(self.win, fy, x + cells(pk), f" {pl}", A_DIM, px + width - x - cells(pk))
        return width, height

    def body(self, y: int, x: int, text: str, attr: int = 0, width: int | None = None) -> None:
        if 0 <= y < self.inner_h and 0 <= x < self.inner_w:
            avail = self.inner_w - x
            _put(self.win, self.py + 2 + y, self.px + x, text, attr, avail if width is None else min(width, avail))

    def draw_card_lines(self, lines: Sequence[str], width: int, height: int) -> None:
        if height <= 0:
            return
        for i, line in enumerate(lines[:height]):
            if line.startswith("ROLE"):
                attr = A_DIM
            elif line.startswith(("Mode ", "Lead ")):
                attr = A_BOLD
            elif line.startswith("Note: ") or (line.startswith("Strata ") and "busy " in line):
                attr = self.color("warn")
            elif line.startswith("Strata "):
                attr = self.color("ok")
            else:
                attr = 0
            self.body(i, 0, line, attr)
            if line[:1] in self.colors:
                tok = to_text(line[:1])
                self.body(i, 0, tok, self.color(line[:1]) | A_BOLD, cells(tok))
            elif line.startswith("Review   ") and line[9:10] in self.colors:
                tok = to_text(line[9:10])
                self.body(i, 9, tok, self.color(line[9:10]) | A_BOLD, cells(tok))
            elif line.endswith((" ✓", " !")) and cells(to_text(line)) <= width:
                tok, col = to_text(line[-1]), cells(to_text(line[:-1]))
                self.body(i, col, tok, self.color(line[-1]) | A_BOLD, cells(tok))
        self.win.refresh()  # type: ignore[attr-defined]

    def status_bar(self, text: str) -> None:
        rows, cols = self.win.getmaxyx()  # type: ignore[attr-defined]
        px, py, width, _ = inset(rows, cols)
        _put(self.win, rows - 2 - py, px, " " * width, 0, width)
        _put(self.win, rows - 2 - py, px, text, A_DIM, width)
        self.win.refresh()  # type: ignore[attr-defined]

    def _modal(
        self, title: str, body: str, buttons: Sequence[str], focus: int,
        field: TextInput | None = None, validator: Callable[[str], str | None] | None = None,
    ):
        top, err, prev_span = 0, "", None
        while True:
            rows, cols = self.win.getmaxyx()  # type: ignore[attr-defined]
            px, py, iw, _ = inset(rows, cols)
            w = min(max(12, iw - 6), 68)
            lines, extra = _wrap(body, w), 1 + (2 if field else 0) + (1 if err else 0)
            h = min(max(3, rows - 2 * py - 4), len(lines) + extra)
            bh, y, x = max(1, h - extra), max(1, (rows - h) // 2), max(2, px + (iw - w) // 2)
            r0, r1 = max(0, y - 1), min(rows, y + h + 1)
            c0, c1 = (min(r0, prev_span[0]), max(r1, prev_span[1])) if prev_span else (r0, r1)
            for r in range(max(0, c0), min(rows, c1)):
                _put(self.win, r, px, " " * iw, 0, iw)
            prev_span = (r0, r1)
            _put(self.win, y - 1, x - 2, "┌" + "─" * (w + 2) + "┐")
            _put(self.win, y - 1, x - 1, f" {clip(to_text(title), w)} ", A_BOLD)
            for i in range(h):
                _put(self.win, y + i, x - 2, "│" + " " * (w + 2) + "│")
            _put(self.win, y + h, x - 2, "└" + "─" * (w + 2) + "┘")
            for i, ln in enumerate(lines[top : top + bh]):
                _put(self.win, y + i, x, ln, 0, w)
            if field is not None:
                field.draw(self.win, y + bh, x, w, focus == -1)
            if err:
                _put(self.win, y + bh + bool(field), x, f"! {err}", self.color("err") | A_BOLD, w)
            right = x + w
            for i in reversed(range(len(buttons))):
                lbl = f"[ {buttons[i]} ]"
                right -= cells(lbl)
                _put(self.win, y + h - 1, right, lbl, A_REVERSE if focus == i else 0, w)
                right -= 2
            hint = "Enter choose · Esc cancel" if len(buttons) > 1 else "Enter or Esc close"
            _put(self.win, rows - 1 - py, px, clip(to_text(hint), iw).ljust(iw), A_DIM, iw)
            self.win.refresh()  # type: ignore[attr-defined]
            k = self.key()
            if k == "Resize":
                self.win.erase()  # type: ignore[attr-defined]
                prev_span = None
                continue
            if field is not None and focus == -1 and field.handle(k):
                err = ""
                continue
            if k == "Esc" or (field is None and k in ("q", "n", "N")):
                return None
            if field is None and len(buttons) == 2 and k in ("y", "Y"):
                return buttons[1]
            if k == "Enter":
                if field is None:
                    return buttons[focus]
                if focus == 0:
                    return None
                val = field.value.strip()
                if validator and (msg := validator(val)):
                    err, focus = msg, -1
                    continue
                return val
            if k in ("Tab", "Shift-Tab", "Left", "Right"):
                first, step = (-1 if field is not None else 0), (1 if k in ("Tab", "Right") else -1)
                focus = first + (focus + step - first) % (len(buttons) - first)
            elif (nxt := _move(k, top, max(0, len(lines) - bh), bh)) is not None:
                top = nxt

    def notice(self, title: str, body: str) -> None:
        self._modal(title, body, ("Close",), 0)

    def help_dialog(self, title: str, items: Sequence[tuple[str, str]]) -> None:
        w = max((cells(to_text(k)) for k, _ in items), default=4) + 2
        lines = "\n".join(f"{to_text(k).ljust(w)}{to_text(l)}" for k, l in items)
        self._modal(f"{title} · Help", lines, ("Close",), 0)

    def confirm(self, title: str, body: str, action: str = "Confirm", safe_default: bool = True) -> bool:
        return self._modal(title, body, ("Cancel", action), 0 if safe_default else 1) == action

    def prompt(
        self, title: str, label: str, initial: str = "", validator: Callable[[str], str | None] | None = None,
    ) -> str | None:
        return self._modal(title, label, ("Cancel", "OK"), -1, TextInput(initial), validator)

class TextInput:
    def __init__(self, value: str = "") -> None:
        self.value, self.pos = value, len(value)

    def draw(self, win: object, y: int, x: int, width: int, active: bool) -> None:
        if width <= 0:
            return
        text = to_text(self.value)
        pos = min(self.pos, len(text))
        left = text[:pos]
        if cells(left) > max(1, width - 3):
            left = to_text("…") + _prefix(left[::-1], max(0, width - 4))[::-1]
        shown = clip(left + text[pos:], width)
        _put(win, y, x, shown + " " * max(0, width - cells(shown)), A_UNDERLINE if active else 0, width)
        if active and (lx := cells(left)) < width:
            _put(win, y, x + lx, shown[len(left) : len(left) + 1] or " ", A_REVERSE, width - lx)

    def handle(self, key: str) -> bool:
        b, a = self.value[: self.pos], self.value[self.pos :]
        nav = {"Left": max(0, self.pos - 1), "Right": min(len(self.value), self.pos + 1),
               "Home": 0, "End": len(self.value)}
        if key in nav:
            self.pos = nav[key]
        elif key == "Backspace":
            self.value, self.pos = b[:-1] + a, max(0, self.pos - 1)
        elif key == "Delete":
            self.value = b + a[1:]
        elif key == "Ctrl-U":
            self.value, self.pos = a, 0
        elif key == "Ctrl-W":
            t = b.rstrip()
            nb = t[: t.rfind(" ") + 1] if " " in t else ""
            self.value, self.pos = nb + a, len(nb)
        elif len(key) == 1 and key.isprintable():
            self.value, self.pos = b + key + a, self.pos + 1
        else:
            return False
        return True

class List:
    def __init__(
        self, rows: Sequence[Sequence[str] | str], header: Sequence[str] = (),
        empty: str = "Nothing here yet.", index: int = 0,
    ) -> None:
        self.rows = [(to_text(r),) if isinstance(r, str) else tuple(to_text(c) for c in r) for r in rows]
        self.header, self.empty = tuple(to_text(h) for h in header), empty
        self.matches = list(range(len(self.rows)))
        self.index = max(0, min(index, max(0, len(self.rows) - 1)))
        self.top, self.page, self.filter, self.editing = 0, 1, TextInput(), False

    def set_rows(self, rows: Sequence[Sequence[str] | str]) -> None:
        self.rows = [(to_text(r),) if isinstance(r, str) else tuple(to_text(c) for c in r) for r in rows]
        self._apply_filter()

    def _apply_filter(self) -> None:
        q = self.filter.value.casefold()
        self.matches = [i for i, row in enumerate(self.rows) if q in " ".join(row).casefold()]
        self.index = min(self.index, len(self.matches) - 1) if self.matches else 0

    @property
    def selected(self) -> int | None:
        return self.matches[self.index] if self.matches and self.index < len(self.matches) else None

    def draw(
        self, win: object, y: int, x: int, width: int, height: int,
        row_attr: Callable[[int, bool], int] | None = None,
    ) -> None:
        if height <= 0 or width <= 0:
            return
        self._apply_filter()
        if (q := self.filter.value) or self.editing:
            _put(win, y, x, "/ ", 0, width)
            self.filter.draw(win, y, x + 2, max(1, width - 2), self.editing)
            y, height = y + 1, height - 1
            if height <= 0:
                return
        self.page = max(1, height - bool(self.header))
        if not self.matches:
            _put(win, y, x, "No matches. Press / to filter or Esc to clear." if q else self.empty, A_DIM, width)
            return
        self.top = min(self.index, max(self.top, self.index - self.page + 1), max(0, len(self.matches) - self.page))
        all_rows = [self.header, *self.rows] if self.header else self.rows
        widths = [min(width, max((cells(c) for c in col), default=1)) for col in zip_longest(*all_rows, fillvalue="")]
        while widths and sum(widths) + 2 * max(0, len(widths) - 1) > max(1, width - 2):
            i = widths.index(max(widths))
            if widths[i] <= 1:
                break
            widths[i] -= 1
        ids: list[int | None] = ([None] if self.header else []) + list(self.matches[self.top : self.top + self.page])
        for i, rid in enumerate(ids[:height]):
            row = self.header if rid is None else self.rows[rid]
            parts = [(c := clip(v, sz)) + " " * max(0, sz - cells(c)) for v, sz in zip(row, widths)]
            sel = rid is not None and rid == self.selected
            attr = A_REVERSE if sel else (A_DIM if rid is None else (row_attr(rid, False) if row_attr else 0))
            line = ("› " if sel else "  ") + "  ".join(parts)
            _put(win, y + i, x, line + (" " * max(0, width - cells(line)) if sel else ""), attr, width)

    def handle(self, key: str) -> bool:
        if self.editing:
            if key == "Esc":
                self.filter, self.editing = TextInput(), False
                self._apply_filter()
            elif key == "Enter":
                self.editing = False
            elif self.filter.handle(key):
                self.index = 0
                self._apply_filter()
            return True
        if key == "/":
            self.editing = True
            return True
        if (nxt := _move(key, self.index, len(self.matches) - 1, self.page)) is not None:
            self.index = nxt
            return True
        return key == "Enter" and not self.matches

    def select(
        self, frame: Frame, title: str, badge: str = "",
        keys: Sequence[tuple[str, str]] = (("Enter", "select"), ("/", "filter"), ("j/k", "move"), ("Esc", "back")),
        *, row_attr: Callable[[int, bool], int] | None = None,
    ) -> int | None:
        while True:
            w, h = frame.chrome(title, badge, 0, keys)
            if h > 0:
                self.draw(frame.win, frame.py + 2, frame.px, w, h, row_attr=row_attr)
                frame.win.refresh()  # type: ignore[attr-defined]
            k = frame.read_safe(h)
            if h == 0:
                if k in ("Esc", "q"):
                    return None
                continue
            if self.editing:
                self.handle(k)
            elif k == "Esc" and self.filter.value:
                self.filter = TextInput()
                self._apply_filter()
            elif k in ("Esc", "q"):
                return None
            elif k == "Enter" and self.selected is not None:
                return self.selected
            else:
                self.handle(k)

class Picker:
    def __init__(
        self, items: Sequence[Mapping[str, object]], *,
        on_refresh: Callable[[], Sequence[Mapping[str, object]]] | None = None,
        manual_validator: Callable[[str], str | None] | None = None,
        variant_label: str = "variant",
    ) -> None:
        self.all_items = [dict(it) for it in items]
        self.on_refresh, self.manual_validator = on_refresh, manual_validator
        self.variant_label = variant_label
        self.ready_only = any(bool(it.get("ready")) for it in self.all_items)
        self.variants: dict[str, str] = {}
        self.visible: list[dict] = []
        self.lst = List([], header=("MODEL", variant_label.upper(), "PROVIDER", "INFO"), empty="No models found.")
        self._rebuild()

    def _rebuild(self, keep_id: str | None = None) -> None:
        self.visible = [it for it in self.all_items if not self.ready_only or bool(it.get("ready"))]
        rows = []
        for it in self.visible:
            mid, badge = str(it.get("id", "")), str(it.get("badge", ""))
            var = self.variants.get(mid, str(it.get("variant", ""))) or "default"
            mark = "✓" if it.get("ready") else "!"
            prov = f"{it.get('provider', '-')} ({badge}) {mark}" if badge else f"{it.get('provider', '-')} {mark}"
            rows.append((mid, var, prov, str(it.get("detail", ""))))
        self.lst.set_rows(rows)
        if keep_id:
            for pos, oid in enumerate(self.lst.matches):
                if str(self.visible[oid].get("id")) == keep_id:
                    self.lst.index = pos
                    break

    def cycle_variant(self, step: int) -> None:
        if (sel := self.lst.selected) is not None and sel < len(self.visible):
            it = self.visible[sel]
            mid, opts = str(it.get("id", "")), tuple(it.get("variants") or DEFAULT_VARIANTS)
            cur = self.variants.get(mid, str(it.get("variant", "")))
            self.variants[mid] = opts[((opts.index(cur) if cur in opts else 0) + step) % len(opts)]
            self._rebuild(keep_id=mid)

    def run(
        self, frame: Frame, title: str, current_model: str = "", current_variant: str = "",
    ) -> tuple[str, str] | None:
        if current_model:
            self.variants[current_model] = current_variant
            if any(it.get("id") == current_model and not it.get("ready") for it in self.all_items):
                self.ready_only = False
            self._rebuild(keep_id=current_model)
        opt_k = [
            p for c, p in (
                (self.manual_validator, ("m", "manual")),
                (self.on_refresh, ("r", "refresh")),
            ) if c
        ]
        keys = [("Enter", "select"), ("Tab", "ready/all"), ("←→", self.variant_label), ("/", "filter"), *opt_k, ("Esc", "back")]

        def _row_attr(rid: int, _sel: bool) -> int:
            return A_DIM if not self.visible[rid].get("ready") else 0

        while True:
            badge = f"{'Ready only' if self.ready_only else 'All models'} ({len(self.visible)})"
            w, h = frame.chrome(title, badge, 0, keys)
            if h > 0:
                self.lst.draw(frame.win, frame.py + 2, frame.px, w, h, row_attr=_row_attr)
                frame.win.refresh()  # type: ignore[attr-defined]
            k = frame.read_safe(h)
            if h == 0:
                if k in ("Esc", "q"):
                    return None
                continue
            if self.lst.editing:
                self.lst.handle(k)
                continue
            if k == "Esc" and self.lst.filter.value:
                self.lst.filter = TextInput()
                self.lst._apply_filter()
                continue
            if k in ("Esc", "q"):
                return None
            if k == "Tab":
                cid = str(self.visible[self.lst.selected]["id"]) if self.lst.selected is not None else None
                self.ready_only = not self.ready_only
                self._rebuild(keep_id=cid)
            elif k in ("Left", "Right"):
                self.cycle_variant(-1 if k == "Left" else 1)
            elif k == "r" and self.on_refresh:
                cid = str(self.visible[self.lst.selected]["id"]) if self.lst.selected is not None else None
                frame.status_bar("Refreshing models...")
                self.all_items = [dict(it) for it in self.on_refresh()]
                if self.ready_only and not any(it.get("ready") for it in self.all_items):
                    self.ready_only = False
                self._rebuild(keep_id=cid)
            elif k == "m" and self.manual_validator:
                if ent := frame.prompt("Manual Model ID", "Enter provider/model:", current_model, self.manual_validator):
                    return ent, current_variant
            elif k == "Enter" and self.lst.selected is not None:
                it = self.visible[self.lst.selected]
                mid = str(it["id"])
                return mid, self.variants.get(mid, str(it.get("variant", "")))
            else:
                self.lst.handle(k)

class Form:
    def __init__(self, fields: Sequence[Mapping[str, object]]) -> None:
        self.specs = [dict(f) for f in fields]
        self.inputs = {str(f["key"]): TextInput(str(f.get("value", ""))) for f in self.specs}
        self.choices = {str(f["key"]): tuple(f["choices"]) for f in self.specs if f.get("choices")}
        self.errors, self.index, self.scroll = {}, 0, 0

    @property
    def values(self) -> dict[str, str]:
        return {str(f["key"]): self.inputs[str(f["key"])].value for f in self.specs}

    def validate(self) -> bool:
        self.errors.clear()
        vals = self.values
        for f in self.specs:
            k = str(f["key"])
            fn = f.get("validator")
            if callable(fn) and (msg := fn(vals[k], vals)):
                self.errors[k] = str(msg)
        if self.errors:
            self.index = next(i for i, f in enumerate(self.specs) if str(f["key"]) in self.errors)
        return not self.errors

    def draw(self, frame: Frame, width: int, height: int) -> None:
        if height <= 0 or not self.specs:
            return
        indent = min(width // 2, max(cells(to_text(f.get("label", f["key"]))) for f in self.specs) + 2)
        slots = max(1, height // 2)
        self.scroll = min(self.index, max(self.scroll, self.index - slots + 1), max(0, len(self.specs) - slots))
        for row_i, spec in enumerate(self.specs[self.scroll : self.scroll + slots]):
            k, y, active = str(spec["key"]), row_i * 2, (self.scroll + row_i) == self.index
            frame.body(y, 0, str(spec.get("label", k)), A_BOLD if active else 0, indent - 1)
            if k in self.choices:
                val = self.inputs[k].value
                frame.body(y, indent, f"< {val} >" if active else val, A_REVERSE if active else 0, width - indent)
            else:
                self.inputs[k].draw(frame.win, frame.py + 2 + y, frame.px + indent, max(1, width - indent), active)
            if y + 1 < height:
                if k in self.errors:
                    frame.body(y + 1, indent, f"! {self.errors[k]}", frame.color("err") | A_BOLD, width - indent)
                elif spec.get("hint"):
                    frame.body(y + 1, indent, str(spec["hint"]), A_DIM, width - indent)

    def handle(self, key: str) -> bool:
        if not self.specs:
            return False
        k = str(self.specs[self.index]["key"])
        if key in ("Tab", "Down", "Enter", "Up", "Shift-Tab"):
            self.index = (self.index + (-1 if key in ("Up", "Shift-Tab") else 1)) % len(self.specs)
            return True
        if k in self.choices:
            if key not in (" ", "Left", "Right"):
                return False
            opts, cur = self.choices[k], self.inputs[k].value
            nxt = opts[((opts.index(cur) if cur in opts else 0) + (-1 if key == "Left" else 1)) % len(opts)]
            self.inputs[k] = TextInput(nxt)
            self.errors.pop(k, None)
            return True
        if self.inputs[k].handle(key):
            self.errors.pop(k, None)
            return True
        return False

    def run(self, frame: Frame, title: str, badge: str = "") -> dict[str, str] | None:
        keys = [("Ctrl-S", "save"), ("Tab/↑↓", "field"), ("Space/←→", "choice"), ("Esc", "cancel")]
        while True:
            pos_b = f"{badge} · {self.index + 1}/{len(self.specs)}" if badge else f"{self.index + 1}/{len(self.specs)}"
            w, h = frame.chrome(title, pos_b, 0, keys)
            if h > 0:
                self.draw(frame, w, h)
                frame.win.refresh()  # type: ignore[attr-defined]
            k = frame.read_safe(h)
            if h == 0:
                if k in ("Esc", "q"):
                    return None
                continue
            if k == "Esc":
                return None
            if k == "Ctrl-S" and self.validate():
                return self.values
            self.handle(k)

def run_checks(
    frame: Frame, title: str, check_fn: Callable[[], Sequence[tuple[str, str]]], *, loading: str = "Running checks...",
) -> None:
    syms, checks, top = {"ok": "✓", "warn": "!", "fail": "✗"}, None, 0
    keys = [("r", "recheck"), ("j/k", "scroll"), ("Esc", "back")]
    while True:
        if checks is None:
            if frame.chrome(title, "Checking...", 0, keys)[1] > 0:
                frame.body(1, 0, loading, A_DIM)
                frame.win.refresh()  # type: ignore[attr-defined]
            checks, top = list(check_fn()), 0
        fails, warns = sum(l == "fail" for l, _ in checks), sum(l == "warn" for l, _ in checks)
        badge = STATUS_BADGES["blocked" if fails else ("attention" if warns else "ready")]
        _, h = frame.chrome(title, badge, 0, keys, message=f"Summary: {fails} failed, {warns} warnings")
        if h > 0:
            top = max(0, min(top, max(0, len(checks) - h)))
            for i, (lvl, msg) in enumerate(checks[top : top + h]):
                sym = syms.get(lvl, "?")
                frame.body(i, 0, sym, frame.color(sym) | A_BOLD)
                frame.body(i, cells(to_text(sym)) + 1, msg)
            frame.win.refresh()  # type: ignore[attr-defined]
        k = frame.read_safe(h)
        if h == 0:
            if k in ("Esc", "q"):
                return
            continue
        if k in ("Esc", "q"):
            return
        if k == "r":
            checks = None
        elif (nxt := _move(k, top, max(0, len(checks) - max(1, h)), max(1, h))) is not None:
            top = nxt

def edit_chain(
    frame: Frame, title: str, chain: Sequence, *,
    render_rows: Callable[[list], Sequence[Sequence[str]]],
    on_add: Callable[[list], object | None],
    header: Sequence[str] = ("ORDER", "MODEL", "PROVIDER"),
    empty: str = "No models. Press a.",
    min_items: int = 1,
    min_notice: tuple[str, str] = ("Fallback Chain", "Keep at least one model (use Enter on lineup to change primary)."),
) -> tuple[bool, list]:
    items, idx, top, changed = list(chain), 0, 0, False
    keys = [("a", "add"), ("[ / ]", "reorder"), ("x", "remove"), ("Esc", "back")]
    while True:
        idx = min(idx, max(0, len(items) - 1))
        lst = List(render_rows(items), header=header, empty=empty, index=idx)
        lst.top = top
        w, h = frame.chrome(title, f"{len(items)} entries", 0, keys)
        if h > 0:
            lst.draw(frame.win, frame.py + 2, frame.px, w, h)
            top = lst.top
            frame.win.refresh()  # type: ignore[attr-defined]
        k = frame.read_safe(h)
        if h == 0:
            if k in ("Esc", "q"):
                return changed, items
            continue
        if k in ("Esc", "q"):
            return changed, items
        if k == "a":
            if (added := on_add(items)) is not None:
                items.append(added)
                idx, changed = len(items) - 1, True
        elif k == "[" and idx > 0:
            items[idx - 1], items[idx], idx, changed = items[idx], items[idx - 1], idx - 1, True
        elif k == "]" and idx + 1 < len(items):
            items[idx + 1], items[idx], idx, changed = items[idx], items[idx + 1], idx + 1, True
        elif k == "x" and items:
            if len(items) <= min_items:
                frame.notice(*min_notice)
            else:
                items.pop(idx)
                idx, changed = min(idx, len(items) - 1), True
        elif (nxt := _move(k, idx, len(items) - 1, lst.page)) is not None:
            idx = nxt

def crud_list(
    frame: Frame, title_fn: Callable[[int], str], badge: str, *,
    header: Sequence[str], empty: str, load_fn: Callable[[], list],
    row_fn: Callable[[object], Sequence[str]], on_add: Callable[[], str],
    on_edit: Callable[[object], str], on_delete: Callable[[object], tuple[bool, str]],
    on_editor: Callable[[], None] | None = None,
) -> None:
    idx, top, msg = 0, 0, ""
    keys = [("a", "add"), ("e", "edit"), ("x", "delete"), *([("^G", "editor")] if on_editor else []), ("Esc", "back")]
    while True:
        entries = load_fn()
        idx = min(idx, max(0, len(entries) - 1))
        lst = List([row_fn(e) for e in entries], header=header, empty=empty, index=idx)
        lst.top = top
        w, h = frame.chrome(title_fn(len(entries)), badge, 0, keys, message=msg)
        if h > 0:
            lst.draw(frame.win, frame.py + 2, frame.px, w, h)
            top = lst.top
            frame.win.refresh()  # type: ignore[attr-defined]
        k, msg = frame.read_safe(h), ""
        if h == 0:
            if k in ("Esc", "q"):
                return
            continue
        if k in ("Esc", "q"):
            return
        if k == "a":
            msg = on_add()
        elif k in ("e", "Enter") and lst.selected is not None:
            msg = on_edit(entries[lst.selected])
        elif k == "x" and lst.selected is not None:
            deleted, msg = on_delete(entries[lst.selected])
            if deleted:
                idx = max(0, idx - 1)
        elif k == "Ctrl-G" and on_editor:
            on_editor()
        elif (nxt := _move(k, idx, len(entries) - 1, lst.page)) is not None:
            idx = nxt

def edit_lineup(
    frame: Frame, title_prefix: str, preset_name: str, scope: str, path: object,
    roles: Sequence[str], var_label: str, env: Mapping[str, str], *,
    render_fn: Callable[[], tuple[Sequence[Sequence[str]], bool, str, Sequence[str]]],
    on_edit: Callable[[str, int, str], bool],
    validate_name: Callable[[str, str], str | None],
    save_fn: Callable[[str, str | None], str | None],
    can_delete: Callable[[], bool],
    on_delete: Callable[[str], str],
    on_reload: Callable[[str], bool],
) -> str:
    cur_name, idx, dirty, msg = preset_name, 0, False, ""
    file_name = os.path.basename(str(path))
    header = ("ROLE", "MODEL", var_label.upper(), "PROVIDER")
    keys = [("Enter", "model"), ("f", "fallbacks"), ("←→", var_label), ("^S", "save"),
            ("n", "clone"), ("r", "rename"), ("x", "delete"), ("^G", "editor"), ("Esc", "back")]
    while True:
        rows, cok, rnote, unready = render_fn()
        lst = List(rows, header=header, index=idx)
        badge = f"[{scope}]" + (" *modified" if dirty else "")
        w, h = frame.chrome(f"{title_prefix} · Edit {cur_name}", badge, frame.color("warn") if dirty else 0, keys, message=msg)
        if h > 0:
            lh = min(h, len(roles) + 1)
            lst.draw(frame.win, frame.py + 2, frame.px, w, lh)
            notes_out = [
                *([(f"{'✓' if cok else '!'} Review: {rnote}", frame.color("ok" if cok else "warn"))] if rnote else []),
                *([(f"! Missing auth: {', '.join(unready)}", frame.color("warn"))] if unready else []),
            ]
            for i, (txt, attr) in enumerate(notes_out):
                if lh + 1 + i < h:
                    frame.body(lh + 1 + i, 0, txt, attr)
            frame.win.refresh()  # type: ignore[attr-defined]
        k, msg, role = frame.read_safe(h), "", roles[idx]
        if h == 0:
            if k in ("Esc", "q") and not dirty:
                return cur_name
            continue
        if k in ("Esc", "q"):
            if not dirty or frame.confirm("Unsaved Changes", f"Discard unsaved edits to '{cur_name}'?", "Discard"):
                return cur_name
        elif k in ("Enter", "f", "Left", "Right"):
            if on_edit(k, idx, role):
                dirty = True
        elif k in ("n", "r"):
            ren = k == "r"
            ptitle, pinit = ("Rename Preset" if ren else "Clone Preset"), (cur_name if ren else f"{cur_name}-copy")
            plbl = f"{'Rename' if ren else 'Clone'} '{cur_name}' {'to' if ren else 'as'}:"
            if nn := frame.prompt(ptitle, plbl, pinit, lambda v: validate_name(v, cur_name if ren else "")):
                if err := save_fn(nn, cur_name if ren else None):
                    msg = f"✗ {err}"
                else:
                    cur_name, dirty, msg = nn, False, f"✓ {'Renamed' if ren else 'Cloned'} to '{nn}'"
        elif k == "x":
            if not can_delete():
                frame.notice("Delete Preset", "Cannot delete the last remaining preset.")
            elif frame.confirm("Delete Preset", f"Delete preset '{cur_name}' from {file_name}?", "Delete"):
                try:
                    return on_delete(cur_name)
                except Exception as exc:
                    msg = f"✗ {exc}"
        elif k == "Ctrl-G":
            if not dirty or frame.confirm("Unsaved Changes", f"Discard unsaved edits to '{cur_name}' and open {file_name}?", "Open"):
                open_editor(path, env)
                if on_reload(cur_name):
                    dirty, msg = False, "✓ Reloaded from disk"
                else:
                    msg = f"! Could not reload '{cur_name}' from {file_name}"
        elif k == "Ctrl-S":
            if err := save_fn(cur_name, None):
                msg = f"✗ {err}"
            else:
                dirty, msg = False, f"✓ Saved '{cur_name}' to {file_name}"
        elif (nxt := _move(k, idx, len(roles) - 1, lst.page)) is not None:
            idx = nxt
