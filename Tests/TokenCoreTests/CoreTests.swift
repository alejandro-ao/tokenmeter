import Foundation
import Testing
@testable import TokenCore

/// A throwaway home folder with its own database.
final class Sandbox {
    let home = URL.temporaryDirectory.appending(path: "tokenmeter-\(UUID().uuidString)").resolvingSymlinksInPath()
    var utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }()
    deinit { try? FileManager.default.removeItem(at: home) }

    func write(_ path: String, _ text: String, append: Bool = false) throws {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if append, let h = try? FileHandle(forWritingTo: url) {
            try h.seekToEnd(); try h.write(contentsOf: Data(text.utf8)); try h.close()
        } else {
            try Data(text.utf8).write(to: url)
        }
    }
    func collector() throws -> Collector {
        try Collector(storeURL: home.appending(path: "db/usage.sqlite3"), home: home, calendar: utc)
    }
}

func all(_ c: Collector) async throws -> [UsageRow] { try await c.rows().values.flatMap { $0 } }

func codex(_ input: Int, _ cached: Int, _ output: Int, last: (Int, Int, Int), at s: Int = 1) -> String {
    let u = { (i: Int, c: Int, o: Int) in "{\"input_tokens\":\(i),\"cached_input_tokens\":\(c),\"output_tokens\":\(o)}" }
    return "{\"type\":\"event_msg\",\"timestamp\":\"2026-01-01T00:00:0\(s)Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":\(u(input, cached, output)),\"last_token_usage\":\(u(last.0, last.1, last.2))}}}\n"
}
let codexHead = """
    {"type":"session_meta","timestamp":"2026-01-01T00:00:00Z","payload":{"id":"s","model_provider":"openai","cwd":"/work/gamma"}}
    {"type":"turn_context","timestamp":"2026-01-01T00:00:00Z","payload":{"model":"gpt-test"}}

    """

@Test func piAndTau() async throws {
    let box = Sandbox()
    let text = """
        {"type":"session_info","id":"s1","cwd":"/work/alpha","timestamp":"2026-01-01T00:00:00Z"}
        {"type":"message","id":"m1","timestamp":"2026-01-02T12:00:00Z","message":{"role":"assistant","provider":"anthropic","model":"m","usage":{"input":10,"output":5,"cacheRead":3,"cacheWrite":2,"reasoning":1,"cost":{"total":0.42}}}}

        """
    try box.write(".pi/agent/sessions/p/a.jsonl", text)
    try box.write(".tau/sessions/p/a.jsonl", text)
    try box.write(".tau/sessions/p/index.jsonl", text)
    try box.write(".tau/subagents/p/t/agent-1.jsonl", """
        {"isSidechain":true,"type":"assistant","timestamp":"2026-01-03T12:00:00Z","cwd":"/work/beta","message":{"role":"assistant","provider":"openai","model":"g","responseId":"r1","usage":{"input":12,"output":6,"cacheRead":4,"cacheWrite":2}}}

        """)
    let c = try box.collector()
    _ = try await c.scan()
    let rows = try await all(c)
    #expect(rows.count == 3)
    let piRow = rows.first { $0.agent == .pi }
    let pi = try #require(piRow)
    #expect(pi.total == 20 && pi.cost == 0.42 && pi.project == "alpha" && pi.day == "2026-01-02")
    let subRow = rows.first { $0.isSubagent }
    let sub = try #require(subRow)
    #expect(sub.total == 24 && sub.project == "beta" && sub.agent == .tau)
}

@Test func claudeStreamingSnapshotsMergeAcrossScans() async throws {
    let box = Sandbox()
    let line = { (out: Int) in
        "{\"type\":\"assistant\",\"sessionId\":\"s\",\"requestId\":\"r\",\"timestamp\":\"2026-01-01T00:00:00Z\",\"message\":{\"id\":\"m\",\"model\":\"c\",\"usage\":{\"input_tokens\":10,\"output_tokens\":\(out)}}}\n"
    }
    try box.write(".claude/projects/p/s.jsonl", line(5))
    let c = try box.collector()
    _ = try await c.scan()
    try box.write(".claude/projects/p/s.jsonl", line(50), append: true)
    let second = try await c.scan()
    #expect(second.events == 1)  // resumed, did not re-read the first line
    #expect(try await all(c).map(\.total) == [60])
}

