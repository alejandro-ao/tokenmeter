import SwiftUI
import TokenCore

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", tokens = "Tokens", agents = "Agents", models = "Models", costs = "Costs", projects = "Projects"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .tokens: "chart.bar.xaxis"
        case .agents: "person.2"
        case .models: "cpu"
        case .costs: "dollarsign.circle"
        case .projects: "folder"
        }
    }
}

struct Dashboard: View {
    @Environment(AppModel.self) private var model
    @State private var page: Page? = .overview

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Page.allCases, selection: $page) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                .navigationSplitViewColumnWidth(170)
                .safeAreaInset(edge: .bottom) { StatusLine().padding(12) }
        } detail: {
            PageView(page: page ?? .overview)
                .navigationTitle(page?.rawValue ?? "")
                .toolbar {
                    ToolbarItem {
                        Picker("Period", selection: $model.span) { ForEach(Span.allCases) { Text($0.rawValue).tag($0) } }
                            .pickerStyle(.segmented)
                    }
                    ToolbarItem {
                        Picker("Count", selection: $model.metric) { ForEach(Metric.allCases) { Text($0.name).tag($0) } }
                    }
                }
        }
        .frame(minWidth: 1020, minHeight: 620)
    }
}

struct StatusLine: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 6) {
            if let problem = model.problem {
                Image(systemName: "exclamationmark.triangle"); Text(problem).lineLimit(3)
            } else if let p = model.progress {
                ProgressView(value: p).controlSize(.small); Text("Reading logs")
            } else {
                Image(systemName: "dot.radiowaves.left.and.right")
                Text(model.lastUpdated.map { "Live · \($0.formatted(date: .omitted, time: .shortened))" } ?? "Starting")
            }
            Spacer(minLength: 0)
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

struct PageView: View {
    var page: Page
    var body: some View {
        ScrollView { PageContent(page: page).padding(20) }.background(Palette.page)
    }
}

struct PageContent: View {
    var page: Page
    var body: some View {
        VStack(spacing: 16) {
            switch page {
            case .overview: OverviewPage()
            case .tokens: TokensPage()
            case .agents: AgentsPage()
            case .models: ModelsPage()
            case .costs: CostsPage()
            case .projects: ProjectsPage()
            }
        }
    }
}

private func percent(_ part: Int, of whole: Int) -> String {
    guard whole > 0, part > 0 else { return "0%" }
    let p = Double(part) / Double(whole) * 100
    return p < 1 ? "<1%" : "\(Int(p.rounded()))%"
}

private func dollars(_ v: Double) -> String { v.formatted(.currency(code: "USD").precision(.fractionLength(v < 100 ? 2 : 0)).locale(Locale(identifier: "en_US"))) }

struct OverviewPage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let week = model.value(model.rows(from: 6)), before = model.value(model.rows(from: 13, to: 7))
        let month = model.value(model.rows(from: 29))
        let totals = model.days.mapValues(model.value)
        let peak = totals.max { $0.value < $1.value }
        HStack(spacing: 16) {
            Tile(title: "Today", value: compact(model.value(model.todayRows)),
                note: "\(compact(week / 7)) daily average this week")
            Tile(title: "Last 7 days", value: compact(week),
                note: before > 0 ? "\(week >= before ? "Up" : "Down") from \(compact(before)) the week before" : nil)
            Tile(title: "Last 30 days", value: compact(month), note: "\(model.streak)-day streak")
            Tile(title: "All time", value: compact(totals.values.reduce(0, +)),
                note: peak.flatMap { p in Days.date(p.key).map { "Peak \(compact(p.value)) on \($0.formatted(.dateTime.month(.abbreviated).day()))" } })
        }
        Card("Today by hour") {
            let start = Calendar.current.startOfDay(for: .now)
            TimeChart(
                points: model.hours.flatMap { hour, rows in
                    model.ranked(rows, by: \.agent.name).map {
                        Point(date: Calendar.current.date(byAdding: .hour, value: hour, to: start)!, series: $0.key, value: Double($0.value))
                    }
                }, colors: Palette.agents, grain: .hour, start: start, height: 170)
        }
        Card("Last 12 months") { Heatmap(values: totals) }
        Card("Agents", subtitle: "Share of the selected period") { AgentBars(rows: model.spanRows) }
    }
}

