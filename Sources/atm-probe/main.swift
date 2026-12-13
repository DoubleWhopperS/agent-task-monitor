import Foundation
import MonitorCore

// atm-probe: read-only probes for local agent runtimes.
// Output never contains session ids, paths, titles or message text.

let usage = """
usage:
  atm-probe survey   [--json] [root options]
  atm-probe snapshot [--json] [--match-cwd DIR] [root options]
  atm-probe watch    [--interval SEC] [--duration SEC] [--match-cwd DIR] [root options]

root options (default: the runtime's standard location under the home directory):
  --claude-root DIR  --codex-root DIR  --antigravity-cli-root DIR  --antigravity-ide-root DIR

survey    counts sessions per source by entry, raw status and derived state
snapshot  prints the current sessions (aliases only) once
watch     polls and prints one JSON line per state change until --duration elapses
"""

struct Options {
    var command = ""
    var json = false
    var matchCWD: String?
    var interval: Double = 0.5
    var duration: Double = 60
    var roots: [String: URL] = [:]
}

func parse(_ arguments: [String]) -> Options? {
    var options = Options()
    var iterator = arguments.makeIterator()
    guard let command = iterator.next() else { return nil }
    options.command = command
    while let argument = iterator.next() {
        switch argument {
        case "--json": options.json = true
        case "--match-cwd": options.matchCWD = iterator.next()
        case "--interval": options.interval = Double(iterator.next() ?? "") ?? options.interval
        case "--duration": options.duration = Double(iterator.next() ?? "") ?? options.duration
        case "--claude-root", "--codex-root", "--antigravity-cli-root", "--antigravity-ide-root":
            guard let value = iterator.next() else { return nil }
            options.roots[argument] = URL(fileURLWithPath: value)
        default:
            return nil
        }
    }
    return options
}

func makeProbes(_ options: Options) -> ProbeSet {
    ProbeSet.live(
        claudeRoot: options.roots["--claude-root"],
        codexRoot: options.roots["--codex-root"],
        antigravityCLIRoot: options.roots["--antigravity-cli-root"],
        antigravityIDERoot: options.roots["--antigravity-ide-root"]
    )
}

func printJSON<T: Encodable>(_ value: T, pretty: Bool) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
    if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

struct SurveySource: Encodable {
    var runtime: String
    var source: String
    var status: String
    var sessions: Int
    var byEntry: [String: Int]
    var byEntryRaw: [String: Int]
    var byRawStatus: [String: Int]
    var byState: [String: Int]
    var subagents: Int
    var aliveKnown: Int
    var alive: Int
}

func survey(_ options: Options) {
    let report = makeProbes(options).snapshot(matchCWD: options.matchCWD, redactor: Redactor())
    var output: [SurveySource] = []
    for source in report.sources {
        let sessions = report.sessions.filter { $0.source == source.source }
        func count(_ key: (RedactedSession) -> String) -> [String: Int] {
            Dictionary(grouping: sessions, by: key).mapValues(\.count)
        }
        output.append(SurveySource(
            runtime: source.runtime, source: source.source, status: source.status, sessions: sessions.count,
            byEntry: count(\.entry), byEntryRaw: count(\.entryRaw), byRawStatus: count(\.raw), byState: count(\.state),
            subagents: sessions.filter(\.subagent).count,
            aliveKnown: sessions.filter { $0.alive != nil }.count,
            alive: sessions.filter { $0.alive == true }.count
        ))
    }
    if options.json {
        printJSON(output, pretty: true)
        return
    }
    for source in output {
        print("\(source.source)  status=\(source.status)  sessions=\(source.sessions)  subagents=\(source.subagents)  alive=\(source.alive)/\(source.aliveKnown)")
        func line(_ title: String, _ counts: [String: Int]) {
            let parts = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            print("  \(title): " + (parts.isEmpty ? "-" : parts.joined(separator: " ")))
        }
        line("entry", source.byEntry)
        line("entryRaw", source.byEntryRaw)
        line("rawStatus", source.byRawStatus)
        line("state", source.byState)
    }
}

func snapshot(_ options: Options) {
    let report = makeProbes(options).snapshot(matchCWD: options.matchCWD, redactor: Redactor())
    if options.json {
        printJSON(report, pretty: true)
        return
    }
    print("taken \(report.takenAt)")
    for source in report.sources {
        print("\(source.source): \(source.status), \(source.sessions) session(s)")
    }
    for session in report.sessions {
        let alive = session.alive.map { $0 ? "alive" : "gone" } ?? "alive?"
        let parent = session.parent.map { " parent=\($0)" } ?? ""
        print("  \(session.alias) \(session.runtime)/\(session.entry) state=\(session.state) raw=\(session.raw) \(alive)\(session.subagent ? " subagent" : "")\(parent)")
    }
}

struct WatchEvent: Encodable {
    var t: String
    var elapsed: Double
    var event: String
    var alias: String
    var runtime: String
    var entry: String
    var entryRaw: String
    var state: String
    var raw: String
    var alive: Bool?
    var subagent: Bool
    var parent: String?
    var statusUpdatedAt: String?
    var lastUserInputAt: String?
    var turnStartedAt: String?
    var turnSeconds: Double?
}

func watch(_ options: Options) {
    setvbuf(stdout, nil, _IOLBF, 0)
    let probes = makeProbes(options)
    let redactor = Redactor()
    let start = Date()
    var last: [String: RedactedSession] = [:]
    var firstPoll = true
    func emit(_ event: String, _ session: RedactedSession, at now: Date) {
        printJSON(WatchEvent(
            t: isoString(now), elapsed: (now.timeIntervalSince(start) * 1000).rounded() / 1000, event: event,
            alias: session.alias, runtime: session.runtime, entry: session.entry, entryRaw: session.entryRaw,
            state: session.state, raw: session.raw, alive: session.alive, subagent: session.subagent,
            parent: session.parent, statusUpdatedAt: session.statusUpdatedAt, lastUserInputAt: session.lastUserInputAt,
            turnStartedAt: session.turnStartedAt, turnSeconds: session.turnSeconds
        ), pretty: false)
    }
    while Date().timeIntervalSince(start) < options.duration {
        let report = probes.snapshot(matchCWD: options.matchCWD, redactor: redactor)
        let now = Date()
        var current: [String: RedactedSession] = [:]
        for session in report.sessions {
            let key = session.runtime + "|" + session.alias
            current[key] = session
            if let previous = last[key] {
                if previous.state != session.state || previous.raw != session.raw || previous.alive != session.alive
                    || previous.lastUserInputAt != session.lastUserInputAt || previous.parent != session.parent {
                    emit("change", session, at: now)
                }
            } else {
                emit(firstPoll ? "initial" : "appeared", session, at: now)
            }
        }
        for (key, session) in last where current[key] == nil {
            emit("gone", session, at: now)
        }
        last = current
        firstPoll = false
        Thread.sleep(forTimeInterval: options.interval)
    }
}

guard let options = parse(Array(CommandLine.arguments.dropFirst())) else {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}
switch options.command {
case "survey": survey(options)
case "snapshot": snapshot(options)
case "watch": watch(options)
default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}
