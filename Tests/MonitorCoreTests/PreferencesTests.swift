import Foundation
import Testing
@testable import MonitorCore

/// AC14: the reminder interval, muting, the sound setting, the 「近期已处理」 retention and 「清空」, launch at
/// login through an injected login item, and settings kept across restarts.
@Suite struct PreferencesTests {
    /// A turn that ran 12 s and was seen to complete at `clock.now`: one entry in 「等你处理」.
    private func enterOne(_ engine: MonitorEngine, _ clock: inout TestClock, id: String = "a") {
        let start = clock.now
        engine.feed([session(id, .running, turnStart: start, status: start)], at: clock)
        clock.advance(12)
        engine.feed([session(id, .completed, turnStart: start, status: clock.now)], at: clock)
    }

    private func settings(_ change: (inout Preferences) -> Void) -> Preferences {
        var preferences = Preferences.default
        change(&preferences)
        return preferences
    }

    // MARK: - Reminder interval

    @Test func defaultRemindersAreAtFifteenAndFortyFiveMinutes() {
        #expect(Preferences.default.reminderOffsets == [15 * 60, 45 * 60])
        #expect(MonitorEngine.reminderOffsets == [15 * 60, 45 * 60])
    }

    @Test func aChangedIntervalTriggersAtTheNewInterval() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        engine.setPreferences(settings { $0.reminderIntervalMinutes = 5 }, now: clock.now)
        enterOne(engine, &clock)
        let entered = clock.now
        clock.now = entered.addingTimeInterval(5 * 60 - 1)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 0, "4:59 after entering")
        clock.now = entered.addingTimeInterval(5 * 60)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 1, "the first reminder at 5 minutes")
        clock.now = entered.addingTimeInterval(15 * 60)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 2, "the second at three times the interval")
        clock.now = entered.addingTimeInterval(3 * 3600)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 2, "never more than two")
        #expect(notes.requests.filter { $0.kind == .reminder }.map(\.reminder) == [1, 2])
    }

    @Test func aNewIntervalAppliesToEntriesAlreadyWaitingWithoutCatchingUp() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        enterOne(engine, &clock)
        let entered = clock.now
        clock.now = entered.addingTimeInterval(6 * 60)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 0, "the default first reminder is at 15 minutes")
        engine.setPreferences(settings { $0.reminderIntervalMinutes = 5 }, now: clock.now)
        #expect(notes.reminders == 0, "the 5 minute reminder the change put in the past is passed over")
        clock.now = entered.addingTimeInterval(15 * 60)
        engine.tick(now: clock.now)
        #expect(notes.requests.filter { $0.kind == .reminder }.map(\.reminder) == [2], "the next one at 15 minutes")
    }

    @Test func turningRemindersBackOnDoesNotSendAPileOfThem() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        engine.setPreferences(settings { $0.reminderIntervalMinutes = nil }, now: clock.now)
        let start = clock.now
        let ids = (1...5).map { "s\($0)" }
        engine.feed(ids.map { session($0, .running, turnStart: start, status: start) }, at: clock)
        clock.advance(12)
        engine.feed(ids.map { session($0, .completed, turnStart: start, status: clock.now) }, at: clock)
        #expect(engine.snapshot.attention.count == 5)
        clock.advance(40 * 60)
        engine.setPreferences(settings { $0.reminderIntervalMinutes = 5 }, now: clock.now)
        #expect(notes.reminders == 0, "both new reminders are already past for every entry")
        clock.advance(3600)
        engine.tick(now: clock.now)
        #expect(notes.reminders == 0, "and none is owed later")
    }

    @Test func remindersOffSendsOnlyTheFirstNotification() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        engine.setPreferences(settings { $0.reminderIntervalMinutes = nil }, now: clock.now)
        enterOne(engine, &clock)
        clock.advance(5 * 3600)
        engine.tick(now: clock.now)
        #expect(notes.firsts == 1)
        #expect(notes.reminders == 0)
        #expect(engine.snapshot.attention.count == 1, "the entry stays")
    }

    // MARK: - Mute

    @Test func mutedSendsNothingButTheCountIsUnchanged() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, notes) = makeEngine(store: store)
        engine.setPreferences(settings { $0.mutedUntil = clock.now.addingTimeInterval(30 * 60) }, now: clock.now)
        enterOne(engine, &clock)
        #expect(notes.requests.isEmpty, "no first notification while muted")
        #expect(engine.snapshot.attention.count == 1)
        #expect(MenuBarState(snapshot: engine.snapshot) == .attention(1))
        #expect(engine.snapshot.attention.first?.lastNotifiedAt == nil, "not notified")
        let entered = clock.now
        clock.now = entered.addingTimeInterval(15 * 60)
        engine.tick(now: clock.now)
        #expect(notes.requests.isEmpty, "the 15 minute reminder comes due while muted")
        #expect(engine.snapshot.attention.count == 1)
        clock.now = entered.addingTimeInterval(31 * 60)
        engine.tick(now: clock.now)
        #expect(notes.requests.isEmpty, "a reminder skipped while muted is not sent when the mute ends")
        clock.now = entered.addingTimeInterval(45 * 60)
        engine.tick(now: clock.now)
        #expect(notes.requests.map(\.reminder) == [2], "the 45 minute reminder, after the mute")
        #expect(store.loadNotifications().count == 1, "nothing was logged while muted")
    }

    @Test func unmutingBringsNotificationsBack() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        let muted = settings { $0.mutedUntil = clock.now.addingTimeInterval(3600) }
        engine.setPreferences(muted, now: clock.now)
        enterOne(engine, &clock, id: "a")
        let silent = engine.snapshot.attention.map(\.id)
        var unmuted = muted
        unmuted.mutedUntil = nil
        engine.setPreferences(unmuted, now: clock.now)
        enterOne(engine, &clock, id: "b")
        #expect(notes.firsts == 1, "only the entry after the mute was lifted")
        #expect(silent.count == 1)
        #expect(notes.requests.first.map { !silent.contains($0.entryID) } == true)
    }

    // MARK: - Sound

    @Test func theSoundSettingReachesEveryRequest() {
        var clock = TestClock()
        let (engine, notes) = makeEngine()
        engine.setPreferences(settings { $0.sound = false }, now: clock.now)
        enterOne(engine, &clock)
        clock.advance(15 * 60)
        engine.tick(now: clock.now)
        #expect(notes.requests.count == 2)
        #expect(notes.requests.allSatisfy { !$0.sound })
    }

    // MARK: - 「近期已处理」

    @Test func handledEntriesAreDroppedAfterTheRetention() throws {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        enterOne(engine, &clock)
        let id = try #require(engine.snapshot.attention.first?.id)
        engine.markHandled(id: id, now: clock.now)
        clock.advance(2 * 3600)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.count == 1, "the default keeps a day")
        engine.setPreferences(settings { $0.handledRetentionHours = 1 }, now: clock.now)
        #expect(engine.snapshot.handled.isEmpty, "a shorter retention applies at once")
    }

    @Test func handledEntriesStayWithinTheRetention() throws {
        var clock = TestClock()
        let (engine, _) = makeEngine()
        engine.setPreferences(settings { $0.handledRetentionHours = 1 }, now: clock.now)
        enterOne(engine, &clock)
        let id = try #require(engine.snapshot.attention.first?.id)
        engine.markHandled(id: id, now: clock.now)
        clock.advance(59 * 60)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.count == 1)
        clock.advance(2 * 60)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty)
    }

    @Test func clearEmptiesHandledAndKeepsWhatIsWaiting() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        let start = clock.now
        engine.feed(["a", "b"].map { session($0, .running, turnStart: start, status: start) }, at: clock)
        clock.advance(12)
        engine.feed(["a", "b"].map { session($0, .completed, turnStart: start, status: clock.now) }, at: clock)
        #expect(engine.snapshot.attention.count == 2)
        let first = try #require(engine.snapshot.attention.first?.id)
        engine.markHandled(id: first, now: clock.now)
        #expect(engine.snapshot.handled.count == 1)
        engine.clearHandled(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty)
        #expect(engine.snapshot.attention.count == 1)
        let (restarted, _) = makeEngine(store: store)
        #expect(restarted.snapshot.handled.isEmpty, "still cleared after a restart")
        #expect(restarted.snapshot.attention.count == 1)
        clock.advance(60)
        let second = try #require(restarted.snapshot.attention.first?.id)
        restarted.markHandled(id: second, now: clock.now)
        #expect(restarted.snapshot.handled.map(\.id) == [second], "handled after the clear shows again")
    }

    /// A waiting prompt entered 「等你处理」 at `start + 3 s` and is still shown.
    private func waitingPrompt(_ clock: TestClock, start: Date) -> SessionObservation {
        session("w", .waiting, turnStart: start, status: start.addingTimeInterval(3))
    }

    private func enterWaiting(_ engine: MonitorEngine, _ clock: inout TestClock) -> Date {
        let start = clock.now
        engine.feed([session("w", .running, turnStart: start, status: start)], at: clock)
        clock.advance(13)
        engine.feed([waitingPrompt(clock, start: start)], at: clock)
        return start
    }

    @Test func aClearedPromptDoesNotComeBackAfterARestart() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, notes) = makeEngine(store: store)
        let start = enterWaiting(engine, &clock)
        #expect(notes.firsts == 1)
        engine.markHandled(id: try #require(engine.snapshot.attention.first?.id), now: clock.now)
        engine.clearHandled(now: clock.now)
        // The app restarts while the session still shows the same prompt.
        clock.advance(30)
        let (restarted, again) = makeEngine(store: store)
        restarted.feed([waitingPrompt(clock, start: start)], at: clock)
        #expect(restarted.snapshot.attention.isEmpty, "the handled prompt does not enter again")
        #expect(again.requests.isEmpty)
    }

    @Test func aPromptHiddenByAShortRetentionDoesNotComeBackAfterARestart() throws {
        var clock = TestClock()
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        engine.setPreferences(settings { $0.handledRetentionHours = 1 }, now: clock.now)
        let start = enterWaiting(engine, &clock)
        engine.markHandled(id: try #require(engine.snapshot.attention.first?.id), now: clock.now)
        clock.advance(2 * 3600)
        engine.tick(now: clock.now)
        #expect(engine.snapshot.handled.isEmpty, "hidden after the retention")
        let (restarted, again) = makeEngine(store: store)
        restarted.feed([waitingPrompt(clock, start: start)], at: clock)
        #expect(restarted.snapshot.attention.isEmpty)
        #expect(again.requests.isEmpty)
    }

    // MARK: - Saved settings

    @Test func settingsAreSavedAndReadAfterARestart() {
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        let chosen = Preferences(reminderIntervalMinutes: nil, mutedUntil: Date(timeIntervalSince1970: 1_800_000_900.5),
                                 sound: false, privacyMode: true, handledRetentionHours: 168, experimentalSessionLinks: true)
        engine.setPreferences(chosen)
        let (restarted, _) = makeEngine(store: store)
        #expect(restarted.preferences == chosen)
        #expect(restarted.preferences.reminderOffsets.isEmpty, "reminders stay off: null is not read as a missing key")
    }

    @Test func missingOrUnreadableSettingsUseTheDefaults() throws {
        let store = temporaryStore()
        #expect(store.loadPreferences() == .default)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data(#"{"sound": false}"#.utf8).write(to: store.preferencesURL)
        var expected = Preferences.default
        expected.sound = false
        #expect(store.loadPreferences() == expected, "keys a file lacks take their default")
        #expect(store.loadPreferences().experimentalSessionLinks == false, "a file from before PLAN v3 keeps the link off")
        try Data("not json".utf8).write(to: store.preferencesURL)
        #expect(store.loadPreferences() == .default)
    }

    @Test func valuesTheSettingsPageDoesNotOfferTakeTheDefault() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data(#"{"reminderIntervalMinutes": 9223372036854775807, "handledRetentionHours": 0, "sound": false}"#.utf8)
            .write(to: store.preferencesURL)
        let loaded = store.loadPreferences()
        #expect(loaded.reminderIntervalMinutes == 15)
        #expect(loaded.handledRetentionHours == 24)
        #expect(loaded.sound == false, "valid keys are kept")
        #expect(loaded.reminderOffsets == [15 * 60, 45 * 60])
    }

    // MARK: - Panel height

    @Test func aDraggedPanelHeightIsKeptAcrossARestart() {
        let store = temporaryStore()
        let (engine, _) = makeEngine(store: store)
        engine.setPreferences(settings { $0.panelHeight = 712.5 })
        let (restarted, _) = makeEngine(store: store)
        #expect(restarted.preferences.panelHeight == 712.5)
    }

    @Test func aPanelThatWasNeverDraggedHasNoHeight() throws {
        let store = temporaryStore()
        #expect(Preferences.default.panelHeight == nil)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data(#"{"sound": false}"#.utf8).write(to: store.preferencesURL)
        #expect(store.loadPreferences().panelHeight == nil, "a file from before the drag handle")
        let saved = try String(decoding: JSONEncoder().encode(Preferences.default), as: UTF8.self)
        #expect(!saved.contains("panelHeight"), "nothing is written until the panel is dragged")
    }

    @Test func aPanelHeightOfAnotherTypeIsDroppedAndTheRestKept() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data(#"{"panelHeight": "tall", "sound": false}"#.utf8).write(to: store.preferencesURL)
        let loaded = store.loadPreferences()
        #expect(loaded.panelHeight == nil)
        #expect(loaded.sound == false)
    }

    @Test func thePanelHeightStaysBetweenTheMinimumAndTheScreen() {
        #expect(Preferences.clampedPanelHeight(300, maxHeight: 900) == Preferences.panelMinHeight)
        #expect(Preferences.clampedPanelHeight(650, maxHeight: 900) == 650)
        #expect(Preferences.clampedPanelHeight(1200, maxHeight: 900) == 900, "a height from a taller screen fits this one")
        #expect(Preferences.clampedPanelHeight(600, maxHeight: 380) == Preferences.panelMinHeight,
                "a screen shorter than the minimum still gets the minimum")
    }

    // MARK: - Launch at login (injected; no real login item is registered)

    final class FakeLoginItem: LoginItemControlling {
        var status: LoginItemStatus
        var calls: [String] = []
        var failure: Error?
        var registeredStatus = LoginItemStatus.enabled

        init(_ status: LoginItemStatus) { self.status = status }

        func register() throws {
            calls.append("register")
            if let failure { throw failure }
            status = registeredStatus
        }

        func unregister() throws {
            calls.append("unregister")
            if let failure { throw failure }
            status = .disabled
        }
    }

    struct Refused: LocalizedError {
        var errorDescription: String? { "Operation not permitted" }
    }

    @Test func launchAtLoginRegistersAndUnregistersOnce() {
        let item = FakeLoginItem(.disabled)
        #expect(LaunchAtLogin.set(true, using: item).status == .enabled)
        #expect(LaunchAtLogin.set(true, using: item).status == .enabled)
        #expect(item.calls == ["register"], "already on: nothing to do")
        #expect(LaunchAtLogin.set(false, using: item).status == .disabled)
        #expect(item.calls == ["register", "unregister"])
    }

    @Test func launchAtLoginThatNeedsApprovalCountsAsOn() {
        let item = FakeLoginItem(.disabled)
        item.registeredStatus = .requiresApproval
        #expect(LaunchAtLogin.set(true, using: item).status == .requiresApproval)
        #expect(LaunchAtLogin.set(true, using: item).status == .requiresApproval)
        #expect(item.calls == ["register"])
    }

    @Test func aFailedRegistrationLeavesItOffWithTheMessage() {
        let item = FakeLoginItem(.disabled)
        item.failure = Refused()
        let result = LaunchAtLogin.set(true, using: item)
        #expect(result.status == .disabled)
        #expect(result.error == "Operation not permitted")
    }

    @Test func launchAtLoginIsNotTriedWhereItIsUnavailable() {
        let item = FakeLoginItem(.unavailable)
        #expect(LaunchAtLogin.set(true, using: item).status == .unavailable)
        #expect(item.calls.isEmpty)
    }
}
