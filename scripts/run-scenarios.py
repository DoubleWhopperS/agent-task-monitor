#!/usr/bin/env python3
"""Drive an agent CLI through the M1 probe scenarios in a pseudo-terminal.

While the CLI runs in a fresh temporary directory, `atm-probe watch --match-cwd <that dir>`
records every state change. The script writes a redacted Markdown log: action and
observation times relative to the start, raw status enum values and derived states.
It never writes session ids, paths, prompts or replies into the log.

This spends a little model quota: each scenario is one or two very short turns.

usage: scripts/run-scenarios.py RUNTIME SCENARIO [SCENARIO ...] --out FILE [--probe PATH] [--debug-dir DIR] [--ac3]
  RUNTIME   claude | codex | agy | agy-print | codex-exec
  SCENARIO  long | followup | permission | abort | kill | subagent
            (agy-print / codex-exec run one non-interactive process per turn and support
             long | followup | abort | kill | subagent)
  --ac3     also poll `swift run --skip-build -q atm-probe snapshot --json` and report when it first shows
            running after the start and completed after the reply (AC3 of the M1 plan)
"""
import argparse
import datetime
import fcntl
import json
import os
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time

ANSI = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]|[\x00-\x08\x0b-\x1f\x7f]")
CURSOR_FORWARD = re.compile(rb"\x1b\[(\d*)C")
KEEP_ENV = [
    "HOME", "USER", "LOGNAME", "SHELL", "PATH", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "SSH_AUTH_SOCK",
    "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "no_proxy", "NO_PROXY", "all_proxy", "ALL_PROXY",
    "__CF_USER_TEXT_ENCODING",
]

# Every turn asks for a reply "ATM_<CODEWORD>" with a fresh code word. The prompt never contains the
# joined marker, so the marker can only come from the reply (some TUIs redraw earlier turns).
CODEWORDS = ["ALPHA", "BRAVO", "CHARLIE", "DELTA", "ECHO", "FOXTROT", "GOLF", "HOTEL", "INDIA", "JULIET"]
REPLY = "reply with the word ATM, an underscore, then the word {word}, and nothing else."
LONG_PROMPT = "Use your shell tool to run the command `sleep 12`. When it finishes, " + REPLY
SHORT_PROMPT = REPLY[0].upper() + REPLY[1:]
PERMISSION_PROMPT = "Use your shell tool to run the command `touch atm-permission-probe.txt`, then " + REPLY
ABORT_PROMPT = LONG_PROMPT
SUBAGENT_PROMPTS = {
    "claude": "Use the Agent tool to launch one general-purpose subagent whose whole task is to reply with the single word hi. Do not do anything else yourself. Wait for it, then " + REPLY,
    "codex": "Spawn one sub-agent whose whole task is to reply with the single word hi, wait for it, then " + REPLY,
    "agy": "Delegate to one subagent whose whole task is to reply with the single word hi, wait for it, then " + REPLY,
}


class Runtime:
    def __init__(self, name, argv, ready, trust=None, trust_keys="\r", permission=None, deny_keys="\x1b",
                 interrupt_keys="\x1b", exit_keys=("\x03", "\x03"), submit="\r", danger=None):
        self.name, self.argv, self.ready, self.trust, self.trust_keys = name, argv, ready, trust, trust_keys
        self.permission, self.deny_keys, self.interrupt_keys = permission, deny_keys, interrupt_keys
        self.exit_keys, self.submit = exit_keys, submit
        self.title, self.version_argv = f"{name} CLI (interactive)", [argv[0], "--version"]
        # Screens that must never receive keystrokes. If one appears, the CLI is killed at once.
        self.danger = re.compile(danger) if danger else None


