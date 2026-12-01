import Foundation
import Observation

/// Counts for the Library page and the sidebar, computed in one pass.
public struct LibraryCounts: Equatable, Sendable {
  public var all = 0
  public var unsorted = 0
  public var favorites = 0
  public var highlights = 0
  public var trash = 0
  public var collections: [String: Int] = [:]
  public var tags: [String: Int] = [:]
  public var types: [BookmarkType: Int] = [:]

  public init() {}

  public func count(_ s: Source) -> Int {
    switch s {
    case .all: all
    case .unsorted: unsorted
    case .favorites: favorites
    case .highlights: highlights
    case .trash: trash
    case .collection(let id): collections[id] ?? 0
    case .tag(let name): tags[name] ?? 0
    case .type(let t): types[t] ?? 0
    }
  }
}

public struct TagCount: Hashable, Sendable, Identifiable {
  public var name: String
  public var count: Int
  public var id: String { name }
}

/// The library as the app sees it: the device's copy (SQLite), kept current
/// with `/v1/sync`, and the changes waiting for the server. Every change
/// applies here at once; offline it waits in the outbox and is sent, in
/// order, before the next sync; a change the server refuses is undone.
@MainActor @Observable
public final class Library {
  public private(set) var byId: [String: Bookmark] = [:]
  /// Live bookmarks, newest first.
  public private(set) var bookmarks: [Bookmark] = []
  /// In the server's own order.
  public private(set) var collections: [Collection] = []
  public private(set) var highlightCounts: [String: Int] = [:]
  public private(set) var counts = LibraryCounts()
  /// Most used first.
  public private(set) var tags: [TagCount] = []
  /// Sites whose bookmarks open as the page (Settings › Open as web pages).
  public private(set) var skipDomains: [String] = []

  public private(set) var syncing = false
  public private(set) var syncError: String?
  /// The last sync couldn't reach the server.
  public private(set) var offline = false
  /// False until the first snapshot or sync has landed.
  public private(set) var loaded = false
  public private(set) var lastSynced: Date?
  /// Changes waiting for the server.
  public private(set) var pending = 0
  /// Bumped on every change, for views that cache what they derive.
  public private(set) var version = 0

  public var client: APIClient?
  public let store: LocalStore
  /// After each successful sync (the app fetches articles ahead then).
  @ObservationIgnored public var onSynced: (() -> Void)?
  /// A change the server refused, with why (undone already).
  @ObservationIgnored public var onRefused: ((String) -> Void)?
  /// A bookmark deleted for good (its article copy goes too).
  @ObservationIgnored public var onRemoved: ((String) -> Void)?

  @ObservationIgnored private var outbox: [Outbox.Entry] = []
  @ObservationIgnored private var inflight: Int?
  @ObservationIgnored private var flushTask: Task<Void, Never>?
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var refusals: [Int: Error] = [:]
  @ObservationIgnored private var refetchIds: Set<String> = []
  @ObservationIgnored private var needsFullPull = false
  /// Bookmarks made here that the server answered with another of its own: already
  /// saved, or brought back from the Trash or a deletion (not `existing`).
  @ObservationIgnored private var createdAs: [String: (id: String, existing: Bool)] = [:]
  @ObservationIgnored private var cursor = 0
  @ObservationIgnored private var generation: String?

  public init(store: LocalStore, client: APIClient?) {
    self.store = store
    self.client = client
    load()
  }

