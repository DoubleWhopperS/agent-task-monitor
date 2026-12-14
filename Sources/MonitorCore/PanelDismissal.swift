import CoreGraphics
import Foundation

/// When the menu bar panel opens and closes (PRD P0: a click outside the panel closes it).
///
/// The app watches mouse-down events while the panel is shown: its own (a local monitor) and other apps'
/// (a global monitor, which needs no Accessibility or Input Monitoring access for mouse events). Each one is
/// decided here from screen coordinates, so it can be tested without AppKit. A click on the menu bar item is
/// left to the item's own action, which toggles the panel: the click that closes the panel there is never
/// also seen as an outside click, so the panel cannot close and open again on one click.
public enum PanelDismissal {
    public enum Event: Equatable, Sendable {
        /// The menu bar item's action (a click on it).
        case statusItemPressed
        /// A mouse button went down at this point (screen coordinates), in this app or another one.
        case mouseDown(CGPoint)
        /// The Escape key, while this app has the keyboard.
        case escape
        /// This app stopped being the active app (e.g. another app was brought forward from the keyboard).
        case appResignedActive
    }

    public enum Action: Equatable, Sendable {
        case open
        case close
        case none
    }

    /// - Parameters:
    ///   - panel: the panel window's frame (screen coordinates); nil when it is not on screen.
    ///   - statusItem: the menu bar item's frame (screen coordinates).
    public static func action(for event: Event, isShown: Bool, panel: CGRect?, statusItem: CGRect?) -> Action {
        switch event {
        case .statusItemPressed:
            return isShown ? .close : .open
        case .mouseDown(let point):
            guard isShown else { return .none }
            if let panel, panel.contains(point) { return .none }
            if let statusItem, statusItem.contains(point) { return .none } // its action decides
            return .close
        case .escape, .appResignedActive:
            return isShown ? .close : .none
        }
    }
}
