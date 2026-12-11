import Foundation
import Testing
@testable import MonitorCore

@Suite struct SnapshotRedactionTests {
    func fixtureProbes() throws -> ProbeSet {
        ProbeSet(probes: [
            ClaudeRegistryProbe(root: Fixtures.root.appendingPathComponent("claude/sessions"), processes: StubProcesses(alive: [1001, 1002, 1003, 1004])),
            CodexRolloutProbe(root: Fixtures.root.appendingPathComponent("codex/sessions"), maxAge: .infinity, processes: StubProcesses()),
            AntigravityProbe(roots: [
                .init(url: try Fixtures.antigravityRoot("cli"), entry: .cli, name: "antigravity/cli"),
                .init(url: try Fixtures.antigravityRoot("ide"), entry: .gui, name: "antigravity/ide"),
            ], processes: StubProcesses()),
        ])
    }

    func json(_ report: SnapshotReport) throws -> String {
        String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
    }

    @Test func outputCarriesNoIdsPathsOrText() throws {
        let text = try json(try fixtureProbes().snapshot(redactor: Redactor()))
        #expect(text.range(of: "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", options: .regularExpression) == nil)
        #expect(!text.contains("/work/"))
        #expect(!text.contains("work\\/"))
        #expect(!text.contains("Synthetic"))
        #expect(!text.contains("synthetic"))
    }

    @Test func aliasesAreStableWithinOneRedactor() throws {
        let probes = try fixtureProbes()
        let redactor = Redactor()
        let first = probes.snapshot(redactor: redactor).sessions.map { "\($0.runtime)|\($0.alias)|\($0.state)" }
        let second = probes.snapshot(redactor: redactor).sessions.map { "\($0.runtime)|\($0.alias)|\($0.state)" }
        #expect(first == second)
        #expect(Set(first).count == first.count)
    }

    @Test func childPointsAtParentAlias() throws {
        let sessions = try fixtureProbes().snapshot(redactor: Redactor()).sessions
        let child = sessions.first { $0.runtime == "codex" && $0.subagent }
        let parent = sessions.first { $0.runtime == "codex" && $0.alias == child?.parent }
        #expect(child != nil)
        #expect(parent?.subagent == false)
    }

    @Test func matchCWDKeepsOnlySessionsInsideTheDirectory() throws {
        let report = try fixtureProbes().snapshot(matchCWD: "/work/demo-site", redactor: Redactor())
        #expect(report.sessions.count == 2)
        #expect(report.sessions.allSatisfy { $0.source == "antigravity/ide" })
    }

    @Test func scrubRejectsFreeText() {
        #expect(Redactor.scrub("CASCADE_RUN_STATUS_IDLE") == "CASCADE_RUN_STATUS_IDLE")
        #expect(Redactor.scrub("subagent:thread_spawn") == "subagent:thread_spawn")
        #expect(Redactor.scrub("a title with spaces") == "<redacted>")
        #expect(Redactor.scrub("/work/demo-api") == "<redacted>")
        #expect(Redactor.scrub(uuid(1)) == "<uuid>")
    }
}
