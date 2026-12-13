"""Tests for the screen gate (PLAN v2, AC-S.4), against a fake TUI that records every byte it receives.

Run from the repository root: python3 -m unittest scripts/test_screen_gate.py
"""
import json
import os
import shutil
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screen_gate  # noqa: E402

# The fake TUI draws one screen, echoes typed characters into an input line and, depending on the mode,
# switches to another screen. Every chunk it reads is recorded with whether the switch had happened.
FAKE_TUI = r'''
import json, os, sys, time, tty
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
}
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
    os.write(1, b"\x1b[2J\x1b[10;5H\x1b[6n")  # cursor position query right after a move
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
    if switched:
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
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="atm-gate-test-")
        self.fake = os.path.join(self.dir, "fake_tui.py")
        with open(self.fake, "w") as f:
            f.write(FAKE_TUI)
        self.record = os.path.join(self.dir, "received.jsonl")
        self.terminals = []

    def tearDown(self):
        for term in self.terminals:
            term.kill_group()
            term.close()
        shutil.rmtree(self.dir, ignore_errors=True)

    def start(self, mode, switch_at=0, policy="codex"):
        env = {"PATH": os.environ.get("PATH", ""), "TERM": "xterm-256color", "HOME": self.dir}
        term = screen_gate.GatedTerminal([sys.executable, "-I", self.fake, mode, self.record, str(switch_at)],
                                         self.dir, env, screen_gate.POLICIES[policy], rows=24, cols=100)
        self.terminals.append(term)
        self.assertTrue(term.wait(lambda _, text: bool(text.strip()), 10), "fake TUI drew nothing")
        time.sleep(0.2)
        return term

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
        sent = b"".join(bytes.fromhex(r["bytes"]) for r in self.received())
        self.assertEqual(sent, TEXT.encode(), "every character, and no Enter")
        self.assertEqual(self.bytes_after_switch(), 0)

    # -- 3. the screen changes in the middle of typing: no byte after the change ------------------
    def test_no_byte_after_a_switch_triggered_by_a_character(self):
        term = self.start("switch-on-char", switch_at=5)
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.submit(TEXT)
        self.assert_stopped(term)
        self.assertEqual(self.bytes_after_switch(), 0)
        self.assertEqual(sum(len(bytes.fromhex(r["bytes"])) for r in self.received()), 5)

    def test_no_byte_after_a_switch_right_after_an_echo(self):
        term = self.start("switch-after-echo", switch_at=8)
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.submit(TEXT)
        self.assert_stopped(term)
        self.assertEqual(self.bytes_after_switch(), 0)

    # -- the gate does not block a normal test screen ----------------------------------------------
    def test_prompt_is_typed_and_submitted_on_a_test_screen(self):
        term = self.start("ok")
        term.submit(TEXT)
        sent = b"".join(bytes.fromhex(r["bytes"]) for r in self.received())
        self.assertEqual(sent, TEXT.encode() + b"\r")
        self.assertIsNone(term.stopped)
        self.assertEqual(term.classify().name, "working")

    def test_key_not_allowed_on_the_screen_is_not_sent(self):
        term = self.start("ok")
        with self.assertRaises(screen_gate.UnsafeScreen):
            term.press("ctrl-c")  # not on the input screen's list
        self.assert_stopped(term)
        self.assertEqual(self.received(), [])


    def test_cursor_position_query_is_answered_with_the_position_at_the_query(self):
        env = {"PATH": os.environ.get("PATH", ""), "TERM": "xterm-256color", "HOME": self.dir}
        term = screen_gate.GatedTerminal([sys.executable, "-I", self.fake, "dsr", self.record, "0"],
                                         self.dir, env, screen_gate.POLICIES["codex"], rows=24, cols=100)
        self.terminals.append(term)
        deadline = time.time() + 10
        while not self.received() and time.time() < deadline:
            time.sleep(0.05)
        self.assertEqual(b"".join(bytes.fromhex(r["bytes"]) for r in self.received()), b"\x1b[10;5R")
        self.assertEqual(term.bytes_written, 0, "query replies are not user input")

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
