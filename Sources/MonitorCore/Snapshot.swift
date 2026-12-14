import Foundation

/// Maps raw session ids to short per-run aliases (`s1`, `s2`, …) so output never carries real ids.
public final class Redactor {
    private var aliases: [String: String] = [:]
    private var next = 1

    public init() {}

    public func alias(runtime: Runtime, id: String) -> String {
        let key = runtime.rawValue + "|" + id
        if let existing = aliases[key] { return existing }
        let alias = "s\(next)"
        next += 1
        aliases[key] = alias
        return alias
    }

    /// Last line of defence for enum-like strings taken from data sources.
    public static func scrub(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:.<>-")
        guard value.count <= 64, value.unicodeScalars.allSatisfy(allowed.contains) else { return "<redacted>" }
        return value.replacingOccurrences(
            of: "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}",
            with: "<uuid>", options: .regularExpression
        )
    }
}

/// A session with everything identifying removed: no id, no path, no title (only its length).
public struct RedactedSession: Codable, Equatable, Sendable {
    public var alias: String
    public var runtime: String
    public var source: String
    public var entry: String
    public var entryRaw: String
    public var state: String
    public var raw: String
    public var alive: Bool?
    public var subagent: Bool
    public var parent: String?
    public var startedAt: String?
    public var statusUpdatedAt: String?
    public var lastUserInputAt: String?
    public var turnStartedAt: String?
    /// Length of the finished turn by data-source timestamps (turn start → completion); only for `completed`.
    public var turnSeconds: Double?
    /// Characters in the session's title; nil without one. The title itself is never output.
    public var titleLength: Int?
}

public struct SourceSummary: Codable, Equatable, Sendable {
    public var runtime: String
    public var source: String
    public var status: String
    public var sessions: Int
}

public struct SnapshotReport: Codable, Sendable {
    public var takenAt: String
    public var sources: [SourceSummary]
    public var sessions: [RedactedSession]
}

/// Runs a set of probes and produces redacted snapshots.
public final class ProbeSet {
    public let probes: [SessionProbe]

    public init(probes: [SessionProbe]) {
        self.probes = probes
    }

    public static func live(
        claudeRoot: URL? = nil, codexRoot: URL? = nil,
        antigravityCLIRoot: URL? = nil, antigravityIDERoot: URL? = nil
    ) -> ProbeSet {
        ProbeSet(probes: [
            ClaudeRegistryProbe(root: claudeRoot ?? DefaultRoots.claudeSessions),
            CodexRolloutProbe(root: codexRoot ?? DefaultRoots.codexSessions),
            AntigravityProbe(roots: [
                .init(url: antigravityCLIRoot ?? DefaultRoots.antigravityCLI, entry: .cli, name: "antigravity/cli"),
                .init(url: antigravityIDERoot ?? DefaultRoots.antigravityIDE, entry: .gui, name: "antigravity/ide"),
            ]),
        ])
    }

    public func results() -> [ProbeResult] {
        probes.flatMap { $0.observe() }
    }

    /// Sessions of `runtime` in folder `cwd` that a running process could still host, from every source.
    public func sessions(_ runtime: Runtime, inFolder cwd: String) -> [String: Date] {
        probes.reduce(into: [:]) { all, probe in
            all.merge(probe.sessions(runtime, inFolder: cwd)) { max($0, $1) }
        }
    }

    /// Labels of these sessions from every source of their runtime.
    public func labels(_ runtime: Runtime, sessionKeys: Set<String>) -> [String: SessionLabel] {
        probes.reduce(into: [:]) { all, probe in
            all.merge(probe.labels(runtime, sessionKeys: sessionKeys)) { first, _ in first }
        }
    }

    /// Where a session is, from the first source of its runtime that knows it.
    public func locate(_ runtime: Runtime, sessionKey: String) -> SessionLocation? {
        for probe in probes {
            if let location = probe.locate(runtime, sessionKey: sessionKey) { return location }
        }
        return nil
    }

    /// - Parameters:
    ///   - matchCWD: when set, only sessions whose working directory lies inside it are kept.
    ///   - now: report time; defaults to the moment all sources have been read.
    public func snapshot(matchCWD: String? = nil, redactor: Redactor, now: Date? = nil) -> SnapshotReport {
        let read = results()
        return Self.report(from: read, matchCWD: matchCWD, redactor: redactor, now: now ?? Date())
    }

    public static func report(from results: [ProbeResult], matchCWD: String?, redactor: Redactor, now: Date) -> SnapshotReport {
        var sources: [SourceSummary] = []
        var sessions: [RedactedSession] = []
        for result in results {
            let kept = result.sessions.filter { session in
                guard let matchCWD else { return true }
                guard let cwd = session.cwd else { return false }
                return path(cwd, isInside: matchCWD)
            }
            sources.append(SourceSummary(
                runtime: result.runtime.rawValue, source: result.source,
                status: Redactor.scrubStatus(result.status), sessions: kept.count
            ))
            let ordered = kept.sorted {
                ($0.startedAt ?? $0.statusUpdatedAt ?? .distantPast, $0.sessionID) < ($1.startedAt ?? $1.statusUpdatedAt ?? .distantPast, $1.sessionID)
            }
            for session in ordered {
                sessions.append(RedactedSession(
                    alias: redactor.alias(runtime: session.runtime, id: session.sessionID),
                    runtime: session.runtime.rawValue,
                    source: result.source,
                    entry: session.entry.rawValue,
                    entryRaw: Redactor.scrub(session.entryRaw),
                    state: session.state.rawValue,
                    raw: Redactor.scrub(session.rawStatus),
                    alive: session.processAlive,
                    subagent: session.isSubagent,
                    parent: session.parentSessionID.map { redactor.alias(runtime: session.runtime, id: $0) },
                    startedAt: session.startedAt.map(isoString),
                    statusUpdatedAt: session.statusUpdatedAt.map(isoString),
                    lastUserInputAt: session.lastUserInputAt.map(isoString),
                    turnStartedAt: session.turnStartedAt.map(isoString),
                    turnSeconds: turnSeconds(session),
                    titleLength: session.title?.count
                ))
            }
        }
        return SnapshotReport(takenAt: isoString(now), sources: sources, sessions: sessions)
    }
}

func turnSeconds(_ session: SessionObservation) -> Double? {
    guard session.state == .completed, let start = session.turnStartedAt, let end = session.statusUpdatedAt else { return nil }
    return (end.timeIntervalSince(start) * 1000).rounded() / 1000
}

extension Redactor {
    static func scrubStatus(_ status: SourceStatus) -> String {
        switch status {
        case .ok, .notInstalled: return status.label
        case .readLimited: return "read-limited" // reasons may contain paths; keep them out of output
        }
    }
}

public func isoString(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}
