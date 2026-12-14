import Foundation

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
/// an app that is not installed, an icon that cannot be read and an attachment that cannot be made never hold a
/// notification back; each is logged (runtime and bundle id only, never the notification's text).
///
/// The icon is read once per runtime while the app runs and is never part of the repository. Each notification
/// gets a fresh PNG file in `directory` (the system moves an attachment's file into its own store).
public final class NotificationPoster<Attachment> {
    public typealias Deliver = (_ request: NotificationRequest, _ title: String, _ body: String, _ attachments: [Attachment]) -> Void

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

    /// The notification's text is `request.content`, unchanged.
    public func post(_ request: NotificationRequest) {
        let (title, body) = request.content
        deliver(request, title, body, thumbnail(for: request.runtime).map { [$0] } ?? [])
    }

    private func thumbnail(for runtime: Runtime) -> Attachment? {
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
            return try attach(file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            log("notification for \(runtime.rawValue) sent without a thumbnail: the attachment failed (\(error.localizedDescription))")
            return nil
        }
    }
}
