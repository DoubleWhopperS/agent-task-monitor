import Foundation

/// Reads Codex rollout files (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`).
///
/// Only lifecycle lines are decoded (`session_meta` and a handful of `event_msg` types).
/// Message bodies are skipped and never stored. Files are read incrementally between polls.
/// Session titles come from `session_index.jsonl` next to the sessions folder (`id` and `thread_name`; the
/// last line of an id wins). `codex exec` runs and subthreads are not in it.
public final class CodexRolloutProbe: SessionProbe {
    struct Summary: Equatable {
        var id: String?
        var cwd: String?
        var sourceRaw = "<none>"
        var originator: String?
        var isSubagent = false
        var parentID: String?
        var startedAt: Date?
        /// Name of the last lifecycle event (`task_started`, `task_complete`, `turn_aborted`, or a request type).
        var lastLifecycle: String?
        var lastLifecycleAt: Date?
        var lastUserInputAt: Date?
        /// A request-for-user event is the latest thing that happened in the turn.
        var waitingOpen = false
        /// Earliest `user_message` / `task_started` timestamp of the current or last turn.
        var turnStartedAt: Date?
        var turnOpen = false
        var turnHasTaskStarted = false
    }

    private struct Cached {
        var offset: UInt64
        var summary: Summary
    }

    public let root: URL
    /// `session_index.jsonl`; read again only when its size or modification time changes.
    public let index: URL
    public let maxAge: TimeInterval
    private let processes: ProcessInspecting
    private let now: () -> Date
    private var cache: [String: Cached] = [:]
    /// `session_meta` lines of rollouts read for a click (`locate`, `sessions(inFolder:)`); a rollout's first
    /// line never changes.
    private var firstLines: [String: Summary] = [:]
    /// Titles by session id from `index`, with the size and modification time they were read at. Memory only.
    private var titles: (size: UInt64, modified: Date, byID: [String: String])?

    /// Event types that mean the agent is blocked on the user.
    static let waitingEventTypes: Set<String> = [
        "exec_approval_request", "apply_patch_approval_request", "request_user_input",
        "elicitation_request", "request_permissions",
    ]
    static let lifecycleTypes: Set<String> = ["task_started", "task_complete", "turn_aborted"]

    /// - Parameter index: defaults to `session_index.jsonl` in the folder that holds `root`.
    public init(
        root: URL = DefaultRoots.codexSessions,
        index: URL? = nil,
        maxAge: TimeInterval = 48 * 3600,
        processes: ProcessInspecting = LiveProcessTable(),
        now: @escaping () -> Date = Date.init
    ) {
        self.root = root
        self.index = index ?? root.deletingLastPathComponent().appendingPathComponent("session_index.jsonl")
        self.maxAge = maxAge
        self.processes = processes
        self.now = now
    }

    public func observe() -> [ProbeResult] {
        let source = "codex/rollouts"
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return [ProbeResult(runtime: .codex, source: source, status: .notInstalled, sessions: [])]
        }
        let cutoff = now().addingTimeInterval(-maxAge)
        var sessions: [SessionObservation] = []
        var unreadable = 0
        var seen = 0
        let codexProcesses = processes.processes(matching: { $0 == "codex" || $0.hasPrefix("codex-") })
        // The desktop app hosts all its sessions in one process: they are alive while the app runs.
        let desktopRunning = !(HostLocator.sessionApps(.codex, .desktop, in: processes) ?? []).isEmpty
        let titles = readTitles()
        let files = rolloutFiles()
        let present = Set(files.map(\.path))
        cache = cache.filter { present.contains($0.key) }

