import Foundation
import Testing
@testable import MonitorCore

@Suite struct CodexRolloutProbeTests {
    /// Terminal sessions in /work/demo-api and /work/demo-web are alive.
    let live = StubProcesses(records: [
        ProcessRecord(pid: 2001, name: "codex", cwd: "/work/demo-api"),
        ProcessRecord(pid: 2002, name: "codex", cwd: "/work/demo-web"),
    ])

    func probe(_ root: URL, processes: StubProcesses) -> CodexRolloutProbe {
        CodexRolloutProbe(root: root, maxAge: .infinity, processes: processes)
    }

    @Test func derivesStateFromLifecycleEvents() {
        let sessions = probe(Fixtures.root.appendingPathComponent("codex/sessions"), processes: live).observe()[0].sessions
        #expect(sessions.session(uuid(201))?.state == .completed)
        #expect(sessions.session(uuid(202))?.state == .running)
        #expect(sessions.session(uuid(203))?.state == .aborted)
        #expect(sessions.session(uuid(205))?.state == .waiting)
        // PLAN v3 C3: a desktop thread is alive while the desktop app runs; this table has no desktop app.
        #expect(sessions.session(uuid(203))?.processAlive == false)
    }

    @Test func runningTurnWithoutProcessIsAborted() {
        let sessions = probe(Fixtures.root.appendingPathComponent("codex/sessions"), processes: StubProcesses()).observe()[0].sessions
        #expect(sessions.session(uuid(202))?.state == .aborted)
        #expect(sessions.session(uuid(201))?.state == .ended)
    }

    @Test func processStartedAfterTheSessionDoesNotOwnIt() {
        let iso = ISO8601DateFormatter()
        func codex(startedAt: String) -> StubProcesses {
            StubProcesses(records: [ProcessRecord(pid: 2002, name: "codex", cwd: "/work/demo-web", startedAt: iso.date(from: startedAt))])
        }
        let root = Fixtures.root.appendingPathComponent("codex/sessions")
        // Session 202 was last active at 10:00:08Z on 2026-01-15.
        let earlier = probe(root, processes: codex(startedAt: "2026-01-15T09:59:00Z")).observe()[0].sessions
        #expect(earlier.session(uuid(202))?.state == .running)
        let later = probe(root, processes: codex(startedAt: "2026-01-16T09:00:00Z")).observe()[0].sessions
        #expect(later.session(uuid(202))?.state == .aborted)
    }

    @Test func mapsSourcesAndSubagents() {
        let sessions = probe(Fixtures.root.appendingPathComponent("codex/sessions"), processes: live).observe()[0].sessions
        #expect(sessions.session(uuid(201))?.entry == .cli)
        #expect(sessions.session(uuid(203))?.entry == .desktop) // `vscode` source, `Codex Desktop` originator
        #expect(sessions.session(uuid(205))?.entry == .hosted)
        let child = sessions.session(uuid(204))
        #expect(child?.isSubagent == true)
        #expect(child?.parentSessionID == uuid(201))
        #expect(child?.entryRaw == "subagent:thread_spawn")
    }

    @Test func recordsUserInputTimeButNoText() {
        let sessions = probe(Fixtures.root.appendingPathComponent("codex/sessions"), processes: live).observe()[0].sessions
        #expect(sessions.session(uuid(201))?.lastUserInputAt != nil)
        let dump = String(describing: sessions)
        #expect(!dump.contains("synthetic prompt"))
        #expect(!dump.contains("synthetic reply"))
        #expect(!dump.contains("synthetic instructions"))
    }

    @Test func corruptRolloutIsSkipped() {
        let result = probe(Fixtures.root.appendingPathComponent("codex/sessions"), processes: live).observe()[0]
        #expect(result.status == .ok)
        #expect(result.sessions.count == 5)
    }

    @Test func readsAppendedLinesIncrementally() throws {
        let copy = try Fixtures.copy("codex/sessions")
        let file = copy.appendingPathComponent("2026/01/15/rollout-2026-01-15T10-01-00-\(uuid(202)).jsonl")
        let probe = probe(copy, processes: live)
        #expect(probe.observe()[0].sessions.session(uuid(202))?.state == .running)

        let complete = #"{"timestamp":"2026-01-15T10:01:30.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1"}}"# + "\n"
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        // A partially written line must not be consumed yet.
        try handle.write(contentsOf: Data(complete.utf8.prefix(40)))
        #expect(probe.observe()[0].sessions.session(uuid(202))?.state == .running)
        try handle.write(contentsOf: Data(complete.utf8.dropFirst(40)))
        try handle.close()
        #expect(probe.observe()[0].sessions.session(uuid(202))?.state == .completed)
    }

    @Test func turnStartIsTheEarliestRecordOfTheTurn() {
        var summary = CodexRolloutProbe.Summary()
        func fold(_ time: String, _ type: String) {
            CodexRolloutProbe.fold(line: Data(#"{"timestamp":"2026-01-15T10:00:\#(time)Z","type":"event_msg","payload":{"type":"\#(type)"}}"#.utf8), into: &summary)
        }
        func at(_ time: String) -> Date? { CodexRolloutProbe.parseTimestamp("2026-01-15T10:00:\(time)Z") }
        fold("05.000", "task_started")
        fold("05.200", "user_message")
        fold("19.000", "task_complete")
        #expect(summary.turnStartedAt == at("05.000"))
        fold("30.000", "user_message")
        fold("30.100", "task_started")
        #expect(summary.turnStartedAt == at("30.000"))
        fold("40.000", "turn_aborted")
        fold("50.000", "task_started")
        #expect(summary.turnStartedAt == at("50.000"))
        // The process is killed: no completion record. A resumed session starts a new turn.
        fold("58.000", "user_message")
        fold("59.500", "task_started")
        #expect(summary.turnStartedAt == at("59.500"))
    }

    @Test func approvalRequestClearsWhenTheTurnMovesOn() {
        var summary = CodexRolloutProbe.Summary()
        CodexRolloutProbe.fold(line: Data(#"{"timestamp":"2026-01-15T10:00:05.000Z","type":"event_msg","payload":{"type":"task_started"}}"#.utf8), into: &summary)
        CodexRolloutProbe.fold(line: Data(#"{"timestamp":"2026-01-15T10:00:06.000Z","type":"event_msg","payload":{"type":"exec_approval_request"}}"#.utf8), into: &summary)
        #expect(CodexRolloutProbe.classify(summary, alive: true) == .waiting)
        CodexRolloutProbe.fold(line: Data(#"{"timestamp":"2026-01-15T10:00:07.000Z","type":"event_msg","payload":{"type":"token_count"}}"#.utf8), into: &summary)
        #expect(CodexRolloutProbe.classify(summary, alive: true) == .waiting)
        CodexRolloutProbe.fold(line: Data(#"{"timestamp":"2026-01-15T10:00:08.000Z","type":"response_item","payload":{"type":"function_call"}}"#.utf8), into: &summary)
        #expect(CodexRolloutProbe.classify(summary, alive: true) == .running)
    }
}
