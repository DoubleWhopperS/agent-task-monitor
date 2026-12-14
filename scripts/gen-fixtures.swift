// Generates the synthetic test fixtures in Tests/MonitorCoreTests/Fixtures.
//
// Every fixture is invented here: no file is copied from a real runtime directory.
// The output is byte-for-byte deterministic, so `git diff --exit-code` after a re-run
// proves the committed fixtures came from this script.
//
// usage: swift scripts/gen-fixtures.swift [OUTPUT_DIR]   (default: Tests/MonitorCoreTests/Fixtures)

import Foundation

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/MonitorCoreTests/Fixtures"
let root = URL(fileURLWithPath: output)
let fm = FileManager.default

func write(_ relative: String, _ text: String) {
    let url = root.appendingPathComponent(relative)
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: url)
}

// Recreate the directory so stale files cannot survive (only ever a directory named Fixtures).
guard root.lastPathComponent == "Fixtures" else {
    FileHandle.standardError.write(Data("refusing to replace \(output): the directory must be named Fixtures\n".utf8))
    exit(2)
}
try? fm.removeItem(at: root)
try! fm.createDirectory(at: root, withIntermediateDirectories: true)

// MARK: - Claude Code session registry (~/.claude/sessions/<pid>.json)

let base: Int64 = 1_768_471_200_000 // 2026-01-15T10:00:00Z in milliseconds

func claude(pid: Int, id: String, cwd: String, entrypoint: String, status: String?, startedOffset: Int64, statusOffset: Int64,
            name: String = "synthetic session name", nameSource: String? = "derived", hostSessionId: String? = nil) -> String {
    var fields = [
        "\"pid\":\(pid)",
        "\"sessionId\":\"\(id)\"",
        "\"cwd\":\"\(cwd)\"",
        "\"startedAt\":\(base + startedOffset)",
        "\"procStart\":\"Thu Jan 15 10:00:00 2026\"",
        "\"version\":\"0.0.0\"",
        "\"kind\":\"interactive\"",
        "\"entrypoint\":\"\(entrypoint)\"",
        "\"name\":\"\(name)\"",
        "\"updatedAt\":\(base + statusOffset)",
    ]
    if let nameSource { fields.append("\"nameSource\":\"\(nameSource)\"") }
    if let hostSessionId { fields.append("\"hostSessionId\":\"\(hostSessionId)\"") }
    if let status {
        fields.append("\"status\":\"\(status)\"")
        fields.append("\"statusUpdatedAt\":\(base + statusOffset)")
    }
    return "{" + fields.joined(separator: ",") + "}\n"
}

// pid 1001: terminal session in the middle of a turn, renamed by the user
write("claude/sessions/1001.json", claude(pid: 1001, id: "00000000-0000-4000-8000-000000000101", cwd: "/work/demo-api", entrypoint: "cli", status: "busy", startedOffset: 0, statusOffset: 30_000,
                                          name: "Synthetic terminal title", nameSource: "user"))
// pid 1002: terminal session that has not run a turn yet (status written right after start)
write("claude/sessions/1002.json", claude(pid: 1002, id: "00000000-0000-4000-8000-000000000102", cwd: "/work/demo-web", entrypoint: "cli", status: "idle", startedOffset: 0, statusOffset: 500))
// pid 1003: desktop session that finished a turn (titled by the app, which records no name source)
write("claude/sessions/1003.json", claude(pid: 1003, id: "00000000-0000-4000-8000-000000000103", cwd: "/work/demo-api", entrypoint: "claude-desktop", status: "idle", startedOffset: 0, statusOffset: 60_000,
                                          name: "Synthetic desktop title", nameSource: nil, hostSessionId: "local_00000000-0000-4000-8000-000000000193"))
// pid 1004: terminal session waiting on a permission prompt, with an empty name
write("claude/sessions/1004.json", claude(pid: 1004, id: "00000000-0000-4000-8000-000000000104", cwd: "/work/demo-web", entrypoint: "cli", status: "waiting", startedOffset: 0, statusOffset: 45_000,
                                          name: "", nameSource: nil))
