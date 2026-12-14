"""Tests for the screen gate (PLAN v2, AC-S.4), against a fake TUI that records every byte it receives.

Every byte the gate writes to the CLI's terminal is also seen at os.write, and checked against both
bytes_written and what the fake TUI received: query replies count like keys.

Run from the repository root: python3 -m unittest scripts/test_screen_gate.py
"""
import json
import os
import shutil
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screen_gate  # noqa: E402

# The fake TUI draws one screen, echoes typed characters into an input line and, depending on the mode,
# switches to another screen. Every chunk it reads is recorded with whether the switch had happened.
FAKE_TUI = r'''
import json, os, sys, threading, time, tty
mode, record, switch_at = sys.argv[1], sys.argv[2], int(sys.argv[3])
tty.setraw(0)
CODEX_FOOTER = ["", "  GPT-6.2-Astra low · ~/demo", "  ← for agents · ? for shortcuts"]
STATIC = {
    "trust-codex": ["Do you trust the contents of this directory?", "", "› 1. Yes, continue", "  2. No, quit",
                    "", "  GPT-6.2-Astra low · ~/demo", "Press enter to continue"],
    "trust-claude": ["Accessing workspace:", "", "/work/atm-scn-demo", "", "Quick safety check: Is this a project you created or one you trust?",
                     "❯ 1. No, exit", "  2. Yes, I trust this folder", "", "  ⏸ manual mode on"],
    "command-center": ["Agent command center", "", "› Ask Codex to do anything", "", "  GPT-6.2-Astra low · ~/demo"],
    "unknown": ["Welcome! Press any key to continue."],
    # Claude's startup notice with something unrecognised under it: it matches the startup screen.
    "claude-renderer-stuck": ["Error: fullscreen renderer didn't finish starting", "", "Press any key to retry"],
}
QUERIES = [b"\x1b[6n", b"\x1b[c", b"\x1b]11;?\x1b\\", b"\x1b[?u"]  # cursor, attributes, colour, keyboard
switched = False
typed = ""

def draw(lines):
    os.write(1, ("\x1b[2J\x1b[H" + "\r\n".join(lines)).encode())

def input_screen():
    draw(["  >_ OpenAI Codex (v0.0.0)", "", "› " + typed] + CODEX_FOOTER)

def switch():
    global switched
    switched = True
    draw(STATIC["command-center"])

if mode == "dsr":
    os.write(1, b"\x1b[2J\x1b[10;5H\x1b[6n")  # blank screen: cursor position query right after a move
elif mode == "unknown-query":  # an unknown screen and a terminal query in the same write
    switched = True
    os.write(1, ("\x1b[2J\x1b[H" + STATIC["unknown"][0]).encode() + QUERIES[switch_at])
elif mode == "unknown-then-query":  # the unknown screen first, the query in a later write
    switched = True
    draw(STATIC["unknown"])
    time.sleep(0.3)
    os.write(1, QUERIES[switch_at])
elif mode == "cleared-then-query":  # the unknown screen first, then cleared, then the query
    switched = True
    draw(STATIC["unknown"])
    time.sleep(0.3)
    os.write(1, b"\x1b[2J\x1b[H" + QUERIES[switch_at])
elif mode == "unknown-animated":  # an unknown screen whose spinner keeps changing
    switched = True
    def animate():
        for i in range(200):
            draw(["Loading " + "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"[i % 10], "Press any key to continue."])
            time.sleep(0.1)
    threading.Thread(target=animate, daemon=True).start()
elif mode == "slow-draw":  # a test screen drawn in three pieces 0.9 s apart (unknown in between)
    os.write(1, b"\x1b[2J\x1b[H  >_ OpenAI Codex (v0.0.0)")
    time.sleep(0.9)
    os.write(1, "\r\n\r\n› ".encode())
    time.sleep(0.9)
    os.write(1, "\r\n".join([""] + CODEX_FOOTER).encode())
elif mode == "codex-starting":  # Codex's loading screen with the empty composer
    draw(["  >_ OpenAI Codex (v0.167.0)", "     loading", "", "› Ask Codex to do anything", "  ? for shortcuts"])
elif mode == "input-query":  # a test screen, then a cursor position query
    input_screen()
    time.sleep(0.3)
    os.write(1, b"\x1b[6n")
elif mode in STATIC:
    switched = True  # the first screen is already not a test screen
    draw(STATIC[mode])
else:
    input_screen()
received = 0
while True:
    data = os.read(0, 1024)
    if not data:
        break
    with open(record, "a") as f:
        f.write(json.dumps({"after_switch": switched, "bytes": data.hex()}) + "\n")
    if switched or mode in ("dsr", "input-query", "slow-draw", "codex-starting"):
        continue
    for b in data:
        ch = chr(b)
        if ch == "\r":
            if mode == "ok":
                typed = ""
                draw(["  >_ OpenAI Codex (v0.0.0)", "", "• Working (0s • esc to interrupt)", "", "› "] + CODEX_FOOTER)
            continue
        received += 1
        if mode == "switch-on-char" and received == switch_at:
            switch()
            break
        typed += ch
        input_screen()
        if mode == "switch-after-echo" and received == switch_at:
            time.sleep(0.05)
            switch()
            break
        if mode == "switch-before-enter" and received == switch_at:
            time.sleep(0.05)
            switch()
            break
'''

