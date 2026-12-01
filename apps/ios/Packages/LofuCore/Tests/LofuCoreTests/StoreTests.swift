import Foundation
import Testing

@testable import LofuCore

@Suite struct LocalStoreTests {
  @Test func storesAndSearchesOffline() throws {
    let s = try LocalStore.inMemory()
    try s.put([
      bm("a", title: "Mixture of Experts Explained", tags: ["mldl"]),
      bm("b", title: "组件尽量写成纯函数", note: "副作用"),
      bm("c", title: "Sourdough", trashed: true),
    ])
    #expect(try s.bookmarks().count == 3)
    #expect(try s.searchIds("experts") == ["a"])
    #expect(try s.searchIds("纯函数") == ["b"])
    #expect(try s.searchIds("MLDL mixture") == ["a"])
    #expect(try s.searchIds("ab") == nil)  // Too short for trigrams: the caller matches.
    // A tombstone deletes the row and its index entry.
    var gone = bm("a")
    gone.deletedAt = "2026-01-02T00:00:00Z"
    try s.put([gone])
    #expect(try s.searchIds("experts") == [])
    #expect(try s.bookmark("a") == nil)
  }

  @Test func metaHighlightsAndOutbox() throws {
    let s = try LocalStore.inMemory()
    try s.setMeta("cursor", "42")
    #expect(try s.meta("cursor") == "42")
    try s.put([Highlight(id: "h1", bookmarkId: "a", quote: "q"), Highlight(id: "h2", bookmarkId: "a", quote: "r")])
    #expect(try s.highlightCounts() == ["a": 2])
    let n = try s.append(Outbox.Entry(op: .delete(id: "x")))
    try s.append(Outbox.Entry(op: .renameTag(from: "a", to: "b")))
    #expect(try s.outbox().map(\.op) == [.delete(id: "x"), .renameTag(from: "a", to: "b")])
    try s.remove(outbox: n)
    #expect(try s.outbox().count == 1)
    try s.reset()
    #expect(try s.outbox().isEmpty && s.meta("cursor") == nil)
  }

  @Test func reopensFromDisk() throws {
    let path = FileManager.default.temporaryDirectory.appending(path: "lofu-\(UUID()).sqlite").path
    do {
      let s = try LocalStore(path: path)
      try s.put([bm("a", title: "kept")])
    }
    let again = try LocalStore(path: path)
    #expect(try again.bookmark("a")?.title == "kept")
    #expect(try again.db.query("PRAGMA journal_mode").first?.first?.text == "wal")
  }
}

@MainActor @Suite struct SyncTests {
  func library(_ server: FakeServer) throws -> Library {
    Library(
      store: try LocalStore.inMemory(),
      client: APIClient(login: Login(server: "http://lofu.test", token: "t"), transport: server))
  }

  @Test func deltaSyncPagesAndCursor() async throws {
    var calls = 0
    let server = FakeServer { _, path, _ in
      if path.hasPrefix("/v1/settings") { return (200, ["skipDomains": ["x.com"]]) }
      calls += 1
      if path.contains("since=0") {
        return (200, page(cursor: 2, more: true, bookmarks: [bm("a"), bm("b", created: "2026-02-01T00:00:00Z")]))
      }
      return (200, page(cursor: 3, bookmarks: [bm("c", trashed: true)], collections: [["id": "c1", "name": "MLDL", "sort": 0]]))
    }
    let lib = try library(server)
    await lib.sync()
    #expect(lib.syncError == nil)
    #expect(lib.bookmarks.map(\.id) == ["b", "c", "a"])  // Ties: by id, the same everywhere.
    #expect(lib.counts.all == 2 && lib.counts.trash == 1)
    #expect(lib.collections.map(\.name) == ["MLDL"])
    #expect(lib.skipDomains == ["x.com"])
    #expect(try lib.store.meta("cursor") == "3")
    // The next sync starts where this one ended.
    await lib.sync()
    #expect(server.requests.last { $0.path.hasPrefix("/v1/sync") }?.path.contains("since=3") == true)
  }

  @Test func anotherGenerationResyncsFromZero() async throws {
    var gen = "g1"
    let server = FakeServer { _, path, _ in
      if path.hasPrefix("/v1/settings") { return (404, ["error": "no"]) }
      if gen == "g1" { return (200, page(cursor: 10, bookmarks: [bm("old")], generation: "g1")) }
      // A backup restored: older seqs, and "old" isn't in it.
      if path.contains("since=0") { return (200, page(cursor: 4, bookmarks: [bm("new")], generation: "g2")) }
      return (200, page(cursor: 12, generation: "g2"))
    }
    let lib = try library(server)
    await lib.sync()
    #expect(lib.bookmarks.map(\.id) == ["old"])
    gen = "g2"
    await lib.sync()
    #expect(lib.bookmarks.map(\.id) == ["new"])
    #expect(try lib.store.meta("cursor") == "4")
    #expect(try lib.store.meta("generation") == "g2")
  }

