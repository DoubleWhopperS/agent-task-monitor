import Foundation

/// What the menu bar shows: nothing active, only running tasks (with their count), or tasks waiting for
/// the user (with their count, highlighted). It stays `attention` until every entry is handled.
public enum MenuBarState: Equatable, Sendable {
    case idle
    case running(Int)
    case attention(Int)

    public init(snapshot: MonitorSnapshot) {
        if !snapshot.attention.isEmpty {
            self = .attention(snapshot.attention.count)
        } else if !snapshot.running.isEmpty {
            self = .running(snapshot.running.count)
        } else {
            self = .idle
        }
    }

    /// Text next to the icon.
    public var title: String {
        switch self {
        case .idle: return ""
        case .running(let count), .attention(let count): return "\(count)"
        }
    }

    /// SF Symbol of the menu bar icon; each state has its own.
    public var symbolName: String {
        switch self {
        case .idle: return "circle.dotted"
        case .running: return "circle.dashed.inset.filled"
        case .attention: return "exclamationmark.circle.fill"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .idle: return "没有运行中或等你处理的任务"
        case .running(let count): return "\(count) 个任务正在运行"
        case .attention(let count): return "\(count) 个任务等你处理"
        }
    }
}

public enum RuntimeFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case claudeCode
    case codex
    case antigravity

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部"
        case .claudeCode: return Runtime.claudeCode.displayName
        case .codex: return Runtime.codex.displayName
        case .antigravity: return Runtime.antigravity.displayName
        }
    }

    func includes(_ runtime: Runtime) -> Bool {
        switch self {
        case .all: return true
        case .claudeCode: return runtime == .claudeCode
        case .codex: return runtime == .codex
        case .antigravity: return runtime == .antigravity
        }
    }
}

public enum PanelSection: String, CaseIterable, Sendable {
    case attention
    case running
    case handled

    public var title: String {
        switch self {
        case .attention: return "等你处理"
        case .running: return "正在运行"
        case .handled: return "近期已处理"
        }
    }
}

/// The card hierarchy shared by the three sections: the first, boldest line (`headline`) is the session's title;
/// without one, what tells the card apart from the other untitled cards of its runtime and project (`identity`);
/// else the project, as for the only such card and in privacy mode. The project otherwise moves to the smaller,
/// fainter `detail`, which is empty when the project already is the headline.
public protocol PanelCard {
    var project: String { get }
    var title: String { get }
    var identity: String { get }
}

extension PanelCard {
    public var headline: String {
        if !title.isEmpty { return title }
        if !identity.isEmpty { return identity }
        return project
    }

    public var detail: String {
        title.isEmpty && identity.isEmpty ? "" : project
    }
}

public struct AttentionCard: PanelCard, Equatable, Identifiable, Sendable {
    public var id: String
    public var runtime: Runtime
    public var source: String
    public var project: String
    /// Task title and latest step; empty when the source has none, and always in privacy mode.
    public var title: String
    public var summary: String
    /// For a card without a title among two or more such cards of the same runtime and project: when the
    /// session started and the start of its id, e.g. 「14:02 开始 · 3f9a1c」. Empty otherwise and in privacy mode.
    public var identity: String = ""
    public var reason: AttentionReason
    public var waited: TimeInterval
    /// e.g. 「已完成 · 已等 28 分钟」
    public var statusText: String
    /// e.g. 「含 1 个子会话」, empty without active subagents
    public var subagentText: String
}

public struct RunningCard: PanelCard, Equatable, Identifiable, Sendable {
    public var id: String
    public var runtime: Runtime
    public var source: String
    public var project: String
    /// Task title and latest step; empty when the source has none, and always in privacy mode.
    public var title: String
    public var summary: String
    /// See `AttentionCard.identity`.
    public var identity: String = ""
    public var running: TimeInterval
    /// e.g. 「已运行 6 分钟」
    public var runningText: String
    /// e.g. 「最近活跃 1 分钟前」
    public var lastActiveText: String
    /// 「托管」, 「仅基础监测」, 「等待确认」
    public var badges: [String]
    /// e.g. 「含 3 个子会话」, empty without subagents
    public var subagentText: String
}

