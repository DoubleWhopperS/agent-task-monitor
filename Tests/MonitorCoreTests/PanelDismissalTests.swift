import CoreGraphics
import Foundation
import Testing
@testable import MonitorCore

/// The panel closes on a click outside it and toggles on the menu bar item, decided from injected events and
/// screen coordinates (PRD P0). A 1440 × 900 screen: the menu bar item at the top, the panel hanging below it.
@Suite struct PanelDismissalTests {
    static let statusItem = CGRect(x: 1200, y: 876, width: 40, height: 24)
    static let panel = CGRect(x: 1040, y: 356, width: 360, height: 520)

    /// Applies `events` to a panel that starts `shown`, as the app does; returns each action and the end state.
    static func run(_ events: [PanelDismissal.Event], shown: Bool) -> (actions: [PanelDismissal.Action], shown: Bool) {
        var isShown = shown
        var actions: [PanelDismissal.Action] = []
        for event in events {
            let action = PanelDismissal.action(for: event, isShown: isShown, panel: isShown ? panel : nil, statusItem: statusItem)
            actions.append(action)
            if action == .open { isShown = true }
            if action == .close { isShown = false }
        }
        return (actions, isShown)
    }

    @Test(arguments: [
        CGPoint(x: 300, y: 400),   // another app's window
        CGPoint(x: 700, y: 40),    // the desktop
        CGPoint(x: 1150, y: 888),  // another menu bar item, next to this one
        CGPoint(x: 20, y: 888),    // the Apple menu
        CGPoint(x: 1039, y: 600),  // just left of the panel
    ])
    func aClickOutsideClosesThePanel(point: CGPoint) {
        let result = Self.run([.mouseDown(point)], shown: true)
        #expect(result.actions == [.close])
        #expect(!result.shown)
    }

    @Test(arguments: [
        CGPoint(x: 1100, y: 800),  // a card
        CGPoint(x: 1060, y: 850),  // the filter
        CGPoint(x: 1380, y: 370),  // the settings button at the bottom
        CGPoint(x: 1300, y: 600),  // a switch on the settings page
    ])
    func aClickInsideKeepsThePanelOpen(point: CGPoint) {
        let result = Self.run([.mouseDown(point)], shown: true)
        #expect(result.actions == [.none])
        #expect(result.shown)
    }

    @Test func theMenuBarItemTogglesThePanel() {
        #expect(Self.run([.statusItemPressed], shown: false).actions == [.open])
        #expect(Self.run([.statusItemPressed], shown: true).actions == [.close])
    }

    /// One click on the menu bar item while the panel is shown: the app's mouse-down monitor sees it first,
    /// then the item's action runs. The panel closes once and does not open again.
    @Test func clickingTheItemOfAnOpenPanelClosesItWithoutReopening() {
        let result = Self.run([.mouseDown(CGPoint(x: 1220, y: 888)), .statusItemPressed], shown: true)
        #expect(result.actions == [.none, .close])
        #expect(!result.shown)
    }

    /// A click elsewhere closes the panel; the next click on the item opens it again, once.
    @Test func afterAnOutsideClickTheItemOpensThePanelAgain() {
        let result = Self.run([.mouseDown(CGPoint(x: 300, y: 400)), .mouseDown(CGPoint(x: 1220, y: 888)), .statusItemPressed], shown: true)
        #expect(result.actions == [.close, .none, .open])
        #expect(result.shown)
    }

    @Test func eventsWhileThePanelIsClosedDoNothing() {
        let result = Self.run([.mouseDown(CGPoint(x: 300, y: 400)), .escape, .appResignedActive], shown: false)
        #expect(result.actions == [.none, .none, .none])
        #expect(!result.shown)
    }

    @Test func escapeAndLeavingTheAppCloseThePanel() {
        #expect(Self.run([.escape], shown: true).actions == [.close])
        #expect(Self.run([.appResignedActive], shown: true).actions == [.close])
    }

    /// The panel's window is not known yet (it is still being shown): only the menu bar item is spared.
    @Test func withoutThePanelFrameOnlyTheItemIsSpared() {
        #expect(PanelDismissal.action(for: .mouseDown(CGPoint(x: 1220, y: 888)), isShown: true, panel: nil, statusItem: Self.statusItem) == .none)
        #expect(PanelDismissal.action(for: .mouseDown(CGPoint(x: 1100, y: 800)), isShown: true, panel: nil, statusItem: Self.statusItem) == .close)
    }
}

