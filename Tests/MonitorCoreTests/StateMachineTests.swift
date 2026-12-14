import Foundation
import Testing
@testable import MonitorCore

/// AC8: entering 「等你处理」, the 10 s filter, reminders and the four ways out, with an injected clock.
@Suite struct StateMachineTests {
    // MARK: - Entering after 10 s, one first notification each

    @Test func completedAfterTenSecondsEntersOnceWithOneNotification() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(12)
        engine.feed([session("a", .completed, turnStart: start, status: clock.now)], at: clock)
        clock.advance(2)
        engine.feed([session("a", .completed, turnStart: start, status: clock.now.addingTimeInterval(-2))], at: clock)
        #expect(engine.snapshot.attention.map(\.reason) == [.completed])
        #expect(notes.firsts == 1)
        #expect(notes.requests.first?.reason == .completed)
    }

    @Test func waitingEntersOnceTheTurnIsTenSecondsOld() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(3)
        engine.feed([session("a", .waiting, turnStart: start, status: clock.now)], at: clock)
        #expect(engine.snapshot.attention.isEmpty, "3 s into the turn")
        #expect(engine.snapshot.running.first?.state == .waiting, "shown as running, waiting, until then")
        clock.advance(8)
        engine.feed([session("a", .waiting, turnStart: start, status: start.addingTimeInterval(3))], at: clock)
        clock.advance(2)
        engine.feed([session("a", .waiting, turnStart: start, status: start.addingTimeInterval(3))], at: clock)
        #expect(engine.snapshot.attention.map(\.reason) == [.waiting])
        #expect(notes.firsts == 1)
    }

    @Test func abortedEntersAsAbortedNotCompleted() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(15)
        // A vanished process leaves its last status time (the turn start): the end is when it was seen.
        engine.feed([session("a", .aborted, turnStart: start, status: start)], at: clock)
        #expect(engine.snapshot.attention.map(\.reason) == [.aborted])
        #expect(notes.requests.map(\.reason) == [.aborted])
    }

    @Test func processGoneMidTurnIsAbortedThroughTheClaudeClassifier() {
        let state = ClaudeRegistryProbe.classify(status: "busy", startedAt: nil, statusUpdatedAt: nil, alive: false)
        #expect(state == .aborted)
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(20)
        engine.feed([session("a", state, turnStart: start, status: start)], at: clock)
        #expect(engine.snapshot.attention.first?.reason == .aborted)
        #expect(engine.snapshot.attention.first?.reason != .completed)
    }

    // MARK: - The 10 s filter

    @Test func turnsShorterThanTenSecondsDoNotEnter() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("done", .running, turnStart: start, status: start),
                     session("asked", .running, turnStart: start, status: start),
                     session("gone", .running, turnStart: start, status: start)], at: clock)
        clock.advance(4)
        engine.feed([session("done", .completed, turnStart: start, status: clock.now),
                     session("asked", .waiting, turnStart: start, status: clock.now),
                     session("gone", .aborted, turnStart: start, status: start)], at: clock)
        clock.advance(3)
        engine.feed([session("done", .completed, turnStart: start, status: start.addingTimeInterval(4)),
                     session("asked", .running, turnStart: start, status: clock.now), // answered within 10 s
                     session("gone", .aborted, turnStart: start, status: start)], at: clock)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(notes.requests.isEmpty)
    }

    @Test func filterStartsAtTheDataSourcesEarliestTimestamp() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let start = clock.now.addingTimeInterval(-8) // the turn began before the monitor first saw it
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(3)
        engine.feed([session("a", .completed, turnStart: start, status: clock.now)], at: clock)
        #expect(engine.snapshot.attention.count == 1, "11 s by the data source, although seen for 3 s")
    }

    @Test func unknownTurnStartIsNotFiltered() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("a", .running)], at: clock)
        clock.advance(3)
        engine.feed([session("a", .completed, status: clock.now)], at: clock)
        #expect(engine.snapshot.attention.count == 1)
    }

    @Test func firstTurnOfARuntimeWithoutReliableTurnLengthIsNotFiltered() {
        let start = Date(timeIntervalSince1970: 0)
        let end = start.addingTimeInterval(4)
        #expect(!MonitorEngine.passesShortTurnFilter(turnStart: start, end: end, firstTurnLengthReliable: true, hadEndedTurn: false))
        #expect(MonitorEngine.passesShortTurnFilter(turnStart: start, end: end, firstTurnLengthReliable: false, hadEndedTurn: false))
        #expect(!MonitorEngine.passesShortTurnFilter(turnStart: start, end: end, firstTurnLengthReliable: false, hadEndedTurn: true))
    }

    @Test func sessionFirstSeenCompletedDoesNotEnterButWaitingDoes() {
        let clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("old", .completed, status: clock.now.addingTimeInterval(-3600)),
                     session("stale", .aborted, status: clock.now.addingTimeInterval(-7200)),
                     session("asking", .waiting)], at: clock)
        #expect(engine.snapshot.attention.map(\.reason) == [.waiting])
    }

    @Test func secondPromptInTheSameTurnEntersAgain() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(20)
        let firstPrompt = clock.now
        engine.feed([session("a", .waiting, turnStart: start, status: firstPrompt)], at: clock)
        clock.advance(10)
        engine.feed([session("a", .running, turnStart: start, status: clock.now)], at: clock)
        clock.advance(10)
        engine.feed([session("a", .waiting, turnStart: start, status: clock.now)], at: clock)
        #expect(notes.firsts == 2)
        #expect(engine.snapshot.attention.count == 1)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
    }

    @Test func nextPromptBetweenTwoPollsReplacesTheAnsweredOne() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        engine.feed([session("a", .waiting, status: clock.now)], at: clock)
        clock.advance(2)
        engine.feed([session("a", .waiting, status: clock.now.addingTimeInterval(-1))], at: clock)
        #expect(notes.firsts == 2)
        #expect(engine.snapshot.attention.count == 1)
        #expect(engine.snapshot.handled.count == 1)
    }

    @Test func handledPromptDoesNotComeBackWhileStillShown() {
        for status in [Optional(TestClock().now), nil] {
            var clock = TestClock()
            let (engine, notes) = makeEngine()
            engine.feed([session("a", .waiting, status: status)], at: clock)
            engine.markHandled(id: engine.snapshot.attention[0].id, by: .markedHandled, now: clock.now)
            for _ in 0..<3 {
                clock.advance(2)
                engine.feed([session("a", .waiting, status: status)], at: clock)
            }
            #expect(engine.snapshot.attention.isEmpty)
            #expect(notes.firsts == 1)
            #expect(engine.snapshot.running.first?.state == .waiting, "still shown as running, waiting")
        }
    }

    @Test func handledPromptDoesNotComeBackAfterTheLedgerDropsIt() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let asked = clock.now
        engine.feed([session("a", .waiting, status: asked)], at: clock)
        engine.markHandled(id: engine.snapshot.attention[0].id, by: .markedHandled, now: clock.now)
        clock.advance(25 * 3600)
        engine.feed([session("a", .waiting, status: asked)], at: clock)
        #expect(engine.snapshot.handled.isEmpty, "dropped after a day")
        clock.advance(2)
        engine.feed([session("a", .waiting, status: asked)], at: clock)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(notes.firsts == 1)
    }

    // MARK: - Reminders

    @Test func remindersAtFifteenAndFortyFiveMinutesThenNoMore() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(20)
        let done = session("a", .completed, turnStart: start, status: clock.now)
        engine.feed([done], at: clock)
        #expect(notes.firsts == 1 && notes.reminders == 0)
        clock.advance(14 * 60)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 0)
        clock.advance(60)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 1)
        clock.advance(15 * 60)
        engine.feed([done], at: clock)
        #expect(notes.reminders == 1)
        clock.advance(15 * 60)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 2)
        #expect(notes.requests.last?.reminder == 2)
        clock.advance(6 * 3600)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 2)
        #expect(notes.firsts == 1)
        #expect(engine.snapshot.attention.count == 1, "still waiting for the user")
    }

    @Test func overdueRemindersAreSentOnceNotTwiceInARow() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        engine.feed([session("a", .running)], at: clock)
        clock.advance(20)
        engine.feed([session("a", .completed, status: clock.now)], at: clock)
        clock.advance(50 * 60) // e.g. the Mac slept through both reminders
        engine.tick(now: clock.now)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 1)
        #expect(engine.ledger.open.first?.remindersSent == 2)
    }

    // MARK: - Four ways out, each stopping the reminders

    private func engineWithOneEntry() -> (MonitorEngine, NotificationRecorder, TestClock, SessionObservation) {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(30)
        let done = session("a", .completed, turnStart: start, status: clock.now)
        engine.feed([done], at: clock)
        return (engine, notes, clock, done)
    }

    private func expectNoMoreReminders(_ engine: MonitorEngine, _ notes: NotificationRecorder, _ clock: TestClock) {
        var later = clock
        later.advance(2 * 3600)
        engine.tick(now: later.now)
        #expect(notes.reminders == 0)
        #expect(engine.snapshot.attention.isEmpty)
    }

    @Test func markedHandledLeaves() {
        let (engine, notes, entered, _) = engineWithOneEntry()
        var clock = entered
        clock.advance(60)
        engine.markHandled(id: engine.snapshot.attention[0].id, by: .markedHandled, now: clock.now)
        #expect(engine.snapshot.handled.first?.handledBy == .markedHandled)
        expectNoMoreReminders(engine, notes, clock)
    }

    @Test func clickedCardLeaves() {
        let (engine, notes, entered, _) = engineWithOneEntry()
        var clock = entered
        clock.advance(60)
        engine.markHandled(id: engine.snapshot.attention[0].id, by: .openedCard, now: clock.now)
        #expect(engine.snapshot.handled.first?.handledBy == .openedCard)
        expectNoMoreReminders(engine, notes, clock)
    }

    @Test func newInputInTheSessionLeaves() {
        let (engine, notes, entered, _) = engineWithOneEntry()
        var clock = entered
        clock.advance(60)
        engine.feed([session("a", .running, turnStart: clock.now, status: clock.now)], at: clock)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
        #expect(engine.snapshot.running.count == 1, "back in 「正在运行」")
        expectNoMoreReminders(engine, notes, clock)
    }

    @Test func newTurnBetweenTwoPollsLeaves() {
        let (engine, notes, entered, done) = engineWithOneEntry()
        var clock = entered
        clock.advance(2)
        engine.feed([done], at: clock)
        clock.advance(2)
        var again = done
        again.statusUpdatedAt = clock.now.addingTimeInterval(-1) // a turn shorter than the poll interval
        again.turnStartedAt = nil
        engine.feed([again], at: clock)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
        #expect(notes.firsts == 1, "two polls 2 s apart cannot hide a turn of 10 s")
        expectNoMoreReminders(engine, notes, clock)
    }

    @Test func wholeTurnBetweenPollsFarApartEnters() {
        let (engine, notes, entered, done) = engineWithOneEntry()
        var clock = entered
        clock.advance(20 * 60) // e.g. the app was not polling
        var again = done
        again.turnStartedAt = nil // Claude: the start of a turn never seen busy is unknown
        again.statusUpdatedAt = clock.now.addingTimeInterval(-60)
        engine.feed([again], at: clock)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
        #expect(engine.snapshot.attention.count == 1)
        #expect(notes.firsts == 2)
    }

    @Test func wholeTurnBetweenPollsFarApartStillNeedsTenSeconds() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, runtime: .codex, turnStart: start, status: start)], at: clock)
        clock.advance(30)
        engine.feed([session("a", .completed, runtime: .codex, turnStart: start, status: clock.now)], at: clock)
        engine.markHandled(id: engine.snapshot.attention[0].id, by: .markedHandled, now: clock.now)
        clock.advance(20 * 60)
        let shortStart = clock.now.addingTimeInterval(-100)
        engine.feed([session("a", .completed, runtime: .codex, turnStart: shortStart, status: shortStart.addingTimeInterval(4))], at: clock)
        #expect(engine.snapshot.attention.isEmpty)
        let longStart = clock.now.addingTimeInterval(-50)
        clock.advance(20 * 60)
        engine.feed([session("a", .completed, runtime: .codex, turnStart: longStart, status: longStart.addingTimeInterval(40))], at: clock)
        #expect(engine.snapshot.attention.count == 1)
        #expect(notes.firsts == 2)
    }

    @Test func answeredPromptLeaves() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        engine.feed([session("a", .waiting)], at: clock)
        #expect(engine.snapshot.attention.first?.reason == .waiting)
        clock.advance(30)
        engine.feed([session("a", .running, status: clock.now)], at: clock)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
        expectNoMoreReminders(engine, notes, clock)
    }

    @Test func sessionClosedWhileIdleLeaves() {
        let (engine, notes, entered, done) = engineWithOneEntry()
        var clock = entered
        clock.advance(60)
        var closed = done
        closed.state = .ended
        engine.feed([closed], at: clock)
        #expect(engine.snapshot.handled.first?.handledBy == .sessionClosed)
        expectNoMoreReminders(engine, notes, clock)
    }

    @Test func sessionGoneFromItsSourceForTwoPollsLeaves() {
        let (engine, notes, entered, _) = engineWithOneEntry()
        var clock = entered
        clock.advance(2)
        engine.feed([], at: clock)
        #expect(engine.snapshot.attention.count == 1, "one missing poll may be a file being rewritten")
        clock.advance(2)
        engine.feed([], at: clock)
        #expect(engine.snapshot.handled.first?.handledBy == .sessionClosed)
        expectNoMoreReminders(engine, notes, clock)
    }

    @Test func unreadableSourceDoesNotCloseItsSessions() {
        let (engine, _, entered, _) = engineWithOneEntry()
        var clock = entered
        for _ in 0..<5 {
            clock.advance(2)
            engine.update(results: results([], status: [.claudeCode: .readLimited("format")]), now: clock.now)
        }
        #expect(engine.snapshot.attention.count == 1)
    }

    // MARK: - Synthetic Codex rollouts read by the real probe (review of cfb55e8, items 1–3)

    /// Starts a Codex turn at t=0 and polls at t=1, where it is running.
    private func codexTurnRunning() throws -> (SyntheticCodex, SharedClock, MonitorEngine, NotificationRecorder) {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let (engine, notes) = makeEngine([codex.probe(clock)])
        try codex.event("user_message", at: 0)
        try codex.event("task_started", at: 0)
        clock.advance(1)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.running.count == 1)
        return (codex, clock, engine, notes)
    }

    @Test func abortRecordedFourSecondsInIsTooShortEvenWhenSeenLate() throws {
        let (codex, clock, engine, notes) = try codexTurnRunning()
        try codex.event("turn_aborted", at: 4)
        clock.advance(29) // t=30
        engine.poll(now: clock.now)
        #expect(engine.ledger.entries.isEmpty)
        #expect(notes.requests.isEmpty)
    }

    @Test func abortRecordedAfterTenSecondsEnters() throws {
        let (codex, clock, engine, notes) = try codexTurnRunning()
        try codex.event("turn_aborted", at: 15)
        clock.advance(29)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.map(\.reason) == [.aborted])
        #expect(notes.firsts == 1)
    }

    /// Runs a 20 s Codex turn and polls it complete at t=22.
    private func codexTurnCompleted() throws -> (SyntheticCodex, SharedClock, MonitorEngine, NotificationRecorder) {
        let (codex, clock, engine, notes) = try codexTurnRunning()
        try codex.event("task_complete", at: 20)
        clock.advance(21) // t=22
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.map(\.reason) == [.completed])
        return (codex, clock, engine, notes)
    }

    @Test func inputRecordedBeforeTheNextTurnStartsHandlesTheEntry() throws {
        let (codex, clock, engine, notes) = try codexTurnCompleted()
        try codex.event("user_message", at: 30) // the next task_started is late
        clock.advance(10) // t=32
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
        clock.advance(10) // t=42, 12 s after the input
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.isEmpty)
        clock.advance(3600)
        engine.poll(now: clock.now)
        #expect(notes.firsts == 1 && notes.reminders == 0)
    }

    @Test func inputOneMillisecondAfterTheCompletionHandlesTheEntry() throws {
        let (codex, clock, engine, _) = try codexTurnCompleted()
        try codex.event("user_message", at: 20.001)
        clock.advance(2)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.first?.handledBy == .newInput)
    }

    @Test func completionWhoseInputAlreadyFollowedDoesNotEnter() throws {
        let (codex, clock, engine, notes) = try codexTurnRunning()
        try codex.event("task_complete", at: 20)
        try codex.event("user_message", at: 21)
        clock.advance(21) // t=22: done, and the user already typed again
        engine.poll(now: clock.now) // the probe starts the next turn at the input, so the 10 s filter drops this one
        #expect(engine.ledger.entries.isEmpty)
        #expect(notes.requests.isEmpty)
    }

    @Test func codexCardStaysWhenItsRolloutLeavesTheFortyEightHourWindow() throws {
        let (codex, clock, engine, _) = try codexTurnCompleted()
        try codex.setModified(syntheticBase.addingTimeInterval(20))
        clock.now = syntheticBase.addingTimeInterval(48 * 3600 + 60) // the codex process is still alive
        engine.poll(now: clock.now)
        clock.advance(2)
        engine.poll(now: clock.now)
        clock.advance(2)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.runtimes.first { $0.runtime == .codex }?.sessions == 0, "the probe no longer reads it")
        #expect(engine.snapshot.attention.count == 1)
        #expect(engine.snapshot.handled.isEmpty)
        #expect(MenuBarState(snapshot: engine.snapshot) == .attention(1))
    }

    @Test func codexSessionWhoseProcessExitsWhileIdleStillCloses() throws {
        let (codex, clock, engine, _) = try codexTurnCompleted()
        codex.processes.records = []
        clock.advance(2)
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.first?.handledBy == .sessionClosed)
    }
}

