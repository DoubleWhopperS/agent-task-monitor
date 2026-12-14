import Foundation
@testable import MonitorCore

/// A clock shared by a probe and the engine, moved by hand.
final class SharedClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// A process table whose processes can come and go between polls.
final class SwitchableProcesses: ProcessInspecting, @unchecked Sendable {
    var records: [ProcessRecord]
    init(_ records: [ProcessRecord]) { self.records = records }
    func isAlive(pid: Int32) -> Bool { records.contains { $0.pid == pid } }
    func startTime(pid: Int32) -> Date? { records.first { $0.pid == pid }?.startedAt }
    func processes(matching: @Sendable (String) -> Bool) -> [ProcessRecord] { records.filter { matching($0.name) } }
    func openFiles(under directory: String, byProcessesMatching: @Sendable (String) -> Bool) -> Set<String> { [] }
}

/// 2026-01-15T10:00:00Z, the day of the synthetic data.
let syntheticBase = Date(timeIntervalSince1970: 1_768_471_200)

/// A synthetic Codex home (`sessions/` and `session_index.jsonl`) with one rollout, written event by event.
/// A CLI session has a live `codex` process in its folder; a desktop session (`desktop: true`, as the Codex
/// app records it) has the desktop app running. Only type names and timestamps, as the probe reads them.
struct SyntheticCodex {
    static let cwd = "/work/synthetic-codex"
    let root: URL
    let file: URL
    let processes: SwitchableProcesses
    /// `session_index.jsonl` next to `root`.
    var index: URL { root.deletingLastPathComponent().appendingPathComponent("session_index.jsonl") }

    /// `cwd`: the session's working directory (default `SyntheticCodex.cwd`), also its CLI process's.
    init(id: Int = 901, cwd: String = SyntheticCodex.cwd, desktop: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("atm-codex-\(UUID().uuidString)/sessions")
        let day = root.appendingPathComponent("2026/01/15")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        file = day.appendingPathComponent("rollout-2026-01-15T10-00-00-\(uuid(id)).jsonl")
        try Data().write(to: file)
        processes = SwitchableProcesses([desktop
            ? ProcessRecord(pid: 4343, name: "ChatGPT", cwd: "/", startedAt: syntheticBase.addingTimeInterval(-600),
                            bundleID: HostLocator.codexDesktopBundleID)
            : ProcessRecord(pid: 4242, name: "codex", cwd: cwd, startedAt: syntheticBase.addingTimeInterval(-60))])
        let origin = desktop ? "\"originator\":\"Codex Desktop\",\"source\":\"vscode\"" : "\"originator\":\"codex_cli_rs\",\"source\":\"cli\""
        try write("session_meta", at: 0,
                  payload: "{\"id\":\"\(uuid(id))\",\"timestamp\":\"\(Self.stamp(0))\",\"cwd\":\"\(cwd)\",\(origin)}")
    }

    /// Appends a line to `session_index.jsonl`, as Codex does when it names or renames a thread.
    func name(_ id: Int, _ name: String) throws {
        if !FileManager.default.fileExists(atPath: index.path) { try Data().write(to: index) }
        let handle = try FileHandle(forWritingTo: index)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"id\":\"\(uuid(id))\",\"thread_name\":\"\(name)\",\"updated_at\":\"\(Self.stamp(1))\"}\n".utf8))
    }

    /// Appends an `event_msg` of `type` at `seconds` after `syntheticBase`.
    func event(_ type: String, at seconds: TimeInterval) throws {
        try write("event_msg", at: seconds, payload: "{\"type\":\"\(type)\"}")
    }

    func setModified(_ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    func probe(_ clock: SharedClock) -> CodexRolloutProbe {
        CodexRolloutProbe(root: root, processes: processes, now: { clock.now })
    }

    private func write(_ type: String, at seconds: TimeInterval, payload: String) throws {
        let line = "{\"timestamp\":\"\(Self.stamp(seconds))\",\"type\":\"\(type)\",\"payload\":\(payload)}\n"
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
    }

    static func stamp(_ seconds: TimeInterval) -> String { isoString(syntheticBase.addingTimeInterval(seconds)) }
}

/// A synthetic Claude Code session registry: one `<pid>.json` per session (CLI unless `entrypoint` says otherwise).
struct SyntheticClaude {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("atm-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// `cwd` defaults to a folder of its own per pid; `name`, `nameSource` and `hostSessionId` are written only when
    /// given. `raw` is appended to the object as it is (e.g. `,"name":42`).
    func write(pid: Int32, status: String, at seconds: TimeInterval, entrypoint: String = "cli", cwd: String? = nil,
               name: String? = nil, nameSource: String? = nil, hostSessionId: String? = nil, raw: String = "") throws {
        let started = Int(syntheticBase.timeIntervalSince1970 * 1000)
        let changed = Int(syntheticBase.addingTimeInterval(seconds).timeIntervalSince1970 * 1000)
        var extra = ""
        if let name { extra += ",\"name\":\"\(name)\"" }
        if let nameSource { extra += ",\"nameSource\":\"\(nameSource)\"" }
        if let hostSessionId { extra += ",\"hostSessionId\":\"\(hostSessionId)\"" }
        extra += raw
        let json = "{\"pid\":\(pid),\"sessionId\":\"\(uuid(Int(pid)))\",\"cwd\":\"\(cwd ?? "/work/synthetic-claude-\(pid)")\",\"startedAt\":\(started),"
            + "\"kind\":\"interactive\",\"entrypoint\":\"\(entrypoint)\",\"status\":\"\(status)\",\"statusUpdatedAt\":\(changed),\"updatedAt\":\(changed)\(extra)}"
        try Data(json.utf8).write(to: file(pid))
    }

    func corrupt(pid: Int32) throws { try Data("{\"pid\":".utf8).write(to: file(pid)) }
    func remove(pid: Int32) throws { try FileManager.default.removeItem(at: file(pid)) }
    func file(_ pid: Int32) -> URL { root.appendingPathComponent("\(pid).json") }

    func probe(alive: Set<Int32>) -> ClaudeRegistryProbe {
        ClaudeRegistryProbe(root: root, processes: StubProcesses(alive: alive))
    }
}

/// An engine reading `probes`, recording its notification requests.
func makeEngine(_ probes: [SessionProbe]) -> (MonitorEngine, NotificationRecorder) {
    let recorder = NotificationRecorder()
    let engine = MonitorEngine(probes: ProbeSet(probes: probes), store: nil, notify: { recorder.record($0) })
    return (engine, recorder)
}
