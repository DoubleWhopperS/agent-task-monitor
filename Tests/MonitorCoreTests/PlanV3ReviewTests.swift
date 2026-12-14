import Foundation
import Testing
@testable import MonitorCore

/// Regressions from the PLAN v3 review: a registry field of the wrong type, the last line of the Codex title
/// index, telling old cards apart after a restart, an id prefix that never grows, and going back to the
/// Antigravity IDE. Synthetic data only; nothing touches a real app, process or link.
@Suite struct PlanV3ReviewTests {
    // MARK: - A wrong type in an optional registry field drops only that field

    @Test(arguments: [",\"name\":42", ",\"nameSource\":42", ",\"hostSessionId\":42"])
    func aWrongTypeInATitleOrLinkFieldKeepsTheTurn(raw: String) throws {
        let registry = try SyntheticClaude()
        let write = { (status: String, seconds: TimeInterval) in
            try registry.write(pid: 1701, status: status, at: seconds, entrypoint: "claude-desktop", cwd: "/work/desktop-notes",
                               name: raw.contains("\"name\"") ? nil : "Synthetic desktop task",
                               hostSessionId: raw.contains("hostSessionId") ? nil : "local_00000000-0000-4000-8000-000000000701",
                               raw: raw)
        }
        let (engine, recorder) = makeEngine([registry.probe(alive: [1701])])
        try write("busy", 1)
        engine.poll(now: syntheticBase.addingTimeInterval(2))
        #expect(engine.snapshot.running.count == 1)
        try write("idle", 13)
        engine.poll(now: syntheticBase.addingTimeInterval(14))
        #expect(engine.snapshot.attention.map(\.reason) == [.completed])
        #expect(recorder.requests.count == 1)
        #expect(engine.snapshot.runtimes.first { $0.runtime == .claudeCode }?.readLimited == false)

        let session = try #require(registry.probe(alive: [1701]).observe()[0].sessions.first)
        #expect(session.title == (raw.contains("\"name\"") ? nil : "Synthetic desktop task"))
        #expect(session.hostSessionID == (raw.contains("hostSessionId") ? nil : "local_00000000-0000-4000-8000-000000000701"))
    }

    // MARK: - The Codex title index: a whole last line counts, a cut one does not

    @Test func aWholeLastLineWithoutANewlineCounts() throws {
        let codex = try SyntheticCodex(id: 940)
        try codex.event("task_started", at: 1)
        let first = "{\"id\":\"\(uuid(940))\",\"thread_name\":\"first\"}\n"
        let second = "{\"id\":\"\(uuid(940))\",\"thread_name\":\"second\"}"
        try Data((first + second).utf8).write(to: codex.index)
        let clock = SharedClock(syntheticBase.addingTimeInterval(2))
        #expect(codex.probe(clock).observe()[0].sessions.first?.title == "second")

        let cut = try SyntheticCodex(id: 941)
        try cut.event("task_started", at: 1)
        try Data(("{\"id\":\"\(uuid(941))\",\"thread_name\":\"first\"}\n{\"id\":\"\(uuid(941))\",\"thread_na").utf8).write(to: cut.index)
        #expect(cut.probe(clock).observe()[0].sessions.first?.title == "first", "a line still being written is skipped")
    }

    // MARK: - Old cards stay apart after a restart

    static let idA = "019b2c5e-7a10-7000-8000-0000000000a1"
    static let idB = "019b2d40-1c22-7000-8000-0000000000b2"

    /// Starts a Codex desktop session `id` in `codex`'s folder at `start` (its turn starts a second later).
    private func startDesktopSession(_ codex: SyntheticCodex, id: String, start: TimeInterval) throws -> URL {
        let file = codex.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T10-00-00-\(id).jsonl")
        try Data((line(start, "session_meta", "{\"id\":\"\(id)\",\"timestamp\":\"\(SyntheticCodex.stamp(start))\","
                       + "\"cwd\":\"/work/desktop-api\",\"originator\":\"Codex Desktop\",\"source\":\"vscode\"}")
                  + line(start + 1, "event_msg", "{\"type\":\"task_started\"}")).utf8).write(to: file)
        return file
    }

    private func line(_ seconds: TimeInterval, _ type: String, _ payload: String) -> String {
        "{\"timestamp\":\"\(SyntheticCodex.stamp(seconds))\",\"type\":\"\(type)\",\"payload\":\(payload)}\n"
    }

