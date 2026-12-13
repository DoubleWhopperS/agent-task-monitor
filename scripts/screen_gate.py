"""Screen gate for driving agent CLIs in a pseudo-terminal (PLAN v2, AC-S.3).

A small terminal emulator keeps the current screen. Every runtime has a whitelist of test screens,
each with the keys allowed on it. Before every write the current screen is classified; a screen that
is not on the whitelist (a trust dialog, a conversation picker, anything unknown) stops the CLI at
once and nothing more is written. Text is typed one character at a time, and the next character is
sent only after the previous one is echoed and the screen is still a test screen.

The first prompt of a session is passed on the command line, so no key is needed to start a turn.

Replies to terminal queries (cursor position, device attributes, colours, keyboard mode) are input to
the CLI too: they go through the same gate and are counted in bytes_written. A reply is sent only on a
test screen, or while the CLI has not yet drawn anything (Codex asks while its screen is still
empty). A query on any other screen, blank ones included once something has been drawn, stops the CLI
at once and gets no reply.

A screen that stays off the whitelist stops the CLI too, without waiting for a write: once something
has been drawn, a screen that is not a test screen for UNKNOWN_LIMIT seconds in a row (3 s) stops it.
The time counts from the moment the screen left the whitelist, whether or not it keeps changing, so an
animated unknown screen is stopped as well; a frame caught half drawn is completed within milliseconds
and resets the count. Startup screens the CLIs show before their first test screen are whitelisted
with no keys allowed, so they never count as unknown and never receive a key; a startup screen that
stays for STARTUP_LIMIT seconds in a row (20 s; recorded startups took up to about 6 s) stops the CLI
too, which also covers a startup screen with something unrecognised on it.
"""
import codecs
import fcntl
import os
import pty
import re
import select
import shutil
import signal
import struct
import termios
import threading
import time
import unicodedata

KEYS = {
    "enter": b"\r",
    "esc": b"\x1b",
    "ctrl-c": b"\x03",
    "ctrl-d": b"\x04",
    "up": b"\x1b[A",
    "down": b"\x1b[B",
}
# Terminal queries that get a reply: cursor position, primary device attributes, foreground/background
# colour (OSC 10/11) and the kitty keyboard mode.
QUERY = re.compile(rb"\x1b\[6n|\x1b\[0?c|\x1b\](1[01]);\?|\x1b\[\?u")
REPLY = "reply"  # the gate's name for a query reply


