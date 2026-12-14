import AppKit
import MonitorCore

// Agent Task Monitor: a menu bar app that shows which local agent tasks are running and which are
// waiting for you. It only reads the runtimes' own status files and keeps its state in
// ~/Library/Application Support/AgentTaskMonitor. It opens no network connection.

let usage = """
usage:
  AgentTaskMonitor [--state-dir DIR] [root options]   run in the menu bar
  AgentTaskMonitor --demo [--privacy]                 run with synthetic data (no reads, no state, no notifications)
  AgentTaskMonitor --render-demo DIR                  write the demo panel, status page, settings page and menu bar
                                                      icons as PNG to DIR
  AgentTaskMonitor --render-demo DIR --privacy        write the demo panel in privacy mode as panel-privacy.png
  AgentTaskMonitor --render-icon DIR                  write the app icon as an .iconset to DIR (for iconutil)

root options (default: the runtime's standard location under the home directory):
  --claude-root DIR  --codex-root DIR  --antigravity-cli-root DIR  --antigravity-ide-root DIR
"""

struct LaunchOptions {
    enum Mode { case live, demo, render(URL), renderIcon(URL) }
    var mode = Mode.live
    var privacy = false
    var stateDir: URL?
    var roots: [String: URL] = [:]

    init?(_ arguments: [String]) {
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--demo":
                mode = .demo
            case "--privacy":
                privacy = true
            case "--render-demo":
                guard let value = iterator.next() else { return nil }
                mode = .render(URL(fileURLWithPath: value))
            case "--render-icon":
                guard let value = iterator.next() else { return nil }
                mode = .renderIcon(URL(fileURLWithPath: value))
            case "--state-dir":
                guard let value = iterator.next() else { return nil }
                stateDir = URL(fileURLWithPath: value)
            case "--claude-root", "--codex-root", "--antigravity-cli-root", "--antigravity-ide-root":
                guard let value = iterator.next() else { return nil }
                roots[argument] = URL(fileURLWithPath: value)
            default:
                // Launch Services may pass a process serial number when the app is opened from Finder.
                if argument.hasPrefix("-psn_") { continue }
                return nil
            }
        }
        if privacy, case .live = mode { return nil } // the live app takes privacy mode from its settings
    }

    var probes: ProbeSet {
        ProbeSet.live(
            claudeRoot: roots["--claude-root"], codexRoot: roots["--codex-root"],
            antigravityCLIRoot: roots["--antigravity-cli-root"], antigravityIDERoot: roots["--antigravity-ide-root"]
        )
    }
}

guard let options = LaunchOptions(Array(CommandLine.arguments.dropFirst())) else {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}

if case .render(let directory) = options.mode {
    exit(DemoRenderer.render(to: directory, privacy: options.privacy))
}
if case .renderIcon(let directory) = options.mode {
    exit(IconRenderer.render(to: directory))
}

let application = NSApplication.shared
let delegate = AppDelegate(options: options)
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
