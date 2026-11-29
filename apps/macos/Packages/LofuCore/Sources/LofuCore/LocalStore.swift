import Foundation

/// The library kept on the device: a mirror of the server's bookmarks,
/// collections and highlights (as `/v1/sync` brings them, under the changes
/// still waiting), the sync cursor and generation, the outbox of changes
/// waiting for the server, and an FTS5 index for searching offline.
///
/// The app is the only writer; every write goes through here.
public final class LocalStore: @unchecked Sendable {
  public let db: SQLiteDB
  static let schemaVersion = 1

  public init(path: String) throws {
    db = try SQLiteDB(path: path)
    try migrate()
  }

  /// An in-memory store (tests, previews).
  public static func inMemory() throws -> LocalStore { try LocalStore(path: ":memory:") }

  private func migrate() throws {
    if db.userVersion >= LocalStore.schemaVersion { return }
    try db.transaction {
      try db.exec(
        """
        CREATE TABLE IF NOT EXISTS bookmarks(
          id TEXT PRIMARY KEY,
          json TEXT NOT NULL,
          created_at TEXT NOT NULL,
          url_key TEXT
        );
        CREATE INDEX IF NOT EXISTS bookmarks_url_key ON bookmarks(url_key);
        CREATE TABLE IF NOT EXISTS collections(id TEXT PRIMARY KEY, json TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS highlights(
          id TEXT PRIMARY KEY,
          bookmark_id TEXT NOT NULL,
          json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS highlights_bookmark ON highlights(bookmark_id);
        CREATE TABLE IF NOT EXISTS article_text(id TEXT PRIMARY KEY, text TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS outbox(n INTEGER PRIMARY KEY AUTOINCREMENT, op TEXT NOT NULL);
        CREATE VIRTUAL TABLE IF NOT EXISTS bookmarks_fts USING fts5(
          title, excerpt, note, url, tags, highlights, content,
          tokenize = 'trigram case_sensitive 0'
        );
        """)
      try db.setUserVersion(LocalStore.schemaVersion)
    }
  }