/// The path from a monitor's event to the panel (PLAN v3 review of the panel fix): the event's own location
/// decides, never the pointer's position when the monitor runs, and a card click that hands the focus to the
/// session's app keeps the panel open.
@MainActor
@Suite struct PanelDismissalControllerTests {
    /// A panel that opens and closes as the controller says, with a clock.
    @MainActor final class Panel {
        var shown = true
        var actions: [PanelDismissal.Action] = []
        var time = Date(timeIntervalSince1970: 1_000_000)
        lazy var controller = PanelDismissalController(
            isShown: { self.shown },
            panelFrame: { self.shown ? PanelDismissalTests.panel : nil },
            statusItemFrame: { PanelDismissalTests.statusItem },
            now: { self.time },
            perform: { action in
                self.actions.append(action)
                if action == .open { self.shown = true }
                if action == .close { self.shown = false }
            })
    }

    @Test func aWindowlessEventIsInScreenCoordinatesAWindowsEventIsMovedByItsFrame() {
        #expect(PanelDismissalController.screenPoint(locationInWindow: CGPoint(x: 1039, y: 600), windowFrame: nil) == CGPoint(x: 1039, y: 600))
        #expect(PanelDismissalController.screenPoint(locationInWindow: CGPoint(x: 1, y: 244), windowFrame: PanelDismissalTests.panel)
                == CGPoint(x: 1041, y: 600))
    }

    /// A click just outside the panel in another app (no window here), whatever the pointer does afterwards.
    @Test func aClickJustOutsideClosesThePanel() {
        let panel = Panel()
        panel.controller.mouseDown(locationInWindow: CGPoint(x: 1039, y: 600), windowFrame: nil)
        #expect(panel.actions == [.close])
    }

    /// A click just inside the panel's edge (in the panel's window) keeps it open.
    @Test func aClickJustInsideKeepsThePanelOpen() {
        let panel = Panel()
        panel.controller.mouseDown(locationInWindow: CGPoint(x: 1, y: 244), windowFrame: PanelDismissalTests.panel)
        #expect(panel.actions.isEmpty)
        #expect(panel.shown)
    }

    /// One click on the menu bar item (in its window), then its action: closed once, not reopened.
    @Test func aClickOnTheItemClosesOnce() {
        let panel = Panel()
        panel.controller.mouseDown(locationInWindow: CGPoint(x: 20, y: 12), windowFrame: PanelDismissalTests.statusItem)
        panel.controller.statusItemPressed()
        #expect(panel.actions == [.close])
        #expect(!panel.shown)
    }

    /// A card click: mouse-down on the card, the hand-off, then this app resigning active. The panel stays;
    /// the next click elsewhere closes it.
    @Test func aCardClickThatBringsTheSessionsAppForwardKeepsThePanel() {
        let panel = Panel()
        panel.controller.mouseDown(locationInWindow: CGPoint(x: 60, y: 444), windowFrame: PanelDismissalTests.panel)
        panel.controller.handingOff()
        panel.time.addTimeInterval(0.4)
        panel.controller.appResignedActive()
        #expect(panel.actions.isEmpty)
        #expect(panel.shown)
        panel.controller.mouseDown(locationInWindow: CGPoint(x: 300, y: 400), windowFrame: nil)
        #expect(panel.actions == [.close])
    }

    @Test func leavingTheAppWithoutACardClickClosesThePanel() {
        let panel = Panel()
        panel.controller.appResignedActive()
        #expect(panel.actions == [.close])
    }

    /// The hand-off covers one resign, soon after the click: a later one, or a second one, closes the panel.
    @Test func theHandOffIsOneResignSoonAfterTheClick() {
        let late = Panel()
        late.controller.handingOff()
        late.time.addTimeInterval(PanelDismissalController.handOffGrace + 1)
        late.controller.appResignedActive()
        #expect(late.actions == [.close])

        let twice = Panel()
        twice.controller.handingOff()
        twice.controller.appResignedActive()
        twice.shown = true
        twice.controller.appResignedActive()
        #expect(twice.actions == [.close])
    }

    /// The app's monitors pass each event's own location on; none reads where the pointer is now.
    @Test func theMonitorsUseTheEventsOwnLocation() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/AgentTaskMonitor/AppDelegate.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("mouseLocation"))
        #expect(text.components(separatedBy: "event.locationInWindow").count - 1 == 2, "the global and the local monitor")
        #expect(text.contains("addGlobalMonitorForEvents(matching: clicks"))
        // A card click announces the hand-off before it brings the session's app forward.
        let model = try String(contentsOf: file.deletingLastPathComponent().appendingPathComponent("AppModel.swift"), encoding: .utf8)
        let handOff = try #require(model.range(of: "self.onHandOff?()"))
        let jump = try #require(model.range(of: "HostApps.jumpBack("))
        #expect(handOff.lowerBound < jump.lowerBound)
    }
}
