import Foundation
import Testing
@testable import MonitorCore

/// AC16: a click on a 「等你处理」 card brings the hosting app forward, or copies the working directory and
/// the session id when it cannot; the entry is handled either way. Nothing here touches a real app,
/// process or clipboard.
@Suite struct JumpBackTests {
    static let folder = "/work/demo-project"

    /// A completed turn of session `id` in 「等你处理」; returns its entry id.
    /// A session observed as `observation(state, turn start, status time)`.
    typealias Observation = (SessionState, Date, Date) -> SessionObservation

    private func enter(_ engine: MonitorEngine, _ clock: inout TestClock, _ observation: Observation) throws -> String {
        let start = clock.now
        engine.feed([observation(.running, start, start)], at: clock)
        clock.advance(12)
        engine.feed([observation(.completed, start, clock.now)], at: clock)
        return try #require(engine.snapshot.attention.first?.id)
    }

    private func claude(_ id: String, pid: Int32? = 300) -> Observation {
        { state, start, status in
            SessionObservation(runtime: .claudeCode, entry: .cli, entryRaw: "cli", sessionID: id, cwd: Self.folder, state: state,
                               rawStatus: state.rawValue, processAlive: true, startedAt: nil, statusUpdatedAt: status,
                               lastUserInputAt: nil, parentSessionID: nil, isSubagent: false, turnStartedAt: start, pid: pid)
        }
    }

    /// The clipboard and the activation calls.
    final class Desk {
        var clipboard: String?
        var activated: [HostApplication] = []
        var comesForward = true

        func copy(_ text: String) { clipboard = text }
        func activate(_ app: HostApplication) -> Bool {
            activated.append(app)
            return comesForward
        }
    }

    // MARK: - Engine: the click handles the entry and gives the session's place

