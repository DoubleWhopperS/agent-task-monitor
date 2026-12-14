"""Tests for scripts/hygiene-check.sh against synthetic repositories (AC-H.3a, also AC-H.2a and AC-H.3b).

Each test builds a small repository in a temporary folder, commits synthetic files and runs the real
script there. Git runs with core.quotePath=true and without the user's global configuration, so paths
with non-ASCII characters come out quoted wherever Git quotes them. gitleaks must be installed, as the
script requires it.

Run from the repository root: python3 -m unittest scripts/test_hygiene_check.py
"""
import hashlib
import os
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "hygiene-check.sh")
CHINESE = "演示（合成）.png"
ENGLISH = "demo-synthetic.png"
IMAGE_V1 = b"\x89PNG\r\n\x1a\nsynthetic image, version 1"
IMAGE_V2 = b"\x89PNG\r\n\x1a\nsynthetic image, version 2"


class HygieneCheckTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(shutil.which("gitleaks"), "gitleaks is required by hygiene-check.sh")
        self.dir = tempfile.mkdtemp(prefix="atm-hygiene-test-")
        self.repo = os.path.join(self.dir, "repo")
        os.makedirs(self.repo)
        self.env = {
            "PATH": os.environ.get("PATH", ""), "HOME": self.dir, "LANG": "en_US.UTF-8",
            "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "test", "GIT_AUTHOR_EMAIL": "test@users.noreply.github.com",
            "GIT_COMMITTER_NAME": "test", "GIT_COMMITTER_EMAIL": "test@users.noreply.github.com",
        }
        self.git("init", "-q", "-b", "main")
        self.git("config", "core.quotePath", "true")
        self.write("README.md", b"synthetic repository\n")
        self.write("scripts/gen-fixtures.swift", b"// nothing to generate\n")
        self.base = self.commit("base")

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    # -- helpers -----------------------------------------------------------------------------------------
    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, env=self.env, check=True,
                              capture_output=True, text=True).stdout.strip()

    def write(self, path, data):
        full = os.path.join(self.repo, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as handle:
            handle.write(data)

    def remove(self, path):
        self.git("rm", "-q", "--", path)

    def manifest(self, *entries):
        """docs/assets/MANIFEST.txt listing (path, content) pairs by sha256."""
        lines = [f"{hashlib.sha256(data).hexdigest()}  {path}\n" for path, data in entries]
        self.write("docs/assets/MANIFEST.txt", "".join(lines).encode())

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)
        return self.git("rev-parse", "HEAD")

    def run_check(self):
        result = subprocess.run(["bash", SCRIPT, self.base], cwd=self.repo, env=self.env,
                                capture_output=True, text=True, timeout=300)
        return result.returncode, result.stdout

    def line(self, output, check):
        found = [line for line in output.splitlines() if f" {check} " in line]
        self.assertTrue(found, f"no {check} line in:\n{output}")
        return found[0]

    def assert_fails(self, check, name, output, code):
        self.assertEqual(code, 1, output)
        self.assertTrue(self.line(output, check).startswith("FAIL"), output)
        self.assertIn(name, output, "the file is reported by its real name")

    # -- AC-H.3a ------------------------------------------------------------------------------------------
    def test_unlisted_image_replaced_by_a_listed_one_fails(self):
        """The reviewer's case: an unlisted image is committed, then replaced by a listed one of the same name."""
        for name in (CHINESE, ENGLISH):
            with self.subTest(name=name):
                self.tearDown()
                self.setUp()
                self.write(name, IMAGE_V1)
                self.commit("add an image that is not listed")
                self.write(name, IMAGE_V2)
                self.manifest((name, IMAGE_V2))
                self.commit("replace it with a listed image")
                code, output = self.run_check()
                self.assert_fails("AC-H.3a", name, output, code)

    def test_unlisted_image_removed_later_fails(self):
        for name in (CHINESE, ENGLISH):
            with self.subTest(name=name):
                self.tearDown()
                self.setUp()
                self.write(name, IMAGE_V1)
                self.commit("add an image that is not listed")
                self.remove(name)
                self.commit("remove it")
                code, output = self.run_check()
                self.assert_fails("AC-H.3a", name, output, code)

    def test_listed_images_pass(self):
        """Control: the same names, listed from the start, pass every check."""
        for name in (CHINESE, ENGLISH):
            with self.subTest(name=name):
                self.tearDown()
                self.setUp()
                self.write(name, IMAGE_V1)
                self.manifest((name, IMAGE_V1))
                self.commit("add a listed image")
                self.write(name, IMAGE_V2)
                self.manifest((name, IMAGE_V2))
                self.commit("replace it with another listed version")
                code, output = self.run_check()
                self.assertEqual(code, 0, output)
                self.assertEqual(self.line(output, "AC-H.3a"),
                                 "PASS  AC-H.3a 1 image(s), all listed in docs/assets/MANIFEST.txt with matching sha256")

    # -- AC-H.2a and AC-H.3b read the same quoted history paths ------------------------------------------------
    def test_session_data_and_video_removed_later_are_found(self):
        for stem in ("会话（合成）", "session-synthetic"):
            with self.subTest(stem=stem):
                self.tearDown()
                self.setUp()
                self.write(f"{stem}.jsonl", b"{}\n")
                self.write(f"{stem}.mp4", b"synthetic video")
                self.commit("add session data and a video")
                self.remove(f"{stem}.jsonl")
                self.remove(f"{stem}.mp4")
                self.commit("remove them")
                code, output = self.run_check()
                self.assert_fails("AC-H.2a", f"{stem}.jsonl", output, code)
                self.assert_fails("AC-H.3b", f"{stem}.mp4", output, code)


if __name__ == "__main__":
    unittest.main()
