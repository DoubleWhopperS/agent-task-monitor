import Foundation
import Testing
@testable import MonitorCore

/// AC10: one runtime's missing or broken data source does not change what the others report, and the
/// status page uses only its five values.
@Suite struct AdapterIsolationTests {
    let claudeProcesses = StubProcesses(alive: [1001, 1002, 1003, 1004, 1007])

    /// The fixture registry without its corrupt file, so the baseline reads every runtime normally.
    private func cleanClaudeRoot() throws -> URL {
        let root = try Fixtures.copy("claude/sessions")
        try FileManager.default.removeItem(at: root.appendingPathComponent("1008.json"))
        return root
    }

    private func probes(claude: URL? = nil, antigravity: URL? = nil) throws -> ProbeSet {
        ProbeSet(probes: [
            ClaudeRegistryProbe(root: try claude ?? cleanClaudeRoot(), processes: claudeProcesses),
            CodexRolloutProbe(root: Fixtures.root.appendingPathComponent("codex/sessions"), maxAge: .infinity, processes: StubProcesses()),
            AntigravityProbe(roots: [.init(url: try antigravity ?? Fixtures.antigravityRoot("cli"), entry: .cli, name: "antigravity/cli")],
                             processes: StubProcesses()),
        ])
    }

    private func statuses(_ set: ProbeSet) -> [Runtime: RuntimeStatus] {
        let engine = MonitorEngine(probes: set, store: nil)
        engine.poll(now: TestClock().now)
        return Dictionary(uniqueKeysWithValues: engine.snapshot.runtimes.map { ($0.runtime, $0) })
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("atm-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func baselineReadsEveryRuntime() throws {
        let all = statuses(try probes())
        #expect(all[.claudeCode]?.connection == .connected)
        #expect(all[.codex]?.connection == .connected)
        #expect(all[.antigravity]?.connection == .basicOnly)
        #expect(all.values.allSatisfy { !$0.readLimited && $0.sessions > 0 })
    }

    @Test func missingRootIsNotInstalledAndOthersUnchanged() throws {
        let baseline = statuses(try probes())
        let missing = statuses(try probes(claude: URL(fileURLWithPath: "/nonexistent/atm-tests/sessions")))
        #expect(missing[.claudeCode]?.connection == .notInstalled)
        #expect(missing[.claudeCode]?.connection.label == "未检测到安装")
        #expect(missing[.claudeCode]?.sessions == 0)
        #expect(missing[.codex] == baseline[.codex])
        #expect(missing[.antigravity] == baseline[.antigravity])
    }

    @Test func corruptRegistryIsReadLimitedAndOthersUnchanged() throws {
        let baseline = statuses(try probes())
        let broken = try temporaryDirectory()
        try Data("{ not json".utf8).write(to: broken.appendingPathComponent("4242.json"))
        try Data([0xff, 0x00, 0x13]).write(to: broken.appendingPathComponent("4243.json"))
        let result = statuses(try probes(claude: broken))
        #expect(result[.claudeCode]?.readLimited == true)
        #expect(result[.claudeCode]?.sessions == 0)
        #expect(result[.codex] == baseline[.codex])
        #expect(result[.antigravity] == baseline[.antigravity])
    }

    @Test func corruptAntigravityDatabaseIsReadLimitedAndOthersUnchanged() throws {
        let baseline = statuses(try probes())
        let broken = try temporaryDirectory()
        try Data(repeating: 0x5a, count: 4096).write(to: broken.appendingPathComponent("conversation_summaries.db"))
        let result = statuses(try probes(antigravity: broken))
        #expect(result[.antigravity]?.readLimited == true)
        #expect(result[.antigravity]?.connection == .basicOnly)
        #expect(result[.claudeCode] == baseline[.claudeCode])
        #expect(result[.codex] == baseline[.codex])
    }

    @Test func brokenSourceDoesNotTouchOtherRuntimesSessions() throws {
        let baseline = MonitorEngine(probes: try probes(), store: nil)
        baseline.poll(now: TestClock().now)
        let broken = try temporaryDirectory()
        try Data("{".utf8).write(to: broken.appendingPathComponent("4242.json"))
        let engine = MonitorEngine(probes: try probes(claude: broken), store: nil)
        engine.poll(now: TestClock().now)
        let others = { (snapshot: MonitorSnapshot) in snapshot.running.filter { $0.runtime != .claudeCode } }
        #expect(others(engine.snapshot) == others(baseline.snapshot))
    }

    @Test func statusValuesAreTheFiveAllowedOnes() {
        #expect(ConnectionStatus.allCases.map(\.label) == ["已连接", "未检测到安装", "需授权配置", "仅基础监测", "暂不支持"])
        #expect(MonitorEngine.statuses([]).allSatisfy { $0.connection == .unsupported })
    }

    @Test func everyRuntimeSaysWhetherWaitingCanBeDetected() throws {
        let all = statuses(try probes())
        #expect(all[.claudeCode]?.waiting == .yes)
        #expect(all[.codex]?.waiting == .no)
        #expect(all[.antigravity]?.waiting == .unverified)
        #expect(all.values.allSatisfy { $0.waiting.label.contains("等待确认") })
        #expect(all[.antigravity]?.note.contains("不进入「等你处理」") == true)
    }

    // MARK: - Partly corrupt registry (review of cfb55e8, item 4)

    /// Two Claude CLI sessions waiting for the user, both in 「等你处理」.
    private func twoWaitingClaudeSessions() throws -> (SyntheticClaude, SharedClock, MonitorEngine) {
        let claude = try SyntheticClaude()
        try claude.write(pid: 5001, status: "waiting", at: 30)
        try claude.write(pid: 5002, status: "waiting", at: 40)
        let clock = SharedClock(syntheticBase.addingTimeInterval(60))
        let (engine, _) = makeEngine([claude.probe(alive: [5001, 5002])])
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.count == 2)
        return (claude, clock, engine)
    }