/// AC25 (PLAN v3 C3-A): the desktop apps go through the same state machine as the CLIs, read through the real
/// probes from synthetic data. A process vanishing mid-turn is only ever tested here, never on a real app.
extension StateMachineTests {
    /// A Claude desktop session (`entrypoint=claude-desktop`) whose process can be taken away.
    private struct ClaudeDesktop {
        let registry: SyntheticClaude
        let processes = SwitchableProcesses([ProcessRecord(pid: 1501, name: "claude", cwd: "/work/desktop-notes")])
        let engine: MonitorEngine
        let recorder: NotificationRecorder

        init() throws {
            registry = try SyntheticClaude()
            (engine, recorder) = makeEngine([ClaudeRegistryProbe(root: registry.root, processes: processes)])
        }

        func write(_ status: String, at seconds: TimeInterval) throws {
            try registry.write(pid: 1501, status: status, at: seconds, entrypoint: "claude-desktop", cwd: "/work/desktop-notes",
                               name: "Synthetic desktop task")
        }

        func poll(at seconds: TimeInterval) { engine.poll(now: syntheticBase.addingTimeInterval(seconds)) }
    }

    @Test func claudeDesktopBusyToIdleEntersOnceWithOneNotification() throws {
        let desktop = try ClaudeDesktop()
        try desktop.write("busy", at: 1)
        desktop.poll(at: 2)
        #expect(desktop.engine.snapshot.running.map(\.level) == [.full])
        try desktop.write("idle", at: 13)
        desktop.poll(at: 14)
        desktop.poll(at: 16)
        desktop.poll(at: 18)
        #expect(desktop.engine.snapshot.attention.map(\.reason) == [.completed])
        #expect(desktop.engine.snapshot.attention.first?.entry == .desktop)
        #expect(desktop.recorder.firsts == 1)
        #expect(desktop.recorder.requests.count == 1)
    }

