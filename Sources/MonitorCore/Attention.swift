import Foundation

/// Why a session needs the user.
public enum AttentionReason: String, Codable, Sendable {
    case completed
    case waiting
    case aborted

    public var label: String {
        switch self {
        case .completed: return "已完成"
        case .waiting: return "等待确认"
        case .aborted: return "异常中断"
        }
    }
}

/// How an entry left 「等你处理」.
public enum HandledReason: String, Codable, Sendable {
    /// 「标记已处理」 on the card.
    case markedHandled
    /// The card itself was clicked.
    case openedCard
    /// The data source shows new input or an approval in the session.
    case newInput
    /// The session was closed while idle.
    case sessionClosed

    public var label: String {
        switch self {
        case .markedHandled: return "手动标记"
        case .openedCard: return "点击卡片"
        case .newInput: return "已在会话中继续"
        case .sessionClosed: return "会话已关闭"
        }
    }
}

/// One turn that needs the user. Stays open until it is handled; survives restarts.
/// Holds no session id and no path: `sessionKey` and `cwdKey` are hashes.
public struct AttentionEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var sessionKey: String
    public var cwdKey: String?
    public var runtime: Runtime
    public var entry: Entry
    public var project: String
    public var reason: AttentionReason
    /// Earliest data-source timestamp of the turn, when known.
    public var turnStartedAt: Date?
    /// Data-source status time when the entry was created (a later one means a new turn).
    public var statusAt: Date?
    /// When the event that needs the user happened: the end record of the turn, the prompt's status time,
    /// or the poll that saw the process gone. Input the data source records after it handles the entry.
    public var eventAt: Date?
    public var enteredAt: Date
    /// Follow-up reminders sent so far (0, 1 or 2).
    public var remindersSent: Int
    public var lastNotifiedAt: Date?
    public var handledAt: Date?
    public var handledBy: HandledReason?
    /// Task title and latest step, for a data source that records them as metadata. None of the current
    /// sources does (conversation text is never read), so live entries have neither; demo data does.
    public var title: String?
    public var summary: String?

    public var isOpen: Bool { handledAt == nil }

    public init(id: String, sessionKey: String, cwdKey: String?, runtime: Runtime, entry: Entry, project: String,
                reason: AttentionReason, turnStartedAt: Date?, statusAt: Date?, enteredAt: Date,
                remindersSent: Int = 0, lastNotifiedAt: Date? = nil, handledAt: Date? = nil, handledBy: HandledReason? = nil,
                eventAt: Date? = nil, title: String? = nil, summary: String? = nil) {
        self.id = id
        self.sessionKey = sessionKey
        self.cwdKey = cwdKey
        self.runtime = runtime
        self.entry = entry
        self.project = project
        self.reason = reason
        self.turnStartedAt = turnStartedAt
        self.statusAt = statusAt
        self.eventAt = eventAt
        self.enteredAt = enteredAt
        self.remindersSent = remindersSent
        self.lastNotifiedAt = lastNotifiedAt
        self.handledAt = handledAt
        self.handledBy = handledBy
        self.title = title
        self.summary = summary
    }
}

/// The 「等你处理」 ledger: every entry with its handled state, saved after every change.
public final class AttentionLedger {
    public private(set) var entries: [AttentionEntry]
    /// The last 「清空」 of 「近期已处理」. Cleared entries are hidden, not dropped: their ids keep the same
    /// turn or prompt from entering twice until `prune` removes them.
    public private(set) var clearedAt: Date?
    private let store: StateStore?

    /// Loads the saved ledger from `store` (an empty ledger without one).
    public init(store: StateStore?) {
        self.store = store
        self.entries = store?.loadLedger() ?? []
        self.clearedAt = store?.loadLedgerClearedAt()
    }

    /// Hides every entry handled so far from 「近期已处理」.
    public func clearHandled(at time: Date) {
        clearedAt = time
        save()
    }

    /// Handled entries 「近期已处理」 shows: handled within `retention` before `now` and after the last 「清空」.
    public func shownHandled(now: Date, retention: TimeInterval) -> [AttentionEntry] {
        Self.shownHandled(entries, clearedAt: clearedAt, now: now, retention: retention)
    }

    /// The same, for entries read from a saved ledger (`atm-probe dump-state`).
    public static func shownHandled(_ entries: [AttentionEntry], clearedAt: Date?, now: Date,
                                    retention: TimeInterval) -> [AttentionEntry] {
        entries.filter { entry in
            guard let handled = entry.handledAt else { return false }
            return handled >= now.addingTimeInterval(-retention) && clearedAt.map { handled > $0 } ?? true
        }
    }

    public var open: [AttentionEntry] { entries.filter(\.isOpen) }

    public func openEntry(sessionKey: String) -> AttentionEntry? {
        entries.first { $0.isOpen && $0.sessionKey == sessionKey }
    }

    public func contains(id: String) -> Bool { entries.contains { $0.id == id } }

    public func add(_ entry: AttentionEntry) {
        guard !contains(id: entry.id) else { return }
        entries.append(entry)
        save()
    }

    /// Marks an open entry handled. Returns false when there is no such open entry.
    @discardableResult
    public func handle(id: String, by reason: HandledReason, at time: Date) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.isOpen }) else { return false }
        entries[index].handledAt = time
        entries[index].handledBy = reason
        save()
        return true
    }

    /// Marks every open entry of a session handled.
    public func handleOpen(sessionKey: String, by reason: HandledReason, at time: Date) {
        var changed = false
        for index in entries.indices where entries[index].isOpen && entries[index].sessionKey == sessionKey {
            entries[index].handledAt = time
            entries[index].handledBy = reason
            changed = true
        }
        if changed { save() }
    }

    public func update(id: String, _ change: (inout AttentionEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
        save()
    }

    /// Drops handled entries handled before `cutoff`.
    public func prune(handledBefore cutoff: Date) {
        let before = entries.count
        entries.removeAll { ($0.handledAt ?? .distantFuture) < cutoff }
        if entries.count != before { save() }
    }

    private func save() {
        store?.saveLedger(entries, clearedAt: clearedAt)
    }
}
