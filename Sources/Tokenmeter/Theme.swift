import AppKit
import SwiftUI
import TokenCore

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { look in
            let hex = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

/// Colour-blind-checked chart colours. The order matters: neighbours were validated together.
enum Palette {
    static let other = "Other"
    static let series: [Color] = [
        Color(light: 0x257de0, dark: 0x338ced), Color(light: 0xf47230, dark: 0xe76624),
        Color(light: 0x00b894, dark: 0x00a888), Color(light: 0xf2a600, dark: 0xd28e05),
        Color(light: 0xee7fac, dark: 0xe24d8b), Color(light: 0x008a17, dark: 0x0aac23),
        Color(light: 0x6a4ce2, dark: 0x9887ef), Color(light: 0xec4647, dark: 0xeb6263),
    ]
    static let muted = Color(light: 0xb4b4b4, dark: 0x5e5e5e)
    static let grid = Color(light: 0xe7e7e7, dark: 0x303030)
    static let card = Color(light: 0xffffff, dark: 0x191919)
    static let page = Color(light: 0xf9f9f9, dark: 0x0b0b0b)
    /// Heatmap steps; the emptiest recedes into the background in both modes.
    static let heat: [Color] = [
        Color(light: 0xefefef, dark: 0x262626), Color(light: 0xb6d5f8, dark: 0x0e3d7e),
        Color(light: 0x84b9f3, dark: 0x1757ac), Color(light: 0x338ced, dark: 0x257de0),
        Color(light: 0x1b64be, dark: 0x6aabf1), Color(light: 0x0e3d7e, dark: 0xb6d5f8),
    ]

    static func agent(_ a: Agent) -> Color { series[Agent.allCases.firstIndex(of: a)!] }
    static let agents: [(String, Color)] = Agent.allCases.map { ($0.name, agent($0)) }

    /// Colours for `names`, each preferring the slot of its all-time rank so that
    /// changing the date range does not repaint a model.
    static func assign(_ names: [String], ranking: [String]) -> [(String, Color)] {
        var taken: Set<Int> = []
        let rank = Dictionary(uniqueKeysWithValues: ranking.enumerated().map { ($1, $0) })
        var result: [(String, Color)] = []
        for name in names.sorted(by: { (rank[$0] ?? .max) < (rank[$1] ?? .max) }) {
            var slot = (rank[name] ?? 0) % series.count
            while taken.contains(slot), taken.count < series.count { slot = (slot + 1) % series.count }
            taken.insert(slot)
            result.append((name, series[slot]))
        }
        return result + [(other, muted)]
    }
}

struct Card<Content: View, Accessory: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(
        _ title: String, subtitle: String? = nil, @ViewBuilder accessory: () -> Accessory = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        (self.title, self.subtitle) = (title, subtitle)
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer()
                accessory
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)) }
    }
}

struct Tile: View {
    var title: String
    var value: String
    var note: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold)).contentTransition(.numericText())
            Text(note ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)) }
        .accessibilityElement(children: .combine)
    }
}

/// Ranked horizontal bars with the value at the end.
struct RankedBars: View {
    struct Item: Identifiable {
        var id: String
        var name: String
        var detail = ""
        var value: Double
        var label: String
        var color = Palette.series[0]
    }
    var items: [Item]
    var nameWidth: CGFloat = 230

    var body: some View {
        let top = items.map(\.value).max() ?? 1
        VStack(spacing: 8) {
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                        .frame(width: nameWidth, alignment: .leading)
                    GeometryReader { g in
                        HStack(spacing: 8) {
                            UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                                .fill(item.color)
                                .frame(width: max(2, (g.size.width - 70) * (top > 0 ? item.value / top : 0)))
                            Text(item.label).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        }
                        .frame(maxHeight: .infinity)
                    }
                    .frame(height: 16)
                }
                .font(.callout)
                .contentShape(.rect)
                .help("\(item.name): \(item.label)\(item.detail.isEmpty ? "" : "\n\(item.detail)")")
                .accessibilityElement()
                .accessibilityLabel(item.name).accessibilityValue(item.label)
            }
        }
    }
}
