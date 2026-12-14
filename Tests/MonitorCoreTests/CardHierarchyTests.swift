import Foundation
import Testing
@testable import MonitorCore

/// The card hierarchy of the three sections: a card's first, boldest line (`headline`) is the session's title;
/// without one, the start time and id prefix when its runtime and project have other untitled cards, else the
/// project; in privacy mode always the project. The project then moves to the smaller, fainter `detail`, empty
/// when it already is the headline. Synthetic titles and ids only.
@Suite struct CardHierarchyTests {
    static let now = PanelViewModelTests.noon

    /// `(key, runtime, project, title, session id, started minutes before noon)`.
    typealias Session = (key: String, runtime: Runtime, project: String, title: String?, id: String, startedAgo: Double)

    /// One 「等你处理」 entry per `waiting` session, one running card per `running` session and one 「近期已处理」
    /// entry per `handled` session, with their titles and labels as the runtimes would report them.
    static func snapshot(waiting: [Session] = [], running: [Session] = [], handled: [Session] = []) -> MonitorSnapshot {
        var labels: [String: SessionLabel] = [:]
        for session in waiting + running + handled {
            labels[session.key] = SessionLabel(title: session.title, sessionID: session.id,
                                               startedAt: now.addingTimeInterval(-session.startedAgo * 60))
        }
        func entry(_ session: Session, handled: Bool) -> AttentionEntry {
            AttentionEntry(id: "entry-\(session.key)", sessionKey: session.key, cwdKey: nil, runtime: session.runtime, entry: .cli,
                           project: session.project, reason: .completed, turnStartedAt: nil, statusAt: nil,
                           enteredAt: now.addingTimeInterval(-600),
                           handledAt: handled ? now.addingTimeInterval(-120) : nil, handledBy: handled ? .markedHandled : nil)
        }
        return MonitorSnapshot(
            takenAt: now,
            attention: waiting.map { entry($0, handled: false) },
            running: running.map { session in
                RunningItem(id: session.key, cwdKey: nil, runtime: session.runtime, entry: .cli, level: .full, project: session.project,
                            state: .running, since: now.addingTimeInterval(-120), lastActiveAt: now, subagents: 0)
            },
            handled: handled.map { entry($0, handled: true) },
            runtimes: [], labels: labels)
    }

    static func panel(_ snapshot: MonitorSnapshot, privacy: Bool = false) -> PanelModel {
        PanelModel(snapshot: snapshot, now: now, privacy: privacy, timeZone: PanelViewModelTests.utc)
    }

    /// `[headline, detail]` of each card of a section.
    static func lines(_ cards: [some PanelCard]) -> [[String]] {
        cards.map { [$0.headline, $0.detail] }
    }

