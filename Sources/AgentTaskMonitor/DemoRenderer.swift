import AppKit
import MonitorCore
import SwiftUI

/// `--render-demo DIR`: draws the demo panel, the Runtime status page and the three menu bar icons
/// offscreen and writes them as PNG. Synthetic data only; no screen capture.
@MainActor
enum DemoRenderer {
    static func render(to directory: URL) -> Int32 {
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

        write(PanelView(model: AppModel(demo: DemoData.snapshot(), now: DemoData.now), rendering: true), "panel.png")
        let status = AppModel(demo: DemoData.snapshot(), now: DemoData.now)
        status.page = .status
        write(PanelView(model: status, rendering: true), "status.png")
        let icons: [(MenuBarState, String)] = [(.idle, "menubar-idle.png"), (.running(4), "menubar-running.png"), (.attention(3), "menubar-attention.png")]
        for (state, name) in icons {
            write(MenuBarIconView(state: state), name)
        }
        return failures == 0 ? 0 : 1
    }
}
