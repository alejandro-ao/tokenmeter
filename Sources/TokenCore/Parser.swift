import Foundation

/// Everything needed to resume parsing a file part-way through.
struct ParserState: Codable, Equatable {
    var line = 0
    var sessionID: String
    var project: String
    var provider = "openai"
    var model = "unknown"
    var isSubagent = false
    /// Codex cumulative counters: input, output, cached, reasoning.
    var previousTotal: [Int]?
}

struct SessionParser {
    let agent: Agent
    let path: String
    let stem: String
    let fallbackTime: Double
    var state: ParserState

    init(agent: Agent, path: String, fallbackTime: Double, state: ParserState? = nil) {
        self.agent = agent
        self.path = path
        self.fallbackTime = fallbackTime
        stem = Self.stem(path)
        let parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        self.state = state ?? ParserState(
            sessionID: stem, project: agent == .codex || parent.isEmpty ? "unknown" : parent)
    }

    /// File name without `.jsonl` / `.jsonl.zst`. For Codex this survives compression and archiving.
    static func stem(_ path: String) -> String {
        var name = (path as NSString).lastPathComponent
        for suffix in [".zst", ".jsonl"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
        return name
    }

    mutating func parse(line bytes: UnsafeRawBufferPointer) -> UsageEvent? {
        state.line += 1
        // Cheap byte checks first: the vast majority of lines carry no usage.
        let relevant = switch agent {
        case .pi, .tau: bytes.contains("\"usage\"") || bytes.contains("\"session")
        case .claude: bytes.contains("\"usage\"")
        case .codex:
            bytes.contains("token_count") || bytes.contains("session_meta") || bytes.contains("turn_context")
        }
        guard relevant, let base = bytes.baseAddress else { return nil }
        return autoreleasepool {
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none)
            guard let entry = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return switch agent {
            case .pi, .tau: parsePiTau(entry)
            case .claude: parseClaude(entry)
            case .codex: parseCodex(entry)
            }
        }
    }

    // MARK: Pi and Tau

    private mutating func parsePiTau(_ entry: [String: Any]) -> UsageEvent? {
        let type = entry["type"] as? String
        let sidechain = JSON.isTrue(entry["isSidechain"])
        if type == "session" || type == "session_info" {
            state.sessionID = JSON.string(entry["id"]) ?? state.sessionID
            state.project = JSON.project(entry["cwd"]) ?? state.project
            return nil
        }
        if sidechain { state.project = JSON.project(entry["cwd"]) ?? state.project }
        guard type == "message" || (sidechain && type == "assistant"),
            let message = entry["message"] as? [String: Any], message["role"] as? String == "assistant",
            let usage = message["usage"] as? [String: Any],
            let model = message["model"] as? String, !model.isEmpty
        else { return nil }
        let key = JSON.string(entry["id"]) ?? JSON.string(message["responseId"]) ?? String(state.line)
        return UsageEvent(
            id: UsageEvent.makeID(agent.rawValue, sidechain ? path : state.sessionID, key),
            timestamp: JSON.time(entry["timestamp"]) ?? JSON.time(message["timestamp"]) ?? fallbackTime,
            agent: agent,
            provider: JSON.string(message["provider"]) ?? "unknown",
            model: model, project: state.project, isSubagent: sidechain,
            input: JSON.int(usage["input"]), output: JSON.int(usage["output"]),
            cacheRead: JSON.int(usage["cacheRead"]), cacheWrite: JSON.int(usage["cacheWrite"]),
            reasoning: JSON.int(usage["reasoning"]), cost: JSON.cost(usage["cost"]))
    }

    // MARK: Claude Code

    /// Streaming writes several snapshots of one message; they share an id and the store keeps the max.
    private func parseClaude(_ entry: [String: Any]) -> UsageEvent? {
        guard let type = entry["type"] as? String, type == "assistant" || type == "message",
            let message = entry["message"] as? [String: Any],
            let usage = message["usage"] as? [String: Any],
            let model = message["model"] as? String, !model.isEmpty
        else { return nil }
        let messageID = JSON.string(message["id"]) ?? "line-\(state.line)"
        let requestID = JSON.string(entry["requestId"]) ?? ""
        return UsageEvent(
            id: UsageEvent.makeID("claude", JSON.string(entry["sessionId"]) ?? stem, "\(messageID):\(requestID)"),
            timestamp: JSON.time(entry["timestamp"]) ?? fallbackTime,
            agent: .claude,
            provider: JSON.string(message["provider"]) ?? JSON.string(entry["provider"]) ?? "anthropic",
            model: model, project: JSON.project(entry["cwd"]) ?? state.project,
            isSubagent: JSON.isTrue(entry["isSidechain"]) || JSON.string(entry["agentId"]) != nil,
            input: JSON.int(usage["input_tokens"]), output: JSON.int(usage["output_tokens"]),
            cacheRead: JSON.int(usage["cache_read_input_tokens"]),
            cacheWrite: JSON.int(usage["cache_creation_input_tokens"]),
            reasoning: JSON.int(usage["reasoning_tokens"]), cost: JSON.cost(usage["cost"]))
    }

    // MARK: Codex

