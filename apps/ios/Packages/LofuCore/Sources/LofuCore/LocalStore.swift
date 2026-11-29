import Foundation

/// The device's copy of the library in SQLite (WAL): bookmarks, collections,
/// highlights, sync metadata and the outbox of changes waiting for the
/// server, plus an FTS5 index (trigram, so CJK and parts of words match) for
/// searching offline. Rows hold the server's JSON, so fields the app doesn't
/// read yet survive.
public final class LocalStore: @unchecked Sendable {
  public let db: SQLiteDB

  /// Append-only: each entry moves `user_version` up by one.
  static let migrations: [String] = [
    """
    CREATE TABLE bookmarks (id TEXT PRIMARY KEY, json TEXT NOT NULL, created_at TEXT NOT NULL,
      trashed INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE collections (id TEXT PRIMARY KEY, json TEXT NOT NULL);
    CREATE TABLE highlights (id TEXT PRIMARY KEY, bookmark_id TEXT NOT NULL, json TEXT NOT NULL);
    CREATE INDEX highlights_bookmark ON highlights (bookmark_id);
    CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE outbox (n INTEGER PRIMARY KEY AUTOINCREMENT, json TEXT NOT NULL);
    CREATE VIRTUAL TABLE bookmarks_fts USING fts5(
      id UNINDEXED, title, url, excerpt, note, tags, tokenize = 'trigram case_sensitive 0');
    """
  ]

  public init(path: String) throws {
    db = try SQLiteDB(path: path)
    try migrate()
  }

  /// An in-memory store (tests, previews).
  public static func inMemory() throws -> LocalStore { try LocalStore(path: ":memory:") }

  private func migrate() throws {
    let version = try db.query("PRAGMA user_version").first?.first?.int ?? 0
    for (i, sql) in LocalStore.migrations.enumerated() where i >= version {
      try db.transaction {
        try db.exec(sql)
        try db.exec("PRAGMA user_version = \(i + 1)")
      }
    }
  }

  static let encoder = JSONEncoder()
  static let decoder = JSONDecoder()

  private func json(_ v: some Encodable) throws -> String {
    String(decoding: try LocalStore.encoder.encode(v), as: UTF8.self)
  }

  private func decode<T: Decodable>(_ s: String?, as: T.Type) -> T? {
    guard let s else { return nil }
    return try? LocalStore.decoder.decode(T.self, from: Data(s.utf8))
  }

  // MARK: Bookmarks

  public func bookmarks() throws -> [Bookmark] {
    try db.query("SELECT json FROM bookmarks ORDER BY created_at DESC").compactMap {
      decode($0[0].text, as: Bookmark.self)
    }
  }

  public func bookmark(_ id: String) throws -> Bookmark? {
    try db.query("SELECT json FROM bookmarks WHERE id = ?", .text(id)).first.flatMap {
      decode($0[0].text, as: Bookmark.self)
    }
  }

  /// Stores bookmarks (a tombstone deletes its row).
  public func put(_ list: [Bookmark]) throws {
    for b in list {
      if b.deletedAt != nil {
        try delete(bookmark: b.id)
        continue
      }
      try db.run(
        """
        INSERT INTO bookmarks (id, json, created_at, trashed) VALUES (?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET json = excluded.json, created_at = excluded.created_at,
          trashed = excluded.trashed
        """, .text(b.id), .text(try json(b)), .text(b.createdAt), .int(b.trashed ? 1 : 0))
      try db.run("DELETE FROM bookmarks_fts WHERE id = ?", .text(b.id))
      try db.run(
        "INSERT INTO bookmarks_fts (id, title, url, excerpt, note, tags) VALUES (?, ?, ?, ?, ?, ?)",
        .text(b.id), .text(b.title), .text(b.url), .text(b.excerpt ?? ""), .text(b.note ?? ""),
        .text(b.tags.joined(separator: " ")))
    }
  }

  public func delete(bookmark id: String) throws {
    try db.run("DELETE FROM bookmarks WHERE id = ?", .text(id))
    try db.run("DELETE FROM bookmarks_fts WHERE id = ?", .text(id))
    try db.run("DELETE FROM highlights WHERE bookmark_id = ?", .text(id))
  }

