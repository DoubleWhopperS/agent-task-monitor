import Foundation

/// Where a session can be found again. Kept in memory while the monitor runs and never saved: the ledger
/// keeps hashes only. When the monitor no longer has it (after a restart, a session beyond the read window),
/// the data source is asked again (`SessionProbe.locate`).
public struct SessionLocation: Equatable, Sendable {
    public var runtime: Runtime
    public var sessionID: String
    public var cwd: String?
    /// The runtime's process for the session, when the data source records it.
    public var pid: Int32?
    /// The latest time the data source recorded for the session. A process started after it cannot be the
    /// session's own (e.g. another session started in the same folder later).
    public var lastActivityAt: Date?
    /// The latest activity of each other session of the runtime in the same folder that is not known to
    /// have ended (from the last poll). Where the source records no process, the CLIs in the folder are
    /// trusted only when each of these sessions, and this one, can have a process of its own among them.
    public var otherSessionsInFolder: [Date]
    /// A desktop app session is hosted by the app itself, whatever its folder.
    public var entry: Entry
    /// The desktop app's own id of the session (Claude registry `hostSessionId`), for `JumpBack.sessionURL`.
    public var hostSessionID: String?

    public init(runtime: Runtime, sessionID: String, cwd: String?, pid: Int32?, lastActivityAt: Date? = nil,
                otherSessionsInFolder: [Date] = [], entry: Entry = .cli, hostSessionID: String? = nil) {
        self.runtime = runtime
        self.sessionID = sessionID
        self.cwd = cwd
        self.pid = pid
        self.lastActivityAt = lastActivityAt
        self.otherSessionsInFolder = otherSessionsInFolder
        self.entry = entry
        self.hostSessionID = hostSessionID
    }

    /// What the clipboard gets when the host app cannot be brought forward: the working directory and the
    /// session id, one per line.
    public var clipboardText: String {
        [cwd, sessionID].compactMap { $0 }.joined(separator: "\n")
    }
}

/// A regular app (a terminal or an editor) that hosts a session's process.
public struct HostApplication: Equatable, Sendable {
    public var pid: Int32
    public var name: String

    public init(pid: Int32, name: String) {
        self.pid = pid
        self.name = name
    }
}

/// Finds the app that hosts a session. A desktop app session is hosted by the runtime's desktop app (the
/// Claude app; the Codex app, which ships as ChatGPT.app), an Antigravity IDE conversation by the Antigravity
/// app (`sessionApps`). Otherwise: the session's process (the one the data source records, otherwise
/// the runtime's CLIs in the session's folder that could be it), then its parents up to the first one that
/// is a regular app. Nothing is found when the session's own process cannot be told: those processes lead
/// to different apps (or some to none, e.g. under tmux), or the sessions in the folder cannot each have a
/// process of their own (some session's process has exited, perhaps this one's). `application(pid)` says whether a process is a
/// regular app; the app answers it with `NSRunningApplication`. Only reads the process table.
public struct HostLocator: Sendable {
    public static let maxDepth = 32
    let processes: ProcessInspecting
    let application: @Sendable (Int32) -> HostApplication?

    public init(processes: ProcessInspecting = LiveProcessTable(), application: @escaping @Sendable (Int32) -> HostApplication?) {
        self.processes = processes
        self.application = application
    }

    public func locate(_ location: SessionLocation) -> HostApplication? {
        let hosts = candidates(location).map(\.pid).map(host)
        guard let first = hosts.first, let app = first, hosts.allSatisfy({ $0 == app }) else { return nil }
        return app
    }

    /// The first regular app among a process and its parents.
    func host(_ pid: Int32) -> HostApplication? {
        var current: Int32? = pid
        var depth = 0
        while let process = current, process > 1, depth < Self.maxDepth {
            if let app = application(process) { return app }
            current = processes.parent(of: process)
            depth += 1
        }
        return nil
    }

    /// The session's process when it is still the runtime's CLI in the session's folder (a pid kept after
    /// the process exited may belong to another process by now). Otherwise every CLI of the runtime in that
    /// folder that had started by the session's last recorded activity, provided every session there not
    /// known to have ended can have a process of its own among the folder's CLIs; if not, some session's
    /// process has exited, perhaps this one's, and none is trusted.
    func candidates(_ location: SessionLocation) -> [ProcessRecord] {
        if let apps = Self.sessionApps(location.runtime, location.entry, in: processes) {
            return apps
        }
        let folder = location.cwd.map(canonicalPath)
        let clis = processes.processes(matching: Self.cliNames(location.runtime))
        if let pid = location.pid, let process = clis.first(where: { $0.pid == pid }),
           Self.could(process, host: location.lastActivityAt),
           folder == nil || process.cwd.map(canonicalPath) == folder {
            return [process]
        }
        guard let folder else { return [] }
        let inFolder = clis.filter { $0.cwd.map(canonicalPath) == folder }
        let sessions = [location.lastActivityAt] + location.otherSessionsInFolder.map { Optional($0) }
        guard Self.eachHasItsOwnProcess(sessions, among: inFolder) else { return [] }
        return inFolder.filter { Self.could($0, host: location.lastActivityAt) }
    }

