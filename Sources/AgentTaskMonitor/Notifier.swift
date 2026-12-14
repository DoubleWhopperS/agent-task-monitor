import AppKit
import MonitorCore
import os
import UserNotifications

/// Shows the engine's notification requests as macOS notifications. Only available inside the .app
/// bundle: UNUserNotificationCenter needs a bundle identifier. Every request is logged by the engine
/// whether or not it could be shown. Each notification carries its runtime's app icon as a thumbnail when that
/// app is installed (`NotificationPoster`); the banner's left side shows this app's own icon.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let entryKey = "entry"
    private static let logger = Logger(subsystem: "io.github.doublewhoppers.AgentTaskMonitor", category: "notifications")

    /// Used on the engine's queue only, like `post`.
    private lazy var poster = NotificationPoster<UNNotificationAttachment>(
        iconPNG: Self.iconPNG(bundleID:),
        attach: { try UNNotificationAttachment(identifier: "runtime-icon", url: $0) },
        log: { Self.logger.notice("\($0, privacy: .public)") },
        deliver: { [weak self] request, title, body, attachments in self?.deliver(request, title: title, body: body, attachments: attachments) }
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
        center.setNotificationCategories([UNNotificationCategory(identifier: "attention", actions: [], intentIdentifiers: [],
                                                                 options: [.customDismissAction])])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(_ request: NotificationRequest) {
        guard center != nil else { return }
        poster.post(request)
    }

    private func deliver(_ request: NotificationRequest, title: String, body: String, attachments: [UNNotificationAttachment]) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.attachments = attachments
        content.sound = request.sound ? .default : nil
        content.categoryIdentifier = "attention"
        content.threadIdentifier = request.entryID
        content.userInfo = [Self.entryKey: request.entryID]
        let identifier = "\(request.entryID)-\(request.reminder)"
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// The icon of the installed app with this bundle id as a PNG (its 256-point image), read through Launch Services
    /// (read only); nil when no such app is installed. Runs on the engine's queue; draws no window or view.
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
        let entryID = response.notification.request.content.userInfo[Self.entryKey] as? String ?? ""
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier: onResponse?(.opened, entryID)
        case UNNotificationDismissActionIdentifier: onResponse?(.dismissed, entryID)
        default: break
        }
    }
}
