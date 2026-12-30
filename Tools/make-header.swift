// Draws docs/header.png for the README from an icon and a dashboard snapshot. Only use demo data:
//   swiftc -parse-as-library Tools/make-header.swift -o .build/make-header
//   .build/make-header .build/AppIcon.iconset/icon_512x512.png <overview-dark.png> docs/header.png
import SwiftUI

func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
    Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
        blue: Double(hex & 255) / 255, opacity: alpha)
}

struct Header: View {
    var icon: NSImage
    var dashboard: NSImage

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [rgb(0x353c66), rgb(0x10121e)], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [rgb(0x7684ff, 0.45), .clear], center: .init(x: 0.62, y: 0.1), startRadius: 0, endRadius: 620)

            Image(nsImage: dashboard).resizable()
                .frame(width: 800, height: 800 * dashboard.size.height / dashboard.size.width)
                .clipShape(.rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.16)) }
                .shadow(color: .black.opacity(0.5), radius: 36, y: 18)
                .offset(x: 540, y: 64)
                .frame(width: 1280, height: 560, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 0) {
                Image(nsImage: icon).resizable().frame(width: 148, height: 148).offset(x: -14)
                Text("Tokenmeter").font(.system(size: 62, weight: .bold)).padding(.top, 14)
                Text("See what your coding agents\nuse, live in your menu bar.")
                    .font(.system(size: 25)).lineSpacing(5).foregroundStyle(.white.opacity(0.78)).padding(.top, 10)
                HStack(spacing: 18) {
                    ForEach(Array(zip(["Codex", "Claude Code", "Pi", "Tau"], [0x338ced, 0xe76624, 0x00a888, 0xd28e05] as [UInt32])), id: \.0) { name, color in
                        HStack(spacing: 7) {
                            Circle().fill(rgb(color)).frame(width: 11, height: 11)
                            Text(name).font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
                .padding(.top, 28)
            }
            .foregroundStyle(.white)
            .fixedSize()
            .frame(height: 560)
            .padding(.leading, 72)
        }
        .frame(width: 1280, height: 560, alignment: .topLeading)
        .clipped()
    }
}

@main struct Main {
    @MainActor static func main() throws {
        let a = CommandLine.arguments
        guard a.count == 4, let icon = NSImage(contentsOfFile: a[1]), let shot = NSImage(contentsOfFile: a[2])
        else { print("usage: make-header <icon.png> <dashboard.png> <out.png>"); exit(1) }
        let renderer = ImageRenderer(content: Header(icon: icon, dashboard: shot))
        renderer.scale = 1.5
        let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
        try png.write(to: URL(filePath: a[3]))
    }
}
