import Foundation

/// A notification the engine asks for. The app shows it; every request is also logged.
public struct NotificationRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case first, reminder }
    public var kind: Kind
    /// 0 for the first notification, 1 or 2 for follow-up reminders.
    public var reminder: Int
    public var entryID: String
    public var runtime: Runtime
    public var reason: AttentionReason
    public var project: String
    /// When the entry entered 「等你处理」; `at - enteredAt` is how long it has waited.
    public var enteredAt: Date
    public var at: Date
    /// Play the notification sound (the 「提示音」 setting).
    public var sound: Bool = true
    /// The session's title for the notification text (PLAN v3 C2-A); nil without one and in privacy mode.
    /// Not part of the logged form (`notifications.jsonl` never holds a title).
    public var title: String? = nil

    private enum CodingKeys: String, CodingKey {
        case kind, reminder, entryID, runtime, reason, project, enteredAt, at, sound
    }

    /// What the notification shows: 「项目名 · 标题 · 已完成」 (no title when there is none or in privacy mode)
    /// and the body. Never carries a session id or its prefix.
    public var content: (title: String, body: String) {
        let heading = [project, title ?? "", reason.label].filter { !$0.isEmpty }.joined(separator: " · ")
        let source = runtime.displayName
        switch kind {
        case .first:
            return (heading, "\(source) 的任务等你处理")
        case .reminder:
            let waited = PanelModel.duration(at.timeIntervalSince(enteredAt))
            let last = reminder >= MonitorEngine.reminderOffsets.count ? "，之后不再提醒" : ""
            return (heading, "\(source) 的任务已等 \(waited)（提醒\(last)）")
        }
    }
}

/// What tells a session apart on its card (PLAN v3 C1): the runtime's title, and for cards without one, the
/// session's start and id (`PanelModel` shows a short prefix). Kept in memory only: `MonitorSnapshot` leaves
/// it out of its saved form.
public struct SessionLabel: Equatable, Sendable {
    public var title: String?
    public var sessionID: String
    public var startedAt: Date?

    public init(title: String?, sessionID: String, startedAt: Date?) {
        self.title = title
        self.sessionID = sessionID
        self.startedAt = startedAt
    }
}

/// What the user did with a notification.
public enum NotificationResponse: Sendable {
    case opened
    case dismissed
}

/// Connection status of a runtime on the status page. Only these five values exist.
public enum ConnectionStatus: String, Codable, Sendable, CaseIterable {
    case connected
    case notInstalled
    case needsAuthorization
    case basicOnly
    case unsupported

    public var label: String {
        switch self {
        case .connected: return "已连接"
        case .notInstalled: return "未检测到安装"
        case .needsAuthorization: return "需授权配置"
        case .basicOnly: return "仅基础监测"
        case .unsupported: return "暂不支持"
        }
    }
}

public struct RuntimeStatus: Codable, Equatable, Identifiable, Sendable {
    public var runtime: Runtime
    public var connection: ConnectionStatus
    /// A data source of the runtime exists but could not be read (format not recognised, locked database).
    public var readLimited: Bool
    public var waiting: WaitingDetection
    /// Top-level sessions read from the runtime's sources (subagents not counted).
    public var sessions: Int
    public var note: String

    public var id: Runtime { runtime }
}

/// A session in 「正在运行」.
public struct RunningItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var cwdKey: String?
    public var runtime: Runtime
    public var entry: Entry
    public var level: SupportLevel
    public var project: String
    /// `running`, or `waiting` before the turn is 10 s old.
    public var state: SessionState
    /// Start of the current turn (data source), or the first time the monitor saw it running.
    public var since: Date
    /// Latest status time in the data source.
    public var lastActiveAt: Date?
    /// Active subagent sessions folded into this card.
    public var subagents: Int
    /// Task title and latest step, for a data source that records them as metadata. None of the current
    /// sources does (conversation text is never read), so live cards have neither; demo data does.
    public var title: String? = nil
    public var summary: String? = nil
}

