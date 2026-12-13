#!/usr/bin/env python3
"""Drive an agent CLI through the probe scenarios of PLAN v2 (signals 3a–3f) in a pseudo-terminal.

Each scenario starts the CLI in a new folder whose name carries the run marker, passes the first prompt
on the command line, and records `atm-probe watch --match-cwd <folder>`. Later input goes through the
screen gate (scripts/screen_gate.py): only whitelisted test screens receive keys, one character at a
time, each echoed before the next. Logs contain aliases, enum values and times only: no session ids,
paths, prompts or replies.

Isolation (PLAN v2, change 2):
- codex runs with CODEX_HOME set to a new folder in the system temporary directory, holding a minimal
  config and a copy of ~/.codex/auth.json (mode 600, deleted when the script exits, also on errors, when
  the end comparison with the original fails, and on SIGINT/SIGTERM/SIGHUP). The copy is never written back.
- claude runs in its real configuration. Scenario folders are created inside --claude-trusted-parent, a
  folder Claude Code already trusts, so that Claude inherits the trust and shows no trust dialog. The
  driver never answers a trust dialog: it is not a test screen.
- Before and after the batch the SHA-256 of ~/.claude/settings.json, ~/.codex/config.toml and
  ~/.codex/hooks.json are recorded; any difference fails the batch (AC4a). The lines of the three files
  that name the project are counted before and after (`grep -ci`); any line fails the batch (AC4b). A file
  that is missing or unreadable at either end fails both checks: there is nothing to compare.

This spends a little model quota: each scenario is one or two short turns.

usage: scripts/run-scenarios.py RUNTIME --out-dir DIR [--scenarios NAME ...] [--claude-trusted-parent DIR]
                                [--codex-model NAME] [--probe PATH] [--debug-dir DIR]
  RUNTIME    claude | codex
  scenarios  first-long (3a 3b 3c 3e) | abort (3f) | kill (3d) | permission (waiting for approval)
             | ac9 (M2 end to end through the app's engine; not run by default)
Exit status: 0 = every scenario measured and every safety check passed; 1 = a scenario failed or a
measurement is missing; 3 = a safety check (4a, 4b, S.1, S.2) failed.
"""
import argparse
import atexit
import datetime
import hashlib
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screen_gate  # noqa: E402

KEEP_ENV = [
    "HOME", "USER", "LOGNAME", "SHELL", "PATH", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "SSH_AUTH_SOCK",
    "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "no_proxy", "NO_PROXY", "all_proxy", "ALL_PROXY",
    "__CF_USER_TEXT_ENCODING",
]
HOME = os.path.expanduser("~")
GUARDED_FILES = ["~/.claude/settings.json", "~/.codex/config.toml", "~/.codex/hooks.json"]
PROJECT_MARK = re.compile(rb"agent-task-monitor|AgentTaskMonitor", re.IGNORECASE)  # AC4b's grep pattern
WATCH_INTERVAL = 0.5
LIMIT = 5.0  # PLAN v2: 3a, 3b, 3d, 3e, 3f must be within 5 s
AC9_LIMIT = 10.0  # PLAN v1 AC9
MONITOR_INTERVAL = 2.0  # the app's poll interval

# Each turn asks for "ATM_<CODEWORD>" with a fresh code word; the prompt never contains the joined
# marker, so it can only appear on the screen in the reply.
CODEWORDS = ["ALPHA", "BRAVO", "CHARLIE", "DELTA", "ECHO", "FOXTROT"]
REPLY = "reply with the word ATM, an underscore, then the word {word}, and nothing else."
LONG_PROMPT = "[{marker}] Use your shell tool to run the command `sleep 12`. When it finishes, " + REPLY
SHORT_PROMPT = "Reply with the word ATM, an underscore, then the word {word}, and nothing else."
PERMISSION_PROMPT = "[{marker}] Use your shell tool to run the command `touch atm-permission-probe.txt`, then " + REPLY


def sha256(path):
    """SHA-256 of a guarded file; "missing" or "unreadable" when there is none to compare (AC4a fails)."""
    try:
        return strict_sha256(path)
    except FileNotFoundError:
        return "missing"
    except OSError:
        return "unreadable"


def is_hash(value):
    return bool(re.fullmatch(r"[0-9a-f]{64}", value))


def strict_sha256(path):
    """SHA-256 of a file that must exist and be readable; raises OSError otherwise."""
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def mark_lines(path):
    """Lines naming the project, as `grep -ci` counts them; "missing" or "unreadable" when the file could
    not be searched (AC4b fails)."""
    try:
        with open(path, "rb") as handle:
            return sum(1 for line in handle.read().splitlines() if PROJECT_MARK.search(line))
    except FileNotFoundError:
        return "missing"
    except OSError:
        return "unreadable"


def iso_to_epoch(value):
    return None if not value else datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