  @Test func offlineChangesWaitAndReplayInOrder() async throws {
    var serverState: [String: Bookmark] = ["a": bm("a")]
    let server = FakeServer { method, path, body in
      switch (method, path) {
      case ("PATCH", "/v1/bookmarks/a"):
        let p = try! JSONDecoder().decode(BookmarkPatch.self, from: body!)
        serverState["a"] = p.applied(to: serverState["a"]!)
        return (200, json(serverState["a"]!))
      case ("POST", "/v1/bookmarks"):
        let o = try! JSONSerialization.jsonObject(with: body!) as! [String: Any]
        let b = bm(o["id"] as! String, created: "2026-03-01T00:00:00Z", url: o["url"] as? String)
        serverState[b.id] = b
        return (201, json(b))
      case ("POST", "/v1/collections"):
        let o = try! JSONSerialization.jsonObject(with: body!) as! [String: Any]
        return (201, ["id": o["id"]!, "name": o["name"]!, "sort": 5])
      default:
        if path.hasPrefix("/v1/sync") { return (200, page(cursor: 1, bookmarks: Array(serverState.values))) }
        return (404, ["error": "?"])
      }
    }
    let lib = try library(server)
    await lib.sync()
    server.offline = true
    try await lib.setFavorite("a", true)
    try await lib.update("a", BookmarkPatch(title: "Renamed"))
    let (added, existing) = try await lib.add("https://new.example/x", into: .favorites)
    let col = try await lib.createCollection("Later")
    #expect(!existing)
    #expect(lib.offline)
    // Applied at once, and waiting: the two edits of "a" are one.
    #expect(lib.bookmark("a")?.favorite == true && lib.bookmark("a")?.title == "Renamed")
    #expect(lib.bookmark(added.id)?.favorite == true)
    #expect(lib.collection(col.id)?.name == "Later")
    #expect(lib.pending == 3)
    // A sync from the server while offline changes keeps them on top.
    lib.apply(SyncPage(cursor: 1, hasMore: false, bookmarks: [bm("a")]))
    #expect(lib.bookmark("a")?.title == "Renamed")

    server.offline = false
    await lib.sync()
    #expect(lib.pending == 0)
    let sent = server.requests.filter { $0.method != "GET" }.map { "\($0.method) \($0.path)" }
    #expect(sent == ["PATCH /v1/bookmarks/a", "POST /v1/bookmarks", "POST /v1/collections"])
    #expect(serverState["a"]?.title == "Renamed" && serverState["a"]?.favorite == true)
    #expect(lib.bookmark(added.id) != nil)
    // The outbox survives a relaunch.
    #expect(try lib.store.outbox().isEmpty)
  }

  @Test func refusedChangesAreUndone() async throws {
    let server = FakeServer { method, path, _ in
      if path.hasPrefix("/v1/sync") { return (200, page(cursor: 1, bookmarks: [bm("a", title: "Server")])) }
      if path.hasPrefix("/v1/settings") { return (200, ["skipDomains": []]) }
      if method == "PATCH" { return (400, ["error": "title too long", "code": "INVALID_REQUEST"]) }
      if method == "GET", path == "/v1/bookmarks/a" { return (200, json(bm("a", title: "Server"))) }
      if method == "GET", path == "/v1/bookmarks/a/highlights" { return (200, ["items": []]) }
      if method == "POST", path == "/v1/collections" { return (409, ["error": "exists"]) }
      return (404, ["error": "?"])
    }
    let lib = try library(server)
    var refused: [String] = []
    lib.onRefused = { refused.append($0) }
    await lib.sync()
    await #expect(throws: APIError.self) { try await lib.update("a", BookmarkPatch(title: "Mine")) }
    #expect(lib.bookmark("a")?.title == "Server")
    await #expect(throws: APIError.self) { try await lib.createCollection("Dup") }
    #expect(lib.collections.isEmpty)
    #expect(lib.pending == 0 && refused.count == 2)
  }

  @Test func highlightsOfflineAndRemovedBeforeSending() async throws {
    let server = FakeServer { method, path, body in
      if path.hasPrefix("/v1/sync") { return (200, page(cursor: 1, bookmarks: [bm("a")])) }
      if method == "POST", path == "/v1/bookmarks/a/highlights" {
        var o = try! JSONSerialization.jsonObject(with: body!) as! [String: Any]
        o["bookmarkId"] = "a"
        return (201, o)
      }
      return (200, ["skipDomains": []])
    }
    let lib = try library(server)
    await lib.sync()
    server.offline = true
    let h1 = try await lib.addHighlight("a", TextQuote(quote: "one"))
    let h2 = try await lib.addHighlight("a", TextQuote(quote: "two"))
    #expect(lib.highlightCount("a") == 2 && lib.counts.highlights == 1)
    try await lib.removeHighlight(h1)  // Never sent: forgotten.
    #expect(lib.pending == 1 && lib.highlights(of: "a").map(\.id) == [h2.id])
    server.offline = false
    await lib.flush()
    #expect(server.requests.filter { $0.method == "POST" }.count == 1)
  }

