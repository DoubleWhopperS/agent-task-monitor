import AppKit
import MonitorCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private var model: AppModel?
    private var status: StatusItemController?
    private let notifier = Notifier()
    private var runner: EngineRunner?
    /// Keeps App Nap from stretching the 2 s poll while the app has no visible window.
    private var activity: NSObjectProtocol?

    init(options: LaunchOptions) {
        self.options = options
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model: AppModel
        switch options.mode {
        case .demo, .render, .renderIcon:
            var preferences = Preferences.default
            preferences.privacyMode = options.privacy
            model = AppModel(demo: DemoData.snapshot(), now: DemoData.now, preferences: preferences)
        case .live:
            let notifier = notifier
            let runner = EngineRunner(probes: options.probes, store: StateStore(directory: options.stateDir ?? StateStore.defaultDirectory),
                                      notify: { notifier.post($0) })
            self.runner = runner
            model = AppModel(runner: runner, loginItems: SystemLoginItem())
        }
        self.model = model
        let status = StatusItemController(model: model)
        self.status = status
        model.onSnapshot = { [weak status] snapshot in status?.update(MenuBarState(snapshot: snapshot)) }
        status.update(model.menuBar)

        if let runner {
            notifier.onResponse = { response, entryID in
                runner.respond(to: response, entryID: entryID) { openPanel in
                    guard openPanel else { return }
                    Task { @MainActor in status.open() }
                }
            }
            notifier.activate()
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Polling agent session status")
            runner.start { snapshot in
                Task { @MainActor in model.show(snapshot) }
            }
        }
    }
}

/// The menu bar item and its popover panel.
///
/// The panel closes on a click anywhere outside it (other apps' windows, the desktop, other menu bar items),
/// on Escape and when the app stops being active, except when a card click handed the focus to the session's
/// app; `PanelDismissalController` decides. `NSApp.activate()` only asks the system to activate the app
/// (macOS 14), so a transient popover could miss clicks in other apps: clicks are watched with event monitors
/// instead, mouse-down only, which needs no Accessibility or Input Monitoring access.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: AppModel
    private var dismissal: PanelDismissalController?
    /// Event monitors and the resign-active observer, while the panel is shown.
    private var monitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    /// Room kept between the panel and the screen's visible area: the popover arrow and a gap at the bottom.
    private static let panelScreenMargin: Double = 40

    init(model: AppModel) {
        self.model = model
        super.init()
        popover.behavior = .applicationDefined
        popover.delegate = self
        let host = NSHostingController(rootView: PanelView(model: model))
        host.sizingOptions = .preferredContentSize // the popover follows the panel's height as it is dragged
        popover.contentViewController = host
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        dismissal = PanelDismissalController(
            isShown: { [weak self] in self?.popover.isShown ?? false },
            panelFrame: { [weak self] in self?.popover.contentViewController?.view.window?.frame },
            statusItemFrame: { [weak self] in self?.item.button?.window?.frame },
            perform: { [weak self] action in
                switch action {
                case .open: self?.open()
                case .close: self?.popover.performClose(nil)
                case .none: break
                }
            })
        model.onHandOff = { [weak self] in self?.dismissal?.handingOff() }
        // No resize animation while the bottom edge is dragged, so the edge stays under the pointer.
        model.onPanelResizing = { [weak self] resizing in self?.popover.animates = !resizing }
    }

    func update(_ state: MenuBarState) {
        guard let button = item.button else { return }
        button.image = MenuBarIcon.image(for: state)
        button.title = state.title.isEmpty ? "" : " " + state.title
        button.setAccessibilityLabel(state.accessibilityLabel)
    }

    func open() {
        guard let button = item.button, !popover.isShown else { return }
        if let visible = (button.window?.screen ?? NSScreen.main)?.visibleFrame {
            model.panelMaxHeight = visible.height - Self.panelScreenMargin
        }
        model.panelOpened()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        watch()
        NSApp.activate()
    }

    @objc private func toggle() {
        dismissal?.statusItemPressed()
    }

    /// Mouse-down in other apps (global) and in this one (local), Escape, and the app resigning active. Each
    /// event is passed on with its own location, never the pointer's position when the monitor runs.
    private func watch() {
        guard monitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            let point = event.locationInWindow
            let frame = event.window?.frame
            MainActor.assumeIsolated { self?.dismissal?.mouseDown(locationInWindow: point, windowFrame: frame) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] event in
            let isKey = event.type == .keyDown
            let isEscape = isKey && event.keyCode == 53
            let point = isKey ? .zero : event.locationInWindow
            let frame = event.window?.frame
            MainActor.assumeIsolated {
                if isEscape {
                    self?.dismissal?.escape()
                } else if !isKey {
                    self?.dismissal?.mouseDown(locationInWindow: point, windowFrame: frame)
                }
            }
            return event
        }) {
            monitors.append(local)
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissal?.appResignedActive() }
        }
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    func popoverDidClose(_ notification: Notification) {
        stopWatching()
        model.panelClosed()
    }
}

enum MenuBarIcon {
    static func image(for state: MenuBarState) -> NSImage? {
        var configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        // Waiting for the user: an orange icon. A template image takes the menu bar's own colour, and the
        // button's tint applies to template images only, so the colour is part of the symbol.
        if isHighlighted(state) {
            configuration = configuration.applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))
        }
        let image = NSImage(systemSymbolName: state.symbolName, accessibilityDescription: state.accessibilityLabel)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = !isHighlighted(state)
        return image
    }

    static func isHighlighted(_ state: MenuBarState) -> Bool {
        if case .attention = state { return true }
        return false
    }
}