  static let decoder = JSONDecoder()
  static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys]
    return e
  }()

  static func json<T: Encodable>(_ v: T) -> String {
    String(decoding: (try? encoder.encode(v)) ?? Data("null".utf8), as: UTF8.self)
  }

  static func decode<T: Decodable>(_ s: String?, as: T.Type = T.self) -> T? {
    guard let s else { return nil }
    return try? decoder.decode(T.self, from: Data(s.utf8))
  }

  // MARK: Meta

  public func meta(_ key: String) -> String? {
    (try? db.scalarText("SELECT value FROM meta WHERE key = ?", .text(key))) ?? nil
  }

  public func setMeta(_ key: String, _ value: String?) {
    if let value {
      try? db.run(
        "INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        .text(key), .text(value))
    } else {
      try? db.run("DELETE FROM meta WHERE key = ?", .text(key))
    }
  }

  public func metaJSON<T: Decodable>(_ key: String, as: T.Type = T.self) -> T? {
    LocalStore.decode(meta(key), as: T.self)
  }

  public func setMetaJSON<T: Encodable>(_ key: String, _ value: T) {
    setMeta(key, LocalStore.json(value))
  }

  public var cursor: Int {
    get { Int(meta("cursor") ?? "") ?? 0 }
    set { setMeta("cursor", String(newValue)) }
  }

  public var generation: String? {
    get { meta("generation") }
    set { setMeta("generation", newValue) }
  }

  /// The server the mirror came from; another one's mirror is dropped.
  public var server: String? {
    get { meta("server") }
    set { setMeta("server", newValue) }
  }

  // MARK: Bookmarks

  public func bookmarks() -> [Bookmark] {
    (try? db.query("SELECT json FROM bookmarks") { LocalStore.decode($0.text(0), as: Bookmark.self) })?
      .compactMap { $0 } ?? []
  }

  public func bookmark(_ id: String) -> Bookmark? {
    LocalStore.decode(try? db.scalarText("SELECT json FROM bookmarks WHERE id = ?", .text(id)))
  }

  public func upsert(bookmarks list: [Bookmark]) {
    guard !list.isEmpty else { return }
    try? db.transaction {
      for b in list {
        try db.run(
          """
          INSERT INTO bookmarks(id, json, created_at, url_key) VALUES(?, ?, ?, ?)
          ON CONFLICT(id) DO UPDATE SET json = excluded.json, created_at = excluded.created_at,
            url_key = excluded.url_key
          """,
          .text(b.id), .text(LocalStore.json(b)), .text(b.createdAt),
          URLNormalize.key(b.url).map { .text($0) } ?? .null)
        try reindex(b.id)
      }
    }
  }

  public func deleteBookmark(_ id: String) {
    try? db.transaction {
      if let rowid = try db.scalarInt("SELECT rowid FROM bookmarks WHERE id = ?", .text(id)) {
        try db.run("DELETE FROM bookmarks_fts WHERE rowid = ?", .int(rowid))
      }
      try db.run("DELETE FROM bookmarks WHERE id = ?", .text(id))
      try db.run("DELETE FROM highlights WHERE bookmark_id = ?", .text(id))
      try db.run("DELETE FROM article_text WHERE id = ?", .text(id))
    }
  }

  /// The bookmark saved for a URL, as the server compares them (`normalizeUrl`).
  public func bookmark(forURL url: String) -> Bookmark? {
    guard let key = URLNormalize.key(url) else { return nil }
    return LocalStore.decode(
      try? db.scalarText("SELECT json FROM bookmarks WHERE url_key = ? LIMIT 1", .text(key)))
  }

  // MARK: Collections

  public func collections() -> [BookmarkCollection] {
    (try? db.query("SELECT json FROM collections") { LocalStore.decode($0.text(0), as: BookmarkCollection.self) })?
      .compactMap { $0 } ?? []
  }

  public func upsert(collections list: [BookmarkCollection]) {
    guard !list.isEmpty else { return }
    try? db.transaction {
      for c in list {
        try db.run(
          "INSERT INTO collections(id, json) VALUES(?, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
          .text(c.id), .text(LocalStore.json(c)))
      }
    }
  }

  public func deleteCollection(_ id: String) {
    try? db.run("DELETE FROM collections WHERE id = ?", .text(id))
  }

  // MARK: Highlights

  public func highlights() -> [Highlight] {
    (try? db.query("SELECT json FROM highlights") { LocalStore.decode($0.text(0), as: Highlight.self) })?
      .compactMap { $0 } ?? []
  }

  public func highlights(of bookmarkId: String) -> [Highlight] {
    (try? db.query(
      "SELECT json FROM highlights WHERE bookmark_id = ? ORDER BY json ->> 'createdAt', id",
      .text(bookmarkId)
    ) { LocalStore.decode($0.text(0), as: Highlight.self) })?.compactMap { $0 } ?? []
  }

  public func upsert(highlights list: [Highlight]) {
    guard !list.isEmpty else { return }
    try? db.transaction {
      var touched = Set<String>()
      for h in list {
        try db.run(
          """
          INSERT INTO highlights(id, bookmark_id, json) VALUES(?, ?, ?)
          ON CONFLICT(id) DO UPDATE SET bookmark_id = excluded.bookmark_id, json = excluded.json
          """,
          .text(h.id), .text(h.bookmarkId), .text(LocalStore.json(h)))
        touched.insert(h.bookmarkId)
      }
      for id in touched { try reindex(id) }
    }
  }

  public func deleteHighlight(_ id: String) {
    try? db.transaction {
      let owner = try db.scalarText("SELECT bookmark_id FROM highlights WHERE id = ?", .text(id))
      try db.run("DELETE FROM highlights WHERE id = ?", .text(id))
      if let owner { try reindex(owner) }
    }
  }

  /// Bookmark id → number of live highlights.
  public func highlightCounts() -> [String: Int] {
    let rows = (try? db.query("SELECT bookmark_id, count(*) FROM highlights GROUP BY bookmark_id") {
      ($0.text(0) ?? "", Int($0.int(1)))
    }) ?? []
    return Dictionary(rows, uniquingKeysWith: +)
  }

  // MARK: Article text (for searching offline)

  /// The plain text of a kept article, indexed with its bookmark.
  public func setArticleText(_ id: String, _ text: String?) {
    try? db.transaction {
      if let text {
        try db.run(
          "INSERT INTO article_text(id, text) VALUES(?, ?) ON CONFLICT(id) DO UPDATE SET text = excluded.text",
          .text(id), .text(text))
      } else {
        try db.run("DELETE FROM article_text WHERE id = ?", .text(id))
      }
      try reindex(id)
    }
  }

  public func clearArticleText() {
    try? db.transaction {
      let ids = try db.query("SELECT id FROM article_text") { $0.text(0) ?? "" }
      try db.run("DELETE FROM article_text")
      for id in ids { try reindex(id) }
    }
  }

  /// Rebuilds a bookmark's search document (the bookmark, its highlights, its text).
  private func reindex(_ id: String) throws {
    guard let rowid = try db.scalarInt("SELECT rowid FROM bookmarks WHERE id = ?", .text(id)) else {
      return
    }
    try db.run("DELETE FROM bookmarks_fts WHERE rowid = ?", .int(rowid))
    try db.run(
      """
      INSERT INTO bookmarks_fts(rowid, title, excerpt, note, url, tags, highlights, content)
      SELECT b.rowid, b.json ->> 'title', b.json ->> 'excerpt', b.json ->> 'note', b.json ->> 'url',
        (SELECT group_concat(value, ' ') FROM json_each(b.json -> 'tags')),
        (SELECT group_concat(h.json ->> 'quote', ' ') FROM highlights h WHERE h.bookmark_id = b.id),
        (SELECT text FROM article_text t WHERE t.id = b.id)
      FROM bookmarks b WHERE b.rowid = ?
      """, .int(rowid))
  }

  // MARK: Search

  public struct LocalHit: Sendable, Equatable {
    public var id: String
    public var snippet: String?
    public init(id: String, snippet: String? = nil) {
      self.id = id
      self.snippet = snippet
    }
  }

  /// Searches the kept library: every word must appear (in the title,
  /// description, note, address, tags, highlights or kept text); a `-word`
  /// must not. Returns ids, best match first, with a `<mark>`ed snippet.
  public func search(_ words: String, limit: Int = 500) -> [LocalHit] {
    let tokens = Query.tokenize(words).map { t -> (String, Bool) in
      let not = t.hasPrefix("-") && t.count > 1
      let body = not ? String(t.dropFirst()) : t
      return (body.replacingOccurrences(of: "\"", with: "").lowercased(), not)
    }.filter { !$0.0.trimmingCharacters(in: .whitespaces).isEmpty }
    let positive = tokens.filter { !$0.1 }.map(\.0)
    let negative = tokens.filter(\.1).map(\.0)
    // Trigrams need three characters: shorter words are checked by hand.
    let indexed = positive.filter { $0.count >= 3 }
    let byHand = positive.filter { $0.count < 3 }

    var rows: [(id: String, snippet: String?, text: String)] = []
    let fields = "coalesce(f.title,'')||' '||coalesce(f.excerpt,'')||' '||coalesce(f.note,'')||' '||coalesce(f.url,'')||' '||coalesce(f.tags,'')||' '||coalesce(f.highlights,'')||' '||coalesce(f.content,'')"
    if !indexed.isEmpty {
      let match = indexed.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" }
        .joined(separator: " AND ")
      rows =
        (try? db.query(
          """
          SELECT b.id, snippet(bookmarks_fts, -1, '<mark>', '</mark>', '…', 64), \(fields)
          FROM bookmarks_fts f JOIN bookmarks b ON b.rowid = f.rowid
          WHERE bookmarks_fts MATCH ? ORDER BY bm25(bookmarks_fts, 10, 4, 4, 2, 6, 3, 1) LIMIT ?
          """, .text(match), .int(Int64(limit * 2))
        ) { ($0.text(0) ?? "", $0.text(1), $0.text(2) ?? "") }) ?? []
    } else {
      rows =
        (try? db.query(
          """
          SELECT b.id, NULL, \(fields)
          FROM bookmarks_fts f JOIN bookmarks b ON b.rowid = f.rowid
          ORDER BY b.created_at DESC
          """
        ) { ($0.text(0) ?? "", $0.text(1), $0.text(2) ?? "") }) ?? []
    }
    let out = rows.filter { r in
      let t = r.text.lowercased()
      return byHand.allSatisfy { t.contains($0) } && !negative.contains { t.contains($0) }
    }
    return out.prefix(limit).map { r in
      LocalHit(
        id: r.id,
        snippet: r.snippet.flatMap {
          $0.contains("<mark>")
            ? $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression) : nil
        })
    }
  }

  // MARK: Outbox

  public func outbox() -> [OutboxOp] {
    (try? db.query("SELECT op FROM outbox ORDER BY n") { LocalStore.decode($0.text(0), as: OutboxOp.self) })?
      .compactMap { $0 } ?? []
  }

  public func setOutbox(_ ops: [OutboxOp]) {
    try? db.transaction {
      try db.run("DELETE FROM outbox")
      for op in ops { try db.run("INSERT INTO outbox(op) VALUES(?)", .text(LocalStore.json(op))) }
    }
  }

  // MARK: Clearing

  /// Empties the synced copy (not the outbox, nor kept articles' text).
  public func clearMirror() {
    try? db.transaction {
      try db.exec(
        """
        DELETE FROM bookmarks; DELETE FROM collections; DELETE FROM highlights;
        DELETE FROM bookmarks_fts;
        """)
      setMeta("cursor", nil)
    }
  }

  /// Forgets everything (a different server or token).
  public func reset() {
    try? db.transaction {
      try db.exec(
        """
        DELETE FROM bookmarks; DELETE FROM collections; DELETE FROM highlights;
        DELETE FROM bookmarks_fts; DELETE FROM article_text; DELETE FROM outbox; DELETE FROM meta;
        """)
    }
  }
}