public struct MonitorSnapshot: Codable, Equatable, Sendable {
    public var takenAt: Date
    public var attention: [AttentionEntry]
    public var running: [RunningItem]
    public var handled: [AttentionEntry]
    public var runtimes: [RuntimeStatus]
    /// Active subagent sessions per parent `sessionKey`, for parents in 「等你处理」 as well as running ones.
    public var subagents: [String: Int]
    /// Titles and fallback labels per `sessionKey`. Memory only: not among `CodingKeys`, so `state.json` never
    /// holds a title or a session id.
    public var labels: [String: SessionLabel]

    private enum CodingKeys: String, CodingKey {
        case takenAt, attention, running, handled, runtimes, subagents
    }

    public init(takenAt: Date, attention: [AttentionEntry], running: [RunningItem], handled: [AttentionEntry], runtimes: [RuntimeStatus],
                subagents: [String: Int] = [:], labels: [String: SessionLabel] = [:]) {
        self.takenAt = takenAt
        self.attention = attention
        self.running = running
        self.handled = handled
        self.runtimes = runtimes
        self.subagents = subagents
        self.labels = labels
    }

    public static let empty = MonitorSnapshot(takenAt: .distantPast, attention: [], running: [], handled: [], runtimes: [])

    /// A snapshot saved before `subagents` existed reads with none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        takenAt = try container.decode(Date.self, forKey: .takenAt)
        attention = try container.decode([AttentionEntry].self, forKey: .attention)
        running = try container.decode([RunningItem].self, forKey: .running)
        handled = try container.decode([AttentionEntry].self, forKey: .handled)
        runtimes = try container.decode([RuntimeStatus].self, forKey: .runtimes)
        subagents = try container.decodeIfPresent([String: Int].self, forKey: .subagents) ?? [:]
        labels = [:]
    }
}

/// The state machine: turns probe results into the 「等你处理」 ledger, the 「正在运行」 list, notification
/// requests and runtime statuses. Not thread-safe: call it from one thread or queue.
///
/// Rules (PLAN v1 AC8 with the PLAN v2 additions):
/// - Only sessions of a `full` support level enter 「等你处理」 (see `SupportLevel`); hosted and basic
///   sessions and subagents never do.
/// - A turn enters when it is seen to end as completed or aborted, or while it is waiting, and it is
///   at least `shortTurn` long. The length starts at the data source's earliest timestamp of the turn;
///   when that is unknown the turn is not filtered.
/// - A session first seen already completed or aborted does not enter: its end was not observed (this
///   keeps old sessions out when the app starts). A waiting session does. A known session that stayed done
///   but whose status time moved ran a whole turn between two polls; it enters only when the polls were at
///   least `shortTurn` apart (restart, sleep), since a closer pair can only hide a shorter turn.
/// - One notification when an entry is created, reminders at `Preferences.reminderOffsets` after it, at
///   most one per tick. Handling an entry stops its reminders. While muted nothing is sent; reminders that
///   come due meanwhile are skipped. Handled entries are kept `Preferences.handledRetention`.
/// - Where each session is (`SessionLocation`) is kept in memory only, for a click on its card.
/// - A turn's length ends at the source's completion or abort record; only a turn whose process vanished
///   (no end record) ends when the monitor sees it gone.
/// - An entry is handled by the user (marked, card clicked), by new input in the session (a new turn
///   starts, a completed session shows a later status time, or the source records the user's input after
///   the event), or by the session closing while idle. A session missing from a normally read source counts
///   as closed only where `RuntimeCapabilities.missingMeansClosed` says so.
public final class MonitorEngine {
    public static let shortTurn: TimeInterval = 10
    /// The default follow-up reminders (`Preferences.default`); there are at most two.
    public static let reminderOffsets: [TimeInterval] = Preferences.default.reminderOffsets
    public static let handledRetention: TimeInterval = Preferences.default.handledRetention
    /// How long a handled entry stays in the ledger whatever 「近期已处理」 shows (a shorter retention or
    /// 「清空」 only hide it): its id keeps the same turn or prompt from entering again, also after a restart.
    public static let handledKeptForDuplicates: TimeInterval = 24 * 3600
    /// Polls a session must be missing (with its runtime read normally) before it counts as closed.
    public static let missingPollsBeforeClosed = 2

