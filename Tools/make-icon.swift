// Draws Tools/AppIcon.icns. Run from the repo root:
//   swiftc -parse-as-library Tools/make-icon.swift -o .build/make-icon && .build/make-icon
import SwiftUI

func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
    Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
        blue: Double(hex & 255) / 255, opacity: alpha)
}

/// One stack of tokens per agent, in the app's chart colours.
let stacks: [(count: Int, light: Color, deep: Color)] = [
    (2, rgb(0x6db4ff), rgb(0x1f6fe0)), (4, rgb(0xffa36b), rgb(0xec5a1c)),
    (3, rgb(0x4fe3c1), rgb(0x00a382)), (5, rgb(0xffd666), rgb(0xf09a00)),
]

struct Icon: View {
    /// Tiny sizes get solid bars: separate tokens would blur together.
    var simple = false

    var body: some View {
        let plate = RoundedRectangle(cornerRadius: 185, style: .continuous)
        ZStack {
            plate.fill(LinearGradient(colors: [rgb(0x353c66), rgb(0x10121e)], startPoint: .top, endPoint: .bottom))
            RadialGradient(colors: [rgb(0x7684ff, 0.42), .clear], center: .init(x: 0.6, y: 0.28), startRadius: 0, endRadius: 500)
            HStack(alignment: .bottom, spacing: simple ? 36 : 26) {
                ForEach(stacks.indices, id: \.self) { i in
                    let s = stacks[i]
                    if simple {
                        token(s.light, s.deep, height: CGFloat(s.count) * 108, radius: 44)
                    } else {
                        VStack(spacing: 14) { ForEach(0..<s.count, id: \.self) { _ in token(s.light, s.deep, height: 88, radius: 44) } }
                    }
                }
            }
            plate.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0.05), .white.opacity(0.12)], startPoint: .top, endPoint: .bottom),
                lineWidth: simple ? 0 : 5)
        }
        .frame(width: 824, height: 824)
        .clipShape(plate)
        .shadow(color: .black.opacity(0.3), radius: 18, y: 12)
        .frame(width: 1024, height: 1024)
    }

    private func token(_ light: Color, _ deep: Color, height: CGFloat, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return shape
            .fill(LinearGradient(colors: [light, deep], startPoint: .top, endPoint: .bottom))
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.65), .clear], startPoint: .top, endPoint: .center),
                    lineWidth: simple ? 0 : 4)
            }
            .frame(width: 130, height: height)
            .shadow(color: .black.opacity(0.35), radius: 8, y: 7)
    }
}

@main struct Main {
    @MainActor static func main() throws {
        let set = URL(filePath: ".build/AppIcon.iconset")
        try? FileManager.default.removeItem(at: set)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let renderer = ImageRenderer(content: Icon(simple: pixels <= 32))
                renderer.scale = CGFloat(pixels) / 1024
                let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
                try png.write(to: set.appending(path: "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
            }
        }
        let tool = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", "Tools/AppIcon.icns"])
        tool.waitUntilExit()
        exit(tool.terminationStatus)
    }
}
