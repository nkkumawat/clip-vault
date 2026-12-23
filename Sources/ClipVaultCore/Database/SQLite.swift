import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct DatabaseError: Error, CustomStringConvertible, LocalizedError {
    public let code: Int32
    public let message: String
    public let sql: String?

    public var description: String {
        "SQLite error \(code): \(message)" + (sql.map { " [\($0.prefix(120))]" } ?? "")
    }
    public var errorDescription: String? { description }
}

/// One result row. Column lookups are by name.
public struct Row {
    fileprivate let index: [String: Int]
    fileprivate let values: [Any?]

    public subscript(_ name: String) -> Any? {
        guard let i = index[name] else { return nil }
        return values[i]
    }
    public func string(_ name: String) -> String? { self[name] as? String }
    public func optInt(_ name: String) -> Int64? {
        if let v = self[name] as? Int64 { return v }
        if let v = self[name] as? Double { return Int64(v) }
        return nil
    }
    public func int(_ name: String) -> Int64 { optInt(name) ?? 0 }
    public func bool(_ name: String) -> Bool { int(name) != 0 }
    public func double(_ name: String) -> Double? {
        if let v = self[name] as? Double { return v }
        if let v = self[name] as? Int64 { return Double(v) }
        return nil
    }
    public func data(_ name: String) -> Data? { self[name] as? Data }
    public func date(_ name: String) -> Date? { double(name).map { Date(timeIntervalSince1970: $0) } }
}

/// A small, dependency-free SQLite wrapper.
///
/// All access is funnelled through one serial queue, so a `Database` can be used
/// from any thread. Calls are re-entrant: code already running on the queue
/// (for example inside `transaction`) executes inline.
public final class Database: @unchecked Sendable {
    public private(set) var path: String
    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "com.clipvault.database", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var statements: [String: OpaquePointer] = [:]
    private var savepointDepth = 0

    public static let inMemoryPath = ":memory:"

    public init(path: String) throws {
        self.path = path
        queue.setSpecific(key: queueKey, value: 1)
        try sync { try open() }
    }

    deinit { closeLocked() }

    // MARK: Lifecycle

