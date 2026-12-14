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

/// Applies `PanelDismissal` to the events the app's monitors deliver, as they deliver them. Kept apart from
/// AppKit so the whole path from an event's own fields to opening or closing the panel can be tested.
@MainActor
public final class PanelDismissalController {
    /// How long after a card click hands the focus to the session's app that app becoming active does not
    /// close the panel (the activation arrives asynchronously).
    public static let handOffGrace: TimeInterval = 3

    private let isShown: () -> Bool
    private let panelFrame: () -> CGRect?
    private let statusItemFrame: () -> CGRect?
    private let now: () -> Date
    private let perform: (PanelDismissal.Action) -> Void
    private var handOffUntil: Date?

    /// - Parameters:
    ///   - panelFrame: the panel window's frame on screen; nil when it is not shown.
    ///   - statusItemFrame: the menu bar item's window frame on screen.
    ///   - perform: opens or closes the panel.
    public init(isShown: @escaping () -> Bool, panelFrame: @escaping () -> CGRect?, statusItemFrame: @escaping () -> CGRect?,
                now: @escaping () -> Date = Date.init, perform: @escaping (PanelDismissal.Action) -> Void) {
        self.isShown = isShown
        self.panelFrame = panelFrame
        self.statusItemFrame = statusItemFrame
        self.now = now
        self.perform = perform
    }

    /// Where a mouse event happened on screen, from the event itself (not from where the pointer is when the
    /// monitor runs): `locationInWindow` is in the coordinates of the event's window, or of the screen when
    /// the event has no window in this app (other apps' events).
    public nonisolated static func screenPoint(locationInWindow point: CGPoint, windowFrame: CGRect?) -> CGPoint {
        guard let windowFrame else { return point }
        return CGPoint(x: windowFrame.minX + point.x, y: windowFrame.minY + point.y)
    }

    public func statusItemPressed() { apply(.statusItemPressed) }

    /// A mouse-down event: its `locationInWindow` and the frame of its window (nil for other apps' events).
    public func mouseDown(locationInWindow point: CGPoint, windowFrame: CGRect?) {
        apply(.mouseDown(Self.screenPoint(locationInWindow: point, windowFrame: windowFrame)))
    }

    public func escape() { apply(.escape) }

    /// A card click is about to bring the session's app forward: this app resigning active next is that.
    public func handingOff() {
        handOffUntil = now().addingTimeInterval(Self.handOffGrace)
    }

    public func appResignedActive() {
        if let until = handOffUntil {
            handOffUntil = nil
            if now() <= until { return }
        }
        apply(.appResignedActive)
    }

    private func apply(_ event: PanelDismissal.Event) {
        let action = PanelDismissal.action(for: event, isShown: isShown(), panel: panelFrame(), statusItem: statusItemFrame())
        if action != .none { perform(action) }
    }
}