    /// Whether every session (by its last activity) can be given a different process that could host it
    /// (a bipartite matching, by augmenting paths; folders hold a handful of sessions).
    static func eachHasItsOwnProcess(_ sessions: [Date?], among processes: [ProcessRecord]) -> Bool {
        guard sessions.count <= processes.count else { return false }
        var owner = [Int?](repeating: nil, count: processes.count)
        func assign(_ session: Int, _ tried: inout [Bool]) -> Bool {
            for index in processes.indices where !tried[index] && could(processes[index], host: sessions[session]) {
                tried[index] = true
                if let other = owner[index], !assign(other, &tried) { continue }
                owner[index] = session
                return true
            }
            return false
        }
        for session in sessions.indices {
            var tried = [Bool](repeating: false, count: processes.count)
            if !assign(session, &tried) { return false }
        }
        return true
    }

    /// A process can host a session only if it had started by the session's last recorded activity.
    static func could(_ process: ProcessRecord, host lastActivity: Date?) -> Bool {
        guard let started = process.startedAt, let lastActivity else { return true }
        return started <= lastActivity.addingTimeInterval(1)
    }

    /// Process names of each runtime's CLI. Claude Code's native install runs a file named after its
    /// version (`~/.local/bin/claude` links to `versions/2.1.346`), so either name can show.
    static func cliNames(_ runtime: Runtime) -> @Sendable (String) -> Bool {
        switch runtime {
        case .claudeCode: return { $0 == "claude" || $0.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil }
        case .codex: return { $0 == "codex" || $0.hasPrefix("codex-") }
        case .antigravity: return { $0 == "agy" }
        }
    }

    /// The processes of the app that hosts every session of an entry itself (its main executable), or nil when
    /// the entry's sessions run in processes of their own. The Claude app runs as `Claude`. The Codex desktop
    /// app ships as ChatGPT.app with bundle `com.openai.codex`; the ChatGPT chat app has the same process name,
    /// so only the bundle tells them apart. The Antigravity IDE (`com.google.antigravity`) hosts its
    /// conversations itself.
    public static func sessionApps(_ runtime: Runtime, _ entry: Entry, in processes: ProcessInspecting) -> [ProcessRecord]? {
        switch (runtime, entry) {
        case (.claudeCode, .desktop):
            return processes.processes(matching: { $0 == "Claude" })
        case (.codex, .desktop):
            return processes.processes(matching: { $0 == "ChatGPT" || $0 == "Codex" })
                .filter { $0.bundleID == codexDesktopBundleID }
        case (.antigravity, .gui):
            return processes.processes(matching: { $0 == "Antigravity" })
                .filter { $0.bundleID == antigravityBundleID }
        default:
            return nil
        }
    }

    public static let codexDesktopBundleID = "com.openai.codex"
    public static let antigravityBundleID = "com.google.antigravity"
}

/// What a click on a card did. A 「等你处理」 entry is handled either way (`HandledReason.openedCard`); a
/// 「正在运行」 card stays as it is.
public enum JumpBackOutcome: Equatable, Sendable {
    /// The experimental link to the session (`JumpBack.sessionURL`) was handed to the system, which found an
    /// app for it. Whether the app shows that session is not known (PLAN v3 C4, checklist item U5).
    case openedSession
    /// The app hosting the session was brought to the front.
    case activated(String)
    /// No hosting app was found, or it did not come forward: the clipboard holds the working directory and
    /// the session id.
    case copied
    /// Neither the monitor nor the data source knows where the session is any more: the clipboard holds the
    /// project name.
    case copiedProject

    /// One line for the panel.
    public var notice: String {
        switch self {
        case .openedSession: return "已请 Claude 打开这个会话（实验功能）"
        case .activated(let app): return "已切换到 \(app)"
        case .copied: return "没找到会话所在的应用，已复制工作目录和会话标识"
        case .copiedProject: return "已不知道这个会话在哪，已复制项目名"
        }
    }
}

/// A click on a card: bring the hosting app forward when it can be found, otherwise copy what finds the
/// session again. No AppleScript and nothing that needs Accessibility or Automation access:
/// `activate` only asks the system to activate a running app, `openURL` only hands a link to the system.
public enum JumpBack {
    /// - Parameters:
    ///   - openSessionLinks: the experimental setting (`Preferences.experimentalSessionLinks`). Only when it is
    ///     on, a Claude desktop session with a `hostSessionID` is opened through `sessionURL`; when the system
    ///     cannot open the link, the app is brought forward as usual. Off, no link is opened.
    public static func perform(location: SessionLocation?, project: String,
                               openSessionLinks: Bool = false,
                               openURL: (URL) -> Bool = { _ in false },
                               locate: (SessionLocation) -> HostApplication?,
                               activate: (HostApplication) -> Bool,
                               copy: (String) -> Void) -> JumpBackOutcome {
        guard let location else {
            copy(project)
            return .copiedProject
        }
        if openSessionLinks, let url = sessionURL(location), openURL(url) {
            return .openedSession
        }
        if let app = locate(location), activate(app) {
            return .activated(app.name)
        }
        copy(location.clipboardText)
        return .copied
    }

    /// `claude://code/continue?session=<hostSessionId>` for a Claude desktop session: a route the Claude app
    /// registers, undocumented and unverified (PLAN v3 C4). nil for any other session.
    public static func sessionURL(_ location: SessionLocation) -> URL? {
        guard location.runtime == .claudeCode, location.entry == .desktop,
              let id = location.hostSessionID, !id.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/continue"
        components.queryItems = [URLQueryItem(name: "session", value: id)]
        return components.url
    }
}
