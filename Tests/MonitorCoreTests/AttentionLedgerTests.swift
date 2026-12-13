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
}