struct AgentBars: View {
    @Environment(AppModel.self) private var model
    var rows: [UsageRow]
    var nameWidth: CGFloat = 110
    var body: some View {
        let ranked = model.ranked(rows, by: \.agent)
        let total = ranked.reduce(0) { $0 + $1.value }
        RankedBars(items: ranked.map {
            .init(id: $0.key.id, name: $0.key.name, detail: percent($0.value, of: total), value: Double($0.value),
                label: compact($0.value), color: Palette.agent($0.key))
        }, nameWidth: nameWidth)
    }
}

struct TokensPage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let rows = model.spanRows
        Card("\(model.span.grainName) usage") {
            TimeChart(points: model.points(rows) { $0.agent.name }, colors: Palette.agents,
                grain: model.span.grain, start: model.spanStart, height: 280)
        }
        HStack(alignment: .top, spacing: 16) {
            Card("Running total") {
                let sums = Dictionary(grouping: rows, by: \.day).mapValues(model.value).sorted { $0.key < $1.key }
                CumulativeChart(points: sums.reduce(into: []) { list, day in
                    if let date = Days.date(day.key) { list.append((date, (list.last?.value ?? 0) + Double(day.value))) }
                })
            }
            Card("By weekday", subtitle: "Average per day") {
                RankedBars(items: weekdays(rows), nameWidth: 90)
            }
        }
        Card("What the tokens were", subtitle: "All tokens, whatever the count setting") {
            let kinds: [(String, Int)] = [
                ("Cache reads", rows.reduce(0) { $0 + $1.cacheRead }), ("Cache writes", rows.reduce(0) { $0 + $1.cacheWrite }),
                ("Input", rows.reduce(0) { $0 + $1.input }), ("Output", rows.reduce(0) { $0 + $1.output }),
                ("Recovered, no breakdown", rows.reduce(0) { $0 + $1.unsplit }),
            ].filter { $0.1 > 0 }
            let total = kinds.reduce(0) { $0 + $1.1 }
            RankedBars(items: kinds.map {
                .init(id: $0.0, name: $0.0, detail: percent($0.1, of: total), value: Double($0.1), label: compact($0.1))
            }, nameWidth: 190)
        }
    }

    private func weekdays(_ rows: [UsageRow]) -> [RankedBars.Item] {
        let c = Calendar.current
        var count = [Int](repeating: 0, count: 7), sum = count
        var day = model.spanStart
        while day <= .now {
            count[c.component(.weekday, from: day) - 1] += 1
            day = c.date(byAdding: .day, value: 1, to: day)!
        }
        for (key, list) in Dictionary(grouping: rows, by: \.day) {
            if let d = Days.date(key) { sum[c.component(.weekday, from: d) - 1] += model.value(list) }
        }
        return (0..<7).map { (c.firstWeekday - 1 + $0) % 7 }.map { i in
            let average = count[i] > 0 ? sum[i] / count[i] : 0
            return .init(id: "\(i)", name: c.weekdaySymbols[i], value: Double(average), label: compact(average))
        }
    }
}

