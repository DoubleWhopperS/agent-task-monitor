import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import MonitorCore

/// AC4c: probing never changes a data directory. Every check compares the full file list and the
/// SHA-256 of every file before and after.
@Suite struct ProbeReadOnlyTests {
    /// Relative path → "dir" or "<sha256>/<size>" for everything under `root`, hidden files included.
    static func manifest(_ root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let base = root.resolvingSymlinksInPath().path
        guard let enumerator = FileManager.default.enumerator(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey]) else {
            throw CocoaError(.fileReadUnknown)
        }
        for case let url as URL in enumerator {
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(base.count))
            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                result[relative] = "dir"
            } else {
                let data = try Data(contentsOf: url)
                result[relative] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "/\(data.count)"
            }
        }
        return result
    }

    /// A copy of every runtime's fixture data in one directory:
    /// - `antigravity/cli`: WAL database whose rows are only in a non-empty `-wal`, and no `-shm`
    ///   (a writer that was killed before checkpointing). Reading it would need a new `-shm`.
    /// - `antigravity/ide`: WAL database with `-wal` and a `-shm` left behind by its writer.
    static func dataTree() throws -> URL {
        let tree = FileManager.default.temporaryDirectory.appendingPathComponent("atm-readonly-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Fixtures.root.appendingPathComponent("claude/sessions"), to: tree.appendingPathComponent("claude-sessions"))
        // Rollouts and the session index (`session_index.jsonl` next to `sessions`), as under ~/.codex.
        try FileManager.default.copyItem(at: Fixtures.root.appendingPathComponent("codex"), to: tree.appendingPathComponent("codex"))
        try Fixtures.antigravityWALCopy("cli", to: tree.appendingPathComponent("antigravity-cli"), keepSharedMemory: false)
        try Fixtures.antigravityWALCopy("ide", to: tree.appendingPathComponent("antigravity-ide"), keepSharedMemory: true)
        try appState(tree.appendingPathComponent("app-state"))
        return tree
    }

    /// An app state directory with one entry waiting, one handled, a running session and notifications,
    /// for sessions in `/work/alpha-project` and `/work/beta-project`.
    static func appState(_ directory: URL) throws {
        var clock = TestClock()
        let (engine, _) = makeEngine(store: StateStore(directory: directory))
        let start = clock.now
        engine.feed([session("a", .running, turnStart: start, status: start, cwd: "/work/alpha-project"),
                     session("b", .running, turnStart: start, status: start, cwd: "/work/beta-project"),
                     session("c", .running, runtime: .codex, cwd: "/work/beta-project")], at: clock)
        clock.advance(30)
        engine.feed([session("a", .completed, turnStart: start, status: clock.now, cwd: "/work/alpha-project"),
                     session("b", .completed, turnStart: start, status: clock.now, cwd: "/work/beta-project"),
                     session("c", .running, runtime: .codex, cwd: "/work/beta-project")], at: clock)
        engine.markHandled(id: try #require(engine.snapshot.attention.first { $0.cwdKey == directoryKey("/work/beta-project") }).id,
                           by: .markedHandled, now: clock.now)
    }

    static func rootOptions(_ tree: URL) -> [String] {
        [
            "--claude-root", tree.appendingPathComponent("claude-sessions").path,
            "--codex-root", tree.appendingPathComponent("codex/sessions").path,
            "--antigravity-cli-root", tree.appendingPathComponent("antigravity-cli").path,
            "--antigravity-ide-root", tree.appendingPathComponent("antigravity-ide").path,
        ]
    }

    /// The `atm-probe` executable in the products directory that contains this test bundle
    /// (`.build/debug/` or `.build/out/Products/Debug/`, depending on the build system).
    static var executable: URL {
        var directory = Bundle.module.bundleURL.deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = directory.appendingPathComponent("atm-probe")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            directory.deleteLastPathComponent()
        }
        return Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("atm-probe")
    }

    static func run(_ arguments: [String]) throws -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    @Test func everySubcommandLeavesTheDataDirectoriesUnchanged() throws {
        #expect(FileManager.default.isExecutableFile(atPath: Self.executable.path), "atm-probe must be built before the tests")
        let tree = try Self.dataTree()
        let walFile = tree.appendingPathComponent("antigravity-cli/conversation_summaries.db-wal").path
        let walSize = try #require(try FileManager.default.attributesOfItem(atPath: walFile)[.size] as? NSNumber)
        #expect(walSize.intValue > 0)
        #expect(!FileManager.default.fileExists(atPath: tree.appendingPathComponent("antigravity-cli/conversation_summaries.db-shm").path))

        let before = try Self.manifest(tree)
        let roots = Self.rootOptions(tree)
        let appState = tree.appendingPathComponent("app-state")
        #expect(before.keys.contains("/app-state/ledger.json"))
        #expect(before.keys.contains("/codex/session_index.jsonl"))
        // monitor keeps its own state outside the tree.
        let monitorState = FileManager.default.temporaryDirectory.appendingPathComponent("atm-monitor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: monitorState) }
        let commands: [[String]] = [
            ["survey"], ["survey", "--json"],
            ["snapshot"], ["snapshot", "--json"], ["snapshot", "--json", "--match-cwd", "/work"],
            ["watch", "--interval", "0.2", "--duration", "1"],
            ["monitor", "--interval", "0.2", "--duration", "1", "--state-dir", monitorState.path],
        ]
        let stateCommands: [[String]] = [
            ["dump-state"], ["dump-state", "--json"], ["dump-state", "--json", "--match-cwd", "/work/alpha-project"],
        ]
        for command in commands + stateCommands {
            let arguments = stateCommands.contains(command) ? command + ["--state-dir", appState.path] : command + roots
            let result = try Self.run(arguments)
            #expect(result.status == 0, "\(command) exited \(result.status)")
            #expect(try Self.manifest(tree) == before, "\(command) changed the data directory")
        }

        let report = try JSONDecoder().decode(SnapshotReport.self, from: Self.run(["snapshot", "--json"] + roots).output)
        let status = Dictionary(uniqueKeysWithValues: report.sources.map { ($0.source, $0.status) })
        #expect(status["antigravity/cli"] == "read-limited")
        #expect(status["antigravity/ide"] == "ok")
        #expect(status["claude-code/registry"] == "read-limited", "the fixture registry has one corrupt file")
        #expect(status["codex/rollouts"] == "ok")
        #expect(report.sessions.contains { $0.source == "antigravity/ide" }, "rows that exist only in the -wal are read through the existing -shm")
        #expect(try Self.manifest(tree) == before)
        #expect(FileManager.default.fileExists(atPath: monitorState.appendingPathComponent("state.json").path), "monitor ran the engine")
    }

    @Test func dumpStateShowsTheLedgerWithoutNamesOrPaths() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atm-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try Self.appState(directory)
        struct Dump: Decodable {
            struct Entry: Decodable { var reason: String; var handledBy: String? }
            var attention: [Entry]
            var handled: [Entry]
            struct Running: Decodable { var state: String }
            var running: [Running]
            var notifications: Int
            var firstNotifications: Int
        }
        let all = try Self.run(["dump-state", "--json", "--state-dir", directory.path])
        #expect(all.status == 0)
        let text = String(decoding: all.output, as: UTF8.self)
        #expect(!text.contains("project") && !text.contains("/work"))
        let dump = try JSONDecoder().decode(Dump.self, from: all.output)
        #expect(dump.attention.map(\.reason) == ["completed"])
        #expect(dump.handled.map(\.handledBy) == ["markedHandled"])
        #expect(dump.running.count == 1)
        #expect(dump.notifications == 2 && dump.firstNotifications == 2)

        let alpha = try JSONDecoder().decode(Dump.self, from: Self.run(["dump-state", "--json", "--state-dir", directory.path,
                                                                          "--match-cwd", "/work/alpha-project"]).output)
        #expect(alpha.attention.count == 1 && alpha.handled.isEmpty && alpha.running.isEmpty && alpha.notifications == 1)
        let beta = try JSONDecoder().decode(Dump.self, from: Self.run(["dump-state", "--json", "--state-dir", directory.path,
                                                                         "--match-cwd", "/work/beta-project"]).output)
        #expect(beta.attention.isEmpty && beta.handled.count == 1 && beta.running.count == 1 && beta.notifications == 1)
    }

    @Test func monitorNeedsItsOwnStateDirectory() throws {
        #expect(try Self.run(["monitor", "--duration", "0"]).status == 2)
    }

    @Test func walWithoutSharedMemoryIsNotOpened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atm-readonly-\(UUID().uuidString)/cli")
        try Fixtures.antigravityWALCopy("cli", to: root, keepSharedMemory: false)
        let before = try Self.manifest(root)
        #expect(throws: SQLiteReader.ReadError.self) {
            _ = try SQLiteReader(path: root.appendingPathComponent("conversation_summaries.db").path)
        }
        let result = AntigravityProbe(roots: [.init(url: root, entry: .cli, name: "antigravity/cli")], processes: StubProcesses()).observe()[0]
        #expect(result.status != .ok)
        #expect(result.sessions.isEmpty)
        #expect(try Self.manifest(root) == before)
    }

    @Test func existingSharedMemoryIsReadWithoutBeingRewritten() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atm-readonly-\(UUID().uuidString)/ide")
        try Fixtures.antigravityWALCopy("ide", to: root, keepSharedMemory: true)
        let before = try Self.manifest(root)
        let result = AntigravityProbe(roots: [.init(url: root, entry: .gui, name: "antigravity/ide")], processes: StubProcesses()).observe()[0]
        #expect(result.status == .ok)
        #expect(!result.sessions.isEmpty)
        #expect(try Self.manifest(root) == before)
    }

    @Test func emptyWALWithoutSharedMemoryReadsTheMainFile() throws {
        let root = try Fixtures.antigravityRoot("cli", wal: true)
        let db = root.appendingPathComponent("conversation_summaries.db").path
        try? FileManager.default.removeItem(atPath: db + "-shm")
        try Data().write(to: URL(fileURLWithPath: db + "-wal"))
        let before = try Self.manifest(root)
        let result = AntigravityProbe(roots: [.init(url: root, entry: .cli, name: "antigravity/cli")], processes: StubProcesses()).observe()[0]
        #expect(result.status == .ok)
        #expect(!result.sessions.isEmpty)
        #expect(try Self.manifest(root) == before)
    }
}

/// AC23 (PLAN v3 C1): the product names none of the files and columns that hold conversation text.
extension ProbeReadOnlyTests {
    @Test func theSourcesNameNoConversationStore() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 10)
        let pattern = try Regex(#"\.claude/projects|claude-code-sessions|raw_summary|step_payload"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(text.firstMatch(of: pattern) == nil, "\(file.lastPathComponent)")
        }
    }
}
