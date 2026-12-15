import AppKit
import MonitorCore
import Observation

/// What the panel and the menu bar show. Lives on the main actor; the engine runs on its own queue.
@MainActor @Observable
final class AppModel {
    enum Page { case tasks, status, settings }

    private(set) var snapshot: MonitorSnapshot
    /// The time durations are measured against (fixed in demo mode).
    private(set) var now: Date
    var filter = RuntimeFilter.all
    var page = Page.tasks
    var handledExpanded = !PanelModel.handledCollapsedByDefault
    private(set) var preferences: Preferences
    private(set) var loginItem: LoginItemStatus
    private(set) var loginItemError: String?
    /// One line about the last card click, shown at the bottom of the panel.
    private(set) var notice: String?
    /// The tallest the panel may be: the room below the menu bar on the panel's screen, set when it opens.
    var panelMaxHeight: Double = 800
    /// The height while the panel's bottom edge is being dragged.
    private var panelDragHeight: Double?
    /// Where a drag started: the panel's height and the pointer's height on the screen.
    @ObservationIgnored private var panelDragStart: (height: Double, pointerY: Double)?
    /// Whether the resize cursor is on the cursor stack, so that it is pushed and popped once.
    @ObservationIgnored private var resizeCursorShown = false

    @ObservationIgnored private let runner: EngineRunner?
    @ObservationIgnored private let loginItems: LoginItemControlling
    @ObservationIgnored var onSnapshot: ((MonitorSnapshot) -> Void)?
    /// Called right before a card click brings the session's app forward, so the panel stays open.
    @ObservationIgnored var onHandOff: (() -> Void)?
    /// Called when a drag on the panel's bottom edge starts (true) and ends (false).
    @ObservationIgnored var onPanelResizing: ((Bool) -> Void)?

    /// Live model fed by `runner`.
    init(runner: EngineRunner, loginItems: LoginItemControlling) {
        self.runner = runner
        self.loginItems = loginItems
        self.snapshot = .empty
        self.now = Date()
        self.preferences = runner.initialPreferences
        self.loginItem = loginItems.status
    }

    /// Demo model with synthetic data; every change only affects this copy, and nothing is registered.
    init(demo snapshot: MonitorSnapshot, now: Date, preferences: Preferences = .default) {
        let items = DemoLoginItem()
        self.runner = nil
        self.loginItems = items
        self.snapshot = snapshot
        self.now = now
        self.preferences = preferences
        self.loginItem = items.status
    }

    var isDemo: Bool { runner == nil }
    var panel: PanelModel { PanelModel(snapshot: snapshot, filter: filter, now: now, privacy: preferences.privacyMode) }
    var menuBar: MenuBarState { MenuBarState(snapshot: snapshot) }

    func show(_ snapshot: MonitorSnapshot) {
        self.snapshot = snapshot
        now = runner == nil ? now : Date()
        onSnapshot?(snapshot)
    }

    /// 「标记已处理」.
    func markHandled(_ id: String) {
        if let runner {
            runner.markHandled(id: id, by: .markedHandled)
        } else {
            handleLocally(id, by: .markedHandled)
        }
    }

    /// A click on a card: back to the session (or its place copied). A 「等你处理」 entry is handled; a
    /// 「正在运行」 card stays.
    func openCard(_ id: String) {
        guard let runner else {
            handleLocally(id, by: .openedCard)
            notice = "演示数据没有可以回到的会话"
            return
        }
        runner.openCard(id: id) { target in
            Task { @MainActor in
                let links = self.preferences.experimentalSessionLinks
                if target != nil { self.onHandOff?() }
                self.notice = target.map { HostApps.jumpBack(to: $0, openSessionLinks: links).notice } ?? "这个任务已不在列表里"
            }
        }
    }

    /// The panel opens: forget the last notice and read the login item again (it may have been approved in
    /// System Settings meanwhile).
    func panelOpened() {
        notice = nil
        loginItem = loginItems.status
    }

    /// The panel closed. A drag or a hover it interrupted may never report its end, so both end here.
    func panelClosed() {
        endPanelDrag()
        showResizeCursor(false)
    }

    // MARK: - Panel height

    /// The height being dragged, else the one the user set last (kept on the screen); nil: the default range.
    var panelHeight: Double? {
        panelDragHeight ?? preferences.panelHeight.map { Preferences.clampedPanelHeight($0, maxHeight: panelMaxHeight) }
    }

    /// The panel's bottom edge is dragged to `pointerY` (screen coordinates). `shownHeight`: the panel's laid-out
    /// height, the starting point when the user has not set one.
    func dragPanel(shownHeight: Double, pointerY: Double) {
        let start = panelDragStart ?? (panelHeight ?? shownHeight, pointerY)
        if panelDragStart == nil {
            panelDragStart = start
            onPanelResizing?(true)
        }
        panelDragHeight = Preferences.clampedPanelHeight(start.height + start.pointerY - pointerY, maxHeight: panelMaxHeight)
    }

    /// Saves the dragged height. Does nothing when no drag is under way.
    func endPanelDrag() {
        guard panelDragStart != nil else { return }
        if let height = panelDragHeight { update { $0.panelHeight = height } }
        panelDragHeight = nil
        panelDragStart = nil
        onPanelResizing?(false)
    }

    func showResizeCursor(_ shown: Bool) {
        guard shown != resizeCursorShown else { return }
        resizeCursorShown = shown
        if shown { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
    }

    // MARK: - Settings

    func update(_ change: (inout Preferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        runner?.setPreferences(next)
    }

    func mute(for seconds: TimeInterval) {
        let until = (runner == nil ? now : Date()).addingTimeInterval(seconds)
        update { $0.mutedUntil = until }
    }

    /// Measured against `now`, which every snapshot moves on (every 2 s): the page redraws when the mute ends.

    func unmute() {
        update { $0.mutedUntil = nil }
    }

    var isMuted: Bool { preferences.isMuted(at: now) }

    func setLaunchAtLogin(_ enabled: Bool) {
        let result = LaunchAtLogin.set(enabled, using: loginItems)
        loginItem = result.status
        loginItemError = result.error
    }

    func clearHandled() {
        if let runner {
            runner.clearHandled()
            return
        }
        var next = snapshot
        next.handled = []
        show(next)
    }

    private func handleLocally(_ id: String, by reason: HandledReason) {
        guard let index = snapshot.attention.firstIndex(where: { $0.id == id }) else { return }
        var next = snapshot
        var entry = next.attention.remove(at: index)
        entry.handledAt = now
        entry.handledBy = reason
        next.handled.insert(entry, at: 0)
        show(next)
    }
}