    private mutating func parseCodex(_ entry: [String: Any]) -> UsageEvent? {
        let payload = entry["payload"] as? [String: Any] ?? [:]
        if entry["type"] as? String == "session_meta" {
            state.sessionID = JSON.string(payload["id"]) ?? state.sessionID
            state.provider = JSON.string(payload["model_provider"]) ?? state.provider
            state.project = JSON.project(payload["cwd"]) ?? state.project
            let source = payload["source"] as? [String: Any]
            state.isSubagent = source?["subagent"] != nil || payload["thread_source"] as? String == "subagent"
        }
        if let model = Self.findModel(payload) ?? Self.findModel(entry) { state.model = model }

        guard payload["type"] as? String == "token_count", let info = payload["info"] as? [String: Any]
        else { return nil }
        let total = Self.counts(info["total_token_usage"])
        let last = Self.counts(info["last_token_usage"])
        var counts = last
        if let total {
            if let previous = state.previousTotal {
                let delta = zip(total, previous).map { $0 - $1 }
                // A counter going backwards means it was reset; trust the last turn instead.
                if delta.allSatisfy({ $0 >= 0 }) { counts = delta }
            } else {
                counts = last ?? total
            }
            state.previousTotal = total
        }
        guard let counts, counts.contains(where: { $0 > 0 }) else { return nil }

        // Codex counts cached input inside input; split it so buckets add up like the other agents.
        let cached = min(counts[2], counts[0])
        // Forked and subagent sessions replay their parent's counters into a new file. Identifying
        // an event by the counters themselves, not the file, makes those replays collapse into one.
        let text = { (c: [Int]) in c.map(String.init).joined(separator: ",") }
        let key = total.map { "\(text($0))|\(last.map(text) ?? "")" } ?? "\(stem)|line-\(state.line)"
        return UsageEvent(
            id: UsageEvent.makeID("codex", key),
            timestamp: JSON.time(entry["timestamp"]) ?? fallbackTime,
            agent: .codex, provider: state.provider, model: state.model, project: state.project,
            isSubagent: state.isSubagent,
            input: counts[0] - cached, output: counts[1], cacheRead: cached, cacheWrite: 0,
            reasoning: counts[3],
            cost: JSON.cost(info["cost"] ?? payload["cost"]))
    }

    private static func findModel(_ value: Any?) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        for key in ["model", "model_name"] {
            if let model = dict[key] as? String, !model.isEmpty { return model }
        }
        return findModel(dict["model_info"])
    }

    private static func counts(_ value: Any?) -> [Int]? {
        guard let d = value as? [String: Any] else { return nil }
        return [
            JSON.int(d["input_tokens"]), JSON.int(d["output_tokens"]),
            max(JSON.int(d["cached_input_tokens"]), JSON.int(d["cache_read_input_tokens"])),
            JSON.int(d["reasoning_output_tokens"]),
        ]
    }
}

/// Tolerant readers: session formats are not stable APIs.
enum JSON {
    static func isBool(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    static func isTrue(_ value: Any?) -> Bool { isBool(value) && (value as! NSNumber).boolValue }

    static func string(_ value: Any?) -> String? {
        if let s = value as? String { return s.isEmpty ? nil : s }
        if let n = value as? NSNumber, !isBool(n) { return n.stringValue }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if isBool(value) { return nil }
        let d = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return d.flatMap { $0.isFinite ? $0 : nil }
    }

    static func int(_ value: Any?) -> Int { double(value).map { Int(min(max(0, $0), 1e15)) } ?? 0 }

    static func cost(_ value: Any?) -> Double {
        max(0, double((value as? [String: Any])?["total"] ?? value) ?? 0)
    }

    static func project(_ value: Any?) -> String? {
        guard var s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        // Work in a Claude worktree belongs to the repo the worktree came from.
        if let worktree = s.range(of: "/.claude/worktrees/") { s = String(s[..<worktree.lowerBound]) }
        let name = (s as NSString).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    static func time(_ value: Any?) -> Double? {
        if let s = value as? String { return iso(s) }
        guard let n = double(value), n > 0 else { return nil }
        return n > 10_000_000_000 ? n / 1000 : n
    }

    /// `2026-01-02T03:04:05[.fraction][Z|±hh:mm]`; no offset means UTC.
    static func iso(_ text: String) -> Double? {
        let b = Array(text.utf8)
        func num(_ i: Int, _ n: Int) -> Int? {
            guard i + n <= b.count else { return nil }
            var v = 0
            for k in i..<(i + n) {
                guard b[k] >= 48, b[k] <= 57 else { return nil }
                v = v * 10 + Int(b[k] - 48)
            }
            return v
        }
        guard b.count >= 19, let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
            let h = num(11, 2), let mi = num(14, 2), let s = num(17, 2), (1...12).contains(mo)
        else { return nil }
        var i = 19
        var fraction = 0.0
        if i < b.count, b[i] == 46 {
            i += 1
            var scale = 0.1
            while i < b.count, b[i] >= 48, b[i] <= 57 {
                fraction += Double(b[i] - 48) * scale
                scale /= 10
                i += 1
            }
        }
        var offset = 0
        if i < b.count, b[i] == 43 || b[i] == 45, let oh = num(i + 1, 2) {
            let om = num(i + 4, 2) ?? num(i + 3, 2) ?? 0
            offset = (oh * 3600 + om * 60) * (b[i] == 45 ? -1 : 1)
        }
        // Days from civil date (Howard Hinnant's algorithm).
        let yy = mo <= 2 ? y - 1 : y
        let era = yy / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
        return Double(days * 86400 + h * 3600 + mi * 60 + s - offset) + fraction
    }
}