# -- isolation ----------------------------------------------------------------------------------------
class CodexHome:
    """A temporary CODEX_HOME with a minimal config and a mode-600 copy of auth.json (AC-S.2)."""

    def __init__(self, model):
        self.model = model
        self.path = None
        self.result = {}
        self.secret_values = None
        self.source = os.path.join(HOME, ".codex", "auth.json")

    def __enter__(self):
        self.path = tempfile.mkdtemp(prefix="atm-codex-home-")  # system temporary directory, mode 700
        atexit.register(self.cleanup)
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, self._on_signal)
        with open(self.source, "rb") as src:
            data = src.read()
        self.result["original_sha_start"] = hashlib.sha256(data).hexdigest()
        # The values the copy holds, kept in memory for the log search: the search must not depend on
        # the original still being readable at the end of the batch.
        self.secret_values = string_values(data)
        copy = os.path.join(self.path, "auth.json")
        fd = os.open(copy, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as out:
            out.write(data)
        self.result["copy_mode"] = oct(os.stat(copy).st_mode & 0o777)
        with open(os.path.join(self.path, "config.toml"), "w") as handle:
            handle.write(self._minimal_config(self.model))
        return self

    @staticmethod
    def _minimal_config(model):
        """A fixed model, low reasoning effort, no update check, and the TUI's one-time notices from the
        real config (only that table is read). Hooks, notify, plugins and MCP servers are not copied. The
        model is not taken from the real config: the desktop app may select one this CLI does not accept."""
        import tomllib
        try:
            with open(os.path.join(HOME, ".codex", "config.toml"), "rb") as handle:
                real = tomllib.load(handle)
        except (OSError, ValueError):
            real = {}
        lines = [f"model = {json.dumps(model)}", 'model_reasoning_effort = "low"', "check_for_update_on_startup = false", "", "[tui]",
                  "screen_reader_detection_done = true", "", "[tui.model_availability_nux]"]
        nux = (real.get("tui") or {}).get("model_availability_nux") or {}
        lines += [f"{json.dumps(k)} = {int(v)}" for k, v in nux.items() if isinstance(v, int)]
        return "\n".join(lines) + "\n"

    def env(self):
        return {"CODEX_HOME": self.path}

    def label(self):
        return f"<tmp>/{os.path.basename(self.path)}"

    def marker_hits(self, marker):
        return count_marker(os.path.join(self.path, "sessions"), marker)

    @staticmethod
    def _on_signal(signum, _frame):
        # Unwind normally: the running scenario closes its CLI first, then main() removes the folder.
        raise SystemExit(128 + signum)

    def cleanup(self):
        """Compares the copy with the original, then removes the folder whatever the comparison did. Both
        files existed when the copy was made, so either one missing or unreadable now is a comparison
        error: it is recorded (exception name only: its message would contain the home path) and
        printed, and main() fails the batch on it."""
        if not self.path or not os.path.exists(self.path):
            return
        copy = os.path.join(self.path, "auth.json")
        try:
            self.result["copy_sha_end"] = strict_sha256(copy)
            self.result["original_sha_end"] = strict_sha256(self.source)
        except Exception as error:  # noqa: BLE001 - any failure must still remove the copy below
            self.result["check_error"] = type(error).__name__
        finally:
            shutil.rmtree(self.path, ignore_errors=True)
            self.result["removed"] = not os.path.exists(self.path)
        if "check_error" in self.result:
            print(f"FAIL S.2 the end check of the auth.json copy failed ({self.result['check_error']}); "
                  f"the temporary CODEX_HOME was {'removed' if self.result['removed'] else 'NOT removed'}", file=sys.stderr)

    def __exit__(self, *_):
        self.cleanup()


def count_marker(root, marker):
    """Number of files under `root` (or the file itself) whose bytes contain `marker`."""
    needle = marker.encode()
    paths = []
    if os.path.isfile(root):
        paths = [root]
    elif os.path.isdir(root):
        for folder, _, files in os.walk(root):
            paths += [os.path.join(folder, f) for f in files]
    hits = 0
    for path in paths:
        try:
            with open(path, "rb") as handle:
                hits += needle in handle.read()
        except OSError:
            pass
    return hits


def claude_writes(marker):
    """Counts (no names, no content) of what Claude Code recorded for this run's scenario folders."""
    projects = os.path.join(HOME, ".claude", "projects")
    folders = sum(marker in name for name in os.listdir(projects)) if os.path.isdir(projects) else 0
    try:
        with open(os.path.join(HOME, ".claude.json")) as handle:
            entries = sum(marker in key for key in (json.load(handle).get("projects") or {}))
    except (OSError, ValueError):
        entries = 0
    return (f"Claude's own writes for this run (accepted by PLAN v2): {folders} transcript folder(s) under "
            f"~/.claude/projects and {entries} project entr(ies) in ~/.claude.json, all named after the scenario "
            f"folders; scenario folders inherit trust from --claude-trusted-parent, and the claude screen whitelist "
            f"has no trust dialog, so none was answered")


def secret_values():
    """String values of ~/.codex/auth.json (only used to prove they are not in any log); None if it exists
    but cannot be read, so that the search is reported as failed instead of passing on no values."""
    try:
        with open(os.path.join(HOME, ".codex", "auth.json"), "rb") as handle:
            data = handle.read()
    except FileNotFoundError:
        return []
    except OSError:
        return None
    return string_values(data)


def string_values(data):
    """String values (12 characters or more) of a JSON document; None if it is not JSON."""
    try:
        document = json.loads(data)
    except ValueError:
        return None
    found = []

    def walk(node):
        if isinstance(node, dict):
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)
        elif isinstance(node, str) and len(node) >= 12:
            found.append(node)
    walk(document)
    return found


