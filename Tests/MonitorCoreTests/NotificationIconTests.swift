import Foundation
import Testing
import UserNotifications
@testable import MonitorCore

/// Notifications carry their runtime's app icon as a thumbnail when it can be had, and go out unchanged without
/// it. Synthetic icon data and stand-ins only: no installed app's icon is read here.
@Suite struct NotificationIconTests {
    static let syntheticIcon = Data("synthetic icon".utf8)
    /// A synthetic 1 × 1 PNG, for the tests that make a real `UNNotificationAttachment`.
    static let syntheticPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    /// The notification center's answer, as `UNUserNotificationCenter.add` reports it.
    static func centerError(_ code: UNError.Code) -> Error { NSError(domain: UNErrorDomain, code: code.rawValue) }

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
        /// Every request submitted to the stand-in notification center, and those it accepted.
        var submitted: [Delivered] = []
        var delivered: [Delivered] = []
        /// The stand-in center's answer to a request with these attachments; nil accepts it.
        var answer: ([String]) -> Error? = { _ in nil }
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
                deliver: { request, title, body, attachments, done in
                    let request = Delivered(entryID: request.entryID, title: title, body: body, attachments: attachments)
                    self.submitted.append(request)
                    let error = self.answer(attachments)
                    if error == nil { self.delivered.append(request) }
                    done(error)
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

    /// The notification center refuses a request for its thumbnail after the attachment was made (as when it cannot
    /// move the file into its store): the PNG left in this app's folder is removed, one log line names the error code
    /// only, and the same notification goes out once more without the thumbnail.
    @Test func aThumbnailTheCenterRefusesIsDroppedAndTheNotificationSentAgain() throws {
        let harness = Harness()
        harness.answer = { $0.isEmpty ? nil : Self.centerError(.attachmentMoveIntoDataStoreFailed) }
        let poster = harness.poster(installed: ["com.anthropic.claudefordesktop"])
        poster.post(Self.request(.claudeCode))
        let original = Delivered(entryID: "entry-claude-code", title: "notes-app · Synthetic task · 已完成",
                                 body: "Claude Code 的任务等你处理", attachments: ["synthetic icon"])
        var resent = original
        resent.attachments = []
        #expect(harness.submitted == [original, resent])
        #expect(harness.delivered == [resent])
        let file = try #require(harness.attachFiles.first)
        #expect(!FileManager.default.fileExists(atPath: file.path), "the refused PNG is removed")
        #expect(harness.logs == ["notification for claude-code sent again without a thumbnail: the attachment was refused (UNErrorDomain 104)"])
        #expect(harness.logs.allSatisfy { !$0.contains("Synthetic task") && !$0.contains("notes-app") && !$0.contains(harness.directory.path) })
    }

    @Test func anAcceptedNotificationIsSubmittedOnce() {
        let harness = Harness()
        let poster = harness.poster(installed: Set(Runtime.allCases.map(RuntimeApp.bundleID(for:))))
        for runtime in Runtime.allCases { poster.post(Self.request(runtime)) }
        #expect(harness.submitted.count == 3)
        #expect(harness.delivered == harness.submitted)
        #expect(harness.logs.isEmpty)
        // An accepted attachment's file is the system's to move into its store; it is not removed here.
        #expect(harness.attachFiles.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    /// The request sent again without the thumbnail is refused too: logged, and not submitted a third time.
    @Test func aRefusedResendIsLoggedAndNotRetried() {
        let harness = Harness()
        harness.answer = { _ in Self.centerError(.attachmentMoveIntoDataStoreFailed) }
        let poster = harness.poster(installed: ["com.openai.codex"])
        poster.post(Self.request(.codex))
        #expect(harness.submitted.map(\.attachments) == [["synthetic icon"], []])
        #expect(harness.delivered.isEmpty)
        #expect(harness.logs == ["notification for codex sent again without a thumbnail: the attachment was refused (UNErrorDomain 104)",
                                 "notification for codex was not accepted (UNErrorDomain 104)"])
    }

