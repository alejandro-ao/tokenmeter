import AppKit
import Observation
import ServiceManagement
import SwiftUI
import TokenCore

enum Metric: String, CaseIterable, Identifiable {
    case all, fresh, output
    var id: String { rawValue }
    var name: String {
        switch self {
        case .all: "All tokens"
        case .fresh: "Without cache reads"
        case .output: "Output only"
        }
    }
    func value(_ r: UsageRow) -> Int {
        switch self {
        case .all: r.total
        case .fresh: r.input + r.output + r.cacheWrite
        case .output: r.output
        }
    }
}

enum Span: String, CaseIterable, Identifiable {
    case week = "7D", month = "30D", quarter = "90D", year = "1Y", all = "All"
    var id: String { rawValue }
    var days: Int? {
        switch self {
        case .week: 7
        case .month: 30
        case .quarter: 90
        case .year: 365
        case .all: nil
        }
    }
    /// Bar width that keeps charts readable: daily, weekly, then monthly.
    var grain: Calendar.Component {
        switch self {
        case .week, .month, .quarter: .day
        case .year: .weekOfYear
        case .all: .month
        }
    }
    var grainName: String {
        switch grain {
        case .day: "Daily"
        case .weekOfYear: "Weekly"
        default: "Monthly"
        }
    }
}

struct Point: Identifiable {
    var date: Date
    var series: String
    var value: Double
    var id: String { "\(date.timeIntervalSince1970)|\(series)" }
}

@MainActor @Observable
final class AppModel {
    private(set) var days: [String: [UsageRow]] = [:]
    private(set) var hours: [Int: [UsageRow]] = [:]
    private(set) var today = Days.key(.now)
    private(set) var scanning = false
    private(set) var progress: Double?
    private(set) var lastUpdated: Date?
    private(set) var problem: String?

    var metric = Metric(rawValue: UserDefaults.standard.string(forKey: "metric") ?? "") ?? .all {
        didSet { UserDefaults.standard.set(metric.rawValue, forKey: "metric") }
    }
    var span = Span(rawValue: UserDefaults.standard.string(forKey: "span") ?? "") ?? .month {
        didSet { UserDefaults.standard.set(span.rawValue, forKey: "span") }
    }

    @ObservationIgnored var openDashboard: () -> Void = {}
    @ObservationIgnored private var collector: Collector?
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var sweepNeeded = false
    @ObservationIgnored private var worker: Task<Void, Never>?

    init() {
        do { collector = try Collector(storeURL: databaseURL) } catch { problem = "Can't open the database: \(error)" }
    }

    // MARK: Live updates

    func start() {
        guard watcher == nil, collector != nil else { return }
        watcher = Watcher(directories: Collector.roots(home: .homeDirectory).map(\.directory)) { [weak self] paths, sweep in
            Task { @MainActor in self?.enqueue(paths, sweep: sweep) }
        }
        Task {
            await reload()
            enqueue([], sweep: true)
        }
        // Safety net for anything the watcher missed, such as changes during sleep.
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(600))
                enqueue([], sweep: true)
            }
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reload() }
        }
    }

    func refresh() { enqueue([], sweep: true) }

    private func enqueue(_ paths: Set<String>, sweep: Bool) {
        pending.formUnion(paths)
        sweepNeeded = sweepNeeded || sweep
        guard worker == nil else { return }
        worker = Task {
            while sweepNeeded || !pending.isEmpty {
                let batch: Set<String>? = sweepNeeded ? nil : pending
                (sweepNeeded, pending) = (false, [])
                await scan(batch)
                // Busy agents write constantly; batching keeps this cheap.
                try? await Task.sleep(for: .seconds(3))
            }
            worker = nil
        }
    }

    private func scan(_ paths: Set<String>?) async {
        guard let collector else { return }
        scanning = true
        defer { (scanning, progress) = (false, nil) }
        do {
            let first = days.isEmpty
            let result = try await collector.scan(paths: paths) { [weak self] value in
                Task { @MainActor in if self?.scanning == true, first { self?.progress = value } }
            }
            if first {
                await reload()
            } else {
                for day in result.changedDays { days[day] = try await collector.rows(day: day)[day] }
                today = Days.key(.now)
                if result.changedDays.contains(today) { hours = try await collector.hourly(day: today) }
            }
            lastUpdated = .now
            problem = result.failures.isEmpty ? nil : "\(result.failures.count) logs couldn't be read"
        } catch {
            problem = "Scan failed: \(error)"
        }
    }

    func reload() async {
        guard let collector else { return }
        do {
            today = Days.key(.now)
            days = try await collector.rows()
            hours = try await collector.hourly(day: today)
        } catch { problem = "Can't read the database: \(error)" }
    }

    // MARK: Launch at login

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { try newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch {
                problem = "Couldn't change launch at login: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Queries

    func value(_ rows: [UsageRow]) -> Int { rows.reduce(0) { $0 + metric.value($1) } }
    func total(day: String) -> Int { value(days[day] ?? []) }
    var todayRows: [UsageRow] { days[today] ?? [] }
    var allRows: [UsageRow] { days.values.flatMap { $0 } }

    func dayKey(ago n: Int) -> String {
        Days.key(Calendar.current.date(byAdding: .day, value: -n, to: .now)!)
    }

    /// Rows from `from` days ago up to and including `to` days ago.
    func rows(from: Int, to: Int = 0) -> [UsageRow] {
        (to...from).flatMap { days[dayKey(ago: $0)] ?? [] }
    }

    var spanRows: [UsageRow] {
        guard let n = span.days else { return allRows }
        return rows(from: n - 1)
    }

    var spanStart: Date {
        if let n = span.days { return Calendar.current.startOfDay(for: Days.date(dayKey(ago: n - 1))!) }
        return days.keys.min().flatMap { Days.date($0) } ?? .now
    }

    func ranked<K: Hashable>(_ rows: [UsageRow], by key: (UsageRow) -> K) -> [(key: K, value: Int)] {
        var sums: [K: Int] = [:]
        for r in rows { sums[key(r), default: 0] += metric.value(r) }
        return sums.filter { $0.value > 0 }.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    /// Sums rows into chart buckets. Series outside `keep` fold into "Other".
    func points(
        _ rows: [UsageRow], keep: [String]? = nil, series: (UsageRow) -> String,
        value: ((UsageRow) -> Double)? = nil
    ) -> [Point] {
        let calendar = Calendar.current
        var starts: [String: Date] = [:]
        var sums: [Date: [String: Double]] = [:]
        for r in rows {
            let start = starts[r.day] ?? Days.date(r.day).flatMap { calendar.dateInterval(of: span.grain, for: $0)?.start }
            guard let start else { continue }
            starts[r.day] = start
            var name = series(r)
            if let keep, !keep.contains(name) { name = Palette.other }
            sums[start, default: [:]][name, default: 0] += value?(r) ?? Double(metric.value(r))
        }
        return sums.flatMap { date, s in s.filter { $0.value > 0 }.map { Point(date: date, series: $0.key, value: $0.value) } }
            .sorted { ($0.date, $0.series) < ($1.date, $1.series) }
    }

    /// Consecutive active days ending today (or yesterday, if today has not started yet).
    var streak: Int {
        var n = total(day: today) > 0 ? 0 : 1
        let first = n
        while total(day: dayKey(ago: n)) > 0 { n += 1 }
        return n - first
    }
}