    private struct Tracked {
        var runtime: Runtime
        var state: SessionState
        var firstSeenActive: Date?
        /// When the monitor first saw the current waiting period (nil when not waiting).
        var waitingSince: Date?
        /// The prompt (see `enter`) that already got an entry, while the session stays waiting on it.
        var prompt: Date?
        /// The data source's status time at the last poll.
        var statusAt: Date?
        var hadEndedTurn: Bool
        var missing: Int
    }

    public let probes: ProbeSet?
    public let ledger: AttentionLedger
    private let store: StateStore?
    private let notify: (NotificationRequest) -> Void
    private var tracked: [String: Tracked] = [:]
    private var lastUpdate: Date?
    public private(set) var snapshot = MonitorSnapshot.empty
    public private(set) var preferences: Preferences
    /// Where the sessions are, for jumping back: the sessions of the last poll, and the last known place of
    /// sessions with an open entry. Never saved.
    private var locations: [String: SessionLocation] = [:]
    /// From the last poll: per runtime and working directory, the latest activity of each session there not
    /// known to have ended (by session key). Lets jumping back tell whether a session's process is among the
    /// CLIs in its folder. Never saved.
    private var folderSessions: [String: [String: Date]] = [:]
    /// Titles and fallback labels of the sessions of the last poll, of sessions with an open entry, and of shown
    /// handled entries (as this run last saw them). Never saved.
    private var labels: [String: SessionLabel] = [:]
    /// Open entries whose label was looked up from their source once (after a restart, or for a session beyond
    /// the read window), so a source that cannot find them is not walked on every poll. Never saved.
    private var labelsLookedUp = Set<String>()
    private var lastRunning: [RunningItem] = []
    private var lastSubagents: [String: Int] = [:]
    private var lastRuntimes: [RuntimeStatus] = []

    /// - Parameters:
    ///   - probes: the data sources; nil when results are passed to `update(results:now:)` directly (tests).
    ///   - store: where the ledger, notification requests and snapshot are kept; nil keeps everything in memory.
    ///   - notify: called for every notification request, after it has been logged.
    public init(probes: ProbeSet?, store: StateStore?, notify: @escaping (NotificationRequest) -> Void = { _ in }) {
        self.probes = probes
        self.store = store
        self.notify = notify
        self.ledger = AttentionLedger(store: store)
        self.preferences = store?.loadPreferences() ?? .default
        // Entries still open from before a restart: follow their sessions again, so new input, the session
        // closing or the session being gone handles them as usual.
        for entry in ledger.open {
            tracked[entry.sessionKey] = Tracked(
                runtime: entry.runtime, state: entry.reason == .waiting ? .waiting : (entry.reason == .aborted ? .aborted : .completed),
                firstSeenActive: nil, waitingSince: entry.reason == .waiting ? entry.enteredAt : nil,
                prompt: entry.reason == .waiting ? entry.statusAt ?? entry.enteredAt : nil, statusAt: entry.statusAt,
                hadEndedTurn: true, missing: 0
            )
        }
        rebuildSnapshot(now: Date())
    }

    /// Reads every probe once and updates everything.
    public func poll(now: Date = Date()) {
        update(results: probes?.results() ?? [], now: now)
    }

