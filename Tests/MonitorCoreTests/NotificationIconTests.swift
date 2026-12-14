import Foundation
import Testing
@testable import MonitorCore

/// Notifications carry their runtime's app icon as a thumbnail when it can be had, and go out unchanged without
/// it. Synthetic icon data and stand-ins only: no installed app's icon is read here.
@Suite struct NotificationIconTests {
    static let syntheticIcon = Data("synthetic icon".utf8)

    /// A delivered notification as the stand-in for the notification center sees it.
    struct Delivered: Equatable {
        var entryID: String
        var title: String
        var body: String
        var attachments: [String] // the attachment files' contents
    }

    struct AttachFailure: Error {}

    final class Harness {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atm-icons-\(UUID().uuidString)")
        var delivered: [Delivered] = []
        var logs: [String] = []
        var lookups: [String] = []
        var attachFiles: [URL] = []

        /// - Parameters:
        ///   - installed: bundle ids whose (synthetic) icon can be read.
        ///   - attachFails: the attachment is refused, as `UNNotificationAttachment` does for a file it rejects.
        func poster(installed: Set<String>, attachFails: Bool = false, directory: URL? = nil) -> NotificationPoster<String> {
            NotificationPoster<String>(
                directory: directory ?? self.directory,
                iconPNG: { id in
                    self.lookups.append(id)
                    return installed.contains(id) ? NotificationIconTests.syntheticIcon : nil
                },
                attach: { url in
                    self.attachFiles.append(url)
                    if attachFails { throw AttachFailure() }
                    return String(decoding: try Data(contentsOf: url), as: UTF8.self)
                },
                log: { self.logs.append($0) },
                deliver: { request, title, body, attachments in
                    self.delivered.append(Delivered(entryID: request.entryID, title: title, body: body, attachments: attachments))
                })
        }
    }

    static func request(_ runtime: Runtime, title: String? = "Synthetic task", kind: NotificationRequest.Kind = .first,
                        reminder: Int = 0) -> NotificationRequest {
        let entered = syntheticBase
        return NotificationRequest(kind: kind, reminder: reminder, entryID: "entry-\(runtime.rawValue)", runtime: runtime,
                                   reason: .completed, project: "notes-app", enteredAt: entered,
                                   at: entered.addingTimeInterval(kind == .first ? 0 : 15 * 60), title: title)
    }

