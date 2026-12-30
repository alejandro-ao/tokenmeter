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
