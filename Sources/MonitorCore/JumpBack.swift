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

    public init(runtime: Runtime, sessionID: String, cwd: String?, pid: Int32?, lastActivityAt: Date? = nil) {
        self.runtime = runtime
        self.sessionID = sessionID
        self.cwd = cwd
        self.pid = pid
        self.lastActivityAt = lastActivityAt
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

/// Finds the app that hosts a session: the session's process (the one the data source records, otherwise
/// the runtime's CLIs in the session's folder that could be it), then its parents up to the first one that
/// is a regular app. When those processes lead to different apps (or some to none, e.g. under tmux), the
/// session's own one cannot be told and nothing is found. `application(pid)` says whether a process is a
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
        let hosts = candidates(location).map(host)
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
    /// the process exited may belong to another process by now), otherwise every CLI of the runtime in that
    /// folder that had started by the session's last recorded activity.
    func candidates(_ location: SessionLocation) -> [Int32] {
        let folder = location.cwd.map(canonicalPath)
        let clis = processes.processes(matching: Self.cliNames(location.runtime)).filter { process in
            guard let started = process.startedAt, let active = location.lastActivityAt else { return true }
            return started <= active.addingTimeInterval(1)
        }
        if let pid = location.pid, let process = clis.first(where: { $0.pid == pid }),
           folder == nil || process.cwd.map(canonicalPath) == folder {
            return [pid]
        }
        guard let folder else { return [] }
        return clis.filter { $0.cwd.map(canonicalPath) == folder }.map(\.pid)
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
}

/// What a click on a card did. A 「等你处理」 entry is handled either way (`HandledReason.openedCard`); a
/// 「正在运行」 card stays as it is.
public enum JumpBackOutcome: Equatable, Sendable {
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
        case .activated(let app): return "已切换到 \(app)"
        case .copied: return "没找到会话所在的应用，已复制工作目录和会话标识"
        case .copiedProject: return "已不知道这个会话在哪，已复制项目名"
        }
    }
}

/// A click on a card: bring the hosting app forward when it can be found, otherwise copy what finds the
/// session again. No AppleScript and nothing that needs Accessibility or Automation access:
/// `activate` only asks the system to activate a running app.
public enum JumpBack {
    public static func perform(location: SessionLocation?, project: String,
                               locate: (SessionLocation) -> HostApplication?,
                               activate: (HostApplication) -> Bool,
                               copy: (String) -> Void) -> JumpBackOutcome {
        guard let location else {
            copy(project)
            return .copiedProject
        }
        if let app = locate(location), activate(app) {
            return .activated(app.name)
        }
        copy(location.clipboardText)
        return .copied
    }
}
