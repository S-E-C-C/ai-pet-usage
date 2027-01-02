import Foundation
import SQLite3

/// The few SQLite calls the ledger needs. One connection, used from one actor at a time.
final class SQLiteDB {
    struct Failure: Error, CustomStringConvertible {
        let code: Int32
        let message: String
        var description: String { "database error \(code): \(message)" }
    }

    /// Statement being bound and read inside `run` / `each`.
    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func string(_ column: Int32) -> String? {   // by length: a text may contain NUL
            guard let text = sqlite3_column_text(statement, column) else { return nil }
            return String(decoding: UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, column))), as: UTF8.self)
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let emptyText: UnsafePointer<CChar> = UnsafePointer(strdup("")!)  // unwrap-ok: strdup of an empty literal
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    convenience init(path: String) throws {
        try self.init(path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    }

    /// For a file in a place that cannot be written.
    convenience init(readingOnly path: String) throws {
        // SQLite cannot make the side files a WAL database needs there. Without a journal the file is complete by itself.
        let journal = (try? FileManager.default.attributesOfItem(atPath: path + "-wal"))?[.size] as? Int ?? 0
        let alone = journal == 0 && access(path + "-shm", F_OK) != 0
        try self.init(alone ? URL(fileURLWithPath: path).absoluteString + "?immutable=1" : path,
                      flags: SQLITE_OPEN_READONLY | (alone ? SQLITE_OPEN_URI : 0))
    }

    private init(_ path: String, flags: Int32) throws {
        let rc = sqlite3_open_v2(path, &handle, flags | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK else {
            let failure = Failure(code: rc, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open")
            sqlite3_close_v2(handle)
            handle = nil
            throw failure
        }
        sqlite3_busy_timeout(handle, 10_000)
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close_v2(handle)
    }

    /// Runs statements that take no values and return no rows.
    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    /// `execute` for the switch to WAL, where SQLite reports a busy file at once instead of waiting.
    func executeWaiting(_ sql: String) throws {
        let deadline = Date().addingTimeInterval(10)
        while true {
            do { return try execute(sql) } catch let error as Failure {
                guard error.code & 0xFF == SQLITE_BUSY, Date() < deadline else { throw error }
                usleep(10_000)
            }
        }
    }

    /// Runs one statement to its end and returns how many rows it changed. Values: Int, Double, String or nil.
    @discardableResult
    func run(_ sql: String, _ values: [Any?] = []) throws -> Int {
        try each(sql, values) { _ in true }
        return Int(sqlite3_changes(handle))
    }

    /// Calls `body` for each result row until it returns false.
    func each(_ sql: String, _ values: [Any?] = [], _ body: (Row) throws -> Bool) throws {
        // Taken out of the cache while in use, so a query started from `body` gets its own statement.
        let statement = try statements.removeValue(forKey: sql) ?? prepare(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            if let other = statements.updateValue(statement, forKey: sql) { sqlite3_finalize(other) }
        }
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            let rc: Int32
            switch value {
            case nil: rc = sqlite3_bind_null(statement, index)
            case let v as Int: rc = sqlite3_bind_int64(statement, index, Int64(v))
            case let v as Double: rc = sqlite3_bind_double(statement, index, v)
            case let v as String:
                var v = v
                rc = v.withUTF8 { bytes in
                    bytes.withMemoryRebound(to: CChar.self) {   // a nil pointer would bind NULL instead of ""
                        sqlite3_bind_text(statement, index, $0.baseAddress ?? Self.emptyText, Int32($0.count), Self.transient)
                    }
                }
            default: preconditionFailure("unsupported SQLite value")
            }
            guard rc == SQLITE_OK else { throw failure() }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: if try !body(Row(statement: statement)) { return }
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    /// All of `body` or nothing. IMMEDIATE takes the write lock first, so checks made inside still hold at commit.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return statement
    }

    private func failure() -> Failure {
        Failure(code: sqlite3_extended_errcode(handle), message: String(cString: sqlite3_errmsg(handle)))
    }
}
