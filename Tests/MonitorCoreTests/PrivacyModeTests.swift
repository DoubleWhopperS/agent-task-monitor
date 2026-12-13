import Foundation
import Testing
@testable import MonitorCore

/// AC15: in privacy mode the cards' title and summary are empty; runtime, project, status and times stay.
@Suite struct PrivacyModeTests {
    let snapshot = DemoData.snapshot()

    /// Every text a card shows, in the order the panel draws them.
    private func texts(_ panel: PanelModel) -> [String] {
        panel.attention.flatMap { [$0.source, $0.project, $0.title, $0.summary, $0.statusText, $0.subagentText] }
            + panel.running.flatMap { [$0.source, $0.project, $0.title, $0.summary, $0.runningText, $0.lastActiveText, $0.subagentText] + $0.badges }
            + panel.handled.flatMap { [$0.project, $0.statusText] }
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
        #expect(privacy.attention == open.attention.map(strip), "only title and summary change")
        #expect(privacy.running == open.running.map(strip))
        #expect(privacy.handled == open.handled)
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
