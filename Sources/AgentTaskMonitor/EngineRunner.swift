import Foundation
import MonitorCore

/// Runs `MonitorEngine` on one serial queue: a poll every `interval` seconds, plus user actions.
/// Every access to the engine goes through `queue`.
final class EngineRunner: @unchecked Sendable {
    static let interval: TimeInterval = 2

    private let queue = DispatchQueue(label: "AgentTaskMonitor.engine", qos: .utility)
    private let engine: MonitorEngine
    private var timer: DispatchSourceTimer?
    private var publish: (@Sendable (MonitorSnapshot) -> Void)?
    /// The saved settings, read when the engine was made.
    let initialPreferences: Preferences

    init(probes: ProbeSet, store: StateStore, notify: @escaping @Sendable (NotificationRequest) -> Void) {
        engine = MonitorEngine(probes: probes, store: store, notify: notify)
        initialPreferences = engine.preferences
    }

    /// Starts polling; `publish` receives every snapshot on the engine queue.
    func start(publish: @escaping @Sendable (MonitorSnapshot) -> Void) {
        queue.async { [self] in
            self.publish = publish
            publish(engine.snapshot)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                engine.poll()
                self.publish?(engine.snapshot)
            }
            timer.resume()
            self.timer = timer
        }
    }

    func markHandled(id: String, by reason: HandledReason) {
        queue.async { [self] in
            engine.markHandled(id: id, by: reason)
            publish?(engine.snapshot)
        }
    }

    func setPreferences(_ preferences: Preferences) {
        queue.async { [self] in
            engine.setPreferences(preferences)
            publish?(engine.snapshot)
        }
    }

    func clearHandled() {
        queue.async { [self] in
            engine.clearHandled()
            publish?(engine.snapshot)
        }
    }

    /// A clicked card: handles its entry (a 「等你处理」 card) and looks for the app hosting its session (a scan
    /// of the process table, and of rollouts when the place is not in memory, kept off the main thread).
    /// `completion` gets nil when the card no longer exists.
    func openCard(id: String, completion: @escaping @Sendable (JumpTarget?) -> Void) {
        queue.async { [self] in
            guard let target = engine.openCard(id: id) else {
                completion(nil)
                return
            }
            publish?(engine.snapshot)
            completion(JumpTarget(location: target.location, project: target.project,
                                  host: target.location.flatMap(HostApps.locator.locate)))
        }
    }

    /// Asks the engine what a notification click or dismissal does; `completion` gets whether to open the panel.
    func respond(to response: NotificationResponse, entryID: String, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            completion(engine.respond(to: response, entryID: entryID))
        }
    }
}
