import Foundation
import Testing
@testable import MonitorCore

/// AC24 (PLAN v3 C3-A): the Claude and Codex desktop apps are fully supported, each as its own entry; editor
/// extensions, Antigravity and hosted sessions keep their levels.
@Suite struct SupportLevelTests {
    @Test func levelsByRuntimeAndEntry() {
        #expect(SupportLevel.of(runtime: .claudeCode, entry: .desktop) == .full)
        #expect(SupportLevel.of(runtime: .codex, entry: .desktop) == .full)
        #expect(SupportLevel.of(runtime: .claudeCode, entry: .cli) == .full)
        #expect(SupportLevel.of(runtime: .codex, entry: .cli) == .full)
        // Unchanged: editor extensions, Antigravity, unknown entries, hosted sessions.
        #expect(SupportLevel.of(runtime: .claudeCode, entry: .gui) == .basic)
        #expect(SupportLevel.of(runtime: .codex, entry: .gui) == .basic)
        #expect(SupportLevel.of(runtime: .claudeCode, entry: .unknown) == .basic)
        for entry in [Entry.cli, .desktop, .gui, .unknown] {
            #expect(SupportLevel.of(runtime: .antigravity, entry: entry) == .basic)
        }
        for runtime in Runtime.allCases {
            #expect(SupportLevel.of(runtime: runtime, entry: .hosted) == .hosted)
        }
    }

    @Test func desktopAppsAreTheirOwnEntry() {
        #expect(ClaudeRegistryProbe.entry(for: "claude-desktop") == .desktop)
        #expect(ClaudeRegistryProbe.entry(for: "claude-vscode") == .gui)
        #expect(ClaudeRegistryProbe.entry(for: "claude-jetbrains") == .gui)
        #expect(ClaudeRegistryProbe.entry(for: "cli") == .cli)
        #expect(ClaudeRegistryProbe.entry(for: "sdk-cli") == .hosted)
        // The Codex app records the editor extension's source; the originator tells them apart.
        #expect(CodexRolloutProbe.entry(source: "vscode", originator: "Codex Desktop") == .desktop)
        #expect(CodexRolloutProbe.entry(source: "vscode", originator: "codex_vscode") == .gui)
        #expect(CodexRolloutProbe.entry(source: "cli", originator: "codex-tui") == .cli)
        #expect(CodexRolloutProbe.entry(source: "exec", originator: "codex_exec") == .hosted)
        #expect(Entry.desktop.label == "桌面端")
        #expect(Entry.gui.label == "IDE")
    }

    /// A finished long turn enters 「等你处理」 from the desktop app, and still does not from an editor extension.
    @Test func onlyTheDesktopAppOfTheGraphicalEntriesEntersAttention() {
        for (entry, enters) in [(Entry.desktop, true), (.gui, false)] {
            for runtime in [Runtime.claudeCode, .codex] {
                var clock = TestClock()
                let (engine, recorder) = makeEngine()
                let start = clock.now
                engine.feed([session("s", .running, runtime: runtime, entry: entry, turnStart: start, status: start)], at: clock)
                clock.advance(12)
                engine.feed([session("s", .completed, runtime: runtime, entry: entry, turnStart: start, status: clock.now)], at: clock)
                #expect(engine.snapshot.attention.count == (enters ? 1 : 0), "\(runtime) \(entry)")
                #expect(recorder.firsts == (enters ? 1 : 0), "\(runtime) \(entry)")
            }
        }
    }

    @Test func theStatusPageSaysTheDesktopAppsAreNotCheckedEndToEnd() {
        #expect(RuntimeCapabilities.of(.claudeCode).note.contains("桌面端端到端未验证"))
        #expect(RuntimeCapabilities.of(.codex).note.contains("桌面端端到端未验证"))
        #expect(RuntimeCapabilities.of(.antigravity).note.hasPrefix("仅基础监测"))
    }
}