    @Test func aTitledCardShowsItsTitleFirstAndItsProjectSecond() {
        let panel = Self.panel(Self.snapshot(
            waiting: [("a", .claudeCode, "notes-app", "Synthetic waiting task", "3f9a1c77-0000-4000-8000-000000000001", 30)],
            running: [("b", .claudeCode, "notes-app", "Synthetic running task", "b41e0d02-0000-4000-8000-000000000002", 20),
                      ("c", .claudeCode, "notes-app", nil, "c0ffee00-0000-4000-8000-000000000003", 10)],
            handled: [("d", .codex, "billing-api", "Synthetic handled task", "019b2c5e-7a10-7000-8000-000000000004", 90)]))
        #expect(Self.lines(panel.attention) == [["Synthetic waiting task", "notes-app"]])
        #expect(Self.lines(panel.running.filter { $0.id == "b" }) == [["Synthetic running task", "notes-app"]],
                "a title wins over the start time and id, even beside an untitled card of its project")
        #expect(Self.lines(panel.handled) == [["Synthetic handled task", "billing-api"]])
    }

    @Test func theOnlyUntitledCardOfItsProjectShowsTheProjectFirstAndNothingSecond() {
        let panel = Self.panel(Self.snapshot(
            waiting: [("a", .claudeCode, "notes-app", nil, "3f9a1c77-0000-4000-8000-000000000001", 30)],
            running: [("b", .codex, "notes-app", nil, "019b2c5e-7a10-7000-8000-000000000002", 20), // another runtime
                      ("c", .claudeCode, "image-tagger", nil, "b41e0d02-0000-4000-8000-000000000003", 10)], // another project
            // The 「近期已处理」 cards are told apart among themselves: a handled card of a project with a card above is alone.
            handled: [("d", .claudeCode, "notes-app", nil, "c0ffee00-0000-4000-8000-000000000004", 90)]))
        #expect(Self.lines(panel.attention) == [["notes-app", ""]])
        #expect(Self.lines(panel.running) == [["notes-app", ""], ["image-tagger", ""]])
        #expect(Self.lines(panel.handled) == [["notes-app", ""]])
    }

    @Test func untitledCardsOfOneProjectShowTheirStartAndIdFirstAndTheProjectSecond() {
        let panel = Self.panel(Self.snapshot(
            waiting: [("a", .claudeCode, "notes-app", nil, "3f9a1c77-0000-4000-8000-000000000001", 118)],
            running: [("b", .claudeCode, "notes-app", nil, "b41e0d02-0000-4000-8000-000000000002", 30)],
            // Same minute, same first 6 characters: numbered in the order of their ids.
            handled: [("d", .codex, "billing-api", nil, "019b2c5e-7a3f-7000-8000-000000000004", 200),
                      ("c", .codex, "billing-api", nil, "019b2c5e-7a10-7000-8000-000000000003", 200)]))
        #expect(Self.lines(panel.attention) == [["10:02 开始 · 3f9a1c", "notes-app"]])
        #expect(Self.lines(panel.running) == [["11:30 开始 · b41e0d", "notes-app"]])
        #expect(Self.lines(panel.handled) == [["08:40 开始 · 019b2c（2）", "billing-api"], ["08:40 开始 · 019b2c（1）", "billing-api"]])
    }

    @Test func privacyModeShowsTheProjectFirstAndHidesTitlesAndIds() {
        let snapshot = Self.snapshot(
            waiting: [("a", .claudeCode, "notes-app", "Synthetic waiting task", "3f9a1c77-0000-4000-8000-000000000001", 118),
                      ("b", .claudeCode, "notes-app", nil, "b41e0d02-0000-4000-8000-000000000002", 30)],
            running: [("c", .claudeCode, "notes-app", nil, "c0ffee00-0000-4000-8000-000000000003", 20),
                      ("d", .codex, "search-index", "Synthetic running task", "019b2d00-0000-7000-8000-000000000004", 15)],
            handled: [("e", .codex, "billing-api", nil, "019b2c5e-7a10-7000-8000-000000000005", 200),
                      ("f", .codex, "billing-api", nil, "019b2c5e-7a3f-7000-8000-000000000006", 200),
                      ("g", .claudeCode, "docs-site", "Synthetic handled task", "d0c5d0c5-0000-4000-8000-000000000007", 90)])
        // Without privacy mode these cards lead with titles and ids.
        let open = Self.panel(snapshot)
        let openHeadlines = (Self.lines(open.attention) + Self.lines(open.running) + Self.lines(open.handled)).map { $0[0] }
        #expect(openHeadlines.contains("Synthetic waiting task") && openHeadlines.contains("Synthetic handled task"))
        #expect(openHeadlines.contains("11:30 开始 · b41e0d") && openHeadlines.contains("08:40 开始 · 019b2c（1）"))

        let privacy = Self.panel(snapshot, privacy: true)
        #expect(Self.lines(privacy.attention) == [["notes-app", ""], ["notes-app", ""]])
        #expect(Self.lines(privacy.running) == [["notes-app", ""], ["search-index", ""]])
        #expect(Self.lines(privacy.handled) == [["billing-api", ""], ["billing-api", ""], ["docs-site", ""]])
        // What privacy mode hides is unchanged: title, id prefix and summary.
        #expect(privacy.attention.allSatisfy { $0.title.isEmpty && $0.identity.isEmpty && $0.summary.isEmpty })
        #expect(privacy.running.allSatisfy { $0.title.isEmpty && $0.identity.isEmpty && $0.summary.isEmpty })
        #expect(privacy.handled.allSatisfy { $0.title.isEmpty && $0.identity.isEmpty })
        let shown = (Self.lines(privacy.attention) + Self.lines(privacy.running) + Self.lines(privacy.handled)).joined().joined(separator: "\n")
        for hidden in ["Synthetic", "3f9a1c", "b41e0d", "c0ffee", "019b2c", "019b2d", "d0c5d0", "开始"] {
            #expect(!shown.contains(hidden), "\(hidden)")
        }
    }

    /// The app draws `headline` as each card's first line, in the boldest type of the card, at most two lines and
    /// then an ellipsis; the project only as `detail`, smaller and fainter.
    @Test func theCardsDrawTheHeadlineFirstAndBoldest() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/AgentTaskMonitor/PanelView.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        func body(of view: String) throws -> Substring {
            let start = try #require(text.range(of: "struct \(view): View {"))
            let end = try #require(text.range(of: "\n}\n", range: start.upperBound..<text.endIndex))
            return text[start.upperBound..<end.lowerBound]
        }
        for view in ["AttentionCardView", "RunningCardView", "HandledRow"] {
            let card = try body(of: view)
            let headline = try #require(card.range(of: "CardHeadline(text: card.headline)"), "\(view)")
            let firstText = try #require(card.range(of: #"(Text\(|RuntimeBadge\(|Circle\(\)|CardDetail\(|CardSummary\()"#, options: .regularExpression))
            #expect(headline.lowerBound < firstText.lowerBound, "\(view): the headline comes first")
            #expect(card.contains("card.detail"), "\(view): the project as the secondary line")
            #expect(!card.contains("card.project") && !card.contains("card.title") && !card.contains("card.identity"), "\(view)")
            #expect(!card.contains("weight: .semibold") && !card.contains("weight: .bold") && !card.contains("size: 13"),
                    "\(view): nothing else as bold or as large")
        }
        let headline = try body(of: "CardHeadline")
        #expect(headline.contains(".font(.system(size: 13, weight: .semibold))"))
        #expect(headline.contains(".lineLimit(2).truncationMode(.tail)"))
        for part in ["CardDetail", "CardSummary"] {
            let small = try body(of: part)
            #expect(small.contains(".font(.system(size: 11)).foregroundStyle(.secondary)"), "\(part)")
        }
    }
}
