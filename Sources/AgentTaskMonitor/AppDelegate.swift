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
        case .demo, .render:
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
/// on Escape and when the app stops being active; `PanelDismissal` decides. `NSApp.activate()` only asks the
/// system to activate the app (macOS 14), so a transient popover could miss clicks in other apps: clicks are
/// watched with event monitors instead, mouse-down only, which needs no Accessibility or Input Monitoring access.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: AppModel
    /// Event monitors and the resign-active observer, while the panel is shown.
    private var monitors: [Any] = []
    private var resignObserver: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        super.init()
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: PanelView(model: model))
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
    }

    func update(_ state: MenuBarState) {
        guard let button = item.button else { return }
        button.image = MenuBarIcon.image(for: state)
        button.title = state.title.isEmpty ? "" : " " + state.title
        button.setAccessibilityLabel(state.accessibilityLabel)
    }

    func open() {
        guard let button = item.button, !popover.isShown else { return }
        model.panelOpened()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        watch()
        NSApp.activate()
    }

    @objc private func toggle() {
        handle(.statusItemPressed)
    }

    private func handle(_ event: PanelDismissal.Event) {
        let action = PanelDismissal.action(for: event, isShown: popover.isShown,
                                           panel: popover.contentViewController?.view.window?.frame,
                                           statusItem: item.button?.window?.frame)
        switch action {
        case .open: open()
        case .close: popover.performClose(nil)
        case .none: break
        }
    }

    /// Mouse-down in other apps (global) and in this one (local), Escape, and the app resigning active.
    private func watch() {
        guard monitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.mouseDown(NSEvent.mouseLocation)) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .keyDown {
                    guard event.keyCode == 53 else { return } // Escape
                    self?.handle(.escape)
                } else {
                    self?.handle(.mouseDown(NSEvent.mouseLocation))
                }
            }
            return event
        }) {
            monitors.append(local)
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.appResignedActive) }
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