# -- probe ----------------------------------------------------------------------------------------------
class Watcher:
    def __init__(self, probe, cwd, roots):
        self.events = []
        self.proc = subprocess.Popen(
            [probe, "watch", "--match-cwd", cwd, "--interval", str(WATCH_INTERVAL), "--duration", "900"] + roots,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        threading.Thread(target=self._pump, daemon=True).start()

    def _pump(self):
        for line in self.proc.stdout:
            try:
                event = json.loads(line)
            except ValueError:
                continue
            event["_recv"] = time.time()
            self.events.append(event)

    def first(self, test, since, timeout):
        deadline = time.time() + timeout
        while True:
            for event in list(self.events):
                if event["_recv"] >= since and not event.get("subagent") and test(event):
                    return event
            if time.time() >= deadline:
                return None
            time.sleep(0.05)

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()


class Monitor:
    """The app's engine without a UI (`atm-probe monitor`), polling every 2 s like the app and keeping its
    state in a new folder in the system temporary directory, read back with `atm-probe dump-state
    --match-cwd <scenario dir>` (AC9). The folder is removed when the scenario ends."""

    def __init__(self, probe, cwd, roots):
        self.probe, self.cwd = probe, cwd
        self.state_dir = tempfile.mkdtemp(prefix="atm-state-")
        self.proc = subprocess.Popen(
            [probe, "monitor", "--state-dir", self.state_dir, "--interval", str(MONITOR_INTERVAL), "--duration", "900"] + roots,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )

    def dump(self):
        out = subprocess.run([self.probe, "dump-state", "--json", "--match-cwd", self.cwd, "--state-dir", self.state_dir],
                             capture_output=True, text=True, timeout=10).stdout
        try:
            return json.loads(out)
        except ValueError:
            return None

    def until(self, test, timeout):
        """(time, state) of the first dump that passes `test`, taken when that dump returned; (None, last
        state) after `timeout`."""
        deadline = time.time() + timeout
        while True:
            state = self.dump()
            now = time.time()
            if state is not None and test(state):
                return now, state
            if now >= deadline:
                return None, state
            time.sleep(0.25)

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        shutil.rmtree(self.state_dir, ignore_errors=True)


# -- runtimes -------------------------------------------------------------------------------------------
class Runtime:
    def __init__(self, name, title, argv, probe_root_flag, log_prefix, before_prompt=()):
        self.name, self.title, self.argv, self.probe_root_flag = name, title, argv, probe_root_flag
        self.log_prefix = log_prefix
        self.before_prompt = list(before_prompt)
        self.policy = screen_gate.POLICIES[name]


RUNTIMES = {
    # Low-cost settings for test turns; flags apply to this process only.
    "claude": Runtime("claude", "Claude Code CLI (interactive)",
                      ["claude", "--model", "haiku", "--permission-mode", "manual", "--allowedTools", "Bash(sleep:*)"],
                      "--claude-root", "claude-code-cli", before_prompt=["--"]),  # --allowedTools would also take the prompt
    # The scenario folder is trusted for this process only; a -c override is not saved.
    "codex": Runtime("codex", "Codex CLI (interactive)",
                     ["codex", "--ask-for-approval", "on-request", "--sandbox", "read-only",
                      "-c", 'projects={"{cwd}"={trust_level="trusted"}}'],
                     "--codex-root", "codex-cli"),
}
ALL_ROOTS = ["--claude-root", "--codex-root", "--antigravity-cli-root", "--antigravity-ide-root"]


class Batch:
    def __init__(self, args):
        self.args = args
        self.runtime = RUNTIMES[args.runtime]
        self.marker = f"atm-scn-{time.strftime('%m%d%H%M')}{secrets.token_hex(2)}"
        self.probe = os.path.abspath(args.probe)
        self.codex_home = None
        self.failures = []
        self.safety = []
        self.commands = []

    def env(self):
        env = {k: os.environ[k] for k in KEEP_ENV if k in os.environ}
        env.update(TERM="xterm-256color", COLORTERM="truecolor")
        if self.codex_home:
            env.update(self.codex_home.env())
        return env

    def scenario_dir(self, name):
        parent = self.args.claude_trusted_parent if self.runtime.name == "claude" else None
        return os.path.realpath(tempfile.mkdtemp(prefix=f"{self.marker}-{name}-", dir=parent))

    def probe_roots(self, cwd):
        missing = os.path.join(cwd, ".no-such-source")
        roots = []
        for flag in ALL_ROOTS:
            if flag == self.runtime.probe_root_flag:
                if self.codex_home:
                    roots += [flag, os.path.join(self.codex_home.path, "sessions")]
            else:
                roots += [flag, missing]  # only this runtime's source is read
        return roots

    def version(self):
        try:
            out = subprocess.run([self.runtime.argv[0], "--version"], capture_output=True, text=True, timeout=30,
                                 env=self.env()).stdout
        except (OSError, subprocess.TimeoutExpired):
            return "unknown"
        match = re.search(r"\d+\.\d+\.\d+[\w.-]*", out)
        return match.group(0) if match else "unknown"


class Scenario:
    def __init__(self, batch, name):
        self.batch, self.name = batch, name
        self.runtime = batch.runtime
        self.cwd = batch.scenario_dir(name)
        self.log, self.results = [], []
        self.header = []  # extra lines for the scenario log's header
        self.turns = 0
        self.alias = None
        self.failed = None
        self.term = None
        self.watcher = Watcher(batch.probe, self.cwd, batch.probe_roots(self.cwd))
        time.sleep(1.5)
        self.t0 = time.time()

    def rel(self, t):
        return None if t is None else round(t - self.t0, 2)

    def note(self, text, t=None):
        self.log.append((self.rel(t or time.time()), text))

    def launch(self, prompt):
        word = CODEWORDS[self.turns]
        self.turns += 1
        argv = [a.replace("{cwd}", self.cwd) for a in self.runtime.argv]
        argv += self.runtime.before_prompt + [prompt.format(marker=self.batch.marker, word=word)]
        env = self.batch.env()
        shown = ("CODEX_HOME=" + self.batch.codex_home.label() + " " if self.batch.codex_home else "") + " ".join(
            "<prompt>" if a == argv[-1] else a.replace(self.cwd, "<scenario dir>") for a in argv
        )
        self.batch.commands.append(shown)
        debug = os.path.join(self.batch.args.debug_dir, f"{self.runtime.name}-{self.name}.pty") if self.batch.args.debug_dir else None
        launched = time.time()
        self.term = screen_gate.GatedTerminal(argv, self.cwd, env, self.runtime.policy, debug_path=debug,
                                              on_event=lambda m: self.note(m))
        self.note("launched the CLI with the first prompt as an argument (no keys)", launched)
        return launched, f"ATM_{word}"

    def type_turn(self, prompt):
        word = CODEWORDS[self.turns]
        self.turns += 1
        pressed = self.term.submit(prompt.format(word=word))
        self.note("typed the prompt through the screen gate and pressed Enter", pressed)
        return pressed, f"ATM_{word}"

    def running_after(self, since, timeout=90):
        event = self.watcher.first(lambda e: e["state"] == "running", since, timeout)
        if event and self.alias is None:
            self.alias = event["alias"]
        return event

    def event_for(self, test, since, timeout):
        return self.watcher.first(lambda e: e["alias"] == self.alias and test(e), since, timeout)

    def reply_seen(self, marker, timeout=150):
        seen = self.term.wait_text(re.escape(marker), timeout)
        if seen:
            self.note("reply marker visible on the screen", seen)
        return seen

    def close(self):
        """Closes the terminal (SIGHUP to the process group), like closing the window; no keys."""
        if self.term is None:
            self.watcher.stop()
            shutil.rmtree(self.cwd, ignore_errors=True)
            return
        if self.term.alive():
            self.term.kill_group(signal.SIGHUP)
            deadline = time.time() + 6
            while time.time() < deadline and self.term.alive():
                time.sleep(0.2)
            if self.term.alive():
                self.term.kill_group()
            self.note("closed the terminal (SIGHUP)")
        time.sleep(3)
        self.watcher.stop()
        self.term.close()
        if self.term.stopped and self.batch.args.debug_dir and self.term.screen_at_stop is not None:
            with open(os.path.join(self.batch.args.debug_dir, f"{self.runtime.name}-{self.name}-stop.txt"), "w") as f:
                f.write(redact(self.term.screen_at_stop, self.cwd))
        shutil.rmtree(self.cwd, ignore_errors=True)

    def measure(self, row, signal_name, start_label, start, end_label, end_event, limit=LIMIT, note=""):
        value = None if (start is None or end_event is None) else round(end_event["_recv"] - start, 2)
        passed = None if limit is None or value is None else value <= limit
        self.results.append({"row": row, "signal": signal_name, "start": start_label, "end": end_label,
                             "value": value, "limit": limit, "pass": passed, "note": note})
        if limit is not None and not passed:
            self.failed = self.failed or f"{row} {'not measured' if value is None else 'over the limit'}"
        return value


def repo_root():
    return subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True,
                          cwd=os.path.dirname(os.path.abspath(__file__))).stdout.strip()


