import Foundation
import Testing
@testable import MonitorCore

/// AC7: section order, card contents, sorting by waiting time and the runtime filter.
@Suite struct PanelViewModelTests {
    let model = PanelModel(snapshot: DemoData.snapshot(), now: DemoData.now)

    @Test func sectionsInOrderWithHandledCollapsed() {
        #expect(PanelModel.sections.map(\.title) == ["等你处理", "正在运行", "近期已处理"])
        #expect(PanelModel.handledCollapsedByDefault)
    }

    @Test func attentionSortedByWaitingTimeLongestFirst() {
        #expect(model.attention.map(\.project) == ["notes-app", "image-tagger", "billing-api"])
        let minutes: [TimeInterval] = [28, 12, 3]
        #expect(model.attention.map(\.waited) == minutes.map { $0 * 60 })
    }

    @Test func attentionCardShowsRuntimeProjectReasonAndWait() {
        let card = model.attention[0]
        #expect(card.source == "Claude Code · CLI")
        #expect(card.project == "notes-app")
        #expect(card.statusText == "已完成 · 已等 28 分钟")
        #expect(model.attention[1].statusText == "等待确认 · 已等 12 分钟")
        #expect(model.attention[2].statusText == "异常中断 · 已等 3 分钟")
    }

    @Test func runningCardShowsRuntimeProjectDurationAndLastActive() {
        #expect(model.running.map(\.project) == ["search-index", "landing-page", "docs-site", "release-bot"])
        let card = model.running[0]
        #expect(card.source == "Codex · CLI")
        #expect(card.runningText == "已运行 42 分钟")
        #expect(card.lastActiveText == "最近活跃 刚刚")
        #expect(card.subagentText == "含 2 个子会话")
        #expect(model.running[1].badges == ["仅基础监测"])
        #expect(model.running[1].lastActiveText == "最近活跃 4 分钟前")
        #expect(model.running[3].badges == ["托管"])
    }

    @Test func filterByRuntimeAppliesToEverySection() {
        let codex = PanelModel(snapshot: DemoData.snapshot(), filter: .codex, now: DemoData.now)
        #expect(codex.attention.map(\.project) == ["billing-api"])
        #expect(codex.running.map(\.project) == ["search-index"])
        #expect(codex.handled.map(\.project) == ["cli-tools"])
        let claude = PanelModel(snapshot: DemoData.snapshot(), filter: .claudeCode, now: DemoData.now)
        #expect(claude.attention.allSatisfy { $0.runtime == .claudeCode })
        #expect(claude.running.allSatisfy { $0.runtime == .claudeCode })
        #expect(claude.counts.attention == 2)
        #expect(claude.counts.running == 2)
        #expect(claude.counts.handled == 1)
        let antigravity = PanelModel(snapshot: DemoData.snapshot(), filter: .antigravity, now: DemoData.now)
        #expect(antigravity.attention.isEmpty)
        #expect(antigravity.running.map(\.project) == ["landing-page"])
    }

    @Test func handledCardSaysHowAndWhen() {
        #expect(model.handled.map(\.statusText) == ["已完成 · 手动标记 · 9 分钟前", "已完成 · 已在会话中继续 · 35 分钟前"])
    }

    @Test func durations() {
        #expect(PanelModel.duration(59) == "不到 1 分钟")
        #expect(PanelModel.duration(12 * 60 + 30) == "12 分钟")
        #expect(PanelModel.duration(120 * 60) == "2 小时")
        #expect(PanelModel.duration(125 * 60) == "2 小时 5 分钟")
        #expect(PanelModel.ago(30) == "刚刚")
        #expect(PanelModel.ago(3 * 3600 + 5) == "3 小时前")
    }

    @Test func sortingFollowsTheEngine() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        engine.feed([session("early", .waiting, cwd: "/w/early")], at: clock)
        clock.advance(300)
        engine.feed([session("early", .waiting, cwd: "/w/early"), session("late", .waiting, cwd: "/w/late")], at: clock)
        clock.advance(60)
        let panel = PanelModel(snapshot: engine.snapshot, now: clock.now)
        #expect(panel.attention.map(\.project) == ["early", "late"])
        #expect(panel.attention.map(\.statusText) == ["等待确认 · 已等 6 分钟", "等待确认 · 已等 1 分钟"])
    }
}

/// AC20 (PLAN v3 C1): cards without a title in the same runtime and project show when their session started and
/// the start of its id, all different; a card with a title, or the only untitled one, shows no id.
extension PanelViewModelTests {
    /// 2026-01-15T12:00:00Z.
    static let noon = syntheticBase.addingTimeInterval(2 * 3600)
    static let utc = TimeZone(identifier: "UTC")!

