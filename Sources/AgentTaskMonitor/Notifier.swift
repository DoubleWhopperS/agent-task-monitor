import Foundation
import MonitorCore
import UserNotifications

/// Shows the engine's notification requests as macOS notifications. Only available inside the .app
/// bundle: UNUserNotificationCenter needs a bundle identifier. Every request is logged by the engine
/// whether or not it could be shown.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let entryKey = "entry"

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
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(request.project) · \(request.reason.label)"
        let source = request.runtime.displayName
        switch request.kind {
        case .first:
            content.body = "\(source) 的任务等你处理"
        case .reminder:
            let waited = PanelModel.duration(request.at.timeIntervalSince(request.enteredAt))
            let last = request.reminder >= MonitorEngine.reminderOffsets.count ? "，之后不再提醒" : ""
            content.body = "\(source) 的任务已等 \(waited)（提醒\(last)）"
        }
        content.sound = request.sound ? .default : nil
        content.categoryIdentifier = "attention"
        content.threadIdentifier = request.entryID
        content.userInfo = [Self.entryKey: request.entryID]
        let identifier = "\(request.entryID)-\(request.reminder)"
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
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