    @Test func claudeDesktopShortTurnDoesNotEnter() throws {
        let desktop = try ClaudeDesktop()
        try desktop.write("busy", at: 1)
        desktop.poll(at: 2)
        try desktop.write("idle", at: 6)
        desktop.poll(at: 7)
        #expect(desktop.engine.snapshot.attention.isEmpty)
        #expect(desktop.recorder.requests.isEmpty)
    }

    @Test func claudeDesktopBackToBusyHandlesTheEntry() throws {
        let desktop = try ClaudeDesktop()
        try desktop.write("busy", at: 1)
        desktop.poll(at: 2)
        try desktop.write("idle", at: 13)
        desktop.poll(at: 14)
        try desktop.write("busy", at: 30)
        desktop.poll(at: 31)
        #expect(desktop.engine.snapshot.attention.isEmpty)
        #expect(desktop.engine.snapshot.handled.map(\.handledBy) == [.newInput])
        #expect(desktop.engine.snapshot.running.count == 1)
        #expect(desktop.recorder.requests.count == 1)
    }

    @Test func claudeDesktopProcessGoneWhileBusyIsAborted() throws {
        let desktop = try ClaudeDesktop()
        try desktop.write("busy", at: 1)
        desktop.poll(at: 2)
        desktop.processes.records = []
        desktop.poll(at: 14)
        #expect(desktop.engine.snapshot.attention.map(\.reason) == [.aborted])
        #expect(desktop.recorder.firsts == 1)
    }

