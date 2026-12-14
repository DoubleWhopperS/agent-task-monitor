import Foundation
import Testing
@testable import MonitorCore

@Suite struct AntigravityProbeTests {
    func probe(processes: StubProcesses = StubProcesses(), now: Date = Date(timeIntervalSince1970: 1_768_471_235)) throws -> AntigravityProbe {
        AntigravityProbe(
            roots: [
                .init(url: try Fixtures.antigravityRoot("cli"), entry: .cli, name: "antigravity/cli"),
                .init(url: try Fixtures.antigravityRoot("ide"), entry: .gui, name: "antigravity/ide"),
            ],
            processes: processes,
            now: { now }
        )
    }

    @Test func derivesStateFromStatusColumns() throws {
        let results = try probe().observe()
        let cli = results[0].sessions
        #expect(cli.session(uuid(301))?.state == .running)
        #expect(cli.session(uuid(302))?.state == .completed)
        #expect(cli.session(uuid(303))?.state == .idle)
        #expect(cli.session(uuid(304))?.state == .aborted)
        let ide = results[1].sessions
        #expect(ide.session(uuid(306))?.state == .running)
        #expect(ide.session(uuid(307))?.state == .unknown)
    }

    @Test func ideMirrorOfCliConversationIsHidden() throws {
        let results = try probe().observe()
        #expect(results[0].sessions.session(uuid(302)) != nil)
        #expect(results[1].sessions.session(uuid(302)) == nil)
        #expect(results[1].sessions.count == 2)
    }

    @Test func subagentKeepsItsParent() throws {
        let child = try probe().observe()[0].sessions.session(uuid(305))
        #expect(child?.isSubagent == true)
        #expect(child?.parentSessionID == uuid(301))
    }

    @Test func presenceLockMarksTheConversationAlive() throws {
        let cliRoot = try Fixtures.antigravityRoot("cli")
        let held = canonicalPath(cliRoot.appendingPathComponent("presence").path) + "/\(uuid(301)).lock"
        let probe = AntigravityProbe(
            roots: [.init(url: cliRoot, entry: .cli, name: "antigravity/cli")],
            processes: StubProcesses(openFiles: [held]),
            now: { Date(timeIntervalSince1970: 1_768_471_300) }
        )
        let sessions = probe.observe()[0].sessions
        #expect(sessions.session(uuid(301))?.processAlive == true)
        #expect(sessions.session(uuid(301))?.state == .running)
    }

    @Test func unheldRunningCliConversationIsAbortedOnlyAfterGrace() throws {
        // Fixture 301 was last modified at 10:00:30Z; nobody holds its presence lock.
        let fresh = try probe(now: Date(timeIntervalSince1970: 1_768_471_235)).observe()[0].sessions
        #expect(fresh.session(uuid(301))?.state == .running)
        let stale = try probe(now: Date(timeIntervalSince1970: 1_768_471_260)).observe()[0].sessions
        #expect(stale.session(uuid(301))?.state == .aborted)
    }

    @Test func parsesTimestampsWithAnyFraction() {
        let a = AntigravityProbe.parseDate("2026-01-15 18:00:30.123456+08:00")
        let b = AntigravityProbe.parseDate("2026-01-15 18:00:05.5+08:00")
        let c = AntigravityProbe.parseDate("2026-01-15 18:02:00+08:00")
        #expect(abs((a?.timeIntervalSince1970 ?? 0) - 1_768_471_230.123456) < 0.001)
        #expect(abs((b?.timeIntervalSince1970 ?? 0) - 1_768_471_205.5) < 0.001)
        #expect(c?.timeIntervalSince1970 == 1_768_471_320)
    }

    @Test func readsWALDatabaseAfterTheWriterClosed() throws {
        // The writer has closed (WAL checkpointed); its -wal/-shm files are gone, as on a real machine
        // after the runtime exits. A plain `mode=ro` connection cannot open this state.
        let root = try Fixtures.antigravityRoot("cli", wal: true)
        let db = root.appendingPathComponent("conversation_summaries.db").path
        try? FileManager.default.removeItem(atPath: db + "-wal")
        try? FileManager.default.removeItem(atPath: db + "-shm")
        let result = AntigravityProbe(roots: [.init(url: root, entry: .cli, name: "antigravity/cli")], processes: StubProcesses()).observe()[0]
        #expect(result.status == .ok)
        #expect(result.sessions.count == 5)
        #expect(!FileManager.default.fileExists(atPath: db + "-shm")) // the reader created nothing
    }

    @Test func missingDatabaseMeansNotInstalled() {
        let probe = AntigravityProbe(roots: [.init(url: URL(fileURLWithPath: "/nonexistent/atm-tests"), entry: .cli, name: "antigravity/cli")])
        #expect(probe.observe()[0].status == .notInstalled)
    }
}