    /// A refusal that is not about the attachment, or of a request that had no thumbnail, is logged and not retried.
    @Test func otherRefusalsAreLoggedAndNotRetried() throws {
        let harness = Harness()
        harness.answer = { _ in Self.centerError(.notificationsNotAllowed) }
        let poster = harness.poster(installed: ["com.google.antigravity"])
        poster.post(Self.request(.antigravity))
        #expect(harness.submitted.count == 1)
        #expect(harness.logs == ["notification for antigravity was not accepted (UNErrorDomain 1)"])
        let file = try #require(harness.attachFiles.first)
        #expect(!FileManager.default.fileExists(atPath: file.path), "the PNG is not left behind")

        let withoutIcon = Harness()
        withoutIcon.answer = { _ in Self.centerError(.attachmentMoveIntoDataStoreFailed) }
        withoutIcon.poster(installed: []).post(Self.request(.codex))
        #expect(withoutIcon.submitted.count == 1, "no thumbnail to drop: nothing to send again")
        #expect(withoutIcon.logs.count == 2)
    }

    @Test func onlyAttachmentErrorsCountAsARefusedThumbnail() {
        let attachment: [UNError.Code] = [.attachmentInvalidURL, .attachmentUnrecognizedType, .attachmentInvalidFileSize,
                                          .attachmentNotInDataStore, .attachmentMoveIntoDataStoreFailed, .attachmentCorrupt]
        #expect(attachment.map(\.rawValue) == Array(100...105))
        for code in attachment { #expect(SystemNotification.isAttachmentFailure(Self.centerError(code)), "\(code.rawValue)") }
        for error in [Self.centerError(.notificationsNotAllowed), Self.centerError(.notificationInvalidNoContent),
                      NSError(domain: NSCocoaErrorDomain, code: 104), AttachFailure()] as [Error] {
            #expect(!SystemNotification.isAttachmentFailure(error))
        }
    }

    /// With the real system types: the request sent again has the first one's identifier, text, sound, category,
    /// thread and click information (the entry id); only the attachment is gone.
    @Test func theResentRequestKeepsIdentifierTextSoundAndClickInformation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atm-icons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        for sound in [true, false] {
            var submitted: [UNNotificationRequest] = []
            var files: [URL] = []
            let poster = NotificationPoster<UNNotificationAttachment>(
                directory: directory,
                iconPNG: { _ in Self.syntheticPNG },
                attach: { url in
                    files.append(url)
                    return try UNNotificationAttachment(identifier: "runtime-icon", url: url)
                },
                log: { _ in },
                deliver: { request, title, body, attachments, done in
                    submitted.append(SystemNotification.request(request, title: title, body: body, attachments: attachments))
                    done(attachments.isEmpty ? nil : Self.centerError(.attachmentMoveIntoDataStoreFailed))
                })
            var request = Self.request(.codex, kind: .reminder, reminder: 1)
            request.sound = sound
            poster.post(request)
            try #require(submitted.count == 2)
            let (first, resent) = (submitted[0], submitted[1])
            #expect(first.content.attachments.count == 1)
            #expect(resent.content.attachments.isEmpty)
            #expect(first.identifier == "entry-codex-1" && resent.identifier == first.identifier)
            #expect(first.content.title == request.content.title && resent.content.title == first.content.title)
            #expect(first.content.body == request.content.body && resent.content.body == first.content.body)
            #expect((first.content.sound != nil) == sound && resent.content.sound == first.content.sound)
            #expect(first.content.categoryIdentifier == SystemNotification.category)
            #expect(resent.content.categoryIdentifier == first.content.categoryIdentifier)
            #expect(resent.content.threadIdentifier == first.content.threadIdentifier && first.content.threadIdentifier == "entry-codex")
            for system in [first, resent] {
                #expect(system.content.userInfo[SystemNotification.entryKey] as? String == "entry-codex")
            }
            let file = try #require(files.first)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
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
        // The request is built by `SystemNotification` (tested above) from the poster's text, and the notification
        // center's answer goes back to the poster on the notifier's queue.
        #expect(notifier.contains("SystemNotification.request(request, title: title, body: body, attachments: attachments)"))
        #expect(notifier.contains("center.add(request) { [queue] error in queue.async { answer.call(error) } }"))
        #expect(!notifier.contains("UNMutableNotificationContent"))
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
