import Foundation
import SQLite3
import Testing
@testable import MonitorCore

/// AC19 (PLAN v3 C1): where each runtime's session title comes from, and that a missing or broken title source
/// leaves the cards, and the other runtimes, as they were. Synthetic data only.
@Suite struct SessionTitleTests {
    // MARK: - Claude Code: the registry's `name`

    @Test func theRegistryNameIsTheTitleUnlessItIsDerivedOrEmpty() {
        let processes = StubProcesses(alive: [1001, 1002, 1003, 1004])
        let sessions = ClaudeRegistryProbe(root: Fixtures.root.appendingPathComponent("claude/sessions"), processes: processes)
            .observe()[0].sessions
        #expect(sessions.session(uuid(101))?.title == "Synthetic terminal title", "nameSource=user")
        #expect(sessions.session(uuid(103))?.title == "Synthetic desktop title", "the desktop app writes no nameSource")
        #expect(sessions.session(uuid(102))?.title == nil, "nameSource=derived: the folder name and a number")
        #expect(sessions.session(uuid(104))?.title == nil, "empty name")
        #expect(sessions.session(uuid(103))?.hostSessionID == "local_00000000-0000-4000-8000-000000000193")
        #expect(sessions.session(uuid(101))?.hostSessionID == nil)
    }

    @Test func aDesktopSessionsTitleIsOnItsCard() throws {
        let claude = try SyntheticClaude()
        try claude.write(pid: 501, status: "busy", at: 1, entrypoint: "claude-desktop", name: "Synthetic desktop task")
        let (engine, _) = makeEngine([claude.probe(alive: [501])])
        engine.poll(now: syntheticBase.addingTimeInterval(2))
        let card = try #require(PanelModel(snapshot: engine.snapshot, now: syntheticBase.addingTimeInterval(2)).running.first)
        #expect(card.title == "Synthetic desktop task")
        #expect(card.source == "Claude Code · 桌面端")
        #expect(card.identity.isEmpty)

        try claude.write(pid: 501, status: "idle", at: 13, entrypoint: "claude-desktop", name: "Synthetic desktop task")
        engine.poll(now: syntheticBase.addingTimeInterval(14))
        let entry = try #require(PanelModel(snapshot: engine.snapshot, now: syntheticBase.addingTimeInterval(14)).attention.first)
        #expect(entry.title == "Synthetic desktop task")
    }

    @Test func aRenamedSessionShowsItsNewTitle() throws {
        let claude = try SyntheticClaude()
        try claude.write(pid: 502, status: "busy", at: 1, entrypoint: "claude-desktop", name: "Synthetic first title")
        let (engine, _) = makeEngine([claude.probe(alive: [502])])
        engine.poll(now: syntheticBase.addingTimeInterval(2))
        try claude.write(pid: 502, status: "busy", at: 1, entrypoint: "claude-desktop", name: "Synthetic second title", nameSource: "user")
        engine.poll(now: syntheticBase.addingTimeInterval(4))
        #expect(PanelModel(snapshot: engine.snapshot, now: syntheticBase.addingTimeInterval(4)).running.first?.title == "Synthetic second title")
    }

    // MARK: - Codex: `thread_name` in session_index.jsonl

    @Test func codexTakesTheLastIndexLineOfTheSession() {
        let sessions = CodexRolloutProbe(root: Fixtures.root.appendingPathComponent("codex/sessions"), maxAge: .infinity,
                                         processes: StubProcesses()).observe()[0].sessions
        #expect(sessions.session(uuid(201))?.title == "Synthetic renamed thread", "two lines for 201: the later one wins")
        #expect(sessions.session(uuid(203))?.title == "Synthetic desktop thread")
        #expect(sessions.session(uuid(202))?.title == nil, "not in the index")
        #expect(sessions.session(uuid(205))?.title == nil, "`codex exec` runs are not in the index")
    }

