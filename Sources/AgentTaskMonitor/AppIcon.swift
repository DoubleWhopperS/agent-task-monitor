import AppKit
import SwiftUI

/// The app's own icon, an original drawing: a list of three tasks on a dark rounded square, the top one outlined
/// in the 「等你处理」 orange. No runtime's mark or anything like one. Drawn on a 1024-point grid and scaled, so
/// every size comes from this one source: `scripts/build-app.sh` renders it into `AppIcon.icns` (`--render-icon`)
/// and `--render-demo` writes `app-icon.png` for the documentation.
struct AppIconView: View {
    let size: CGFloat

    static let top = Color(red: 0.20, green: 0.27, blue: 0.42)
    static let bottom = Color(red: 0.08, green: 0.11, blue: 0.20)
    static let waiting = Color(red: 1.00, green: 0.62, blue: 0.04)
    static let done = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let running = Color(red: 0.39, green: 0.82, blue: 1.00)

    var body: some View {
        let unit = size / 1024
        let corner = RoundedRectangle(cornerRadius: 186 * unit, style: .continuous)
        ZStack {
            corner
                .fill(LinearGradient(colors: [Self.top, Self.bottom], startPoint: .top, endPoint: .bottom))
                .overlay(corner.strokeBorder(Color.white.opacity(0.1), lineWidth: 4 * unit))
                .frame(width: 824 * unit, height: 824 * unit)
                .shadow(color: .black.opacity(0.3), radius: 12 * unit, y: 8 * unit)
            VStack(spacing: 38 * unit) {
                row(dot: Self.waiting, bar: 300, highlighted: true, unit: unit)
                row(dot: Self.done, bar: 240, highlighted: false, unit: unit)
                row(dot: Self.running, bar: 180, highlighted: false, unit: unit)
            }
        }
        .frame(width: size, height: size)
    }

    private func row(dot: Color, bar: CGFloat, highlighted: Bool, unit: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 40 * unit, style: .continuous)
        return HStack(spacing: 36 * unit) {
            Circle().fill(dot).frame(width: 60 * unit, height: 60 * unit)
            Capsule().fill(Color.white.opacity(highlighted ? 0.92 : 0.7)).frame(width: bar * unit, height: 28 * unit)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40 * unit)
        .frame(width: 584 * unit, height: 132 * unit)
        .background(Color.white.opacity(highlighted ? 0.16 : 0.08), in: shape)
        .overlay(shape.strokeBorder(Self.waiting.opacity(highlighted ? 0.9 : 0), lineWidth: 6 * unit))
    }
}

/// `--render-icon DIR`: writes the app icon as a macOS `.iconset` (for `iconutil -c icns`).
@MainActor
enum IconRenderer {
    /// File names and pixel sizes of an `.iconset`: each point size at 1x (`icon_16x16.png`) and at 2x, whose
    /// name adds `@2x` before `.png`.
    static let iconset: [(name: String, pixels: Int)] = [16, 32, 128, 256, 512].flatMap { points in
        [1, 2].map { scale in ("icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png", points * scale) }
    }

    static func png(pixels: Int) -> Data? {
        let renderer = ImageRenderer(content: AppIconView(size: CGFloat(pixels)))
        renderer.scale = 1
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func render(to directory: URL) -> Int32 {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (name, pixels) in iconset {
                guard let data = png(pixels: pixels) else {
                    FileHandle.standardError.write(Data("could not render \(name)\n".utf8))
                    return 1
                }
                try data.write(to: directory.appendingPathComponent(name))
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("could not write the iconset: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
}