    private func complete(_ file: URL, at seconds: TimeInterval) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line(seconds, "event_msg", "{\"type\":\"task_complete\"}").utf8))
    }

    /// Two untitled Codex desktop sessions of the same folder each run 12 s and wait in 「等你处理」; their
    /// rollouts stay. At `hours` (47: inside the read window, 49: beyond it) the app restarts or not.
    @Test(arguments: [(true, 49.0), (false, 49.0), (true, 47.0)])
    func oldCardsOfOneFolderStayApart(restart: Bool, hours: Double) throws {
        let codex = try SyntheticCodex(id: 950, desktop: true)
        try FileManager.default.removeItem(at: codex.file)
        let files = [try startDesktopSession(codex, id: Self.idA, start: 0), try startDesktopSession(codex, id: Self.idB, start: 120)]
        let clock = SharedClock(syntheticBase.addingTimeInterval(122))
        let store = temporaryStore()
        var engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        engine.poll(now: clock.now)
        try complete(files[0], at: 13)
        try complete(files[1], at: 133)
        clock.now = syntheticBase.addingTimeInterval(134)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.count == 2)
        for file in files {
            try FileManager.default.setAttributes([.modificationDate: syntheticBase.addingTimeInterval(134)], ofItemAtPath: file.path)
        }

        clock.now = syntheticBase.addingTimeInterval(hours * 3600)
        if restart { engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store) }
        engine.poll(now: clock.now)
        clock.advance(2)
        engine.poll(now: clock.now)

        #expect(engine.snapshot.attention.count == 2)
        let identities = PanelModel(snapshot: engine.snapshot, now: clock.now, timeZone: TimeZone(identifier: "UTC")!)
            .attention.map(\.identity).sorted()
        #expect(identities == ["1月15日 10:00 开始 · 019b2c", "1月15日 10:02 开始 · 019b2d"], "\(identities)")
        // What tells them apart came from the rollouts again: none of it is on disk.
        for name in try FileManager.default.contentsOfDirectory(atPath: store.directory.path) {
            let text = try String(contentsOf: store.directory.appendingPathComponent(name), encoding: .utf8)
            #expect(!text.contains("019b2c") && !text.contains("019b2d"), "\(name)")
        }
    }

    @Test func labelsAreLookedUpOncePerEntry() throws {
        final class CountingProbe: SessionProbe {
            var lookups = 0
            func observe() -> [ProbeResult] { [] }
            func labels(_ runtime: Runtime, sessionKeys: Set<String>) -> [String: SessionLabel] {
                if !sessionKeys.isEmpty { lookups += 1 }
                return [:]
            }
        }
        let codex = try SyntheticCodex(id: 951, desktop: true)
        try codex.event("task_started", at: 1)
        let clock = SharedClock(syntheticBase.addingTimeInterval(2))
        let store = temporaryStore()
        let first = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        first.poll(now: clock.now)
        try codex.event("task_complete", at: 13)
        clock.now = syntheticBase.addingTimeInterval(14)
        first.poll(now: clock.now)
        #expect(first.snapshot.attention.count == 1)
        let counting = CountingProbe()
        let restarted = MonitorEngine(probes: ProbeSet(probes: [counting]), store: store)
        for _ in 0..<3 { clock.advance(2); restarted.poll(now: clock.now) }
        #expect(counting.lookups == 1)
    }

    // MARK: - The id prefix stays at 6 characters

    @Test func idsThatDifferOnlyAtTheEndAreNumberedNotLengthened() {
        let panel = PanelViewModelTests.panel(PanelViewModelTests.snapshot(running: [
            ("a", .codex, "billing-api", nil, "019b2c5e-7a10-7000-8000-000000000001", 10),
            ("b", .codex, "billing-api", nil, "019b2c5e-7a10-7000-8000-000000000002", 10),
        ]))
        let identities = panel.running.sorted { $0.id < $1.id }.map(\.identity)
        #expect(identities == ["11:50 开始 · 019b2c（1）", "11:50 开始 · 019b2c（2）"], "\(identities)")
        #expect(identities.allSatisfy { !$0.contains("019b2c5") })
    }

    // MARK: - The Antigravity IDE is where its conversations are

    @Test func anAntigravityIDECardGoesBackToTheAntigravityApp() throws {
        let app = ProcessRecord(pid: 3100, name: "Antigravity", cwd: "/", bundleID: HostLocator.antigravityBundleID)
        let processes = StubProcesses(alive: [3100], records: [app])
        let root = try Fixtures.antigravityRoot("cli")
        let (engine, _) = makeEngine([AntigravityProbe(roots: [.init(url: root, entry: .gui, name: "antigravity/ide")],
                                                       processes: processes)])
        engine.poll()
        let card = try #require(engine.snapshot.running.first { $0.runtime == .antigravity })
        let target = try #require(engine.openCard(id: card.id, now: Date()))
        let location = try #require(target.location)
        #expect(location.entry == .gui)
        let locator = HostLocator(processes: processes, application: { $0 == 3100 ? HostApplication(pid: 3100, name: "Antigravity") : nil })
        let desk = JumpBackTests.Desk()
        var opened: [URL] = []
        let outcome = JumpBack.perform(location: location, project: target.project, openSessionLinks: true,
                                       openURL: { opened.append($0); return true },
                                       locate: locator.locate, activate: desk.activate, copy: desk.copy)
        #expect(outcome == .activated("Antigravity"))
        #expect(opened.isEmpty, "no link for Antigravity")
        #expect(engine.snapshot.running.contains { $0.id == card.id }, "a running card stays")

        // Another app with the same name is not the IDE: nothing to bring forward, the place is copied.
        let other = StubProcesses(records: [ProcessRecord(pid: 3200, name: "Antigravity", cwd: "/", bundleID: "com.example.other")])
        #expect(HostLocator(processes: other, application: { HostApplication(pid: $0, name: "Antigravity") }).locate(location) == nil)
    }
}
