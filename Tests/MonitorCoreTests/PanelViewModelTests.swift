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
