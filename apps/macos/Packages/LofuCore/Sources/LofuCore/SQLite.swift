import Foundation
import SQLite3

/// A small wrapper over the system's SQLite. One connection, used under a
/// lock, with prepared statements cached by their SQL (every statement here
/// is a fixed shape: lists go in as one JSON parameter through `json_each`).
public final class SQLiteDB: @unchecked Sendable {
  public struct Failure: Error, CustomStringConvertible {
    public var code: Int32
    public var message: String
    public var description: String { "SQLite \(code): \(message)" }
  }

  public enum Value: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
  }

  private var handle: OpaquePointer?
  private var statements: [String: OpaquePointer] = [:]
  private let lock = NSRecursiveLock()
  public let path: String

  /// `path` ":memory:" for an in-memory database (tests).
  public init(path: String) throws {
    self.path = path
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    let rc = sqlite3_open_v2(path, &handle, flags, nil)
    guard rc == SQLITE_OK else {
      let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
      sqlite3_close(handle)
      throw Failure(code: rc, message: msg)
    }
    sqlite3_busy_timeout(handle, 2000)
    try exec("PRAGMA journal_mode=WAL")
    try exec("PRAGMA synchronous=NORMAL")
    try exec("PRAGMA foreign_keys=ON")
  }

  deinit {
    for (_, s) in statements { sqlite3_finalize(s) }
    sqlite3_close(handle)
  }

  private func fail(_ rc: Int32) -> Failure {
    Failure(code: rc, message: String(cString: sqlite3_errmsg(handle)))
  }

  public func exec(_ sql: String) throws {
    lock.lock()
    defer { lock.unlock() }
    var err: UnsafeMutablePointer<CChar>?
    let rc = sqlite3_exec(handle, sql, nil, nil, &err)
    if rc != SQLITE_OK {
      let msg = err.map { String(cString: $0) } ?? "exec failed"
      sqlite3_free(err)
      throw Failure(code: rc, message: msg)
    }
  }

  private func statement(_ sql: String) throws -> OpaquePointer {
    if let s = statements[sql] {
      sqlite3_reset(s)
      sqlite3_clear_bindings(s)
      return s
    }
    var s: OpaquePointer?
    let rc = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &s, nil)
    guard rc == SQLITE_OK, let s else { throw fail(rc) }
    statements[sql] = s
    return s
  }

  private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private func bind(_ s: OpaquePointer, _ args: [Value]) throws {
    for (i, v) in args.enumerated() {
      let at = Int32(i + 1)
      let rc: Int32
      switch v {
      case .null: rc = sqlite3_bind_null(s, at)
      case .int(let n): rc = sqlite3_bind_int64(s, at, n)
      case .double(let d): rc = sqlite3_bind_double(s, at, d)
      case .text(let t): rc = sqlite3_bind_text(s, at, t, -1, SQLiteDB.transient)
      }
      if rc != SQLITE_OK { throw fail(rc) }
    }
  }

  /// Runs a statement that returns no rows.
  public func run(_ sql: String, _ args: Value...) throws {
    try run(sql, args)
  }

  public func run(_ sql: String, _ args: [Value]) throws {
    lock.lock()
    defer { lock.unlock() }
    let s = try statement(sql)
    try bind(s, args)
    let rc = sqlite3_step(s)
    sqlite3_reset(s)
    if rc != SQLITE_DONE && rc != SQLITE_ROW { throw fail(rc) }
  }

  public struct Row {
    let s: OpaquePointer
    public func text(_ i: Int32) -> String? {
      guard let p = sqlite3_column_text(s, i) else { return nil }
      return String(cString: p)
    }
    public func int(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
    public func double(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    public func isNull(_ i: Int32) -> Bool { sqlite3_column_type(s, i) == SQLITE_NULL }
  }

  public func query<T>(_ sql: String, _ args: Value..., map: (Row) throws -> T) throws -> [T] {
    try query(sql, args, map: map)
  }

  public func query<T>(_ sql: String, _ args: [Value], map: (Row) throws -> T) throws -> [T] {
    lock.lock()
    defer { lock.unlock() }
    let s = try statement(sql)
    try bind(s, args)
    defer { sqlite3_reset(s) }
    var out: [T] = []
    while true {
      let rc = sqlite3_step(s)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { throw fail(rc) }
      out.append(try map(Row(s: s)))
    }
    return out
  }

  public func scalarText(_ sql: String, _ args: Value...) throws -> String? {
    try query(sql, args) { $0.text(0) }.first ?? nil
  }

  public func scalarInt(_ sql: String, _ args: Value...) throws -> Int64? {
    try query(sql, args) { $0.isNull(0) ? nil : $0.int(0) }.first ?? nil
  }

  /// Runs `body` in one transaction (nested calls join the outer one).
  public func transaction<T>(_ body: () throws -> T) throws -> T {
    lock.lock()
    defer { lock.unlock() }
    if sqlite3_get_autocommit(handle) == 0 { return try body() }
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

  public var userVersion: Int {
    get { Int((try? scalarInt("PRAGMA user_version")) ?? 0) }
  }

  public func setUserVersion(_ v: Int) throws { try exec("PRAGMA user_version=\(v)") }
}
