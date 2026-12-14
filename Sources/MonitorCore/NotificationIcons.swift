import Foundation
import UserNotifications

/// A notification request as the notification center takes it: identifier, text, sound and the click information.
/// A notification sent again without its thumbnail is built the same way, so only the attachment differs.
public enum SystemNotification {
    /// The `userInfo` key holding the entry id that a click or a dismiss answers.
    public static let entryKey = "entry"
    /// The category that asks for dismiss actions.
    public static let category = "attention"

    public static func request(_ request: NotificationRequest, title: String, body: String,
                               attachments: [UNNotificationAttachment]) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.attachments = attachments
        content.sound = request.sound ? .default : nil
        content.categoryIdentifier = category
        content.threadIdentifier = request.entryID
        content.userInfo = [entryKey: request.entryID]
        return UNNotificationRequest(identifier: "\(request.entryID)-\(request.reminder)", content: content, trigger: nil)
    }

    /// Whether the notification center turned a request down because of its attachment (`UNErrorDomain` 100–105);
    /// such a request was not scheduled at all.
    public static func isAttachmentFailure(_ error: Error) -> Bool {
        guard let error = error as? UNError else { return false }
        return [.attachmentInvalidURL, .attachmentUnrecognizedType, .attachmentInvalidFileSize, .attachmentNotInDataStore,
                .attachmentMoveIntoDataStoreFailed, .attachmentCorrupt].contains(error.code)
    }
}

/// The installed app whose icon stands for a runtime on its notifications. macOS always shows the sending app's
/// own icon on the left of a banner, so the runtime's icon goes on the right, as the notification's attachment
/// thumbnail. The CLI and the desktop app of a runtime share one icon.
public enum RuntimeApp {
    /// Bundle identifiers as the apps are installed (checked read-only): Claude.app, the Codex app (shipped as
    /// ChatGPT.app) and Antigravity.app.
    public static func bundleID(for runtime: Runtime) -> String {
        switch runtime {
        case .claudeCode: return claudeBundleID
        case .codex: return HostLocator.codexDesktopBundleID
        case .antigravity: return HostLocator.antigravityBundleID
        }
    }

    public static let claudeBundleID = "com.anthropic.claudefordesktop"
}

/// Posts each notification with its runtime's icon as a thumbnail when one can be had, and without it otherwise:
/// an app that is not installed, an icon that cannot be read, an attachment that cannot be made and an attachment
/// the notification center refuses never hold a notification back; each is logged (runtime, bundle id or error
/// code only: never the notification's text or a file path).
///
/// The icon is read once per runtime while the app runs and is never part of the repository. Each notification
/// gets a fresh PNG file in `directory` (the system moves an attachment's file into its own store).
public final class NotificationPoster<Attachment> {
    /// Submits the notification; `done` gets the notification center's answer (nil: accepted).
    public typealias Deliver = (_ request: NotificationRequest, _ title: String, _ body: String, _ attachments: [Attachment],
                                _ done: @escaping (Error?) -> Void) -> Void

    private let directory: URL
    private let iconPNG: (String) -> Data?
    private let attach: (URL) throws -> Attachment
    private let log: (String) -> Void
    private let deliver: Deliver
    private var icons: [Runtime: Data] = [:]

    /// - Parameters:
    ///   - directory: where the attachment files are written: this app's own temporary folder.
    ///   - iconPNG: the PNG of the installed app with this bundle id, nil when it is not installed or has no icon.
    ///   - attach: makes the attachment from a file (`UNNotificationAttachment` in the app).
    ///   - deliver: shows the notification.
    public init(directory: URL = NotificationPoster.defaultDirectory, iconPNG: @escaping (String) -> Data?,
                attach: @escaping (URL) throws -> Attachment, log: @escaping (String) -> Void, deliver: @escaping Deliver) {
        self.directory = directory
        self.iconPNG = iconPNG
        self.attach = attach
        self.log = log
        self.deliver = deliver
    }

    /// This app's own temporary folder for attachment files; never a runtime's data directory.
    public static var defaultDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AgentTaskMonitor-notification-icons", isDirectory: true)
    }

    /// The notification's text is `request.content`, unchanged. When the notification center turns the request down
    /// for its thumbnail, the PNG still in `directory` is removed and the same notification is submitted once more,
    /// without the thumbnail. Any other refusal, and a refusal of that second request, is logged and not retried.
    public func post(_ request: NotificationRequest) {
        let (title, body) = request.content
        let runtime = request.runtime.rawValue
        let thumbnail = thumbnail(for: request.runtime)
        deliver(request, title, body, thumbnail.map { [$0.attachment] } ?? []) { [self] error in
            guard let error else { return }
            if let thumbnail { try? FileManager.default.removeItem(at: thumbnail.file) }
            guard thumbnail != nil, SystemNotification.isAttachmentFailure(error) else {
                log("notification for \(runtime) was not accepted (\(Self.code(of: error)))")
                return
            }
            log("notification for \(runtime) sent again without a thumbnail: the attachment was refused (\(Self.code(of: error)))")
            deliver(request, title, body, []) { [self] error in
                if let error { log("notification for \(runtime) was not accepted (\(Self.code(of: error)))") }
            }
        }
    }

    /// The error's domain and code: no description, which may hold a file path.
    private static func code(of error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    private func thumbnail(for runtime: Runtime) -> (attachment: Attachment, file: URL)? {
        let bundleID = RuntimeApp.bundleID(for: runtime)
        guard let png = icons[runtime] ?? iconPNG(bundleID) else {
            log("notification for \(runtime.rawValue) sent without a thumbnail: no icon of \(bundleID) (not installed, or unreadable)")
            return nil
        }
        icons[runtime] = png
        let file = directory.appendingPathComponent("\(runtime.rawValue)-\(UUID().uuidString).png")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try png.write(to: file)
            return (try attach(file), file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            log("notification for \(runtime.rawValue) sent without a thumbnail: the attachment failed (\(Self.code(of: error)))")
            return nil
        }
    }
}
