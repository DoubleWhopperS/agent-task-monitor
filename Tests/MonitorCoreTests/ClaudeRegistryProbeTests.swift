import Foundation
import Testing
@testable import MonitorCore

@Suite struct ClaudeRegistryProbeTests {
    let processes = StubProcesses(alive: [1001, 1002, 1003, 1004, 1007])

    func observe() -> ProbeResult {
        ClaudeRegistryProbe(root: Fixtures.root.appendingPathComponent("claude/sessions"), processes: processes).observe()[0]
    }

    @Test func derivesStateFromStatusAndLiveness() {
        let sessions = observe().sessions
        #expect(sessions.session(uuid(101))?.state == .running)
        #expect(sessions.session(uuid(102))?.state == .idle)       // status written right after start
        #expect(sessions.session(uuid(103))?.state == .completed)  // idle, changed a minute after start
        #expect(sessions.session(uuid(104))?.state == .waiting)
        #expect(sessions.session(uuid(105))?.state == .aborted)    // busy but the process is gone
        #expect(sessions.session(uuid(106))?.state == .ended)      // idle and the process is gone
        #expect(sessions.session(uuid(107))?.state == .unknown)    // no status yet
    }

    @Test func processGoneWhileWaitingIsAborted() {
        let probe = ClaudeRegistryProbe(root: Fixtures.root.appendingPathComponent("claude/sessions"), processes: StubProcesses(alive: []))
        #expect(probe.observe()[0].sessions.session(uuid(104))?.state == .aborted)
    }

    @Test func nonPositivePidsAreNeverAlive() {
        #expect(!LiveProcessTable().isAlive(pid: 0))
        #expect(!LiveProcessTable().isAlive(pid: -1))
    }

    @Test func mapsEntrypoints() {
        let sessions = observe().sessions
        #expect(sessions.session(uuid(101))?.entry == .cli)
        #expect(sessions.session(uuid(103))?.entry == .desktop) // PLAN v3 C3: the desktop app is its own entry
        #expect(sessions.session(uuid(105))?.entry == .hosted)
    }

    /// `1008.json` is corrupt: the other sessions are still read, and the source says it is read-limited.
    @Test func corruptFileIsReadLimitedAndForeignFilesAreSkipped() {
        let result = observe()
        #expect(result.status == .readLimited("1 of 8 registry files not recognised"))
        #expect(result.sessions.count == 7)
        #expect(result.sessions.allSatisfy { $0.sessionID != "ignored" })
    }

    @Test func missingRootMeansNotInstalled() {
        let probe = ClaudeRegistryProbe(root: URL(fileURLWithPath: "/nonexistent/atm-tests"), processes: processes)
        #expect(probe.observe()[0].status == .notInstalled)
    }

    @Test func reusedPidIsNotTheRecordedProcess() {
        var stub = processes
        stub.startTimes[1001] = Date(timeIntervalSince1970: 1_768_471_200 + 3600) // an hour after procStart (UTC)
        let probe = ClaudeRegistryProbe(root: Fixtures.root.appendingPathComponent("claude/sessions"), processes: stub)
        #expect(probe.observe()[0].sessions.session(uuid(101))?.state == .aborted)
    }

    @Test func remembersWhenTheTurnStarted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atm-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func write(_ status: String, at ms: Int) throws {
            let record = #"{"pid":4242,"sessionId":"\#(uuid(401))","cwd":"/work/demo","startedAt":1768471200000,"status":"\#(status)","statusUpdatedAt":\#(ms)}"#
            try Data(record.utf8).write(to: root.appendingPathComponent("4242.json"))
        }
        let probe = ClaudeRegistryProbe(root: root, processes: StubProcesses(alive: [4242]))
        func observe() -> SessionObservation? { probe.observe()[0].sessions.session(uuid(401)) }
        let busy = Date(timeIntervalSince1970: 1_768_471_210)

        try write("busy", at: 1_768_471_210_000)
        #expect(observe()?.turnStartedAt == busy)
        try write("waiting", at: 1_768_471_215_000)   // a permission prompt does not start a new turn
        #expect(observe()?.turnStartedAt == busy)
        try write("idle", at: 1_768_471_223_500)
        let done = try #require(observe())
        #expect(done.state == .completed)
        #expect(done.turnStartedAt == busy)
        #expect(turnSeconds(done) == 13.5)
        try write("busy", at: 1_768_471_300_000)       // next turn
        #expect(observe()?.turnStartedAt == Date(timeIntervalSince1970: 1_768_471_300))
    }

    /// A registry directory with one live session whose status can be rewritten between polls.
    struct Registry {
        let root: URL
        let probe: ClaudeRegistryProbe
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("atm-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            probe = ClaudeRegistryProbe(root: root, processes: StubProcesses(alive: [4242]))
        }
        func write(_ status: String, at seconds: Int) throws {
            let record = #"{"pid":4242,"sessionId":"\#(uuid(402))","cwd":"/work/demo","startedAt":1768471200000,"status":"\#(status)","statusUpdatedAt":\#(seconds)000}"#
            try Data(record.utf8).write(to: root.appendingPathComponent("4242.json"))
        }
        func observe() -> SessionObservation? { probe.observe()[0].sessions.session(uuid(402)) }
    }

    @Test func aTurnBetweenTwoPollsHasNoStart() throws {
        let registry = try Registry()
        try registry.write("busy", at: 1_768_471_210)
        _ = registry.observe()
        try registry.write("idle", at: 1_768_471_230)
        #expect(registry.observe()?.turnStartedAt == Date(timeIntervalSince1970: 1_768_471_210))
        try registry.write("idle", at: 1_768_471_500) // a short turn went busy and idle between polls
        let next = try #require(registry.observe())
        #expect(next.turnStartedAt == nil)
        #expect(turnSeconds(next) == nil)
    }

    @Test func aTurnFirstSeenAtAPermissionPromptHasNoStart() throws {
        let registry = try Registry()
        try registry.write("waiting", at: 1_768_471_250)
        #expect(registry.observe()?.turnStartedAt == nil)
        try registry.write("busy", at: 1_768_471_255)
        #expect(registry.observe()?.turnStartedAt == nil)
        try registry.write("idle", at: 1_768_471_260)
        #expect(registry.observe().flatMap(turnSeconds) == nil)
    }

    @Test func aFailedReadKeepsTheTurnStart() throws {
        let registry = try Registry()
        try registry.write("busy", at: 1_768_471_210)
        _ = registry.observe()
        try Data("{\"pid\":42".utf8).write(to: registry.root.appendingPathComponent("4242.json")) // caught mid-write
        _ = registry.probe.observe()
        try registry.write("waiting", at: 1_768_471_225)
        #expect(registry.observe()?.turnStartedAt == Date(timeIntervalSince1970: 1_768_471_210))
    }

    @Test func procStartIsAcceptedInUTC() {
        var stub = processes
        stub.startTimes[1001] = Date(timeIntervalSince1970: 1_768_471_200) // Thu Jan 15 10:00:00 2026 UTC
        let probe = ClaudeRegistryProbe(root: Fixtures.root.appendingPathComponent("claude/sessions"), processes: stub)
        #expect(probe.observe()[0].sessions.session(uuid(101))?.state == .running)
    }
}
