import Foundation

/// Reads Antigravity's `conversation_summaries.db` (IDE and CLI keep one each) plus `presence/*.lock`.
///
/// Only status, timestamps, ids, workspace URIs, parent links and the conversation title are selected.
/// Previews and summaries are never queried. The title stays in memory (see `SessionObservation.title`).
public final class AntigravityProbe: SessionProbe {
    public struct Root: Sendable {
        public var url: URL
        public var entry: Entry
        public var name: String

        public init(url: URL, entry: Entry, name: String) {
            self.url = url
            self.entry = entry
            self.name = name
        }
    }

    struct Row: Equatable {
        var id: String
        var status: String
        var source: String
        var lastModified: Date?
        var lastUserInput: Date?
        var workspaceURIs: [String]
        var parentID: String?
        var nestingDepth: Int
        var killed: Bool
        var notFullyIdle: Bool
        var stepCount: Int
        var title: String? = nil
    }

    public let roots: [Root]
    private let processes: ProcessInspecting
    private let now: () -> Date
    /// A CLI conversation still marked running, with no process holding its presence lock and no
    /// update for this long, is treated as interrupted. A normal exit releases the lock a few
    /// seconds before the status turns idle, so the grace period avoids false alarms.
    public static let writerGoneGrace: TimeInterval = 10
    /// Last successful read per database, reused while the writer briefly locks the file.
    private var lastGood: [String: (rows: [Row], failures: Int)] = [:]
    static let toleratedFailures = 5

    static let selectedColumns = [
        "conversation_id", "status", "source", "last_modified_time", "last_user_input_time",
        "workspace_uris", "parent_conversation_id", "nesting_depth", "killed", "not_fully_idle", "step_count", "title",
    ]

    public init(
        roots: [Root] = AntigravityProbe.defaultRoots,
        processes: ProcessInspecting = LiveProcessTable(),
        now: @escaping () -> Date = Date.init
    ) {
        self.roots = roots
        self.processes = processes
        self.now = now
    }

    public static var defaultRoots: [Root] {
        [
            Root(url: DefaultRoots.antigravityCLI, entry: .cli, name: "antigravity/cli"),
            Root(url: DefaultRoots.antigravityIDE, entry: .gui, name: "antigravity/ide"),
        ]
    }

    /// The IDE database mirrors CLI conversations (`source = …_CLI`). A conversation present in a CLI root
    /// is reported from there only, because the CLI process is the writer.
    public func observe() -> [ProbeResult] {
        var results = roots.map(observe(root:))
        let cliIDs = Set(zip(roots, results).filter { $0.0.entry == .cli }.flatMap { $0.1.sessions.map(\.sessionID) })
        for index in results.indices where roots[index].entry != .cli {
            results[index].sessions.removeAll { cliIDs.contains($0.sessionID) }
        }
        return results
    }

