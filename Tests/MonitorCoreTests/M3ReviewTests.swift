import Foundation
import Testing
@testable import MonitorCore

/// Regressions from the M3 review: reminders that came due while muted, what `atm-probe dump-state` lists
/// as handled, which app a click goes back to, cards whose session the monitor no longer has in memory, and
/// clicks on 「正在运行」 cards. Synthetic data only; nothing touches a real app, process or clipboard.
@Suite struct M3ReviewTests {
    private func settings(_ change: (inout Preferences) -> Void) -> Preferences {
        var preferences = Preferences.default
        change(&preferences)
        return preferences
    }

    /// A 12 s turn of Claude Code session `id`, seen to complete at `clock.now`.
    private func enterOne(_ engine: MonitorEngine, _ clock: inout TestClock, id: String = "a") -> SessionObservation {
        let start = clock.now
        engine.feed([session(id, .running, turnStart: start, status: start)], at: clock)
        clock.advance(12)
        let done = session(id, .completed, turnStart: start, status: clock.now)
        engine.feed([done], at: clock)
        return done
    }

    // MARK: - Muted reminders and a late first poll

    @Test(arguments: [true, false])
    func aReminderDueWhileMutedIsNotSentWhenTheFirstPollIsAfterTheMute(restart: Bool) {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, notes) = makeEngine(store: store)
        let done = enterOne(engine, &clock)
        let entered = clock.now
        #expect(notes.firsts == 1)
        clock.now = entered.addingTimeInterval(60)
        engine.setPreferences(settings { $0.mutedUntil = clock.now.addingTimeInterval(30 * 60) }, now: clock.now)
        // No poll until minute 32 (the Mac asleep, or the app quit and started again).
        clock.now = entered.addingTimeInterval(32 * 60)
        let (polled, after) = restart ? makeEngine(store: store) : (engine, notes)
        let before = after.requests.count
        polled.feed([done], at: clock)
        #expect(after.requests.count == before, "the 15 minute reminder came due while muted")
        #expect(polled.snapshot.attention.count == 1, "the entry still waits")
        clock.now = entered.addingTimeInterval(45 * 60)
        polled.feed([done], at: clock)
        #expect(after.requests.dropFirst(before).map(\.reminder) == [2], "the one due after the mute is sent")
    }

    @Test func aReminderDueAfterTheMuteIsSentWhenBothArePast() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let done = enterOne(engine, &clock)
        let entered = clock.now
        engine.setPreferences(settings { $0.mutedUntil = entered.addingTimeInterval(31 * 60) }, now: entered.addingTimeInterval(60))
        // Asleep from minute 1 to minute 50: the 15 minute reminder was muted, the 45 minute one was not.
        clock.now = entered.addingTimeInterval(50 * 60)
        engine.feed([done], at: clock)
        #expect(notes.requests.filter { $0.kind == .reminder }.map(\.reminder) == [2])
    }

    @Test func pollingThroughTheMuteSendsTheSameAsSleepingThroughIt() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let done = enterOne(engine, &clock)
        let entered = clock.now
        engine.setPreferences(settings { $0.mutedUntil = entered.addingTimeInterval(31 * 60) }, now: entered.addingTimeInterval(60))
        clock.now = entered.addingTimeInterval(16 * 60)
        engine.feed([done], at: clock)
        clock.now = entered.addingTimeInterval(32 * 60)
        engine.feed([done], at: clock)
        #expect(notes.reminders == 0)
    }

    @Test func aLongerIntervalStillRemindsOnTheNewSchedule() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let done = enterOne(engine, &clock)
        let entered = clock.now
        clock.now = entered.addingTimeInterval(15 * 60)
        engine.feed([done], at: clock)
        #expect(notes.reminders == 1, "the 15 minute reminder")
        clock.now = entered.addingTimeInterval(20 * 60)
        engine.setPreferences(settings { $0.reminderIntervalMinutes = 60 }, now: clock.now)
        clock.now = entered.addingTimeInterval(60 * 60)
        engine.feed([done], at: clock)
        #expect(notes.reminders == 2, "the new schedule's first reminder at 60 minutes is not swallowed")
        clock.now = entered.addingTimeInterval(180 * 60)
        engine.feed([done], at: clock)
        #expect(notes.reminders == 3, "and its second at 180 minutes")
    }

    // MARK: - dump-state lists what 「近期已处理」 shows

    private func dumpedHandled(_ store: StateStore, now: Date) -> [AttentionEntry] {
        AttentionLedger.shownHandled(store.loadLedger(), clearedAt: store.loadLedgerClearedAt(), now: now,
                                     retention: store.loadPreferences().handledRetention)
    }

    @Test func theSavedStateListsNoClearedEntry() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        _ = enterOne(engine, &clock)
        engine.markHandled(id: try #require(engine.snapshot.attention.first?.id), now: clock.now)
        #expect(dumpedHandled(store, now: clock.now).count == 1)
        engine.clearHandled(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty)
        #expect(dumpedHandled(store, now: clock.now).isEmpty, "the same as the panel")
        #expect(store.loadLedger().count == 1, "the ledger keeps it against duplicates")
    }

    @Test func theSavedStateFollowsTheRetention() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        engine.setPreferences(settings { $0.handledRetentionHours = 1 }, now: clock.now)
        _ = enterOne(engine, &clock)
        engine.markHandled(id: try #require(engine.snapshot.attention.first?.id), now: clock.now)
        clock.advance(2 * 3600)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty)
        #expect(dumpedHandled(store, now: clock.now).map(\.id) == engine.snapshot.handled.map(\.id))
    }

    // MARK: - Which app a click goes back to

    static let apps = [Int32(100): HostApplication(pid: 100, name: "Terminal"), 600: HostApplication(pid: 600, name: "Editor")]

    /// Codex session A (pid 4242, under Terminal) runs a 19 s turn and completes; returns its entry id.
    private func completeCodexTurn(_ codex: SyntheticCodex, _ engine: MonitorEngine, _ clock: SharedClock) throws -> String {
        try codex.event("task_started", at: 1)
        clock.now = syntheticBase.addingTimeInterval(2)
        engine.poll(now: clock.now)
        try codex.event("task_complete", at: 20)
        clock.now = syntheticBase.addingTimeInterval(21)
        engine.poll(now: clock.now)
        return try #require(engine.snapshot.attention.first?.id)
    }

    @Test func aSessionStartedLaterInTheSameFolderIsNotTheHost() throws {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let (engine, _) = makeEngine([codex.probe(clock)])
        let id = try completeCodexTurn(codex, engine, clock)
        // Session B starts in the same folder from an editor, after A completed.
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: SyntheticCodex.cwd,
                                                     startedAt: syntheticBase.addingTimeInterval(60)))
        clock.now = syntheticBase.addingTimeInterval(70)
        engine.poll(now: clock.now)
        let target = try #require(engine.openCard(id: id, now: clock.now))
        let location = try #require(target.location)
        let tree = JumpBackTests.ProcessTree(alive: [4242, 5000], records: codex.processes.records,
                                             parents: [4242: 200, 200: 100, 5000: 610, 610: 600])
        #expect(HostLocator(processes: tree, application: { Self.apps[$0] }).locate(location)?.name == "Terminal")
        #expect(engine.snapshot.handled.map(\.handledBy) == [.openedCard])
    }

    @Test func whenTheSessionsProcessCannotBeToldApartItsPlaceIsCopied() throws {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let (engine, _) = makeEngine([codex.probe(clock)])
        // Another codex in the same folder, started before A's turn, under an editor.
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: SyntheticCodex.cwd,
                                                     startedAt: syntheticBase.addingTimeInterval(-30)))
        let id = try completeCodexTurn(codex, engine, clock)
        let target = try #require(engine.openCard(id: id, now: clock.now))
        let location = try #require(target.location)
        let split = JumpBackTests.ProcessTree(alive: [4242, 5000], records: codex.processes.records,
                                              parents: [4242: 200, 200: 100, 5000: 610, 610: 600])
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: location, project: target.project,
                                       locate: HostLocator(processes: split, application: { Self.apps[$0] }).locate,
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.activated.isEmpty, "neither app is brought forward")
        #expect(desk.clipboard == "\(SyntheticCodex.cwd)\n\(uuid(901))")
        // Both in the same terminal app: that app is the host either way.
        let shared = JumpBackTests.ProcessTree(alive: [4242, 5000], records: codex.processes.records,
                                               parents: [4242: 200, 200: 100, 5000: 210, 210: 100])
        #expect(HostLocator(processes: shared, application: { Self.apps[$0] }).locate(location)?.name == "Terminal")
    }

    // MARK: - A card whose session the monitor no longer has in memory

    @Test func anOldCardIsFoundAgainFromItsRollout() throws {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let store = temporaryStore()
        let engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        try codex.event("task_started", at: 1)
        clock.now = syntheticBase.addingTimeInterval(2)
        engine.poll(now: clock.now)
        try codex.event("task_complete", at: 20)
        try codex.setModified(syntheticBase.addingTimeInterval(20))
        clock.now = syntheticBase.addingTimeInterval(21)
        engine.poll(now: clock.now)
        let id = try #require(engine.snapshot.attention.first?.id)

        // The app restarts 49 hours later: the rollout is past the read window, the process still alive.
        clock.now = syntheticBase.addingTimeInterval(49 * 3600)
        let restarted = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        restarted.poll(now: clock.now)
        restarted.poll(now: clock.now.addingTimeInterval(2))
        #expect(restarted.snapshot.attention.map(\.id) == [id], "the card is still there")
        let target = try #require(restarted.openCard(id: id, now: clock.now))
        let location = try #require(target.location, "found again from the rollout")
        #expect(location.sessionID == uuid(901))
        #expect(location.cwd == SyntheticCodex.cwd)
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: target.location, project: target.project, locate: { _ in nil },
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.clipboard == "\(SyntheticCodex.cwd)\n\(uuid(901))", "the folder and session id, not the project name")
        #expect(restarted.snapshot.handled.map(\.handledBy) == [.openedCard])
        // Its own process, started before the rollout's last write, is still found for activation.
        let tree = JumpBackTests.ProcessTree(alive: [4242], records: codex.processes.records, parents: [4242: 200, 200: 100])
        #expect(HostLocator(processes: tree, application: { Self.apps[$0] }).locate(location)?.name == "Terminal")
    }

    @Test func onlyTheCodexSourceIsAskedAndOnlyForTheMatchingRollout() throws {
        let first = try SyntheticCodex(id: 901)
        // A second rollout in the same directory tree, for another session.
        let other = first.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T11-00-00-\(uuid(902)).jsonl")
        try Data(("{\"timestamp\":\"\(SyntheticCodex.stamp(0))\",\"type\":\"session_meta\",\"payload\":"
            + "{\"id\":\"\(uuid(902))\",\"cwd\":\"/work/other\",\"originator\":\"codex_cli_rs\",\"source\":\"cli\"}}\n").utf8)
            .write(to: other)
        let probe = first.probe(SharedClock(syntheticBase))
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(902)))?.cwd == "/work/other")
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(901)))?.cwd == SyntheticCodex.cwd)
        #expect(probe.locate(.claudeCode, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(901))) == nil,
                "another runtime's card does not scan the rollouts")
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(903))) == nil)
        // A file whose name does not match its session_meta is not trusted.
        try FileManager.default.moveItem(at: other, to: first.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T11-00-00-\(uuid(904)).jsonl"))
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(904))) == nil)
    }

    @Test func aSessionNoSourceKnowsStillCopiesTheProjectName() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        _ = enterOne(engine, &clock)
        let id = try #require(engine.snapshot.attention.first?.id)
        let restarted = MonitorEngine(probes: ProbeSet(probes: []), store: store)
        let target = try #require(restarted.openCard(id: id, now: clock.now))
        #expect(target.location == nil)
    }

    // MARK: - 「正在运行」 cards

    @Test func aRunningCardGoesBackToItsSessionAndKeepsRunning() throws {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        let running = session("r", .running, turnStart: start, status: start)
        engine.feed([running], at: clock)
        clock.advance(30)
        engine.feed([running], at: clock)
        let card = try #require(engine.snapshot.running.first)
        let target = try #require(engine.openCard(id: card.id, now: clock.now))
        #expect(target.location?.sessionID == "r")
        #expect(target.location?.cwd == "/work/demo-project")
        #expect(target.project == "demo-project")
        #expect(engine.snapshot.running.map(\.id) == [card.id], "still running")
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.isEmpty, "nothing is handled")
        #expect(engine.ledger.entries.isEmpty)
        #expect(notes.requests.isEmpty)
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: target.location, project: target.project, locate: { _ in nil },
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.clipboard == "/work/demo-project\nr")
    }

    @Test func aRunningCardClickedAsItsSessionEntersTheListHandlesThatEntry() throws {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let start = clock.now
        engine.feed([session("r", .running, turnStart: start, status: start)], at: clock)
        let runningID = try #require(engine.snapshot.running.first?.id)
        // The panel still shows the running card; the next poll sees the turn complete.
        clock.advance(12)
        engine.feed([session("r", .completed, turnStart: start, status: clock.now)], at: clock)
        #expect(engine.snapshot.running.isEmpty)
        let target = try #require(engine.openCard(id: runningID, now: clock.now))
        #expect(target.location?.sessionID == "r")
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.map(\.handledBy) == [.openedCard])
    }

    @Test func aRunningCardOfAnUnknownIdIsNothing() {
        let (engine, _) = makeEngine()
        #expect(engine.openCard(id: "missing") == nil)
    }
}
