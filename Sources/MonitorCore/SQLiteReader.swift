import Foundation
import SQLite3

/// Minimal read-only SQLite access. Never writes to the database directory: no file is created,
/// changed or removed next to the database.
///
/// A plain `mode=ro` connection still creates or rewrites the `-shm` file of a WAL database, so
/// databases are opened with `mode=ro&readonly_shm=1`, which maps an existing `-shm` read-only and
/// never creates one. That open fails when `-shm` does not exist:
/// - `-wal` absent or empty: every committed page is in the main file (the last writer exited and
///   checkpointed), so the file is reopened with `immutable=1`, which reads only the main file.
/// - `-wal` not empty: committed data lives in the `-wal`, and reading it would need a `-shm`.
///   The database is not opened and the caller reports a limited read.
public final class SQLiteReader {
    public enum ReadError: Error, CustomStringConvertible {
        case open(String)
        case prepare(String)
        case walWithoutSharedMemory

        public var description: String {
            switch self {
            case .open(let m): return "open failed: \(m)"
            case .prepare(let m): return "query failed: \(m)"
            case .walWithoutSharedMemory:
                return "write-ahead log without its -shm file; not opened, because reading it would create one"
            }
        }
    }

    private var db: OpaquePointer?

    public init(path: String) throws {
        db = try Self.open(path: path, immutable: false)
        // The first statement is where a read-only WAL connection fails without -shm.
        var probe: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master LIMIT 1", -1, &probe, nil)
        sqlite3_finalize(probe)
        if rc == SQLITE_CANTOPEN {
            sqlite3_close(db)
            db = nil
            guard Self.walIsEmptyOrAbsent(path) else { throw ReadError.walWithoutSharedMemory }
            db = try Self.open(path: path, immutable: true)
        }
        sqlite3_busy_timeout(db, 200)
    }

    private static func open(path: String, immutable: Bool) throws -> OpaquePointer? {
        var url = URLComponents()
        url.scheme = "file"
        url.path = path
        url.queryItems = [URLQueryItem(name: "mode", value: "ro")]
            + [immutable ? URLQueryItem(name: "immutable", value: "1") : URLQueryItem(name: "readonly_shm", value: "1")]
        guard let uri = url.string else { throw ReadError.open("invalid path") }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        if sqlite3_open_v2(uri, &handle, flags, nil) != SQLITE_OK {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(handle)
            throw ReadError.open(message)
        }
        return handle
    }

    private static func walIsEmptyOrAbsent(_ path: String) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: path + "-wal"))?[.size] as? NSNumber
        return (size?.intValue ?? 0) == 0
    }

    deinit {
        sqlite3_close(db)
    }

    /// Column names of a table (empty if the table does not exist).
    public func columns(of table: String) throws -> [String] {
        try rows("PRAGMA table_info(\"\(table)\")").compactMap { $0["name"] ?? nil }
    }

    /// Runs a query and returns every row as column → text value (NULL → nil).
    public func rows(_ sql: String) throws -> [[String: String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ReadError.prepare(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        var result: [[String: String?]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw ReadError.prepare(String(cString: sqlite3_errmsg(db))) }
            var row: [String: String?] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                if sqlite3_column_type(statement, index) == SQLITE_NULL {
                    row[name] = .some(nil)
                } else if let text = sqlite3_column_text(statement, index) {
                    row[name] = String(cString: text)
                } else {
                    row[name] = .some(nil)
                }
            }
            result.append(row)
        }
        return result
    }
}
