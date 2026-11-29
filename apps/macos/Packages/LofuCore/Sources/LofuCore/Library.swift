import Foundation
import Observation

/// The library on the device, kept current with `/v1/sync` (every write on
/// the server bumps `seq`; deletions arrive as tombstones). Lists, counts and
/// filters are computed here, so switching sources is instant and works
/// offline. Changes apply here at once and go to the server, or wait in the
/// outbox when it can't be reached (apps/reader/lib/store.ts).
@MainActor @Observable
public final class Library {
  public let store: LocalStore
  public var api: APIClient?

  public private(set) var bookmarksById: [String: Bookmark] = [:]
  public private(set) var collectionsById: [String: BookmarkCollection] = [:]
  /// Bookmark id → number of live highlights.
  public private(set) var highlightCounts: [String: Int] = [:]
  public private(set) var outbox: [OutboxOp] = []
  public private(set) var skipDomains: [String] = []

  /// Live bookmarks, newest first.
  public private(set) var bookmarks: [Bookmark] = []
  /// Live collections, in the server's order.
  public private(set) var collections: [BookmarkCollection] = []
  public private(set) var counts = Counts()
  /// Tags by use, most used first.
  public private(set) var tags: [TagCount] = []
  /// Goes up with every change, for views that cache what they derive.
  public private(set) var version = 0

  public private(set) var syncing = false
  public private(set) var syncError: String?
  /// The last sync couldn't reach the server.
  public private(set) var offline = false
  /// False until the mirror or the first sync has landed.
  public private(set) var loaded = false
  public private(set) var lastSynced: Date?

  /// After each sync that reached the server (fetch articles ahead, say).
  @ObservationIgnored public var onSynced: (@MainActor () -> Void)?
  /// A bookmark deleted or put in the Trash (drop its kept article).
  @ObservationIgnored public var onRemoved: (@MainActor (String) -> Void)?

  @ObservationIgnored private var flushTask: Task<Void, Never>?
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var refusedIds = Set<String>()
  @ObservationIgnored private var refusedCollections = false
  /// Bookmarks made here that the server answered with another of its own (already saved).
  @ObservationIgnored private var createdAs: [String: String] = [:]

  public struct TagCount: Hashable, Sendable, Identifiable {
    public var name: String
    public var count: Int
    public var id: String { name }
  }

  public struct Counts: Equatable, Sendable {
    public var all = 0
    public var unsorted = 0
    public var favorites = 0
    public var highlights = 0
    public var trash = 0
    public var collections: [String: Int] = [:]
    public var tags: [String: Int] = [:]
    public var types: [BookmarkType: Int] = [:]
  }

  public init(store: LocalStore, api: APIClient? = nil) {
    self.store = store
    self.api = api
  }

  // MARK: Loading

