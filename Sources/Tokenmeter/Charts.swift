import Charts
import SwiftUI
import TokenCore

/// Stacked columns over time with a hover breakdown.
struct TimeChart: View {
    var points: [Point]
    var colors: [(String, Color)]
    var grain: Calendar.Component
    var start: Date
    var share = false
    var format: (Double) -> String = { compact(Int($0)) }
    var height: CGFloat = 230
    @State private var hover: Date?

    var body: some View {
        let used = Set(points.map(\.series))
        let shown = colors.filter { used.contains($0.0) }
        let order = Dictionary(uniqueKeysWithValues: colors.enumerated().map { ($1.0, $0) })
        let sorted = points.sorted { ($0.date, order[$0.series] ?? 99) < ($1.date, order[$1.series] ?? 99) }
        Chart {
            ForEach(sorted) { p in
                BarMark(
                    x: .value("Date", p.date, unit: grain), y: .value("Amount", p.value),
                    width: .ratio(0.78), stacking: share ? .normalized : .standard)
                .foregroundStyle(by: .value("Series", p.series))
                .opacity(hovered == nil || hovered == p.date ? 1 : 0.45)
            }
            if let hovered {
                RuleMark(x: .value("Date", hovered, unit: grain))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(hovered, order: order)
                    }
            }
        }
        .chartForegroundStyleScale(domain: shown.map(\.0), range: shown.map(\.1))
        .chartLegend(shown.count > 1 ? .visible : .hidden)
        .chartLegend(position: .top, alignment: .leading, spacing: 12)
        .chartXScale(domain: domain)
        .chartXSelection(value: $hover)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                AxisValueLabel(format: axisFormat)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Palette.grid)
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(share ? "\(Int((d * 100).rounded()))%" : format(d)) }
                }
            }
        }
        .frame(height: height)
        .overlay { if points.isEmpty { Text("Nothing in this period").foregroundStyle(.secondary) } }
    }

    private var axisFormat: Date.FormatStyle {
        switch grain {
        case .hour: .dateTime.hour().minute()
        case .month: .dateTime.month(.abbreviated).year(.twoDigits)
        default: .dateTime.month(.abbreviated).day()
        }
    }

    private var domain: ClosedRange<Date> {
        let c = Calendar.current
        // The hourly chart always shows the whole day.
        if grain == .hour { return start...c.date(byAdding: .day, value: 1, to: start)! }
        let from = c.dateInterval(of: grain, for: start)?.start ?? start
        let to = c.dateInterval(of: grain, for: .now)?.end ?? .now
        return min(from, to)...to
    }

    private var hovered: Date? {
        guard let hover, let start = Calendar.current.dateInterval(of: grain, for: hover)?.start else { return nil }
        return points.contains { $0.date == start } ? start : nil
    }

    private func tooltip(_ date: Date, order: [String: Int]) -> some View {
        let rows = points.filter { $0.date == date }.sorted { (order[$0.series] ?? 99) < (order[$1.series] ?? 99) }
        let total = rows.reduce(0) { $0 + $1.value }
        let tint = Dictionary(uniqueKeysWithValues: colors)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title(date)).font(.caption).foregroundStyle(.secondary)
            ForEach(rows) { r in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(tint[r.series] ?? .gray).frame(width: 8, height: 8)
                    Text(r.series).lineLimit(1)
                    Spacer(minLength: 16)
                    Text(share ? "\(format(r.value)) · \(Int((r.value / total * 100).rounded()))%" : format(r.value))
                        .monospacedDigit()
                }
            }
            if rows.count > 1 {
                Divider()
                HStack { Text("Total"); Spacer(minLength: 16); Text(format(total)).monospacedDigit() }.fontWeight(.medium)
            }
        }
        .font(.callout)
        .padding(10)
        .fixedSize()
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)) }
    }

    private func title(_ date: Date) -> String {
        switch grain {
        case .hour: date.formatted(.dateTime.hour().minute())
        case .day: date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        case .weekOfYear: "Week of \(date.formatted(.dateTime.month(.abbreviated).day()))"
        default: date.formatted(.dateTime.month(.wide).year())
        }
    }
}

