import Foundation

/// Reads Claude Code's per-process session registry (`~/.claude/sessions/<pid>.json`).
///
/// Only the registry is read. Conversation transcripts are never opened. A session's title is the registry's
/// `name` (the desktop app keeps it in step with the title it shows), unless `nameSource` says the name was
/// derived from the folder (`derived`), which tells sessions apart no better than the folder does.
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
        // Only for the title and the experimental link: a value of another type is dropped, not the record.
        var name: LenientString?
        var nameSource: LenientString?
        var hostSessionId: LenientString?
    }

    /// A string field that reads as nil when it holds another type, so the record still decodes.
    struct LenientString: Decodable {
        let value: String?
        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    public let root: URL
    private let processes: ProcessInspecting
    /// An idle session whose status changed later than this after start has finished at least one turn.
    public static let completedAfterStart: TimeInterval = 2
    /// Start of the current or last turn per session. The registry keeps only the latest status change,
    /// so the moment a turn started is remembered from the poll that first saw it busy. `end` is the
    /// status time when the turn was seen to finish; a later status time that was never seen busy means
    /// a whole turn happened between polls, and its start is unknown.
    private var turns: [String: (start: Date?, active: Bool, end: Date?)] = [:]
    /// Session id last read from each registry file, to name the session of a file that cannot be read now.
    private var knownIDs: [String: String] = [:]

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
        var unreadable = Set<String>()
        var unknownFailures = 0
        var candidates = 0
        for name in files where name.hasSuffix(".json") && Int32(name.dropLast(5)) != nil {
            candidates += 1
            let url = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  let pid = record.pid, let sessionID = record.sessionId else {
                failures += 1
                if let known = knownIDs[name] { unreadable.insert(known) } else { unknownFailures += 1 }
                continue
            }
            var observation = Self.observation(from: record, pid: pid, sessionID: sessionID, alive: isSameProcessAlive(pid: pid, procStart: record.procStart))
            knownIDs[name] = observation.sessionID
            observation.turnStartedAt = trackTurn(observation)
            sessions.append(observation)
        }
        // A file that failed to decode this time (e.g. read while being rewritten) keeps its turn.
        if failures == 0 {
            let present = Set(sessions.map(\.sessionID))
            turns = turns.filter { present.contains($0.key) }
        }
        let names = Set(files)
        knownIDs = knownIDs.filter { names.contains($0.key) }
        // One unreadable file is enough to say so. Its session is missing from this read and must not look
        // closed: the source names it when an earlier read showed whose file it is, and otherwise cannot say
        // which session it missed.
        let status: SourceStatus
        if failures == 0 {
            status = .ok
        } else {
            status = .readLimited(failures == candidates ? "registry format not recognised" : "\(failures) of \(candidates) registry files not recognised")
        }
        return [ProbeResult(runtime: .claudeCode, source: source, status: status, sessions: sessions,
                            unreadableSessionIDs: failures > 0 && unknownFailures == 0 ? unreadable : nil)]
    }

    private func trackTurn(_ observation: SessionObservation) -> Date? {
        let key = observation.sessionID
        let at = observation.statusUpdatedAt
        guard observation.state == .running || observation.state == .waiting else {
            guard var turn = turns[key] else { return nil }
            if turn.active {
                turn.active = false
                turn.end = at
                turns[key] = turn
                return turn.start
            }
            if turn.end == at { return turn.start }
            turns[key] = nil // the status moved again without a busy poll: this turn's start is unknown
            return nil
        }
        if let turn = turns[key], turn.active { return turn.start }
        // First sighting of a turn. `busy` carries the time it became busy. A turn first seen at a
        // permission prompt (`waiting`) started earlier than its status time: unknown.
        let start = observation.state == .running ? at : nil
        turns[key] = (start, true, nil)
        return start
    }

    static func observation(from record: Record, pid: Int32, sessionID: String, alive: Bool) -> SessionObservation {
        let started = record.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        let statusAt = record.statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        let raw = record.status ?? "<none>"
        let state = classify(status: record.status, startedAt: started, statusUpdatedAt: statusAt, alive: alive)
        return SessionObservation(
            runtime: .claudeCode,
            entry: entry(for: record.entrypoint),
            entryRaw: record.entrypoint ?? "<none>",
            sessionID: sessionID,
            cwd: record.cwd,
            state: state,
            rawStatus: raw,
            processAlive: alive,
            startedAt: started,
            statusUpdatedAt: statusAt,
            lastUserInputAt: nil,
            parentSessionID: nil,
            isSubagent: false,
            // Back to idle is recorded with its time; a busy entry whose process is gone has no end record.
            turnEndedAt: state == .completed ? statusAt : nil,
            pid: pid,
            title: title(name: record.name?.value, source: record.nameSource?.value),
            hostSessionID: record.hostSessionId?.value.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// The registry's `name` as a title: none when it is empty or derived from the folder.
    static func title(name: String?, source: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, source != "derived" else { return nil }
        return name
    }

    public static func entry(for entrypoint: String?) -> Entry {
        switch entrypoint {
        case "cli": return .cli
        case "claude-desktop": return .desktop
        case "claude-vscode", "claude-jetbrains": return .gui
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