  /// Shows the mirror at once (dropping one of another server).
  public func load() {
    if let api, let server = store.server, server != api.config.server {
      store.reset()
    }
    if let api { store.server = api.config.server }
    outbox = store.outbox()
    bookmarksById = Dictionary(store.bookmarks().map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    collectionsById = Dictionary(store.collections().map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    skipDomains = store.metaJSON("skipDomains", as: [String].self) ?? []
    refresh()
    if !bookmarksById.isEmpty { loaded = true }
  }

  /// Recomputes what's derived from the maps.
  private func refresh() {
    highlightCounts = store.highlightCounts()
    bookmarks = bookmarksById.values.filter { $0.deletedAt == nil }.sorted {
      $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id > $1.id
    }
    collections = collectionsById.values.filter { $0.deletedAt == nil }.sorted {
      $0.sort != $1.sort
        ? $0.sort < $1.sort : $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
    var c = Counts()
    for b in bookmarks {
      if b.trashed {
        c.trash += 1
        continue
      }
      c.all += 1
      if b.favorite { c.favorites += 1 }
      if (highlightCounts[b.id] ?? 0) > 0 { c.highlights += 1 }
      if let cid = b.collectionId { c.collections[cid, default: 0] += 1 } else { c.unsorted += 1 }
      for t in b.tags { c.tags[t, default: 0] += 1 }
      c.types[b.type, default: 0] += 1
    }
    counts = c
    tags = c.tags.map { TagCount(name: $0.key, count: $0.value) }.sorted {
      $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name
    }
    version += 1
  }

  // MARK: Queries

  public func bookmark(_ id: String) -> Bookmark? { bookmarksById[id] }
  public func highlightCount(_ id: String) -> Int { highlightCounts[id] ?? 0 }
  public func collectionName(_ id: String?) -> String {
    id.flatMap { collectionsById[$0]?.name } ?? ""
  }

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

  public func count(_ s: Source) -> Int {
    switch s {
    case .all: counts.all
    case .unsorted: counts.unsorted
    case .favorites: counts.favorites
    case .highlights: counts.highlights
    case .trash: counts.trash
    case .collection(let id): counts.collections[id] ?? 0
    case .tag(let name): counts.tags[name] ?? 0
    case .type(let t): counts.types[t] ?? 0
    }
  }

  public func title(of s: Source) -> String {
    switch s {
    case .all: "All Bookmarks"
    case .unsorted: "Unsorted"
    case .favorites: "Favorites"
    case .highlights: "Highlights"
    case .trash: "Trash"
    case .collection(let id): collectionName(id).isEmpty ? "BookmarkCollection" : collectionName(id)
    case .tag(let name): "#\(name)"
    case .type(let t): t.title
    }
  }

  /// The bookmark already saved for a URL, compared as the server compares them.
  public func saved(for url: String) -> Bookmark? {
    guard let key = URLNormalize.key(url) else { return nil }
    return bookmarks.first { URLNormalize.key($0.url) == key }
  }

  /// Whether a bookmark opens as its page, never in the reader.
  public func opensAsPage(_ b: Bookmark) -> Bool { URLNormalize.onSite(b.domain, skipDomains) }

  /// Its highlights, as the waiting changes leave them.
  public func highlights(of bookmarkId: String) -> [Highlight] {
    store.highlights(of: bookmarkId)
  }

  /// Every live highlight of bookmarks outside the Trash, newest bookmark first.
  public func allHighlights() -> [Highlight] {
    store.highlights().filter { bookmarksById[$0.bookmarkId].map { !$0.trashed } ?? false }
  }

  /// The cover to show: through the server's image proxy where it offers one.
  public func coverURL(_ b: Bookmark) -> URL? {
    if let p = b.coverProxy, let api { return URL(string: api.config.absolute(p)) }
    return Library.absolute(b.coverUrl, page: b.url)
  }

  public func faviconURL(_ b: Bookmark) -> URL? { Library.absolute(b.faviconUrl, page: b.url) }

  static func absolute(_ raw: String?, page: String) -> URL? {
    guard let raw, !raw.isEmpty, let base = URL(string: page),
      let u = URL(string: raw, relativeTo: base)?.absoluteURL,
      let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https"
    else { return nil }
    return u
  }

  // MARK: Sync

  /// Sends what's waiting, then pulls everything that changed since the last sync.
  public func sync() async {
    if let syncTask { return await syncTask.value }
    let task = Task { await runSync() }
    syncTask = task
    await task.value
    syncTask = nil
  }

  private func runSync() async {
    guard let api else {
      loaded = true
      return
    }
    syncing = true
    defer {
      syncing = false
      loaded = true
    }
    do {
      await flush()
      while true {
        let since = store.cursor
        let page = try await api.sync(since: since)
        if let g = page.generation, g != store.generation {
          let replaced = store.generation != nil
          store.generation = g
          if replaced {
            // Another database (a backup restored): its seqs went back, and
            // what the mirror holds may be gone from it. Start over.
            clearMirror()
            if since != 0 { continue }
          }
        }
        apply(page)
        store.cursor = page.cursor
        if !page.hasMore { break }
      }
      await readBackRefused()
      await loadSites()
      syncError = nil
      offline = false
      lastSynced = Date()
      onSynced?()
    } catch let e as APIError {
      syncError = e.localizedDescription
      offline = e.isOffline
    } catch {
      syncError = error.localizedDescription
    }
  }

  /// A page of `/v1/sync`: the server's state, under the changes still waiting.
  public func apply(_ page: SyncPage) {
    var upsert: [Bookmark] = []
    for b in page.bookmarks {
      if b.deletedAt != nil {
        bookmarksById[b.id] = nil
        store.deleteBookmark(b.id)
        onRemoved?(b.id)
      } else if let local = Outbox.overlay(b, outbox) {
        bookmarksById[b.id] = local
        upsert.append(local)
        if local.trashed { onRemoved?(b.id) }
      } else {
        bookmarksById[b.id] = nil
        store.deleteBookmark(b.id)
      }
    }
    store.upsert(bookmarks: upsert)
    var cols: [BookmarkCollection] = []
    for c in page.collections {
      if c.deletedAt != nil {
        collectionsById[c.id] = nil
        store.deleteCollection(c.id)
      } else {
        collectionsById[c.id] = c
        cols.append(c)
      }
    }
    store.upsert(collections: cols)
    let removing = Set(outbox.compactMap { op -> String? in
      if case .removeHighlight(_, let id) = op { return id }
      return nil
    })
    var hs: [Highlight] = []
    for h in page.highlights {
      if h.deletedAt != nil || removing.contains(h.id) {
        store.deleteHighlight(h.id)
      } else if bookmarksById[h.bookmarkId] != nil {
        hs.append(h)
      }
    }
    store.upsert(highlights: hs)
    refresh()
  }

  private func clearMirror() {
    store.clearMirror()
    bookmarksById = [:]
    collectionsById = [:]
    // What's waiting is still the user's: show it again over the new mirror.
    refresh()
  }

  private func readBackRefused() async {
    guard let api else { return }
    for id in refusedIds {
      refusedIds.remove(id)
      do {
        let b = try await api.bookmark(id)
        if b.deletedAt != nil {
          bookmarksById[id] = nil
          store.deleteBookmark(id)
        } else {
          bookmarksById[id] = b
          store.upsert(bookmarks: [b])
        }
      } catch let e as APIError where e.isOffline {
        refusedIds.insert(id)
        break
      } catch {
        bookmarksById[id] = nil
        store.deleteBookmark(id)
      }
    }
    if refusedCollections, let list = try? await api.collections() {
      refusedCollections = false
      for c in collectionsById.keys where !list.contains(where: { $0.id == c }) {
        store.deleteCollection(c)
      }
      collectionsById = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
      store.upsert(collections: list)
    }
    refresh()
  }

  /// The sites opened as pages. A server from before them has none: the list stays.
  public func loadSites() async {
    guard let api, let s = try? await api.settings() else { return }
    keepSites(s.skipDomains)
  }

  private func keepSites(_ list: [String]) {
    skipDomains = list
    store.setMetaJSON("skipDomains", list)
  }

  /// Saves the list on the server; throws (the list unchanged) if it can't.
  public func setSkipDomains(_ list: [String]) async throws {
    guard let api else { throw APIError.notConfigured }
    let s = try await api.updateSettings(SharedSettings(skipDomains: list))
    keepSites(s.skipDomains)
  }

  /// Forgets everything (a different server or token).
  public func reset() {
    store.reset()
    bookmarksById = [:]
    collectionsById = [:]
    outbox = []
    skipDomains = []
    loaded = false
    if let api { store.server = api.config.server }
    refresh()
  }

  // MARK: Outbox

  private func enqueue(_ op: OutboxOp) {
    outbox = Outbox.enqueue(outbox, op, sendingFirst: flushTask != nil)
    store.setOutbox(outbox)
  }

  /// Sends the waiting changes, in order, until one can't reach the server.
  public func flush() async {
    if let flushTask { return await flushTask.value }
    guard !outbox.isEmpty else { return }
    let task = Task { await runFlush() }
    flushTask = task
    await task.value
    flushTask = nil
  }

  private func runFlush() async {
    while let op = outbox.first {
      do {
        try await send(op)
      } catch let e as APIError where e.isOffline || e == .notConfigured {
        offline = e.isOffline
        return
      } catch {
        // Refused (the bookmark is gone, say): drop it, and read back what
        // the server has at the next sync.
        noteRefused(op)
      }
      if !outbox.isEmpty { outbox.removeFirst() }
      store.setOutbox(outbox)
    }
    refresh()
  }

  private func noteRefused(_ op: OutboxOp) {
    switch op {
    case .createCollection, .updateCollection, .deleteCollection: refusedCollections = true
    case .renameTag(let from, _): for b in bookmarks where b.tags.contains(from) { refusedIds.insert(b.id) }
    case .deleteTag(let name): for b in bookmarks where b.tags.contains(name) { refusedIds.insert(b.id) }
    case .addHighlight(_, let id, _): store.deleteHighlight(id)
    default: if let id = op.bookmarkId { refusedIds.insert(id) }
    }
  }

  private static func ignoringMissing(_ body: () async throws -> Void) async throws {
    do { try await body() } catch APIError.refused(let status, _, _) where status == 404 {}
  }

  /// Sends one change; updates the mirror with what the server answers.
  private func send(_ op: OutboxOp) async throws {
    guard let api else { throw APIError.notConfigured }
    switch op {
    case .create(let id, let url, let fields):
      let b = try await api.create(url: url, fields: fields, id: id)
      if b.id != id {
        // Already saved: the server's bookmark takes the place of the one
        // made here, and the changes waiting for it go to the server's.
        bookmarksById[id] = nil
        store.deleteBookmark(id)
        outbox = outbox.map { $0.renamingBookmark(id, to: b.id) }
        createdAs[id] = b.id
      }
      let local = Outbox.overlay(b, Array(outbox.dropFirst())) ?? b
      bookmarksById[b.id] = local
      store.upsert(bookmarks: [local])
    case .patch(let id, let patch):
      let after = try await api.update(id, patch)
      let rest = Array(outbox.drop { $0 == op })
      if let local = Outbox.overlay(after, rest), bookmarksById[id] != nil {
        bookmarksById[id] = local
        store.upsert(bookmarks: [local])
      }
    case .delete(let id):
      try await Library.ignoringMissing { try await api.remove(id) }
    case .refetch(let id):
      let b = try await api.refetch(id)
      if bookmarksById[id] != nil {
        bookmarksById[id] = Outbox.overlay(b, outbox) ?? b
        store.upsert(bookmarks: [bookmarksById[id]!])
      }
    case .addHighlight(let bookmarkId, let id, let quote):
      let h = try await api.addHighlight(bookmarkId, quote, id: id)
      if h.id != id { store.deleteHighlight(id) }
      store.upsert(highlights: [h])
    case .removeHighlight(_, let id):
      try await Library.ignoringMissing { try await api.removeHighlight(id) }
    case .createCollection(let id, let name):
      let c = try await api.createCollection(name: name, id: id)
      if c.id != id {
        collectionsById[id] = nil
        store.deleteCollection(id)
      }
      collectionsById[c.id] = c
      store.upsert(collections: [c])
    case .updateCollection(let id, let name, let sort):
      let c = try await api.updateCollection(id, name: name, sort: sort)
      if collectionsById[id] != nil {
        collectionsById[id] = c
        store.upsert(collections: [c])
      }
    case .deleteCollection(let id):
      try await Library.ignoringMissing { try await api.removeCollection(id) }
    case .renameTag(let from, let to):
      try await api.renameTag(from: from, to: to)
    case .deleteTag(let name):
      try await Library.ignoringMissing { try await api.removeTag(name) }
    }
  }

  /// Applies a change locally at once, then on the server. Offline it waits
  /// in the outbox; a change the server refuses is undone (and rethrown).
  private func perform(_ op: OutboxOp, apply: () -> Void, rollback: @escaping () -> Void)
    async throws
  {
    apply()
    refresh()
    if !outbox.isEmpty {
      // Behind changes still waiting: in order after them.
      enqueue(op)
      Task { await flush() }
      return
    }
    do {
      try await send(op)
      refresh()
    } catch let e as APIError where e.isOffline || e == .notConfigured {
      enqueue(op)
      offline = e.isOffline
    } catch {
      rollback()
      refresh()
      throw error
    }
  }

  private func put(_ b: Bookmark) {
    bookmarksById[b.id] = b
    store.upsert(bookmarks: [b])
  }

  // MARK: Bookmarks

  public func update(_ id: String, _ patch: BookmarkPatch) async throws {
    guard let before = bookmarksById[id], !patch.isEmpty else { return }
    try await perform(
      .patch(id: id, patch: patch),
      apply: {
        put(before.applying(patch))
        if patch.trashed == true { onRemoved?(id) }
      },
      rollback: { [weak self] in self?.put(before) })
  }

  /// How far into the article the reader got (0–1): kept quietly, never undone.
  public func setReadProgress(_ id: String, _ progress: Double) {
    guard let b = bookmarksById[id], abs(b.readProgress - progress) >= 0.005 else { return }
    Task { try? await update(id, BookmarkPatch(readProgress: max(0, min(1, progress)))) }
  }

  public func toggleFavorite(_ id: String) async throws {
    guard let b = bookmarksById[id] else { return }
    try await update(id, BookmarkPatch(favorite: !b.favorite))
  }

  public func toggleRead(_ id: String) async throws {
    guard let b = bookmarksById[id] else { return }
    try await update(id, BookmarkPatch(readProgress: b.isUnread ? 1 : 0))
  }

  /// Moves a bookmark to a collection (nil: Unsorted); out of the Trash too.
  public func move(_ id: String, to collectionId: String?) async throws {
    try await update(id, BookmarkPatch(collectionId: .some(collectionId), trashed: false))
  }

  public func trash(_ id: String) async throws { try await update(id, BookmarkPatch(trashed: true)) }
  public func restore(_ id: String) async throws { try await update(id, BookmarkPatch(trashed: false)) }

  /// Deletes a bookmark for good; it comes back if the server refuses.
  public func deleteForever(_ id: String) async throws {
    guard let before = bookmarksById[id] else { return }
    let hs = store.highlights(of: id)
    try await perform(
      .delete(id: id),
      apply: {
        bookmarksById[id] = nil
        store.deleteBookmark(id)
        onRemoved?(id)
      },
      rollback: { [weak self] in
        self?.put(before)
        self?.store.upsert(highlights: hs)
      })
  }

  /// Asks the server to read the page again.
  public func refetch(_ id: String) async throws {
    guard let before = bookmarksById[id] else { return }
    var pending = before
    pending.contentStatus = .pending
    pending.contentError = nil
    try await perform(
      .refetch(id: id), apply: { put(pending) }, rollback: { [weak self] in self?.put(before) })
    scheduleFollowUpSyncs()
  }

  /// Drops `b` at `index` of `order` (its source's manual order, without it).
  public func drop(_ b: Bookmark, order: [Bookmark], index: Int) async throws {
    for p in Manual.placesFor(b, order: order, index: index) {
      try await update(p.id, BookmarkPatch(sort: p.sort))
    }
  }

  public struct Added: Sendable {
    public var bookmark: Bookmark
    /// Already in the library (left as it was).
    public var existing: Bool
  }

  /// Saves a URL into a source (its collection, tag or favorites). The bookmark
  /// shows at once; the server reads the page in the background. Offline it
  /// waits in the outbox under an id made here, which the server keeps.
  public func add(url: String, into source: Source = .all, now: Date = Date()) async throws -> Added {
    if let saved = saved(for: url) { return Added(bookmark: saved, existing: true) }
    var fields = APIClient.CreateFields()
    switch source {
    case .collection(let id): fields.collectionId = id
    case .tag(let name): fields.tags = [name]
    case .favorites: fields.favorite = true
    default: break
    }
    let id = newId(now: now)
    let stamp = ISODate.string(now)
    let local = Bookmark(
      id: id, url: url, domain: URLNormalize.domainOf(url) ?? "", type: .link,
      tags: fields.tags ?? [], collectionId: fields.collectionId, favorite: fields.favorite ?? false,
      contentStatus: .pending, createdAt: stamp, updatedAt: stamp)
    try await perform(
      .create(id: id, url: url, fields: fields), apply: { put(local) },
      rollback: { [weak self] in
        self?.bookmarksById[id] = nil
        self?.store.deleteBookmark(id)
      })
    if let other = createdAs.removeValue(forKey: id), let b = bookmarksById[other] {
      return Added(bookmark: b, existing: true)
    }
    let b = bookmarksById[id] ?? local
    if b.contentStatus == .pending && !offline { scheduleFollowUpSyncs() }
    return Added(bookmark: b, existing: false)
  }

  private func scheduleFollowUpSyncs() {
    Task {
      try? await Task.sleep(for: .seconds(3))
      await sync()
      try? await Task.sleep(for: .seconds(9))
      await sync()
    }
  }

  // MARK: Collections

  @discardableResult
  public func createCollection(_ name: String) async throws -> BookmarkCollection {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let id = newId()
    let sort = (collections.map(\.sort).max() ?? -1) + 1
    let c = BookmarkCollection(id: id, name: trimmed, sort: sort)
    try await perform(
      .createCollection(id: id, name: trimmed),
      apply: {
        collectionsById[id] = c
        store.upsert(collections: [c])
      },
      rollback: { [weak self] in
        self?.collectionsById[id] = nil
        self?.store.deleteCollection(id)
      })
    return collectionsById[id] ?? c
  }

  public func renameCollection(_ id: String, to name: String) async throws {
    guard let before = collectionsById[id] else { return }
    var after = before
    after.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !after.name.isEmpty, after.name != before.name else { return }
    try await perform(
      .updateCollection(id: id, name: after.name, sort: nil),
      apply: { putCollection(after) }, rollback: { [weak self] in self?.putCollection(before) })
  }

  private func putCollection(_ c: BookmarkCollection) {
    collectionsById[c.id] = c
    store.upsert(collections: [c])
  }

  /// Deletes a collection; its bookmarks go to Unsorted (as the server does).
  public func deleteCollection(_ id: String) async throws {
    guard let before = collectionsById[id] else { return }
    let moved = bookmarks.filter { $0.collectionId == id }
    try await perform(
      .deleteCollection(id: id),
      apply: {
        collectionsById[id] = nil
        store.deleteCollection(id)
        for var b in moved {
          b.collectionId = nil
          put(b)
        }
      },
      rollback: { [weak self] in
        self?.putCollection(before)
        for b in moved { self?.put(b) }
      })
  }

  /// Moves a collection up or down the list by one place.
  public func moveCollection(_ id: String, by: Int) async throws {
    guard let i = collections.firstIndex(where: { $0.id == id }) else { return }
    try await moveCollection(id, to: i + by)
  }

  /// Moves a collection to `index` in the list: every one whose place changes is numbered again.
  public func moveCollection(_ id: String, to index: Int) async throws {
    var order = collections
    guard let i = order.firstIndex(where: { $0.id == id }), index >= 0, index < order.count,
      index != i
    else { return }
    order.insert(order.remove(at: i), at: index)
    for (k, c) in order.enumerated() where c.sort != Double(k) {
      var after = c
      after.sort = Double(k)
      try await perform(
        .updateCollection(id: c.id, name: nil, sort: Double(k)),
        apply: { putCollection(after) }, rollback: { [weak self] in self?.putCollection(c) })
    }
  }

  // MARK: Tags

  /// Renames a tag everywhere (merging into one that exists).
  public func renameTag(_ from: String, to: String) async throws {
    let name = to.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !name.isEmpty, name != from else { return }
    let before = bookmarks.filter { $0.tags.contains(from) }
    try await perform(
      .renameTag(from: from, to: name),
      apply: {
        for var b in before {
          b.tags = uniq(b.tags.map { $0 == from ? name : $0 })
          put(b)
        }
      },
      rollback: { [weak self] in for b in before { self?.put(b) } })
  }

  /// Takes a tag off every bookmark.
  public func deleteTag(_ name: String) async throws {
    let before = bookmarks.filter { $0.tags.contains(name) }
    try await perform(
      .deleteTag(name: name),
      apply: {
        for var b in before {
          b.tags.removeAll { $0 == name }
          put(b)
        }
      },
      rollback: { [weak self] in for b in before { self?.put(b) } })
  }

  // MARK: Highlights

  /// Saves a highlight; offline it waits with an id made here.
  @discardableResult
  public func addHighlight(_ bookmarkId: String, _ quote: TextQuote) async throws -> Highlight {
    let id = newId()
    let h = Highlight(
      id: id, bookmarkId: bookmarkId, quote: quote.quote, prefix: quote.prefix,
      suffix: quote.suffix, createdAt: ISODate.string(Date()))
    try await perform(
      .addHighlight(bookmarkId: bookmarkId, id: id, quote: quote),
      apply: { store.upsert(highlights: [h]) },
      rollback: { [weak self] in self?.store.deleteHighlight(id) })
    return store.highlights(of: bookmarkId).first { $0.quote == h.quote && $0.prefix == h.prefix }
      ?? h
  }

  public func removeHighlight(_ h: Highlight) async throws {
    let unsent = outbox.contains {
      if case .addHighlight(_, let id, _) = $0 { return id == h.id }
      return false
    }
    if unsent && flushTask == nil {
      // Never sent: forget both.
      outbox = Outbox.enqueue(outbox, .removeHighlight(bookmarkId: h.bookmarkId, id: h.id))
      store.setOutbox(outbox)
      store.deleteHighlight(h.id)
      refresh()
      return
    }
    try await perform(
      .removeHighlight(bookmarkId: h.bookmarkId, id: h.id),
      apply: { store.deleteHighlight(h.id) },
      rollback: { [weak self] in self?.store.upsert(highlights: [h]) })
  }

  /// Highlights from the server (the reader's fresh copy) taken into the mirror.
  public func takeHighlights(_ bookmarkId: String, _ server: [Highlight]) {
    let live = Outbox.pendingHighlights(bookmarkId, server: server, ops: outbox)
    let ids = Set(live.map(\.id))
    for h in store.highlights(of: bookmarkId) where !ids.contains(h.id) {
      store.deleteHighlight(h.id)
    }
    store.upsert(highlights: live)
    refresh()
  }
}