    private func observe(root: Root) -> ProbeResult {
        let dbPath = root.url.appendingPathComponent("conversation_summaries.db").path
        guard FileManager.default.fileExists(atPath: dbPath) else {
            return ProbeResult(runtime: .antigravity, source: root.name, status: .notInstalled, sessions: [])
        }
        var rows: [Row] = []
        var lastError: Error?
        var servedFromCache = false
        // The writer briefly locks the file while checkpointing; retry before reporting a limited read.
        for delay in [0.0, 0.05, 0.15, 0.3] {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            do {
                rows = try Self.readRows(dbPath: dbPath)
                lastError = nil
                break
            } catch {
                lastError = error
            }
        }
        if let lastError {
            guard var cached = lastGood[dbPath], cached.failures < Self.toleratedFailures else {
                return ProbeResult(runtime: .antigravity, source: root.name, status: .readLimited("\(lastError)"), sessions: [])
            }
            cached.failures += 1
            lastGood[dbPath] = cached
            rows = cached.rows
            servedFromCache = true
        } else {
            lastGood[dbPath] = (rows, 0)
        }
        let presenceDir = canonicalPath(root.url.appendingPathComponent("presence").path)
        let held = processes.openFiles(under: presenceDir, byProcessesMatching: Self.isAntigravityProcess)
        let heldIDs = Set(held.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })
        let sessions = rows.map { row -> SessionObservation in
            let entry: Entry = row.source.hasSuffix("_CLI") ? .cli : root.entry
            return SessionObservation(
                runtime: .antigravity,
                entry: entry,
                entryRaw: row.source.isEmpty ? "<empty>" : row.source,
                sessionID: row.id,
                cwd: row.workspaceURIs.first,
                state: Self.classify(row, writerGone: root.entry == .cli && !heldIDs.contains(row.id), now: now()),
                rawStatus: row.status.isEmpty ? "<empty>" : row.status,
                processAlive: heldIDs.contains(row.id) ? true : nil,
                startedAt: nil,
                statusUpdatedAt: row.lastModified,
                lastUserInputAt: row.lastUserInput,
                parentSessionID: (row.parentID?.isEmpty == false) ? row.parentID : nil,
                isSubagent: row.nestingDepth > 0 || row.parentID?.isEmpty == false,
                title: row.title
            )
        }
        let status: SourceStatus = servedFromCache ? .readLimited("database busy; showing the last successful read") : .ok
        return ProbeResult(runtime: .antigravity, source: root.name, status: status, sessions: sessions)
    }

    static func isAntigravityProcess(_ name: String) -> Bool {
        name.hasPrefix("language_server") || name == "agy" || name.lowercased().contains("antigravity")
    }

    static func readRows(dbPath: String) throws -> [Row] {
        let reader = try SQLiteReader(path: dbPath)
        let available = Set(try reader.columns(of: "conversation_summaries"))
        guard available.contains("conversation_id"), available.contains("status") else {
            throw SQLiteReader.ReadError.prepare("conversation_summaries schema not recognised")
        }
        let columns = selectedColumns.filter(available.contains)
        let sql = "SELECT " + columns.map { "\"\($0)\"" }.joined(separator: ", ") + " FROM conversation_summaries"
        return try reader.rows(sql).compactMap { values in
            func text(_ key: String) -> String? { values[key] ?? nil }
            guard let id = text("conversation_id") else { return nil }
            return Row(
                id: id,
                status: text("status") ?? "",
                source: text("source") ?? "",
                lastModified: text("last_modified_time").flatMap(parseDate),
                lastUserInput: text("last_user_input_time").flatMap(parseDate),
                workspaceURIs: parseWorkspaceURIs(text("workspace_uris")),
                parentID: text("parent_conversation_id"),
                nestingDepth: Int(text("nesting_depth") ?? "") ?? 0,
                killed: (text("killed") ?? "0") != "0",
                notFullyIdle: (text("not_fully_idle") ?? "0") != "0",
                stepCount: Int(text("step_count") ?? "") ?? 0,
                title: text("title").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            )
        }
    }

    /// - Parameter writerGone: the conversation belongs to a CLI root and no process holds its presence lock.
    static func classify(_ row: Row, writerGone: Bool = false, now: Date = Date()) -> SessionState {
        if row.killed { return .aborted }
        let status = row.status.uppercased()
        if status.hasSuffix("_RUNNING") {
            let quietFor = now.timeIntervalSince(row.lastModified ?? .distantPast)
            return (writerGone && quietFor > writerGoneGrace) ? .aborted : .running
        }
        if status.contains("WAIT") || status.contains("USER_INPUT") || status.contains("APPROVAL") { return .waiting }
        if status.hasSuffix("_IDLE") || status.isEmpty {
            if let modified = row.lastModified, let input = row.lastUserInput, modified.timeIntervalSince(input) > 1 {
                return .completed
            }
            return .idle
        }
        if status.contains("ERROR") || status.contains("CANCEL") || status.contains("ABORT") { return .aborted }
        return .unknown
    }

    /// Accepts a JSON array of `file://` URIs or a comma separated list; returns filesystem paths.
    static func parseWorkspaceURIs(_ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        var items: [String] = []
        if let data = value.data(using: .utf8), let array = try? JSONSerialization.jsonObject(with: data) as? [String] {
            items = array
        } else {
            items = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return items.compactMap { item in
            if let url = URL(string: item), url.isFileURL { return url.path }
            return item.hasPrefix("/") ? item : nil
        }
    }

    /// Parses `2026-01-15 10:00:00.123456+08:00` (fraction optional, any length).
    static func parseDate(_ value: String) -> Date? {
        var text = value.trimmingCharacters(in: .whitespaces)
        guard text.count >= 19 else { return nil }
        text = text.replacingOccurrences(of: " ", with: "T", options: [], range: text.range(of: " "))
        var fraction: Double = 0
        if let dot = text.firstIndex(of: ".") {
            var end = text.index(after: dot)
            while end < text.endIndex, text[end].isNumber { end = text.index(after: end) }
            fraction = Double("0" + text[dot..<end]) ?? 0
            text.removeSubrange(dot..<end)
        }
        if !(text.hasSuffix("Z") || text.dropFirst(19).contains("+") || text.dropFirst(19).contains("-")) {
            text += "Z"
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text).map { $0.addingTimeInterval(fraction) }
    }
}