RUNTIMES = {
    # Low-cost settings for test turns. Flags only apply to this process; no config file is written.
    "claude": Runtime(
        "claude", ["claude", "--model", "haiku", "--permission-mode", "manual", "--allowedTools", "Bash(sleep:*)"],
        ready=r"(?i)for\s*shortcuts|manual\s*mode|Try\s*\"",
        trust=r"(?i)Yes,\s*I\s*trust\s*this\s*folder",
        trust_keys="\x1b[B\r",
        permission=r"(?i)Do\s*you\s*want\s*to\s*proceed",
        exit_keys=("\x04", "\x04"),
    ),
    "codex": Runtime(
        "codex", ["codex", "--ask-for-approval", "on-request", "--sandbox", "read-only",
                  "-c", "model_reasoning_effort=\"low\"",
                  # Trust the scenario folder for this process only (a -c override is not saved).
                  "-c", "projects={\"{cwd}\"={trust_level=\"trusted\"}}"],
        ready=r"(?i)Ask\s*Codex\s*to\s*do\s*anything",
        # Codex may open an "update available" dialog first; Esc skips it without updating.
        trust=r"(?i)Update\s*available",
        trust_keys="\x1b",
        permission=r"(?i)allow\s*command|would\s*you\s*like\s*to\s*run|approve|Yes,\s*proceed",
        deny_keys="\x1b",
        # Typing into these screens can open or resume an existing conversation.
        danger=r"(?i)Trust\s*this\s*folder|Agent\s*command\s*center|Use\s*session\s*directory|Back\s*to\s*Agent",
    ),
    "agy": Runtime(
        "agy", ["agy", "--effort", "low"],
        ready=r"(?i)for shortcuts|ask anything|type a message|>\s|esc",
        trust=r"(?i)do you trust|trust this (folder|workspace)",
        permission=r"(?i)allow|approve|run this command|do you want",
        danger=r"(?i)resume\s*(a\s*)?(previous\s*)?conversation|select\s*(a\s*)?conversation",
    ),
}


# Non-interactive print mode: one process per turn. Used for Antigravity, whose interactive CLI
# currently opens a first-run preference step that would be saved.
PRINT_RUNTIMES = {
    "agy-print": {
        "version": ["agy", "--version"],
        # Only `sleep` / `touch` in a fresh temporary folder are requested, so auto-approval is contained.
        "argv": ["agy", "--effort", "low", "--dangerously-skip-permissions"],
        "continue": ["--continue"],
        "prompt_flag": ["-p"],
    },
    "codex-exec": {
        "version": ["codex", "--version"],
        "argv": ["codex", "exec", "--skip-git-repo-check", "--sandbox", "read-only",
                 "-c", "model_reasoning_effort=\"low\""],
        "continue": None,  # `codex exec resume --last` takes different arguments; not used
        "prompt_flag": [],
    },
}


class SnapshotPoller:
    """Polls `swift run -q atm-probe snapshot --json` back to back (AC3).

    Each sample is timed by the snapshot's own `takenAt`, i.e. when the probe read the data sources."""

    def __init__(self, cwd):
        self.samples = []
        self.stopped = False
        self.cwd = cwd
        threading.Thread(target=self._loop, daemon=True).start()

    def _loop(self):
        while not self.stopped:
            started = time.time()
            proc = subprocess.run(["swift", "run", "--skip-build", "-q", "atm-probe", "snapshot", "--json",
                                   "--match-cwd", self.cwd],
                                  capture_output=True, text=True)
            try:
                report = json.loads(proc.stdout)
                states = {x["state"] for x in report["sessions"] if not x["subagent"]}
                taken = datetime.datetime.fromisoformat(report["takenAt"].replace("Z", "+00:00")).timestamp()
            except (ValueError, KeyError):
                continue
            self.samples.append((taken, states))

    def first(self, state, after):
        """Time of the first snapshot taken after `after` that shows `state`, and how many earlier
        snapshots taken after `after` did not show it."""
        missed = 0
        for taken, states in sorted(self.samples):
            if taken < after:
                continue
            if state in states:
                return taken, missed
            missed += 1
        return None, missed

    def stop(self):
        self.stopped = True


class UnsafeScreen(Exception):
    pass


