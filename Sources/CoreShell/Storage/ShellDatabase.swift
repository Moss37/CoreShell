import Foundation
import SQLite3

/// SQLite 绑定值与查询结果值类型
public enum ShellSQLValue: Equatable, Sendable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public var int64Value: Int64? {
        if case let .integer(v) = self { return v }
        return nil
    }

    public var doubleValue: Double? {
        if case let .double(v) = self { return v }
        if case let .integer(v) = self { return Double(v) }
        return nil
    }

    public var stringValue: String? {
        if case let .text(v) = self { return v }
        return nil
    }

    public var dataValue: Data? {
        if case let .blob(v) = self { return v }
        return nil
    }

    public var boolValue: Bool? {
        if case let .integer(v) = self { return v != 0 }
        return nil
    }
}

/// 单行 SQL 查询结果
public struct ShellSQLRow: Equatable, Sendable {
    public let columns: [String: ShellSQLValue]

    public init(columns: [String: ShellSQLValue]) {
        self.columns = columns
    }

    public subscript(_ column: String) -> ShellSQLValue? {
        columns[column]
    }

    public func string(_ column: String) -> String? { columns[column]?.stringValue }
    public func int64(_ column: String) -> Int64? { columns[column]?.int64Value }
    public func double(_ column: String) -> Double? { columns[column]?.doubleValue }
    public func data(_ column: String) -> Data? { columns[column]?.dataValue }
    public func bool(_ column: String) -> Bool? { columns[column]?.boolValue }
}

/// 数据库 Schema 版本迁移定义
public struct ShellDatabaseMigration: Sendable {
    public let version: Int
    public let statements: [String]

    public init(version: Int, statements: [String]) {
        self.version = version
        self.statements = statements
    }
}

/// 数据库加密扩展钩子（例如接入 SQLCipher 时通过 PRAGMA key 配置密钥）
public protocol ShellDatabaseCipherProvider: Sendable {
    func configureCipherSQLStatements() -> [String]
}

public enum ShellDatabaseError: Error, Equatable, LocalizedError, Sendable {
    case openFailed(code: Int32, message: String)
    case prepareFailed(code: Int32, message: String)
    case executionFailed(code: Int32, message: String)
    case databaseClosed

    public var errorDescription: String? {
        switch self {
        case let .openFailed(code, message): return "SQLite open failed (\(code)): \(message)"
        case let .prepareFailed(code, message): return "SQLite prepare failed (\(code)): \(message)"
        case let .executionFailed(code, message): return "SQLite execution failed (\(code)): \(message)"
        case .databaseClosed: return "SQLite database is closed."
        }
    }
}