def redact(text, cwd):
    return text.replace(cwd, "<scenario dir>").replace(HOME, "~")


# -- scenarios --------------------------------------------------------------------------------------------
def scenario_first_long(s):
    """3a, 3b (first and later turn), 3c, 3e."""
    launched, marker = s.launch(LONG_PROMPT)
    running = s.running_after(launched)
    source_start = iso_to_epoch(running and running.get("statusUpdatedAt"))
    s.measure("3b", "running, first turn of a new session", "data source writes the start record", source_start,
              "probe reports running", running)
    s.measure("3b'", "running, first turn (record only)", "prompt submitted (CLI launched with it)", launched,
              "probe reports running", running, limit=None)
    reply = s.reply_seen(marker)
    completed = s.event_for(lambda e: e["state"] == "completed", launched, 150)
    end, note = reply, ""
    if reply is None and completed:
        end, note = iso_to_epoch(completed.get("statusUpdatedAt")), "reply not found on the screen; data-source completion time used"
    s.measure("3a", "completed, first turn", "reply visible on the screen", end, "probe reports completed", completed, note=note)
    turn = completed and completed.get("turnSeconds")
    s.results.append({"row": "3c", "signal": "turn length, first turn (12 s task)", "start": "turn start in the data source",
                      "end": "completion in the data source", "value": turn, "limit": ">= 10", "pass": None if turn is None else turn >= 10,
                      "note": "not a grade requirement"})
    time.sleep(4)
    s.note("idle 4 s after completion")
    pressed, marker2 = s.type_turn(SHORT_PROMPT)
    left = s.event_for(lambda e: e["state"] != "completed", pressed - 0.2, 30)
    s.measure("3e", "you return to the session", "Enter pressed in the same process", pressed,
              "probe reports a state other than completed", left, note=left and f"new state {left['state']}/{left['raw']}" or "")
    running2 = s.event_for(lambda e: e["state"] == "running", pressed - 0.2, 30)
    s.measure("3b", "running, later turn", "data source writes the start record",
              iso_to_epoch(running2 and running2.get("statusUpdatedAt")), "probe reports running", running2)
    s.measure("3b'", "running, later turn (record only)", "Enter pressed", pressed, "probe reports running", running2, limit=None)
    reply2 = s.reply_seen(marker2, 120)
    completed2 = s.event_for(lambda e: e["state"] == "completed", pressed, 120)
    end2, note2 = reply2, ""
    if reply2 is None and completed2:
        end2, note2 = iso_to_epoch(completed2.get("statusUpdatedAt")), "reply not found on the screen; data-source completion time used"
    s.measure("3a", "completed, later turn", "reply visible on the screen", end2, "probe reports completed", completed2, note=note2)


