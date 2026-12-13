import Foundation

/// The app's own files (the only place the monitor writes):
/// - `ledger.json`: the 「等你处理」 ledger
/// - `notifications.jsonl`: one line per notification request (no project names)
/// - `state.json`: the latest snapshot, read by `atm-probe dump-state`
public final class StateStore: @unchecked Sendable {
    public let directory: URL

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentTaskMonitor", isDirectory: true)
    }

    public init(directory: URL = StateStore.defaultDirectory) {
        self.directory = directory
    }

    public var ledgerURL: URL { directory.appendingPathComponent("ledger.json") }
    public var notificationsURL: URL { directory.appendingPathComponent("notifications.jsonl") }
    public var stateURL: URL { directory.appendingPathComponent("state.json") }

    struct LedgerFile: Codable {
        var version = 1
        var entries: [AttentionEntry]
    }

    public static func encoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: - Ledger

    public func loadLedger() -> [AttentionEntry] {
        guard let data = try? Data(contentsOf: ledgerURL),
              let file = try? Self.decoder.decode(LedgerFile.self, from: data) else { return [] }
        return file.entries
    }

    public func saveLedger(_ entries: [AttentionEntry]) {
        write(LedgerFile(entries: entries), to: ledgerURL)
    }

    // MARK: - Notification requests

    public struct NotificationRecord: Codable, Equatable, Sendable {
        public var at: Date
        public var kind: NotificationRequest.Kind
        public var reminder: Int
        public var entryID: String
        public var runtime: Runtime
        public var reason: AttentionReason
    }

    public func appendNotification(_ request: NotificationRequest) {
        let record = NotificationRecord(at: request.at, kind: request.kind, reminder: request.reminder,
                                        entryID: request.entryID, runtime: request.runtime, reason: request.reason)
        guard var line = try? Self.encoder().encode(record) else { return }
        line.append(0x0A)
        guard ensureDirectory() else { return }
        if let handle = try? FileHandle(forWritingTo: notificationsURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: notificationsURL, options: .atomic)
        }
    }

    public func loadNotifications() -> [NotificationRecord] {
        guard let data = try? Data(contentsOf: notificationsURL) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(NotificationRecord.self, from: Data($0)) }
    }

    // MARK: - Snapshot

    public func saveSnapshot(_ snapshot: MonitorSnapshot) {
        write(snapshot, to: stateURL)
    }

    public func loadSnapshot() -> MonitorSnapshot? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? Self.decoder.decode(MonitorSnapshot.self, from: data)
    }

    // MARK: - Helpers

    private func ensureDirectory() -> Bool {
        (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        guard ensureDirectory(), let data = try? Self.encoder(pretty: true).encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
