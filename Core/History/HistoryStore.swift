import Foundation
import SQLite3

/// The history on disk: one record a minute, kept on this Mac only. 30 days take about 11 MB.
///
/// A damaged or unreadable file must never stop the app, so every call fails quietly and the chart stays empty.
public actor HistoryStore {
    public enum Failure: Error, Equatable {
        case cannotOpen(String)
    }

    private static let version: Int32 = 1
    /// Freed on `deinit`, which an actor runs outside its isolation.
    private nonisolated(unsafe) let db: OpaquePointer

    /// `nil` keeps everything in memory, for tests and previews.
    public init(url: URL?) throws(Failure) {
        if let url {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        do {
            db = try Self.open(url)
        } catch {
            // A file that is no database, or one from a newer version, is set aside, not deleted.
            guard let url, FileManager.default.fileExists(atPath: url.path) else { throw error }
            let aside = url.appendingPathExtension("unreadable")
            try? FileManager.default.removeItem(at: aside)
            for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            guard (try? FileManager.default.moveItem(at: url, to: aside)) != nil else { throw error }
            db = try Self.open(url)
        }
    }

    deinit {
        sqlite3_close_v2(db)
    }

    private static func open(_ url: URL?) throws(Failure) -> OpaquePointer {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url?.path ?? ":memory:", &handle, flags, nil) == SQLITE_OK, let handle else {
            let reason = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close_v2(handle)
            throw .cannotOpen(reason)
        }
        // Which app ran when is nobody else's business on a shared Mac.
        if let url { chmod(url.path, 0o600) }
        sqlite3_busy_timeout(handle, 500)
        let setup = """
        PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA auto_vacuum=INCREMENTAL;
        CREATE TABLE IF NOT EXISTS minute(t INTEGER PRIMARY KEY, hottest REAL, peak REAL, fan REAL, rpm REAL, watts REAL, battery REAL, adapter INTEGER, level INTEGER) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS app(id INTEGER PRIMARY KEY, key TEXT NOT NULL, name TEXT NOT NULL, system INTEGER NOT NULL, UNIQUE(key));
        CREATE TABLE IF NOT EXISTS usage(t INTEGER, app INTEGER, watts REAL, cpu REAL, PRIMARY KEY(t, app)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS event(t REAL, kind INTEGER, detail TEXT);
        CREATE INDEX IF NOT EXISTS event_time ON event(t);
        """
        var found: Int32 = 0
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW {
            found = sqlite3_column_int(statement, 0)
        }
        sqlite3_finalize(statement)
        guard found <= version, sqlite3_exec(handle, setup, nil, nil, nil) == SQLITE_OK,
              sqlite3_exec(handle, "PRAGMA user_version=\(version)", nil, nil, nil) == SQLITE_OK else {
            let reason = found > version ? "written by a newer version" : String(cString: sqlite3_errmsg(handle))
            sqlite3_close_v2(handle)
            throw .cannotOpen(reason)
        }
        return handle
    }

    // MARK: Writing

    public func add(_ record: HistoryMinute) {
        transaction {
            run("INSERT OR REPLACE INTO minute VALUES(?,?,?,?,?,?,?,?,?)", [
                .int(record.minute), .real(record.hottest), .real(record.peak), .real(record.fanShare), .real(record.fanRPM), .real(record.watts),
                .real(record.battery), record.onAdapter.map { .int($0 ? 1 : 0) } ?? .null, .int(record.level.rawValue),
            ])
            for entry in record.apps {
                run("INSERT INTO app(key, name, system) VALUES(?,?,?) ON CONFLICT(key) DO UPDATE SET name = excluded.name", [
                    .text(entry.app.id), .text(entry.app.name), .int(entry.app.isSystem ? 1 : 0),
                ])
                run("INSERT OR REPLACE INTO usage SELECT ?, id, ?, ? FROM app WHERE key = ?", [
                    .int(record.minute), .real(entry.watts), .real(entry.cpu), .text(entry.app.id),
                ])
            }
        }
    }

    public func add(_ event: HistoryEvent) {
        run("INSERT INTO event VALUES(?,?,?)", [.real(event.time.timeIntervalSince1970), .int(event.kind.rawValue), event.detail.map(Value.text) ?? .null])
    }

    /// Forgets everything older than `date`, names of apps that are no longer mentioned included.
    public func forget(before date: Date) {
        let seconds = date.timeIntervalSince1970
        transaction {
            run("DELETE FROM usage WHERE t < ?", [.int(Int(seconds / 60))])
            run("DELETE FROM minute WHERE t < ?", [.int(Int(seconds / 60))])
            run("DELETE FROM event WHERE t < ?", [.real(seconds)])
            run("DELETE FROM app WHERE id NOT IN (SELECT DISTINCT app FROM usage)")
        }
        run("PRAGMA incremental_vacuum")
    }

    /// Removes all records. `VACUUM` rewrites the file, so nothing stays behind in unused pages.
    public func deleteAll() {
        transaction { for table in ["usage", "minute", "event", "app"] { run("DELETE FROM \(table)") } }
        run("VACUUM")
        run("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Reading

    /// Points of `step` minutes, aligned to the step so a chart does not shift with every refresh.
    public func points(from start: Date, to end: Date, step: Int) -> [HistoryPoint] {
        let step = max(step, 1), first = Int(start.timeIntervalSince1970 / 60) / step * step, last = Int(end.timeIntervalSince1970 / 60)
        var main: [Int: HistoryApp] = [:]
        // SQLite takes the other columns of a row with max() from the row that holds the maximum.
        query("""
        SELECT bucket, key, name, system, watts, cpu, max(weight) FROM (
            SELECT t / ?1 * ?1 AS bucket, app, sum(watts) AS watts, sum(cpu) AS cpu, sum(coalesce(watts, cpu)) AS weight
            FROM usage WHERE t >= ?2 AND t <= ?3 GROUP BY bucket, app
        ) JOIN app ON app.id = app GROUP BY bucket
        """, [.int(step), .int(first), .int(last)]) { row in
            main[row.int(0)] = HistoryApp(app: AppIdentity(id: row.text(1), name: row.text(2), isSystem: row.int(3) == 1), watts: row.real(4), cpu: row.real(5) ?? 0)
        }
        var points: [HistoryPoint] = []
        query("""
        SELECT t / ?1 * ?1 AS bucket, count(*), avg(hottest), min(hottest), max(peak), avg(fan), avg(rpm), avg(watts), avg(battery), max(level)
        FROM minute WHERE t >= ?2 AND t <= ?3 GROUP BY bucket ORDER BY bucket
        """, [.int(step), .int(first), .int(last)]) { row in
            let bucket = row.int(0), minutes = row.int(1)
            let top = main[bucket].map { HistoryApp(app: $0.app, watts: $0.watts.map { $0 / Double(minutes) }, cpu: $0.cpu / Double(minutes)) }
            points.append(HistoryPoint(
                start: Date(timeIntervalSince1970: Double(bucket) * 60), minutes: minutes, hottest: row.real(2), lowest: row.real(3), peak: row.real(4),
                fanShare: row.real(5), fanRPM: row.real(6), watts: row.real(7), battery: row.real(8), level: HeatLevel(rawValue: row.int(9)) ?? .calm, main: top
            ))
        }
        return points
    }

    /// Apps by energy, largest first, and what the whole Mac used, where it was measured.
    public func totals(from start: Date, to end: Date) -> (apps: [HistoryTotal], wattHours: Double?, minutes: Int) {
        let range: [Value] = [.int(Int(start.timeIntervalSince1970 / 60)), .int(Int(end.timeIntervalSince1970 / 60))]
        var apps: [HistoryTotal] = []
        query("""
        SELECT key, name, system, sum(watts) / 60.0, sum(cpu) / 60.0, count(*) FROM usage JOIN app ON app.id = app
        WHERE t >= ? AND t <= ? GROUP BY app ORDER BY sum(coalesce(watts, cpu)) DESC
        """, range) { row in
            apps.append(HistoryTotal(
                app: AppIdentity(id: row.text(0), name: row.text(1), isSystem: row.int(2) == 1), wattHours: row.real(3), coreHours: row.real(4) ?? 0, minutes: row.int(5)
            ))
        }
        var whole: Double?, minutes = 0
        query("SELECT sum(watts) / 60.0, count(*) FROM minute WHERE t >= ? AND t <= ?", range) { row in
            whole = row.real(0)
            minutes = row.int(1)
        }
        return (apps, whole, minutes)
    }

    public func events(from start: Date, to end: Date) -> [HistoryEvent] {
        var events: [HistoryEvent] = []
        query("SELECT t, kind, detail FROM event WHERE t >= ? AND t <= ? ORDER BY t", [.real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970)]) { row in
            guard let time = row.real(0), let kind = HistoryEvent.Kind(rawValue: row.int(1)) else { return }
            events.append(HistoryEvent(time: Date(timeIntervalSince1970: time), kind: kind, detail: row.isNull(2) ? nil : row.text(2)))
        }
        return events
    }

    public func firstRecord() -> Date? {
        var first: Date?
        query("SELECT min(t) FROM minute") { row in first = row.real(0).map { Date(timeIntervalSince1970: $0 * 60) } }
        return first
    }

    // MARK: SQLite

    private enum Value {
        case int(Int)
        case real(Double?)
        case text(String)
        case null
    }

    private struct Row {
        let statement: OpaquePointer?
        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func real(_ column: Int32) -> Double? { isNull(column) ? nil : sqlite3_column_double(statement, column) }
        func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
    }

    private func transaction(_ body: () -> Void) {
        run("BEGIN IMMEDIATE")
        body()
        run("COMMIT")
    }

    private func run(_ sql: String, _ values: [Value] = []) {
        query(sql, values) { _ in }
    }

    private func query(_ sql: String, _ values: [Value] = [], row: (Row) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        // SQLite must copy text, because the Swift string is gone after the call.
        let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .int(let number): sqlite3_bind_int64(statement, position, Int64(number))
            case .real(let number?): sqlite3_bind_double(statement, position, number)
            case .text(let text): sqlite3_bind_text(statement, position, text, -1, copied)
            case .real(nil), .null: sqlite3_bind_null(statement, position)
            }
        }
        while sqlite3_step(statement) == SQLITE_ROW { row(Row(statement: statement)) }
    }
}
