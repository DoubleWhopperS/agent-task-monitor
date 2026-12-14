import AppKit
import MonitorCore
import os
import UserNotifications

/// Shows the engine's notification requests as macOS notifications. Only available inside the .app
/// bundle: UNUserNotificationCenter needs a bundle identifier. Every request is logged by the engine
/// whether or not it could be shown. Each notification carries its runtime's app icon as a thumbnail when that
/// app is installed (`NotificationPoster`); the banner's left side shows this app's own icon.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private static let logger = Logger(subsystem: "io.github.doublewhoppers.AgentTaskMonitor", category: "notifications")

    /// The poster runs on this queue only: `post` hops here, and so does the notification center's answer to each
    /// request it submits.
    private let queue = DispatchQueue(label: "AgentTaskMonitor.notifications", qos: .utility)

    /// Used on `queue` only.
    private lazy var poster = NotificationPoster<UNNotificationAttachment>(
        iconPNG: Self.iconPNG(bundleID:),
        attach: { try UNNotificationAttachment(identifier: "runtime-icon", url: $0) },
        log: { Self.logger.notice("\($0, privacy: .public)") },
        deliver: { [weak self] request, title, body, attachments, done in
            self?.submit(SystemNotification.request(request, title: title, body: body, attachments: attachments), done: done)
        }
    )

    /// Called with the entry id when the user clicks or dismisses a notification.
    var onResponse: (@Sendable (NotificationResponse, String) -> Void)?

    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func activate() {
        guard let center else { return }
        center.delegate = self
        // A dismiss action is delivered only for a category that asks for it.
        center.setNotificationCategories([UNNotificationCategory(identifier: SystemNotification.category, actions: [], intentIdentifiers: [],
                                                                 options: [.customDismissAction])])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(_ request: NotificationRequest) {
        guard center != nil else { return }
        queue.async { [self] in poster.post(request) }
    }

    /// Hands the request to the notification center; its answer (it calls back on a queue of its own) goes to `done`
    /// on `queue`.
    private func submit(_ request: UNNotificationRequest, done: @escaping (Error?) -> Void) {
        guard let center else { return }
        let answer = Answer(done)
        center.add(request) { [queue] error in queue.async { answer.call(error) } }
    }

    /// Carries the poster's continuation through the notification center's callback; it is only called on `queue`.
    private struct Answer: @unchecked Sendable {
        let call: (Error?) -> Void
        init(_ call: @escaping (Error?) -> Void) { self.call = call }
    }

    /// The icon of the installed app with this bundle id as a PNG (its 256-point image), read through Launch Services
    /// (read only); nil when no such app is installed. Runs on `queue`; draws no window or view.
    static func iconPNG(bundleID: String) -> Data? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 256, height: 256)
        guard let image = NSWorkspace.shared.icon(forFile: url.path).cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    // Show notifications even while the panel is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let entryID = response.notification.request.content.userInfo[SystemNotification.entryKey] as? String ?? ""
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier: onResponse?(.opened, entryID)
        case UNNotificationDismissActionIdentifier: onResponse?(.dismissed, entryID)
        default: break
        }
    }
}
