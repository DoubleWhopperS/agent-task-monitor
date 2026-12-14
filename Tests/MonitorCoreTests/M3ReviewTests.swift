import Foundation
import Testing
@testable import MonitorCore

/// Regressions from the M3 review: reminders that came due while muted, what `atm-probe dump-state` lists
/// as handled, which app a click goes back to, cards whose session the monitor no longer has in memory, and
/// clicks on 「正在运行」 cards. Synthetic data only; nothing touches a real app, process or clipboard.
@Suite struct M3ReviewTests {
    private func settings(_ change: (inout Preferences) -> Void) -> Preferences {
        var preferences = Preferences.default
        change(&preferences)
        return preferences
    }

    /// A 12 s turn of Claude Code session `id`, seen to complete at `clock.now`.
    private func enterOne(_ engine: MonitorEngine, _ clock: inout TestClock, id: String = "a") -> SessionObservation {
        let start = clock.now
        engine.feed([session(id, .running, turnStart: start, status: start)], at: clock)
        clock.advance(12)
        let done = session(id, .completed, turnStart: start, status: clock.now)
        engine.feed([done], at: clock)
        return done
    }

    // MARK: - Muted reminders and a late first poll

    @Test(arguments: [true, false])
    func aReminderDueWhileMutedIsNotSentWhenTheFirstPollIsAfterTheMute(restart: Bool) {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, notes) = makeEngine(store: store)
        let done = enterOne(engine, &clock)
        let entered = clock.now
        #expect(notes.firsts == 1)
        clock.now = entered.addingTimeInterval(60)
        engine.setPreferences(settings { $0.mutedUntil = clock.now.addingTimeInterval(30 * 60) }, now: clock.now)
        // No poll until minute 32 (the Mac asleep, or the app quit and started again).
        clock.now = entered.addingTimeInterval(32 * 60)
        let (polled, after) = restart ? makeEngine(store: store) : (engine, notes)
        let before = after.requests.count
        polled.feed([done], at: clock)
        #expect(after.requests.count == before, "the 15 minute reminder came due while muted")
        #expect(polled.snapshot.attention.count == 1, "the entry still waits")
        clock.now = entered.addingTimeInterval(45 * 60)
        polled.feed([done], at: clock)
        #expect(after.requests.dropFirst(before).map(\.reminder) == [2], "the one due after the mute is sent")
    }

    @Test func aReminderDueAfterTheMuteIsSentWhenBothArePast() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let done = enterOne(engine, &clock)
        let entered = clock.now
        engine.setPreferences(settings { $0.mutedUntil = entered.addingTimeInterval(31 * 60) }, now: entered.addingTimeInterval(60))
        // Asleep from minute 1 to minute 50: the 15 minute reminder was muted, the 45 minute one was not.
        clock.now = entered.addingTimeInterval(50 * 60)
        engine.feed([done], at: clock)
        #expect(notes.requests.filter { $0.kind == .reminder }.map(\.reminder) == [2])
    }

    @Test func pollingThroughTheMuteSendsTheSameAsSleepingThroughIt() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let done = enterOne(engine, &clock)
        let entered = clock.now
        engine.setPreferences(settings { $0.mutedUntil = entered.addingTimeInterval(31 * 60) }, now: entered.addingTimeInterval(60))
        clock.now = entered.addingTimeInterval(16 * 60)
        engine.feed([done], at: clock)
        clock.now = entered.addingTimeInterval(32 * 60)
        engine.feed([done], at: clock)
        #expect(notes.reminders == 0)
    }

    /// R7b: the interval can change, but one entry gets at most two reminders, also across a restart.
    @Test(arguments: [false, true])
    func aChangedIntervalNeverGivesAnEntryMoreThanTwoReminders(restart: Bool) {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, notes) = makeEngine(store: store)
        let done = enterOne(engine, &clock)
        let entered = clock.now
        clock.now = entered.addingTimeInterval(16 * 60)
        engine.feed([done], at: clock)
        #expect(notes.requests.filter { $0.kind == .reminder }.map(\.reminder) == [1], "the 15 minute reminder")
        clock.now = entered.addingTimeInterval(17 * 60)
        engine.setPreferences(settings { $0.reminderIntervalMinutes = 60 }, now: clock.now)
        let (polled, after) = restart ? makeEngine(store: store) : (engine, notes)
        for minute in [61, 181, 600, 2000] {
            clock.now = entered.addingTimeInterval(TimeInterval(minute) * 60)
            polled.feed([done], at: clock)
            #expect(polled.snapshot.attention.count == 1)
        }
        // Without a restart `after` also holds the 15 minute reminder; after one, that is in the old engine's.
        let sent = after.reminders + (restart ? 1 : 0)
        #expect(sent == 2, "two in all: the 15 minute one, then the new schedule's second at 180 minutes")
        #expect(after.requests.last.map { $0.at.timeIntervalSince(entered) } == TimeInterval(181 * 60))
        #expect(store.loadLedger().first?.remindersSent == 2)
    }

    @Test func switchingIntervalsBackAndForthStillStopsAtTwo() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let done = enterOne(engine, &clock)
        let entered = clock.now
        for (minute, interval) in [(6, 5), (20, 60), (21, 5), (70, 30), (71, 10)] {
            clock.now = entered.addingTimeInterval(TimeInterval(minute) * 60)
            engine.feed([done], at: clock)
            engine.setPreferences(settings { $0.reminderIntervalMinutes = interval }, now: clock.now)
        }
        clock.now = entered.addingTimeInterval(24 * 3600)
        engine.feed([done], at: clock)
        #expect(notes.reminders <= 2)
    }

    // MARK: - dump-state lists what 「近期已处理」 shows

    private func dumpedHandled(_ store: StateStore, now: Date) -> [AttentionEntry] {
        AttentionLedger.shownHandled(store.loadLedger(), clearedAt: store.loadLedgerClearedAt(), now: now,
                                     retention: store.loadPreferences().handledRetention)
    }

    @Test func theSavedStateListsNoClearedEntry() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        _ = enterOne(engine, &clock)
        engine.markHandled(id: try #require(engine.snapshot.attention.first?.id), now: clock.now)
        #expect(dumpedHandled(store, now: clock.now).count == 1)
        engine.clearHandled(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty)
        #expect(dumpedHandled(store, now: clock.now).isEmpty, "the same as the panel")
        #expect(store.loadLedger().count == 1, "the ledger keeps it against duplicates")
    }

    @Test func theSavedStateFollowsTheRetention() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        engine.setPreferences(settings { $0.handledRetentionHours = 1 }, now: clock.now)
        _ = enterOne(engine, &clock)
        engine.markHandled(id: try #require(engine.snapshot.attention.first?.id), now: clock.now)
        clock.advance(2 * 3600)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty)
        #expect(dumpedHandled(store, now: clock.now).map(\.id) == engine.snapshot.handled.map(\.id))
    }

    // MARK: - Which app a click goes back to

    static let apps = [Int32(100): HostApplication(pid: 100, name: "Terminal"), 600: HostApplication(pid: 600, name: "Editor")]

    /// Codex session A (pid 4242, under Terminal) runs a 19 s turn and completes; returns its entry id.
    private func completeCodexTurn(_ codex: SyntheticCodex, _ engine: MonitorEngine, _ clock: SharedClock) throws -> String {
        try codex.event("task_started", at: 1)
        clock.now = syntheticBase.addingTimeInterval(2)
        engine.poll(now: clock.now)
        try codex.event("task_complete", at: 20)
        clock.now = syntheticBase.addingTimeInterval(21)
        engine.poll(now: clock.now)
        return try #require(engine.snapshot.attention.first?.id)
    }

    @Test func aSessionStartedLaterInTheSameFolderIsNotTheHost() throws {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let (engine, _) = makeEngine([codex.probe(clock)])
        let id = try completeCodexTurn(codex, engine, clock)
        // Session B starts in the same folder from an editor, after A completed.
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: SyntheticCodex.cwd,
                                                     startedAt: syntheticBase.addingTimeInterval(60)))
        clock.now = syntheticBase.addingTimeInterval(70)
        engine.poll(now: clock.now)
        let target = try #require(engine.openCard(id: id, now: clock.now))
        let location = try #require(target.location)
        let tree = JumpBackTests.ProcessTree(alive: [4242, 5000], records: codex.processes.records,
                                             parents: [4242: 200, 200: 100, 5000: 610, 610: 600])
        #expect(HostLocator(processes: tree, application: { Self.apps[$0] }).locate(location)?.name == "Terminal")
        #expect(engine.snapshot.handled.map(\.handledBy) == [.openedCard])
    }

    @Test func whenTheSessionsProcessCannotBeToldApartItsPlaceIsCopied() throws {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let (engine, _) = makeEngine([codex.probe(clock)])
        // Another codex in the same folder, started before A's turn, under an editor.
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: SyntheticCodex.cwd,
                                                     startedAt: syntheticBase.addingTimeInterval(-30)))
        let id = try completeCodexTurn(codex, engine, clock)
        let target = try #require(engine.openCard(id: id, now: clock.now))
        let location = try #require(target.location)
        let split = JumpBackTests.ProcessTree(alive: [4242, 5000], records: codex.processes.records,
                                              parents: [4242: 200, 200: 100, 5000: 610, 610: 600])
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: location, project: target.project,
                                       locate: HostLocator(processes: split, application: { Self.apps[$0] }).locate,
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.activated.isEmpty, "neither app is brought forward")
        #expect(desk.clipboard == "\(SyntheticCodex.cwd)\n\(uuid(901))")
        // Both in the same terminal app: that app is the host either way.
        let shared = JumpBackTests.ProcessTree(alive: [4242, 5000], records: codex.processes.records,
                                               parents: [4242: 200, 200: 100, 5000: 210, 210: 100])
        #expect(HostLocator(processes: shared, application: { Self.apps[$0] }).locate(location)?.name == "Terminal")
    }

    /// Writes another session's rollout in `codex`'s folder: `session_meta` at `start`, then `events`.
    private func otherRollout(_ codex: SyntheticCodex, id: Int, start: TimeInterval, events: [(String, TimeInterval)],
                              cwd: String = SyntheticCodex.cwd) throws {
        let line = { (seconds: TimeInterval, type: String, payload: String) in
            "{\"timestamp\":\"\(SyntheticCodex.stamp(seconds))\",\"type\":\"\(type)\",\"payload\":\(payload)}\n"
        }
        var text = line(start, "session_meta", "{\"id\":\"\(uuid(id))\",\"timestamp\":\"\(SyntheticCodex.stamp(start))\","
                        + "\"cwd\":\"\(cwd)\",\"originator\":\"codex_cli_rs\",\"source\":\"cli\"}")
        for (type, seconds) in events { text += line(seconds, "event_msg", "{\"type\":\"\(type)\"}") }
        try Data(text.utf8).write(to: codex.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T09-58-00-\(uuid(id)).jsonl"))
    }

    /// B runs in an editor (pid 5000) and started first; A (pid 4242, Terminal) completes, then its CLI exits.
    @Test(arguments: [false, true])
    func whenTheSessionsOwnProcessHasExitedAnotherSessionsAppIsNotUsed(restart: Bool) throws {
        let codex = try SyntheticCodex()
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: SyntheticCodex.cwd,
                                                     startedAt: syntheticBase.addingTimeInterval(-120)))
        try otherRollout(codex, id: 902, start: -110, events: [("task_started", -100)])
        let clock = SharedClock(syntheticBase)
        let store = temporaryStore()
        var engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        let id = try completeCodexTurn(codex, engine, clock)
        codex.processes.records.removeAll { $0.pid == 4242 }
        clock.now = syntheticBase.addingTimeInterval(40)
        if restart { engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store) }
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.map(\.id) == [id])
        let target = try #require(engine.openCard(id: id, now: clock.now))
        let location = try #require(target.location)
        #expect(location.otherSessionsInFolder.count == 1, "B")
        let tree = JumpBackTests.ProcessTree(alive: [5000], records: codex.processes.records, parents: [5000: 610, 610: 600])
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: location, project: target.project,
                                       locate: HostLocator(processes: tree, application: { Self.apps[$0] }).locate,
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.activated.isEmpty, "B's editor is not brought forward")
        #expect(desk.clipboard == "\(SyntheticCodex.cwd)\n\(uuid(901))")
        #expect(engine.snapshot.handled.map(\.handledBy) == [.openedCard])
    }

    /// Sets the modification time of session `id`'s rollout written by `otherRollout`.
    private func setRolloutModified(_ codex: SyntheticCodex, id: Int, _ date: Date) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: codex.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T09-58-00-\(uuid(id)).jsonl").path)
    }

    /// B started first, in an editor (pid 5000), and has been idle long enough that its rollout is just past
    /// the 48 hour read window, or just inside it; its CLI still runs. A (pid 4242, Terminal) completes in the
    /// same folder, then its CLI exits.
    @Test(arguments: [(false, 49.0), (true, 49.0), (false, 47.0), (true, 47.0)])
    func anIdleSessionBeyondTheReadWindowStillHoldsItsProcess(restart: Bool, idleHours: Double) throws {
        let codex = try SyntheticCodex()
        let hours = { (h: Double) in syntheticBase.addingTimeInterval(-h * 3600) }
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: SyntheticCodex.cwd,
                                                     startedAt: hours(idleHours + 1)))
        try otherRollout(codex, id: 902, start: -(idleHours + 0.9) * 3600,
                         events: [("task_started", -(idleHours + 0.8) * 3600), ("task_complete", -idleHours * 3600)])
        try setRolloutModified(codex, id: 902, hours(idleHours))
        let clock = SharedClock(syntheticBase)
        let store = temporaryStore()
        var engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        let id = try completeCodexTurn(codex, engine, clock)
        codex.processes.records.removeAll { $0.pid == 4242 }
        clock.now = syntheticBase.addingTimeInterval(40)
        if restart { engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store) }
        engine.poll(now: clock.now)
        #expect(engine.snapshot.attention.map(\.id) == [id])
        let target = try #require(engine.openCard(id: id, now: clock.now))
        let location = try #require(target.location)
        #expect(location.otherSessionsInFolder == [hours(idleHours)], "B, read or not")
        let tree = JumpBackTests.ProcessTree(alive: [5000], records: codex.processes.records, parents: [5000: 610, 610: 600])
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: location, project: target.project,
                                       locate: HostLocator(processes: tree, application: { Self.apps[$0] }).locate,
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.activated.isEmpty, "B's editor is not brought forward")
        #expect(desk.clipboard == "\(SyntheticCodex.cwd)\n\(uuid(901))")
        #expect(engine.snapshot.handled.map(\.handledBy) == [.openedCard])
    }

    /// B (editor, started first) recorded the folder through a symbolic link with another name; A (Terminal)
    /// recorded the real path, completes, then its CLI exits. B's rollout is inside or past the read window.
    @Test(arguments: [(false, 47.0), (true, 47.0), (false, 49.0), (true, 49.0)])
    func aFolderOpenedThroughADifferentlyNamedLinkIsTheSameFolder(restart: Bool, idleHours: Double) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("atm-link-\(UUID().uuidString)")
        let real = base.appendingPathComponent("project")
        let link = base.appendingPathComponent("shortcut")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let codex = try SyntheticCodex(cwd: real.path)
        let hours = { (h: Double) in syntheticBase.addingTimeInterval(-h * 3600) }
        // The kernel reports a process's resolved working directory.
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: canonicalPath(real.path),
                                                     startedAt: hours(idleHours + 1)))
        try otherRollout(codex, id: 902, start: -(idleHours + 0.9) * 3600,
                         events: [("task_started", -(idleHours + 0.8) * 3600), ("task_complete", -idleHours * 3600)],
                         cwd: link.path)
        try setRolloutModified(codex, id: 902, hours(idleHours))
        let clock = SharedClock(syntheticBase)
        let store = temporaryStore()
        var engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        let id = try completeCodexTurn(codex, engine, clock)
        codex.processes.records.removeAll { $0.pid == 4242 }
        clock.now = syntheticBase.addingTimeInterval(40)
        if restart { engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store) }
        engine.poll(now: clock.now)
        let target = try #require(engine.openCard(id: id, now: clock.now))
        let location = try #require(target.location)
        #expect(location.otherSessionsInFolder == [hours(idleHours)], "B, recorded through the link")
        let tree = JumpBackTests.ProcessTree(alive: [5000], records: codex.processes.records, parents: [5000: 610, 610: 600])
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: location, project: target.project,
                                       locate: HostLocator(processes: tree, application: { Self.apps[$0] }).locate,
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.activated.isEmpty, "B's editor is not brought forward")
        #expect(desk.clipboard == "\(real.path)\n\(uuid(901))")
        #expect(engine.snapshot.handled.map(\.handledBy) == [.openedCard])
    }

    /// Claude Code sessions come only from the poll: B was opened through a link with another name, A's
    /// recorded process is gone from the process table (its registry file not yet removed).
    @Test func thePollGroupsSessionsByTheResolvedFolder() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("atm-link-\(UUID().uuidString)")
        let real = base.appendingPathComponent("project")
        let link = base.appendingPathComponent("shortcut")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let observe = { (id: String, cwd: String, pid: Int32, state: SessionState, start: Date, status: Date) in
            SessionObservation(runtime: .claudeCode, entry: .cli, entryRaw: "cli", sessionID: id, cwd: cwd, state: state,
                               rawStatus: state.rawValue, processAlive: true, startedAt: nil, statusUpdatedAt: status,
                               lastUserInputAt: nil, parentSessionID: nil, isSubagent: false, turnStartedAt: start, pid: pid)
        }
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let start = clock.now
        let b = observe("b", link.path, 310, .running, start, start)
        engine.feed([observe("a", real.path, 300, .running, start, start), b], at: clock)
        clock.advance(12)
        engine.feed([observe("a", real.path, 300, .completed, start, clock.now), b], at: clock)
        let id = try #require(engine.snapshot.attention.first?.id)
        let location = try #require(engine.openCard(id: id, now: clock.now)?.location)
        #expect(location.otherSessionsInFolder.count == 1, "B, opened through the link")
        let tree = JumpBackTests.ProcessTree(alive: [310], records: [ProcessRecord(pid: 310, name: "claude", cwd: canonicalPath(real.path))],
                                             parents: [310: 610, 610: 600])
        #expect(HostLocator(processes: tree, application: { Self.apps[$0] }).locate(location) == nil,
                "the only claude left is B's: not A's host")
    }

    /// An old session in the folder whose last write predates every CLI running there has ended: it does not
    /// keep A's own Terminal process from being used.
    @Test func aSessionOlderThanEveryRunningProcessDoesNotCount() throws {
        let codex = try SyntheticCodex()
        try otherRollout(codex, id: 902, start: -73 * 3600, events: [("task_complete", -72 * 3600)])
        try setRolloutModified(codex, id: 902, syntheticBase.addingTimeInterval(-72 * 3600))
        let clock = SharedClock(syntheticBase)
        let (engine, _) = makeEngine([codex.probe(clock)])
        let id = try completeCodexTurn(codex, engine, clock)
        let location = try #require(engine.openCard(id: id, now: clock.now)?.location)
        #expect(location.otherSessionsInFolder.isEmpty)
        let tree = JumpBackTests.ProcessTree(alive: [4242], records: codex.processes.records, parents: [4242: 200, 200: 100])
        #expect(HostLocator(processes: tree, application: { Self.apps[$0] }).locate(location)?.name == "Terminal")
    }

    @Test func theFolderSessionsComeOnlyFromTheCodexSourceAndItsFolder() throws {
        let codex = try SyntheticCodex()
        let probe = codex.probe(SharedClock(syntheticBase))
        #expect(probe.sessions(.codex, inFolder: SyntheticCodex.cwd).keys.sorted() == [sessionKey(runtime: .codex, sessionID: uuid(901))])
        #expect(probe.sessions(.claudeCode, inFolder: SyntheticCodex.cwd).isEmpty)
        #expect(probe.sessions(.codex, inFolder: "/work/elsewhere").isEmpty, "no codex runs there")
        codex.processes.records.removeAll()
        #expect(probe.sessions(.codex, inFolder: SyntheticCodex.cwd).isEmpty, "no codex runs in the folder")
    }

    /// A's CLI still runs; B starts later in the same folder from an editor, with its own process and rollout.
    @Test func anotherSessionWithItsOwnProcessDoesNotHideTheHost() throws {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let (engine, _) = makeEngine([codex.probe(clock)])
        let id = try completeCodexTurn(codex, engine, clock)
        codex.processes.records.append(ProcessRecord(pid: 5000, name: "codex", cwd: SyntheticCodex.cwd,
                                                     startedAt: syntheticBase.addingTimeInterval(60)))
        try otherRollout(codex, id: 902, start: 61, events: [("task_started", 62)])
        clock.now = syntheticBase.addingTimeInterval(70)
        engine.poll(now: clock.now)
        let location = try #require(engine.openCard(id: id, now: clock.now)?.location)
        #expect(location.otherSessionsInFolder.count == 1, "B")
        let tree = JumpBackTests.ProcessTree(alive: [4242, 5000], records: codex.processes.records,
                                             parents: [4242: 200, 200: 100, 5000: 610, 610: 600])
        #expect(HostLocator(processes: tree, application: { Self.apps[$0] }).locate(location)?.name == "Terminal",
                "B can only be the later process's, so A's is the Terminal one")
    }

    @Test func eachSessionNeedsAProcessOfItsOwn() {
        let at = { (seconds: TimeInterval) in syntheticBase.addingTimeInterval(seconds) }
        let early = ProcessRecord(pid: 1, name: "codex", cwd: "/w", startedAt: at(0))
        let late = ProcessRecord(pid: 2, name: "codex", cwd: "/w", startedAt: at(100))
        #expect(HostLocator.eachHasItsOwnProcess([at(10), at(200)], among: [early, late]))
        #expect(HostLocator.eachHasItsOwnProcess([at(200), at(10)], among: [late, early]), "order does not matter")
        #expect(!HostLocator.eachHasItsOwnProcess([at(10), at(20)], among: [early, late]), "both sessions predate the late one")
        #expect(!HostLocator.eachHasItsOwnProcess([at(10), at(200)], among: [early]))
        #expect(HostLocator.eachHasItsOwnProcess([nil], among: [late]), "no recorded activity: any process could")
    }

    // MARK: - A card whose session the monitor no longer has in memory

    @Test func anOldCardIsFoundAgainFromItsRollout() throws {
        let codex = try SyntheticCodex()
        let clock = SharedClock(syntheticBase)
        let store = temporaryStore()
        let engine = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        try codex.event("task_started", at: 1)
        clock.now = syntheticBase.addingTimeInterval(2)
        engine.poll(now: clock.now)
        try codex.event("task_complete", at: 20)
        try codex.setModified(syntheticBase.addingTimeInterval(20))
        clock.now = syntheticBase.addingTimeInterval(21)
        engine.poll(now: clock.now)
        let id = try #require(engine.snapshot.attention.first?.id)

        // The app restarts 49 hours later: the rollout is past the read window, the process still alive.
        clock.now = syntheticBase.addingTimeInterval(49 * 3600)
        let restarted = MonitorEngine(probes: ProbeSet(probes: [codex.probe(clock)]), store: store)
        restarted.poll(now: clock.now)
        restarted.poll(now: clock.now.addingTimeInterval(2))
        #expect(restarted.snapshot.attention.map(\.id) == [id], "the card is still there")
        let target = try #require(restarted.openCard(id: id, now: clock.now))
        let location = try #require(target.location, "found again from the rollout")
        #expect(location.sessionID == uuid(901))
        #expect(location.cwd == SyntheticCodex.cwd)
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: target.location, project: target.project, locate: { _ in nil },
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.clipboard == "\(SyntheticCodex.cwd)\n\(uuid(901))", "the folder and session id, not the project name")
        #expect(restarted.snapshot.handled.map(\.handledBy) == [.openedCard])
        // Its own process, started before the rollout's last write, is still found for activation.
        let tree = JumpBackTests.ProcessTree(alive: [4242], records: codex.processes.records, parents: [4242: 200, 200: 100])
        #expect(HostLocator(processes: tree, application: { Self.apps[$0] }).locate(location)?.name == "Terminal")
    }

    @Test func onlyTheCodexSourceIsAskedAndOnlyForTheMatchingRollout() throws {
        let first = try SyntheticCodex(id: 901)
        // A second rollout in the same directory tree, for another session.
        let other = first.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T11-00-00-\(uuid(902)).jsonl")
        try Data(("{\"timestamp\":\"\(SyntheticCodex.stamp(0))\",\"type\":\"session_meta\",\"payload\":"
            + "{\"id\":\"\(uuid(902))\",\"cwd\":\"/work/other\",\"originator\":\"codex_cli_rs\",\"source\":\"cli\"}}\n").utf8)
            .write(to: other)
        let probe = first.probe(SharedClock(syntheticBase))
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(902)))?.cwd == "/work/other")
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(901)))?.cwd == SyntheticCodex.cwd)
        #expect(probe.locate(.claudeCode, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(901))) == nil,
                "another runtime's card does not scan the rollouts")
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(903))) == nil)
        // A file whose name does not match its session_meta is not trusted.
        try FileManager.default.moveItem(at: other, to: first.root.appendingPathComponent("2026/01/15/rollout-2026-01-15T11-00-00-\(uuid(904)).jsonl"))
        #expect(probe.locate(.codex, sessionKey: sessionKey(runtime: .codex, sessionID: uuid(904))) == nil)
    }

    @Test func aSessionNoSourceKnowsStillCopiesTheProjectName() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        _ = enterOne(engine, &clock)
        let id = try #require(engine.snapshot.attention.first?.id)
        let restarted = MonitorEngine(probes: ProbeSet(probes: []), store: store)
        let target = try #require(restarted.openCard(id: id, now: clock.now))
        #expect(target.location == nil)
    }

    // MARK: - 「正在运行」 cards

    @Test func aRunningCardGoesBackToItsSessionAndKeepsRunning() throws {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let start = clock.now
        let running = session("r", .running, turnStart: start, status: start)
        engine.feed([running], at: clock)
        clock.advance(30)
        engine.feed([running], at: clock)
        let card = try #require(engine.snapshot.running.first)
        let target = try #require(engine.openCard(id: card.id, now: clock.now))
        #expect(target.location?.sessionID == "r")
        #expect(target.location?.cwd == "/work/demo-project")
        #expect(target.project == "demo-project")
        #expect(engine.snapshot.running.map(\.id) == [card.id], "still running")
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.isEmpty, "nothing is handled")
        #expect(engine.ledger.entries.isEmpty)
        #expect(notes.requests.isEmpty)
        let desk = JumpBackTests.Desk()
        let outcome = JumpBack.perform(location: target.location, project: target.project, locate: { _ in nil },
                                       activate: desk.activate, copy: desk.copy)
        #expect(outcome == .copied)
        #expect(desk.clipboard == "/work/demo-project\nr")
    }

    @Test func aRunningCardClickedAsItsSessionEntersTheListHandlesThatEntry() throws {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        let start = clock.now
        engine.feed([session("r", .running, turnStart: start, status: start)], at: clock)
        let runningID = try #require(engine.snapshot.running.first?.id)
        // The panel still shows the running card; the next poll sees the turn complete.
        clock.advance(12)
        engine.feed([session("r", .completed, turnStart: start, status: clock.now)], at: clock)
        #expect(engine.snapshot.running.isEmpty)
        let target = try #require(engine.openCard(id: runningID, now: clock.now))
        #expect(target.location?.sessionID == "r")
        #expect(engine.snapshot.attention.isEmpty)
        #expect(engine.snapshot.handled.map(\.handledBy) == [.openedCard])
    }

    @Test func aRunningCardOfAnUnknownIdIsNothing() {
        let (engine, _) = makeEngine()
        #expect(engine.openCard(id: "missing") == nil)
    }
}
