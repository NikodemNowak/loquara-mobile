import Foundation
import SQLite3

/// Just enough of SQLite for one table.
final class Database {
    struct Failure: Error {
        let reason: String
    }

    enum Value {
        case integer(Int64)
        case text(String)
        case blob([UInt8])
    }

    /// The current row of a query.
    struct Row {
        fileprivate let statement: OpaquePointer?

        func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }

        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }

        func blob(_ column: Int32) -> [UInt8] {
            guard let start = sqlite3_column_blob(statement, column) else { return [] }
            return Array(UnsafeRawBufferPointer(start: start, count: Int(sqlite3_column_bytes(statement, column))))
        }
    }

    private var handle: OpaquePointer?

    /// With `:memory:` as the path nothing is written to disk.
    init(path: String) throws {
        if sqlite3_open(path, &handle) != SQLITE_OK { throw lastFailure() }
    }

    deinit {
        sqlite3_close(handle)
    }

    var lastInsertedID: Int64 { sqlite3_last_insert_rowid(handle) }

    func run(_ sql: String, _ values: Value...) throws {
        _ = try query(sql, values) { _ in }
    }

    func query<Result>(_ sql: String, _ values: [Value] = [], read: (Row) -> Result) throws -> [Result] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastFailure() }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            guard bind(value, to: Int32(index + 1), of: statement) == SQLITE_OK else { throw lastFailure() }
        }
        var results: [Result] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: results.append(read(Row(statement: statement)))
            case SQLITE_DONE: return results
            default: throw lastFailure()
            }
        }
    }

    /// Undoes everything if `work` throws.
    func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN")
        do {
            try work()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func bind(_ value: Value, to index: Int32, of statement: OpaquePointer?) -> Int32 {
        // SQLite has to copy the bytes, since they are gone after the call.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        switch value {
        case .integer(let number):
            return sqlite3_bind_int64(statement, index, number)
        case .text(let text):
            return sqlite3_bind_text(statement, index, text, -1, transient)
        case .blob(let bytes):
            // An empty array may have no address, which SQLite would store as NULL.
            if bytes.isEmpty { return sqlite3_bind_zeroblob(statement, index, 0) }
            return sqlite3_bind_blob(statement, index, bytes, Int32(bytes.count), transient)
        }
    }

    private func lastFailure() -> Failure {
        Failure(reason: String(cString: sqlite3_errmsg(handle)))
    }
}