class Terminal:
    """A CLI attached to a pseudo-terminal, answering the usual terminal capability queries."""

    def __init__(self, argv, cwd, env, debug_path=None, danger=None):
        self.danger = danger
        executable = shutil.which(argv[0], path=env.get("PATH"))
        if not executable:
            raise SystemExit(f"{argv[0]} not found on PATH")
        pid, fd = pty.fork()
        if pid == 0:
            os.chdir(cwd)
            os.execve(executable, [executable] + argv[1:], env)
        self.pid, self.fd = pid, fd
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
        self.text = ""
        self.chunks = []  # (time received, text length after the chunk)
        self.lock = threading.Lock()
        self.debug = open(debug_path, "ab") if debug_path else None
        self.closed = False
        threading.Thread(target=self._pump, daemon=True).start()

    def _pump(self):
        while not self.closed:
            try:
                ready, _, _ = select.select([self.fd], [], [], 0.2)
                if not ready:
                    continue
                data = os.read(self.fd, 65536)
            except OSError:
                break
            if not data:
                break
            if self.debug:
                self.debug.write(data)
                self.debug.flush()
            self._answer_queries(data)
            spaced = CURSOR_FORWARD.sub(lambda m: b" " * int(m.group(1) or b"1"), data)
            clean = ANSI.sub(b"", spaced).decode("utf-8", "replace")
            with self.lock:
                self.text += clean
                self.chunks.append((time.time(), len(self.text)))
        self.closed = True

    def _answer_queries(self, data):
        if b"\x1b[6n" in data:
            self.send("\x1b[1;1R")
        if b"\x1b[c" in data or b"\x1b[0c" in data:
            self.send("\x1b[?62;22c")
        for code in re.findall(rb"\x1b\](1[01]);\?", data):
            self.send(f"\x1b]{code.decode()};rgb:0000/0000/0000\x1b\\")
        if b"\x1b[?u" in data:
            self.send("\x1b[?0u")

    def send(self, keys):
        try:
            os.write(self.fd, keys.encode())
        except OSError:
            pass

    def assert_safe(self):
        with self.lock:
            match = self.danger.search(self.text) if self.danger else None
        if match:
            self.kill_group()
            raise UnsafeScreen(f"unexpected screen ({match.group(0)!r}); CLI killed before sending more keys")

    def send_checked(self, keys):
        self.assert_safe()
        self.send(keys)

    def type_and_submit(self, text, submit):
        self.assert_safe()
        for chunk in (text[i:i + 32] for i in range(0, len(text), 32)):
            self.send(chunk)
            time.sleep(0.05)
        time.sleep(0.6)
        self.assert_safe()
        self.send(submit)

    def mark(self):
        with self.lock:
            return len(self.text)

    def found_at(self, pattern, since):
        """When the first match after `since` arrived (time of the chunk that completed it), or None."""
        with self.lock:
            match = re.compile(pattern).search(self.text, since)
            if not match:
                return None
            return next((t for t, end in self.chunks if end >= match.end()), None)

    def wait_for(self, pattern, since, timeout):
        regex = re.compile(pattern)
        deadline = time.time() + timeout
        while time.time() < deadline:
            with self.lock:
                match = regex.search(self.text, since)
            if match:
                return time.time()
            if self.closed:
                return None
            time.sleep(0.05)
        return None

    def wait_quiet(self, seconds, timeout):
        """Waits until no output arrived for `seconds`."""
        deadline = time.time() + timeout
        last_len, last_change = self.mark(), time.time()
        while time.time() < deadline:
            time.sleep(0.1)
            now_len = self.mark()
            if now_len != last_len:
                last_len, last_change = now_len, time.time()
            elif time.time() - last_change >= seconds:
                return True
        return False

    def alive(self):
        try:
            pid, _ = os.waitpid(self.pid, os.WNOHANG)
            return pid == 0
        except ChildProcessError:
            return False

    def kill_group(self):
        try:
            os.killpg(self.pid, signal.SIGKILL)
        except ProcessLookupError:
            return
        try:
            os.waitpid(self.pid, 0)  # reap at once, as an interactive shell would
        except ChildProcessError:
            pass

    def close(self):
        self.closed = True
        if self.debug:
            self.debug.close()