    public func update(results: [ProbeResult], now: Date) {
        var seen = Set<String>()
        var located: [String: SessionLocation] = [:]
        var labeled: [String: SessionLabel] = [:]
        var inFolders: [String: [String: Date]] = [:]
        var resolved: [String: String] = [:] // recorded working directory → resolved path, once per poll
        var running: [RunningItem] = []
        var subagents: [String: Int] = [:]
        // Two polls less than 10 s apart cannot hide a turn of 10 s or more between them. After a longer
        // gap (first poll, restart, the Mac asleep) a turn that started and ended in between may be long.
        let longGap = lastUpdate.map { now.timeIntervalSince($0) >= Self.shortTurn } ?? true
        lastUpdate = now
        // A runtime whose sources were all read, apart from sessions a source names as unreadable; only there
        // does a missing session count as closed, and never one of those.
        let readable = Set(Runtime.allCases.filter { runtime in
            let sources = results.filter { $0.runtime == runtime }
            return !sources.isEmpty && sources.allSatisfy { $0.status == .ok || $0.unreadableSessionIDs != nil }
        })
        let unreadable = Set(results.flatMap { result in
            (result.unreadableSessionIDs ?? []).map { sessionKey(runtime: result.runtime, sessionID: $0) }
        })

        for result in results {
            for session in result.sessions {
                let key = sessionKey(runtime: session.runtime, sessionID: session.sessionID)
                let active = session.state == .running || session.state == .waiting
                if session.isSubagent {
                    if active, let parent = session.parentSessionID {
                        subagents[sessionKey(runtime: session.runtime, sessionID: parent), default: 0] += 1
                    }
                    continue
                }
                seen.insert(key)
                let lastActivity = [session.startedAt, session.turnStartedAt, session.statusUpdatedAt, session.lastUserInputAt]
                    .compactMap { $0 }.max()
                located[key] = SessionLocation(runtime: session.runtime, sessionID: session.sessionID, cwd: session.cwd,
                                               pid: session.pid, lastActivityAt: lastActivity, entry: session.entry,
                                               hostSessionID: session.hostSessionID)
                labeled[key] = SessionLabel(title: session.title, sessionID: session.sessionID, startedAt: session.startedAt)
                if let cwd = session.cwd, session.processAlive != false, let lastActivity {
                    if resolved[cwd] == nil { resolved[cwd] = canonicalPath(cwd) }
                    inFolders[Self.folderKey(session.runtime, resolved[cwd]!), default: [:]][key] = lastActivity
                }
                let level = SupportLevel.of(runtime: session.runtime, entry: session.entry)
                let previous = tracked[key]
                let prompt = level == .full ? track(session, key: key, previous: previous, longGap: longGap, now: now) : nil
                let wasActive = previous.map { $0.state == .running || $0.state == .waiting } ?? false
                let firstSeenActive = active ? (wasActive ? previous?.firstSeenActive ?? now : now) : nil
                tracked[key] = Tracked(
                    runtime: session.runtime, state: session.state, firstSeenActive: firstSeenActive,
                    waitingSince: Self.waitingSince(session, previous: previous, now: now),
                    prompt: prompt, statusAt: session.statusUpdatedAt,
                    hadEndedTurn: (previous?.hadEndedTurn ?? false) || session.state == .completed || session.state == .aborted,
                    missing: 0
                )
                if active, ledger.openEntry(sessionKey: key) == nil {
                    running.append(RunningItem(
                        id: key, cwdKey: session.cwd.map(directoryKey), runtime: session.runtime, entry: session.entry,
                        level: level, project: projectName(cwd: session.cwd), state: session.state,
                        since: session.turnStartedAt ?? firstSeenActive ?? now,
                        lastActiveAt: session.statusUpdatedAt, subagents: 0
                    ))
                }
            }
        }

        for (key, entry) in tracked where !seen.contains(key) && !unreadable.contains(key) && readable.contains(entry.runtime) {
            if entry.missing + 1 < Self.missingPollsBeforeClosed {
                tracked[key]?.missing += 1
            } else if RuntimeCapabilities.of(entry.runtime).missingMeansClosed {
                ledger.handleOpen(sessionKey: key, by: .sessionClosed, at: now)
                tracked[key] = nil
            } else if ledger.openEntry(sessionKey: key) == nil {
                tracked[key] = nil // left the read without closing; an open entry keeps waiting for a handling event
            }
        }

        for entry in ledger.open where located[entry.sessionKey] == nil {
            located[entry.sessionKey] = locations[entry.sessionKey]
            labeled[entry.sessionKey] = labels[entry.sessionKey]
        }
        // Shown 「近期已处理」 entries keep what this run saw of their session once it is no longer read (closed, or
        // beyond the read window), so their cards stay told apart. Memory only; nothing is looked up for them.
        for entry in ledger.shownHandled(now: now, retention: preferences.handledRetention) where labeled[entry.sessionKey] == nil {
            labeled[entry.sessionKey] = labels[entry.sessionKey]
        }
        // Open entries the poll did not label and memory does not know (the app restarted, the session is beyond
        // the read window): ask their source once, read only.
        let openKeys = Set(ledger.open.map(\.sessionKey))
        labelsLookedUp.formIntersection(openKeys)
        for runtime in Runtime.allCases {
            let missing = Set(ledger.open.filter { $0.runtime == runtime && labeled[$0.sessionKey] == nil }.map(\.sessionKey))
                .subtracting(labelsLookedUp)
            guard !missing.isEmpty, let probes else { continue }
            labelsLookedUp.formUnion(missing)
            labeled.merge(probes.labels(runtime, sessionKeys: missing)) { current, _ in current }
        }
        locations = located
        labels = labeled
        folderSessions = inFolders
        for index in running.indices {
            running[index].subagents = subagents[running[index].id] ?? 0
        }
        lastRunning = running.sorted { ($0.since, $0.id) < ($1.since, $1.id) }
        lastSubagents = subagents
        lastRuntimes = Self.statuses(results)
        tick(now: now)
    }