  /// Reads the device's copy. A copy from another server is dropped.
  private func load() {
    if let server = client?.login.server, let had = try? store.meta("server"), had != server {
      try? store.reset()
    }
    if let server = client?.login.server { try? store.setMeta("server", server) }
    let list = (try? store.bookmarks()) ?? []
    byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    collections = (try? store.collections()) ?? []
    highlightCounts = (try? store.highlightCounts()) ?? [:]
    outbox = (try? store.outbox()) ?? []
    cursor = Int((try? store.meta("cursor")) ?? nil ?? "0") ?? 0
    generation = (try? store.meta("generation")) ?? nil
    if let raw = (try? store.meta("skipDomains")) ?? nil,
      let list = try? JSONDecoder().decode([String].self, from: Data(raw.utf8))
    {
      skipDomains = list
    }
    if let t = (try? store.meta("lastSynced")) ?? nil, let d = ISODate.parse(t) { lastSynced = d }
    recompute()
    loaded = !byId.isEmpty
  }

  /// Another server or token: forget the device's copy and start again.
  public func reset(client: APIClient?) {
    flushTask?.cancel()
    syncTask?.cancel()
    flushTask = nil
    syncTask = nil
    try? store.reset()
    self.client = client
    outbox = []
    refusals = [:]
    refetchIds = []
    cursor = 0
    generation = nil
    skipDomains = []
    lastSynced = nil
    syncError = nil
    offline = false
    load()
    loaded = false
  }

  // MARK: Derived

  private func recompute() {
    bookmarks = byId.values.filter { $0.deletedAt == nil }.sorted {
      $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id > $1.id
    }
    collections.sort { $0.sort != $1.sort ? $0.sort < $1.sort : $0.name.localizedCompare($1.name) == .orderedAscending }
    var c = LibraryCounts()
    for b in bookmarks {
      if b.trashed {
        c.trash += 1
        continue
      }
      c.all += 1
      if b.favorite { c.favorites += 1 }
      if (highlightCounts[b.id] ?? 0) > 0 { c.highlights += 1 }
      if let id = b.collectionId { c.collections[id, default: 0] += 1 } else { c.unsorted += 1 }
      for t in b.tags { c.tags[t, default: 0] += 1 }
      c.types[b.type, default: 0] += 1
    }
    counts = c
    tags = c.tags.map { TagCount(name: $0.key, count: $0.value) }.sorted {
      $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCompare($1.name) == .orderedAscending
    }
    pending = outbox.count
    version &+= 1
  }

  public func bookmark(_ id: String) -> Bookmark? { byId[id] }
  public func collection(_ id: String) -> Collection? { collections.first { $0.id == id } }
  public func collectionName(_ id: String?) -> String {
    id.flatMap { collection($0)?.name } ?? ""
  }
  public func highlightCount(_ id: String) -> Int { highlightCounts[id] ?? 0 }

  /// Whether a bookmark belongs to a source.
  public func matches(_ s: Source, _ b: Bookmark) -> Bool {
    switch s {
    case .all: !b.trashed
    case .unsorted: !b.trashed && b.collectionId == nil
    case .favorites: !b.trashed && b.favorite
    case .highlights: !b.trashed && highlightCount(b.id) > 0
    case .trash: b.trashed
    case .collection(let id): !b.trashed && b.collectionId == id
    case .tag(let name): !b.trashed && b.tags.contains(name)
    case .type(let t): !b.trashed && b.type == t
    }
  }

  public func bookmarks(in s: Source) -> [Bookmark] { bookmarks.filter { matches(s, $0) } }

  public func title(of s: Source) -> String {
    switch s {
    case .all: "All bookmarks"
    case .unsorted: "Unsorted"
    case .favorites: "Favorites"
    case .highlights: "Highlights"
    case .trash: "Trash"
    case .collection(let id): collection(id)?.name ?? "Collection"
    case .tag(let name): "#\(name)"
    case .type(let t): t.title
    }
  }

  /// Whether a bookmark opens as its page, never in the reader.
  public func opensAsPage(_ b: Bookmark) -> Bool { URLKey.onSite(b.domain, skipDomains) }

  /// The bookmark already saved for a URL, compared as the server compares them.
  public func savedFor(_ url: String) -> Bookmark? {
    guard let key = URLKey.key(url) else { return nil }
    // One in the Trash isn't saved: saving it again takes it out.
    return bookmarks.first { !$0.trashed && URLKey.key($0.url) == key }
  }