class Watcher:
    def __init__(self, probe, cwd, duration):
        self.events = []
        self.proc = subprocess.Popen(
            [probe, "watch", "--match-cwd", cwd, "--interval", "0.25", "--duration", str(duration)],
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

    def wait_state(self, states, since, timeout, alias=None):
        deadline = time.time() + timeout
        while time.time() < deadline:
            for event in list(self.events):
                if event["_recv"] >= since and event["state"] in states and (alias is None or event["alias"] == alias):
                    return event
            time.sleep(0.05)
        return None

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()


class Session:
    def __init__(self, runtime, probe, debug_dir, label):
        self.runtime = runtime
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="atm-scenario-"))
        subprocess.run(["git", "init", "-q"], cwd=self.tmp, check=True)
        env = {k: os.environ[k] for k in KEEP_ENV if k in os.environ}
        env.update(TERM="xterm-256color", COLORTERM="truecolor")
        self.t0 = time.time()
        self.turns = 0
        self.log = []
        self.watcher = Watcher(probe, self.tmp, 900)
        time.sleep(1.0)
        debug = os.path.join(debug_dir, f"{runtime.name}-{label}.pty") if debug_dir else None
        argv = [arg.replace("{cwd}", self.tmp) for arg in runtime.argv]
        self.term = Terminal(argv, self.tmp, env, debug, runtime.danger)
        self.note("launch CLI")

    def rel(self, t):
        return None if t is None else round(t - self.t0, 2)

    def note(self, action, t=None):
        self.log.append((self.rel(t or time.time()), action))

    def start(self):
        rt, term = self.runtime, self.term
        if rt.trust:
            seen = term.wait_for(rt.trust, 0, 12)
            if seen:
                time.sleep(0.5)
                term.send_checked(rt.trust_keys)
                self.note("dismissed the start-up prompt")
        term.wait_quiet(2.0, 25)
        if not term.wait_for(rt.ready, 0, 15):
            term.kill_group()
            raise UnsafeScreen("ready prompt never appeared; CLI killed without typing")
        term.assert_safe()
        self.note("CLI ready")

    def turn(self, prompt, label):
        """Submits a prompt; returns (submit time, output offset, regex of this turn's reply marker)."""
        word = CODEWORDS[self.turns % len(CODEWORDS)]
        self.turns += 1
        offset = self.term.mark()
        self.term.type_and_submit(prompt.format(word=word), self.runtime.submit)
        submitted = time.time()
        self.note(f"submit prompt ({label})", submitted)
        return submitted, offset, f"ATM_{word}"

    def finish(self):
        for key in self.runtime.exit_keys:
            self.term.send(key)
            time.sleep(0.6)
        deadline = time.time() + 8
        while time.time() < deadline and self.term.alive():
            time.sleep(0.2)
        if self.term.alive():
            self.term.kill_group()
            self.note("CLI did not exit on exit keys; killed")
        else:
            self.note("CLI exited normally")
        time.sleep(3)
        self.watcher.stop()
        self.term.close()
        shutil.rmtree(self.tmp, ignore_errors=True)


def measure_turn(session, prompt, label, results, expect_done=True, done_timeout=120):
    submitted, offset, marker = session.turn(prompt, label)
    running = session.watcher.wait_state({"running"}, submitted - 0.5, 30)
    alias = running and running["alias"]
    completed = session.watcher.wait_state({"completed"}, submitted, done_timeout, alias)
    time.sleep(1.5)
    done_ui = session.term.found_at(marker, offset) if expect_done else None
    if done_ui:
        session.note("reply marker visible in the terminal", done_ui)
    end = done_ui
    if end is None and completed and completed.get("statusUpdatedAt"):
        # No reliable reply marker (some TUIs stream text in fragments): use the runtime's own
        # timestamp for the end of the turn instead.
        end = datetime.datetime.fromisoformat(completed["statusUpdatedAt"].replace("Z", "+00:00")).timestamp()
        session.note("turn end taken from the data source timestamp (reply marker not found)", end)
    extra = ac3_fields(session, submitted, end) if label.startswith("long") else {}
    results.append({**extra,
        "label": label,
        "running_after_submit": None if not running else round(running["_recv"] - submitted, 2),
        "running_alias": running and running["alias"],
        "completed_after_reply": None if not (completed and done_ui) else round(completed["_recv"] - done_ui, 2),
        "completed_seen": bool(completed),
        "turn_seconds": None if not done_ui else round(done_ui - submitted, 1),
    })
    return running, completed


def scenario_long(s, results):
    measure_turn(s, LONG_PROMPT, "long turn (sleep 12)", results)


def scenario_followup(s, results):
    measure_turn(s, SHORT_PROMPT, "first short turn", results)
    time.sleep(6)
    s.note("idle 6 s, then new input in the same session")
    measure_turn(s, SHORT_PROMPT, "follow-up input after completion", results)