/// Running total as a line with a soft fill.
struct CumulativeChart: View {
    var points: [(date: Date, value: Double)]
    @State private var hover: Date?

    var body: some View {
        let picked = hover.flatMap { h in points.last { $0.date <= h } } ?? points.last
        Chart {
            ForEach(points, id: \.date) { p in
                AreaMark(x: .value("Date", p.date), y: .value("Tokens", p.value))
                    .foregroundStyle(Palette.series[0].opacity(0.1))
                LineMark(x: .value("Date", p.date), y: .value("Tokens", p.value))
                    .foregroundStyle(Palette.series[0])
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let picked {
                PointMark(x: .value("Date", picked.date), y: .value("Tokens", picked.value))
                    .foregroundStyle(Palette.series[0]).symbolSize(70)
                    .annotation(position: .topLeading, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        Text("\(compact(Int(picked.value))) · \(picked.date.formatted(.dateTime.month(.abbreviated).day()))")
                            .font(.callout).monospacedDigit()
                    }
            }
        }
        .chartXSelection(value: $hover)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { _ in
            AxisValueLabel(format: .dateTime.month(.abbreviated).day(), collisionResolution: .greedy, offsetsMarks: false)
        } }
        .chartXScale(range: .plotDimension(endPadding: 24))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Palette.grid)
                AxisValueLabel { if let d = v.as(Double.self) { Text(compact(Int(d))) } }
            }
        }
        .frame(height: 200)
    }
}

/// The last year, one square per day.
struct Heatmap: View {
    var values: [String: Int]
    @State private var picked: String?
    private let cell: CGFloat = 12, gap: CGFloat = 3

    var body: some View {
        let calendar = Calendar.current
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: .now)!.start
        let weeks = (0..<53).reversed().map { calendar.date(byAdding: .weekOfYear, value: -$0, to: thisWeek)! }
        let active = values.values.filter { $0 > 0 }.sorted()
        let limits = active.isEmpty ? [] : [0.35, 0.65, 0.85, 0.96].map { active[Int(Double(active.count - 1) * $0)] }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: gap) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { i, week in
                    VStack(spacing: gap) {
                        Text(monthLabel(week, previous: i > 0 ? weeks[i - 1] : nil))
                            .font(.caption2).foregroundStyle(.secondary).fixedSize()
                            .frame(width: cell, height: 12, alignment: .leading)
                        ForEach(0..<7, id: \.self) { d in
                            let date = calendar.date(byAdding: .day, value: d, to: week)!
                            let key = Days.key(date)
                            let value = values[key] ?? 0
                            RoundedRectangle(cornerRadius: 3)
                                .fill(date > .now ? .clear : Palette.heat[value == 0 ? 0 : 1 + limits.filter { value > $0 }.count])
                                .overlay { if picked == key { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary, lineWidth: 1.5) } }
                                .frame(width: cell, height: cell)
                                .onHover { inside in
                                    if inside, date <= .now { picked = key } else if picked == key { picked = nil }
                                }
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                if let picked, let date = Days.date(picked) {
                    Text("\(date.formatted(date: .complete, time: .omitted)): \(compact(values[picked] ?? 0)) tokens")
                } else {
                    Text("Hover a day for details")
                }
                Spacer()
                Text("Less")
                ForEach(Palette.heat.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(Palette.heat[i]).frame(width: 10, height: 10)
                }
                Text("More")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily token usage over the last year")
    }

    private func monthLabel(_ week: Date, previous: Date?) -> String {
        let c = Calendar.current
        guard let previous, c.component(.month, from: week) != c.component(.month, from: previous) else { return "" }
        return week.formatted(.dateTime.month(.abbreviated))
    }
}