/// 基于 Apple 系统内置 `libsqlite3` 的 Actor 并发安全关系型数据库（零第三方依赖）
/// 内置 WAL 模式、外键约束、参数化查询、事务封装、版本化 Schema 迁移与 FTS5 全文检索辅助
public actor ShellDatabase {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public let path: String
    private nonisolated(unsafe) var db: OpaquePointer?

    /// 打开本地文件数据库或内存数据库（传入 `":memory:"`）
    public init(
        path: String,
        enableWAL: Bool = true,
        cipherProvider: (any ShellDatabaseCipherProvider)? = nil
    ) throws {
        self.path = path
        if path != ":memory:" {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        guard result == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let handle { sqlite3_close(handle) }
            throw ShellDatabaseError.openFailed(code: result, message: msg)
        }
        self.db = opened

        if let cipherProvider {
            for sql in cipherProvider.configureCipherSQLStatements() {
                try Self.execRaw(sql, on: opened)
            }
        }
        try Self.execRaw("PRAGMA foreign_keys = ON;", on: opened)
        if enableWAL && path != ":memory:" {
            try Self.execRaw("PRAGMA journal_mode = WAL;", on: opened)
        }
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    /// 读取当前数据库 Schema 版本号（PRAGMA user_version）
    public func currentSchemaVersion() throws -> Int {
        let rows = try query("PRAGMA user_version;")
        return Int(rows.first?.int64("user_version") ?? 0)
    }

    /// 按版本号递增顺序事务化执行所有待运行迁移
    @discardableResult
    public func migrate(_ migrations: [ShellDatabaseMigration]) throws -> Int {
        var current = try currentSchemaVersion()
        let pending = migrations
            .filter { $0.version > current }
            .sorted { $0.version < $1.version }

        for migration in pending {
            try transaction {
                for sql in migration.statements {
                    try execute(sql)
                }
                try execute("PRAGMA user_version = \(migration.version);")
            }
            current = migration.version
        }
        return current
    }

    /// 执行非查询语句（INSERT / UPDATE / DELETE / DDL）
    @discardableResult
    public func execute(_ sql: String, bindings: [ShellSQLValue] = []) throws -> Int {
        guard let db else { throw ShellDatabaseError.databaseClosed }
        var stmt: OpaquePointer?
        let prep = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prep == SQLITE_OK, let statement = stmt else {
            throw ShellDatabaseError.prepareFailed(code: prep, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement, db: db)
        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE || step == SQLITE_ROW else {
            throw ShellDatabaseError.executionFailed(code: step, message: String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    /// 执行参数化查询并返回行数组
    public func query(_ sql: String, bindings: [ShellSQLValue] = []) throws -> [ShellSQLRow] {
        guard let db else { throw ShellDatabaseError.databaseClosed }
        var stmt: OpaquePointer?
        let prep = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prep == SQLITE_OK, let statement = stmt else {
            throw ShellDatabaseError.prepareFailed(code: prep, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement, db: db)
        let colCount = sqlite3_column_count(statement)
        var rows: [ShellSQLRow] = []

        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                var dict: [String: ShellSQLValue] = [:]
                for index in 0..<colCount {
                    let name = String(cString: sqlite3_column_name(statement, index))
                    let colType = sqlite3_column_type(statement, index)
                    let value: ShellSQLValue
                    switch colType {
                    case SQLITE_INTEGER:
                        value = .integer(sqlite3_column_int64(statement, index))
                    case SQLITE_FLOAT:
                        value = .double(sqlite3_column_double(statement, index))
                    case SQLITE_TEXT:
                        if let ptr = sqlite3_column_text(statement, index) {
                            value = .text(String(cString: ptr))
                        } else {
                            value = .null
                        }
                    case SQLITE_BLOB:
                        let length = Int(sqlite3_column_bytes(statement, index))
                        if let ptr = sqlite3_column_blob(statement, index), length > 0 {
                            value = .blob(Data(bytes: ptr, count: length))
                        } else {
                            value = .blob(Data())
                        }
                    default:
                        value = .null
                    }
                    dict[name] = value
                }
                rows.append(ShellSQLRow(columns: dict))
            } else if step == SQLITE_DONE {
                break
            } else {
                throw ShellDatabaseError.executionFailed(code: step, message: String(cString: sqlite3_errmsg(db)))
            }
        }
        return rows
    }

    /// 原子事务执行（抛出异常时自动 ROLLBACK）
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let result = try body()
            try execute("COMMIT TRANSACTION;")
            return result
        } catch {
            _ = try? execute("ROLLBACK TRANSACTION;")
            throw error
        }
    }

    // MARK: - FTS5 全文检索辅助

    /// 创建 FTS5 虚拟全文检索表
    public func createFTS5Table(name: String, columns: [String]) throws {
        let joined = columns.joined(separator: ", ")
        try execute("CREATE VIRTUAL TABLE IF NOT EXISTS \(name) USING fts5(\(joined));")
    }

    /// 在 FTS5 表中执行全文匹配检索
    public func searchFTS5(table: String, query matchQuery: String, limit: Int = 50) throws -> [ShellSQLRow] {
        try query(
            "SELECT * FROM \(table) WHERE \(table) MATCH ? ORDER BY rank LIMIT ?;",
            bindings: [.text(matchQuery), .integer(Int64(max(1, limit)))]
        )
    }

    // MARK: - Private

    private static func execRaw(_ sql: String, on db: OpaquePointer) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errPtr { sqlite3_free(errPtr) }
            throw ShellDatabaseError.executionFailed(code: rc, message: msg)
        }
    }

    private func bind(_ bindings: [ShellSQLValue], to statement: OpaquePointer, db: OpaquePointer) throws {
        for (offset, value) in bindings.enumerated() {
            let idx = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(statement, idx)
            case let .integer(v):
                rc = sqlite3_bind_int64(statement, idx, v)
            case let .double(v):
                rc = sqlite3_bind_double(statement, idx, v)
            case let .text(v):
                rc = v.withCString { cStr in
                    sqlite3_bind_text(statement, idx, cStr, -1, Self.sqliteTransient)
                }
            case let .blob(data):
                rc = data.withUnsafeBytes { rawBuf in
                    sqlite3_bind_blob(statement, idx, rawBuf.baseAddress, Int32(data.count), Self.sqliteTransient)
                }
            }
            guard rc == SQLITE_OK else {
                throw ShellDatabaseError.executionFailed(code: rc, message: String(cString: sqlite3_errmsg(db)))
            }
        }
    }
}