def scenario_permission(s, results):
    submitted, offset, _ = s.turn(PERMISSION_PROMPT, "command that needs approval")
    shown = s.term.wait_for(s.runtime.permission, offset, 60) and s.term.found_at(s.runtime.permission, offset)
    if shown:
        s.note("approval prompt visible in the terminal", shown)
    time.sleep(10)
    s.note("held at the approval prompt for 10 s")
    s.term.send_checked(s.runtime.deny_keys)
    denied = time.time()
    s.note("declined / cancelled the approval prompt", denied)
    time.sleep(8)
    waiting = [e for e in s.watcher.events if e["state"] == "waiting" and e["_recv"] >= submitted]
    results.append({
        "label": "approval prompt",
        "prompt_visible": bool(shown),
        "waiting_after_prompt": None if not (waiting and shown) else round(waiting[0]["_recv"] - shown, 2),
        "states_while_prompted": sorted({e["state"] + "/" + e["raw"] for e in s.watcher.events
                                         if shown and shown <= e["_recv"] <= denied}),
    })


def scenario_abort(s, results):
    submitted, offset, _ = s.turn(ABORT_PROMPT, "long command to interrupt")
    running = s.watcher.wait_state({"running"}, submitted - 0.5, 30)
    time.sleep(6)
    s.term.send_checked(s.runtime.interrupt_keys)
    pressed = time.time()
    s.note("pressed the interrupt key", pressed)
    after = s.watcher.wait_state({"aborted", "completed", "idle"}, pressed, 20)
    results.append({
        "label": "manual interrupt",
        "running_after_submit": None if not running else round(running["_recv"] - submitted, 2),
        "state_after_interrupt": after and f"{after['state']}/{after['raw']}",
        "latency_after_interrupt": None if not after else round(after["_recv"] - pressed, 2),
    })


def scenario_kill(s, results):
    submitted, offset, _ = s.turn(ABORT_PROMPT, "long command, then kill the CLI process")
    running = s.watcher.wait_state({"running"}, submitted - 0.5, 30)
    time.sleep(6)
    s.term.kill_group()
    killed = time.time()
    s.note("sent SIGKILL to the CLI process group", killed)
    after = s.watcher.wait_state({"aborted", "ended"}, killed, 20)
    time.sleep(3)
    results.append({
        "label": "process killed mid-turn",
        "running_after_submit": None if not running else round(running["_recv"] - submitted, 2),
        "state_after_kill": after and f"{after['state']}/{after['raw']}",
        "latency_after_kill": None if not after else round(after["_recv"] - killed, 2),
    })


def scenario_subagent(s, results):
    before = {e["alias"] for e in s.watcher.events}
    running, completed = measure_turn(s, SUBAGENT_PROMPTS[s.runtime.name], "turn that spawns a sub-agent", results)
    subs = [e for e in s.watcher.events if e.get("subagent")]
    new_aliases = {e["alias"] for e in s.watcher.events} - before - {running and running["alias"]}
    results.append({
        "label": "sub-agent attribution",
        "subagent_sessions_seen": len({e["alias"] for e in subs}),
        "subagents_with_parent": len({e["alias"] for e in subs if e.get("parent")}),
        "other_new_sessions": len(new_aliases - {e["alias"] for e in subs}),
    })


SCENARIOS = {
    "long": scenario_long, "followup": scenario_followup, "permission": scenario_permission,
    "abort": scenario_abort, "kill": scenario_kill, "subagent": scenario_subagent,
}


def version_of(runtime):
    try:
        out = subprocess.run(runtime.version_argv, capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired):
        return "unknown"
    match = re.search(r"\d+\.\d+\.\d+[\w.-]*", out)
    return match.group(0) if match else "unknown"


def render(runtime, scenario, session, results):
    lines = [f"# {runtime.title} · {scenario}", ""]
    lines.append(f"- runtime version: `{version_of(runtime)}`")
    lines.append(f"- recorded: {time.strftime('%Y-%m-%d', time.gmtime(session.t0))} (times below are seconds after launch)")
    lines.append("- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged")
    lines.append("")
    lines.append("## Driver actions")
    lines.append("")
    lines.extend(f"- t+{t:.2f}s {action}" for t, action in session.log)
    lines.append("")
    lines.append("## Probe observations")
    lines.append("")
    lines.append("lag = when the probe saw the change minus the data source's own timestamp for it"
                 " (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).")
    lines.append("")
    lines.append("| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |")
    lines.append("| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |")
    for e in session.watcher.events:
        alive = {True: "yes", False: "no", None: "n/a"}[e.get("alive")]
        lag = "-"
        if e.get("statusUpdatedAt") and e["event"] != "initial":
            source = datetime.datetime.fromisoformat(e["statusUpdatedAt"].replace("Z", "+00:00")).timestamp()
            if 0 <= e["_recv"] - source < 60:
                lag = f"{e['_recv'] - source:.2f}"
        lines.append(
            f"| {e['_recv'] - session.t0:.2f} | {e['event']} | {e['alias']} | {e['entry']} ({e['entryRaw']}) | "
            f"{e['state']} | {e['raw']} | {lag} | {alive} | {'yes' if e.get('subagent') else 'no'} | {e.get('parent') or '-'} |"
        )
    lines.append("")
    lines.append("## Measurements")
    lines.append("")
    for r in results:
        label = r.pop("label")
        parts = ", ".join(f"{k}={json.dumps(v)}" for k, v in r.items())
        lines.append(f"- {label}: {parts}")
    lines.append("")
    return "\n".join(lines)