    @Test func noHostFoundCopiesFolderAndSessionAndHandlesTheEntry() throws {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let id = try enter(engine, &clock, claude("session-1"))
        let target = try #require(engine.openCard(id: id, now: clock.now))
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.first?.handledBy == .openedCard)
        let desk = Desk()
        let outcome = JumpBack.perform(location: target.location, project: target.project,
                                       locate: { _ in nil }, activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.clipboard == "\(Self.folder)\nsession-1", "the working directory and the session id")
        #expect(desk.activated.isEmpty)
    }

    @Test func aFoundHostIsBroughtForwardAndTheEntryIsHandled() throws {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let id = try enter(engine, &clock, claude("session-1"))
        let target = try #require(engine.openCard(id: id, now: clock.now))
        #expect(engine.snapshot.handled.first?.handledBy == .openedCard)
        let desk = Desk()
        let terminal = HostApplication(pid: 100, name: "Terminal")
        var asked: SessionLocation?
        let outcome = JumpBack.perform(location: target.location, project: target.project,
                                       locate: { asked = $0; return terminal }, activate: desk.activate, copy: desk.copy)
        #expect(outcome == .activated("Terminal"))
        #expect(desk.activated == [terminal])
        #expect(desk.clipboard == nil, "nothing copied when the app comes forward")
        #expect(asked == SessionLocation(runtime: .claudeCode, sessionID: "session-1", cwd: Self.folder, pid: 300,
                                         lastActivityAt: clock.now), "the latest time the source recorded: the completion")
    }

    @Test func aHostThatDoesNotComeForwardFallsBackToCopying() {
        let desk = Desk()
        desk.comesForward = false
        let location = SessionLocation(runtime: .codex, sessionID: "session-2", cwd: Self.folder, pid: nil)
        let outcome = JumpBack.perform(location: location, project: "demo-project",
                                       locate: { _ in HostApplication(pid: 100, name: "Terminal") },
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.clipboard == "\(Self.folder)\nsession-2")
    }

    @Test func aSessionNoLongerKnownCopiesTheProjectNameAndIsStillHandled() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        let id = try enter(engine, &clock, claude("session-1"))
        // A restart while the session is gone: the place of a session is never saved.
        let (restarted, _) = makeEngine(store: store)
        clock.advance(5)
        restarted.feed([], at: clock)
        let target = try #require(restarted.openCard(id: id, now: clock.now))
        #expect(target.location == nil)
        #expect(restarted.snapshot.handled.first?.handledBy == .openedCard)
        let desk = Desk()
        let outcome = JumpBack.perform(location: target.location, project: target.project,
                                       locate: { _ in Issue.record("nothing to locate"); return nil },
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copiedProject)
        #expect(desk.clipboard == "demo-project")
    }

    @Test func thePlaceIsKeptWhileTheEntryIsOpenAfterTheSessionLeavesTheRead() throws {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let codex: Observation = { state, start, status in
            session("session-3", state, runtime: .codex, turnStart: start, status: status, cwd: Self.folder)
        }
        let id = try enter(engine, &clock, codex)
        // Codex sessions out of the read window are not closed (missingMeansClosed is false).
        for _ in 0..<3 {
            clock.advance(2)
            engine.feed([], at: clock)
        }
        #expect(engine.snapshot.attention.count == 1)
        let target = try #require(engine.openCard(id: id, now: clock.now))
        #expect(target.location?.sessionID == "session-3")
        #expect(target.location?.cwd == Self.folder)
    }

    @Test func thePlaceIsNeverSaved() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        let id = try enter(engine, &clock, claude("session-secret-1"))
        _ = engine.openCard(id: id, now: clock.now)
        for url in [store.ledgerURL, store.stateURL, store.notificationsURL] {
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("session-secret-1"), "\(url.lastPathComponent)")
            #expect(!text.contains(Self.folder), "\(url.lastPathComponent)")
        }
    }

    @Test func openCardOnAnUnknownEntryDoesNothing() {
        let (engine, _) = makeEngine()
        #expect(engine.openCard(id: "no-such-entry") == nil)
    }

    // MARK: - Finding the hosting app through the process tree

    struct ProcessTree: ProcessInspecting {
        var alive: Set<Int32> = []
        var records: [ProcessRecord] = []
        var parents: [Int32: Int32] = [:]

        func isAlive(pid: Int32) -> Bool { alive.contains(pid) }
        func startTime(pid: Int32) -> Date? { nil }
        func processes(matching: @Sendable (String) -> Bool) -> [ProcessRecord] { records.filter { matching($0.name) } }
        func openFiles(under directory: String, byProcessesMatching: @Sendable (String) -> Bool) -> Set<String> { [] }
        func parent(of pid: Int32) -> Int32? { parents[pid] }
    }

    /// Terminal (100) → login shell (200) → the CLI (300).
    static let apps = [Int32(100): HostApplication(pid: 100, name: "Terminal")]

    @Test func theRecordedProcessLeadsUpToItsTerminal() {
        // Claude Code's native install runs a file named after its version.
        let tree = ProcessTree(alive: [300], records: [ProcessRecord(pid: 300, name: "2.1.346", cwd: Self.folder)],
                               parents: [300: 200, 200: 100, 100: 1])
        let locator = HostLocator(processes: tree, application: { Self.apps[$0] })
        let location = SessionLocation(runtime: .claudeCode, sessionID: "s", cwd: Self.folder, pid: 300)
        #expect(locator.locate(location) == HostApplication(pid: 100, name: "Terminal"))
    }

    @Test func withoutARecordedProcessTheCLIInTheSessionFolderIsUsed() {
        let tree = ProcessTree(
            alive: [400, 401],
            records: [ProcessRecord(pid: 401, name: "codex", cwd: "/work/other"),
                      ProcessRecord(pid: 400, name: "codex", cwd: Self.folder)],
            parents: [400: 210, 210: 100, 401: 211, 211: 500]
        )
        let locator = HostLocator(processes: tree, application: { [100: HostApplication(pid: 100, name: "Terminal"),
                                                                   500: HostApplication(pid: 500, name: "Editor")][$0] })
        let location = SessionLocation(runtime: .codex, sessionID: "s", cwd: Self.folder, pid: nil)
        #expect(locator.locate(location)?.name == "Terminal", "the codex in the session's folder, not the other one")
    }

    @Test func noRegularAppAmongTheParentsFindsNothing() {
        // A CLI under tmux: its parents end at launchd without an app.
        let tree = ProcessTree(alive: [300], records: [ProcessRecord(pid: 300, name: "claude", cwd: Self.folder)],
                               parents: [300: 250, 250: 1])
        let locator = HostLocator(processes: tree, application: { Self.apps[$0] })
        #expect(locator.locate(SessionLocation(runtime: .claudeCode, sessionID: "s", cwd: Self.folder, pid: 300)) == nil)
    }

    @Test func aRecordedProcessThatHasExitedFallsBackToTheFolder() {
        let tree = ProcessTree(alive: [], records: [ProcessRecord(pid: 310, name: "claude", cwd: Self.folder)],
                               parents: [310: 100])
        let locator = HostLocator(processes: tree, application: { Self.apps[$0] })
        let location = SessionLocation(runtime: .claudeCode, sessionID: "s", cwd: Self.folder, pid: 300)
        #expect(locator.locate(location)?.pid == 100)
    }

    @Test func aParentLoopDoesNotHang() {
        let tree = ProcessTree(alive: [300], records: [ProcessRecord(pid: 300, name: "claude", cwd: "/elsewhere")],
                               parents: [300: 301, 301: 300])
        let locator = HostLocator(processes: tree, application: { _ in nil })
        #expect(locator.locate(SessionLocation(runtime: .claudeCode, sessionID: "s", cwd: nil, pid: 300)) == nil)
    }

    @Test func aReusedPidIsNotTrusted() {
        // The session's process exited and its pid now belongs to another app's helper.
        let location = SessionLocation(runtime: .claudeCode, sessionID: "s", cwd: Self.folder, pid: 300)
        let apps = [Int32(100): HostApplication(pid: 100, name: "Terminal"), 600: HostApplication(pid: 600, name: "Xcode")]
        let reused = ProcessTree(alive: [300], records: [ProcessRecord(pid: 300, name: "xcodebuild", cwd: Self.folder)],
                                 parents: [300: 600])
        #expect(HostLocator(processes: reused, application: { apps[$0] }).locate(location) == nil)
        let moved = ProcessTree(alive: [300, 320],
                                records: [ProcessRecord(pid: 300, name: "claude", cwd: "/work/other"),
                                          ProcessRecord(pid: 320, name: "claude", cwd: Self.folder)],
                                parents: [300: 600, 320: 100])
        #expect(HostLocator(processes: moved, application: { apps[$0] }).locate(location)?.name == "Terminal",
                "a claude in another folder is not the session; the one in its folder is")
    }

    @Test func theClaudeRegistryRecordsTheProcess() {
        let record = ClaudeRegistryProbe.Record(pid: 4242, cwd: Self.folder, startedAt: nil, procStart: nil, kind: nil,
                                                entrypoint: "cli", status: "idle", statusUpdatedAt: nil, updatedAt: nil)
        let observation = ClaudeRegistryProbe.observation(from: record, pid: 4242, sessionID: "s", alive: true)
        #expect(observation.pid == 4242)
    }
}