    /// Applies one observation of a fully supported session to the ledger. Returns the prompt that has an
    /// entry when the session is waiting.
    private func track(_ session: SessionObservation, key: String, previous: Tracked?, longGap: Bool, now: Date) -> Date? {
        // Input the data source recorded after the event: the user is back in the session, even before the next
        // turn's start record appears (Codex writes the message first).
        if let open = ledger.openEntry(sessionKey: key), let input = session.lastUserInputAt, Self.isLater(input, than: open.eventAt ?? open.enteredAt) {
            ledger.handle(id: open.id, by: .newInput, at: now)
        }
        let open = ledger.openEntry(sessionKey: key)
        switch session.state {
        case .running:
            if open != nil { ledger.handleOpen(sessionKey: key, by: .newInput, at: now) }
            return nil
        case .waiting:
            // One entry per prompt: a prompt the user already handled does not come back while it is shown.
            let mark = session.statusUpdatedAt ?? Self.waitingSince(session, previous: previous, now: now) ?? now
            if let open {
                if open.reason != .waiting {
                    ledger.handle(id: open.id, by: .newInput, at: now) // a new turn began after the last one
                } else if let then = open.statusAt, let current = session.statusUpdatedAt, Self.isLater(current, than: then) {
                    ledger.handle(id: open.id, by: .newInput, at: now) // answered, and the next prompt came between polls
                }
            }
            if ledger.openEntry(sessionKey: key) != nil { return mark }
            if previous?.state == .waiting, let prompt = previous?.prompt, !Self.isLater(mark, than: prompt), !Self.isLater(prompt, than: mark) {
                return mark
            }
            let start = session.turnStartedAt
            guard start == nil || now.timeIntervalSince(start!) >= Self.shortTurn else { return nil }
            enter(session, key: key, reason: .waiting, mark: mark, eventAt: session.statusUpdatedAt ?? now, now: now)
            return mark
        case .completed, .aborted:
            let reason: AttentionReason = session.state == .completed ? .completed : .aborted
            if let open {
                if open.reason == .waiting {
                    ledger.handle(id: open.id, by: .newInput, at: now) // the prompt was answered
                } else if let then = open.statusAt, let current = session.statusUpdatedAt, Self.isLater(current, than: then) {
                    ledger.handle(id: open.id, by: .newInput, at: now) // a whole new turn ran between polls
                } else {
                    return nil // the same turn
                }
            }
            guard let previous else { return nil }
            // The end of a turn is observed when the session was running or waiting at the last poll, or when it
            // stayed done but its status time moved (a whole turn in between) after a gap that can hide a long turn.
            let seenRunning = previous.state == .running || previous.state == .waiting
            let turnInBetween = (previous.state == .completed || previous.state == .aborted)
                && session.statusUpdatedAt != nil && previous.statusAt != nil && Self.isLater(session.statusUpdatedAt!, than: previous.statusAt!)
            guard seenRunning || (turnInBetween && longGap) else { return nil }
            // The end is the source's completion or abort record. A vanished process leaves no end record (its
            // status time is the turn's start): the turn ended when the monitor saw it gone.
            let end = session.turnEndedAt ?? (session.state == .aborted ? now : session.statusUpdatedAt ?? now)
            if Self.passesShortTurnFilter(
                turnStart: session.turnStartedAt, end: end,
                firstTurnLengthReliable: RuntimeCapabilities.of(session.runtime).firstTurnLengthReliable,
                hadEndedTurn: previous.hadEndedTurn
            ) {
                enter(session, key: key, reason: reason, mark: session.turnStartedAt ?? session.statusUpdatedAt ?? now, eventAt: end, now: now)
            }
            return nil
        case .ended:
            if open != nil { ledger.handleOpen(sessionKey: key, by: .sessionClosed, at: now) }
            return nil
        case .idle, .unknown:
            return nil
        }
    }