        for file in files {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let modified = attributes[.modificationDate] as? Date, modified >= cutoff else { continue }
            seen += 1
            guard let summary = summary(for: file), let id = summary.id else {
                unreadable += 1
                continue
            }
            let entry = Self.entry(source: summary.sourceRaw, originator: summary.originator)
            let alive: Bool?
            switch entry {
            case .desktop: alive = desktopRunning
            case .gui: alive = nil
            default: alive = summary.cwd.map { Self.hasOwner(summary, cwd: $0, among: codexProcesses) }
            }
            sessions.append(SessionObservation(
                runtime: .codex,
                entry: entry,
                entryRaw: summary.sourceRaw,
                sessionID: id,
                cwd: summary.cwd,
                state: Self.classify(summary, alive: alive),
                rawStatus: summary.lastLifecycle ?? "<none>",
                processAlive: alive,
                startedAt: summary.startedAt,
                statusUpdatedAt: summary.lastLifecycleAt,
                lastUserInputAt: summary.lastUserInputAt,
                parentSessionID: summary.parentID,
                isSubagent: summary.isSubagent,
                turnStartedAt: summary.turnStartedAt,
                turnEndedAt: ["task_complete", "turn_aborted"].contains(summary.lastLifecycle ?? "") ? summary.lastLifecycleAt : nil,
                title: titles[id]
            ))
        }
        let status: SourceStatus = (seen > 0 && unreadable == seen) ? .readLimited("rollout format not recognised") : .ok
        return [ProbeResult(runtime: .codex, source: source, status: status, sessions: sessions)]
    }

    /// A session's place from its rollout, whatever its age: the `session_meta` line gives the id and the
    /// working directory. Used for a click on a card whose session the monitor no longer has in memory
    /// (after a restart, or idle beyond `maxAge`). A rollout is named after its session id, so only the
    /// matching file is opened, and only its first line is read when it is not in the cache.
    public func locate(_ runtime: Runtime, sessionKey key: String) -> SessionLocation? {
        guard runtime == .codex else { return nil }
        for file in rolloutFiles() {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.count > 36, sessionKey(runtime: .codex, sessionID: String(name.suffix(36))) == key,
                  let summary = known(file), let id = summary.id,
                  sessionKey(runtime: .codex, sessionID: id) == key else { continue }
            let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            let activity = [summary.startedAt, summary.lastLifecycleAt, summary.lastUserInputAt, modified].compactMap { $0 }.max()
            return SessionLocation(runtime: .codex, sessionID: id, cwd: summary.cwd, pid: nil, lastActivityAt: activity,
                                   entry: Self.entry(source: summary.sourceRaw, originator: summary.originator))
        }
        return nil
    }

    /// Every Codex session in folder `cwd` whose rollout was written to after the oldest `codex` process now
    /// running there started: those processes may host it, wherever it is relative to the read window (an
    /// idle session's rollout can be days old while its CLI still runs). Used for a click, so that a card is
    /// matched to a process only when the folder's other sessions are known. Only the first line of
    /// rollouts in that time span is read (and kept); none when no `codex` runs in the folder.
    public func sessions(_ runtime: Runtime, inFolder cwd: String) -> [String: Date] {
        guard runtime == .codex else { return [:] }
        let folder = canonicalPath(cwd)
        let running = processes.processes(matching: { $0 == "codex" || $0.hasPrefix("codex-") })
            .filter { $0.cwd.map(canonicalPath) == folder }
        guard !running.isEmpty else { return [:] }
        // A process without a start time could host any session.
        let since = running.map { $0.startedAt ?? .distantPast }.min()!.addingTimeInterval(-1)
        var found: [String: Date] = [:]
        // The same folder can be recorded under another path (a symbolic link, `/var` for `/private/var`):
        // every recorded path is resolved, once per distinct path.
        var resolved: [String: String] = [:]
        for file in rolloutFiles() {
            guard let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                  modified >= since, let summary = known(file), let id = summary.id, !summary.isSubagent,
                  let sessionCWD = summary.cwd else { continue }
            if resolved[sessionCWD] == nil { resolved[sessionCWD] = canonicalPath(sessionCWD) }
            guard resolved[sessionCWD] == folder else { continue }
            found[sessionKey(runtime: .codex, sessionID: id)] =
                [summary.startedAt, summary.lastLifecycleAt, summary.lastUserInputAt, modified].compactMap { $0 }.max()
        }
        return found
    }

    /// Labels of sessions found by their rollout's file name, from its first line (`session_meta`: id and start)
    /// and the title index; one walk of the sessions folder for all keys.
    public func labels(_ runtime: Runtime, sessionKeys keys: Set<String>) -> [String: SessionLabel] {
        guard runtime == .codex, !keys.isEmpty else { return [:] }
        let titles = readTitles()
        var found: [String: SessionLabel] = [:]
        for file in rolloutFiles() {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.count > 36 else { continue }
            let key = sessionKey(runtime: .codex, sessionID: String(name.suffix(36)))
            guard keys.contains(key), found[key] == nil, let summary = known(file), let id = summary.id,
                  sessionKey(runtime: .codex, sessionID: id) == key else { continue }
            found[key] = SessionLabel(title: titles[id], sessionID: id, startedAt: summary.startedAt)
        }
        return found
    }

    /// Titles by session id. A missing or unreadable index gives none; a line that does not parse is skipped.
    private func readTitles() -> [String: String] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: index.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date else {
            titles = nil
            return [:]
        }
        if let titles, titles.size == size, titles.modified == modified { return titles.byID }
        guard let data = try? Data(contentsOf: index) else { return titles?.byID ?? [:] }
        let byID = Self.titles(fromIndex: data)
        titles = (size, modified, byID)
        return byID
    }

    /// `id` → `thread_name` from the lines of `session_index.jsonl` that parse as a whole JSON object (a last
    /// line still being written does not, and is skipped); a later line of an id replaces an earlier one, and an
    /// empty name removes the title.
    static func titles(fromIndex data: Data) -> [String: String] {
        var byID: [String: String] = [:]
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = object["id"] as? String else { continue }
            let name = (object["thread_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            byID[id] = name.isEmpty ? nil : name
        }
        return byID
    }

    /// What the probe knows of a rollout: the poll's summary, otherwise its first line (read once).
    private func known(_ file: URL) -> Summary? {
        if let summary = cache[file.path]?.summary ?? firstLines[file.path] { return summary }
        let summary = Self.meta(of: file)
        firstLines[file.path] = summary
        return summary
    }

    /// The `session_meta` (first) line of a rollout.
    static func meta(of file: URL) -> Summary? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while data.count < 4 << 20, let chunk = try? handle.read(upToCount: 64 << 10), !chunk.isEmpty {
            if let newline = chunk.firstIndex(of: 0x0A) {
                data.append(chunk[chunk.startIndex..<newline])
                var summary = Summary()
                fold(line: data, into: &summary)
                return summary
            }
            data.append(chunk)
        }
        return nil
    }

    /// Rollouts do not record a pid and are not kept open, so a session is attributed to a live `codex`
    /// process in the same working directory that started before the session's last activity. A process
    /// started later cannot have written it (e.g. a new session in the same folder after a crash).
    static func hasOwner(_ summary: Summary, cwd: String, among processes: [ProcessRecord]) -> Bool {
        let folder = canonicalPath(cwd)
        let lastActivity = [summary.startedAt, summary.lastLifecycleAt, summary.lastUserInputAt].compactMap { $0 }.max()
        return processes.contains { process in
            guard let processCWD = process.cwd, canonicalPath(processCWD) == folder else { return false }
            guard let started = process.startedAt, let lastActivity else { return true }
            return started <= lastActivity.addingTimeInterval(1)
        }
    }

    static func classify(_ summary: Summary, alive: Bool?) -> SessionState {
        if summary.waitingOpen { return alive == false ? .aborted : .waiting }
        switch summary.lastLifecycle {
        case "task_started"?:
            return alive == false ? .aborted : .running
        case "task_complete"?:
            return alive == false ? .ended : .completed
        case "turn_aborted"?:
            return .aborted
        case nil:
            return alive == false ? .ended : .idle
        case let event? where waitingEventTypes.contains(event) || event.hasSuffix("_approval_request"):
            // The request was answered and the turn moved on.
            return alive == false ? .aborted : .running
        default:
            return .unknown
        }
    }

    public static func entry(source: String, originator: String?) -> Entry {
        switch source {
        case "cli": return .cli
        // The desktop app records its sessions with the editor extension's source; its originator tells them apart.
        case "vscode": return originator == "Codex Desktop" ? .desktop : .gui
        case "exec", "mcp", "app_server": return .hosted
        default:
            switch originator {
            case "codex_cli_rs"?: return .cli
            case "Codex Desktop"?: return .desktop
            case "codex_vscode"?: return .gui
            case "codex_exec"?: return .hosted
            default: return .unknown
            }
        }
    }

    // MARK: - Reading

    private func rolloutFiles() -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator
        where url.lastPathComponent.hasPrefix("rollout-") && url.pathExtension == "jsonl" {
            files.append(url)
        }
        return files
    }

    /// Reads new complete lines since the last poll and folds them into the cached summary.
    private func summary(for file: URL) -> Summary? {
        let key = file.path
        guard let handle = try? FileHandle(forReadingFrom: file) else { return cache[key]?.summary }
        defer { try? handle.close() }
        var cached = cache[key] ?? Cached(offset: 0, summary: Summary())
        guard let end = try? handle.seekToEnd() else { return cached.summary }
        if end < cached.offset { cached = Cached(offset: 0, summary: Summary()) } // truncated / replaced
        guard end > cached.offset else {
            cache[key] = cached
            return cached.summary
        }
        try? handle.seek(toOffset: cached.offset)
        guard let chunk = try? handle.read(upToCount: Int(end - cached.offset)) else { return cached.summary }
        // Only consume up to the last newline; a partial trailing line is read again next time.
        guard let lastNewline = chunk.lastIndex(of: 0x0A) else {
            cache[key] = cached
            return cached.summary
        }
        let complete = chunk[chunk.startIndex...lastNewline]
        for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) {
            Self.fold(line: Data(line), into: &cached.summary)
        }
        cached.offset += UInt64(complete.count)
        cache[key] = cached
        return cached.summary
    }

    private static let markers: [Data] = [
        "\"session_meta\"", "\"task_started\"", "\"task_complete\"", "\"turn_aborted\"", "\"user_message\"",
        "_approval_request\"", "\"request_user_input\"", "\"elicitation_request\"", "\"request_permissions\"",
        "\"response_item\"", "\"event_msg\"",
    ].map { Data($0.utf8) }

    /// Folds one JSONL line into the summary. Only type names, ids, cwd and timestamps are kept.
    static func fold(line: Data, into summary: inout Summary) {
        // Cheap pre-filter so large message lines are not decoded unless they can matter.
        let interesting = markers.prefix(9).contains { line.range(of: $0) != nil }
        if !interesting {
            if summary.waitingOpen, line.range(of: markers[9]) != nil || line.range(of: markers[10]) != nil,
               line.range(of: Data("\"token_count\"".utf8)) == nil {
                summary.waitingOpen = false // the turn moved on after the request
            }
            return
        }
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return }
        let timestamp = (object["timestamp"] as? String).flatMap(parseTimestamp)
        let payload = object["payload"] as? [String: Any] ?? [:]
        switch type {
        case "session_meta":
            summary.id = (payload["id"] as? String) ?? (payload["session_id"] as? String)
            summary.cwd = payload["cwd"] as? String
            summary.originator = payload["originator"] as? String
            summary.startedAt = (payload["timestamp"] as? String).flatMap(parseTimestamp) ?? timestamp
            summary.parentID = payload["parent_thread_id"] as? String
            if let source = payload["source"] as? String {
                summary.sourceRaw = source
            } else if let source = payload["source"] as? [String: Any], let sub = source["subagent"] {
                summary.isSubagent = true
                if let kind = sub as? String {
                    summary.sourceRaw = "subagent:\(kind)"
                } else if let kind = (sub as? [String: Any])?.keys.sorted().first {
                    let detail = (sub as? [String: Any])?[kind] as? String
                    summary.sourceRaw = "subagent:\(detail ?? kind)"
                } else {
                    summary.sourceRaw = "subagent"
                }
            }
            if summary.parentID != nil { summary.isSubagent = true }
        case "event_msg":
            guard let eventType = payload["type"] as? String else { return }
            if eventType == "task_started" || eventType == "user_message" {
                // A second task_started in an open turn means the previous turn ended without a
                // completion record (the process was killed): a new turn starts here.
                let newTurn = !summary.turnOpen || (eventType == "task_started" && summary.turnHasTaskStarted)
                if newTurn {
                    summary.turnStartedAt = timestamp
                    summary.turnOpen = true
                    summary.turnHasTaskStarted = false
                } else if let timestamp, let start = summary.turnStartedAt, timestamp < start {
                    summary.turnStartedAt = timestamp
                }
                if eventType == "task_started" { summary.turnHasTaskStarted = true }
            } else if eventType == "task_complete" || eventType == "turn_aborted" {
                summary.turnOpen = false
                summary.turnHasTaskStarted = false
            }
            if lifecycleTypes.contains(eventType) {
                summary.lastLifecycle = eventType
                summary.lastLifecycleAt = timestamp
                summary.waitingOpen = false
            } else if waitingEventTypes.contains(eventType) || eventType.hasSuffix("_approval_request") {
                summary.lastLifecycle = eventType
                summary.lastLifecycleAt = timestamp
                summary.waitingOpen = true
            } else if eventType == "user_message" {
                summary.lastUserInputAt = timestamp
                summary.waitingOpen = false
            } else if summary.waitingOpen, eventType != "token_count" {
                summary.waitingOpen = false
            }
        case "response_item":
            if summary.waitingOpen { summary.waitingOpen = false }
        default:
            break
        }
    }

    static func parseTimestamp(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }
}