/// AC26 (PLAN v3 C3, C4): a desktop session goes back to its desktop app; the experimental link to a Claude
/// desktop session is opened only with the setting on, and a link that does not open falls back to the app.
/// The link is only ever handed to a stand-in here.
extension JumpBackTests {
    static let hostSession = "local_00000000-0000-4000-8000-000000000777"

    /// The Claude app with a desktop session's process under it, the ChatGPT app (the Codex desktop app) with its
    /// app server, and a terminal `claude` in the same folder.
    static let desktopProcesses = StubProcesses(records: [
        ProcessRecord(pid: 2889, name: "Claude", cwd: "/"),
        ProcessRecord(pid: 1702, name: "claude", cwd: folder),
        ProcessRecord(pid: 6595, name: "ChatGPT", cwd: "/", bundleID: HostLocator.codexDesktopBundleID),
        ProcessRecord(pid: 6648, name: "codex", cwd: "/"),
        ProcessRecord(pid: 900, name: "Terminal", cwd: "/"),
        ProcessRecord(pid: 901, name: "claude", cwd: folder),
    ])
    static let locator = HostLocator(processes: desktopProcesses, application: { pid in
        [2889: "Claude", 6595: "ChatGPT", 900: "Terminal"][pid].map { HostApplication(pid: pid, name: $0) }
    })

    static func location(_ runtime: Runtime, _ entry: Entry, host: String? = hostSession) -> SessionLocation {
        SessionLocation(runtime: runtime, sessionID: "session-d", cwd: folder, pid: nil, entry: entry, hostSessionID: host)
    }

    @Test func desktopSessionsGoBackToTheirDesktopApp() {
        #expect(Self.locator.locate(Self.location(.claudeCode, .desktop))?.name == "Claude")
        #expect(Self.locator.locate(Self.location(.codex, .desktop, host: nil))?.name == "ChatGPT")
        // Without the desktop app running there is nothing to bring forward.
        let none = HostLocator(processes: StubProcesses(records: [ProcessRecord(pid: 901, name: "claude", cwd: Self.folder)]),
                               application: { _ in HostApplication(pid: 1, name: "Terminal") })
        #expect(none.locate(Self.location(.claudeCode, .desktop)) == nil)
    }

