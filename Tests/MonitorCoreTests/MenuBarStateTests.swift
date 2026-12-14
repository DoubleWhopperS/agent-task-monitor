import Foundation
import Testing
@testable import MonitorCore

/// AC5: three menu bar states with counts.
@Suite struct MenuBarStateTests {
    @Test func noTasksIsIdle() {
        let state = MenuBarState(snapshot: .empty)
        #expect(state == .idle)
        #expect(state.title == "")
    }

    @Test func runningOnlyShowsTheRunningCount() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("a", .running), session("b", .running, runtime: .codex),
                     session("c", .running, entry: .hosted)], at: clock)
        clock.advance(2)
        let state = MenuBarState(snapshot: engine.snapshot)
        #expect(state == .running(3))
        #expect(state.title == "3")
    }

    @Test func attentionWinsAndShowsItsCount() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start), session("b", .running), session("c", .running)], at: clock)
        clock.advance(20)
        engine.feed([session("a", .completed, turnStart: start, status: clock.now), session("b", .waiting),
                     session("c", .running)], at: clock)
        let state = MenuBarState(snapshot: engine.snapshot)
        #expect(state == .attention(2))
        #expect(state.title == "2")
        #expect(state.accessibilityLabel.contains("等你处理"))
    }

    @Test func eachStateHasItsOwnIcon() {
        let symbols = [MenuBarState.idle, .running(1), .attention(1)].map(\.symbolName)
        #expect(Set(symbols).count == 3)
    }

    @Test func staysAttentionUntilEveryEntryIsHandled() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("a", .waiting), session("b", .waiting)], at: clock)
        engine.markHandled(id: engine.snapshot.attention[0].id, by: .markedHandled, now: clock.now)
        #expect(MenuBarState(snapshot: engine.snapshot) == .attention(1))
        engine.markHandled(id: engine.snapshot.attention[0].id, by: .openedCard, now: clock.now)
        clock.advance(2)
        engine.feed([session("a", .waiting), session("b", .waiting)], at: clock)
        #expect(engine.snapshot.attention.isEmpty, "handled prompts do not come back")
        #expect(MenuBarState(snapshot: engine.snapshot) == .running(2), "still active, shown as running")
    }
}
