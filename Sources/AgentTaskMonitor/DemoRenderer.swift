import AppKit
import MonitorCore
import SwiftUI

/// `--render-demo DIR`: draws the demo panel, the Runtime status page, the settings page, the three
/// menu bar icons and the app icon offscreen and writes them as PNG. With `--privacy` only the panel changes, so only
/// `panel-privacy.png` is written. Synthetic data only; no screen capture.
@MainActor
enum DemoRenderer {
    static func render(to directory: URL, privacy: Bool) -> Int32 {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("cannot create \(directory.lastPathComponent): \(error.localizedDescription)\n".utf8))
            return 1
        }
        var failures = 0
        func write(_ view: some View, _ name: String) {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                FileHandle.standardError.write(Data("could not render \(name)\n".utf8))
                failures += 1
                return
            }
            do {
                try data.write(to: directory.appendingPathComponent(name))
                print(name)
            } catch {
                FileHandle.standardError.write(Data("could not write \(name): \(error.localizedDescription)\n".utf8))
                failures += 1
            }
        }

        func model(privacy: Bool = false) -> AppModel {
            var preferences = Preferences.default
            preferences.privacyMode = privacy
            let model = AppModel(demo: DemoData.snapshot(), now: DemoData.now, preferences: preferences)
            model.handledExpanded = true // so that the picture shows the cards of all three sections
            return model
        }
        if privacy {
            write(PanelView(model: model(privacy: true), rendering: true), "panel-privacy.png")
            return failures == 0 ? 0 : 1
        }
        write(PanelView(model: model(), rendering: true), "panel.png")
        let status = model()
        status.page = .status
        write(PanelView(model: status, rendering: true), "status.png")
        let settings = model()
        settings.page = .settings
        write(PanelView(model: settings, rendering: true), "settings.png")
        let icons: [(MenuBarState, String)] = [(.idle, "menubar-idle.png"), (.running(4), "menubar-running.png"), (.attention(3), "menubar-attention.png")]
        for (state, name) in icons {
            write(MenuBarIconView(state: state), name)
        }
        write(AppIconView(size: 256), "app-icon.png")
        return failures == 0 ? 0 : 1
    }
}