    /// The ChatGPT chat app has the Codex app's process name; it is not the host of a Codex desktop session.
    @Test func theChatGPTChatAppIsNotTheCodexApp() {
        let chat = ProcessRecord(pid: 7001, name: "ChatGPT", cwd: "/", bundleID: "com.openai.chat")
        let onlyChat = HostLocator(processes: StubProcesses(records: [chat]),
                                   application: { pid in HostApplication(pid: pid, name: "ChatGPT") })
        #expect(onlyChat.locate(Self.location(.codex, .desktop, host: nil)) == nil)
        let both = StubProcesses(records: [chat, ProcessRecord(pid: 6595, name: "ChatGPT", cwd: "/", bundleID: HostLocator.codexDesktopBundleID)])
        #expect(HostLocator.sessionApps(.codex, .desktop, in: both)?.map(\.pid) == [6595])
        let outcome = JumpBack.perform(location: Self.location(.codex, .desktop, host: nil), project: "desktop-api",
                                       locate: onlyChat.locate, activate: { _ in true }, copy: { _ in })
        #expect(outcome == .copied)
    }

    @Test func theEngineKeepsWhatTheRegistryRecordsForTheClick() throws {
        let claude = try SyntheticClaude()
        try claude.write(pid: 1601, status: "busy", at: 1, entrypoint: "claude-desktop", cwd: Self.folder, hostSessionId: Self.hostSession)
        let (engine, _) = makeEngine([claude.probe(alive: [1601])])
        engine.poll(now: syntheticBase.addingTimeInterval(2))
        try claude.write(pid: 1601, status: "idle", at: 13, entrypoint: "claude-desktop", cwd: Self.folder, hostSessionId: Self.hostSession)
        engine.poll(now: syntheticBase.addingTimeInterval(14))
        let id = try #require(engine.snapshot.attention.first?.id)
        let target = try #require(engine.openCard(id: id, now: syntheticBase.addingTimeInterval(20)))
        #expect(target.location?.entry == .desktop)
        #expect(target.location?.hostSessionID == Self.hostSession)
        #expect(target.location.flatMap(JumpBack.sessionURL)?.absoluteString == "claude://code/continue?session=\(Self.hostSession)")
    }

    private func click(_ location: SessionLocation, links: Bool, opens: Bool) -> (JumpBackOutcome, [URL], Desk) {
        let desk = Desk()
        var opened: [URL] = []
        let outcome = JumpBack.perform(location: location, project: "demo-project", openSessionLinks: links,
                                       openURL: { opened.append($0); return opens },
                                       locate: Self.locator.locate, activate: desk.activate, copy: desk.copy)
        return (outcome, opened, desk)
    }

    @Test func withTheSettingOffNoLinkIsOpened() {
        let (outcome, opened, desk) = click(Self.location(.claudeCode, .desktop), links: false, opens: true)
        #expect(opened.isEmpty)
        #expect(outcome == .activated("Claude"))
        #expect(desk.activated.map(\.name) == ["Claude"])
        #expect(Preferences.default.experimentalSessionLinks == false)
    }

    @Test func withTheSettingOnTheClaudeDesktopSessionLinkIsOpened() {
        let (outcome, opened, desk) = click(Self.location(.claudeCode, .desktop), links: true, opens: true)
        #expect(opened.map(\.absoluteString) == ["claude://code/continue?session=\(Self.hostSession)"])
        #expect(outcome == .openedSession)
        #expect(desk.activated.isEmpty && desk.clipboard == nil)
    }

    @Test func aLinkThatDoesNotOpenFallsBackToTheApp() {
        let (outcome, opened, desk) = click(Self.location(.claudeCode, .desktop), links: true, opens: false)
        #expect(opened.count == 1)
        #expect(outcome == .activated("Claude"))
        #expect(desk.activated.map(\.name) == ["Claude"])
    }

    @Test func onlyAClaudeDesktopSessionWithAHostIdGetsALink() {
        for location in [Self.location(.codex, .desktop), Self.location(.claudeCode, .desktop, host: nil),
                         Self.location(.claudeCode, .desktop, host: ""), Self.location(.claudeCode, .cli),
                         Self.location(.antigravity, .gui)] {
            #expect(JumpBack.sessionURL(location) == nil)
            let (_, opened, _) = click(location, links: true, opens: true)
            #expect(opened.isEmpty, "\(location.runtime) \(location.entry)")
        }
    }

    /// No AppleScript and nothing that needs Accessibility access anywhere in the product.
    @Test func noAutomationInterfaces() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 10)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for word in ["NSAppleScript", "osascript", "AXUIElement"] { #expect(!text.contains(word), "\(file.lastPathComponent)") }
        }
    }
}