struct AgentsPage: View {
    @Environment(AppModel.self) private var model
    @State private var share = false
    var body: some View {
        let rows = model.spanRows
        Card("\(model.span.grainName) usage by agent") {
            Picker("Scale", selection: $share) { Text("Tokens").tag(false); Text("Share").tag(true) }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
        } content: {
            TimeChart(points: model.points(rows) { $0.agent.name }, colors: Palette.agents,
                grain: model.span.grain, start: model.spanStart, share: share, height: 260)
        }
        Card("Agents") {
            let total = model.value(rows)
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 9) {
                GridRow {
                    Text("Agent").gridColumnAlignment(.leading)
                    ForEach(["Tokens", "Share", "Subagents", "Input", "Output", "Cache reads", "Cache writes", "Active days", "Models"], id: \.self) { Text($0) }
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(model.ranked(rows, by: \.agent), id: \.key) { agent, value in
                    let own = rows.filter { $0.agent == agent }
                    Divider()
                    GridRow {
                        HStack(spacing: 7) {
                            Circle().fill(Palette.agent(agent)).frame(width: 9, height: 9)
                            Text(agent.name)
                        }
                        Text(compact(value)).fontWeight(.medium)
                        Text(percent(value, of: total))
                        Text(percent(model.value(own.filter(\.isSubagent)), of: value))
                        Text(compact(own.reduce(0) { $0 + $1.input }))
                        Text(compact(own.reduce(0) { $0 + $1.output }))
                        Text(compact(own.reduce(0) { $0 + $1.cacheRead }))
                        Text(compact(own.reduce(0) { $0 + $1.cacheWrite }))
                        Text("\(Set(own.map(\.day)).count)")
                        Text("\(Set(own.map(\.modelKey)).count)")
                    }
                    .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct ModelsPage: View {
    @Environment(AppModel.self) private var model
    @State private var agent: Agent?
    var body: some View {
        let rows = model.spanRows.filter { agent == nil || $0.agent == agent }
        let ranked = model.ranked(rows, by: \.modelKey)
        let total = ranked.reduce(0) { $0 + $1.value }
        let top = ranked.prefix(6).map(\.key)
        Card("\(model.span.grainName) usage by model", subtitle: "Six most used, rest grouped as Other") {
            Picker("Agent", selection: $agent) {
                Text("All agents").tag(Agent?.none)
                ForEach(Agent.allCases) { Text($0.name).tag(Agent?.some($0)) }
            }
            .labelsHidden().fixedSize()
        } content: {
            TimeChart(points: model.points(rows, keep: top) { $0.modelKey },
                colors: Palette.assign(top, ranking: model.ranked(model.allRows, by: \.modelKey).map(\.key)),
                grain: model.span.grain, start: model.spanStart, height: 280)
        }
        Card("Models", subtitle: "\(ranked.count) used in this period\(ranked.count > 25 ? ", top 25 shown" : "")") {
            RankedBars(items: ranked.prefix(25).map {
                .init(id: $0.key, name: $0.key, detail: percent($0.value, of: total), value: Double($0.value), label: compact($0.value))
            }, nameWidth: 340)
        }
    }
}

struct CostsPage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let rows = model.spanRows.filter { $0.cost > 0 }
        let sums = Dictionary(grouping: rows, by: \.modelKey).mapValues { $0.reduce(0) { $0 + $1.cost } }.sorted { $0.value > $1.value }
        HStack(spacing: 16) {
            Tile(title: "Recorded cost", value: dollars(sums.reduce(0) { $0 + $1.value }), note: "Selected period")
            Tile(title: "All time", value: dollars(model.allRows.reduce(0) { $0 + $1.cost }), note: "Only what agents logged, no price estimates")
        }
        Card("\(model.span.grainName) recorded cost") {
            TimeChart(points: model.points(rows, series: { $0.agent.name }, value: { $0.cost }), colors: Palette.agents,
                grain: model.span.grain, start: model.spanStart, format: dollars)
        }
        if !sums.isEmpty {
            Card("Cost by model") {
                RankedBars(items: sums.prefix(20).map { .init(id: $0.key, name: $0.key, value: $0.value, label: dollars($0.value)) }, nameWidth: 340)
            }
        }
    }
}

struct ProjectsPage: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    var body: some View {
        let rows = model.spanRows
        let ranked = model.ranked(rows, by: \.project)
        let top = ranked.prefix(6).map(\.key)
        Card("\(model.span.grainName) usage by project", subtitle: "Six most active, rest grouped as Other") {
            TimeChart(points: model.points(rows, keep: top) { $0.project },
                colors: Palette.assign(top, ranking: model.ranked(model.allRows, by: \.project).map(\.key)),
                grain: model.span.grain, start: model.spanStart, height: 260)
        }
        Card("Projects", subtitle: "\(ranked.count) in this period, by folder name") {
            TextField("Search projects", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
        } content: {
            let groups = Dictionary(grouping: rows, by: \.project)
            let shown = ranked.filter { search.isEmpty || $0.key.localizedCaseInsensitiveContains(search) }.prefix(40)
            Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 7) {
                GridRow {
                    Text("Project").gridColumnAlignment(.leading)
                    Text("Tokens")
                    ForEach(Agent.allCases) { Text($0.name) }
                    Text("Active days")
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(shown, id: \.key) { project, value in
                    let own = groups[project] ?? []
                    Divider()
                    GridRow {
                        Text(project).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text(compact(value)).fontWeight(.medium)
                        ForEach(Agent.allCases) { a in
                            let v = model.value(own.filter { $0.agent == a })
                            Text(v > 0 ? compact(v) : "–").foregroundStyle(v > 0 ? .primary : .tertiary)
                        }
                        Text("\(Set(own.map(\.day)).count)")
                    }
                    .monospacedDigit()
                }
            }
            if shown.count < ranked.count, search.isEmpty {
                Text("Top \(shown.count) shown. Search to find others.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