    @Test func oneCorruptRegistryFileIsReadLimitedAndKeepsItsEntry() throws {
        let (claude, clock, engine) = try twoWaitingClaudeSessions()
        try claude.corrupt(pid: 5002)
        for _ in 0..<3 {
            clock.advance(2)
            engine.poll(now: clock.now)
        }
        let status = engine.snapshot.runtimes.first { $0.runtime == .claudeCode }
        #expect(status?.readLimited == true)
        #expect(status?.sessions == 1, "the readable session is still read")
        #expect(engine.snapshot.attention.count == 2)
        #expect(engine.snapshot.handled.isEmpty)
        try claude.write(pid: 5002, status: "waiting", at: 40) // readable again, same prompt
        clock.advance(2)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.runtimes.first { $0.runtime == .claudeCode }?.readLimited == false)
        #expect(engine.snapshot.attention.count == 2)
    }

    @Test func removedRegistryFileStillClosesItsSession() throws {
        let (claude, clock, engine) = try twoWaitingClaudeSessions()
        try claude.remove(pid: 5002) // the process exited and took its file with it
        for _ in 0..<2 {
            clock.advance(2)
            engine.poll(now: clock.now)
        }
        #expect(engine.snapshot.runtimes.first { $0.runtime == .claudeCode }?.readLimited == false)
        #expect(engine.snapshot.attention.count == 1)
        #expect(engine.snapshot.handled.first?.handledBy == .sessionClosed)
    }

    @Test func lastingCorruptFileDoesNotStopOtherSessionsFromClosing() throws {
        let (claude, clock, engine) = try twoWaitingClaudeSessions()
        try claude.corrupt(pid: 5002) // e.g. cut short by a crash, and left there
        clock.advance(2)
        engine.poll(now: clock.now)
        try claude.remove(pid: 5001) // the other session exits
        for _ in 0..<2 {
            clock.advance(2)
            engine.poll(now: clock.now)
        }
        #expect(engine.snapshot.runtimes.first { $0.runtime == .claudeCode }?.readLimited == true)
        #expect(engine.snapshot.handled.map(\.handledBy) == [.sessionClosed], "5001 closed")
        #expect(engine.snapshot.attention.count == 1, "5002 kept: its file cannot be read")
    }

    @Test func fileUnreadableSinceStartKeepsEveryEntryAfterRestart() throws {
        let claude = try SyntheticClaude()
        try claude.write(pid: 5001, status: "waiting", at: 30)
        try claude.write(pid: 5002, status: "waiting", at: 40)
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let clock = SharedClock(syntheticBase.addingTimeInterval(60))
        let first = MonitorEngine(probes: ProbeSet(probes: [claude.probe(alive: [5001, 5002])]), store: store)
        first.poll(now: clock.now)
        #expect(first.snapshot.attention.count == 2)
        // The app restarts; one file is already unreadable, so the new probe never learns whose it is.
        try claude.corrupt(pid: 5002)
        try claude.remove(pid: 5001)
        let second = MonitorEngine(probes: ProbeSet(probes: [claude.probe(alive: [5001, 5002])]), store: store)
        for _ in 0..<3 {
            clock.advance(2)
            second.poll(now: clock.now)
        }
        #expect(second.snapshot.attention.count == 2, "it cannot tell which session it missed, so it closes none")
        #expect(second.snapshot.handled.isEmpty)
    }
}
