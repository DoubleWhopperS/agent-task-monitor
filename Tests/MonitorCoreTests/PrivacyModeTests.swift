import Foundation
import Testing
@testable import MonitorCore

/// AC15: in privacy mode the cards' title and summary are empty; runtime, project, status and times stay.
@Suite struct PrivacyModeTests {
    let snapshot = DemoData.snapshot()

    /// Every text a card holds, the lines the panel draws (`headline`, `detail`) among them.
    private func texts(_ panel: PanelModel) -> [String] {
        panel.attention.flatMap { [$0.headline, $0.detail, $0.source, $0.project, $0.title, $0.identity, $0.summary, $0.statusText, $0.subagentText] }
            + panel.running.flatMap { [$0.headline, $0.detail, $0.source, $0.project, $0.title, $0.identity, $0.summary, $0.runningText, $0.lastActiveText, $0.subagentText] + $0.badges }
            + panel.handled.flatMap { [$0.headline, $0.detail, $0.project, $0.title, $0.identity, $0.statusText] }
    }

    @Test func theDemoHasTitlesAndSummariesToHide() {
        let panel = PanelModel(snapshot: snapshot, now: DemoData.now)
        #expect(panel.attention.allSatisfy { !$0.title.isEmpty && !$0.summary.isEmpty })
        #expect(panel.running.contains { !$0.title.isEmpty })
        #expect(DemoData.titles.allSatisfy { title in texts(panel).contains(title) })
    }

    @Test func privacyModeEmptiesTitleAndSummary() {
        let panel = PanelModel(snapshot: snapshot, now: DemoData.now, privacy: true)
        #expect(panel.privacy)
        #expect(panel.attention.allSatisfy { $0.title.isEmpty && $0.summary.isEmpty })
        #expect(panel.running.allSatisfy { $0.title.isEmpty && $0.summary.isEmpty })
    }

    @Test func privacyModeKeepsRuntimeProjectStatusAndTimes() {
        let open = PanelModel(snapshot: snapshot, now: DemoData.now)
        let privacy = PanelModel(snapshot: snapshot, now: DemoData.now, privacy: true)
        func strip(_ card: AttentionCard) -> AttentionCard {
            var card = card
            card.title = ""
            card.summary = ""
            return card
        }
        func strip(_ card: RunningCard) -> RunningCard {
            var card = card
            card.title = ""
            card.summary = ""
            return card
        }
        func strip(_ card: HandledCard) -> HandledCard {
            var card = card
            card.title = ""
            return card
        }
        #expect(privacy.attention == open.attention.map(strip), "only title and summary change")
        #expect(privacy.running == open.running.map(strip))
        #expect(privacy.handled == open.handled.map(strip))
        #expect(open.handled.contains { !$0.title.isEmpty }, "the demo has a handled card with a title to hide")
        #expect(privacy.attention.allSatisfy { !$0.project.isEmpty && !$0.statusText.isEmpty && !$0.source.isEmpty })
        #expect(privacy.attention.map(\.statusText).contains("已完成 · 已等 28 分钟"))
        #expect(privacy.running.allSatisfy { !$0.project.isEmpty && !$0.runningText.isEmpty })
    }

    @Test func noDemoTitleOrSummaryIsLeftAnywhereInPrivacyMode() {
        let shown = texts(PanelModel(snapshot: snapshot, now: DemoData.now, privacy: true)).joined(separator: "\n")
        for title in DemoData.titles {
            #expect(!shown.contains(title), "\(title)")
        }
        let summaries = snapshot.attention.compactMap(\.summary) + snapshot.running.compactMap(\.summary)
        #expect(!summaries.isEmpty)
        for summary in summaries {
            #expect(!shown.contains(summary), "\(summary)")
        }
    }

    @Test func liveCardsHaveNoTitleWithOrWithoutPrivacy() {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start)], at: clock)
        clock.advance(12)
        engine.feed([session("a", .completed, turnStart: start, status: clock.now)], at: clock)
        for privacy in [false, true] {
            let panel = PanelModel(snapshot: engine.snapshot, now: clock.now, privacy: privacy)
            #expect(panel.attention.count == 1)
            #expect(panel.attention.allSatisfy { $0.title.isEmpty && $0.summary.isEmpty },
                    "no data source records a task title: conversation text is never read")
            #expect(panel.attention.first?.project == "demo-project")
        }
    }

    @Test func thePrivacySettingIsKept() {
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        var preferences = Preferences.default
        preferences.privacyMode = true
        engine.setPreferences(preferences)
        #expect(store.loadPreferences().privacyMode)
    }
}

