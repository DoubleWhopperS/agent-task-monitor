import Foundation
import Testing
@testable import MonitorCore

/// AC13 (hosted sessions and subagents) and the 仅基础监测 level: shown while running, never in
/// 「等你处理」, never notified.
@Suite struct HostedSessionTests {
    /// Runs a 60 s turn that ends in `end` and returns the engine and its notifications.
    private func runTurn(runtime: Runtime, entry: Entry, end: SessionState) -> (MonitorEngine, NotificationRecorder) {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        engine.feed([session("s", .running, runtime: runtime, entry: entry, turnStart: start, status: start)], at: clock)
        clock.advance(30)
        engine.feed([session("s", .waiting, runtime: runtime, entry: entry, turnStart: start, status: clock.now)], at: clock)
        clock.advance(30)
        engine.feed([session("s", end, runtime: runtime, entry: entry, turnStart: start, status: clock.now)], at: clock)
        clock.advance(3600)
        engine.tick(now: clock.now)
        return (engine, notes)
    }

    @Test func hostedSessionsNeverEnterAndAreNeverNotified() {
        for runtime in [Runtime.claudeCode, .codex] {
            for end in [SessionState.completed, .aborted] {
                let (engine, notes) = runTurn(runtime: runtime, entry: .hosted, end: end)
                #expect(engine.snapshot.attention.isEmpty, "\(runtime) \(end)")
                #expect(notes.requests.isEmpty, "\(runtime) \(end)")
            }
        }
    }

    @Test func hostedSessionIsShownRunningWithItsBadge() {
        let clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("s", .running, entry: .hosted)], at: clock)
        #expect(engine.snapshot.running.first?.level == .hosted)
        let card = PanelModel(snapshot: engine.snapshot, now: clock.now).running.first
        #expect(card?.badges == ["托管"])
        #expect(card?.source == "Claude Code")
    }

    @Test func basicOnlySessionsNeverEnterAndAreNeverNotified() {
        let cases: [(Runtime, Entry)] = [(.antigravity, .cli), (.antigravity, .gui), (.claudeCode, .gui), (.codex, .gui), (.claudeCode, .unknown)]
        for (runtime, entry) in cases {
            for end in [SessionState.completed, .aborted] {
                let (engine, notes) = runTurn(runtime: runtime, entry: entry, end: end)
                #expect(engine.snapshot.attention.isEmpty, "\(runtime) \(entry) \(end)")
                #expect(notes.requests.isEmpty, "\(runtime) \(entry) \(end)")
            }
        }
        let clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("s", .running, runtime: .antigravity, entry: .cli)], at: clock)
        #expect(PanelModel(snapshot: engine.snapshot, now: clock.now).running.first?.badges == ["仅基础监测"])
    }

    @Test func subagentsCountOnlyInTheParentCard() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        let parent = session("parent", .running, turnStart: start, status: start)
        let children = [
            session("child-1", .running, turnStart: start, subagent: true, parent: "parent"),
            session("child-2", .waiting, turnStart: start, subagent: true, parent: "parent"),
            session("child-3", .completed, turnStart: start, subagent: true, parent: "parent"),
        ]
        engine.feed([parent] + children, at: clock)
        clock.advance(60)
        engine.feed([parent] + children.map { var done = $0; done.state = .completed; done.statusUpdatedAt = clock.now; return done }, at: clock)
        #expect(engine.snapshot.running.count == 1)
        #expect(engine.snapshot.attention.isEmpty, "a finished subagent is not a finished task")
        #expect(notes.requests.isEmpty)

        engine.feed([parent] + children, at: clock)
        #expect(engine.snapshot.running.map(\.subagents) == [2])
        #expect(PanelModel(snapshot: engine.snapshot, now: clock.now).running.first?.subagentText == "含 2 个子会话")
        #expect(engine.snapshot.runtimes.first { $0.runtime == .claudeCode }?.sessions == 1)
    }

    @Test func subagentsOfAParentInAttentionAreNotShownAsTheirOwnCards() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("parent", .waiting),
                     session("child", .running, subagent: true, parent: "parent")], at: clock)
        clock.advance(2)
        engine.feed([session("parent", .waiting),
                     session("child", .running, subagent: true, parent: "parent")], at: clock)
        #expect(engine.snapshot.attention.count == 1)
        #expect(engine.snapshot.running.isEmpty)
    }

    /// Review of cfb55e8, item 5: a parent waiting for the user still shows its running subagents.
    @Test func parentInAttentionShowsItsRunningSubagents() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let child = session("child", .running, subagent: true, parent: "parent")
        engine.feed([session("parent", .waiting), child], at: clock)
        let card = PanelModel(snapshot: engine.snapshot, now: clock.now).attention
        #expect(card.map(\.subagentText) == ["含 1 个子会话"])
        #expect(engine.snapshot.running.isEmpty, "the subagent has no card of its own")
        #expect(notes.requests.count == 1, "only the parent is notified")
        clock.advance(20)
        var done = child
        done.state = .completed
        done.statusUpdatedAt = clock.now
        engine.feed([session("parent", .waiting), done], at: clock)
        #expect(PanelModel(snapshot: engine.snapshot, now: clock.now).attention.map(\.subagentText) == [""])
        #expect(notes.requests.count == 1)
    }
}