    /// True when `time` falls in a later millisecond than `other`. Times are compared in whole milliseconds,
    /// the precision of the data sources and of the saved state: 20.901 s is later than 20.900 s, and a time
    /// read back from the state directory is the same moment as the source time it was saved from.
    static func isLater(_ time: Date, than other: Date) -> Bool {
        StateStore.unixMilliseconds(time) > StateStore.unixMilliseconds(other)
    }

    /// The 10 s filter. The length runs from the data source's earliest timestamp of the turn to its end.
    /// A runtime whose first-turn length is not reliable (PLAN v2 3c) is not filtered on a session's first
    /// turn, nor is a turn whose start is unknown.
    static func passesShortTurnFilter(turnStart: Date?, end: Date, firstTurnLengthReliable: Bool, hadEndedTurn: Bool) -> Bool {
        if !firstTurnLengthReliable && !hadEndedTurn { return true }
        guard let turnStart else { return true }
        return end.timeIntervalSince(turnStart) >= shortTurn
    }

    private static func waitingSince(_ session: SessionObservation, previous: Tracked?, now: Date) -> Date? {
        guard session.state == .waiting else { return nil }
        return previous?.state == .waiting ? previous?.waitingSince ?? now : now
    }

    /// `mark` identifies what the entry is about: the turn for a completed or aborted turn, the prompt for a
    /// waiting one. An entry with the same identity is never created twice (handled ones stay in the ledger
    /// `handledKeptForDuplicates`, even when hidden, and a waiting session remembers its prompt in
    /// `Tracked.prompt` for as long as it is shown).
    private func enter(_ session: SessionObservation, key: String, reason: AttentionReason, mark: Date, eventAt: Date, now: Date) {
        let entry = AttentionEntry(
            id: stableKey("entry", key, isoString(mark), reason.rawValue), sessionKey: key, cwdKey: session.cwd.map(directoryKey),
            runtime: session.runtime, entry: session.entry, project: projectName(cwd: session.cwd), reason: reason,
            turnStartedAt: session.turnStartedAt, statusAt: session.statusUpdatedAt, enteredAt: now,
            lastNotifiedAt: preferences.isMuted(at: now) ? nil : now, eventAt: eventAt
        )
        guard !ledger.contains(id: entry.id) else { return }
        ledger.add(entry)
        guard !preferences.isMuted(at: now) else { return }
        send(NotificationRequest(kind: .first, reminder: 0, entryID: entry.id, runtime: entry.runtime, reason: reason,
                                 project: entry.project, enteredAt: entry.enteredAt, at: now, sound: preferences.sound,
                                 title: notificationTitle(session.title)))
    }

