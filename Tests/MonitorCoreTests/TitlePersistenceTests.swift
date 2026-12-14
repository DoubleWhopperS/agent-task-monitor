import Foundation
import Testing
@testable import MonitorCore

/// AC21 (PLAN v3 C1): titles stay in memory. After titled synthetic sessions have run, entered 「等你处理」 and
/// been notified and reminded, no file in the app's state directory holds a title or a full session id; the
/// probe commands print a title's length only.
@Suite struct TitlePersistenceTests {
    static let claudeTitle = "Synthetic desktop task"
    static let codexTitle = "Synthetic codex thread"
    static let hostSessionID = "local_00000000-0000-4000-8000-000000000999"

    /// Runs a Claude desktop session and a Codex desktop session with titles through a completed turn, a reminder,
    /// a restart and a new running turn, with the app's state in `directory`. Returns the requests sent.
    static func run(stateDirectory directory: URL) throws -> (requests: [NotificationRequest], labels: [String: SessionLabel]) {
        let claude = try SyntheticClaude()
        let codex = try SyntheticCodex(id: 920, cwd: "/work/codex-app", desktop: true)
        try codex.name(920, codexTitle)
        let clock = SharedClock(syntheticBase.addingTimeInterval(2))
        func write(_ status: String, at seconds: TimeInterval) throws {
            try claude.write(pid: 801, status: status, at: seconds, entrypoint: "claude-desktop", cwd: "/work/claude-app",
                             name: claudeTitle, hostSessionId: hostSessionID)
        }
        let recorder = NotificationRecorder()
        func engine() -> MonitorEngine {
            MonitorEngine(probes: ProbeSet(probes: [claude.probe(alive: [801]), codex.probe(clock)]), store: StateStore(directory: directory),
                          notify: { recorder.record($0) })
        }
        var monitor = engine()
        try write("busy", at: 1)
        try codex.event("task_started", at: 1)
        monitor.poll(now: clock.now)
        try write("idle", at: 13)
        try codex.event("task_complete", at: 13)
        clock.advance(12)
        monitor.poll(now: clock.now)
        clock.advance(15 * 60 + 1)
        monitor.poll(now: clock.now)
        let labels = monitor.snapshot.labels
        // Restart, and a new turn in the Claude session (a running card with its title).
        monitor = engine()
        try write("busy", at: 16 * 60)
        clock.advance(10)
        monitor.poll(now: clock.now)
        #expect(monitor.snapshot.running.count == 1)
        return (recorder.requests, labels)
    }

    @Test func noFileInTheStateDirectoryHoldsATitleOrASessionID() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atm-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (requests, labels) = try Self.run(stateDirectory: directory)
        // The titles were there to leak: on the cards and in the notifications.
        #expect(Set(labels.values.compactMap(\.title)) == [Self.claudeTitle, Self.codexTitle])
        #expect(requests.filter { $0.kind == .first }.count == 2)
        #expect(requests.filter { $0.kind == .reminder }.count == 2)
        #expect(requests.allSatisfy { $0.title == Self.claudeTitle || $0.title == Self.codexTitle })

        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(Set(files).isSubset(of: ["ledger.json", "notifications.jsonl", "preferences.json", "state.json"]), "\(files)")
        #expect(files.contains("ledger.json") && files.contains("notifications.jsonl") && files.contains("state.json"))
        let secrets = [Self.claudeTitle, Self.codexTitle, Self.hostSessionID, uuid(801), uuid(920),
                       String(uuid(801).filter { $0 != "-" }.prefix(6))]
        for file in files {
            let text = try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
            for secret in secrets {
                #expect(!text.contains(secret), "\(file) holds \(secret)")
            }
            #expect(!text.lowercased().contains("synthetic"), "\(file)")
        }
    }

    /// `snapshot`, `survey` and `watch` on the fixtures (whose sessions have titles), and `dump-state` on a state
    /// directory written with titles: no title text, only `titleLength`.
    @Test func probeCommandsPrintTheLengthOnly() throws {
        #expect(FileManager.default.isExecutableFile(atPath: ProbeReadOnlyTests.executable.path), "atm-probe must be built before the tests")
        let tree = try ProbeReadOnlyTests.dataTree()
        defer { try? FileManager.default.removeItem(at: tree) }
        let roots = ProbeReadOnlyTests.rootOptions(tree)
        let state = tree.appendingPathComponent("titled-state")
        _ = try Self.run(stateDirectory: state)
        let titles = ["Synthetic terminal title", "Synthetic desktop title", "Synthetic renamed thread", "Synthetic desktop thread",
                      "Synthetic first name", "Synthetic title", Self.claudeTitle, Self.codexTitle]
        let commands: [[String]] = [
            ["snapshot"] + roots, ["snapshot", "--json"] + roots, ["survey", "--json"] + roots,
            ["watch", "--interval", "0.2", "--duration", "1"] + roots,
            ["dump-state", "--state-dir", state.path], ["dump-state", "--json", "--state-dir", state.path],
        ]
        for command in commands {
            let result = try ProbeReadOnlyTests.run(command)
            #expect(result.status == 0, "\(command)")
            let text = String(decoding: result.output, as: UTF8.self)
            #expect(!text.isEmpty, "\(command)")
            for title in titles { #expect(!text.contains(title), "\(command) printed a title") }
            #expect(!text.lowercased().contains("synthetic"), "\(command)")
        }
        let report = try JSONDecoder().decode(SnapshotReport.self, from: ProbeReadOnlyTests.run(["snapshot", "--json"] + roots).output)
        let lengths = Set(report.sessions.compactMap(\.titleLength))
        #expect(lengths.isSuperset(of: ["Synthetic terminal title".count, "Synthetic desktop title".count, "Synthetic renamed thread".count]))
        #expect(report.sessions.contains { $0.titleLength == nil }, "sessions without a title print none")
        let text = String(decoding: try ProbeReadOnlyTests.run(["snapshot"] + roots).output, as: UTF8.self)
        #expect(text.contains("title=\("Synthetic desktop title".count)chars"))
    }
}
