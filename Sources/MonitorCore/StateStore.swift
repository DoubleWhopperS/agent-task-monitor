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

    /// Dates are kept as ISO 8601 UTC with milliseconds, the precision of the data sources' own times, so a
    /// time read back after a restart still matches the source (`MonitorEngine.isLater` allows for the rounding).
    public static func encoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(millisecondString(date))
        }
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Reads dates with or without fractional seconds (files written before milliseconds were kept).
    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an ISO 8601 date")
        }
        return decoder
    }

    /// `2026-01-15T10:00:20.900Z`: rounded to the nearest millisecond, written digit by digit so that
    /// formatting cannot cut a millisecond off.
    static func millisecondString(_ date: Date) -> String {
        let (seconds, milliseconds) = unixMilliseconds(date).quotientAndRemainder(dividingBy: 1000)
        let whole = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        return whole.dropLast() + String(format: ".%03dZ", Int(milliseconds))
    }

    /// Milliseconds since 1970, rounded: the unit times are stored and compared in.
    static func unixMilliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    // MARK: - Ledger

    /// The times of each entry as written, to find whole-second ones.
    private struct WrittenTimes: Decodable {
        struct Entry: Decodable {
            var statusAt: String?
            var eventAt: String?
            var enteredAt: String
        }
        var entries: [Entry]
    }

    public func loadLedger() -> [AttentionEntry] {
        guard let data = try? Data(contentsOf: ledgerURL),
              let file = try? Self.decoder.decode(LedgerFile.self, from: data) else { return [] }
        guard let written = try? JSONDecoder().decode(WrittenTimes.self, from: data), written.entries.count == file.entries.count else {
            return file.entries
        }
        return zip(file.entries, written.entries).map(Self.widenWholeSeconds)
    }

    /// Builds before milliseconds were kept wrote times cut down to the whole second, so such a time stands
    /// for any moment of its second. The times the engine compares with the data source are read as the last
    /// millisecond of their second: the source's own record of that second, or an input earlier in it, is
    /// then not taken for later activity, and anything from the next second on still is.
    private static func widenWholeSeconds(_ entry: AttentionEntry, _ written: WrittenTimes.Entry) -> AttentionEntry {
        let lastMillisecond: TimeInterval = 0.999
        let isWholeSecond = { (text: String) in !text.contains(".") }
        var entry = entry
        if let text = written.statusAt, isWholeSecond(text) {
            entry.statusAt = entry.statusAt?.addingTimeInterval(lastMillisecond)
        }
        if let text = written.eventAt {
            if isWholeSecond(text) { entry.eventAt = entry.eventAt?.addingTimeInterval(lastMillisecond) }
        } else if isWholeSecond(written.enteredAt) {
            entry.eventAt = entry.enteredAt.addingTimeInterval(lastMillisecond) // no event time: the poll that saw it
        }
        return entry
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