    /// Sends due reminders, drops old handled entries and refreshes the snapshot.
    public func tick(now: Date = Date()) {
        let offsets = preferences.reminderOffsets
        for entry in ledger.open {
            let dueTimes = offsets.map { entry.enteredAt.addingTimeInterval($0) }.filter { now >= $0 }
            let due = dueTimes.count
            guard due > entry.remindersSent else { continue }
            // A reminder that came due while muted is passed over, so it does not arrive late when the mute
            // ends, also when the first poll after it is later (the Mac asleep, the app restarted). One that
            // came due after the mute is sent.
            let muted = preferences.mutedUntil.map { dueTimes[due - 1] < $0 } ?? false
            ledger.update(id: entry.id) {
                $0.remindersSent = due
                if !muted { $0.lastNotifiedAt = now }
            }
            guard !muted else { continue }
            send(NotificationRequest(kind: .reminder, reminder: due, entryID: entry.id, runtime: entry.runtime,
                                     reason: entry.reason, project: entry.project, enteredAt: entry.enteredAt, at: now,
                                     sound: preferences.sound, title: notificationTitle(labels[entry.sessionKey]?.title)))
        }
        ledger.prune(handledBefore: now.addingTimeInterval(-max(preferences.handledRetention, Self.handledKeptForDuplicates)))
        rebuildSnapshot(now: now)
    }

    /// New settings: saved, and applied at once (a shorter retention hides older handled entries now). A new
    /// reminder interval counts from each entry's start, but reminders it puts in the past are passed over,
    /// not sent all at once. An entry gets at most two reminders whatever the changes: the k-th one comes at
    /// the k-th time of the current schedule, and the count of those sent or passed over never goes down (so
    /// after a longer interval the next reminder is the new schedule's second).
    public func setPreferences(_ preferences: Preferences, now: Date = Date()) {
        guard preferences != self.preferences else { return }
        let offsetsChanged = preferences.reminderOffsets != self.preferences.reminderOffsets
        self.preferences = preferences
        store?.savePreferences(preferences)
        if offsetsChanged {
            for entry in ledger.open {
                let passed = preferences.reminderOffsets.filter { now >= entry.enteredAt.addingTimeInterval($0) }.count
                if passed > entry.remindersSent { ledger.update(id: entry.id) { $0.remindersSent = passed } }
            }
        }
        tick(now: now)
    }

    /// 「清空」 in 「近期已处理」: hides every handled entry. Open entries stay.
    public func clearHandled(now: Date = Date()) {
        ledger.clearHandled(at: now)
        rebuildSnapshot(now: now)
    }

    /// A click on a card: returns where its session is, for `JumpBack`. A 「等你处理」 entry is handled
    /// (`openedCard`); a 「正在运行」 card stays as it is. The place comes from the last polls, otherwise from
    /// the data source (`ProbeSet.locate`); nil when neither knows it. nil when there is no such card.
    public func openCard(id: String, now: Date = Date()) -> (location: SessionLocation?, project: String)? {
        if let entry = ledger.entries.first(where: { $0.id == id }) {
            ledger.handle(id: id, by: .openedCard, at: now)
            rebuildSnapshot(now: now)
            return (location(of: entry.sessionKey, entry.runtime), entry.project)
        }
        if let item = lastRunning.first(where: { $0.id == id }) {
            return (location(of: item.id, item.runtime), item.project)
        }
        // A 「正在运行」 card (its id is the session key) clicked just as its session entered 「等你处理」:
        // the same as a click on that entry's card.
        if let entry = ledger.openEntry(sessionKey: id) {
            return openCard(id: entry.id, now: now)
        }
        return nil
    }

