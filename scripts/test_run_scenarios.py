"""Tests for the auth.json copy of scripts/run-scenarios.py (PLAN v2, AC-S.2).

The driver runs for real, in a synthetic setting: HOME and TMPDIR point into a temporary folder that
holds a synthetic ~/.codex/auth.json, a stand-in `codex` comes first on PATH, and a stand-in probe
reports one running event. No real CLI, configuration or credential is touched. The stand-in shows a
blank screen, so the scenario ends at the screen gate; what is tested is what happens to the copy.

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

# Stand-in for the codex CLI. It records its arguments (they carry the run marker) as a session file in
# CODEX_HOME and, if the file lock-auth is in HOME, makes the original auth.json unreadable; the driver
# made its copy before. (The driver passes only a fixed list of variables, so a file is the switch.)
FAKE_CODEX = """#!/bin/sh
if [ -e "$HOME/lock-auth" ]; then chmod 000 "$HOME/.codex/auth.json"; fi
if [ "$1" = "--version" ]; then echo "codex-cli 0.0.0-test"; exit 0; fi
mkdir -p "$CODEX_HOME/sessions" && printf '%s\\n' "$*" > "$CODEX_HOME/sessions/stand-in.jsonl"
exec sleep 30
"""
# Stand-in for atm-probe: one running event (the fields of `atm-probe watch`) after the CLI has been launched.
FAKE_PROBE = """#!/bin/sh
sleep 3
echo '{"event": "changed", "alias": "stand-in", "runtime": "codex", "entry": "cli", "entryRaw": "stand-in", "state": "running", "raw": "stand-in", "alive": true, "subagent": false}'
exec sleep 60
"""


class CodexHomeCopyTests(unittest.TestCase):
    @unittest.skipIf(os.geteuid() == 0, "root can read a file with mode 000")
    def test_copy_is_removed_and_the_batch_fails_when_the_original_becomes_unreadable(self):
        self._test_unreadable_original()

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
                handle.write(body)
            os.chmod(path, 0o755)

    def tearDown(self):
        if os.path.exists(self.auth):
            os.chmod(self.auth, 0o600)
        shutil.rmtree(self.dir, ignore_errors=True)

    def run_driver(self, lock_auth):
        env = {"HOME": self.home, "TMPDIR": self.tmp, "PATH": self.bin + os.pathsep + os.environ.get("PATH", ""),
               "LANG": "en_US.UTF-8"}
        if lock_auth:
            open(os.path.join(self.home, "lock-auth"), "w").close()
        self.assertEqual(shutil.which("codex", path=env["PATH"]), os.path.join(self.bin, "codex"),
                         "the stand-in must be the codex that runs")
        result = subprocess.run([sys.executable, "-I", DRIVER, "codex", "--out-dir", self.out, "--scenarios", "abort",
                                 "--probe", self.probe], cwd=os.path.dirname(SCRIPTS), env=env,
                                capture_output=True, text=True, timeout=180)
        path = os.path.join(self.out, "codex-cli-batch.md")
        if not os.path.exists(path):
            return result, ""
        with open(path) as handle:
            return result, handle.read()

    def leftover_copies(self):
        return glob.glob(os.path.join(self.tmp, "atm-codex-home-*"))

    def _test_unreadable_original(self):
        result, batch_log = self.run_driver(lock_auth=True)
        self.assertEqual(stat.S_IMODE(os.stat(self.auth).st_mode), 0, "the original was made unreadable")
        self.assertEqual(self.leftover_copies(), [], "the temporary CODEX_HOME with the copy is removed")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.returncode, 3, "a failed safety check")
        failure = "FAIL S.2 the end check of the auth.json copy failed (PermissionError)"
        self.assertIn(failure, result.stdout)
        self.assertIn("- " + failure, batch_log)
        self.assertIn("PASS S.2 temporary CODEX_HOME, including the auth.json copy, removed at exit", result.stdout)
        self.assertNotIn("Traceback", result.stderr)

    def test_control_without_the_error_passes_the_copy_checks(self):
        """Same run with a readable original: the copy checks pass, and only the scenario fails (exit 1)."""
        result, batch_log = self.run_driver(lock_auth=False)
        self.assertEqual(self.leftover_copies(), [])
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertNotIn("FAIL ", "\n".join(line for line in result.stdout.splitlines() if " S." in line or "AC4a" in line))
        self.assertIn("PASS S.2 auth.json copy at the end is identical to the original", result.stdout)
        self.assertIn("abort: FAIL: screen gate", result.stdout)


if __name__ == "__main__":
    unittest.main()
