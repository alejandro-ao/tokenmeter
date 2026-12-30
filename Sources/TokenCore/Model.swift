import CryptoKit
import Foundation

public enum Agent: String, CaseIterable, Codable, Sendable, Identifiable {
    // Order is the fixed chart/stack order.
    case codex, claude, pi, tau
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .pi: "Pi"
        case .tau: "Tau"
        }
    }
}

public struct UsageEvent: Equatable, Sendable {
    public var id: Data
    public var timestamp: Double
    public var agent: Agent
    public var provider: String
    public var model: String
    public var project: String
    public var isSubagent: Bool
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    /// Subset of output for most agents, so it is never added to the total.
    public var reasoning = 0
    public var cost = 0.0

    public var total: Int { input + output + cacheRead + cacheWrite }

    /// Same recipe as tokenlog, so ids from its database line up with ours.
    static func makeID(_ parts: String...) -> Data {
        Data(SHA256.hash(data: Data(parts.joined(separator: "\0").utf8)))
    }
}

/// One aggregated slice of a day. All dashboard numbers are sums of these.
public struct UsageRow: Sendable, Hashable {
    public var day: String
    public var agent: Agent
    public var isSubagent: Bool
    public var provider: String
    public var model: String
    public var project: String
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    /// Recovered totals with no input/output/cache breakdown.
    public var unsplit = 0
    public var cost = 0.0
    public var messages = 0

    public var total: Int { input + output + cacheRead + cacheWrite + unsplit }
    public var modelKey: String { "\(provider):\(model)" }
}

public enum Days {
    /// `yyyy-MM-dd` in the given calendar's time zone.
    public static func key(_ date: Date, _ calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public static func date(_ key: String, _ calendar: Calendar = .current) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}

public func compact(_ value: Int) -> String {
    for (unit, divisor) in [("T", 1e12), ("B", 1e9), ("M", 1e6), ("K", 1e3)] where Double(value) >= divisor {
        let n = Double(value) / divisor
        let text = String(format: n < 100 ? "%.1f" : "%.0f", n)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + unit
    }
    return value.formatted()
}
