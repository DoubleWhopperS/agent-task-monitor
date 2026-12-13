import Foundation
@testable import MonitorCore

/// A clock the tests move by hand.
struct TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    mutating func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// One synthetic session as a probe would report it.
func session(_ id: String, _ state: SessionState, runtime: Runtime = .claudeCode, entry: Entry = .cli,
             turnStart: Date? = nil, status: Date? = nil, cwd: String? = "/work/demo-project",
             subagent: Bool = false, parent: String? = nil) -> SessionObservation {
    SessionObservation(runtime: runtime, entry: entry, entryRaw: entry.rawValue, sessionID: id, cwd: cwd, state: state,
                       rawStatus: state.rawValue, processAlive: true, startedAt: nil, statusUpdatedAt: status,
                       lastUserInputAt: nil, parentSessionID: parent, isSubagent: subagent, turnStartedAt: turnStart)
}

/// Probe results with every runtime read normally; `sessions` go to their runtime's source.
func results(_ sessions: [SessionObservation], status: [Runtime: SourceStatus] = [:]) -> [ProbeResult] {
    Runtime.allCases.map { runtime in
        ProbeResult(runtime: runtime, source: runtime.rawValue, status: status[runtime] ?? .ok,
                    sessions: sessions.filter { $0.runtime == runtime })
    }
}

/// Collects the engine's notification requests.
final class NotificationRecorder {
    var requests: [NotificationRequest] = []
    func record(_ request: NotificationRequest) { requests.append(request) }
    var firsts: Int { requests.filter { $0.kind == .first }.count }
    var reminders: Int { requests.filter { $0.kind == .reminder }.count }
}

/// An engine fed by hand, with a recorder and optionally a state directory.
func makeEngine(store: StateStore? = nil) -> (MonitorEngine, NotificationRecorder) {
    let recorder = NotificationRecorder()
    let engine = MonitorEngine(probes: nil, store: store, notify: { recorder.record($0) })
    return (engine, recorder)
}

func temporaryStore() -> StateStore {
    StateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("atm-state-\(UUID().uuidString)"))
}

extension MonitorEngine {
    /// Runs one poll with these sessions at `clock.now`.
    func feed(_ sessions: [SessionObservation], at clock: TestClock) {
        update(results: results(sessions), now: clock.now)
    }
}
