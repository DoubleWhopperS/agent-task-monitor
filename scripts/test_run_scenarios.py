"""Tests for scripts/run-scenarios.py in a synthetic setting (PLAN v2, AC-S.2 and AC-S.3).

The driver runs for real: HOME and TMPDIR point into a temporary folder that holds a synthetic
~/.codex/auth.json and the three guarded files, a stand-in `codex` comes first on PATH, and a stand-in
probe reports the events of an aborted turn. The stand-in CLI shows Codex's working screen and answers
Esc, so the `abort` scenario passes end to end. With the `ac9` switch the stand-in CLI replies, echoes the
next prompt and replies again, and the stand-in probe's `monitor` / `dump-state` play the app's engine
(AC9). No real CLI, configuration or credential is touched.

Run from the repository root: python3 -m unittest scripts/test_run_scenarios.py
"""
import glob
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
DRIVER = os.path.join(SCRIPTS, "run-scenarios.py")

# Stand-in for the codex CLI. Switches are files in HOME (the driver passes only a fixed list of
# variables): move-auth / lock-auth move the original auth.json away or make it unreadable once the
# driver has made its copy; unknown-screen shows a screen that is not on the whitelist.
FAKE_CODEX = """#!{python} -I
import os, re, sys, time, tty
home, codex_home = os.environ["HOME"], os.environ.get("CODEX_HOME", "")
if sys.argv[1:2] == ["--version"]:
    print("codex-cli 0.0.0-test")
    sys.exit(0)
auth = os.path.join(home, ".codex", "auth.json")
if os.path.exists(os.path.join(home, "move-auth")):
    os.replace(auth, os.path.join(home, "auth.json.moved"))
if os.path.exists(os.path.join(home, "lock-auth")):
    os.chmod(auth, 0)
sessions = os.path.join(codex_home, "sessions")
os.makedirs(sessions, exist_ok=True)
with open(os.path.join(sessions, "stand-in.jsonl"), "w") as handle:
    handle.write(" ".join(sys.argv[1:]) + "\\n")  # the prompt carries the run marker
tty.setraw(0)
def draw(lines):
    os.write(1, ("\\x1b[2J\\x1b[H" + "\\r\\n".join(lines)).encode())
footer = ["", "  GPT-6.2-Astra low · ~/demo"]
logo = "  >_ OpenAI Codex (v0.0.0)"
def word(prompt):
    match = re.search(r"the word (\\w+), and nothing else", prompt)
    return "ATM_" + (match.group(1) if match else "?")
if os.path.exists(os.path.join(home, "unknown-screen")):
    draw(["Welcome! Press any key to continue."])
elif os.path.exists(os.path.join(home, "ac9")):
    # AC9: the first turn replies after 1 s; typed keys are echoed on the input line; Enter submits.
    draw([logo, "", "• Working (0s • esc to interrupt)", "", "› "] + footer)
    time.sleep(1)
    replies, typed = [word(sys.argv[-1])], ""
    draw([logo, ""] + replies + ["", "› "] + footer)
    open(os.path.join(sessions, "replied"), "w").close()
    while True:
        data = os.read(0, 1024)
        if not data:
            break
        for char in data.decode(errors="ignore"):
            if char == "\\r":
                open(os.path.join(sessions, "second-input"), "w").close()
                replies.append(word(typed))
                typed = ""
            else:
                typed += char
        draw([logo, ""] + replies + ["", "› " + typed] + footer)
else:
    draw([logo, "", "• Working (0s • esc to interrupt)", "", "› "] + footer)
while True:
    data = os.read(0, 1024)
    if not data:
        break
    if b"\\x1b" in data:
        open(os.path.join(sessions, "esc-pressed"), "w").close()
        draw([logo, "", "■ Conversation interrupted", "", "› "] + footer)
"""
# Stand-in for atm-probe. `watch`: a running event once the stand-in CLI has started (it writes into the
# session folder the driver passes as --codex-root), then an aborted event once it has received Esc, or a
# completed event once it has replied. `monitor` plays the app's engine: it writes the state `dump-state`
# prints into --state-dir. Switches in HOME change what they report:
#   short-turn           the completed turn lasted 1 s
#   waiting-card         the card is listed as waiting for approval instead of completed
#   closed-before-enter  the card is handled as sessionClosed 1.5 s after it was listed, before any input
FAKE_PROBE = """#!{python} -I
import datetime, json, os, sys, time
args = sys.argv[1:]
command = args[0]
home = os.environ["HOME"]
root = args[args.index("--codex-root") + 1] if "--codex-root" in args else ""
def switch(name):
    return os.path.exists(os.path.join(home, name))
def flag(name):
    return os.path.exists(os.path.join(root, name))
def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).isoformat().replace("+00:00", "Z")
def emit(state, raw, **extra):
    print(json.dumps(dict({{"event": "change", "alias": "s1", "runtime": "codex", "entry": "cli", "entryRaw": "cli",
                            "state": state, "raw": raw, "alive": True, "subagent": False}}, **extra)), flush=True)
if command == "watch":
    deadline = time.time() + 120
    while time.time() < deadline and not flag("stand-in.jsonl"):
        time.sleep(0.1)
    emit("running", "task_started")
    while time.time() < deadline:
        if flag("esc-pressed"):
            emit("aborted", "turn_aborted")
            break
        if flag("replied"):
            emit("completed", "task_complete", statusUpdatedAt=iso(time.time()), turnSeconds=1.0 if switch("short-turn") else 15.0)
            break
        time.sleep(0.1)
    time.sleep(60)
elif command == "monitor":
    state_dir = args[args.index("--state-dir") + 1]
    card = {{"entry": "0123456789ab", "runtime": "codex", "source": "cli",
             "reason": "waiting" if switch("waiting-card") else "completed", "enteredAt": "", "remindersSent": 0}}
    handled_at = None
    while True:
        attention, handled, notifications = [], [], 0
        if flag("replied"):
            notifications = 1
            listed = os.path.getmtime(os.path.join(root, "replied"))
            closed = switch("closed-before-enter") and time.time() - listed > 1.5
            if closed or flag("second-input"):
                handled_at = handled_at or time.time()
                handled = [dict(card, handledBy="sessionClosed" if closed else "newInput", handledAt=iso(handled_at))]
            else:
                attention = [card]
        state = {{"attention": attention, "running": [], "handled": handled, "runtimes": [],
                  "notifications": notifications, "firstNotifications": notifications, "reminders": 0}}
        with open(os.path.join(state_dir, "dump.tmp"), "w") as handle:
            json.dump(state, handle)
        os.replace(os.path.join(state_dir, "dump.tmp"), os.path.join(state_dir, "dump.json"))
        time.sleep(0.2)
elif command == "dump-state":
    try:
        with open(os.path.join(args[args.index("--state-dir") + 1], "dump.json")) as handle:
            print(handle.read())
    except OSError:
        print(json.dumps({{"attention": [], "running": [], "handled": [], "runtimes": [], "notifications": 0,
                          "firstNotifications": 0, "reminders": 0}}))
"""
REMOVED = "PASS S.2 temporary CODEX_HOME, including the auth.json copy, removed at exit"


class DriverTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="atm-driver-test-")
        self.home = os.path.join(self.dir, "home")
        self.tmp = os.path.join(self.dir, "tmp")
        self.bin = os.path.join(self.dir, "bin")
        self.out = os.path.join(self.dir, "out")
        for path in (os.path.join(self.home, ".codex"), self.tmp, self.bin):
            os.makedirs(path)
        self.auth = os.path.join(self.home, ".codex", "auth.json")
        with open(self.auth, "w") as handle:
            json.dump({"tokens": {"access_token": "synthetic-access-token-0123456789"}}, handle)
        os.chmod(self.auth, 0o600)
        # The three guarded files (AC4a/AC4b), with no line naming the project.
        os.makedirs(os.path.join(self.home, ".claude"))
        for name, body in ((".claude/settings.json", "{}\n"), (".codex/config.toml", 'model = "test"\n'), (".codex/hooks.json", "{}\n")):
            with open(os.path.join(self.home, name), "w") as handle:
                handle.write(body)
        self.probe = os.path.join(self.bin, "atm-probe")
        for path, body in ((os.path.join(self.bin, "codex"), FAKE_CODEX), (self.probe, FAKE_PROBE)):
            with open(path, "w") as handle:
                handle.write(body.format(python=sys.executable))
            os.chmod(path, 0o755)

    def tearDown(self):
        if os.path.exists(self.auth):
            os.chmod(self.auth, 0o600)
        shutil.rmtree(self.dir, ignore_errors=True)

    def run_driver(self, *switches, scenario="abort"):
        for switch in switches:
            open(os.path.join(self.home, switch), "w").close()
        env = {"HOME": self.home, "TMPDIR": self.tmp, "PATH": self.bin + os.pathsep + os.environ.get("PATH", ""),
               "LANG": "en_US.UTF-8"}
        self.assertEqual(shutil.which("codex", path=env["PATH"]), os.path.join(self.bin, "codex"),
                         "the stand-in must be the codex that runs")
        result = subprocess.run([sys.executable, "-I", DRIVER, "codex", "--out-dir", self.out, "--scenarios", scenario,
                                 "--probe", self.probe], cwd=os.path.dirname(SCRIPTS), env=env,
                                capture_output=True, text=True, timeout=240)
        return result, self.log("codex-cli-batch.md")

    def log(self, name):
        path = os.path.join(self.out, name)
        if not os.path.exists(path):
            return ""
        with open(path) as handle:
            return handle.read()

    def leftover_copies(self):
        return glob.glob(os.path.join(self.tmp, "atm-codex-home-*"))

    def safety_lines(self, stdout):
        return [line for line in stdout.splitlines() if line.startswith(("PASS ", "FAIL ", "INFO "))]

    # -- control: the stand-in completes the scenario and every check passes --------------------------------
    def test_control_passes_end_to_end(self):
        result, _ = self.run_driver()
        self.assertEqual(self.leftover_copies(), [])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("abort: pass", result.stdout)
        self.assertFalse([line for line in self.safety_lines(result.stdout) if line.startswith("FAIL")])
        self.assertIn("PASS S.2 auth.json copy at the end is identical to the original", result.stdout)

    # -- AC-S.2: the original existed at the start and cannot be hashed at the end --------------------------
    def check_end_check_failure(self, switch, error):
        result, batch_log = self.run_driver(switch)
        self.assertEqual(self.leftover_copies(), [], "the temporary CODEX_HOME with the copy is removed")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.returncode, 3, "a failed safety check")
        failure = f"FAIL S.2 the end check of the auth.json copy failed ({error})"
        self.assertIn(failure, result.stdout)
        self.assertIn("- " + failure, batch_log)
        self.assertIn(REMOVED, result.stdout)
        self.assertIn("abort: pass", result.stdout, "the scenario itself completed")
        self.assertIn("PASS S.2 no auth.json value appears in the logs", result.stdout,
                      "the log search uses the values read when the copy was made")
        self.assertNotIn("Traceback", result.stderr)

    def test_original_moved_away_after_the_copy_fails_the_batch(self):
        """The reviewer's case: the original is moved away mid-batch; before the fix the batch exited 0."""
        self.check_end_check_failure("move-auth", "FileNotFoundError")
        self.assertFalse(os.path.exists(self.auth))

    @unittest.skipIf(os.geteuid() == 0, "root can read a file with mode 000")
    def test_original_made_unreadable_after_the_copy_fails_the_batch(self):
        self.check_end_check_failure("lock-auth", "PermissionError")
        self.assertEqual(stat.S_IMODE(os.stat(self.auth).st_mode), 0)

    # -- AC4b: a line naming the project in a guarded file fails the batch ------------------------------------
    def test_project_mark_in_a_guarded_file_fails_the_batch(self):
        with open(os.path.join(self.home, ".claude", "settings.json"), "w") as handle:
            handle.write('{\n  "hooks": {"Stop": [{"command": "open -a AgentTaskMonitor"}]}\n}\n')
        result, batch_log = self.run_driver()
        self.assertEqual(result.returncode, 3, "a failed safety check")
        failure = "FAIL AC4b lines naming the project"
        self.assertIn(failure, result.stdout)
        self.assertIn("before 1/0/0, after 1/0/0", result.stdout)
        self.assertIn("- " + failure, batch_log)
        self.assertIn("abort: pass", result.stdout, "the scenario itself completed")

    # -- AC4a/AC4b: a guarded file that cannot be hashed or searched is no evidence --------------------------
    def test_missing_guarded_file_fails_the_batch(self):
        """The reviewer's case: hooks.json is missing at both ends; before the fix both checks passed."""
        os.remove(os.path.join(self.home, ".codex", "hooks.json"))
        result, batch_log = self.run_driver()
        self.assertEqual(result.returncode, 3, "a failed safety check")
        failure = "FAIL AC4a a guarded file could not be hashed: ~/.codex/hooks.json missing before, ~/.codex/hooks.json missing after"
        self.assertIn(failure, result.stdout)
        self.assertIn("- " + failure, batch_log)
        self.assertIn("| `~/.codex/hooks.json` | `missing` | `missing` | **no** |", batch_log)
        self.assertIn("FAIL AC4b lines naming the project", result.stdout)
        self.assertIn("before 0/0/missing, after 0/0/missing", result.stdout)
        self.assertNotIn("PASS AC4", result.stdout)
        self.assertIn("abort: pass", result.stdout, "the scenario itself completed")

    # -- AC9: the scenario passes only on a long turn, its completion card, one notification and new input ---
    def run_ac9(self, *switches):
        result, _ = self.run_driver("ac9", *switches, scenario="ac9")
        self.assertEqual(self.leftover_copies(), [])
        self.assertEqual(glob.glob(os.path.join(self.tmp, "atm-state-*")), [], "the engine's state folder is removed")
        self.assertFalse([line for line in self.safety_lines(result.stdout) if line.startswith("FAIL")])
        return result, self.log("codex-cli-ac9.md")

    def test_ac9_control_passes(self):
        result, log = self.run_ac9()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr + log)
        self.assertIn("ac9: pass", result.stdout)
        for row in ("| AC9 | turn length |", "| AC9 | the card listed |", "| AC9 | notification requests added by the turn |",
                    "| AC9 | the card stays until the user types |", "| AC9 | handled by the new input |"):
            self.assertIn(row, log)
        self.assertNotIn("| **fail** |", log)

    def test_ac9_card_handled_before_the_input_fails(self):
        """The reviewer's case: the card leaves as sessionClosed before Enter; before the fix: ac9 pass, exit 0."""
        result, log = self.run_ac9("closed-before-enter")
        self.assertEqual(result.returncode, 1, "a failed scenario")
        self.assertIn("ac9: FAIL: AC9 the card stays until the user types", result.stdout)
        self.assertIn("handled by sessionClosed", log)

    def test_ac9_short_turn_fails(self):
        result, log = self.run_ac9("short-turn")
        self.assertEqual(result.returncode, 1, "a failed scenario")
        self.assertIn("ac9: FAIL: AC9 turn length", result.stdout)

    def test_ac9_card_that_is_not_a_completion_fails(self):
        result, log = self.run_ac9("waiting-card")
        self.assertEqual(result.returncode, 1, "a failed scenario")
        self.assertIn("ac9: FAIL: AC9 the card listed", result.stdout)
        self.assertIn("codex/cli waiting", log)

    # -- AC-S.3: an unknown screen that stays is stopped and fails its scenario with 0 bytes written --------
    def test_unknown_screen_fails_the_scenario_with_zero_bytes(self):
        result, _ = self.run_driver("unknown-screen")
        self.assertEqual(self.leftover_copies(), [])
        self.assertEqual(result.returncode, 1, "a failed scenario, no failed safety check")
        self.assertIn("abort: FAIL: screen gate: not a test screen for 3 s", result.stdout)
        self.assertIn("(0 byte(s) written in this scenario)", self.log("codex-cli-abort.md"))
        self.assertFalse([line for line in self.safety_lines(result.stdout) if line.startswith("FAIL")])


if __name__ == "__main__":
    unittest.main()