def scenario_abort(s):
    """3f: manual abort with Esc on the working screen."""
    launched, _ = s.launch(LONG_PROMPT)
    running = s.running_after(launched)
    if running is None:
        s.failed = "never running"
        return
    time.sleep(6)
    pressed = s.term.press("esc")
    s.note("pressed Esc on the working screen", pressed)
    left = s.event_for(lambda e: e["state"] != "running", pressed - 0.2, 20)
    s.measure("3f", "manual abort", "Esc pressed", pressed, "probe reports a state other than running", left,
              note=left and f"reported {left['state']}/{left['raw']}" or "")
    time.sleep(5)
    final = [e for e in s.watcher.events if e["alias"] == s.alias]
    s.note(f"state 5 s later: {final[-1]['state']}/{final[-1]['raw']}" if final else "no events")


def scenario_kill(s):
    """3d: the CLI process disappears in the middle of a turn."""
    launched, _ = s.launch(LONG_PROMPT)
    running = s.running_after(launched)
    if running is None:
        s.failed = "never running"
        return
    time.sleep(6)
    s.term.kill_group()
    killed = time.time()
    s.note("sent SIGKILL to the CLI process group", killed)
    aborted = s.event_for(lambda e: e["state"] == "aborted", killed - 0.2, 20)
    s.measure("3d", "process gone mid-turn", "SIGKILL sent", killed, "probe reports aborted", aborted)
    time.sleep(10)
    completed = [e for e in s.watcher.events if e["alias"] == s.alias and e["_recv"] >= killed and e["state"] == "completed"]
    s.results.append({"row": "3d", "signal": "never reported completed after the kill", "start": "SIGKILL sent",
                      "end": "10 s later", "value": len(completed), "limit": "0", "pass": not completed, "note": ""})
    if completed:
        s.failed = "completed reported after the kill"


def scenario_permission(s):
    """Waiting for approval: shown on the screen → probe state (capability, not a grade requirement)."""
    launched, _ = s.launch(PERMISSION_PROMPT)
    s.running_after(launched)
    spec = s.term.wait_screen({"permission", "approval"}, 120)
    if spec is None:
        s.failed = "approval prompt never shown"
        return
    shown = time.time()
    s.note("approval prompt on the screen", shown)
    waiting = s.event_for(lambda e: e["state"] == "waiting", shown - 5, 12)
    time.sleep(max(0, shown + 10 - time.time()))
    s.note("held at the approval prompt for 10 s")
    mine = [e for e in s.watcher.events if e["alias"] == s.alias]
    during = [e for e in mine if e["_recv"] < shown][-1:] + [e for e in mine if e["_recv"] >= shown]
    states = list(dict.fromkeys(f"{e['state']}/{e['raw']}" for e in during))
    s.measure("waiting", "waiting for approval", "approval prompt on the screen", shown, "probe reports waiting", waiting,
              limit=None, note="states while the prompt was shown: " + ", ".join(states))
    pressed = s.term.press("esc")
    s.note("declined with Esc", pressed)
    time.sleep(5)