// pid 1005: platform-driven session whose process vanished mid-turn
write("claude/sessions/1005.json", claude(pid: 1005, id: "00000000-0000-4000-8000-000000000105", cwd: "/work/demo-api", entrypoint: "sdk-cli", status: "busy", startedOffset: 0, statusOffset: 20_000))
// pid 1006: terminal session whose process exited while idle
write("claude/sessions/1006.json", claude(pid: 1006, id: "00000000-0000-4000-8000-000000000106", cwd: "/work/demo-web", entrypoint: "cli", status: "idle", startedOffset: 0, statusOffset: 90_000))
// pid 1007: registry entry written before the first status
write("claude/sessions/1007.json", claude(pid: 1007, id: "00000000-0000-4000-8000-000000000107", cwd: "/work/demo-web", entrypoint: "cli", status: nil, startedOffset: 0, statusOffset: 0))
// Corrupt file and files that are not registry entries
write("claude/sessions/1008.json", "{\"pid\":1008,\"sessionId\":")
write("claude/sessions/notes.json", "{\"pid\":1,\"sessionId\":\"ignored\"}\n")
write("claude/sessions/1001.key", "not-a-registry-file\n")

// MARK: - Codex rollouts (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl)

func line(_ seconds: Int, _ type: String, _ payload: String) -> String {
    let minute = seconds / 60, second = seconds % 60
    let stamp = String(format: "2026-01-15T10:%02d:%02d.000Z", minute, second)
    return "{\"timestamp\":\"\(stamp)\",\"type\":\"\(type)\",\"payload\":\(payload)}\n"
}

func meta(id: String, cwd: String, source: String, originator: String, parent: String? = nil) -> String {
    let parentField = parent.map { ",\"parent_thread_id\":\"\($0)\"" } ?? ""
    return line(0, "session_meta", "{\"id\":\"\(id)\",\"timestamp\":\"2026-01-15T10:00:00.000Z\",\"cwd\":\"\(cwd)\",\"originator\":\"\(originator)\",\"cli_version\":\"0.0.0\",\"source\":\(source)\(parentField),\"base_instructions\":{\"text\":\"synthetic instructions\"}}")
}

func event(_ seconds: Int, _ type: String, _ extra: String = "") -> String {
    line(seconds, "event_msg", "{\"type\":\"\(type)\",\"turn_id\":\"turn-1\"\(extra)}")
}

let reply = line(8, "response_item", "{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"synthetic reply\"}]}")
let userInput = line(4, "event_msg", "{\"type\":\"user_message\",\"message\":\"synthetic prompt\"}")
let dir = "codex/sessions/2026/01/15/"

// Completed terminal session
write(dir + "rollout-2026-01-15T10-00-00-00000000-0000-4000-8000-000000000201.jsonl",
      meta(id: "00000000-0000-4000-8000-000000000201", cwd: "/work/demo-api", source: "\"cli\"", originator: "codex_cli_rs")
      + userInput + event(5, "task_started") + reply + event(9, "token_count") + event(12, "task_complete", ",\"duration_ms\":7000"))
// Terminal session in the middle of a turn
write(dir + "rollout-2026-01-15T10-01-00-00000000-0000-4000-8000-000000000202.jsonl",
      meta(id: "00000000-0000-4000-8000-000000000202", cwd: "/work/demo-web", source: "\"cli\"", originator: "codex_cli_rs")
      + userInput + event(5, "task_started") + reply)
// Desktop session whose turn was interrupted
write(dir + "rollout-2026-01-15T10-02-00-00000000-0000-4000-8000-000000000203.jsonl",
      meta(id: "00000000-0000-4000-8000-000000000203", cwd: "/work/demo-api", source: "\"vscode\"", originator: "Codex Desktop")
      + event(5, "task_started") + event(9, "turn_aborted", ",\"reason\":\"interrupted\""))
// Sub-agent thread spawned by the completed session
write(dir + "rollout-2026-01-15T10-03-00-00000000-0000-4000-8000-000000000204.jsonl",
      meta(id: "00000000-0000-4000-8000-000000000204", cwd: "/work/demo-api", source: "{\"subagent\":{\"thread_spawn\":{\"depth\":1}}}", originator: "codex_cli_rs", parent: "00000000-0000-4000-8000-000000000201")
      + event(6, "task_started") + event(10, "task_complete"))
// Non-interactive `codex exec` run blocked on an approval request
write(dir + "rollout-2026-01-15T10-04-00-00000000-0000-4000-8000-000000000205.jsonl",
      meta(id: "00000000-0000-4000-8000-000000000205", cwd: "/work/demo-web", source: "\"exec\"", originator: "codex_exec")
      + event(5, "task_started") + event(7, "exec_approval_request", ",\"call_id\":\"call-1\""))
