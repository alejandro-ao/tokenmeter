import SwiftUI
import TokenCore

/// Renders every page to PNG without showing a window: `Tokenmeter --snapshot <folder>`.
@MainActor enum Snapshot {
    static func run(into folder: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let model = AppModel()
            await model.reload()
            for look in [NSAppearance.Name.aqua, .darkAqua] {
                let suffix = look == .aqua ? "light" : "dark"
                for page in Page.allCases {
                    save(PageContent(page: page).padding(20).frame(width: 960).background(Palette.page).environment(model),
                        look, folder.appending(path: "\(page.rawValue.lowercased())-\(suffix).png"))
                }
                save(MenuPanel().background(Palette.page).environment(model), look, folder.appending(path: "menu-\(suffix).png"))
            }
            save(AppIcon(), .aqua, folder.appending(path: "icon.png"))
            exit(0)
        }
        app.run()
    }

    private static func save(_ view: some View, _ look: NSAppearance.Name, _ url: URL) {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: look)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.4)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

struct AppIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 92, style: .continuous)
                .fill(LinearGradient(colors: [Color(light: 0x2b2f3a, dark: 0x2b2f3a), Color(light: 0x14161c, dark: 0x14161c)], startPoint: .top, endPoint: .bottom))
                .frame(width: 412, height: 412)
            HStack(alignment: .bottom, spacing: 20) {
                ForEach(Array([(110, 0), (170, 1), (136, 2), (236, 3)].enumerated()), id: \.offset) { _, bar in
                    RoundedRectangle(cornerRadius: 12).fill(Palette.series[bar.1]).frame(width: 46, height: CGFloat(bar.0))
                }
            }
            .frame(height: 236, alignment: .bottom)
        }
        .frame(width: 512, height: 512)
    }
}
