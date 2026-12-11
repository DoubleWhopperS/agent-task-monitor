import Foundation

/// Reads Claude Code's per-process session registry (`~/.claude/sessions/<pid>.json`).
///
/// Only the registry is read. Conversation transcripts are never opened.
public final class ClaudeRegistryProbe: SessionProbe {
    /// Shape of one registry file. Every field is optional so format drift degrades instead of failing.
    struct Record: Decodable {
        var pid: Int32?
        var sessionId: String?
        var cwd: String?
        var startedAt: Double?
        var procStart: String?
        var kind: String?
        var entrypoint: String?
        var status: String?
        var statusUpdatedAt: Double?
        var updatedAt: Double?
    }

    public let root: URL
    private let processes: ProcessInspecting
    /// An idle session whose status changed later than this after start has finished at least one turn.
    public static let completedAfterStart: TimeInterval = 2

    public init(root: URL = DefaultRoots.claudeSessions, processes: ProcessInspecting = LiveProcessTable()) {
        self.root = root
        self.processes = processes
    }

    public func observe() -> [ProbeResult] {
        let source = "claude-code/registry"
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return [ProbeResult(runtime: .claudeCode, source: source, status: .notInstalled, sessions: [])]
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var sessions: [SessionObservation] = []
        var failures = 0
        var candidates = 0
        for name in files where name.hasSuffix(".json") && Int32(name.dropLast(5)) != nil {
            candidates += 1
            let url = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  let pid = record.pid, let sessionID = record.sessionId else {
                failures += 1
                continue
            }
            sessions.append(Self.observation(from: record, pid: pid, sessionID: sessionID, alive: isSameProcessAlive(pid: pid, procStart: record.procStart)))
        }
        let status: SourceStatus = (candidates > 0 && failures == candidates) ? .readLimited("registry format not recognised") : .ok
        return [ProbeResult(runtime: .claudeCode, source: source, status: status, sessions: sessions)]
    }

    static func observation(from record: Record, pid: Int32, sessionID: String, alive: Bool) -> SessionObservation {
        let started = record.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        let statusAt = record.statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        let raw = record.status ?? "<none>"
        return SessionObservation(
            runtime: .claudeCode,
            entry: entry(for: record.entrypoint),
            entryRaw: record.entrypoint ?? "<none>",
            sessionID: sessionID,
            cwd: record.cwd,
            state: classify(status: record.status, startedAt: started, statusUpdatedAt: statusAt, alive: alive),
            rawStatus: raw,
            processAlive: alive,
            startedAt: started,
            statusUpdatedAt: statusAt,
            lastUserInputAt: nil,
            parentSessionID: nil,
            isSubagent: false
        )
    }

    public static func entry(for entrypoint: String?) -> Entry {
        switch entrypoint {
        case "cli": return .cli
        case "claude-desktop", "claude-vscode", "claude-jetbrains": return .gui
        case let value? where value.hasPrefix("sdk"): return .hosted
        default: return .unknown
        }
    }

    static let waitingStatuses: Set<String> = ["waiting", "needs_input", "requires_action", "permission"]

    public static func classify(status: String?, startedAt: Date?, statusUpdatedAt: Date?, alive: Bool) -> SessionState {
        guard alive else {
            // The registry entry outlived its process: gone mid-turn (running or waiting) is an interruption.
            if let status, status == "busy" || waitingStatuses.contains(status) { return .aborted }
            return .ended
        }
        switch status {
        case "busy":
            return .running
        case "idle":
            if let started = startedAt, let changed = statusUpdatedAt,
               changed.timeIntervalSince(started) > completedAfterStart {
                return .completed
            }
            return .idle
        case let value? where waitingStatuses.contains(value):
            return .waiting
        default:
            return .unknown
        }
    }

    /// Alive and, when the registry recorded a process start, still the same process (guards PID reuse).
    private func isSameProcessAlive(pid: Int32, procStart: String?) -> Bool {
        guard processes.isAlive(pid: pid) else { return false }
        guard let procStart, let actual = processes.startTime(pid: pid) else { return true }
        let candidates = Self.parseProcStart(procStart)
        guard !candidates.isEmpty else { return true }
        return candidates.contains { abs(actual.timeIntervalSince($0)) < 3 }
    }

    /// Parses the `ps -o lstart` style value, e.g. `Thu Jan 15 10:00:00 2026`.
    /// The value carries no zone; observed files use UTC, so both UTC and local readings are returned.
    static func parseProcStart(_ value: String) -> [Date] {
        let collapsed = value.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return [TimeZone(identifier: "UTC")!, TimeZone.current].compactMap { zone in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
            return formatter.date(from: collapsed)
        }
    }
}

/// Default data roots. Only used when no root is injected.
public enum DefaultRoots {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    public static var claudeSessions: URL { home.appendingPathComponent(".claude/sessions") }
    public static var codexSessions: URL { home.appendingPathComponent(".codex/sessions") }
    public static var antigravityIDE: URL { home.appendingPathComponent(".gemini/antigravity") }
    public static var antigravityCLI: URL { home.appendingPathComponent(".gemini/antigravity-cli") }
}