  @Test func tagsAndCollectionsLocally() async throws {
    let server = FakeServer { _, path, _ in
      if path.hasPrefix("/v1/sync") {
        return (200, page(cursor: 1, bookmarks: [bm("a", tags: ["x", "y"], collection: "c1"), bm("b", tags: ["x"])],
          collections: [["id": "c1", "name": "One", "sort": 0], ["id": "c2", "name": "Two", "sort": 1]]))
      }
      return (200, ["updated": 1, "skipDomains": [], "id": "c2", "name": "Two", "sort": 0])
    }
    let lib = try library(server)
    await lib.sync()
    #expect(lib.tags.map(\.name) == ["x", "y"])
    try await lib.renameTag("x", to: "Y")
    #expect(lib.bookmark("a")?.tags == ["y"] && lib.bookmark("b")?.tags == ["y"])
    try await lib.deleteCollection("c1")
    #expect(lib.bookmark("a")?.collectionId == nil && lib.counts.unsorted == 2)
    #expect(lib.localSearch("#y", in: .all).count == 2)
    #expect(lib.localSearch("b", in: .all).map(\.id).contains("b"))
  }

  @Test func savedForComparesNormalizedUrls() async throws {
    let server = FakeServer { _, path, _ in
      if path.hasPrefix("/v1/sync") {
        return (200, page(cursor: 1, bookmarks: [bm("a", url: "https://www.example.com/p?utm_source=x")]))
      }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try library(server)
    await lib.sync()
    let r = try await lib.add("http://example.com/p", into: .all)
    #expect(r.existing && r.bookmark.id == "a")
    #expect(server.requests.allSatisfy { $0.method == "GET" })
  }

  @Test func savingATrashedOrDeletedLinkIsANewSave() async throws {
    // The server brings a trashed (or deleted) bookmark back under its old id, with 201.
    let server = FakeServer { method, path, body in
      if path.hasPrefix("/v1/sync") {
        return (200, page(cursor: 1, bookmarks: [bm("a", url: "https://example.com/p", trashed: true)]))
      }
      if method == "POST", path == "/v1/bookmarks" {
        let o = try! JSONSerialization.jsonObject(with: body!) as! [String: Any]
        return (201, json(bm("a", url: o["url"] as? String)))
      }
      return (200, ["skipDomains": [String]()])
    }
    let lib = try library(server)
    await lib.sync()
    let r = try await lib.add("https://example.com/p", into: .all)
    #expect(!r.existing && r.bookmark.id == "a" && !r.bookmark.trashed)
    #expect(lib.bookmarks.count == 1)
  }

  @Test func anotherServerStartsAfresh() throws {
    let store = try LocalStore.inMemory()
    try store.setMeta("server", "http://old")
    try store.put([bm("a")])
    let fake = FakeServer { _, _, _ in (500, [String: Any]()) }
    let lib = Library(
      store: store, client: APIClient(login: Login(server: "http://new", token: "t"), transport: fake))
    #expect(lib.bookmarks.isEmpty)
  }
}

@Suite struct KeepTests {
  @Test func keepModes() {
    let all = [
      bm("1"), bm("2"), bm("3", trashed: true),
      bm("4", domain: "x.com"), bm("5", status: .failed),
    ]
    #expect(toKeep(all, mode: .opened, skipDomains: []).isEmpty)
    #expect(toKeep(all, mode: .all, skipDomains: ["x.com"]).map(\.id) == ["1", "2"])
    #expect(toKeep(all, mode: .recent, skipDomains: []).map(\.id) == ["1", "2", "4"])
  }

  @Test func filesOnDisk() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "lofu-files-\(UUID())")
    let f = ArticleFiles(root: root)
    f.keep("b1", Article(markdown: "# Hi"))
    f.keepPicture("b1", url: "https://s/p.png", data: Data([0x89, 0x50, 0x4E, 0x47]), type: "image/png")
    #expect(f.keptIds() == ["b1"])
    #expect(f.article("b1")?.markdown == "# Hi")
    #expect(f.picture("b1", url: "https://s/p.png")?.1 == "image/png")
    #expect(f.bytes() > 0)
    f.remove("b1")
    #expect(f.keptIds().isEmpty && !f.hasPicture("b1", url: "https://s/p.png"))
  }
}