class Screen:
    """Minimal VT100/xterm screen: enough cursor movement, erasing, scrolling and the alternate
    screen to read what a TUI shows. Colours and attributes are ignored."""

    def __init__(self, rows=50, cols=160):
        self.rows, self.cols = rows, cols
        self._decoder = codecs.getincrementaldecoder("utf-8")("replace")
        self._pending = ""
        self.drawn = False  # set once any visible character has been put on the screen, never reset
        self.reset()

    def reset(self):
        self.grid = [[" "] * self.cols for _ in range(self.rows)]
        self.x = self.y = 0
        self.top, self.bottom = 0, self.rows - 1
        self.saved = (0, 0)
        self.main = None
        self.wrap_next = False

    def text(self):
        return "\n".join("".join(row).rstrip() for row in self.grid)

    # -- grid helpers --------------------------------------------------------------------------
    def _blank_row(self):
        return [" "] * self.cols

    def _scroll_up(self, n=1, top=None):
        top = self.top if top is None else top
        for _ in range(n):
            del self.grid[top]
            self.grid.insert(self.bottom, self._blank_row())

    def _scroll_down(self, n=1, top=None):
        top = self.top if top is None else top
        for _ in range(n):
            del self.grid[self.bottom]
            self.grid.insert(top, self._blank_row())

    def _linefeed(self):
        self.wrap_next = False
        if self.y == self.bottom:
            self._scroll_up()
        elif self.y < self.rows - 1:
            self.y += 1

    def _put(self, ch):
        if unicodedata.combining(ch):
            return
        if not ch.isspace():
            self.drawn = True
        width = 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1
        if self.wrap_next:
            self.x = 0
            self._linefeed()
        if width == 2 and self.x == self.cols - 1:
            self.x = 0
            self._linefeed()
        self.grid[self.y][self.x] = ch
        if width == 2:
            self.grid[self.y][self.x + 1] = ""
        self.x += width
        if self.x >= self.cols:
            self.x = self.cols - 1
            self.wrap_next = True

    def _erase(self, y, x0, x1):
        row = self.grid[y]
        for x in range(max(0, x0), min(self.cols, x1)):
            row[x] = " "

    # -- parser ----------------------------------------------------------------------------------
    def feed(self, data):
        text = self._pending + self._decoder.decode(data)
        self._pending = ""
        i, n = 0, len(text)
        while i < n:
            ch = text[i]
            if ch == "\x1b":
                end = self._escape(text, i)
                if end is None:  # incomplete sequence: keep it for the next chunk
                    self._pending = text[i:]
                    return
                i = end
                continue
            if ch == "\r":
                self.x, self.wrap_next = 0, False
            elif ch in "\n\x0b\x0c":
                self._linefeed()
            elif ch == "\b":
                self.x, self.wrap_next = max(0, self.x - 1), False
            elif ch == "\t":
                self.x = min(self.cols - 1, (self.x // 8 + 1) * 8)
            elif ord(ch) < 0x20 or ch == "\x7f":
                pass
            else:
                self._put(ch)
            i += 1

    def _escape(self, text, i):
        """Handles the escape sequence at text[i]; returns the index after it, or None if incomplete."""
        if i + 1 >= len(text):
            return None
        kind = text[i + 1]
        if kind == "[":
            j = i + 2
            while j < len(text) and not ("\x40" <= text[j] <= "\x7e"):
                j += 1
            if j >= len(text):
                return None
            self._csi(text[i + 2:j], text[j])
            return j + 1
        if kind in "]PX^_":  # OSC, DCS, SOS, PM, APC: skip to BEL or ST
            j = i + 2
            while j < len(text):
                if text[j] == "\x07":
                    return j + 1
                if text[j] == "\x1b":
                    if j + 1 >= len(text):
                        return None
                    if text[j + 1] == "\\":
                        return j + 2
                j += 1
            return None
        if kind in "()*+":  # charset designation takes one more character
            return i + 3 if i + 2 < len(text) else None
        if kind == "7":
            self.saved = (self.x, self.y)
        elif kind == "8":
            self.x, self.y = self.saved
        elif kind == "M":
            if self.y == self.top:
                self._scroll_down()
            else:
                self.y = max(0, self.y - 1)
        elif kind == "D":
            self._linefeed()
        elif kind == "E":
            self.x = 0
            self._linefeed()
        elif kind == "c":
            self.reset()
        return i + 2

    def _csi(self, body, final):
        private = body[:1] if body[:1] and body[:1] in "?<>=" else ""
        if any(c in body for c in " !\"#$%&'*+,-./"):  # intermediates: cursor style etc.
            return
        raw = body[len(private):]
        params = [int(p) if p.isdigit() else 0 for p in re.split("[;:]", raw)] if raw else []

        def p(index, default=1):
            value = params[index] if index < len(params) else 0
            return value if value else default

        if private in ("<", ">", "="):
            return
        if private == "?":
            if final in "hl" and any(mode in (47, 1047, 1049) for mode in params):
                if final == "h" and self.main is None:
                    self.main = (self.grid, self.x, self.y)
                    self.grid = [self._blank_row() for _ in range(self.rows)]
                elif final == "l" and self.main is not None:
                    self.grid, self.x, self.y = self.main
                    self.main = None
            return
        self.wrap_next = False
        if final == "A":
            self.y = max(0, self.y - p(0))
        elif final in "Be":
            self.y = min(self.rows - 1, self.y + p(0))
        elif final in "Ca":
            self.x = min(self.cols - 1, self.x + p(0))
        elif final == "D":
            self.x = max(0, self.x - p(0))
        elif final == "E":
            self.y, self.x = min(self.rows - 1, self.y + p(0)), 0
        elif final == "F":
            self.y, self.x = max(0, self.y - p(0)), 0
        elif final in "G`":
            self.x = min(self.cols - 1, p(0) - 1)
        elif final == "d":
            self.y = min(self.rows - 1, p(0) - 1)
        elif final in "Hf":
            self.y, self.x = min(self.rows - 1, p(0) - 1), min(self.cols - 1, p(1) - 1)
        elif final == "J":
            mode = p(0, 0)
            if mode == 0:
                self._erase(self.y, self.x, self.cols)
                for y in range(self.y + 1, self.rows):
                    self.grid[y] = self._blank_row()
            elif mode == 1:
                self._erase(self.y, 0, self.x + 1)
                for y in range(0, self.y):
                    self.grid[y] = self._blank_row()
            else:
                self.grid = [self._blank_row() for _ in range(self.rows)]
        elif final == "K":
            mode = p(0, 0)
            if mode == 0:
                self._erase(self.y, self.x, self.cols)
            elif mode == 1:
                self._erase(self.y, 0, self.x + 1)
            else:
                self._erase(self.y, 0, self.cols)
        elif final == "L" and self.top <= self.y <= self.bottom:
            self._scroll_down(p(0), top=self.y)
        elif final == "M" and self.top <= self.y <= self.bottom:
            self._scroll_up(p(0), top=self.y)
        elif final == "@":
            row = self.grid[self.y]
            for _ in range(p(0)):
                row.insert(self.x, " ")
                row.pop()
        elif final == "P":
            row = self.grid[self.y]
            for _ in range(p(0)):
                if self.x < len(row):
                    row.pop(self.x)
                    row.append(" ")
        elif final == "X":
            self._erase(self.y, self.x, self.x + p(0))
        elif final == "S":
            self._scroll_up(p(0))
        elif final == "T":
            self._scroll_down(p(0))
        elif final == "r":
            top, bottom = p(0) - 1, (p(1, self.rows)) - 1
            if 0 <= top < bottom < self.rows:
                self.top, self.bottom = top, bottom
                self.x = self.y = 0
        elif final == "s":
            self.saved = (self.x, self.y)
        elif final == "u":
            self.x, self.y = self.saved


class Spec:
    """A test screen: every `require` pattern must be on the screen and no `forbid` pattern."""

    def __init__(self, name, require, keys, forbid=()):
        self.name = name
        self.require = [re.compile(r) for r in require]
        self.forbid = [re.compile(r) for r in forbid]
        self.keys = frozenset(keys)

    def matches(self, text):
        return all(r.search(text) for r in self.require) and not any(r.search(text) for r in self.forbid)


class Policy:
    """Whitelist of test screens for one runtime. Specs are tried in order; `forbid` patterns
    disqualify the whole screen whatever else it shows."""

    def __init__(self, name, screens, forbid=()):
        self.name = name
        self.screens = screens
        self.forbid = [re.compile(r) for r in forbid]

    def classify(self, text):
        if any(r.search(text) for r in self.forbid):
            return None
        return next((spec for spec in self.screens if spec.matches(text)), None)

    def forbidden(self, text):
        return next((r.pattern for r in self.forbid if r.search(text)), None)


class UnsafeScreen(Exception):
    pass


def squeeze(text):
    """Text without whitespace and braille animation cells, for comparing typed input with the screen."""
    return re.sub(r"[\s\u2800-\u28ff]+", "", text)


# Test screens per runtime. Anything else (a trust dialog, a conversation picker, a login or
# onboarding step, a survey, an unknown screen) is not a test screen: the CLI is stopped at once.
POLICIES = {
    "claude": Policy("claude", [
        Spec("permission", [r"Do\s*you\s*want\s*to\s*proceed\?"], {"esc"}),
        Spec("working", [r"(?i)esc\s*to\s*interrupt"], {"esc"}),
        Spec("input", [r"(?m)^❯", r"(?i)manual\s*mode\s*on"], {"text", "enter"}),
        # Printed before the interface starts after a launch that was killed (the 3d scenario does that).
        Spec("starting", [r"(?i)fullscreen\s*renderer\s*didn'?t\s*finish\s*starting"], set()),
    ], forbid=[
        r"(?i)Quick\s*safety\s*check|trust\s*this\s*folder|Do\s*you\s*trust",
        r"(?i)Resume\s*Session|Resume\s*a\s*conversation|Search\s*sessions",
        r"(?i)How\s*is\s*Claude\s*doing",
        r"(?i)Select\s*model|Choose\s*the\s*text\s*style|Select\s*login\s*method|Bypass\s*Permissions\s*mode",
    ]),
    "codex": Policy("codex", [
        Spec("approval", [r"(?i)would\s*you\s*like\s*to\s*run\s*the\s*following\s*command|allow\s*command"], {"esc"}),
        Spec("working", [r"(?i)esc\s*to\s*interrupt"], {"esc"}),
        Spec("input", [r"(?m)^›( |$)", r"(?i)\bGPT-[\w.-]+\s+low\b"], {"text", "enter"}),
        # Loading logo and the empty composer, before the model line shows the configured effort.
        Spec("starting", [r">_\s*OpenAI\s*Codex", r"(?m)^›\s*Ask\s*Codex\s*to\s*do\s*anything"], set()),
    ], forbid=[
        r"(?i)trust\s*this\s*folder|do\s*you\s*trust|command\s*center|Use\s*session\s*directory|Back\s*to\s*Agent",
        r"(?i)Update\s*available|Select\s*(a\s*)?model|Sign\s*in\s*with\s*ChatGPT|Welcome\s*to\s*Codex",
        r"(?i)resume\s*(a\s*)?(previous\s*)?(session|conversation)",
    ]),
}


class GatedTerminal:
    """A CLI in a pseudo-terminal whose input only goes through the screen gate."""

    # Waiting writes nothing, so a slow TUI only costs time (Codex can stall while it starts MCP servers).
    ECHO_TIMEOUT = 10.0
    # Seconds a drawn screen may stay off the whitelist before the CLI is stopped without a write.
    UNKNOWN_LIMIT = 3.0
    # Seconds a startup screen (whitelisted, no keys allowed) may stay before the CLI is stopped.
    STARTUP_LIMIT = 20.0
    # After an echo, wait this long before the next gate check, so a screen change that follows the
    # echo is seen before anything else is written.
    CHAR_DELAY = 0.1
    # Before Enter, the typed text must have stood on a test screen for this long.
    SETTLE = 0.3

    def __init__(self, argv, cwd, env, policy, rows=50, cols=160, debug_path=None, on_event=None):
        self.policy = policy
        self.on_event = on_event or (lambda message: None)
        executable = shutil.which(argv[0], path=env.get("PATH"))
        if not executable:
            raise SystemExit(f"{argv[0]} not found on PATH")
        pid, fd = pty.fork()
        if pid == 0:
            try:
                os.chdir(cwd)
                os.execve(executable, [executable] + argv[1:], env)
            finally:
                os._exit(127)  # never fall back into the driver's own code
        self.pid, self.fd = pid, fd
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        self.screen = Screen(rows, cols)
        self.version = 0
        self.changed = threading.Condition()
        self.history = []  # (time, version) of every screen update
        self.bytes_written = 0
        self.stopped = None  # reason, once the gate has stopped the CLI
        self.screen_at_stop = None
        self.stuck = None  # ("unknown" or "startup", since when) while the screen takes no key
        self.closed = False
        self.debug = open(debug_path, "ab") if debug_path else None
        threading.Thread(target=self._pump, daemon=True).start()

    # -- output side -------------------------------------------------------------------------------
    def _pump(self):
        while not self.closed:
            try:
                ready, _, _ = select.select([self.fd], [], [], 0.2)
                data = os.read(self.fd, 65536) if ready else None
            except OSError:
                break
            if data == b"":
                break
            if data is None:
                self._check_unknown()
                continue
            if self.debug:
                self.debug.write(data)
                self.debug.flush()
            with self.changed:
                # Each query is gated on the screen as it is at the query, and a cursor position query is
                # answered with the position at that point.
                pos = 0
                for match in QUERY.finditer(data):
                    self.screen.feed(data[pos:match.end()])
                    pos = match.end()
                    if self.stopped is None:
                        try:
                            self._send(REPLY, self._reply_to(match))
                        except UnsafeScreen:
                            pass  # stopped: the CLI is killed and gets no reply
                self.screen.feed(data[pos:])
                self.version += 1
                self.history.append((time.time(), self.version))
                text = self.screen.text()
                self.changed.notify_all()
            hit = self.policy.forbidden(text)
            if hit and self.stopped is None:
                self._stop(f"forbidden screen appeared ({hit})")
            self._check_unknown()
        with self.changed:
            self.closed = True
            self.changed.notify_all()

    def _check_unknown(self):
        """Stops the CLI once a drawn screen has been off the whitelist for UNKNOWN_LIMIT seconds in a row,
        or on a startup screen for STARTUP_LIMIT seconds in a row. Runs after every chunk of output and at
        least every 0.2 s."""
        with self.changed:
            if self.stopped is not None:
                return
            kind = None
            if self.screen.drawn:
                spec = self.policy.classify(self.screen.text())
                kind = "unknown" if spec is None else ("startup" if not spec.keys else None)
            if kind is None:
                self.stuck = None
                return
            now = time.time()
            if self.stuck is None or self.stuck[0] != kind:
                self.stuck = (kind, now)
                return
            limit = self.UNKNOWN_LIMIT if kind == "unknown" else self.STARTUP_LIMIT
            if now - self.stuck[1] >= limit:
                self._stop(f"not a test screen for {limit:g} s" if kind == "unknown" else f"startup screen for {limit:g} s")

    def _reply_to(self, match):
        """The reply any terminal would give to the query."""
        query = match.group(0)
        if query == b"\x1b[6n":
            return f"\x1b[{self.screen.y + 1};{self.screen.x + 1}R".encode()
        if query in (b"\x1b[c", b"\x1b[0c"):
            return b"\x1b[?62;22c"
        if query == b"\x1b[?u":
            return b"\x1b[?0u"
        return b"\x1b]" + match.group(1) + b";rgb:0000/0000/0000\x1b\\"

    def snapshot(self):
        with self.changed:
            return self.version, self.screen.text()

    def classify(self):
        return self.policy.classify(self.snapshot()[1])

    def wait(self, predicate, timeout):
        """Waits until predicate(version, text) is true; returns the time it became true or None."""
        deadline = time.time() + timeout
        with self.changed:
            while True:
                if predicate(self.version, self.screen.text()):
                    return time.time()
                remaining = deadline - time.time()
                if remaining <= 0 or self.closed or self.stopped:
                    return None
                self.changed.wait(min(remaining, 0.2))

    def wait_screen(self, names, timeout):
        """Waits for one of the named test screens; returns its spec or None. Writes nothing."""
        found = {}

        def check(_, text):
            spec = self.policy.classify(text)
            if spec and spec.name in names:
                found["spec"] = spec
                return True
            return False
        self.wait(check, timeout)
        return found.get("spec")

    def wait_text(self, pattern, timeout):
        regex = re.compile(pattern)
        return self.wait(lambda _, text: bool(regex.search(text)), timeout)

    # -- input side --------------------------------------------------------------------------------
    def _write(self, data):
        """The only place that writes to the CLI; every byte written is counted."""
        if self.stopped:
            raise UnsafeScreen(self.stopped)
        rest = memoryview(data)
        try:
            while rest:
                written = os.write(self.fd, rest)
                self.bytes_written += written
                rest = rest[written:]
        except OSError:
            pass  # the CLI has gone; nothing more was written

    def _stop(self, reason):
        self.stopped = reason
        self.screen_at_stop = self.snapshot()[1]
        self.on_event(f"STOPPED: {reason}")
        self.kill_group()

    def _gate(self, key):
        """The current screen must be a test screen that allows `key`; otherwise stop the CLI. A query
        reply is allowed on every test screen, and before the CLI has drawn anything."""
        if self.stopped:
            raise UnsafeScreen(self.stopped)
        version, text = self.snapshot()
        spec = self.policy.classify(text)
        if key == REPLY:
            if spec is None and self.screen.drawn:
                self._stop("not a test screen when the CLI queried the terminal")
                raise UnsafeScreen(self.stopped)
            return version, text
        if spec is None:
            self._stop(f"not a test screen before sending {key}")
            raise UnsafeScreen(self.stopped)
        if key not in spec.keys:
            self._stop(f"{key} is not allowed on the {spec.name} screen")
            raise UnsafeScreen(self.stopped)
        return version, text

    def _send(self, key, data):
        """Gate check and write under the screen lock, so no new output is applied in between."""
        with self.changed:
            version, text = self._gate(key)
            self._write(data)
            return version, text, time.time()

    def press(self, key, settle=3.0):
        """Sends one key, waits (up to `settle`) for the screen to react, and returns when it was sent."""
        version, _, sent = self._send(key, KEYS[key])
        self.wait(lambda v, _: v > version, settle)
        return sent

    def type(self, text):
        """Types `text` in writes of one visible character (with any whitespace before it); each write
        must be echoed on a test screen before the next one is sent."""
        writes = re.findall(r"\s*\S", text)
        if "".join(writes) != text:
            raise ValueError("text must not end with whitespace: its echo could not be checked")
        typed = ""
        for chunk in writes:
            typed += chunk
            target = squeeze(typed)[-40:]
            version, screen, _ = self._send("text", chunk.encode())
            before = squeeze(screen).count(target)

            def echoed(v, now):
                return v > version and squeeze(now).count(target) > before and self.policy.classify(now) is not None
            if self.wait(echoed, self.ECHO_TIMEOUT) is None:
                if not self.stopped:
                    self._stop(f"input not echoed on a test screen (after {len(typed)} of {len(text)} characters)")
                raise UnsafeScreen(self.stopped)
            time.sleep(self.CHAR_DELAY)

    def submit(self, text):
        """Types `text`, lets it settle, then presses Enter if the screen still allows it."""
        self.type(text)
        time.sleep(self.SETTLE)
        if self.stopped:
            raise UnsafeScreen(self.stopped)
        if squeeze(text)[-40:] not in squeeze(self.snapshot()[1]):
            self._stop("typed text no longer on the screen before Enter")
            raise UnsafeScreen(self.stopped)
        return self.press("enter")

    # -- lifecycle ---------------------------------------------------------------------------------
    def alive(self):
        try:
            pid, _ = os.waitpid(self.pid, os.WNOHANG)
            return pid == 0
        except ChildProcessError:
            return False

    def kill_group(self, sig=signal.SIGKILL):
        try:
            os.killpg(self.pid, sig)
        except ProcessLookupError:
            return
        except PermissionError:
            pass  # macOS reports EPERM when only the exited (zombie) leader is left; reap it below
        if sig == signal.SIGKILL:
            try:
                os.waitpid(self.pid, 0)  # reap at once, as an interactive shell would
            except ChildProcessError:
                pass

    def close(self):
        self.closed = True
        if self.debug:
            self.debug.close()
