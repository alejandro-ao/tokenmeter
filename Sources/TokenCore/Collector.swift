import Foundation

public struct ScanResult: Sendable {
    public var filesFound = 0
    public var filesRead = 0
    public var events = 0
    public var failures: [String] = []
    public var changedDays: Set<String> = []
}

/// Finds session logs, reads whatever is new in them, and stores it.
public actor Collector {
    public static func roots(home: URL) -> [(agent: Agent, directory: String)] {
        let folders: [(Agent, String)] = [
            (.claude, ".claude/projects"), (.claude, ".claude/transcripts"),
            (.codex, ".codex/sessions"), (.codex, ".codex/archived_sessions"),
            (.pi, ".pi/agent/sessions"), (.tau, ".tau/sessions"), (.tau, ".tau/subagents"),
        ]
        return folders.map { ($0.0, home.appending(path: $0.1).resolvingSymlinksInPath().path) }
    }

    private let store: Store
    private let home: URL
    private let calendar: Calendar
    private var known: [String: FileRecord]

    public init(
        storeURL: URL, home: URL = .homeDirectory, calendar: Calendar = .autoupdatingCurrent
    ) throws {
        store = try Store(url: storeURL)
        self.home = home
        self.calendar = calendar
        known = try store.files()
    }

    public func rows(day: String? = nil) throws -> [String: [UsageRow]] { try store.rows(day: day) }
    public func hourly(day: String) throws -> [Int: [UsageRow]] { try store.hourly(day: day, calendar: calendar) }

    // MARK: Discovery

    private struct Candidate: Sendable {
        var key: String
        var agent: Agent
        var path: String
        var size: Int64
        var mtime: Double
        var inode: UInt64
    }

    private func candidate(_ path: String, _ agent: Agent) -> Candidate? {
        let name = (path as NSString).lastPathComponent
        guard name.hasSuffix(".jsonl") || (agent == .codex && name.hasSuffix(".jsonl.zst")),
            name != "index.jsonl"
        else { return nil }
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Candidate(
            // Codex compresses and archives logs in place, so identify them by name, not location.
            key: agent == .codex ? "codex:\(SessionParser.stem(path))" : path,
            agent: agent, path: path, size: info.st_size,
            mtime: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9,
            inode: UInt64(info.st_ino))
    }

    private func discover(_ paths: Set<String>?) -> [Candidate] {
        let roots = Self.roots(home: home)
        var found: [String: Candidate] = [:]
        func add(_ path: String, _ agent: Agent) {
            guard let c = candidate(path, agent) else { return }
            // Mid-compression both copies exist; the plain one is authoritative until it goes.
            if let other = found[c.key], !other.path.hasSuffix(".zst") { return }
            found[c.key] = c
        }
        if let paths {
            for path in paths {
                if let root = roots.first(where: { path.hasPrefix($0.directory + "/") }) { add(path, root.agent) }
            }
        } else {
            for root in roots {
                guard let walker = FileManager.default.enumerator(atPath: root.directory) else { continue }
                while let relative = walker.nextObject() as? String {
                    if relative.hasSuffix(".jsonl") || relative.hasSuffix(".jsonl.zst") {
                        add(root.directory + "/" + relative, root.agent)
                    }
                }
            }
        }
        return found.values.sorted { ($0.agent.rawValue, $0.key) < ($1.agent.rawValue, $1.key) }
    }

    // MARK: Scanning

    /// Reads new data. `paths` limits the scan to files a watcher reported; nil sweeps everything.
    public func scan(
        paths: Set<String>? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ScanResult {
        var result = ScanResult()
        let candidates = discover(paths)
        result.filesFound = candidates.count
        let changed = candidates.filter { c in
            guard let k = known[c.key] else { return true }
            return k.size != c.size || k.mtime != c.mtime || k.path != c.path || k.inode != c.inode
        }
        guard !changed.isEmpty else { return result }

        // Parse in parallel, but store in order so results never depend on timing.
        let width = min(changed.count, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
        var waiting: [Int: Outcome] = [:]
        var nextToStore = 0
        try await withThrowingTaskGroup(of: (Int, Outcome).self) { group in
            var next = 0
            func launch() {
                guard next < changed.count else { return }
                let (index, item) = (next, changed[next])
                let previous = known[item.key]
                next += 1
                group.addTask(priority: .utility) { (index, Self.read(item, previous: previous)) }
            }
            for _ in 0..<width { launch() }
            while let (index, outcome) = try await group.next() {
                waiting[index] = outcome
                launch()
                guard waiting[nextToStore] != nil else { continue }
                try store.transaction {
                    while let ready = waiting.removeValue(forKey: nextToStore) {
                        nextToStore += 1
                        switch ready {
                        case .failed(let message): result.failures.append(message)
                        case .parsed(let events, let record):
                            result.changedDays.formUnion(try store.upsert(events, calendar: calendar))
                            try store.save(record)
                            known[record.key] = record
                            result.filesRead += 1
                            result.events += events.count
                        }
                    }
                }
                progress?(Double(nextToStore) / Double(changed.count))
            }
        }
        return result
    }

    private enum Outcome: Sendable {
        case parsed([UsageEvent], FileRecord)
        case failed(String)
    }

    private static func read(_ file: Candidate, previous: FileRecord?) -> Outcome {
        var start: UInt64 = 0
        var state: ParserState?
        // Logs are append-only in practice, so continue where we left off when that is provably safe.
        if let previous, previous.path == file.path, previous.inode == file.inode,
            !file.path.hasSuffix(".zst"), file.size >= Int64(previous.offset),
            tail(file.path, before: previous.offset) == previous.tail {
            start = previous.offset
            state = previous.state
        }
        var parser = SessionParser(agent: file.agent, path: file.path, fallbackTime: file.mtime, state: state)
        var resumeState = parser.state
        var events: [UsageEvent] = []
        do {
            let end = try LineReader.read(path: file.path, from: start) { line, complete in
                if let event = parser.parse(line: line) { events.append(event) }
                if complete { resumeState = parser.state }
            }
            return .parsed(events, FileRecord(
                key: file.key, path: file.path, size: file.size, mtime: file.mtime, inode: file.inode,
                offset: end, state: resumeState, tail: tail(file.path, before: end)))
        } catch {
            return .failed("\(file.path): \(error)")
        }
    }

    private static func tail(_ path: String, before offset: UInt64) -> Data {
        guard !path.hasSuffix(".zst"), offset > 0, let handle = FileHandle(forReadingAtPath: path)
        else { return Data() }
        defer { try? handle.close() }
        let count = min(offset, 128)
        try? handle.seek(toOffset: offset - count)
        return (try? handle.read(upToCount: Int(count))) ?? Data()
    }
}
