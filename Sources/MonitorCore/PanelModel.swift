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

public struct AttentionCard: Equatable, Identifiable, Sendable {
    public var id: String
    public var runtime: Runtime
    public var source: String
    public var project: String
    /// Task title and latest step; empty when the source has none, and always in privacy mode.
    public var title: String
    public var summary: String
    public var reason: AttentionReason
    public var waited: TimeInterval
    /// e.g. 「已完成 · 已等 28 分钟」
    public var statusText: String
    /// e.g. 「含 1 个子会话」, empty without active subagents
    public var subagentText: String
}

public struct RunningCard: Equatable, Identifiable, Sendable {
    public var id: String
    public var runtime: Runtime
    public var source: String
    public var project: String
    /// Task title and latest step; empty when the source has none, and always in privacy mode.
    public var title: String
    public var summary: String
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

public struct HandledCard: Equatable, Identifiable, Sendable {
    public var id: String
    public var runtime: Runtime
    public var project: String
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

    public init(snapshot: MonitorSnapshot, filter: RuntimeFilter = .all, now: Date, privacy: Bool = false) {
        self.filter = filter
        self.privacy = privacy
        let text = { (value: String?) in privacy ? "" : value ?? "" }
        // Longest wait first.
        attention = snapshot.attention.filter { filter.includes($0.runtime) }
            .map { entry in
                let waited = max(0, now.timeIntervalSince(entry.enteredAt))
                return AttentionCard(id: entry.id, runtime: entry.runtime, source: Self.source(entry.runtime, entry.entry),
                                     project: entry.project, title: text(entry.title), summary: text(entry.summary),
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
                                   project: item.project, title: text(item.title), summary: text(item.summary), running: elapsed, runningText: "已运行 \(Self.duration(elapsed))",
                                   lastActiveText: lastActive, badges: badges,
                                   subagentText: Self.subagentText(item.subagents))
            }
            .sorted { ($0.running, $1.id) > ($1.running, $0.id) }
        handled = snapshot.handled.filter { filter.includes($0.runtime) }
            .map { entry in
                let how = entry.handledBy?.label ?? "已处理"
                let when = entry.handledAt.map { Self.ago(now.timeIntervalSince($0)) } ?? ""
                return HandledCard(id: entry.id, runtime: entry.runtime, project: entry.project,
                                   statusText: [entry.reason.label, how, when].filter { !$0.isEmpty }.joined(separator: " · "))
            }
    }

    public var counts: (attention: Int, running: Int, handled: Int) {
        (attention.count, running.count, handled.count)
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
/// Live data has no task titles (see `AttentionEntry.title`); the demo shows what privacy mode hides.
public enum DemoData {
    public static let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
    /// The invented task titles of the demo cards (privacy mode hides them).
    public static let titles = ["给笔记加离线同步", "批量补全图片标签", "修复月度账单取整", "重建搜索索引", "更新安装文档"]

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
                entry(9, .claudeCode, "notes-app", .completed, waited: 90, handled: .newInput, handledAgo: 35),
            ],
            runtimes: runtimes,
            subagents: ["demo-session-2": 1]
        )
    }
}