public struct HandledCard: PanelCard, Equatable, Identifiable, Sendable {
    public var id: String
    public var runtime: Runtime
    public var project: String
    /// The session's title while its runtime still reports it (memory only); empty without one and in privacy mode.
    public var title: String = ""
    /// See `AttentionCard.identity`, among the 「近期已处理」 cards.
    public var identity: String = ""
    /// e.g. 「已完成 · 手动标记 · 5 分钟前」
    public var statusText: String
}

/// Everything the panel shows, for one filter at one moment. No UI types: the app renders it.
public struct PanelModel: Equatable, Sendable {
    /// Order of the sections, top to bottom. 「近期已处理」 is collapsed by default.
    public static let sections: [PanelSection] = [.attention, .running, .handled]
    public static let handledCollapsedByDefault = true

    public var filter: RuntimeFilter
    /// Privacy mode (for screen sharing): cards keep runtime, project, status and times only.
    public var privacy: Bool
    public var attention: [AttentionCard]
    public var running: [RunningCard]
    public var handled: [HandledCard]

    /// - Parameter timeZone: for the start times of `identity`.
    public init(snapshot: MonitorSnapshot, filter: RuntimeFilter = .all, now: Date, privacy: Bool = false,
                timeZone: TimeZone = .current) {
        self.filter = filter
        self.privacy = privacy
        let text = { (value: String?) in privacy ? "" : value ?? "" }
        // The runtime's title (memory only), else the one demo data carries.
        let title = { (key: String, stored: String?) in text(snapshot.labels[key]?.title ?? stored) }
        // Longest wait first.
        attention = snapshot.attention.filter { filter.includes($0.runtime) }
            .map { entry in
                let waited = max(0, now.timeIntervalSince(entry.enteredAt))
                return AttentionCard(id: entry.id, runtime: entry.runtime, source: Self.source(entry.runtime, entry.entry),
                                     project: entry.project, title: title(entry.sessionKey, entry.title), summary: text(entry.summary),
                                     reason: entry.reason, waited: waited,
                                     statusText: "\(entry.reason.label) · 已等 \(Self.duration(waited))",
                                     subagentText: Self.subagentText(snapshot.subagents[entry.sessionKey] ?? 0))
            }
            .sorted { ($0.waited, $1.id) > ($1.waited, $0.id) }
        // Longest running first.
        running = snapshot.running.filter { filter.includes($0.runtime) }
            .map { item in
                let elapsed = max(0, now.timeIntervalSince(item.since))
                var badges: [String] = []
                if item.level == .hosted { badges.append("托管") }
                if item.level == .basic { badges.append("仅基础监测") }
                if item.state == .waiting { badges.append("等待确认") }
                let lastActive = item.lastActiveAt.map { "最近活跃 \(Self.ago(now.timeIntervalSince($0)))" } ?? "最近活跃时间未知"
                return RunningCard(id: item.id, runtime: item.runtime, source: Self.source(item.runtime, item.entry),
                                   project: item.project, title: title(item.id, item.title), summary: text(item.summary), running: elapsed, runningText: "已运行 \(Self.duration(elapsed))",
                                   lastActiveText: lastActive, badges: badges,
                                   subagentText: Self.subagentText(item.subagents))
            }
            .sorted { ($0.running, $1.id) > ($1.running, $0.id) }
        if !privacy {
            let keys = Dictionary(uniqueKeysWithValues: snapshot.attention.map { ($0.id, $0.sessionKey) })
            let untitled = attention.filter { $0.title.isEmpty }.map { ($0.id, $0.runtime, $0.project, keys[$0.id] ?? "") }
                + running.filter { $0.title.isEmpty }.map { ($0.id, $0.runtime, $0.project, $0.id) }
            let identities = Self.identities(untitled.map { card in
                (card.0, "\(card.1.rawValue)\u{1F}\(card.2)", snapshot.labels[card.3])
            }, now: now, timeZone: timeZone)
            for index in attention.indices { attention[index].identity = identities[attention[index].id] ?? "" }
            for index in running.indices { running[index].identity = identities[running[index].id] ?? "" }
        }
        let handledEntries = snapshot.handled.filter { filter.includes($0.runtime) }
        handled = handledEntries.map { entry in
            let how = entry.handledBy?.label ?? "已处理"
            let when = entry.handledAt.map { Self.ago(now.timeIntervalSince($0)) } ?? ""
            return HandledCard(id: entry.id, runtime: entry.runtime, project: entry.project, title: title(entry.sessionKey, entry.title),
                               statusText: [entry.reason.label, how, when].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        if !privacy {
            // Told apart among themselves: the section is apart from the cards above.
            let untitled = zip(handled, handledEntries).filter { $0.0.title.isEmpty }
            let identities = Self.identities(untitled.map { card, entry in
                (card.id, "\(card.runtime.rawValue)\u{1F}\(card.project)", snapshot.labels[entry.sessionKey])
            }, now: now, timeZone: timeZone)
            for index in handled.indices { handled[index].identity = identities[handled[index].id] ?? "" }
        }
    }

    public var counts: (attention: Int, running: Int, handled: Int) {
        (attention.count, running.count, handled.count)
    }

    /// Fallback labels for cards without a title (PLAN v3 C1): within each group (runtime and project) of two
    /// or more such cards, every card whose session is known gets its start time and the first 6 characters of
    /// its id. Never more of the id: cards whose labels are still the same (Codex ids begin with their creation
    /// time, so sessions started in the same minute can share their first characters) get a number, in the
    /// order of their start and id.
    static let identityPrefixLength = 6

    static func identities(_ cards: [(id: String, group: String, label: SessionLabel?)], now: Date,
                           timeZone: TimeZone) -> [String: String] {
        var result: [String: String] = [:]
        for (_, members) in Dictionary(grouping: cards, by: \.group) where members.count >= 2 {
            let known = members.compactMap { card in
                card.label.map { label in
                    (id: card.id, label: label,
                     text: "\(startText(label.startedAt, now: now, timeZone: timeZone)) · \(label.sessionID.filter { $0 != "-" }.prefix(identityPrefixLength))")
                }
            }
            for (text, same) in Dictionary(grouping: known, by: \.text) {
                guard same.count > 1 else {
                    result[same[0].id] = text
                    continue
                }
                let ordered = same.sorted {
                    ($0.label.startedAt ?? .distantPast, $0.label.sessionID) < ($1.label.startedAt ?? .distantPast, $1.label.sessionID)
                }
                for (number, card) in ordered.enumerated() { result[card.id] = "\(text)（\(number + 1)）" }
            }
        }
        return result
    }

    /// 「14:02 开始」 today, 「12月13日 14:02 开始」 on another day, 「开始时间未知」.
    static func startText(_ date: Date?, now: Date, timeZone: TimeZone) -> String {
        guard let date else { return "开始时间未知" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let clock = String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        return calendar.isDate(date, inSameDayAs: now) ? "\(clock) 开始" : "\(time.month ?? 0)月\(time.day ?? 0)日 \(clock) 开始"
    }

    /// 「含 N 个子会话」, empty without active subagents.
    static func subagentText(_ count: Int) -> String {
        count > 0 ? "含 \(count) 个子会话" : ""
    }

    /// Runtime and entry; a hosted session carries its own 「托管」 badge instead.
    static func source(_ runtime: Runtime, _ entry: Entry) -> String {
        entry == .hosted ? runtime.displayName : "\(runtime.displayName) · \(entry.label)"
    }

    /// 「不到 1 分钟」「12 分钟」「2 小时 5 分钟」
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "不到 1 分钟" }
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
    }

    /// 「刚刚」「3 分钟前」「2 小时前」
    public static func ago(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        return "\(minutes / 60) 小时前"
    }
}

/// Synthetic data for `--demo` and `--render-demo`: invented project names and task titles, no real session.
/// Live titles come from the runtimes and stay in memory (`SessionLabel`); live cards have no latest step.
public enum DemoData {
    public static let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
    /// The invented task titles of the demo cards (privacy mode hides them).
    /// The last one is long, to show that a card's first line stops at two lines.
    public static let titles = ["给笔记加离线同步", "批量补全图片标签", "修复月度账单取整", "重建搜索索引", "更新安装文档",
                                "排查夜间同步任务偶发超时的原因，补充重试日志，拆分大批量写入，再给失败的分片加上自动重放和告警通知，最后更新运维手册里的排障步骤"]