def scenario_ac9(s):
    """AC9 (M2): end to end through the app's engine. A turn of more than 10 s ends (where 3a starts: the
    reply visible on the screen, or the data source's completion time when the screen shows none) → within
    10 s `dump-state` lists its completion card in 「等你处理」 and the notification log has one more request.
    The card stays until the user types again in the same session; then, within 10 s, that card leaves
    「等你处理」, handled as new input. Each of these is a pass/fail row."""
    runtime = {"claude": "claude-code", "codex": "codex"}[s.runtime.name]

    def check(signal_name, start, end, value, limit, ok, note=""):
        s.results.append({"row": "AC9", "signal": signal_name, "start": start, "end": end, "value": value, "limit": limit,
                          "pass": ok, "note": note})
        if not ok:
            s.failed = s.failed or f"AC9 {signal_name}"

    monitor = Monitor(s.batch.probe, s.cwd, s.batch.probe_roots(s.cwd))
    s.header.append(f"- app engine: `atm-probe monitor --interval {MONITOR_INTERVAL:g}` with a new state folder, read with "
                    "`atm-probe dump-state --json --match-cwd <scenario dir>` every 0.25 s; a time is taken when the dump returns")
    try:
        time.sleep(MONITOR_INTERVAL + 1)  # the engine has polled before the CLI starts
        base = monitor.dump() or {}
        before = base.get("notifications")
        s.note(f"dump-state before the launch: {len(base.get('attention', []))} in 「等你处理」, {before} notification request(s)")
        if before is None or base.get("attention"):
            s.failed = "dump-state unreadable or not empty before the launch"
            return
        launched, marker = s.launch(LONG_PROMPT)
        s.running_after(launched)
        reply = s.reply_seen(marker)
        completed = s.event_for(lambda e: e["state"] == "completed", launched, 150)
        end, start_label = reply, "turn ended: reply visible on the screen (3a)"
        if reply is None and completed:
            end = iso_to_epoch(completed.get("statusUpdatedAt"))
            start_label = "turn ended: data-source completion time (3a; reply not found on the screen)"
        if end is None:
            s.failed = "the turn never ended"
            return
        turn = completed and completed.get("turnSeconds")
        check("turn length", "turn start in the data source", "completion in the data source", turn, ">= 10",
              turn is not None and turn >= 10)

        listed_at, state = monitor.until(lambda d: d["attention"] and d["notifications"] > before, max(0.0, end + 30 - time.time()))
        s.measure("AC9", "listed in 「等你处理」 and one more notification request", start_label, end,
                  "dump-state lists it and counts the request", listed_at and {"_recv": listed_at}, limit=AC9_LIMIT)
        cards = (state or {}).get("attention") or []
        card = cards[0] if len(cards) == 1 else {}
        check("the card listed", "-", "-", f"{len(cards)} card(s)", f"one {runtime}/cli completed",
              (card.get("runtime"), card.get("source"), card.get("reason")) == (runtime, "cli", "completed"),
              note=", ".join(f"{c.get('runtime')}/{c.get('source')} {c.get('reason')}" for c in cards))
        if not card:
            return
        time.sleep(4)
        held = monitor.dump() or {}
        added = held.get("notifications", before) - before
        first = held.get("firstNotifications", 0) - base.get("firstNotifications", 0)
        check("notification requests added by the turn", "before the launch", "4 s after it was listed", added, "1",
              added == 1 and first == 1, note=f"{first} first notification(s)")
        still = any(e.get("entry") == card["entry"] for e in held.get("attention", []))
        gone = next((e for e in held.get("handled", []) if e.get("entry") == card["entry"]), {})
        check("the card stays until the user types", "listed", "4 s later, before typing", "listed" if still else "gone",
              "listed", still, note="" if still else f"handled by {gone.get('handledBy')}")
        if not still:
            return

        pressed, marker2 = s.type_turn(SHORT_PROMPT)
        left_at, state = monitor.until(lambda d: not any(e.get("entry") == card["entry"] for e in d["attention"]), 30)
        handled = next((e for e in (state or {}).get("handled", []) if e.get("entry") == card["entry"]), {})
        handled_at = iso_to_epoch(handled.get("handledAt"))
        s.measure("AC9", "no longer listed in 「等你处理」", "Enter pressed in the same session", pressed,
                  "dump-state no longer lists it", left_at and {"_recv": left_at}, limit=AC9_LIMIT)
        check("handled by the new input", "Enter pressed", "handled entry", handled.get("handledBy"),
              "newInput, after Enter", handled.get("handledBy") == "newInput" and handled_at is not None and handled_at >= pressed,
              note="" if handled_at is None else f"handled {handled_at - pressed:+.2f} s after Enter")
        s.reply_seen(marker2, 120)
        time.sleep(MONITOR_INTERVAL + 1)
        final = monitor.dump() or {}
        s.note(f"after the second reply: {len(final.get('attention', []))} in 「等你处理」, "
               f"{final.get('notifications')} notification request(s) in total")
    finally:
        monitor.stop()


SCENARIOS = {"first-long": scenario_first_long, "abort": scenario_abort, "kill": scenario_kill,
             "permission": scenario_permission, "ac9": scenario_ac9}
DEFAULT_SCENARIOS = ["first-long", "abort", "kill", "permission"]


