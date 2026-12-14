import Foundation
import Testing
@testable import MonitorCore

/// AC6: an entry stays in 「等你处理」 through notifications and panel opens, and survives a restart.
@Suite struct AttentionLedgerTests {
    /// One completed turn of 30 s, entered at `clock.now`.
    private func enterOne(_ engine: MonitorEngine, clock: inout TestClock) {
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(30)
        engine.feed([session("a", .completed, turnStart: start, status: clock.now)], at: clock)
    }

    @Test func notificationSentClickedOrDismissedLeavesTheEntry() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        enterOne(engine, clock: &clock)
        #expect(notes.firsts == 1)
        let id = engine.snapshot.attention[0].id
        #expect(engine.respond(to: .dismissed, entryID: id) == false)
        #expect(engine.respond(to: .opened, entryID: id) == true, "a click opens the panel")
        clock.advance(16 * 60)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 1)
        #expect(engine.respond(to: .dismissed, entryID: id) == false)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.attention.map(\.id) == [id])
        #expect(engine.ledger.open.count == 1)
    }

    @Test func openingThePanelDoesNotClearIt() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        enterOne(engine, clock: &clock)
        for filter in RuntimeFilter.allCases {
            _ = PanelModel(snapshot: engine.snapshot, filter: filter, now: clock.now)
        }
        clock.advance(5)
        engine.feed([session("a", .completed, turnStart: clock.now.addingTimeInterval(-35), status: clock.now.addingTimeInterval(-5))], at: clock)
        #expect(engine.snapshot.attention.count == 1)
        #expect(MenuBarState(snapshot: engine.snapshot) == .attention(1))
    }

    @Test func entriesAndCountsSurviveARestart() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var clock = TestClock()
        let (first, firstNotes) = makeEngine(store: store)
        enterOne(first, clock: &clock)
        first.feed([session("a", .completed, turnStart: clock.now.addingTimeInterval(-30), status: clock.now),
                    session("b", .waiting)], at: clock)
        let handledID = try #require(first.snapshot.attention.first { $0.reason == .waiting }).id
        first.markHandled(id: handledID, by: .markedHandled, now: clock.now)
        clock.advance(16 * 60)
        first.tick(now: clock.now)
        #expect(firstNotes.firsts == 2 && firstNotes.reminders == 1)

        // A new process with the same state directory.
        let (second, secondNotes) = makeEngine(store: store)
        #expect(second.snapshot.attention.count == 1)
        #expect(second.snapshot.handled.map(\.id) == [handledID])
        #expect(MenuBarState(snapshot: second.snapshot) == .attention(1))
        #expect(second.ledger.open.first?.remindersSent == 1)
        // It goes on where the first one stopped: one more reminder at 45 min, no new first notification.
        clock.advance(30 * 60)
        second.tick(now: clock.now)
        #expect(secondNotes.firsts == 0 && secondNotes.reminders == 1)
        #expect(secondNotes.requests.first.map { $0.at.timeIntervalSince($0.enteredAt) } == TimeInterval(46 * 60), "waited time for the reminder text")
        #expect(store.loadNotifications().count == 4)
        #expect(store.loadSnapshot()?.attention.count == 1)
    }

    @Test func sessionGoneWhileTheAppWasOffClosesAfterRestart() {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var clock = TestClock()
        let (first, _) = makeEngine(store: store)
        enterOne(first, clock: &clock)
        let (second, _) = makeEngine(store: store)
        clock.advance(600)
        second.feed([], at: clock)
        clock.advance(2)
        second.feed([], at: clock)
        #expect(second.snapshot.attention.isEmpty)
        #expect(second.snapshot.handled.first?.handledBy == .sessionClosed)
    }

    @Test func newInputWhileTheAppWasOffHandlesAfterRestart() {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var clock = TestClock()
        let (first, _) = makeEngine(store: store)
        enterOne(first, clock: &clock)
        let (second, notes) = makeEngine(store: store)
        clock.advance(600)
        second.feed([session("a", .running, turnStart: clock.now, status: clock.now)], at: clock)
        #expect(second.snapshot.handled.first?.handledBy == .newInput)
        #expect(notes.requests.isEmpty)
    }

    @Test func turnThatEndedWhileTheAppWasOffEntersAfterRestart() {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var clock = TestClock()
        let (first, _) = makeEngine(store: store)
        enterOne(first, clock: &clock)
        let (second, notes) = makeEngine(store: store)
        clock.advance(30 * 60)
        second.feed([session("a", .completed, status: clock.now.addingTimeInterval(-60))], at: clock)
        #expect(second.snapshot.handled.first?.handledBy == .newInput)
        #expect(second.snapshot.attention.count == 1)
        #expect(notes.firsts == 1)
    }

    @Test func notificationLogHoldsNoProjectName() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var clock = TestClock()
        let (engine, _) = makeEngine(store: store)
        enterOne(engine, clock: &clock)
        let log = try String(contentsOf: store.notificationsURL, encoding: .utf8)
        #expect(log.contains("\"first\""))
        #expect(!log.contains("demo-project"))
    }

    @Test func handledEntriesAreDroppedAfterADay() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        enterOne(engine, clock: &clock)
        engine.markHandled(id: engine.snapshot.attention[0].id, by: .markedHandled, now: clock.now)
        clock.advance(23 * 3600)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.count == 1)
        clock.advance(2 * 3600)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty)
    }

    @Test func snapshotSavedBeforeSubagentsStillLoads() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        store.saveSnapshot(DemoData.snapshot())
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: store.stateURL)) as? [String: Any])
        object["subagents"] = nil
        try JSONSerialization.data(withJSONObject: object).write(to: store.stateURL)
        let loaded = try #require(store.loadSnapshot())
        #expect(loaded.attention.count == 3)
        #expect(loaded.subagents.isEmpty)
    }

    // MARK: - Millisecond times across a restart (review of 4d52623)

    /// A Codex turn of more than 10 s that completes at 20.900 s, its entry saved, then the app restarted with
    /// the rollout and the codex process unchanged. `input` is the turn's only user message.
    private func codexCardAcrossRestart(input: TimeInterval, start: TimeInterval, wholeSecondLedger: Bool = false) throws
        -> (SyntheticCodex, SharedClock, MonitorEngine, NotificationRecorder, StateStore) {
        let codex = try SyntheticCodex()
        let store = temporaryStore()
        let clock = SharedClock(syntheticBase.addingTimeInterval(start + 0.5))
        let first = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        try codex.event("task_started", at: start)
        if input < 20.9 && input > start { // a message typed during the turn
            first.poll(now: clock.now)
            try codex.event("user_message", at: input)
        } else {
            try codex.event("user_message", at: input)
            first.poll(now: clock.now)
        }
        #expect(first.snapshot.running.count == 1)
        try codex.event("task_complete", at: 20.9)
        clock.now = syntheticBase.addingTimeInterval(21.5)
        first.poll(now: clock.now)
        #expect(first.snapshot.attention.count == 1)
        if wholeSecondLedger { try rewriteAsWholeSecondBuild(store) }

        let recorder = NotificationRecorder()
        let second = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store, notify: { recorder.record($0) })
        for _ in 0..<3 {
            clock.advance(2)
            second.poll(now: clock.now)
        }
        return (codex, clock, second, recorder, store)
    }

    @Test(arguments: [(input: 9.9, start: 9.9), (input: 20.65, start: 5.0)])
    func codexCardCompletedAtAFractionOfASecondSurvivesRestart(input: TimeInterval, start: TimeInterval) throws {
        let (codex, clock, engine, notes, store) = try codexCardAcrossRestart(input: input, start: start)
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(engine.snapshot.attention.count == 1, "the same completion and an earlier input are not new activity")
        #expect(engine.snapshot.handled.isEmpty)
        #expect(MenuBarState(snapshot: engine.snapshot) == .attention(1))
        #expect(notes.requests.isEmpty)
        // Control: real input after the completion still handles it.
        try codex.event("user_message", at: 40.25)
        clock.now = syntheticBase.addingTimeInterval(41)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
    }

    /// Rewrites the ledger as builds up to 4d52623 wrote it: `JSONEncoder` with `.iso8601` dates.
    private func rewriteAsWholeSecondBuild(_ store: StateStore) throws {
        struct OldLedger: Encodable {
            var version = 1
            var entries: [AttentionEntry]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(OldLedger(entries: store.loadLedger())).write(to: store.ledgerURL)
        let text = try String(contentsOf: store.ledgerURL, encoding: .utf8)
        #expect(text.contains("\"statusAt\":\"2026-01-15T10:00:20Z\""), "the old build cut 20.900 down to 20")
        #expect(text.contains("\"eventAt\":\"2026-01-15T10:00:20Z\""))
    }

    @Test(arguments: [(input: 9.9, start: 9.9), (input: 20.65, start: 5.0)])
    func wholeSecondLedgerFromAnOlderBuildKeepsTheCardAfterUpgrade(input: TimeInterval, start: TimeInterval) throws {
        let (codex, clock, engine, notes, store) = try codexCardAcrossRestart(input: input, start: start, wholeSecondLedger: true)
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(engine.snapshot.attention.count == 1)
        #expect(engine.snapshot.handled.isEmpty)
        #expect(MenuBarState(snapshot: engine.snapshot) == .attention(1))
        #expect(notes.requests.isEmpty)
        // Control: input from the next second on still handles it.
        try codex.event("user_message", at: 21.0)
        clock.now = syntheticBase.addingTimeInterval(41)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
    }

    @Test func inputOneMillisecondAfterARestoredCompletionHandlesIt() throws {
        let (codex, clock, engine, _, store) = try codexCardAcrossRestart(input: 9.9, start: 9.9)
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(engine.snapshot.attention.count == 1)
        try codex.event("user_message", at: 20.901) // the next task_started is not written yet
        clock.advance(2)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
    }

    @Test func claudePromptWithAMillisecondStatusTimeSurvivesRestart() throws {
        let claude = try SyntheticClaude()
        try claude.write(pid: 5001, status: "waiting", at: 40.123)
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let clock = SharedClock(syntheticBase.addingTimeInterval(60))
        let first = MonitorEngine(probes: ProbeSet(probes: [claude.probe(alive: [5001])]), store: store)
        first.poll(now: clock.now)
        #expect(first.snapshot.attention.count == 1)
        let recorder = NotificationRecorder()
        let second = MonitorEngine(probes: ProbeSet(probes: [claude.probe(alive: [5001])]), store: store, notify: { recorder.record($0) })
        for _ in 0..<3 {
            clock.advance(2)
            second.poll(now: clock.now)
        }
        #expect(second.snapshot.attention.count == 1)
        #expect(second.snapshot.handled.isEmpty)
        #expect(recorder.requests.isEmpty)
        // Control: the prompt is answered.
        try claude.write(pid: 5001, status: "busy", at: 70.5)
        clock.advance(2)
        second.poll(now: clock.now)
        #expect(second.snapshot.handled.first?.handledBy == .newInput)
    }

    @Test func datesAreKeptToTheMillisecond() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let completed = syntheticBase.addingTimeInterval(20.9)
        let entry = AttentionEntry(id: "e", sessionKey: "k", cwdKey: nil, runtime: .codex, entry: .cli, project: "p",
                                   reason: .completed, turnStartedAt: nil, statusAt: completed, enteredAt: completed, eventAt: completed)
        store.saveLedger([entry])
        #expect(try String(contentsOf: store.ledgerURL, encoding: .utf8).contains("2026-01-15T10:00:20.900Z"))
        let loaded = try #require(store.loadLedger().first)
        #expect(abs(try #require(loaded.eventAt).timeIntervalSince(completed)) < 0.0005)
        #expect(!MonitorEngine.isLater(completed, than: try #require(loaded.statusAt)))
        #expect(!MonitorEngine.isLater(try #require(loaded.statusAt), than: completed))
        // A source time finer than a millisecond is stored rounded; it is still the same moment.
        let fine = completed.addingTimeInterval(0.0004)
        var finer = entry
        finer.statusAt = fine
        store.saveLedger([finer])
        let rounded = try #require(store.loadLedger().first?.statusAt)
        #expect(fine > rounded)
        #expect(!MonitorEngine.isLater(fine, than: rounded))
        // Adjacent milliseconds as the probe parses them: as Dates they differ by a hair under 0.001 s.
        let done = try #require(CodexRolloutProbe.parseTimestamp("2026-01-15T10:00:20.900Z"))
        let next = try #require(CodexRolloutProbe.parseTimestamp("2026-01-15T10:00:20.901Z"))
        #expect(next.timeIntervalSince(done) < 0.001, "why a 1 ms threshold on the difference missed it")
        #expect(MonitorEngine.isLater(next, than: done))
        #expect(!MonitorEngine.isLater(done, than: next))
    }

    @Test func ledgerWrittenWithWholeSecondsStillLoads() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let json = """
        {"version":1,"entries":[{"id":"e","sessionKey":"k","runtime":"codex","entry":"cli","project":"p","reason":"completed",
        "statusAt":"2026-01-15T10:00:20Z","enteredAt":"2026-01-15T10:00:21Z","remindersSent":0}]}
        """
        try Data(json.utf8).write(to: store.ledgerURL)
        let loaded = try #require(store.loadLedger().first)
        #expect(loaded.enteredAt == syntheticBase.addingTimeInterval(21))
        // Whole-second times compared with the source are read as the last millisecond of their second.
        #expect(loaded.statusAt.map(StateStore.unixMilliseconds) == StateStore.unixMilliseconds(syntheticBase.addingTimeInterval(20.999)))
        #expect(loaded.eventAt.map(StateStore.unixMilliseconds) == StateStore.unixMilliseconds(syntheticBase.addingTimeInterval(21.999)),
                "a build without eventAt: the poll that saw the event")
        // Saved again, they keep their milliseconds and are not widened twice.
        store.saveLedger([loaded])
        #expect(try #require(store.loadLedger().first).statusAt.map(StateStore.unixMilliseconds) == loaded.statusAt.map(StateStore.unixMilliseconds))
    }
}