    // MARK: Codex desktop: one app process hosts every session

    private func codexDesktop() throws -> (SyntheticCodex, SharedClock, MonitorEngine, NotificationRecorder) {
        let codex = try SyntheticCodex(id: 930, cwd: "/work/desktop-api", desktop: true)
        let clock = SharedClock(syntheticBase)
        let (engine, recorder) = makeEngine([codex.probe(clock)])
        return (codex, clock, engine, recorder)
    }

    private func poll(_ engine: MonitorEngine, _ clock: SharedClock, at seconds: TimeInterval) {
        clock.now = syntheticBase.addingTimeInterval(seconds)
        engine.poll(now: clock.now)
    }

    @Test func codexDesktopCompletedTurnEntersAndANewTurnHandlesIt() throws {
        let (codex, clock, engine, recorder) = try codexDesktop()
        try codex.event("user_message", at: 1)
        try codex.event("task_started", at: 1)
        poll(engine, clock, at: 2)
        #expect(engine.snapshot.running.map(\.entry) == [.desktop])
        try codex.event("task_complete", at: 13)
        poll(engine, clock, at: 14)
        poll(engine, clock, at: 16)
        #expect(engine.snapshot.attention.map(\.reason) == [.completed])
        #expect(recorder.requests.count == 1)

        try codex.event("user_message", at: 40)
        try codex.event("task_started", at: 40)
        poll(engine, clock, at: 41)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.map(\.handledBy) == [.newInput])
        #expect(engine.snapshot.running.count == 1)
    }

    @Test func codexDesktopAppQuittingMidTurnIsAborted() throws {
        let (codex, clock, engine, recorder) = try codexDesktop()
        try codex.event("task_started", at: 1)
        poll(engine, clock, at: 2)
        codex.processes.records = [] // the desktop app quit; its sessions' rollouts stay
        poll(engine, clock, at: 14)
        #expect(engine.snapshot.attention.map(\.reason) == [.aborted])
        #expect(recorder.firsts == 1)
    }

    /// Only the ChatGPT chat app (same process name, another bundle) is left: the Codex app has quit.
    @Test func codexDesktopAppQuittingWithTheChatAppOpenIsAborted() throws {
        let (codex, clock, engine, recorder) = try codexDesktop()
        try codex.event("task_started", at: 1)
        poll(engine, clock, at: 2)
        codex.processes.records = [ProcessRecord(pid: 7001, name: "ChatGPT", cwd: "/", bundleID: "com.openai.chat")]
        poll(engine, clock, at: 14)
        #expect(engine.snapshot.attention.map(\.reason) == [.aborted])
        #expect(recorder.firsts == 1)
    }

    @Test func codexDesktopAppQuittingWhileIdleClosesTheEntry() throws {
        let (codex, clock, engine, _) = try codexDesktop()
        try codex.event("task_started", at: 1)
        poll(engine, clock, at: 2)
        try codex.event("task_complete", at: 13)
        poll(engine, clock, at: 14)
        #expect(engine.snapshot.attention.count == 1)
        codex.processes.records = []
        poll(engine, clock, at: 20)
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.map(\.handledBy) == [.sessionClosed])
    }

    @Test func codexDesktopSubthreadsStayFolded() throws {
        let (codex, clock, engine, recorder) = try codexDesktop()
        try codex.event("task_started", at: 1)
        let child = codex.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T10-00-03-\(uuid(931)).jsonl")
        let meta = "{\"id\":\"\(uuid(931))\",\"timestamp\":\"\(SyntheticCodex.stamp(3))\",\"cwd\":\"/work/desktop-api\",\"originator\":\"Codex Desktop\","
            + "\"source\":{\"subagent\":{\"thread_spawn\":{\"depth\":1}}},\"parent_thread_id\":\"\(uuid(930))\"}"
        let lines = ["{\"timestamp\":\"\(SyntheticCodex.stamp(3))\",\"type\":\"session_meta\",\"payload\":\(meta)}",
                     "{\"timestamp\":\"\(SyntheticCodex.stamp(3))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}",
                     "{\"timestamp\":\"\(SyntheticCodex.stamp(15))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\"}}"]
        try Data((lines[0] + "\n" + lines[1] + "\n").utf8).write(to: child)
        poll(engine, clock, at: 4)
        #expect(engine.snapshot.running.count == 1)
        #expect(engine.snapshot.running.first?.subagents == 1)
        let handle = try FileHandle(forWritingTo: child)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines[2] + "\n").utf8))
        try handle.close()
        poll(engine, clock, at: 16)
        #expect(engine.snapshot.attention.isEmpty, "a subthread's finished turn does not enter")
        #expect(recorder.requests.isEmpty)
        #expect(engine.snapshot.running.first?.subagents == 0)
    }
}
