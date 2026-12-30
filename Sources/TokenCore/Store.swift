import Foundation
import SQLite3

public struct StoreError: Error, CustomStringConvertible { public let description: String }

struct FileRecord: Equatable {
    var key: String
    var path: String
    var size: Int64
    var mtime: Double
    var inode: UInt64
    /// Where to resume, and the parser state at that point.
    var offset: UInt64
    var state: ParserState
    /// Fingerprint of the bytes just before `offset`; if it changes the file was rewritten.
    var tail: Data
}

/// Permanent usage history. Rows are only ever added or raised, never deleted:
/// agents clean up their own logs, and this database must outlive them.
public final class Store {
    private var db: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]

    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Tokenmeter/usage.sqlite3")
    }

    public init(url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw failure("open") }
        sqlite3_busy_timeout(db, 5000)
        try exec("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS events (
                id BLOB PRIMARY KEY,
                ts REAL NOT NULL,
                day TEXT NOT NULL,
                agent TEXT NOT NULL,
                provider TEXT NOT NULL,
                model TEXT NOT NULL,
                project TEXT NOT NULL,
                is_subagent INTEGER NOT NULL,
                input INTEGER NOT NULL,
                output INTEGER NOT NULL,
                cache_read INTEGER NOT NULL,
                cache_write INTEGER NOT NULL,
                reasoning INTEGER NOT NULL,
                cost REAL NOT NULL
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS events_day ON events(day);
            CREATE TABLE IF NOT EXISTS files (
                key TEXT PRIMARY KEY, path TEXT NOT NULL, size INTEGER NOT NULL, mtime REAL NOT NULL,
                inode INTEGER NOT NULL, offset INTEGER NOT NULL, state BLOB NOT NULL, tail BLOB NOT NULL
            );
            -- Daily totals recovered from old reports whose logs are gone. No token breakdown.
            CREATE TABLE IF NOT EXISTS recovered (
                day TEXT NOT NULL, agent TEXT NOT NULL, provider TEXT NOT NULL, model TEXT NOT NULL,
                total INTEGER NOT NULL, PRIMARY KEY (day, agent, provider, model)
            );
            """)
    }

    deinit {
        cache.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(db)
    }

    // MARK: Writing

    /// Inserts events, merging any with the same id by taking the larger counts.
    /// Returns the days whose totals may have changed.
    @discardableResult
    func upsert(_ events: [UsageEvent], calendar: Calendar) throws -> Set<String> {
        var days: Set<String> = []
        let insert = try statement("""
            INSERT INTO events VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET
                day = CASE WHEN excluded.ts < ts THEN excluded.day ELSE day END,
                ts = min(ts, excluded.ts),
                input = max(input, excluded.input), output = max(output, excluded.output),
                cache_read = max(cache_read, excluded.cache_read),
                cache_write = max(cache_write, excluded.cache_write),
                reasoning = max(reasoning, excluded.reasoning), cost = max(cost, excluded.cost)
            WHERE excluded.ts < ts OR excluded.input > input OR excluded.output > output
                OR excluded.cache_read > cache_read OR excluded.cache_write > cache_write
                OR excluded.reasoning > reasoning OR excluded.cost > cost
            """)
        let existing = try statement("SELECT day FROM events WHERE id = ?")
        for e in events {
            let day = Days.key(Date(timeIntervalSince1970: e.timestamp), calendar)
            bind(existing, [.blob(e.id)])
            let oldDay = sqlite3_step(existing) == SQLITE_ROW ? text(existing, 0) : nil
            sqlite3_reset(existing)
            bind(insert, [
                .blob(e.id), .real(e.timestamp), .text(day), .text(e.agent.rawValue), .text(e.provider),
                .text(e.model), .text(e.project), .int(e.isSubagent ? 1 : 0), .int(Int64(e.input)),
                .int(Int64(e.output)), .int(Int64(e.cacheRead)), .int(Int64(e.cacheWrite)),
                .int(Int64(e.reasoning)), .real(e.cost),
            ])
            try finish(insert)
            if sqlite3_changes(db) > 0 {
                days.insert(day)
                if let oldDay { days.insert(oldDay) }
            }
        }
        return days
    }

    func save(_ file: FileRecord) throws {
        let s = try statement("INSERT OR REPLACE INTO files VALUES (?,?,?,?,?,?,?,?)")
        bind(s, [
            .text(file.key), .text(file.path), .int(file.size), .real(file.mtime),
            .int(Int64(bitPattern: file.inode)), .int(Int64(file.offset)),
            .blob(try JSONEncoder().encode(file.state)), .blob(file.tail),
        ])
        try finish(s)
    }

    public func recover(day: String, agent: Agent, provider: String, model: String, total: Int) throws {
        let s = try statement("INSERT OR REPLACE INTO recovered VALUES (?,?,?,?,?)")
        bind(s, [.text(day), .text(agent.rawValue), .text(provider), .text(model), .int(Int64(total))])
        try finish(s)
    }

    public func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try body()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    // MARK: Reading

    func files() throws -> [String: FileRecord] {
        let s = try statement("SELECT key, path, size, mtime, inode, offset, state, tail FROM files")
        defer { sqlite3_reset(s) }
        var result: [String: FileRecord] = [:]
        while sqlite3_step(s) == SQLITE_ROW {
            guard let state = try? JSONDecoder().decode(ParserState.self, from: blob(s, 6)) else { continue }
            let key = text(s, 0)
            result[key] = FileRecord(
                key: key, path: text(s, 1), size: sqlite3_column_int64(s, 2),
                mtime: sqlite3_column_double(s, 3), inode: UInt64(bitPattern: sqlite3_column_int64(s, 4)),
                offset: UInt64(sqlite3_column_int64(s, 5)), state: state, tail: blob(s, 7))
        }
        return result
    }

    /// Aggregated usage per day; pass `day` to load just that one.
    public func rows(day: String? = nil) throws -> [String: [UsageRow]] {
        let filter = day == nil ? "" : "WHERE day = ?1"
        let s = try statement("""
            SELECT day, agent, is_subagent, provider, model, project, sum(input), sum(output),
                   sum(cache_read), sum(cache_write), sum(reasoning), 0, sum(cost), count(*)
            FROM events \(filter) GROUP BY 1, 2, 3, 4, 5, 6
            UNION ALL
            SELECT day, agent, 0, provider, model, 'unknown', 0, 0, 0, 0, 0, total, 0, 0
            FROM recovered \(filter)
            """)
        defer { sqlite3_reset(s) }
        if let day { bind(s, [.text(day)]) }
        var result: [String: [UsageRow]] = [:]
        while sqlite3_step(s) == SQLITE_ROW {
            guard let agent = Agent(rawValue: text(s, 1)) else { continue }
            let n = { (i: Int32) in Int(sqlite3_column_int64(s, i)) }
            let row = UsageRow(
                day: text(s, 0), agent: agent, isSubagent: n(2) == 1, provider: text(s, 3),
                model: text(s, 4), project: text(s, 5), input: n(6), output: n(7), cacheRead: n(8),
                cacheWrite: n(9), reasoning: n(10), unsplit: n(11), cost: sqlite3_column_double(s, 12),
                messages: n(13))
            if row.total > 0 || row.cost > 0 { result[row.day, default: []].append(row) }
        }
        return result
    }

    /// Events of one day as (timestamp, row) for the hourly view.
    public func hourly(day: String, calendar: Calendar = .current) throws -> [Int: [UsageRow]] {
        let s = try statement("""
            SELECT ts, agent, is_subagent, provider, model, project, input, output,
                   cache_read, cache_write, reasoning, cost FROM events WHERE day = ?
            """)
        defer { sqlite3_reset(s) }
        bind(s, [.text(day)])
        var result: [Int: [UsageRow]] = [:]
        while sqlite3_step(s) == SQLITE_ROW {
            guard let agent = Agent(rawValue: text(s, 1)) else { continue }
            let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: sqlite3_column_double(s, 0)))
            let n = { (i: Int32) in Int(sqlite3_column_int64(s, i)) }
            result[hour, default: []].append(UsageRow(
                day: day, agent: agent, isSubagent: n(2) == 1, provider: text(s, 3), model: text(s, 4),
                project: text(s, 5), input: n(6), output: n(7), cacheRead: n(8), cacheWrite: n(9),
                reasoning: n(10), cost: sqlite3_column_double(s, 11), messages: 1))
        }
        return result
    }

    // MARK: SQLite plumbing

    private enum Value { case text(String), int(Int64), real(Double), blob(Data) }

    private func failure(_ what: String) -> StoreError {
        StoreError(description: "\(what): \(db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database")")
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure("exec") }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        if let s = cache[sql] { return s }
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw failure("prepare") }
        cache[sql] = s
        return s
    }

    private func finish(_ s: OpaquePointer) throws {
        defer { sqlite3_reset(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure("step") }
    }

    private func bind(_ s: OpaquePointer, _ values: [Value]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case .text(let v): sqlite3_bind_text(s, n, v, -1, transient)
            case .int(let v): sqlite3_bind_int64(s, n, v)
            case .real(let v): sqlite3_bind_double(s, n, v)
            case .blob(let v):
                _ = v.withUnsafeBytes { sqlite3_bind_blob(s, n, $0.baseAddress, Int32($0.count), transient) }
            }
        }
    }

    private func text(_ s: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }

    private func blob(_ s: OpaquePointer, _ i: Int32) -> Data {
        guard let p = sqlite3_column_blob(s, i) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(s, i)))
    }
}