@Test func codexDeltasResumeAndIgnoreRepeats() async throws {
    let box = Sandbox()
    let path = ".codex/sessions/2026/01/01/rollout-x.jsonl"
    try box.write(path, codexHead + codex(100, 20, 10, last: (100, 20, 10)))
    let c = try box.collector()
    _ = try await c.scan()
    // A fresh collector must restore the counters from the database.
    let again = try box.collector()
    let next = codex(130, 25, 15, last: (30, 5, 5), at: 2)
    try box.write(path, next + next, append: true)
    _ = try await again.scan()
    let rows = try await all(again)
    let row = try #require(rows.first)
    #expect(row.total == 145 && row.cacheRead == 25 && row.model == "gpt-test" && row.project == "gamma")
}

@Test func codexForkReplayCountsOnce() async throws {
    let box = Sandbox()
    let shared = codexHead + codex(100, 20, 10, last: (100, 20, 10))
    try box.write(".codex/sessions/a/rollout-1.jsonl", shared)
    try box.write(".codex/sessions/a/rollout-2.jsonl", codexHead + shared + codex(150, 20, 20, last: (50, 0, 10), at: 3))
    let c = try box.collector()
    _ = try await c.scan()
    #expect(try await all(c).reduce(0) { $0 + $1.total } == 170)
}

@Test func compressionArchivingAndDeletionKeepHistory() async throws {
    let box = Sandbox()
    let plain = box.home.appending(path: ".codex/sessions/a/rollout-1.jsonl")
    try box.write(".codex/sessions/a/rollout-1.jsonl", codexHead + codex(100, 20, 10, last: (100, 20, 10)))
    let c = try box.collector()
    _ = try await c.scan()
    let archive = box.home.appending(path: ".codex/archived_sessions/rollout-1.jsonl.zst")
    try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
    let zstd = try Process.run(URL(filePath: "/opt/homebrew/bin/zstd"), arguments: ["-q", "--rm", plain.path, "-o", archive.path])
    zstd.waitUntilExit()
    let moved = try await c.scan()
    #expect(moved.filesRead == 1 && moved.events == 1 && moved.failures.isEmpty)
    #expect(try await all(c).map(\.total) == [110])
    try FileManager.default.removeItem(at: archive)
    _ = try await c.scan()
    #expect(try await all(c).map(\.total) == [110])
}

@Test func unfinishedLineIsPickedUpLater() async throws {
    let box = Sandbox()
    let line = "{\"type\":\"message\",\"id\":\"m1\",\"timestamp\":\"2026-01-02T12:00:00Z\",\"message\":{\"role\":\"assistant\",\"model\":\"m\",\"usage\":{\"input\":10,\"output\":5}}}\n"
    try box.write(".pi/agent/sessions/p/a.jsonl", String(line.prefix(80)))
    let c = try box.collector()
    #expect(try await c.scan().events == 0)
    try box.write(".pi/agent/sessions/p/a.jsonl", String(line.dropFirst(80)), append: true)
    #expect(try await c.scan().events == 1)
}

@Test func projectNames() {
    #expect(JSON.project("/work/alpha/") == "alpha")
    #expect(JSON.project("/work/alpha/.claude/worktrees/fix-abc123/src") == "alpha")
    #expect(JSON.project("/") == nil)
}

@Test func compactNumbers() {
    #expect(compact(999) == "999" && compact(75_000_000) == "75M" && compact(1_340_000_000) == "1.3B")
}

@Test func timestamps() {
    #expect(JSON.iso("1970-01-01T00:00:00Z") == 0)
    #expect(JSON.iso("2026-01-02T03:04:05.250+02:00") == JSON.iso("2026-01-02T01:04:05.250Z"))
    #expect(JSON.iso("2026-01-02T03:04:05") == 1_767_323_045)
    #expect(JSON.iso("nope") == nil)
    #expect(JSON.time(1_767_323_045_000.0) == 1_767_323_045)
}
