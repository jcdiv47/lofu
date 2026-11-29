import Foundation
import SQLite3

/// A small wrapper over the system's SQLite3: prepared statements cached by
/// their SQL (a bounded set of shapes, as the server's are; lists go in as
/// one JSON parameter through `json_each`).
public final class SQLiteDB: @unchecked Sendable {
  public enum Value: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
  }

  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

  private var db: OpaquePointer?
  private var statements: [String: OpaquePointer] = [:]
  private let lock = NSRecursiveLock()
  private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  /// Opens (creating) the database at `path`, or an in-memory one for `":memory:"`.
  public init(path: String) throws {
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
      let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open \(path)"
      sqlite3_close(db)
      throw Failure(description: msg)
    }
    sqlite3_busy_timeout(db, 3000)
    try exec("PRAGMA journal_mode = WAL")
    try exec("PRAGMA synchronous = NORMAL")
    try exec("PRAGMA foreign_keys = ON")
  }

  deinit {
    for s in statements.values { sqlite3_finalize(s) }
    sqlite3_close(db)
  }

  private func error() -> Failure { Failure(description: String(cString: sqlite3_errmsg(db))) }

  /// Runs SQL without parameters (several statements allowed).
  public func exec(_ sql: String) throws {
    lock.lock()
    defer { lock.unlock() }
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
  }

  private func prepare(_ sql: String) throws -> OpaquePointer {
    if let s = statements[sql] {
      sqlite3_reset(s)
      sqlite3_clear_bindings(s)
      return s
    }
    var s: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw error() }
    statements[sql] = s
    return s
  }

  private func bind(_ s: OpaquePointer, _ params: [Value]) {
    for (i, p) in params.enumerated() {
      let n = Int32(i + 1)
      switch p {
      case .null: sqlite3_bind_null(s, n)
      case .int(let v): sqlite3_bind_int64(s, n, v)
      case .double(let v): sqlite3_bind_double(s, n, v)
      case .text(let v): sqlite3_bind_text(s, n, v, -1, SQLiteDB.transient)
      }
    }
  }

  /// Runs a statement that returns no rows.
  public func run(_ sql: String, _ params: Value...) throws {
    try run(sql, params)
  }

  public func run(_ sql: String, _ params: [Value]) throws {
    lock.lock()
    defer { lock.unlock() }
    let s = try prepare(sql)
    bind(s, params)
    let rc = sqlite3_step(s)
    sqlite3_reset(s)
    guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw error() }
  }

  /// The rows a query returns, each as its columns.
  public func query(_ sql: String, _ params: Value...) throws -> [[Value]] {
    try query(sql, params)
  }

  public func query(_ sql: String, _ params: [Value]) throws -> [[Value]] {
    lock.lock()
    defer { lock.unlock() }
    let s = try prepare(sql)
    bind(s, params)
    defer { sqlite3_reset(s) }
    var rows: [[Value]] = []
    while true {
      let rc = sqlite3_step(s)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { throw error() }
      var row: [Value] = []
      for c in 0..<sqlite3_column_count(s) {
        switch sqlite3_column_type(s, c) {
        case SQLITE_INTEGER: row.append(.int(sqlite3_column_int64(s, c)))
        case SQLITE_FLOAT: row.append(.double(sqlite3_column_double(s, c)))
        case SQLITE_NULL: row.append(.null)
        default:
          row.append(.text(sqlite3_column_text(s, c).map { String(cString: $0) } ?? ""))
        }
      }
      rows.append(row)
    }
    return rows
  }

  /// Runs `body` in one transaction, rolled back if it throws.
  public func transaction<T>(_ body: () throws -> T) throws -> T {
    lock.lock()
    defer { lock.unlock() }
    try exec("BEGIN IMMEDIATE")
    do {
      let out = try body()
      try exec("COMMIT")
      return out
    } catch {
      try? exec("ROLLBACK")
      throw error
    }
  }
}

extension SQLiteDB.Value {
  public var text: String? {
    switch self {
    case .text(let s): s
    case .int(let i): String(i)
    case .double(let d): String(d)
    case .null: nil
    }
  }

  public var int: Int? {
    switch self {
    case .int(let i): Int(i)
    case .double(let d): Int(d)
    case .text(let s): Int(s)
    case .null: nil
    }
  }
}