/// AC22 (PLAN v3 C1, C2-A): privacy mode keeps titles and id prefixes off cards and notifications; otherwise the
/// notification carries the title as 「项目名 · 标题 · 已完成」 and never an id.
extension PrivacyModeTests {
    @Test func privacyModeHidesTitlesAndIdPrefixesOnCards() {
        let snapshot = PanelViewModelTests.snapshot(running: [
            ("a", .claudeCode, "notes-app", "Synthetic task", "3f9a1c77-0000-4000-8000-000000000001", 50),
            ("b", .claudeCode, "notes-app", nil, "b41e0d02-0000-4000-8000-000000000002", 40),
            ("c", .claudeCode, "notes-app", nil, "c0ffee00-0000-4000-8000-000000000003", 30),
        ])
        let open = PanelViewModelTests.panel(snapshot)
        #expect(open.running.filter { !$0.identity.isEmpty }.count == 2)
        let privacy = PanelViewModelTests.panel(snapshot, privacy: true)
        #expect(privacy.running.allSatisfy { $0.title.isEmpty && $0.identity.isEmpty })
        let shown = privacy.running.flatMap { [$0.source, $0.project, $0.title, $0.identity, $0.runningText, $0.lastActiveText] + $0.badges }
        #expect(!shown.contains { $0.contains("Synthetic") || $0.contains("b41e0d") || $0.contains("c0ffee") })
    }

    /// A Claude desktop session with a title finishes a long turn, then waits through a reminder.
    private func notifications(privacy: Bool, title: String?) throws -> [NotificationRequest] {
        let claude = try SyntheticClaude()
        try claude.write(pid: 701, status: "busy", at: 1, entrypoint: "claude-desktop", cwd: "/work/notes-app", name: title)
        let (engine, recorder) = makeEngine([claude.probe(alive: [701])])
        var preferences = Preferences.default
        preferences.privacyMode = privacy
        engine.setPreferences(preferences, now: syntheticBase)
        engine.poll(now: syntheticBase.addingTimeInterval(2))
        try claude.write(pid: 701, status: "idle", at: 13, entrypoint: "claude-desktop", cwd: "/work/notes-app", name: title)
        engine.poll(now: syntheticBase.addingTimeInterval(14))
        engine.poll(now: syntheticBase.addingTimeInterval(14 + 15 * 60 + 1))
        #expect(recorder.requests.map(\.kind) == [.first, .reminder])
        return recorder.requests
    }

    @Test func notificationsCarryTheTitleOutsidePrivacyMode() throws {
        let requests = try notifications(privacy: false, title: "Synthetic desktop task")
        #expect(requests.allSatisfy { $0.title == "Synthetic desktop task" })
        #expect(requests.map(\.content.title) == ["notes-app · Synthetic desktop task · 已完成", "notes-app · Synthetic desktop task · 已完成"])
        #expect(requests.first?.content.body == "Claude Code 的任务等你处理")
    }

    @Test func privacyModeKeepsTheTitleOutOfNotifications() throws {
        let requests = try notifications(privacy: true, title: "Synthetic desktop task")
        #expect(requests.allSatisfy { $0.title == nil })
        for request in requests {
            let text = request.content.title + "\n" + request.content.body
            #expect(!text.contains("Synthetic"))
            #expect(request.content.title == "notes-app · 已完成")
        }
    }

    @Test func notificationsNeverCarryAnIdPrefix() throws {
        for privacy in [false, true] {
            let requests = try notifications(privacy: privacy, title: nil)
            let prefix = String(uuid(701).filter { $0 != "-" }.prefix(6))
            for request in requests {
                #expect(request.content.title == "notes-app · 已完成")
                #expect(!(request.content.title + request.content.body).contains(prefix))
            }
        }
    }
}