class PrintSession:
    """Runs each turn as a separate `-p` process in one temporary folder."""

    def __init__(self, name, probe):
        self.spec = PRINT_RUNTIMES[name]
        self.name = name
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="atm-scenario-"))
        subprocess.run(["git", "init", "-q"], cwd=self.tmp, check=True)
        self.env = {k: os.environ[k] for k in KEEP_ENV if k in os.environ}
        self.t0 = time.time()
        self.turns = 0
        self.log = []
        self.watcher = Watcher(probe, self.tmp, 900)
        time.sleep(1.0)

    rel = Session.rel
    note = Session.note

    def run(self, prompt, label, cont=False, signal_after=None, sig=None):
        word = CODEWORDS[self.turns % len(CODEWORDS)]
        self.turns += 1
        # `-p` takes the prompt as its value, so options go before it.
        argv = self.spec["argv"] + (self.spec["continue"] if cont else []) + self.spec["prompt_flag"] + [prompt.format(word=word)]
        out = []
        proc = subprocess.Popen(argv, cwd=self.tmp, env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, text=True,
                                start_new_session=True)
        started = time.time()
        self.note(f"start process ({label}){' with --continue' if cont else ''}", started)
        seen = {}

        def pump():
            for line in proc.stdout:
                out.append(line)
                if "marker" not in seen and f"ATM_{word}" in line:
                    seen["marker"] = time.time()
        reader = threading.Thread(target=pump, daemon=True)
        reader.start()
        signalled = None
        if signal_after is not None:
            if self.watcher.wait_state({"running"}, started - 0.5, 30):
                time.sleep(signal_after)
            if proc.poll() is None:
                os.killpg(proc.pid, sig)
                signalled = time.time()
                self.note(f"sent {signal.Signals(sig).name} to the process group", signalled)
        try:
            proc.wait(timeout=180)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
        ended = time.time()
        reader.join(timeout=5)
        if "marker" in seen:
            self.note("reply marker printed", seen["marker"])
        self.note(f"process exited (code {proc.returncode})", ended)
        self.last_reply = seen.get("marker")
        return started, ended, signalled

    def finish(self):
        time.sleep(3)
        self.watcher.stop()
        shutil.rmtree(self.tmp, ignore_errors=True)


def ac3_fields(s, started, done):
    if not getattr(s, "poller", None):
        return {}
    time.sleep(6)  # let the poller take samples after the end of the turn
    running, missed_running = s.poller.first("running", started)
    completed, missed_completed = s.poller.first("completed", done) if done else (None, 0)
    return {
        "ac3_snapshot_running_after_start": None if not running else round(running - started, 2),
        "ac3_snapshots_without_running_before_that": missed_running,
        "ac3_snapshot_completed_after_end": None if not completed else round(completed - done, 2),
        "ac3_snapshots_without_completed_before_that": missed_completed,
    }


def print_turn(s, prompt, label, results, cont=False):
    started, ended, _ = s.run(prompt, label, cont)
    reply = s.last_reply
    running = s.watcher.wait_state({"running"}, started - 0.5, 1)
    # The reply is printed when the turn ends; the process may linger a few seconds afterwards.
    completed = s.watcher.wait_state({"completed", "idle"}, (reply or ended) - 5, 15)
    extra = ac3_fields(s, started, reply) if label.startswith("long") else {}
    results.append({**extra,
        "label": label,
        "running_after_start": None if not running else round(running["_recv"] - started, 2),
        "state_after_reply": completed and f"{completed['state']}/{completed['raw']}",
        "settled_after_reply": None if not (completed and reply) else round(completed["_recv"] - reply, 2),
        "reply_after_start": None if not reply else round(reply - started, 1),
        "process_seconds": round(ended - started, 1),
    })