    /// A session's place, with the other sessions in its folder: those of the last poll, and those the
    /// sources still keep beyond their read window that a running process could host.
    private func location(of key: String, _ runtime: Runtime) -> SessionLocation? {
        guard var location = locations[key] ?? probes?.locate(runtime, sessionKey: key) else { return nil }
        if let cwd = location.cwd {
            var others = folderSessions[Self.folderKey(runtime, canonicalPath(cwd))] ?? [:]
            others.merge(probes?.sessions(runtime, inFolder: cwd) ?? [:]) { max($0, $1) }
            others[key] = nil
            location.otherSessionsInFolder = others.values.sorted()
        }
        return location
    }

    /// Key of a runtime's sessions in one folder, by its resolved path (`canonicalPath`): a folder opened
    /// through a symbolic link is the same folder.
    private static func folderKey(_ runtime: Runtime, _ resolvedFolder: String) -> String {
        stableKey("folder", runtime.rawValue, resolvedFolder)
    }

    /// The user handled an entry (「标记已处理」 or a click on the card).
    public func markHandled(id: String, by reason: HandledReason = .markedHandled, now: Date = Date()) {
        ledger.handle(id: id, by: reason, at: now)
        rebuildSnapshot(now: now)
    }

    /// The user clicked or dismissed a notification. Neither handles the entry (AC6): it stays in
    /// 「等你处理」 until it is marked, its card is clicked or the session moves on. Returns whether to
    /// open the panel.
    public func respond(to response: NotificationResponse, entryID: String) -> Bool {
        response == .opened
    }

    /// The title a notification carries: none in privacy mode (PLAN v3 C2-A).
    private func notificationTitle(_ title: String?) -> String? {
        preferences.privacyMode ? nil : title
    }

    private func send(_ request: NotificationRequest) {
        store?.appendNotification(request)
        notify(request)
    }

    private func rebuildSnapshot(now: Date) {
        let openKeys = Set(ledger.open.map(\.sessionKey))
        let next = MonitorSnapshot(
            takenAt: now,
            attention: ledger.open.sorted { ($0.enteredAt, $0.id) < ($1.enteredAt, $1.id) },
            running: lastRunning.filter { !openKeys.contains($0.id) },
            handled: ledger.shownHandled(now: now, retention: preferences.handledRetention)
                .sorted { ($0.handledAt ?? now) > ($1.handledAt ?? now) },
            runtimes: lastRuntimes,
            subagents: lastSubagents,
            labels: labels
        )
        let changed = next.attention != snapshot.attention || next.running != snapshot.running
            || next.handled != snapshot.handled || next.runtimes != snapshot.runtimes || next.subagents != snapshot.subagents
        snapshot = next
        if changed { store?.saveSnapshot(next) }
    }

    /// Status page values from one round of probe results.
    public static func statuses(_ results: [ProbeResult]) -> [RuntimeStatus] {
        Runtime.allCases.map { runtime in
            let sources = results.filter { $0.runtime == runtime }
            let capabilities = RuntimeCapabilities.of(runtime)
            let installed = sources.contains { $0.status != .notInstalled }
            let connection: ConnectionStatus
            if sources.isEmpty {
                connection = .unsupported
            } else if !installed {
                connection = .notInstalled
            } else {
                connection = runtime == .antigravity ? .basicOnly : .connected
            }
            let readLimited = sources.contains { if case .readLimited = $0.status { return true } else { return false } }
            let sessions = sources.reduce(0) { $0 + $1.sessions.filter { !$0.isSubagent }.count }
            return RuntimeStatus(runtime: runtime, connection: connection, readLimited: readLimited,
                                 waiting: capabilities.waiting, sessions: sessions, note: capabilities.note)
        }
    }
}
