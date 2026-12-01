import Foundation
import Testing

@testable import LofuCore

/// A fake lofu server: answers by method and path, records what was sent,
/// and can be "unreachable".
final class FakeServer: HTTPTransport, @unchecked Sendable {
  struct Call {
    var method: String
    var path: String
    var body: [String: Any]?
  }

  private let lock = NSLock()
  private var _calls: [Call] = []
  var calls: [Call] { lock.withLock { _calls } }
  var offline = false
  var handler: (String, String, [String: Any]?) -> (Int, Any) = { _, _, _ in (404, ["error": "no"]) }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    if lock.withLock({ offline }) { throw URLError(.notConnectedToInternet) }
    let url = request.url!
    let path = url.path() + (url.query().map { "?\($0)" } ?? "")
    let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let method = request.httpMethod ?? "GET"
    lock.withLock { _calls.append(Call(method: method, path: path, body: body)) }
    let (status, json) = handler(method, path, body)
    let data = try JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed])
    let res = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    return (data, res)
  }
}

func bookmarkJSON(
  _ id: String, url: String? = nil, seq: Int = 1, createdAt: String = "2026-11-05T10:00:00.000Z",
  extra: [String: Any] = [:]
) -> [String: Any] {
  var b: [String: Any] = [
    "id": id, "url": url ?? "https://example.com/\(id)", "title": "Title \(id)", "excerpt": NSNull(),
    "note": NSNull(), "coverUrl": NSNull(), "coverProxy": NSNull(), "faviconUrl": NSNull(),
    "domain": "example.com", "type": "article", "tags": [String](), "collectionId": NSNull(),
    "favorite": false, "trashed": false, "wordCount": 1200, "lang": "en",
    "author": NSNull(), "publishedAt": NSNull(), "contentStatus": "ok", "contentError": NSNull(),
    "extractedAt": NSNull(), "sort": -1, "createdAt": createdAt, "updatedAt": createdAt,
    "deletedAt": NSNull(), "seq": seq,
  ]
  for (k, v) in extra { b[k] = v }
  return b
}

func page(
  cursor: Int, generation: String = "gen-1", hasMore: Bool = false,
  bookmarks: [[String: Any]] = [], collections: [[String: Any]] = [],
  highlights: [[String: Any]] = []
) -> [String: Any] {
  [
    "cursor": cursor, "hasMore": hasMore, "bookmarks": bookmarks, "collections": collections,
    "highlights": highlights, "generation": generation, "serverSeq": cursor,
  ]
}

@MainActor
func makeLibrary(_ server: FakeServer) throws -> Library {
  let store = try LocalStore.inMemory()
  let api = APIClient(config: ServerConfig(server: "http://lofu.test/", token: "t"), transport: server)
  let lib = Library(store: store, api: api)
  lib.load()
  return lib
}

@MainActor @Suite struct LibraryTests {
  @Test func deltaSyncAppliesPagesAndTombstones() async throws {
    let server = FakeServer()
    var since: [String] = []
    server.handler = { method, path, _ in
      if path.hasPrefix("/v1/sync") {
        since.append(path)
        if path.contains("since=0") {
          return (200, page(cursor: 2, hasMore: true, bookmarks: [bookmarkJSON("a", seq: 1)]))
        }
        if path.contains("since=2") {
          return (
            200,
            page(
              cursor: 4, bookmarks: [bookmarkJSON("b", seq: 3)],
              collections: [["id": "c1", "name": "Reading", "parentId": NSNull(), "sort": 0,
                             "color": NSNull(), "createdAt": "2026-11-01T00:00:00Z",
                             "updatedAt": "2026-11-01T00:00:00Z", "deletedAt": NSNull(), "seq": 2]],
              highlights: [["id": "h1", "bookmarkId": "a", "quote": "q", "prefix": "", "suffix": "",
                            "note": NSNull(), "color": NSNull(), "createdAt": "2026-11-01T00:00:00Z",
                            "updatedAt": "2026-11-01T00:00:00Z", "deletedAt": NSNull(), "seq": 4]]))
        }
        return (200, page(cursor: 5, bookmarks: [bookmarkJSON("a", seq: 5, extra: ["deletedAt": "2026-11-06T00:00:00Z"])]))
      }
      if path == "/v1/settings" { return (200, ["skipDomains": ["x.com"]]) }
      return (404, ["error": "?"])
    }
    let lib = try makeLibrary(server)
    await lib.sync()
    #expect(lib.syncError == nil)
    #expect(lib.bookmarks.map(\.id).sorted() == ["a", "b"])
    #expect(lib.collections.map(\.name) == ["Reading"])
    #expect(lib.highlightCount("a") == 1)
    #expect(lib.counts.highlights == 1)
    #expect(lib.store.cursor == 4)
    #expect(lib.skipDomains == ["x.com"])
    await lib.sync()
    #expect(lib.bookmarks.map(\.id) == ["b"])
    #expect(lib.store.cursor == 5)
    #expect(since == ["/v1/sync?since=0&limit=1000", "/v1/sync?since=2&limit=1000", "/v1/sync?since=4&limit=1000"])

    // The mirror survives a relaunch.
    let again = Library(store: lib.store, api: lib.api)
    again.load()
    #expect(again.bookmarks.map(\.id) == ["b"])
    #expect(again.collections.count == 1)
  }

