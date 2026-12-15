import Foundation

/// The user's settings, kept in `preferences.json` in the app's state directory. Launch at login is not
/// kept here: the system's login item list is the only record of it (see `LoginItemControlling`).
public struct Preferences: Codable, Equatable, Sendable {
    /// Minutes before the first follow-up reminder; the second comes at three times that (15 → 15 and 45
    /// minutes). nil turns follow-up reminders off; the first notification is still sent.
    public var reminderIntervalMinutes: Int?
    /// Until then no notification is shown or logged, first ones included; entries still enter
    /// 「等你处理」 and the menu bar count. Reminders that come due meanwhile are skipped, not sent later.
    public var mutedUntil: Date?
    /// Notifications play the default sound.
    public var sound: Bool
    /// Cards show runtime, project, status and times only: no task title or summary.
    public var privacyMode: Bool
    /// Hours a handled entry stays in 「近期已处理」.
    public var handledRetentionHours: Int
    /// Experimental, off by default (PLAN v3 C4): a click on a Claude desktop card opens the app's link to that
    /// session (`JumpBack.sessionURL`) instead of only bringing the app forward.
    public var experimentalSessionLinks: Bool = false

    public static let `default` = Preferences(reminderIntervalMinutes: 15, mutedUntil: nil, sound: true, privacyMode: false,
                                              handledRetentionHours: 24)
    /// Choices offered in the settings page.
    public static let reminderIntervalChoices: [Int?] = [5, 10, 15, 30, 60, nil]
    public static let handledRetentionChoices = [1, 24, 72, 168]

    /// The panel's height in points, set by dragging its bottom edge. nil until the user drags it; the panel
    /// then keeps its own height (`panelMinHeight` to 600).
    public var panelHeight: Double?
    /// The panel is never dragged shorter than this.
    public static let panelMinHeight: Double = 420

    /// A dragged or stored height kept between `panelMinHeight` and `maxHeight`, the room the screen leaves
    /// below the menu bar. A screen too short for the minimum still gets the minimum.
    public static func clampedPanelHeight(_ height: Double, maxHeight: Double) -> Double {
        min(max(height, panelMinHeight), max(panelMinHeight, maxHeight))
    }

    public init(reminderIntervalMinutes: Int?, mutedUntil: Date?, sound: Bool, privacyMode: Bool, handledRetentionHours: Int,
                experimentalSessionLinks: Bool = false, panelHeight: Double? = nil) {
        self.reminderIntervalMinutes = reminderIntervalMinutes
        self.mutedUntil = mutedUntil
        self.sound = sound
        self.privacyMode = privacyMode
        self.handledRetentionHours = handledRetentionHours
        self.experimentalSessionLinks = experimentalSessionLinks
        self.panelHeight = panelHeight
    }

    /// Follow-up reminders after an entry entered 「等你处理」.
    public var reminderOffsets: [TimeInterval] {
        guard let minutes = reminderIntervalMinutes, minutes > 0 else { return [] }
        let first = TimeInterval(minutes * 60)
        return [first, 3 * first]
    }

    public var handledRetention: TimeInterval { TimeInterval(max(1, handledRetentionHours) * 3600) }

    public func isMuted(at now: Date) -> Bool {
        mutedUntil.map { now < $0 } ?? false
    }

    /// 「15 分钟」「关闭」
    public static func intervalLabel(_ minutes: Int?) -> String {
        minutes.map { "\($0) 分钟" } ?? "关闭"
    }

    /// 「1 小时」「24 小时」「3 天」
    public static func retentionLabel(_ hours: Int) -> String {
        hours >= 48 && hours % 24 == 0 ? "\(hours / 24) 天" : "\(hours) 小时"
    }

    /// What the reminder setting does, for the settings page.
    public var reminderDescription: String {
        guard let minutes = reminderIntervalMinutes, minutes > 0 else { return "只发首次通知，不再补提醒" }
        return "没处理的任务在 \(minutes) 分钟和 \(minutes * 3) 分钟后各再提醒一次"
    }

    /// A file written by another version: missing keys take their default; `reminderIntervalMinutes` is
    /// written as null when reminders are off, so only a missing key means the default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Preferences.default
        reminderIntervalMinutes = container.contains(.reminderIntervalMinutes)
            ? try container.decodeIfPresent(Int.self, forKey: .reminderIntervalMinutes) : defaults.reminderIntervalMinutes
        mutedUntil = try container.decodeIfPresent(Date.self, forKey: .mutedUntil)
        sound = try container.decodeIfPresent(Bool.self, forKey: .sound) ?? defaults.sound
        privacyMode = try container.decodeIfPresent(Bool.self, forKey: .privacyMode) ?? defaults.privacyMode
        handledRetentionHours = try container.decodeIfPresent(Int.self, forKey: .handledRetentionHours) ?? defaults.handledRetentionHours
        experimentalSessionLinks = try container.decodeIfPresent(Bool.self, forKey: .experimentalSessionLinks) ?? defaults.experimentalSessionLinks
        panelHeight = try? container.decodeIfPresent(Double.self, forKey: .panelHeight) // a value of another type: not set
        // Only the values the settings page offers: anything else (an edited file) takes the default.
        if !Self.reminderIntervalChoices.contains(reminderIntervalMinutes) { reminderIntervalMinutes = defaults.reminderIntervalMinutes }
        if !Self.handledRetentionChoices.contains(handledRetentionHours) { handledRetentionHours = defaults.handledRetentionHours }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reminderIntervalMinutes, forKey: .reminderIntervalMinutes) // null when off
        try container.encodeIfPresent(mutedUntil, forKey: .mutedUntil)
        try container.encode(sound, forKey: .sound)
        try container.encode(privacyMode, forKey: .privacyMode)
        try container.encode(handledRetentionHours, forKey: .handledRetentionHours)
        try container.encode(experimentalSessionLinks, forKey: .experimentalSessionLinks)
        try container.encodeIfPresent(panelHeight, forKey: .panelHeight)
    }

    private enum CodingKeys: String, CodingKey {
        case reminderIntervalMinutes, mutedUntil, sound, privacyMode, handledRetentionHours, experimentalSessionLinks, panelHeight
    }
}

/// State of the app's login item as the system reports it.
public enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case disabled
    /// Registered, but the user has to allow it in System Settings → General → Login Items.
    case requiresApproval
    /// The system cannot register this copy of the app (for example a build run with `swift run`).
    case unavailable

    public var label: String {
        switch self {
        case .enabled: return "已开启"
        case .disabled: return "未开启"
        case .requiresApproval: return "需要在「系统设置 → 通用 → 登录项」里允许"
        case .unavailable: return "当前运行方式不支持（请从 .app 启动）"
        }
    }
}

/// The system's login item list for this app. The app uses `SMAppService.mainApp`; tests inject a
/// stand-in, so no test registers a real login item.
public protocol LoginItemControlling: AnyObject {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

public enum LaunchAtLogin {
    /// Turns launch at login on or off and returns the status the system reports afterwards. A failure
    /// leaves the login item as it was; its message is returned for the settings page.
    @discardableResult
    public static func set(_ enabled: Bool, using item: LoginItemControlling) -> (status: LoginItemStatus, error: String?) {
        let current = item.status
        guard current != .unavailable else { return (current, nil) }
        let isOn = current == .enabled || current == .requiresApproval
        guard enabled != isOn else { return (current, nil) }
        do {
            if enabled { try item.register() } else { try item.unregister() }
            return (item.status, nil)
        } catch {
            return (item.status, error.localizedDescription)
        }
    }
}
