import Foundation

/// The agent runtimes the monitor knows how to read.
public enum Runtime: String, Codable, CaseIterable, Sendable {
    case claudeCode = "claude-code"
    case codex
    case antigravity
}

/// Where a session was started from.
/// `desktop` is the runtime's own desktop app (the Claude app, the Codex app); `gui` is any other graphical
/// entry (an editor extension, the Antigravity IDE). `hosted` means a platform drove the session
/// programmatically (SDK / `exec` style runs).
public enum Entry: String, Codable, Sendable {
    case cli
    case desktop
    case gui
    case hosted
    case unknown
}

/// Normalised session state derived from a runtime's own on-disk status.
public enum SessionState: String, Codable, Sendable {
    /// A turn is in progress.
    case running
    /// The runtime is blocked on the user (permission prompt / question).
    case waiting
    /// The last turn finished and the session is idle again.
    case completed
    /// The last turn was interrupted, or the process vanished mid-turn.
    case aborted
    /// The session exists but has not run a turn yet.
    case idle
    /// The process exited while idle (closing the session).
    case ended
    /// The source reported a value this build does not understand.
    case unknown
}

/// Availability of one runtime data source.
public enum SourceStatus: Equatable, Sendable {
    case ok
    case notInstalled
    case readLimited(String)

    public var label: String {
        switch self {
        case .ok: return "ok"
        case .notInstalled: return "not-installed"
        case .readLimited(let reason): return "read-limited: \(reason)"
        }
    }
}

/// One session as read from a runtime data source.
/// `sessionID` and `cwd` are raw values and must never be printed; use `Redactor`.
public struct SessionObservation: Sendable, Equatable {
    public var runtime: Runtime
    public var entry: Entry
    /// The raw entry/source enum value from the data source (e.g. `claude-desktop`, `vscode`).
    public var entryRaw: String
    public var sessionID: String
    public var cwd: String?
    public var state: SessionState
    /// The raw status enum value (or last lifecycle event name) from the data source.
    public var rawStatus: String
    /// nil when liveness cannot be determined for this source.
    public var processAlive: Bool?
    public var startedAt: Date?
    public var statusUpdatedAt: Date?
    public var lastUserInputAt: Date?
    public var parentSessionID: String?
    public var isSubagent: Bool
    /// Earliest data-source timestamp of the current (or last) turn; nil when the source cannot tell.
    public var turnStartedAt: Date?
    /// When the data source recorded the end of the last turn (a completion or abort record); nil while a
    /// turn runs, and when it ended because the process vanished (the source recorded no end).
    public var turnEndedAt: Date?
    /// The runtime's process for the session, when the data source records it (Claude Code's registry).
    /// Used only to find the app that hosts the session; never printed or saved.
    public var pid: Int32?
    /// The session's title as the runtime names it (PLAN v3 C1): the registry's `name` unless it was derived
    /// from the folder, Codex's `thread_name`, Antigravity's `title`. Kept in memory only: never saved, logged
    /// or printed (probe output carries its length).
    public var title: String?
    /// The desktop app's own id of the session (Claude registry `hostSessionId`), for the experimental link
    /// to it. In memory only.
    public var hostSessionID: String?

    public init(
        runtime: Runtime, entry: Entry, entryRaw: String, sessionID: String, cwd: String?,
        state: SessionState, rawStatus: String, processAlive: Bool?, startedAt: Date?,
        statusUpdatedAt: Date?, lastUserInputAt: Date?, parentSessionID: String?, isSubagent: Bool,
        turnStartedAt: Date? = nil, turnEndedAt: Date? = nil, pid: Int32? = nil, title: String? = nil,
        hostSessionID: String? = nil
    ) {
        self.runtime = runtime
        self.entry = entry
        self.entryRaw = entryRaw
        self.sessionID = sessionID
        self.cwd = cwd
        self.state = state
        self.rawStatus = rawStatus
        self.processAlive = processAlive
        self.startedAt = startedAt
        self.statusUpdatedAt = statusUpdatedAt
        self.lastUserInputAt = lastUserInputAt
        self.parentSessionID = parentSessionID
        self.isSubagent = isSubagent
        self.turnStartedAt = turnStartedAt
        self.turnEndedAt = turnEndedAt
        self.pid = pid
        self.title = title
        self.hostSessionID = hostSessionID
    }
}

/// Result of reading one data source (one runtime, possibly one of several roots).
public struct ProbeResult: Sendable {
    public var runtime: Runtime
    /// Human readable name of the source, e.g. `claude-code/registry`, `antigravity/cli`.
    public var source: String
    public var status: SourceStatus
    public var sessions: [SessionObservation]
    /// For a read-limited source that read everything except some sessions it can name: their ids. nil when
    /// the source cannot say which sessions it missed.
    public var unreadableSessionIDs: Set<String>?

    public init(runtime: Runtime, source: String, status: SourceStatus, sessions: [SessionObservation],
                unreadableSessionIDs: Set<String>? = nil) {
        self.runtime = runtime
        self.source = source
        self.status = status
        self.sessions = sessions
        self.unreadableSessionIDs = unreadableSessionIDs
    }
}

/// Something that can be polled for the current sessions of a runtime.
public protocol SessionProbe: AnyObject {
    func observe() -> [ProbeResult]
    /// Where a session of `runtime` is, by its key (`sessionKey`), also when it is no longer among the
    /// sessions `observe` returns (e.g. beyond the read window). nil when the source cannot say, and for
    /// another runtime's sessions.
    func locate(_ runtime: Runtime, sessionKey: String) -> SessionLocation?
    /// The latest activity (by session key) of every session of `runtime` in folder `cwd` that a process
    /// running now could still host, including sessions `observe` no longer returns (beyond the read window).
    /// Empty when the source keeps no such sessions (e.g. a registry whose files go when the process exits).
    func sessions(_ runtime: Runtime, inFolder cwd: String) -> [String: Date]
    /// What tells these sessions of `runtime` apart on their cards (title, id and start), by session key, also
    /// for sessions `observe` no longer returns. Only sessions the source can still find are in the result.
    func labels(_ runtime: Runtime, sessionKeys: Set<String>) -> [String: SessionLabel]
}

extension SessionProbe {
    public func locate(_ runtime: Runtime, sessionKey: String) -> SessionLocation? { nil }
    public func sessions(_ runtime: Runtime, inFolder cwd: String) -> [String: Date] { [:] }
    public func labels(_ runtime: Runtime, sessionKeys: Set<String>) -> [String: SessionLabel] { [:] }
}