    public static func snapshot() -> MonitorSnapshot {
        func entry(_ n: Int, _ runtime: Runtime, _ project: String, _ reason: AttentionReason, waited minutes: Double,
                   handled: HandledReason? = nil, handledAgo: Double = 0, title: String? = nil, summary: String? = nil) -> AttentionEntry {
            let entered = now.addingTimeInterval(-minutes * 60)
            return AttentionEntry(id: "demo-entry-\(n)", sessionKey: "demo-session-\(n)", cwdKey: nil, runtime: runtime, entry: .cli,
                                  project: project, reason: reason, turnStartedAt: entered.addingTimeInterval(-300),
                                  statusAt: entered, enteredAt: entered,
                                  handledAt: handled == nil ? nil : now.addingTimeInterval(-handledAgo * 60), handledBy: handled,
                                  title: title, summary: summary)
        }
        func item(_ n: Int, _ runtime: Runtime, _ entry: Entry, _ project: String, minutes: Double, active: Double,
                  subagents: Int = 0, waiting: Bool = false, title: String? = nil, summary: String? = nil) -> RunningItem {
            RunningItem(id: "demo-running-\(n)", cwdKey: nil, runtime: runtime, entry: entry,
                        level: SupportLevel.of(runtime: runtime, entry: entry), project: project,
                        state: waiting ? .waiting : .running, since: now.addingTimeInterval(-minutes * 60),
                        lastActiveAt: now.addingTimeInterval(-active * 60), subagents: subagents, title: title, summary: summary)
        }
        let results: [ProbeResult] = [
            ProbeResult(runtime: .claudeCode, source: "claude-code/registry", status: .ok, sessions: []),
            ProbeResult(runtime: .codex, source: "codex/rollouts", status: .ok, sessions: []),
            ProbeResult(runtime: .antigravity, source: "antigravity/cli", status: .ok, sessions: []),
        ]
        var runtimes = MonitorEngine.statuses(results)
        runtimes[0].sessions = 4
        runtimes[1].sessions = 3
        runtimes[2].sessions = 1
        return MonitorSnapshot(
            takenAt: now,
            attention: [
                entry(1, .claudeCode, "notes-app", .completed, waited: 28,
                      title: DemoData.titles[0], summary: "已改 6 个文件，测试全部通过"),
                entry(2, .claudeCode, "image-tagger", .waiting, waited: 12,
                      title: DemoData.titles[1], summary: "请求运行 make test"),
                entry(3, .codex, "billing-api", .aborted, waited: 3,
                      title: DemoData.titles[2], summary: "进程在运行中退出"),
            ],
            running: [
                item(4, .codex, .cli, "search-index", minutes: 42, active: 0.5, subagents: 2,
                     title: DemoData.titles[3], summary: "正在重建第 3 个分片"),
                item(5, .claudeCode, .cli, "docs-site", minutes: 6, active: 1,
                     title: DemoData.titles[4], summary: "正在检查链接"),
                item(6, .claudeCode, .hosted, "release-bot", minutes: 3, active: 0.2),
                item(7, .antigravity, .gui, "landing-page", minutes: 17, active: 4),
            ],
            handled: [
                entry(8, .codex, "cli-tools", .completed, waited: 40, handled: .markedHandled, handledAgo: 9),
                entry(9, .claudeCode, "notes-app", .completed, waited: 90, handled: .newInput, handledAgo: 35,
                      title: DemoData.titles[5]),
            ],
            runtimes: runtimes,
            subagents: ["demo-session-2": 1]
        )
    }
}
