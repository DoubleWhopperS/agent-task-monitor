import AppKit
import MonitorCore
import ServiceManagement

/// Launch at login through `SMAppService.mainApp`. Registers only when the user turns the setting on.
final class SystemLoginItem: LoginItemControlling {
    var status: LoginItemStatus {
        // Only an app bundle can be a login item; `swift run` starts a bare executable.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .disabled
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// For `--demo` and `--render-demo`: never touches the login items.
final class DemoLoginItem: LoginItemControlling {
    var status: LoginItemStatus { .unavailable }
    func register() throws {}
    func unregister() throws {}
}

/// A clicked card's session, and the app found hosting it.
struct JumpTarget: Sendable {
    var location: SessionLocation?
    var project: String
    var host: HostApplication?
}

/// Bringing the app that hosts a session forward. Uses only `NSRunningApplication`: no AppleScript, and
/// nothing that needs Accessibility or Automation access.
@MainActor
enum HostApps {
    nonisolated static let locator = HostLocator(application: application)

    /// A regular app other than this one (a terminal or an editor); nil for any other process.
    nonisolated static func application(_ pid: Int32) -> HostApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return HostApplication(pid: pid, name: app.localizedName ?? app.bundleIdentifier ?? "宿主应用")
    }

    /// Asks the system to activate the app. Since macOS 14 activation is cooperative: this app yields its
    /// own activation to it first.
    static func activate(_ host: HostApplication) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: host.pid), !app.isTerminated else { return false }
        NSApp.yieldActivation(to: app)
        return app.activate(from: NSRunningApplication.current, options: [])
    }

    /// Hands a link to the system (the experimental link to a Claude desktop session); false when no app
    /// takes it.
    static func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// `target.host` was looked up on the engine queue; only opening the link, activating and copying happen here.
    static func jumpBack(to target: JumpTarget, openSessionLinks: Bool) -> JumpBackOutcome {
        JumpBack.perform(location: target.location, project: target.project, openSessionLinks: openSessionLinks,
                         openURL: open, locate: { _ in target.host }, activate: activate, copy: copy)
    }
}