  /// A cover's URL to load: the server's proxy where it gives one.
  public func coverURL(_ b: Bookmark) -> URL? {
    if let p = b.coverProxy, let client { return URL(string: client.absolute(p)) }
    guard let raw = b.coverUrl, !raw.isEmpty else { return nil }
    guard let u = URL(string: raw, relativeTo: URL(string: b.url))?.absoluteURL,
      ["http", "https"].contains(u.scheme?.lowercased() ?? "")
    else { return nil }
    return u
  }

  public func highlights(of id: String) -> [Highlight] { (try? store.highlights(of: id)) ?? [] }

  // MARK: Search on the device

  /// Matches titles, addresses, descriptions, notes and tags on the device
  /// (the fallback when the server can't be asked), newest first. `#tag`
  /// narrows to a tag; conditions (`type:article`) are left to the filter.
  public func localSearch(_ query: String, in s: Source) -> [Bookmark] {
    var words: [String] = []
    var tagTerms: [String] = []
    for raw in query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) {
      if raw.hasPrefix("#"), raw.count > 1 {
        tagTerms.append(String(raw.dropFirst()))
      } else if raw.range(of: "^-?[a-z]+:", options: .regularExpression) != nil {
        continue
      } else {
        words.append(raw)
      }
    }
    let indexed = (try? store.searchIds(words.joined(separator: " "))) ?? nil
    return bookmarks.filter { b in
      guard s == .trash ? b.trashed : matches(s, b) else { return false }
      if let indexed, !indexed.contains(b.id) { return false }
      if !tagTerms.allSatisfy({ t in b.tags.contains(t) }) { return false }
      if words.isEmpty { return true }
      let hay = [b.title, b.url, b.excerpt ?? "", b.note ?? "", b.tags.joined(separator: " ")]
        .joined(separator: "\n").lowercased()
      return words.allSatisfy { hay.contains($0) }
    }
  }

  // MARK: Writing to the device's copy

  private func put(_ list: [Bookmark]) {
    try? store.put(list)
    for b in list {
      if b.deletedAt != nil { byId[b.id] = nil } else { byId[b.id] = b }
    }
  }

  private func removeLocal(_ id: String) {
    try? store.delete(bookmark: id)
    byId[id] = nil
    highlightCounts[id] = nil
    onRemoved?(id)
  }

  private func putCollections(_ list: [Collection]) {
    try? store.put(list)
    for c in list {
      collections.removeAll { $0.id == c.id }
      if c.deletedAt == nil { collections.append(c) }
    }
  }

  private func recountHighlights(_ bookmarkId: String) {
    let n = (try? store.highlights(of: bookmarkId).count) ?? 0
    highlightCounts[bookmarkId] = n == 0 ? nil : n
  }

  /// Applies a change to the device's copy (also over each synced page, for
  /// changes still waiting: the server's state under them).
  private func applyLocally(_ op: Outbox.Op) {
    switch op {
    case .create:
      break
    case .patch(let id, let patch):
      if let b = byId[id] { put([patch.applied(to: b)]) }
    case .delete(let id):
      if byId[id] != nil { removeLocal(id) }
    case .addHighlight(let h):
      try? store.put([h])
      recountHighlights(h.bookmarkId)
    case .removeHighlight(let id, let bookmarkId):
      try? store.delete(highlight: id)
      recountHighlights(bookmarkId)
    case .createCollection(let id, let name):
      if collection(id) == nil {
        let sort = (collections.map(\.sort).max() ?? -1) + 1
        putCollections([Collection(id: id, name: name, sort: sort)])
      }
    case .updateCollection(let id, let patch):
      if var c = collection(id) {
        if let n = patch.name { c.name = n }
        if let s = patch.sort { c.sort = s }
        putCollections([c])
      }
    case .deleteCollection(let id):
      try? store.delete(collection: id)
      collections.removeAll { $0.id == id }
      put(byId.values.filter { $0.collectionId == id }.map { b in
        var b = b
        b.collectionId = nil
        return b
      })
    case .renameTag(let from, let to):
      put(byId.values.filter { $0.tags.contains(from) }.map { b in
        var b = b
        var seen = Set<String>()
        b.tags = b.tags.map { $0 == from ? to : $0 }.filter { seen.insert($0).inserted }
        return b
      })
    case .deleteTag(let name):
      put(byId.values.filter { $0.tags.contains(name) }.map { b in
        var b = b
        b.tags.removeAll { $0 == name }
        return b
      })
    }
  }

  // MARK: The outbox

  /// Queues a change; consecutive edits of one bookmark become one (but not
  /// into the one on its way). Returns the entry's number.
  private func enqueue(_ op: Outbox.Op) -> Int {
    if case .patch(let id, let patch) = op, var last = outbox.last, last.n != inflight,
      case .patch(let lastId, let lastPatch) = last.op, lastId == id
    {
      last.op = .patch(id: id, patch: lastPatch.merged(with: patch))
      outbox[outbox.count - 1] = last
      try? store.replace(last)
      return last.n
    }
    if case .removeHighlight(let id, _) = op,
      let i = outbox.firstIndex(where: {
        if case .addHighlight(let h) = $0.op { return h.id == id }
        return false
      }), outbox[i].n != inflight
    {
      // Never sent: forget it instead.
      try? store.remove(outbox: outbox[i].n)
      outbox.remove(at: i)
      return -1
    }
    let n = (try? store.append(Outbox.Entry(op: op))) ?? ((outbox.last?.n ?? 0) + 1)
    outbox.append(Outbox.Entry(n: n, op: op))
    return n
  }

  /// Applies a change, queues it and sends what's waiting. Throws when the
  /// server refuses it (it's undone by then); offline it just waits.
  private func perform(_ op: Outbox.Op) async throws {
    applyLocally(op)
    let n = enqueue(op)
    recompute()
    await flush()
    if let e = refusals.removeValue(forKey: n) { throw e }
  }

  /// The changes waiting, for tests and the sync line.
  public var waiting: [Outbox.Op] { outbox.map(\.op) }

  /// Sends the waiting changes, in order, until one can't reach the server.
  public func flush() async {
    if let t = flushTask {
      await t.value
      return
    }
    guard !outbox.isEmpty, client != nil else { return }
    let t = Task { await self.runFlush() }
    flushTask = t
    await t.value
    flushTask = nil
  }

  private func runFlush() async {
    while let e = outbox.first, !Task.isCancelled {
      inflight = e.n
      do {
        try await send(e.op)
      } catch let err as APIError where err.isOffline {
        inflight = nil
        offline = true
        recompute()
        return
      } catch {
        refused(e, error)
      }
      inflight = nil
      outbox.removeAll { $0.n == e.n }
      try? store.remove(outbox: e.n)
      recompute()
    }
    // Changes the server refused: read back what it has.
    for id in refetchIds {
      guard let client else { break }
      do {
        let b = try await client.bookmark(id)
        put([b])
        let hs = try await client.highlights(id)
        try? store.db.run("DELETE FROM highlights WHERE bookmark_id = ?", .text(id))
        try? store.put(hs)
        recountHighlights(id)
        refetchIds.remove(id)
      } catch let err as APIError where err.isOffline {
        break
      } catch {
        removeLocal(id)
        refetchIds.remove(id)
      }
    }
    recompute()
  }

  private func isGone(_ error: Error) -> Bool {
    if case .refused(let status, _, _) = error as? APIError { return status == 404 }
    return false
  }

  private func send(_ op: Outbox.Op) async throws {
    guard let client else { throw APIError.notConfigured }
    switch op {
    case .create(let id, let url, var fields):
      fields.id = id
      let (b, created) = try await client.create(url, fields: fields)
      if b.id != id {
        // The server's bookmark takes the place of this one (already saved,
        // or one it brought back under its old id), and the changes waiting
        // for it go to the server's.
        createdAs[id] = (b.id, !created)
        try? store.delete(bookmark: id)
        byId[id] = nil
        for i in outbox.indices {
          let remapped: Outbox.Op? =
            switch outbox[i].op {
            case .patch(id, let p): .patch(id: b.id, patch: p)
            case .delete(id): .delete(id: b.id)
            case .addHighlight(var h) where h.bookmarkId == id:
              {
                h.bookmarkId = b.id
                return .addHighlight(h)
              }()
            case .removeHighlight(let hid, id): .removeHighlight(id: hid, bookmarkId: b.id)
            default: nil
            }
          if let remapped {
            outbox[i].op = remapped
            try? store.replace(outbox[i])
          }
        }
      }
      put([b])
      overlay(id: b.id)
    case .patch(let id, let patch):
      let after = try await client.update(id, patch)
      put([after])
      overlay(id: id)
    case .delete(let id):
      do { try await client.remove(id) } catch where isGone(error) {}
    case .addHighlight(let h):
      let saved = try await client.addHighlight(h)
      try? store.put([saved])
    case .removeHighlight(let id, _):
      do { try await client.removeHighlight(id) } catch where isGone(error) {}
    case .createCollection(let id, let name):
      let c = try await client.createCollection(id: id, name: name)
      if c.id != id { try? store.delete(collection: id) }
      putCollections([c])
    case .updateCollection(let id, let patch):
      let c = try await client.updateCollection(id, patch)
      putCollections([c])
    case .deleteCollection(let id):
      do { try await client.removeCollection(id) } catch where isGone(error) {}
    case .renameTag(let from, let to):
      try await client.renameTag(from: from, to: to)
    case .deleteTag(let name):
      try await client.removeTag(name)
    }
  }

  /// Re-applies the changes still waiting (after the one in flight) for a bookmark.
  private func overlay(id: String) {
    for e in outbox where e.n != inflight && e.op.bookmarkId == id { applyLocally(e.op) }
  }

  /// The server refused a change: undo it, and read back what the server has.
  private func refused(_ e: Outbox.Entry, _ error: Error) {
    refusals[e.n] = error
    switch e.op {
    case .create(let id, _, _):
      removeLocal(id)
      for o in outbox where o.n != e.n && o.op.bookmarkId == id { try? store.remove(outbox: o.n) }
      outbox.removeAll { $0.n != e.n && $0.op.bookmarkId == id }
    case .addHighlight(let h):
      try? store.delete(highlight: h.id)
      recountHighlights(h.bookmarkId)
    case .patch(let id, _), .delete(let id), .removeHighlight(_, let id):
      refetchIds.insert(id)
    case .createCollection(let id, _):
      try? store.delete(collection: id)
      collections.removeAll { $0.id == id }
      needsFullPull = true
    case .updateCollection, .deleteCollection, .renameTag, .deleteTag:
      needsFullPull = true
    }
    onRefused?(
      "The server refused a change (\(e.op.label)): \(error.localizedDescription)")
  }

  // MARK: Sync

  /// Sends what's waiting, then pulls everything that changed since the last sync.
  public func sync() async {
    if let t = syncTask {
      await t.value
      return
    }
    guard client != nil else { return }
    let t = Task { await self.runSync() }
    syncTask = t
    await t.value
    syncTask = nil
  }

  private func runSync() async {
    guard let client else { return }
    syncing = true
    defer {
      syncing = false
      loaded = true
    }
    await flush()
    do {
      if needsFullPull {
        needsFullPull = false
        cursor = 0
      }
      while !Task.isCancelled {
        let since = cursor
        let page = try await client.sync(since: since)
        if let g = page.generation, g != generation {
          let replaced = generation != nil
          generation = g
          try? store.setMeta("generation", g)
          if replaced {
            // Another database (a backup restored): what the copy holds may
            // be gone from it, and a cursor into the old one means nothing.
            clearMirror()
            if since != 0 { continue }
          }
        }
        apply(page)
        cursor = page.cursor
        try? store.setMeta("cursor", String(cursor))
        if !page.hasMore { break }
      }
      if let s = try? await client.settings() {
        skipDomains = s.skipDomains
        try? store.setMeta(
          "skipDomains", String(decoding: try JSONEncoder().encode(s.skipDomains), as: UTF8.self))
      }
      syncError = nil
      offline = false
      lastSynced = Date()
      try? store.setMeta("lastSynced", ISODate.string(Date()))
      recompute()
      onSynced?()
    } catch let e as APIError {
      syncError = e.errorDescription
      offline = e.isOffline
    } catch {
      syncError = error.localizedDescription
    }
  }

  private func clearMirror() {
    try? store.clearMirror()
    byId = [:]
    collections = []
    highlightCounts = [:]
    cursor = 0
    recompute()
  }

  /// A page of `/v1/sync`: the server's state, under the changes still waiting.
  func apply(_ page: SyncPage) {
    try? store.db.transaction {
      put(page.bookmarks)
      putCollections(page.collections)
      try store.put(page.highlights)
      for e in outbox where e.n != inflight { applyLocally(e.op) }
    }
    for id in Set(page.highlights.map(\.bookmarkId)) { recountHighlights(id) }
    recompute()
  }

  // MARK: Changes

  /// Saves a URL into a source (its collection, tag or favorites). The
  /// bookmark shows at once; the server reads the page in the background.
  /// A link already in the library isn't saved again (`existing`).
  @discardableResult
  public func add(_ url: String, into source: Source) async throws -> (
    bookmark: Bookmark, existing: Bool
  ) {
    if let saved = savedFor(url) { return (saved, true) }
    var fields = APIClient.CreateFields()
    switch source {
    case .collection(let id): fields.collectionId = id
    case .tag(let name): fields.tags = [name]
    case .favorites: fields.favorite = true
    default: break
    }
    let id = newId()
    let now = ISODate.string(Date())
    let b = Bookmark(
      id: id, url: url, domain: URLKey.domain(of: url), tags: fields.tags ?? [],
      collectionId: fields.collectionId, favorite: fields.favorite ?? false, createdAt: now)
    put([b])
    try await perform(.create(id: id, url: url, fields: fields))
    // The server may answer with its own bookmark (a short link to a saved
    // page, or one brought back from the Trash or a deletion).
    let answer = createdAs.removeValue(forKey: id)
    let final = byId[answer?.id ?? id] ?? b
    if final.contentStatus == .pending && !offline {
      Task {
        try? await Task.sleep(for: .seconds(3))
        await self.sync()
        try? await Task.sleep(for: .seconds(9))
        await self.sync()
      }
    }
    return (final, answer?.existing ?? false)
  }

  public func update(_ id: String, _ patch: BookmarkPatch) async throws {
    guard byId[id] != nil else { return }
    try await perform(.patch(id: id, patch: patch))
  }

  /// Moves a bookmark to a collection (nil: Unsorted); out of the Trash too.
  public func move(_ id: String, to collectionId: String?) async throws {
    try await update(id, BookmarkPatch(collectionId: .some(collectionId), trashed: false))
  }

  public func trash(_ id: String) async throws { try await update(id, BookmarkPatch(trashed: true)) }
  public func restore(_ id: String) async throws { try await update(id, BookmarkPatch(trashed: false)) }

  public func setFavorite(_ id: String, _ on: Bool) async throws {
    try await update(id, BookmarkPatch(favorite: on))
  }

  /// Deletes for good: it goes at once, and comes back if the server refuses.
  public func deleteForever(_ id: String) async throws {
    guard byId[id] != nil else { return }
    try await perform(.delete(id: id))
  }

  /// Puts a bookmark at `index` of its source's manual order (`order`, without it).
  public func drop(_ b: Bookmark, in order: [Bookmark], at index: Int) async throws {
    for p in Arrange.placesFor(b, in: order, at: index) {
      try await update(p.id, BookmarkPatch(sort: p.sort))
    }
  }

  /// Asks the server to read the page again.
  public func refetch(_ id: String) async throws {
    guard let client else { throw APIError.notConfigured }
    let b = try await client.refetch(id)
    put([b])
    recompute()
    Task {
      try? await Task.sleep(for: .seconds(4))
      await self.sync()
    }
  }

  // Collections and tags

  @discardableResult
  public func createCollection(_ name: String) async throws -> Collection {
    let id = newId()
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    try await perform(.createCollection(id: id, name: n))
    return collection(id) ?? Collection(id: id, name: n)
  }

  public func renameCollection(_ id: String, _ name: String) async throws {
    try await perform(
      .updateCollection(
        id: id, patch: .init(name: name.trimmingCharacters(in: .whitespacesAndNewlines))))
  }

  /// Deletes a collection; its bookmarks go to Unsorted (as the server does).
  public func deleteCollection(_ id: String) async throws {
    try await perform(.deleteCollection(id: id))
  }

  /// Moves a collection to `index` in the server's order: every one whose place changes is numbered again.
  public func moveCollection(_ id: String, to index: Int) async throws {
    var order = collections
    guard let i = order.firstIndex(where: { $0.id == id }), index >= 0, index < order.count,
      index != i
    else { return }
    order.insert(order.remove(at: i), at: index)
    for (k, c) in order.enumerated() where c.sort != Double(k) {
      try await perform(.updateCollection(id: c.id, patch: .init(sort: Double(k))))
    }
  }

  /// Renames a tag everywhere (merging into one that exists).
  public func renameTag(_ from: String, to: String) async throws {
    let name = to.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !name.isEmpty, name != from else { return }
    try await perform(.renameTag(from: from, to: name))
  }

  public func deleteTag(_ name: String) async throws { try await perform(.deleteTag(name: name)) }

  // Highlights

  @discardableResult
  public func addHighlight(_ bookmarkId: String, _ q: TextQuote) async throws -> Highlight {
    let h = Highlight(
      id: newId(), bookmarkId: bookmarkId, quote: q.quote, prefix: q.prefix, suffix: q.suffix,
      createdAt: ISODate.string(Date()))
    try await perform(.addHighlight(h))
    return h
  }

  public func removeHighlight(_ h: Highlight) async throws {
    try await perform(.removeHighlight(id: h.id, bookmarkId: h.bookmarkId))
  }

  /// The server's highlights of a bookmark, under those waiting to be sent.
  public func refreshHighlights(_ bookmarkId: String) async {
    guard let client, let hs = try? await client.highlights(bookmarkId) else { return }
    try? store.db.transaction {
      try store.db.run("DELETE FROM highlights WHERE bookmark_id = ?", .text(bookmarkId))
      try store.put(hs)
      for e in outbox where e.n != inflight {
        switch e.op {
        case .addHighlight(let h) where h.bookmarkId == bookmarkId: applyLocally(e.op)
        case .removeHighlight(_, bookmarkId): applyLocally(e.op)
        default: break
        }
      }
    }
    recountHighlights(bookmarkId)
    recompute()
  }

  // Settings every device shares

  public func setSkipDomains(_ list: [String]) async throws {
    guard let client else { throw APIError.notConfigured }
    let s = try await client.updateSettings(skipDomains: list)
    skipDomains = s.skipDomains
    try? store.setMeta(
      "skipDomains", String(decoding: try JSONEncoder().encode(s.skipDomains), as: UTF8.self))
  }
}