    /// A snapshot with one 「等你处理」 entry per `waiting` session and one running card per `running` session.
    /// Each session is `(key, runtime, project, title, session id, started minutes before noon)`.
    typealias Card = (key: String, runtime: Runtime, project: String, title: String?, id: String, startedAgo: Double)

    static func snapshot(waiting: [Card] = [], running: [Card] = []) -> MonitorSnapshot {
        let now = noon
        var labels: [String: SessionLabel] = [:]
        for card in waiting + running {
            labels[card.key] = SessionLabel(title: card.title, sessionID: card.id, startedAt: now.addingTimeInterval(-card.startedAgo * 60))
        }
        return MonitorSnapshot(
            takenAt: now,
            attention: waiting.map { card in
                AttentionEntry(id: "entry-\(card.key)", sessionKey: card.key, cwdKey: nil, runtime: card.runtime, entry: .desktop,
                               project: card.project, reason: .completed, turnStartedAt: nil, statusAt: nil, enteredAt: now.addingTimeInterval(-60))
            },
            running: running.map { card in
                RunningItem(id: card.key, cwdKey: nil, runtime: card.runtime, entry: .cli, level: .full, project: card.project,
                            state: .running, since: now.addingTimeInterval(-120), lastActiveAt: now, subagents: 0)
            },
            handled: [], runtimes: [], labels: labels)
    }

    static func panel(_ snapshot: MonitorSnapshot, privacy: Bool = false) -> PanelModel {
        PanelModel(snapshot: snapshot, now: noon, privacy: privacy, timeZone: utc)
    }

    @Test func untitledCardsOfOneProjectShowStartTimeAndIdPrefix() {
        let panel = Self.panel(Self.snapshot(
            waiting: [("a", .claudeCode, "notes-app", nil, "3f9a1c77-0000-4000-8000-000000000001", 118)],
            running: [("b", .claudeCode, "notes-app", nil, "b41e0d02-0000-4000-8000-000000000002", 30)]))
        #expect(panel.attention.map(\.identity) == ["10:02 开始 · 3f9a1c"])
        #expect(panel.running.map(\.identity) == ["11:30 开始 · b41e0d"])
    }

    @Test func aTitledCardOrALoneUntitledCardShowsNoId() {
        let panel = Self.panel(Self.snapshot(running: [
            ("a", .claudeCode, "notes-app", "Synthetic task", "3f9a1c77-0000-4000-8000-000000000001", 50),
            ("b", .claudeCode, "notes-app", nil, "b41e0d02-0000-4000-8000-000000000002", 40),
            ("c", .codex, "notes-app", nil, "019b2c5e-0000-7000-8000-000000000003", 30), // another runtime
            ("d", .claudeCode, "image-tagger", nil, "c0ffee00-0000-4000-8000-000000000004", 20), // another project
        ]))
        #expect(panel.running.allSatisfy { $0.identity.isEmpty })
        #expect(panel.running.first { $0.id == "a" }?.title == "Synthetic task")
    }

    /// Codex ids begin with their creation time: sessions started within the same minute share more than the
    /// first 6 characters, so the prefix grows until the labels differ.
    @Test func idsThatShareTheirStartGetALongerPrefix() {
        let panel = Self.panel(Self.snapshot(running: [
            ("a", .codex, "billing-api", nil, "019b2c5e-7a10-7000-8000-000000000001", 10),
            ("b", .codex, "billing-api", nil, "019b2c5e-7a3f-7000-8000-000000000002", 10),
            ("c", .codex, "billing-api", nil, "019b2c11-0000-7000-8000-000000000003", 45),
        ]))
        let identities = panel.running.map(\.identity)
        #expect(Set(identities).count == 3, "\(identities)")
        // a and b first differ at the 11th character: the whole group shows 11.
        #expect(panel.running.first { $0.id == "a" }?.identity == "11:50 开始 · 019b2c5e7a1")
        #expect(panel.running.first { $0.id == "b" }?.identity == "11:50 开始 · 019b2c5e7a3")
        #expect(panel.running.first { $0.id == "c" }?.identity == "11:15 开始 · 019b2c11000")
    }

    @Test func aSessionStartedOnAnotherDayShowsTheDate() {
        #expect(PanelModel.startText(Self.noon.addingTimeInterval(-26 * 3600), now: Self.noon, timeZone: Self.utc) == "1月14日 10:00 开始")
        #expect(PanelModel.startText(nil, now: Self.noon, timeZone: Self.utc) == "开始时间未知")
    }
}
