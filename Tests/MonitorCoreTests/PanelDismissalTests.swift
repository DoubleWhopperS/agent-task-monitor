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