    @Test func eachRuntimeMapsToTheAppOfItsCLIAndDesktopApp() {
        #expect(Runtime.allCases.map(RuntimeApp.bundleID(for:)) == [
            "com.anthropic.claudefordesktop", "com.openai.codex", "com.google.antigravity",
        ])
        // The same apps a card click goes back to for desktop sessions.
        #expect(RuntimeApp.bundleID(for: .codex) == HostLocator.codexDesktopBundleID)
        #expect(RuntimeApp.bundleID(for: .antigravity) == HostLocator.antigravityBundleID)
    }

    @Test func anInstalledAppsIconGoesWithTheNotification() throws {
        let harness = Harness()
        let poster = harness.poster(installed: Set(Runtime.allCases.map(RuntimeApp.bundleID(for:))))
        for runtime in Runtime.allCases { poster.post(Self.request(runtime)) }
        #expect(harness.delivered.map(\.attachments) == Array(repeating: ["synthetic icon"], count: 3))
        #expect(harness.logs.isEmpty)
        // One fresh file per notification, in this app's own folder only.
        #expect(Set(harness.attachFiles).count == 3)
        #expect(harness.attachFiles.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == harness.directory.standardizedFileURL })
        #expect(zip(harness.attachFiles, Runtime.allCases).allSatisfy { $0.lastPathComponent.hasPrefix("\($1.rawValue)-") })
        // The icon is read once per runtime while the app runs.
        poster.post(Self.request(.codex, kind: .reminder, reminder: 1))
        #expect(harness.lookups == Runtime.allCases.map(RuntimeApp.bundleID(for:)))
        #expect(harness.delivered.last?.attachments == ["synthetic icon"])
    }

    @Test func withoutTheAppTheNotificationGoesOutWithoutAThumbnail() throws {
        let harness = Harness()
        let poster = harness.poster(installed: ["com.anthropic.claudefordesktop"])
        poster.post(Self.request(.codex))
        #expect(harness.delivered == [Delivered(entryID: "entry-codex", title: "notes-app · Synthetic task · 已完成",
                                                 body: "Codex 的任务等你处理", attachments: [])])
        #expect(harness.logs.count == 1)
        #expect(harness.logs.first?.contains("com.openai.codex") == true)
        #expect(harness.attachFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: harness.directory.path), "nothing written without an icon")
    }

    @Test func aRefusedAttachmentLeavesTheNotificationAndNoFile() throws {
        let harness = Harness()
        let poster = harness.poster(installed: ["com.anthropic.claudefordesktop"], attachFails: true)
        poster.post(Self.request(.claudeCode))
        #expect(harness.delivered == [Delivered(entryID: "entry-claude-code", title: "notes-app · Synthetic task · 已完成",
                                                 body: "Claude Code 的任务等你处理", attachments: [])])
        #expect(harness.logs.count == 1)
        #expect(harness.logs.first?.contains("attachment failed") == true)
        let file = try #require(harness.attachFiles.first)
        #expect(!FileManager.default.fileExists(atPath: file.path), "the refused file is removed")
    }

    @Test func aFolderThatCannotBeWrittenLeavesTheNotification() throws {
        let harness = Harness()
        // A file where the folder should be: the PNG cannot be written.
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("atm-icons-blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let poster = harness.poster(installed: ["com.google.antigravity"], directory: blocker)
        poster.post(Self.request(.antigravity))
        #expect(harness.delivered.count == 1)
        #expect(harness.delivered.first?.attachments == [])
        #expect(harness.logs.count == 1)
    }

    /// The text is the request's, word for word as before: title 「项目名 · 会话名 · 已完成」 and the body; no title in
    /// privacy mode (the engine leaves it out), where the thumbnail still shows the runtime the body already names.
    @Test func theTextIsUnchangedAndPrivacyModeKeepsTheThumbnail() {
        let harness = Harness()
        let poster = harness.poster(installed: Set(Runtime.allCases.map(RuntimeApp.bundleID(for:))))
        poster.post(Self.request(.claudeCode))
        poster.post(Self.request(.codex, kind: .reminder, reminder: 1))
        poster.post(Self.request(.claudeCode, kind: .reminder, reminder: 2))
        poster.post(Self.request(.antigravity, title: nil))
        #expect(harness.delivered.map { [$0.title, $0.body] } == [
            ["notes-app · Synthetic task · 已完成", "Claude Code 的任务等你处理"],
            ["notes-app · Synthetic task · 已完成", "Codex 的任务已等 15 分钟（提醒）"],
            ["notes-app · Synthetic task · 已完成", "Claude Code 的任务已等 15 分钟（提醒，之后不再提醒）"],
            ["notes-app · 已完成", "Antigravity 的任务等你处理"],
        ])
        for (delivered, request) in zip(harness.delivered, [Self.request(.claudeCode), Self.request(.codex, kind: .reminder, reminder: 1),
                                                             Self.request(.claudeCode, kind: .reminder, reminder: 2),
                                                             Self.request(.antigravity, title: nil)]) {
            #expect([delivered.title, delivered.body] == [request.content.title, request.content.body])
        }
        #expect(harness.delivered.last?.attachments == ["synthetic icon"], "privacy mode keeps the thumbnail")
        #expect(harness.logs.allSatisfy { !$0.contains("Synthetic task") && !$0.contains("notes-app") })
    }

    /// The app posts through `NotificationPoster` with `UNNotificationAttachment`; the bundle gets its own icon,
    /// drawn from shapes in the app's code (no image file, no runtime's icon in the repository).
    @Test func theAppPostsThroughThePosterAndShipsItsOwnIcon() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let notifier = try text("Sources/AgentTaskMonitor/Notifier.swift")
        #expect(notifier.contains("NotificationPoster<UNNotificationAttachment>("))
        #expect(notifier.contains("try UNNotificationAttachment(identifier: \"runtime-icon\", url: $0)"))
        #expect(notifier.contains("poster.post(request)"))
        #expect(notifier.contains("content.title = title") && notifier.contains("content.body = body"))
        #expect(!notifier.contains("= request.content"), "the text comes from the poster, unchanged")
        let build = try text("scripts/build-app.sh")
        #expect(build.contains("<key>CFBundleIconFile</key><string>AppIcon</string>"))
        #expect(build.contains("--render-icon \"$WORK/AppIcon.iconset\""))
        #expect(build.contains("iconutil -c icns \"$WORK/AppIcon.iconset\" -o \"$APP/Contents/Resources/AppIcon.icns\""))
        let icon = try text("Sources/AgentTaskMonitor/AppIcon.swift")
        for loaded in ["Image(", "NSImage(", "contentsOf", "urlForApplication", "icon(forFile"] {
            #expect(!icon.contains(loaded), "\(loaded)")
        }
    }

    @Test func attachmentFilesGoToThisAppsTemporaryFolder() {
        let folder = NotificationPoster<String>.defaultDirectory.standardizedFileURL.path
        #expect(folder.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path))
        #expect(folder.hasSuffix("AgentTaskMonitor-notification-icons"))
        for runtimeFolder in ["/.claude", "/.codex", "/.gemini", "/.antigravity"] {
            #expect(!folder.contains(runtimeFolder))
        }
    }
}
