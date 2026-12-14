import CryptoKit
import Foundation

/// What the monitor does for sessions of one runtime entry. Taken from the M1 support matrix
/// (`docs/support-matrix.md`) and PLAN v3 C3; this is the only place that maps runtimes and entries to levels.
public enum SupportLevel: String, Codable, Sendable {
    /// Enters 「等你处理」 and is notified. The CLIs were verified end to end (signals 3a, 3b, 3d and 3e
    /// within 5 s); the Claude and Codex desktop apps write the same records (PLAN v3 C3-A), their end-to-end
    /// check is the user checklist.
    case full
    /// Shown while active, labelled 仅基础监测; never enters 「等你处理」 and is never notified.
    case basic
    /// Driven by a platform (SDK / exec style runs): shown as running with a 托管 badge, never notified.
    case hosted

    public static func of(runtime: Runtime, entry: Entry) -> SupportLevel {
        if entry == .hosted { return .hosted }
        switch (runtime, entry) {
        case (.claudeCode, .cli), (.codex, .cli), (.claudeCode, .desktop), (.codex, .desktop): return .full
        // Editor extensions were not checked; Antigravity reached 仅基础监测 only.
        default: return .basic
        }
    }
}

/// Whether the data source shows that a session is waiting for the user (permission prompt, question).
public enum WaitingDetection: String, Codable, Sendable {
    case yes, no, unverified

    public var label: String {
        switch self {
        case .yes: return "能识别「等待确认」"
        case .no: return "不能识别「等待确认」，等待时显示为运行中"
        case .unverified: return "「等待确认」能否识别未验证"
        }
    }
}

/// Per-runtime facts from M1 that change behaviour.
public struct RuntimeCapabilities: Sendable {
    public var waiting: WaitingDetection
    /// 3c: the length of a new session's first turn is not underestimated. When false, the 10 s filter
    /// is not applied to a session's first turn (PLAN v2: missing a completion costs more than one extra reminder).
    public var firstTurnLengthReliable: Bool
    /// Shown on the status page.
    public var note: String
    /// A session that disappears from a normally read source has closed. True for the Claude Code registry
    /// (a file per running process, removed when it exits). False for Codex: rollouts are kept, and the probe
    /// only reads those changed in the last 48 h, so an old session leaves the read without closing.
    public var missingMeansClosed: Bool

    public static func of(_ runtime: Runtime) -> RuntimeCapabilities {
        switch runtime {
        case .claudeCode:
            return RuntimeCapabilities(waiting: .yes, firstTurnLengthReliable: true,
                                       note: "终端（CLI）和桌面端会话完整支持（桌面端端到端未验证）；IDE 插件按仅基础监测显示；按 Esc 中止的一轮显示为已完成",
                                       missingMeansClosed: true)
        case .codex:
            return RuntimeCapabilities(waiting: .no, firstTurnLengthReliable: true,
                                       note: "终端（CLI）和桌面端会话完整支持（桌面端端到端未验证）；IDE 插件按仅基础监测显示",
                                       missingMeansClosed: false)
        case .antigravity:
            return RuntimeCapabilities(waiting: .unverified, firstTurnLengthReliable: false,
                                       note: "仅基础监测：只在「正在运行」里显示，不进入「等你处理」，不发提醒",
                                       missingMeansClosed: false)
        }
    }
}

extension Runtime {
    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }
}

extension Entry {
    public var label: String {
        switch self {
        case .cli: return "CLI"
        case .desktop: return "桌面端"
        case .gui: return "IDE"
        case .hosted: return "托管"
        case .unknown: return "未知入口"
        }
    }
}

/// A short stable key for local bookkeeping, so the app's own files never hold raw session ids or paths.
public func stableKey(_ parts: String...) -> String {
    let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
    return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
}

/// Key of a session: runtime plus the data source's session id.
public func sessionKey(runtime: Runtime, sessionID: String) -> String {
    stableKey("session", runtime.rawValue, sessionID)
}

/// Key of a working directory (canonical path), used to find a session without storing its path.
public func directoryKey(_ path: String) -> String {
    stableKey("cwd", canonicalPath(path))
}

/// The folder name shown on cards: the last component of the working directory.
public func projectName(cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return "未知项目" }
    let name = URL(fileURLWithPath: cwd).lastPathComponent
    return name.isEmpty || name == "/" ? "未知项目" : name
}