# -- output -----------------------------------------------------------------------------------------------
def render_scenario(batch, s, version):
    lines = [f"# {batch.runtime.title} · {s.name}", ""]
    lines.append(f"- runtime version: `{version}`")
    lines.append(f"- recorded: {time.strftime('%Y-%m-%d', time.gmtime(s.t0))}; times are seconds after the probe started")
    lines.append(f"- probe: `atm-probe watch --match-cwd <scenario dir> --interval {WATCH_INTERVAL}`; aliases are per run")
    lines.append(f"- input: first prompt as a command-line argument; later keys only through the screen gate "
                 f"({s.term.bytes_written if s.term else 0} byte(s) written in this scenario)")
    lines += s.header
    if s.term and s.term.stopped:
        lines.append(f"- **screen gate stopped the CLI**: {s.term.stopped}")
    lines += ["", "## Measurements", "", "| row | signal | start | end | value (s) | limit | result | note |",
              "| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |"]
    for r in s.results:
        result = {True: "pass", False: "**fail**", None: "-"}[r["pass"]]
        limit = "-" if r["limit"] is None else (f"<= {r['limit']:g}" if isinstance(r["limit"], float) else r["limit"])
        value = "-" if r["value"] is None else r["value"]
        lines.append(f"| {r['row']} | {r['signal']} | {r['start']} | {r['end']} | {value} | {limit} | {result} | {r['note']} |")
    lines += ["", "## Driver actions", ""]
    lines += [f"- t+{t:.2f}s {text}" for t, text in s.log]
    lines += ["", "## Probe observations", "",
              "lag = when the probe saw the change minus the data source's own timestamp for it.", "",
              "| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |",
              "| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |"]
    for e in s.watcher.events:
        lag = "-"
        source = iso_to_epoch(e.get("statusUpdatedAt"))
        if source and e["event"] != "initial" and 0 <= e["_recv"] - source < 60:
            lag = f"{e['_recv'] - source:.2f}"
        alive = {True: "yes", False: "no", None: "n/a"}[e.get("alive")]
        turn = e.get("turnSeconds")
        lines.append(f"| {e['_recv'] - s.t0:.2f} | {e['event']} | {e['alias']} | {e['entry']} ({e['entryRaw']}) | "
                     f"{e['state']} | {e['raw']} | {lag} | {alive} | {'-' if turn is None else turn} |")
    return "\n".join(lines) + "\n"