def print_signal(s, label, sig, results):
    started, ended, signalled = s.run(ABORT_PROMPT, label, signal_after=6, sig=sig)
    running = s.watcher.wait_state({"running"}, started - 0.5, 1)
    after = s.watcher.wait_state({"aborted", "completed", "idle", "ended"}, (signalled or ended), 20)
    results.append({
        "label": label,
        "running_after_start": None if not running else round(running["_recv"] - started, 2),
        "state_after_signal": after and f"{after['state']}/{after['raw']}",
        "latency_after_signal": None if not (after and signalled) else round(after["_recv"] - signalled, 2),
    })


def print_subagent(s, results):
    before = {e["alias"] for e in s.watcher.events}
    print_turn(s, SUBAGENT_PROMPTS[s.name.split("-")[0]], "turn that spawns a sub-agent", results)
    subs = [e for e in s.watcher.events if e.get("subagent")]
    results.append({
        "label": "sub-agent attribution",
        "subagent_sessions_seen": len({e["alias"] for e in subs}),
        "subagents_with_parent": len({e["alias"] for e in subs if e.get("parent")}),
        "new_sessions_total": len({e["alias"] for e in s.watcher.events} - before),
    })


PRINT_SCENARIOS = {
    "subagent": print_subagent,
    "long": lambda s, r: print_turn(s, LONG_PROMPT, "long turn (sleep 12)", r),
    "followup": lambda s, r: (print_turn(s, SHORT_PROMPT, "first short turn", r), time.sleep(6),
                              print_turn(s, SHORT_PROMPT, "follow-up input via --continue", r, cont=True)),
    "abort": lambda s, r: print_signal(s, "SIGINT mid-turn (Ctrl-C)", signal.SIGINT, r),
    "kill": lambda s, r: print_signal(s, "SIGKILL mid-turn", signal.SIGKILL, r),
}


def main_print(args):
    session = PrintSession(args.runtime, os.path.abspath(args.probe))
    session.poller = SnapshotPoller(session.tmp) if args.ac3 else None
    results = []
    try:
        for name in args.scenarios:
            if name not in PRINT_SCENARIOS:
                raise SystemExit(f"{name} is not available in print mode")
            PRINT_SCENARIOS[name](session, results)
            time.sleep(2)
    finally:
        if session.poller:
            session.poller.stop()
        session.finish()

    class Meta:
        title = f"{args.runtime} (non-interactive, one process per turn)"
        version_argv = PRINT_RUNTIMES[args.runtime]["version"]
    with open(args.out, "w") as handle:
        handle.write(render(Meta, "+".join(args.scenarios), session, results))
    print(f"wrote {args.out}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("runtime", choices=sorted(RUNTIMES) + sorted(PRINT_RUNTIMES))
    parser.add_argument("scenarios", nargs="+", choices=sorted(SCENARIOS))
    parser.add_argument("--out", required=True)
    parser.add_argument("--probe", default=".build/debug/atm-probe")
    parser.add_argument("--debug-dir", help="keep raw terminal output here for debugging (never commit it)")
    parser.add_argument("--ac3", action="store_true", help="also poll `swift run atm-probe snapshot --json`")
    args = parser.parse_args()
    if args.runtime in PRINT_RUNTIMES:
        return main_print(args)
    runtime = RUNTIMES[args.runtime]
    label = "+".join(args.scenarios)
    session = Session(runtime, os.path.abspath(args.probe), args.debug_dir, label)
    session.poller = SnapshotPoller(session.tmp) if args.ac3 else None
    results = []
    try:
        session.start()
        for name in args.scenarios:
            SCENARIOS[name](session, results)
            time.sleep(2)
    except UnsafeScreen as error:
        session.note(f"STOPPED: {error}")
        print(f"stopped: {error}", file=sys.stderr)
    finally:
        if session.poller:
            session.poller.stop()
        if session.term.alive():
            session.finish()
        else:
            time.sleep(3)
            session.watcher.stop()
            session.term.close()
            shutil.rmtree(session.tmp, ignore_errors=True)
    with open(args.out, "w") as handle:
        handle.write(render(runtime, label, session, results))
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