  @Test func generationChangeResyncsFromZero() async throws {
    let server = FakeServer()
    var generation = "gen-1"
    server.handler = { _, path, _ in
      if path.hasPrefix("/v1/sync") {
        if generation == "gen-1" {
          return (200, page(cursor: 10, generation: "gen-1", bookmarks: [bookmarkJSON("old", seq: 10)]))
        }
        if path.contains("since=0") {
          return (200, page(cursor: 3, generation: "gen-2", bookmarks: [bookmarkJSON("new", seq: 3)]))
        }
        // An answer to the old cursor from the restored database.
        return (200, page(cursor: 10, generation: "gen-2", bookmarks: []))
      }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try makeLibrary(server)
    await lib.sync()
    #expect(lib.bookmarks.map(\.id) == ["old"])
    generation = "gen-2"
    await lib.sync()
    #expect(lib.bookmarks.map(\.id) == ["new"])
    #expect(lib.store.cursor == 3)
    #expect(lib.store.generation == "gen-2")
    let syncs = server.calls.filter { $0.path.hasPrefix("/v1/sync") }.map(\.path)
    #expect(syncs.suffix(2) == ["/v1/sync?since=10&limit=1000", "/v1/sync?since=0&limit=1000"])
  }

  @Test func offlineChangesWaitAndReplayInOrder() async throws {
    let server = FakeServer()
    server.handler = { method, path, body in
      if path.hasPrefix("/v1/sync") {
        return (200, page(cursor: 1, bookmarks: [bookmarkJSON("a", seq: 1)]))
      }
      if method == "PATCH" { return (200, bookmarkJSON("a", seq: 9, extra: body ?? [:])) }
      if method == "POST" && path == "/v1/bookmarks" {
        return (201, bookmarkJSON(body?["id"] as! String, url: body?["url"] as? String, seq: 10))
      }
      if method == "POST" && path.hasSuffix("/highlights") {
        return (201, ["id": body?["id"] as! String, "bookmarkId": "a", "quote": body?["quote"] as! String,
                      "prefix": "", "suffix": "", "note": NSNull(), "color": NSNull(),
                      "createdAt": "2026-11-05T10:00:00Z", "updatedAt": "2026-11-05T10:00:00Z",
                      "deletedAt": NSNull(), "seq": 11])
      }
      if method == "POST" && path == "/v1/collections" {
        return (201, ["id": body?["id"] as! String, "name": body?["name"] as! String, "parentId": NSNull(),
                      "sort": 0, "color": NSNull(), "createdAt": "2026-11-05T10:00:00Z",
                      "updatedAt": "2026-11-05T10:00:00Z", "deletedAt": NSNull(), "seq": 12])
      }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try makeLibrary(server)
    await lib.sync()
    server.offline = true

    try await lib.update("a", BookmarkPatch(favorite: true))
    try await lib.update("a", BookmarkPatch(title: "Renamed"))
    let added = try await lib.add(url: "https://new.example/post")
    try await lib.addHighlight("a", TextQuote(quote: "kept offline"))
    let made = try await lib.createCollection("Later")
    // Applied at once, waiting in the outbox (the two patches merged).
    #expect(lib.bookmark("a")?.favorite == true)
    #expect(lib.bookmark(added.bookmark.id)?.url == "https://new.example/post")
    #expect(lib.highlightCount("a") == 1)
    #expect(lib.collections.map(\.id) == [made.id])
    #expect(lib.outbox.count == 4)
    #expect(lib.offline)
    // The outbox is durable.
    #expect(lib.store.outbox() == lib.outbox)

    server.offline = false
    await lib.sync()
    #expect(lib.outbox.isEmpty)
    let sent = server.calls.filter { $0.method != "GET" }
    #expect(sent.map(\.method) == ["PATCH", "POST", "POST", "POST"])
    #expect(sent[0].body?["favorite"] as? Bool == true)
    #expect(sent[0].body?["title"] as? String == "Renamed")
    #expect(sent[1].body?["id"] as? String == added.bookmark.id)
    #expect(sent[3].body?["id"] as? String == made.id)
    // Replayed before the sync.
    let order = server.calls.map { "\($0.method) \($0.path)" }
    let firstSync = order.lastIndex { $0.hasPrefix("GET /v1/sync") }!
    #expect(order.firstIndex { $0.hasPrefix("PATCH") }! < firstSync)
  }

  @Test func refusedChangeIsRolledBack() async throws {
    let server = FakeServer()
    server.handler = { method, path, _ in
      if path.hasPrefix("/v1/sync") { return (200, page(cursor: 1, bookmarks: [bookmarkJSON("a")])) }
      if method == "PATCH" { return (409, ["error": "changed since", "code": "SEQ_CONFLICT"]) }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try makeLibrary(server)
    await lib.sync()
    await #expect(throws: APIError.self) {
      try await lib.update("a", BookmarkPatch(title: "Renamed"))
    }
    #expect(lib.bookmark("a")?.title == "Title a")
    #expect(lib.store.bookmark("a")?.title == "Title a")
    #expect(lib.outbox.isEmpty)
  }

  @Test func deleteForeverAndCollectionsAndTags() async throws {
    let server = FakeServer()
    server.handler = { method, path, body in
      if path.hasPrefix("/v1/sync") {
        return (200, page(cursor: 1, bookmarks: [
          bookmarkJSON("a", extra: ["tags": ["rust", "perf"], "collectionId": "c1"]),
          bookmarkJSON("b", extra: ["tags": ["rust"]]),
        ], collections: [["id": "c1", "name": "One", "sort": 0, "seq": 1],
                         ["id": "c2", "name": "Two", "sort": 1, "seq": 1]]))
      }
      if path.hasPrefix("/v1/collections/") && method == "PATCH" {
        let id = String(path.split(separator: "/").last!)
        return (200, ["id": id, "name": body?["name"] as? String ?? id, "sort": body?["sort"] as? Double ?? 0, "seq": 3])
      }
      if path.hasPrefix("/v1/tags") { return (200, ["updated": 2]) }
      if method == "DELETE" { return (204, NSNull()) }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try makeLibrary(server)
    await lib.sync()
    try await lib.renameTag("rust", to: "Perf")
    #expect(lib.bookmark("a")?.tags == ["perf"])
    #expect(lib.tags.map(\.name) == ["perf"])
    try await lib.moveCollection("c2", by: -1)
    #expect(lib.collections.map(\.id) == ["c2", "c1"])
    try await lib.deleteCollection("c1")
    #expect(lib.bookmark("a")?.collectionId == nil)
    #expect(lib.counts.unsorted == 2)
    try await lib.deleteForever("b")
    #expect(lib.bookmark("b") == nil)
    #expect(lib.store.bookmark("b") == nil)
  }

  @Test func savingASavedLinkFindsIt() async throws {
    let server = FakeServer()
    server.handler = { method, path, _ in
      if path.hasPrefix("/v1/sync") {
        return (200, page(cursor: 1, bookmarks: [bookmarkJSON("a", url: "https://www.example.com/x?utm_source=feed")]))
      }
      if method == "POST" { return (200, bookmarkJSON("server-id", url: "https://short.example/s", seq: 4)) }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try makeLibrary(server)
    await lib.sync()
    let same = try await lib.add(url: "http://example.com/x")
    #expect(same.existing && same.bookmark.id == "a")
    // The server knew it under another URL: its bookmark takes the place of ours.
    let other = try await lib.add(url: "https://t.co/abc")
    #expect(other.existing && other.bookmark.id == "server-id")
    #expect(lib.bookmarks.count == 2)
  }

  @Test func savingATrashedOrDeletedLinkIsANewSave() async throws {
    // The server brings a trashed (or deleted) bookmark back under its old id, with 201.
    let server = FakeServer()
    server.handler = { method, path, _ in
      if path.hasPrefix("/v1/sync") {
        return (200, page(cursor: 1, bookmarks: [bookmarkJSON("a", url: "https://example.com/p", extra: ["trashed": true])]))
      }
      if method == "POST" { return (201, bookmarkJSON("a", url: "https://example.com/p", seq: 4)) }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try makeLibrary(server)
    await lib.sync()
    let r = try await lib.add(url: "https://example.com/p")
    #expect(!r.existing && r.bookmark.id == "a" && !r.bookmark.trashed)
    #expect(lib.bookmarks.count == 1)
  }
}

@Suite struct StoreTests {
  func b(_ id: String, title: String, note: String? = nil, tags: [String] = [], created: String = "2026-11-05T10:00:00.000Z") -> Bookmark {
    Bookmark(id: id, url: "https://example.com/\(id)", title: title, note: note, tags: tags, createdAt: created)
  }

  @Test func ftsSearchesTitlesNotesTagsHighlightsAndText() throws {
    let s = try LocalStore.inMemory()
    s.upsert(bookmarks: [
      b("1", title: "Sourdough hydration", tags: ["baking"]),
      b("2", title: "Rust ownership", note: "borrow checker notes"),
      b("3", title: "组件尽量写成纯函数"),
    ])
    s.upsert(highlights: [Highlight(id: "h", bookmarkId: "2", quote: "lifetimes are regions")])
    s.setArticleText("1", "Fermentation curves matter more than anything.")
    #expect(s.search("hydration").map(\.id) == ["1"])
    #expect(s.search("baking").map(\.id) == ["1"])
    #expect(s.search("borrow").map(\.id) == ["2"])
    #expect(s.search("regions").map(\.id) == ["2"])
    #expect(s.search("fermentation curves").map(\.id) == ["1"])
    #expect(s.search("纯函数").map(\.id) == ["3"])
    #expect(s.search("纯").map(\.id) == ["3"])
    #expect(s.search("rust -borrow").isEmpty)
    #expect(s.search("Fermentation").first?.snippet?.contains("<mark>") == true)
    // Updating a bookmark replaces its document.
    s.upsert(bookmarks: [b("1", title: "Pizza dough", tags: ["baking"])])
    #expect(s.search("hydration").isEmpty)
    #expect(s.search("pizza").map(\.id) == ["1"])
    s.deleteBookmark("1")
    #expect(s.search("pizza").isEmpty)
  }

  @Test func outboxAndMetaPersist() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lofu-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("lofu.sqlite").path
    do {
      let s = try LocalStore(path: path)
      s.cursor = 42
      s.generation = "g"
      s.setOutbox([.patch(id: "a", patch: BookmarkPatch(note: .some(nil))), .delete(id: "b")])
      #expect(try s.db.scalarText("PRAGMA journal_mode") == "wal")
    }
    let s = try LocalStore(path: path)
    #expect(s.cursor == 42 && s.generation == "g")
    #expect(s.outbox() == [.patch(id: "a", patch: BookmarkPatch(note: .some(nil))), .delete(id: "b")])
    s.clearMirror()
    #expect(s.cursor == 0 && s.outbox().count == 2)
    s.reset()
    #expect(s.outbox().isEmpty && s.generation == nil)
  }

  @Test func outboxRules() {
    var ops: [OutboxOp] = []
    ops = Outbox.enqueue(ops, .patch(id: "a", patch: BookmarkPatch(title: "One")))
    ops = Outbox.enqueue(ops, .patch(id: "a", patch: BookmarkPatch(title: "Two", favorite: nil)))
    #expect(ops == [.patch(id: "a", patch: BookmarkPatch(title: "Two"))])
    // Not into one already on its way.
    let sending = Outbox.enqueue(ops, .patch(id: "a", patch: BookmarkPatch(favorite: true)), sendingFirst: true)
    #expect(sending.count == 2)
    ops = Outbox.enqueue(ops, .addHighlight(bookmarkId: "a", id: "h", quote: TextQuote(quote: "x")))
    ops = Outbox.enqueue(ops, .removeHighlight(bookmarkId: "a", id: "h"))
    #expect(ops.count == 1)
    let pending = Outbox.pendingHighlights(
      "a", server: [Highlight(id: "s1", bookmarkId: "a", quote: "y")],
      ops: [.addHighlight(bookmarkId: "a", id: "n", quote: TextQuote(quote: "z")), .removeHighlight(bookmarkId: "a", id: "s1")])
    #expect(pending.map(\.id) == ["n"])
  }
}

@Suite struct DecodingTests {
  @Test func decodesASyncPage() throws {
    let json = try JSONSerialization.data(withJSONObject: page(
      cursor: 7, bookmarks: [bookmarkJSON("a", extra: ["coverProxy": "/img/sig?u=x", "type": "video"])]))
    let p = try JSONDecoder().decode(SyncPage.self, from: json)
    #expect(p.cursor == 7 && p.generation == "gen-1" && p.serverSeq == 7)
    #expect(p.bookmarks[0].type == .video && p.bookmarks[0].coverProxy == "/img/sig?u=x")
    #expect(p.bookmarks[0].sort == -1)
  }

  @Test func toleratesOlderServers() throws {
    let json = #"{"cursor":1,"hasMore":false,"bookmarks":[{"id":"a","url":"https://a.b/","title":"T","createdAt":"2026-01-01T00:00:00Z","type":"podcast"}],"collections":[],"highlights":[]}"#
    let p = try JSONDecoder().decode(SyncPage.self, from: Data(json.utf8))
    #expect(p.generation == nil)
    #expect(p.bookmarks[0].type == .link && p.bookmarks[0].sort == nil && !p.bookmarks[0].trashed)
    #expect(Manual.key(p.bookmarks[0]) == -1_767_225_600_000)
  }

  @Test func decodesArticleContent() throws {
    var b = bookmarkJSON("a")
    b["content"] = "# Hi\n\n![x](https://i/x.png)"
    b["contentFormat"] = "markdown"
    b["images"] = [["src": "https://i/x.png", "width": 640, "height": 480, "proxy": "/img/s?u=x"]]
    b["formulas"] = [["tex": "x^2", "display": false, "width": 20, "height": 18, "depth": 4, "src": "/math/s?t=x"]]
    b["highlightCount"] = 0
    let a = try JSONDecoder().decode(BookmarkWithContent.self, from: JSONSerialization.data(withJSONObject: b))
    #expect(a.bookmark.id == "a" && a.content?.hasPrefix("# Hi") == true)
    #expect(a.images?.first?.width == 640)
    #expect(a.formulas?.first?.url(ink: "#1f1b16") == "/math/s?t=x&c=1f1b16")
  }

  @Test func patchEncodesClearedFieldsAsNull() throws {
    let data = try JSONEncoder().encode(BookmarkPatch(note: .some(nil), collectionId: .some(nil), favorite: true))
    let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    #expect(obj["note"] is NSNull && obj["collectionId"] is NSNull && obj["favorite"] as? Bool == true)
    #expect(obj["title"] == nil)
    let back = try JSONDecoder().decode(BookmarkPatch.self, from: data)
    #expect(back == BookmarkPatch(note: .some(nil), collectionId: .some(nil), favorite: true))
  }

  @Test func searchPath() {
    let p = APIClient.searchPath(
      "rust #perf", .init(collectionId: "c 1", favorite: true, type: .article, trashed: false, tz: 480),
      offset: 60)
    #expect(p == "/v1/search?q=rust%20%23perf&limit=60&offset=60&tz=480&trashed=false&type=article&collectionId=c%201&favorite=true")
  }
}