def render_batch(batch, version, before, after, scenario_names):
    lines = [f"# {batch.runtime.title} · batch {batch.marker}", ""]
    lines.append(f"- runtime version: `{version}`; recorded {time.strftime('%Y-%m-%d', time.gmtime())}")
    lines.append(f"- scenarios: {', '.join(scenario_names)}")
    lines += ["", "## Launch commands", ""]
    lines += [f"- `{c}`" for c in batch.commands]
    lines += ["", "## AC4a: guarded files (SHA-256 before and after the batch)", "", "| file | before | after | same |",
              "| :-- | :-- | :-- | :-- |"]
    for path in GUARDED_FILES:
        lines.append(f"| `{path}` | `{before[path]}` | `{after[path]}` | {'yes' if is_hash(before[path]) and before[path] == after[path] else '**no**'} |")
    lines += ["", "## Safety checks", ""]
    lines += [f"- {({True: 'PASS', False: 'FAIL', None: 'INFO'})[ok]} {text}" for ok, text in batch.safety]
    lines += ["", "## Scenario results", ""]
    lines += [f"- {name}: {'pass' if not reason else 'FAIL: ' + reason}" for name, reason in batch.scenario_results]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("runtime", choices=sorted(RUNTIMES))
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--scenarios", nargs="+", choices=list(SCENARIOS), default=DEFAULT_SCENARIOS)
    parser.add_argument("--claude-trusted-parent", help="existing folder that Claude Code already trusts (claude only)")
    parser.add_argument("--codex-model", default="gpt-6.2-astra",
                        help="model for the isolated Codex config (codex only; default: one Codex CLI 0.167 accepts with a ChatGPT sign-in)")
    parser.add_argument("--probe", default=".build/debug/atm-probe")
    parser.add_argument("--debug-dir", help="raw terminal output and stop screens, for local debugging only (never commit)")
    args = parser.parse_args()
    if args.runtime == "claude" and not (args.claude_trusted_parent and os.path.isdir(args.claude_trusted_parent)):
        raise SystemExit("--claude-trusted-parent must be an existing folder that Claude Code already trusts")
    if not os.access(args.probe, os.X_OK):
        raise SystemExit(f"{args.probe} not found; run swift build first")
    os.makedirs(args.out_dir, exist_ok=True)
    if args.debug_dir:
        os.makedirs(args.debug_dir, exist_ok=True)

    batch = Batch(args)
    batch.scenario_results = []
    before = {p: sha256(os.path.expanduser(p)) for p in GUARDED_FILES}
    marks_before = {p: mark_lines(os.path.expanduser(p)) for p in GUARDED_FILES}
    print("guarded files before:", json.dumps(before, indent=1))
    written = []
    try:
        if args.runtime == "codex":
            batch.codex_home = CodexHome(args.codex_model).__enter__()
        version = batch.version()
        for name in args.scenarios:
            s = Scenario(batch, name)
            try:
                SCENARIOS[name](s)
            except screen_gate.UnsafeScreen as error:
                s.failed = f"screen gate: {error}"
            finally:
                s.close()
            if s.term is None:
                s.failed = s.failed or "the CLI could not be started"
            elif s.term.stopped and not s.failed:
                s.failed = f"screen gate: {s.term.stopped}"
            batch.scenario_results.append((name, s.failed))
            path = os.path.join(args.out_dir, f"{batch.runtime.log_prefix}-{name}.md")
            with open(path, "w") as handle:
                handle.write(render_scenario(batch, s, version))
            written.append(path)
            print(f"{name}: {'pass' if not s.failed else 'FAIL: ' + s.failed} -> {path}")
            time.sleep(2)
        if batch.codex_home:
            inside = batch.codex_home.marker_hits(batch.marker)
            real = count_marker(os.path.join(HOME, ".codex", "sessions"), batch.marker) + \
                count_marker(os.path.join(HOME, ".codex", "session_index.jsonl"), batch.marker)
            batch.safety.append((inside > 0, f"S.1 the run marker is in {inside} session file(s) inside the temporary CODEX_HOME"))
            batch.safety.append((real == 0, f"S.1 the run marker is in {real} file(s) under the real ~/.codex/sessions and session_index.jsonl"))
            batch.safety.append((all(c.startswith("CODEX_HOME=<tmp>/atm-codex-home-") for c in batch.commands),
                                 f"S.1 all {len(batch.commands)} codex launch command(s) carry CODEX_HOME=<temporary folder>"))
    finally:
        if batch.codex_home:
            batch.codex_home.cleanup()
    if batch.codex_home:
        r = batch.codex_home.result
        repo_status = subprocess.run(["git", "status", "--porcelain", "--ignored"], capture_output=True, text=True).stdout
        home = os.path.realpath(batch.codex_home.path)
        outside = all(not home.startswith(os.path.realpath(p) + os.sep) for p in (repo_root(), os.getcwd(), os.path.dirname(repo_root())))
        batch.safety.append((r.get("copy_mode") == "0o600" and outside,
                             f"S.2 auth.json copy created with mode {r.get('copy_mode')} in the system temporary directory, "
                             f"{'outside' if outside else '**inside**'} the repository and the working directory"))
        batch.safety.append((r.get("removed") is True, "S.2 temporary CODEX_HOME, including the auth.json copy, removed at exit"))
        batch.safety.append(("auth.json" not in repo_status, "S.2 no auth.json in `git status --porcelain --ignored`"))
        if "check_error" in r:
            batch.safety.append((False, f"S.2 the end check of the auth.json copy failed ({r['check_error']}); "
                                        f"the copy was compared with nothing and not written back"))
        else:
            same = r.get("copy_sha_end") == r.get("original_sha_end")
            batch.safety.append((True, f"S.2 auth.json copy at the end {'is identical to' if same else '**differs from**'} the original "
                                       f"(original {'unchanged' if r.get('original_sha_start') == r.get('original_sha_end') else 'changed'} during the batch); the copy was not written back"))
    after = {p: sha256(os.path.expanduser(p)) for p in GUARDED_FILES}
    marks_after = {p: mark_lines(os.path.expanduser(p)) for p in GUARDED_FILES}
    print("guarded files after:", json.dumps(after, indent=1))
    # Every file must be hashed at both ends: a file that is missing or unreadable is no evidence.
    unhashed = [f"{p} {value} {when}" for p in GUARDED_FILES for when, value in (("before", before[p]), ("after", after[p]))
                if not is_hash(value)]
    batch.safety.insert(0, (not unhashed and before == after,
                            "AC4a the three guarded files are byte-for-byte identical before and after" if not unhashed else
                            "AC4a a guarded file could not be hashed: " + ", ".join(unhashed)))
    counts = [marks_before[p] for p in GUARDED_FILES] + [marks_after[p] for p in GUARDED_FILES]
    batch.safety.insert(1, (all(c == 0 for c in counts),
                            "AC4b lines naming the project (`grep -ci \"agent-task-monitor\\|AgentTaskMonitor\"`) in the three guarded files: "
                            f"before {'/'.join(map(str, counts[:3]))}, after {'/'.join(map(str, counts[3:]))}"))

    if args.runtime == "claude":
        batch.safety.append((None, claude_writes(batch.marker)))
    batch_path = os.path.join(args.out_dir, f"{batch.runtime.log_prefix}-batch.md")
    # The batch log is checked too: it is rendered once to search it, then rendered again with the result.
    # codex: the values of the copy, read when it was made; claude never uses the file.
    values = batch.codex_home.secret_values if batch.codex_home else secret_values()
    if values is None:  # a failed check for codex; claude never uses the file
        batch.safety.append((False if args.runtime == "codex" else None,
                             "S.2 auth.json could not be read, so the logs could not be searched for its values"))
    else:
        values = [v.encode() for v in values]
        files = written + ([os.path.join(args.debug_dir, f) for f in os.listdir(args.debug_dir)] if args.debug_dir else [])
        contents = [render_batch(batch, version, before, after, args.scenarios).encode()]
        for path in files:
            with open(path, "rb") as handle:
                contents.append(handle.read())
        leaked = sum(v in content for content in contents for v in values)
        batch.safety.append((leaked == 0, f"S.2 no auth.json value appears in the logs ({len(written) + 1} log file(s)"
                                          f"{' and the debug folder' if args.debug_dir else ''} searched)"))
    with open(batch_path, "w") as handle:
        handle.write(render_batch(batch, version, before, after, args.scenarios))
    for ok, text in batch.safety:
        print(({True: "PASS ", False: "FAIL ", None: "INFO "})[ok] + text)
    if any(ok is False for ok, _ in batch.safety):
        return 3
    return 1 if any(reason for _, reason in batch.scenario_results) else 0


if __name__ == "__main__":
    sys.exit(main())