TEXT = "Reply with ATM_OK"


class ScreenGateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Sees every write to every file descriptor; sent_to() keeps those to the CLI's terminal.
        cls.patcher = mock.patch.object(screen_gate.os, "write", wraps=os.write)
        cls.spy = cls.patcher.start()

    @classmethod
    def tearDownClass(cls):
        cls.patcher.stop()

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="atm-gate-test-")
        self.fake = os.path.join(self.dir, "fake_tui.py")
        with open(self.fake, "w") as f:
            f.write(FAKE_TUI)
        self.record = os.path.join(self.dir, "received.jsonl")
        self.terminals = []
        self.spy.reset_mock()

    def tearDown(self):
        for term in self.terminals:
            term.kill_group()
            term.close()
        shutil.rmtree(self.dir, ignore_errors=True)

    def launch(self, mode, switch_at=0, policy="codex"):
        env = {"PATH": os.environ.get("PATH", ""), "TERM": "xterm-256color", "HOME": self.dir}
        term = screen_gate.GatedTerminal([sys.executable, "-I", self.fake, mode, self.record, str(switch_at)],
                                         self.dir, env, screen_gate.POLICIES[policy], rows=24, cols=100)
        self.terminals.append(term)
        return term

    def start(self, mode, switch_at=0, policy="codex"):
        term = self.launch(mode, switch_at, policy)
        self.assertTrue(term.wait(lambda _, text: bool(text.strip()), 10), "fake TUI drew nothing")
        time.sleep(0.2)
        return term

    def sent_to(self, term):
        """Bytes written to the CLI's terminal, as seen at os.write."""
        return b"".join(bytes(c.args[1]) for c in self.spy.call_args_list if c.args and c.args[0] == term.fd)

    def received_bytes(self):
        return b"".join(bytes.fromhex(r["bytes"]) for r in self.received())

    def assert_counted(self, term):
        """bytes_written is exactly what reached the terminal."""
        self.assertEqual(term.bytes_written, len(self.sent_to(term)))

    def received(self):
        if not os.path.exists(self.record):
            return []
        with open(self.record) as f:
            return [json.loads(line) for line in f]

    def bytes_after_switch(self):
        return sum(len(bytes.fromhex(r["bytes"])) for r in self.received() if r["after_switch"])

    def assert_stopped(self, term):
        self.assertIsNotNone(term.stopped)
        deadline = time.time() + 5
        while term.alive() and time.time() < deadline:
            time.sleep(0.05)
        self.assertFalse(term.alive(), "the CLI must be killed")

    # -- 1. the very first screen is not a test screen: nothing is written --------------------------
    def check_start_screen(self, mode, policy):
        term = self.start(mode, policy=policy)
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.submit(TEXT)
        self.assert_stopped(term)
        self.assertEqual(term.bytes_written, 0)
        self.assertEqual(self.sent_to(term), b"")
        self.assertEqual(self.received(), [])

    def test_codex_trust_dialog_at_start_gets_zero_bytes(self):
        self.check_start_screen("trust-codex", "codex")

    def test_claude_trust_dialog_at_start_gets_zero_bytes(self):
        self.check_start_screen("trust-claude", "claude")

    def test_command_center_at_start_gets_zero_bytes(self):
        self.check_start_screen("command-center", "codex")

    def test_unknown_screen_at_start_gets_zero_bytes(self):
        for policy in ("codex", "claude"):
            with self.subTest(policy=policy):
                self.tearDown()
                self.setUp()
                self.check_start_screen("unknown", policy)

    # -- 2. the screen changes after the prompt is typed: Enter is not sent -----------------------
    def test_enter_is_not_sent_when_the_screen_changes_after_typing(self):
        term = self.start("switch-before-enter", switch_at=len(TEXT))
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.submit(TEXT)
        self.assert_stopped(term)
        self.assertEqual(self.received_bytes(), TEXT.encode(), "every character, and no Enter")
        self.assertEqual(self.sent_to(term), TEXT.encode())
        self.assert_counted(term)
        self.assertEqual(self.bytes_after_switch(), 0)

    # -- 3. the screen changes in the middle of typing: no byte after the change ------------------
    def test_no_byte_after_a_switch_triggered_by_a_character(self):
        term = self.start("switch-on-char", switch_at=5)
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.submit(TEXT)
        self.assert_stopped(term)
        self.assertEqual(self.bytes_after_switch(), 0)
        self.assertEqual(len(self.received_bytes()), 5)
        self.assertEqual(len(self.sent_to(term)), 5)
        self.assert_counted(term)

    def test_no_byte_after_a_switch_right_after_an_echo(self):
        term = self.start("switch-after-echo", switch_at=8)
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.submit(TEXT)
        self.assert_stopped(term)
        self.assertEqual(self.bytes_after_switch(), 0)
        self.assertEqual(len(self.sent_to(term)), 8)
        self.assert_counted(term)

    # -- the gate does not block a normal test screen ----------------------------------------------
    def test_prompt_is_typed_and_submitted_on_a_test_screen(self):
        term = self.start("ok")
        term.submit(TEXT)
        self.assertEqual(self.received_bytes(), TEXT.encode() + b"\r")
        self.assertEqual(self.sent_to(term), TEXT.encode() + b"\r")
        self.assert_counted(term)
        self.assertIsNone(term.stopped)
        self.assertEqual(term.classify().name, "working")

    def test_key_not_allowed_on_the_screen_is_not_sent(self):
        term = self.start("ok")
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.press("ctrl-c")  # not on the input screen's list
        self.assert_stopped(term)
        self.assertEqual(self.received(), [])
        self.assertEqual(self.sent_to(term), b"")

    # -- 4. terminal queries: a reply is input, gated and counted like a key --------------------------
    def wait_received(self, timeout=10):
        deadline = time.time() + timeout
        while not self.received() and time.time() < deadline:
            time.sleep(0.05)

    def test_terminal_query_on_an_unknown_screen_gets_zero_bytes_and_the_cli_is_killed(self):
        """The reviewer's case: an unknown screen at start that queries the terminal. Nothing is replied,
        and the CLI is killed at the query; the same for each query the gate knows, and when the screen
        was cleared just before the query (a blank screen counts only before anything was drawn)."""
        queries = ["cursor position", "device attributes", "background colour", "keyboard mode"]
        for mode in ("unknown-query", "unknown-then-query", "cleared-then-query"):
            for index, query in enumerate(queries):
                with self.subTest(mode=mode, query=query):
                    self.record = os.path.join(self.dir, f"received-{mode}-{index}.jsonl")
                    started = time.time()
                    term = self.launch(mode, switch_at=index)
                    deadline = time.time() + 5
                    while term.alive() and time.time() < deadline:
                        time.sleep(0.02)
                    self.assertFalse(term.alive(), "the CLI must be killed (it never exits by itself)")
                    # The reason shows the query stopped it, not the UNKNOWN_LIMIT timeout; the time bound
                    # only allows for a slow start of the fake TUI on a loaded machine.
                    self.assertIn("queried the terminal", term.stopped or "")
                    self.assertLess(time.time() - started, 5)
                    time.sleep(0.3)
                    self.assertEqual(self.received(), [], "the CLI received no byte")
                    self.assertEqual(self.sent_to(term), b"", "no byte was written to its terminal")
                    self.assertEqual(term.bytes_written, 0)

    # -- 5. a screen that stays off the whitelist is stopped without a write ---------------------------
    def wait_dead(self, term, timeout):
        deadline = time.time() + timeout
        while term.alive() and time.time() < deadline:
            time.sleep(0.05)

    def test_unknown_screen_that_stays_without_queries_is_stopped_within_the_limit(self):
        """The reviewer's case: a complete unknown screen that waits for input and sends no terminal query.
        It is stopped UNKNOWN_LIMIT seconds after it appeared, with no byte written; an unknown screen
        that keeps animating is stopped the same way."""
        limit = screen_gate.GatedTerminal.UNKNOWN_LIMIT
        for mode in ("unknown", "unknown-animated"):
            with self.subTest(mode=mode):
                self.record = os.path.join(self.dir, f"received-{mode}.jsonl")
                term = self.start(mode)
                shown = time.time()
                self.wait_dead(term, limit + 3)
                elapsed = time.time() - shown
                self.assertFalse(term.alive(), "the CLI is killed without any write")
                self.assertGreater(elapsed, limit - 0.5, "not before the limit")
                self.assertLess(elapsed, limit + 1.5, "soon after the limit")
                self.assertIn(f"not a test screen for {limit:g} s", term.stopped or "")
                self.assertEqual(self.received(), [], "the CLI received no byte")
                self.assertEqual(self.sent_to(term), b"")
                self.assertEqual(term.bytes_written, 0)

    def test_screen_drawn_in_pieces_is_not_stopped(self):
        """Half-drawn frames are off the whitelist only until the next piece arrives (here 1.8 s in all)."""
        term = self.start("slow-draw")
        time.sleep(screen_gate.GatedTerminal.UNKNOWN_LIMIT + 1.5)
        self.assertIsNone(term.stopped)
        self.assertTrue(term.alive())
        self.assertEqual(term.classify().name, "input")

    def test_codex_startup_screen_is_not_stopped_and_takes_no_key(self):
        term = self.start("codex-starting")
        time.sleep(screen_gate.GatedTerminal.UNKNOWN_LIMIT + 1)
        self.assertIsNone(term.stopped)
        self.assertEqual(term.classify().name, "starting")
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.press("enter")
        self.assert_stopped(term)
        self.assertEqual(self.received(), [])
        self.assertEqual(self.sent_to(term), b"")

    def test_startup_screen_that_stays_is_stopped_within_the_startup_limit(self):
        """A startup screen takes no key and may stay only STARTUP_LIMIT seconds (2 s here): the CLI is then
        stopped with no byte written, also when unrecognised content shares the screen with the startup text."""
        with mock.patch.object(screen_gate.GatedTerminal, "STARTUP_LIMIT", 2.0):
            for mode, policy in (("codex-starting", "codex"), ("claude-renderer-stuck", "claude")):
                with self.subTest(mode=mode):
                    self.record = os.path.join(self.dir, f"received-{mode}.jsonl")
                    term = self.start(mode, policy=policy)
                    self.assertEqual(term.classify().name, "starting")
                    shown = time.time()
                    self.wait_dead(term, 5)
                    elapsed = time.time() - shown
                    self.assertFalse(term.alive(), "the CLI is killed without any write")
                    self.assertGreater(elapsed, 1.3, "not before the limit")
                    self.assertLess(elapsed, 3.5, "soon after the limit")
                    self.assertIn("startup screen for 2 s", term.stopped or "")
                    self.assertEqual(self.received(), [], "the CLI received no byte")
                    self.assertEqual(self.sent_to(term), b"")
                    self.assertEqual(term.bytes_written, 0)

    def test_cursor_query_on_a_blank_start_screen_is_answered_and_counted(self):
        """Codex asks for the cursor position before it draws anything: the reply is sent and counted."""
        term = self.launch("dsr")
        self.wait_received()
        self.assertEqual(self.received_bytes(), b"\x1b[10;5R", "the position at the query")
        self.assertEqual(self.sent_to(term), b"\x1b[10;5R")
        self.assertEqual(term.bytes_written, 7)
        self.assertIsNone(term.stopped)

    def test_cursor_query_on_a_test_screen_is_answered_and_counted(self):
        term = self.start("input-query")
        self.wait_received()
        self.assertEqual(len(self.received_bytes()), term.bytes_written)
        self.assertRegex(self.sent_to(term), rb"^\x1b\[\d+;\d+R$")
        self.assert_counted(term)
        self.assertIsNone(term.stopped)

    def test_exec_failure_does_not_return_into_the_driver(self):
        env = {"PATH": os.environ.get("PATH", ""), "TERM": "xterm-256color", "HOME": self.dir}
        term = screen_gate.GatedTerminal([sys.executable, "-I", self.fake, "ok", self.record, "0"],
                                         os.path.join(self.dir, "missing-folder"), env, screen_gate.POLICIES["codex"])
        self.terminals.append(term)
        _, status = os.waitpid(term.pid, 0)
        self.assertEqual(os.waitstatus_to_exitcode(status), 127)


class ScreenEmulatorTests(unittest.TestCase):
    def test_cursor_positioning_keeps_gaps_between_words(self):
        screen = screen_gate.Screen(5, 40)
        screen.feed(b"\x1b[12G\x1b[1mClaude\x1b[19GCode\x1b[24Gv2")
        self.assertEqual(screen.text().splitlines()[0], " " * 11 + "Claude Code v2")

    def test_erase_and_alternate_screen(self):
        screen = screen_gate.Screen(5, 40)
        screen.feed(b"hello\r\nworld\x1b[1;1H\x1b[2K")
        self.assertEqual(screen.text().splitlines()[:2], ["", "world"])
        screen.feed(b"\x1b[?1049hother")
        self.assertIn("other", screen.text())
        screen.feed(b"\x1b[?1049l")
        self.assertIn("world", screen.text())
        self.assertNotIn("other", screen.text())

    def test_split_escape_sequence_and_utf8(self):
        screen = screen_gate.Screen(5, 40)
        data = "\x1b[3G❯ ok".encode()
        for i in range(len(data)):
            screen.feed(data[i:i + 1])
        self.assertEqual(screen.text().splitlines()[0], "  ❯ ok")


if __name__ == "__main__":
    unittest.main()