  /// Ids of bookmarks whose title, address, description, note or tags hold
  /// every term of `query` of three characters or more (FTS5 trigram).
  /// Shorter terms are matched by the caller; nil when there's none to index.
  public func searchIds(_ query: String) throws -> Set<String>? {
    let terms = query.split(whereSeparator: \.isWhitespace).map(String.init).filter {
      $0.count >= 3
    }
    guard !terms.isEmpty else { return nil }
    let match = terms.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
      .joined(separator: " AND ")
    return Set(
      try db.query("SELECT id FROM bookmarks_fts WHERE bookmarks_fts MATCH ?", .text(match))
        .compactMap { $0[0].text })
  }

  // MARK: Collections

  public func collections() throws -> [Collection] {
    try db.query("SELECT json FROM collections").compactMap { decode($0[0].text, as: Collection.self) }
  }

  public func put(_ list: [Collection]) throws {
    for c in list {
      if c.deletedAt != nil {
        try db.run("DELETE FROM collections WHERE id = ?", .text(c.id))
      } else {
        try db.run(
          "INSERT INTO collections (id, json) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET json = excluded.json",
          .text(c.id), .text(try json(c)))
      }
    }
  }

  public func delete(collection id: String) throws {
    try db.run("DELETE FROM collections WHERE id = ?", .text(id))
  }

  // MARK: Highlights

  public func highlights(of bookmarkId: String) throws -> [Highlight] {
    try db.query(
      "SELECT json FROM highlights WHERE bookmark_id = ? ORDER BY rowid", .text(bookmarkId)
    ).compactMap { decode($0[0].text, as: Highlight.self) }
  }

  public func put(_ list: [Highlight]) throws {
    for h in list {
      if h.deletedAt != nil {
        try db.run("DELETE FROM highlights WHERE id = ?", .text(h.id))
      } else {
        try db.run(
          """
          INSERT INTO highlights (id, bookmark_id, json) VALUES (?, ?, ?)
          ON CONFLICT (id) DO UPDATE SET bookmark_id = excluded.bookmark_id, json = excluded.json
          """, .text(h.id), .text(h.bookmarkId), .text(try json(h)))
      }
    }
  }

  public func delete(highlight id: String) throws {
    try db.run("DELETE FROM highlights WHERE id = ?", .text(id))
  }

  /// Bookmark id → its number of highlights.
  public func highlightCounts() throws -> [String: Int] {
    var out: [String: Int] = [:]
    for row in try db.query("SELECT bookmark_id, count(*) FROM highlights GROUP BY bookmark_id") {
      if let id = row[0].text, let n = row[1].int { out[id] = n }
    }
    return out
  }

  // MARK: Meta

  public func meta(_ key: String) throws -> String? {
    try db.query("SELECT value FROM meta WHERE key = ?", .text(key)).first?.first?.text
  }

  public func setMeta(_ key: String, _ value: String?) throws {
    if let value {
      try db.run(
        "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        .text(key), .text(value))
    } else {
      try db.run("DELETE FROM meta WHERE key = ?", .text(key))
    }
  }

  // MARK: Outbox

  public func outbox() throws -> [Outbox.Entry] {
    try db.query("SELECT n, json FROM outbox ORDER BY n").compactMap { row in
      guard let n = row[0].int, let e = decode(row[1].text, as: Outbox.Entry.self) else {
        return nil
      }
      var entry = e
      entry.n = n
      return entry
    }
  }

  /// Appends an entry; returns its number.
  @discardableResult
  public func append(_ e: Outbox.Entry) throws -> Int {
    try db.run("INSERT INTO outbox (json) VALUES (?)", .text(try json(e)))
    return try db.query("SELECT last_insert_rowid()").first?.first?.int ?? 0
  }

  public func replace(_ e: Outbox.Entry) throws {
    try db.run("UPDATE outbox SET json = ? WHERE n = ?", .text(try json(e)), .int(Int64(e.n)))
  }

  public func remove(outbox n: Int) throws {
    try db.run("DELETE FROM outbox WHERE n = ?", .int(Int64(n)))
  }

  // MARK: Resetting

  /// Empties the synced copy (not the outbox): another server database.
  public func clearMirror() throws {
    try db.transaction {
      try db.exec(
        "DELETE FROM bookmarks; DELETE FROM bookmarks_fts; DELETE FROM collections; DELETE FROM highlights;"
      )
      try setMeta("cursor", nil)
    }
  }

  /// Forgets everything (another server or token).
  public func reset() throws {
    try clearMirror()
    try db.exec("DELETE FROM outbox; DELETE FROM meta;")
  }
}