// A file that is not a rollout and a rollout with a corrupt first line
write(dir + "notes.jsonl", "{\"type\":\"ignored\"}\n")
write(dir + "rollout-2026-01-15T10-05-00-00000000-0000-4000-8000-000000000206.jsonl", "{not json\n")
// Session titles (~/.codex/session_index.jsonl): the later line of an id wins; a line that does not parse is skipped
write("codex/session_index.jsonl",
      "{\"id\":\"00000000-0000-4000-8000-000000000201\",\"thread_name\":\"Synthetic first name\",\"updated_at\":\"2026-01-15T10:00:10.000Z\"}\n"
      + "{\"id\":\"00000000-0000-4000-8000-000000000203\",\"thread_name\":\"Synthetic desktop thread\",\"updated_at\":\"2026-01-15T10:02:10.000Z\"}\n"
      + "{not json\n"
      + "{\"id\":\"00000000-0000-4000-8000-000000000201\",\"thread_name\":\"Synthetic renamed thread\",\"updated_at\":\"2026-01-15T10:03:00.000Z\"}\n")

// MARK: - Antigravity conversation summaries (SQL text; tests build the databases from it)

let schema = """
CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT, step_count INTEGER, last_modified_time datetime, workspace_uris TEXT, status TEXT, source TEXT, project_id TEXT, agent_name TEXT, parent_conversation_id TEXT, nesting_depth INTEGER, battle_id TEXT, winning_conversation_id TEXT, not_fully_idle numeric, killed numeric, last_user_input_time datetime, last_user_input_step_index INTEGER, app_data_dir TEXT, raw_summary BLOB, group_id TEXT);

"""

func row(_ id: String, status: String, source: String, modified: String, input: String?, workspace: String, parent: String = "", depth: Int = 0, killed: Int = 0,
         title: String = "Synthetic title") -> String {
    let inputValue = input.map { "'\($0)'" } ?? "NULL"
    return "INSERT INTO conversation_summaries VALUES ('\(id)', '\(title)', 'Synthetic preview', 7, '\(modified)', '[\"file://\(workspace)\"]', '\(status)', '\(source)', 'default-cli-project', '', '\(parent)', \(depth), '', '', 0, \(killed), \(inputValue), 3, 'antigravity-cli', NULL, '');\n"
}

write("antigravity/cli/conversation_summaries.sql", schema
      // running
      + row("00000000-0000-4000-8000-000000000301", status: "CASCADE_RUN_STATUS_RUNNING", source: "", modified: "2026-01-15 18:00:30.123456+08:00", input: "2026-01-15 18:00:05.5+08:00", workspace: "/work/demo-api")
      // finished: last change after the last user input
      + row("00000000-0000-4000-8000-000000000302", status: "CASCADE_RUN_STATUS_IDLE", source: "", modified: "2026-01-15 18:01:40.000001+08:00", input: "2026-01-15 18:01:00+08:00", workspace: "/work/demo-web")
      // idle, never ran after the input was recorded; no title yet
      + row("00000000-0000-4000-8000-000000000303", status: "CASCADE_RUN_STATUS_IDLE", source: "", modified: "2026-01-15 18:02:00+08:00", input: "2026-01-15 18:02:00+08:00", workspace: "/work/demo-web", title: "")
      // killed
      + row("00000000-0000-4000-8000-000000000304", status: "CASCADE_RUN_STATUS_IDLE", source: "", modified: "2026-01-15 18:03:00+08:00", input: "2026-01-15 18:02:50+08:00", workspace: "/work/demo-api", killed: 1)
      // sub-agent of the running conversation
      + row("00000000-0000-4000-8000-000000000305", status: "CASCADE_RUN_STATUS_RUNNING", source: "", modified: "2026-01-15 18:00:31+08:00", input: nil, workspace: "/work/demo-api", parent: "00000000-0000-4000-8000-000000000301", depth: 1))

write("antigravity/ide/conversation_summaries.sql", schema
      // IDE mirror of a CLI conversation: must be hidden in favour of the CLI row
      + row("00000000-0000-4000-8000-000000000302", status: "CASCADE_RUN_STATUS_RUNNING", source: "CORTEX_TRAJECTORY_SOURCE_CLI", modified: "2026-01-15 18:01:20+08:00", input: "2026-01-15 18:01:00+08:00", workspace: "/work/demo-web")
      // IDE conversation in progress
      + row("00000000-0000-4000-8000-000000000306", status: "CASCADE_RUN_STATUS_RUNNING", source: "", modified: "2026-01-15 18:05:00+08:00", input: "2026-01-15 18:04:50+08:00", workspace: "/work/demo-site")
      // IDE conversation with a status this build does not know
      + row("00000000-0000-4000-8000-000000000307", status: "CASCADE_RUN_STATUS_SOMETHING_NEW", source: "", modified: "2026-01-15 18:06:00+08:00", input: "2026-01-15 18:05:50+08:00", workspace: "/work/demo-site"))

print("fixtures written to \(output)")
