"""Tests for scripts/run-scenarios.py in a synthetic setting (PLAN v2, AC-S.2 and AC-S.3).

The driver runs for real: HOME and TMPDIR point into a temporary folder that holds a synthetic
~/.codex/auth.json, a stand-in `codex` comes first on PATH, and a stand-in probe reports the events of
an aborted turn. The stand-in CLI shows Codex's working screen and answers Esc, so the `abort` scenario
passes end to end. No real CLI, configuration or credential is touched.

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
import os, sys, tty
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
if os.path.exists(os.path.join(home, "unknown-screen")):
    draw(["Welcome! Press any key to continue."])
else:
    draw(["  >_ OpenAI Codex (v0.0.0)", "", "• Working (0s • esc to interrupt)", "", "› "] + footer)
while True:
    data = os.read(0, 1024)
    if not data:
        break
    if b"\\x1b" in data:
        open(os.path.join(sessions, "esc-pressed"), "w").close()
        draw(["  >_ OpenAI Codex (v0.0.0)", "", "■ Conversation interrupted", "", "› "] + footer)
"""
# Stand-in for atm-probe: a running event after the CLI has been launched, and an aborted event once the
# stand-in CLI has received Esc (it leaves a file in the session folder the driver passes as --codex-root).
FAKE_PROBE = """#!{python} -I
import json, os, sys, time
args = sys.argv[1:]
root = args[args.index("--codex-root") + 1] if "--codex-root" in args else ""
def emit(state, raw):
    print(json.dumps({{"event": "change", "alias": "s1", "runtime": "codex", "entry": "cli", "entryRaw": "cli",
                      "state": state, "raw": raw, "alive": True, "subagent": False}}), flush=True)
time.sleep(3)
emit("running", "task_started")
deadline = time.time() + 120
while time.time() < deadline and not os.path.exists(os.path.join(root, "esc-pressed")):
    time.sleep(0.1)
if os.path.exists(os.path.join(root, "esc-pressed")):
    emit("aborted", "turn_aborted")
time.sleep(60)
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
        self.probe = os.path.join(self.bin, "atm-probe")
        for path, body in ((os.path.join(self.bin, "codex"), FAKE_CODEX), (self.probe, FAKE_PROBE)):
            with open(path, "w") as handle:
                handle.write(body.format(python=sys.executable))
            os.chmod(path, 0o755)

    def tearDown(self):
        if os.path.exists(self.auth):
            os.chmod(self.auth, 0o600)
        shutil.rmtree(self.dir, ignore_errors=True)

    def run_driver(self, *switches):
        for switch in switches:
            open(os.path.join(self.home, switch), "w").close()
        env = {"HOME": self.home, "TMPDIR": self.tmp, "PATH": self.bin + os.pathsep + os.environ.get("PATH", ""),
               "LANG": "en_US.UTF-8"}
        self.assertEqual(shutil.which("codex", path=env["PATH"]), os.path.join(self.bin, "codex"),
                         "the stand-in must be the codex that runs")
        result = subprocess.run([sys.executable, "-I", DRIVER, "codex", "--out-dir", self.out, "--scenarios", "abort",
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
        os.makedirs(os.path.join(self.home, ".claude"))
        with open(os.path.join(self.home, ".claude", "settings.json"), "w") as handle:
            handle.write('{\n  "hooks": {"Stop": [{"command": "open -a AgentTaskMonitor"}]}\n}\n')
        result, batch_log = self.run_driver()
        self.assertEqual(result.returncode, 3, "a failed safety check")
        failure = "FAIL AC4b lines naming the project"
        self.assertIn(failure, result.stdout)
        self.assertIn("before 1/missing/missing, after 1/missing/missing", result.stdout)
        self.assertIn("- " + failure, batch_log)
        self.assertIn("abort: pass", result.stdout, "the scenario itself completed")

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
