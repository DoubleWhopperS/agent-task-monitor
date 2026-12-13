import Foundation
import MonitorCore
import Observation

/// What the panel and the menu bar show. Lives on the main actor; the engine runs on its own queue.
@MainActor @Observable
final class AppModel {
    enum Page { case tasks, status }

    private(set) var snapshot: MonitorSnapshot
    /// The time durations are measured against (fixed in demo mode).
    private(set) var now: Date
    var filter = RuntimeFilter.all
    var page = Page.tasks
    var handledExpanded = !PanelModel.handledCollapsedByDefault

    @ObservationIgnored private let runner: EngineRunner?
    @ObservationIgnored var onSnapshot: ((MonitorSnapshot) -> Void)?

    /// Live model fed by `runner`.
    init(runner: EngineRunner) {
        self.runner = runner
        self.snapshot = .empty
        self.now = Date()
    }

    /// Demo model with synthetic data; marking an entry handled only changes this copy.
    init(demo snapshot: MonitorSnapshot, now: Date) {
        self.runner = nil
        self.snapshot = snapshot
        self.now = now
    }

    var panel: PanelModel { PanelModel(snapshot: snapshot, filter: filter, now: now) }
    var menuBar: MenuBarState { MenuBarState(snapshot: snapshot) }

    func show(_ snapshot: MonitorSnapshot) {
        self.snapshot = snapshot
        now = runner == nil ? now : Date()
        onSnapshot?(snapshot)
    }

    /// 「标记已处理」 (`.markedHandled`) or a click on the card (`.openedCard`).
    func markHandled(_ id: String, by reason: HandledReason) {
        if let runner {
            runner.markHandled(id: id, by: reason)
            return
        }
        guard let index = snapshot.attention.firstIndex(where: { $0.id == id }) else { return }
        var next = snapshot
        var entry = next.attention.remove(at: index)
        entry.handledAt = now
        entry.handledBy = reason
        next.handled.insert(entry, at: 0)
        show(next)
    }
}