    @Test func indexLinesParseOneByOne() {
        let lines = """
        {"id":"a","thread_name":"First","updated_at":"x"}
        {"id":"b","thread_name":"Second"}
        {broken
        {"id":"a","thread_name":"Renamed"}
        {"id":"b","thread_name":""}
        {"id":"c","thread_name":"Not yet complete"
        """
        #expect(CodexRolloutProbe.titles(fromIndex: Data(lines.utf8)) == ["a": "Renamed"],
                "the later line wins, an empty name removes the title, a line without its newline waits")
    }

    @Test func aNewIndexLineIsPickedUpAtTheNextPoll() throws {
        let codex = try SyntheticCodex(id: 910, desktop: true)
        try codex.event("task_started", at: 1)
        let clock = SharedClock(syntheticBase.addingTimeInterval(2))
        let probe = codex.probe(clock)
        #expect(probe.observe()[0].sessions.first?.title == nil)
        try codex.name(910, "Synthetic named later")
        #expect(probe.observe()[0].sessions.first?.title == "Synthetic named later")
    }

    @Test func aMissingOrBrokenIndexLeavesTheSessionsAsTheyWere() throws {
        let codex = try SyntheticCodex(id: 911)
        try codex.event("task_started", at: 1)
        let clock = SharedClock(syntheticBase.addingTimeInterval(2))
        let missing = codex.probe(clock).observe()[0]
        #expect(missing.status == .ok)
        #expect(missing.sessions.map(\.state) == [.running])
        #expect(missing.sessions.first?.title == nil)

        try Data([0xFF, 0xFE, 0x00, 0x7B, 0x0A]).write(to: codex.index)
        let broken = codex.probe(clock).observe()[0]
        #expect(broken.status == .ok)
        #expect(broken.sessions.map(\.state) == [.running])
        #expect(broken.sessions.first?.title == nil)

        try FileManager.default.createDirectory(at: codex.index.appendingPathExtension("d"), withIntermediateDirectories: true)
        let unreadable = CodexRolloutProbe(root: codex.root, index: codex.index.appendingPathExtension("d"), processes: codex.processes,
                                           now: { clock.now }).observe()[0]
        #expect(unreadable.status == .ok && unreadable.sessions.count == 1, "an index that cannot be read as a file")
    }

    // MARK: - Antigravity: the `title` column

    @Test func antigravityTakesTheTitleColumn() throws {
        let root = try Fixtures.antigravityRoot("cli")
        let sessions = AntigravityProbe(roots: [.init(url: root, entry: .cli, name: "antigravity/cli")], processes: StubProcesses())
            .observe()[0].sessions
        #expect(sessions.session(uuid(301))?.title == "Synthetic title")
        #expect(sessions.session(uuid(303))?.title == nil, "an empty title")
        #expect(AntigravityProbe.selectedColumns.contains("title"))
        #expect(!AntigravityProbe.selectedColumns.contains("preview"))
    }

    @Test func aDatabaseWithoutATitleColumnIsStillRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atm-tests-\(UUID().uuidString)/cli")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open(dir.appendingPathComponent("conversation_summaries.db").path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, status TEXT, last_modified_time datetime, workspace_uris TEXT);
        INSERT INTO conversation_summaries VALUES ('\(uuid(320))', 'CASCADE_RUN_STATUS_RUNNING', '2026-01-15 18:00:30+08:00', '["file:///work/demo-api"]');
        """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let result = AntigravityProbe(roots: [.init(url: dir, entry: .cli, name: "antigravity/cli")], processes: StubProcesses()).observe()[0]
        #expect(result.status == .ok)
        #expect(result.sessions.map(\.sessionID) == [uuid(320)])
        #expect(result.sessions.first?.title == nil)
    }

    // MARK: - One runtime's broken source does not touch another's titles

    @Test func aBrokenRegistryLeavesCodexTitlesAlone() throws {
        let claude = try SyntheticClaude()
        try claude.corrupt(pid: 601)
        let codex = try SyntheticCodex(id: 912, desktop: true)
        try codex.event("task_started", at: 1)
        try codex.name(912, "Synthetic codex task")
        let clock = SharedClock(syntheticBase.addingTimeInterval(2))
        let (engine, _) = makeEngine([claude.probe(alive: []), codex.probe(clock)])
        engine.poll(now: clock.now)
        let panel = PanelModel(snapshot: engine.snapshot, now: clock.now)
        #expect(panel.running.map(\.title) == ["Synthetic codex task"])
        #expect(engine.snapshot.runtimes.first { $0.runtime == .claudeCode }?.readLimited == true)
        #expect(engine.snapshot.runtimes.first { $0.runtime == .codex }?.readLimited == false)
    }
}