    private func open() throws {
        var h: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &h, flags, nil)
        guard rc == SQLITE_OK, let h else {
            let msg = h.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
            if let h { sqlite3_close(h) }
            throw DatabaseError(code: rc, message: msg, sql: nil)
        }
        handle = h
        sqlite3_busy_timeout(h, 5000)
        _ = try query("PRAGMA journal_mode = WAL")
        try executeScript("""
            PRAGMA foreign_keys = ON;
            PRAGMA synchronous = NORMAL;
            PRAGMA secure_delete = ON;
            PRAGMA temp_store = MEMORY;
            """)
    }

    private func closeLocked() {
        for (_, stmt) in statements { sqlite3_finalize(stmt) }
        statements.removeAll()
        if let handle { sqlite3_close(handle) }
        handle = nil
    }

    public func close() { sync { closeLocked() } }

    /// Closes the connection, lets `body` manipulate the files on disk, then reopens.
    public func withClosedConnection(_ body: () throws -> Void) throws {
        try sync {
            if handle != nil { _ = try? query("PRAGMA wal_checkpoint(TRUNCATE)") }
            closeLocked()
            defer { try? open() }
            try body()
        }
    }

    public var isInMemory: Bool { path == Database.inMemoryPath }

    // MARK: Execution

    public func sync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try body() }
        return try queue.sync(execute: body)
    }

    private func error(_ rc: Int32, sql: String?) -> DatabaseError {
        DatabaseError(code: rc, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed", sql: sql)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        guard let handle else { throw DatabaseError(code: SQLITE_MISUSE, message: "database is closed", sql: sql) }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc, sql: sql) }
        statements[sql] = stmt
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ params: [Any?], sql: String) throws {
        for (i, param) in params.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch param {
            case nil: rc = sqlite3_bind_null(stmt, idx)
            case let v as Int64: rc = sqlite3_bind_int64(stmt, idx, v)
            case let v as Int: rc = sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Bool: rc = sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as Double: rc = sqlite3_bind_double(stmt, idx, v)
            case let v as Date: rc = sqlite3_bind_double(stmt, idx, v.timeIntervalSince1970)
            case let v as String: rc = sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            case let v as Data:
                rc = v.withUnsafeBytes { buf in
                    sqlite3_bind_blob64(stmt, idx, buf.baseAddress, sqlite3_uint64(buf.count), SQLITE_TRANSIENT)
                }
            default:
                throw DatabaseError(code: SQLITE_MISMATCH, message: "unsupported bind type \(type(of: param!))", sql: sql)
            }
            guard rc == SQLITE_OK else { throw error(rc, sql: sql) }
        }
    }

    /// Runs a statement that returns no rows.
    public func execute(_ sql: String, _ params: [Any?] = []) throws {
        try sync {
            let stmt = try prepare(sql)
            defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
            try bind(stmt, params, sql: sql)
            var rc = sqlite3_step(stmt)
            while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
            guard rc == SQLITE_DONE else { throw error(rc, sql: sql) }
        }
    }

    /// Runs several `;`-separated statements without parameters.
    public func executeScript(_ sql: String) throws {
        try sync {
            guard let handle else { throw DatabaseError(code: SQLITE_MISUSE, message: "database is closed", sql: sql) }
            let rc = sqlite3_exec(handle, sql, nil, nil, nil)
            guard rc == SQLITE_OK else { throw error(rc, sql: sql) }
        }
    }

    public func query(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
        try sync {
            let stmt = try prepare(sql)
            defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
            try bind(stmt, params, sql: sql)
            let count = sqlite3_column_count(stmt)
            var index: [String: Int] = [:]
            for i in 0..<count { index[String(cString: sqlite3_column_name(stmt, i))] = Int(i) }
            var rows: [Row] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { break }
                guard rc == SQLITE_ROW else { throw error(rc, sql: sql) }
                var values: [Any?] = []
                values.reserveCapacity(Int(count))
                for i in 0..<count {
                    switch sqlite3_column_type(stmt, i) {
                    case SQLITE_INTEGER: values.append(sqlite3_column_int64(stmt, i))
                    case SQLITE_FLOAT: values.append(sqlite3_column_double(stmt, i))
                    case SQLITE_TEXT: values.append(String(cString: sqlite3_column_text(stmt, i)))
                    case SQLITE_BLOB:
                        let n = Int(sqlite3_column_bytes(stmt, i))
                        if n > 0, let p = sqlite3_column_blob(stmt, i) {
                            values.append(Data(bytes: p, count: n))
                        } else {
                            values.append(Data())
                        }
                    default: values.append(nil)
                    }
                }
                rows.append(Row(index: index, values: values))
            }
            return rows
        }
    }

    public func scalarInt(_ sql: String, _ params: [Any?] = []) throws -> Int64 {
        guard let row = try query(sql, params).first, let v = row.values.first else { return 0 }
        if let i = v as? Int64 { return i }
        if let d = v as? Double { return Int64(d) }
        return 0
    }

    public func scalarString(_ sql: String, _ params: [Any?] = []) throws -> String? {
        try query(sql, params).first?.values.first as? String
    }

    public var lastInsertRowID: Int64 { sync { handle.map { sqlite3_last_insert_rowid($0) } ?? 0 } }
    public var changes: Int { sync { handle.map { Int(sqlite3_changes($0)) } ?? 0 } }

    /// Runs `body` atomically. Nested calls use savepoints, so they compose.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try sync {
            let name = "cv_sp_\(savepointDepth)"
            try executeScript("SAVEPOINT \(name)")
            savepointDepth += 1
            do {
                let result = try body()
                savepointDepth -= 1
                try executeScript("RELEASE \(name)")
                return result
            } catch {
                savepointDepth -= 1
                try? executeScript("ROLLBACK TO \(name)")
                try? executeScript("RELEASE \(name)")
                throw error
            }
        }
    }

    // MARK: Maintenance

    public var userVersion: Int {
        get { Int((try? scalarInt("PRAGMA user_version")) ?? 0) }
        set { try? executeScript("PRAGMA user_version = \(newValue)") }
    }

    /// Returns `nil` when the database is healthy, otherwise the problems found.
    public func integrityProblems() -> [String]? {
        guard let rows = try? query("PRAGMA integrity_check") else { return ["integrity_check failed to run"] }
        let messages = rows.compactMap { $0.values.first as? String }
        var problems = messages == ["ok"] ? [] : messages
        if let fk = try? query("PRAGMA foreign_key_check"), !fk.isEmpty {
            problems.append("\(fk.count) foreign key violation(s)")
        }
        return problems.isEmpty ? nil : problems
    }

    public func vacuum() throws {
        try sync {
            // Statements must be finalized for VACUUM to run.
            for (_, stmt) in statements { sqlite3_finalize(stmt) }
            statements.removeAll()
            try executeScript("VACUUM")
            _ = try? query("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    /// Writes a consistent copy of the database to `destination`.
    public func backup(to destination: String) throws {
        try sync {
            for (_, stmt) in statements { sqlite3_finalize(stmt) }
            statements.removeAll()
            try execute("VACUUM INTO ?", [destination])
            if let stmt = statements.removeValue(forKey: "VACUUM INTO ?") { sqlite3_finalize(stmt) }
        }
    }
}
