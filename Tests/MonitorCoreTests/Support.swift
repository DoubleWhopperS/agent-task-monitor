import Foundation
import SQLite3
@testable import MonitorCore

/// Process table stub: nothing here depends on the processes of the machine running the tests.
struct StubProcesses: ProcessInspecting {
    var alive: Set<Int32> = []
    var startTimes: [Int32: Date] = [:]
    var records: [ProcessRecord] = []
    var openFiles: Set<String> = []

    func isAlive(pid: Int32) -> Bool { alive.contains(pid) }
    func startTime(pid: Int32) -> Date? { startTimes[pid] }
    func processes(matching: @Sendable (String) -> Bool) -> [ProcessRecord] { records.filter { matching($0.name) } }
    func openFiles(under directory: String, byProcessesMatching: @Sendable (String) -> Bool) -> Set<String> {
        openFiles.filter { $0.hasPrefix(directory) }
    }
}

enum Fixtures {
    static var root: URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    }

    /// A private copy of a fixture directory, so tests can append to or modify files.
    static func copy(_ relative: String) throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("atm-tests-\(UUID().uuidString)")
            .appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent(relative), to: destination)
        return destination
    }

    /// Builds `<dir>/conversation_summaries.db` from a fixture SQL file and returns `<dir>`.
    static func antigravityRoot(_ name: String, wal: Bool = false) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atm-tests-\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("presence"), withIntermediateDirectories: true)
        let sql = try String(contentsOf: root.appendingPathComponent("antigravity/\(name)/conversation_summaries.sql"), encoding: .utf8)
        var db: OpaquePointer?
        guard sqlite3_open(dir.appendingPathComponent("conversation_summaries.db").path, &db) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { sqlite3_close(db) }
        let prefix = wal ? "PRAGMA journal_mode=WAL;\n" : ""
        guard sqlite3_exec(db, prefix + sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        return dir
    }

    /// Writes a fixture into a WAL database without checkpointing and, while the writer is still open,
    /// copies the database and its non-empty `-wal` (and `-shm` if asked) to `destination`, as a writer
    /// that was killed would leave them. The rows exist only in the `-wal` copy.
    static func antigravityWALCopy(_ name: String, to destination: URL, keepSharedMemory: Bool) throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("atm-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("presence"), withIntermediateDirectories: true)
        let sql = try String(contentsOf: root.appendingPathComponent("antigravity/\(name)/conversation_summaries.sql"), encoding: .utf8)
        let file = "conversation_summaries.db"
        var db: OpaquePointer?
        guard sqlite3_open(source.appendingPathComponent(file).path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;\n" + sql, nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        for suffix in ["", "-wal"] + (keepSharedMemory ? ["-shm"] : []) {
            try FileManager.default.copyItem(at: source.appendingPathComponent(file + suffix), to: destination.appendingPathComponent(file + suffix))
        }
    }
}

extension Array where Element == SessionObservation {
    func session(_ id: String) -> SessionObservation? { first { $0.sessionID == id } }
}

/// Builds a fixture UUID: `uuid(101)` → `00000000-0000-4000-8000-000000000101`.
func uuid(_ suffix: Int) -> String {
    String(format: "00000000-0000-4000-8000-%012d", suffix)
}
