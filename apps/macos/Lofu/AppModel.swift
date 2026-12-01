import AppKit
import LofuCore
import Observation
import SwiftUI

/// Where the detail column is: the library, or a bookmark being read.
enum Route: Hashable {
  case reader(String)
  case original(String)
}

/// A sheet over the window.
enum Sheet: Identifiable, Hashable {
  case add
  case edit(String)
  case newCollection
  case renameCollection(String)
  case renameTag(String)
  var id: String {
    switch self {
    case .add: "add"
    case .edit(let id): "edit-\(id)"
    case .newCollection: "new-collection"
    case .renameCollection(let id): "rename-\(id)"
    case .renameTag(let name): "tag-\(name)"
    }
  }
}

/// A question before something that can't be undone.
enum Confirm: Identifiable, Hashable {
  case deleteForever(String)
  case deleteCollection(String)
  case deleteTag(String)
  var id: String {
    switch self {
    case .deleteForever(let id): "del-\(id)"
    case .deleteCollection(let id): "col-\(id)"
    case .deleteTag(let n): "tag-\(n)"
    }
  }
}

/// The app's state: the library and its cache, the device's preferences,
/// and what the window shows.
@MainActor @Observable
final class AppModel {
  static let shared = AppModel()

  let credentials: any CredentialStore
  private(set) var config: ServerConfig?
  let library: Library
  let cache: ArticleCache
  let search: SearchModel

  var prefs: Prefs {
    didSet { if prefs != oldValue { savePrefs() } }
  }
  var source: Source = .all {
    didSet {
      if source != oldValue {
        filter = .none
        path = []
        selection = []
      }
    }
  }
  var path: [Route] = []
  var filter = ListFilter.none
  var selection: Set<String> = []
  var sheet: Sheet?
  var confirm: Confirm?
  var error: String?
  var searchFocused = false
  var columnVisibility: NavigationSplitViewVisibility

  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var lastAutoSync = Date.distantPast

  static var supportDirectory: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let dir = base.appendingPathComponent("lofu", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  /// Debug builds are signed ad hoc, differently each build: the Keychain
  /// would ask for the password after every one. They keep the login in a
  /// file only the user can read instead (`LOFU_KEYCHAIN=1` to use the
  /// Keychain anyway).
  static func makeCredentials() -> any CredentialStore {
    #if DEBUG
      if ProcessInfo.processInfo.environment["LOFU_KEYCHAIN"] != "1" {
        return FileCredentialStore(url: supportDirectory.appendingPathComponent("dev-login.json"))
      }
    #endif
    return KeychainCredentialStore()
  }

  init() {
    credentials = AppModel.makeCredentials()
    let store: LocalStore
    do {
      store = try LocalStore(path: AppModel.supportDirectory.appendingPathComponent("library.sqlite").path)
    } catch {
      // A damaged file: start again from the server.
      try? FileManager.default.removeItem(at: AppModel.supportDirectory.appendingPathComponent("library.sqlite"))
      store = (try? LocalStore(path: AppModel.supportDirectory.appendingPathComponent("library.sqlite").path))
        ?? (try! LocalStore.inMemory())
    }
    let login = credentials.load()
    config = login
    library = Library(store: store, api: login.map { APIClient(config: $0) })
    cache = ArticleCache(root: AppModel.supportDirectory.appendingPathComponent("articles", isDirectory: true))
    search = SearchModel()
    let saved = UserDefaults.standard.data(forKey: "lofu.prefs").flatMap {
      try? JSONDecoder().decode(Prefs.self, from: $0)
    }
    prefs = saved ?? Prefs()
    columnVisibility = (saved?.sidebarHidden ?? false) ? .detailOnly : .all
    search.app = self
    library.onSynced = { [weak self] in
      guard let self else { return }
      Task { await self.cache.prefetch(library: self.library) }
    }
    library.onRemoved = { [weak self] id in self?.cache.remove(id) }
    library.load()
  }

  var isConnected: Bool { config?.isComplete ?? false }

  private func savePrefs() {
    if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: "lofu.prefs") }
  }

  // MARK: Connecting

  /// Checks a server and token against the server, then keeps them.
  func connect(server: String, token: String) async throws {
    let next = ServerConfig(server: server, token: token)
    guard next.server.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil else {
      throw APIError.refused(status: 0, code: nil, message: "The address starts with https:// (or http:// on your own network).")
    }
    guard !next.token.isEmpty else {
      throw APIError.refused(status: 0, code: nil, message: "Paste a token from `bun run stack:token create <name>`.")
    }
    _ = try await APIClient(config: next).check()
    try credentials.save(next)
    let changed = config?.server != next.server || config?.token != next.token
    config = next
    library.api = APIClient(config: next)
    if changed {
      library.reset()
      cache.clear()
    }
    await library.sync()
  }

  func disconnect() {
    credentials.clear()
    config = nil
    library.api = nil
    library.reset()
    cache.clear()
  }

  // MARK: Syncing

  /// Syncs now, and every 5 minutes while the app is active.
  func becameActive() {
    guard isConnected else { return }
    if Date().timeIntervalSince(lastAutoSync) > 10 { syncNow() }
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.syncNow() }
    }
  }

  func resignedActive() {
    timer?.invalidate()
    timer = nil
  }

  func syncNow() {
    lastAutoSync = Date()
    Task { await library.sync() }
  }

  // MARK: What's shown

  /// The bookmark the Bookmark menu acts on: the one being read, or the one selected.
  var current: Bookmark? {
    if let r = path.last {
      switch r {
      case .reader(let id), .original(let id): return library.bookmark(id)
      }
    }
    if selection.count == 1, let id = selection.first { return library.bookmark(id) }
    return nil
  }

  var sort: BookmarkSort {
    get { prefs.sort(for: source) }
    set { prefs.setSort(newValue, for: source) }
  }

  var view: BookmarkView {
    get { prefs.view(for: source) }
    set { prefs.setView(newValue, for: source) }
  }

  /// The source's bookmarks, filtered and sorted.
  var visible: [Bookmark] {
    let list = filter.apply(library.bookmarks(in: source), highlightCount: library.highlightCount)
    return Sorting.sorted(list, by: sort)
  }

  var sidebarHidden: Bool { columnVisibility == .detailOnly }

  func toggleSidebar() {
    // Animated like the toolbar's sidebar button, which ⌘B stands in for.
    withAnimation { columnVisibility = sidebarHidden ? .all : .detailOnly }
    prefs.sidebarHidden = sidebarHidden
  }

  func go(_ s: Source) {
    source = s
    search.clear()
  }

  func back() {
    if !path.isEmpty { path.removeLast() }
  }

  // MARK: Opening

  /// Opens a bookmark as Settings says (or as asked): the reader, the page in
  /// the app, or the system's browser. Sites opened as pages skip the reader,
  /// and YouTube videos open in the player (the reader is a menu item away).
  func open(_ b: Bookmark, in way: OpenIn? = nil) {
    var how = way ?? prefs.openIn
    // "Open in Reader" asks for the reader by name; only the default sends videos to the player.
    let video = way == nil && YouTube.video(b.url) != nil
    if how == .reader && (library.opensAsPage(b) || video) { how = .app }
    switch how {
    case .reader: path = [.reader(b.id)]
    case .app: path = [.original(b.id)]
    case .browser: openInBrowser(b)
    }
  }

  func openInBrowser(_ b: Bookmark) {
    if let u = URL(string: b.url) { NSWorkspace.shared.open(u) }
  }

  func copyLink(_ b: Bookmark) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(b.url, forType: .string)
  }

  func share(_ b: Bookmark) {
    guard let url = URL(string: b.url), let window = NSApp.keyWindow, let view = window.contentView else { return }
    let picker = NSSharingServicePicker(items: [url])
    let at = window.mouseLocationOutsideOfEventStream
    picker.show(relativeTo: NSRect(x: at.x, y: at.y, width: 1, height: 1), of: view, preferredEdge: .minY)
  }

  // MARK: Actions (errors shown as an alert)

  func run(_ body: @escaping () async throws -> Void) {
    Task {
      do { try await body() } catch { self.error = error.localizedDescription }
    }
  }

  func toggleFavorite(_ b: Bookmark) { run { try await self.library.toggleFavorite(b.id) } }
  func move(_ b: Bookmark, to collection: String?) { run { try await self.library.move(b.id, to: collection) } }
  func refetch(_ b: Bookmark) { run { try await self.library.refetch(b.id) } }
  func restore(_ b: Bookmark) { run { try await self.library.restore(b.id) } }

  /// Moves to the Trash; in the Trash, asks before deleting for good.
  func delete(_ b: Bookmark) {
    if b.trashed {
      confirm = .deleteForever(b.id)
    } else {
      if path.contains(where: {
        switch $0 {
        case .reader(let id), .original(let id): id == b.id
        }
      }) { path = [] }
      run { try await self.library.trash(b.id) }
    }
  }

  func deleteForever(_ id: String) {
    path = []
    selection.remove(id)
    cache.remove(id)
    run { try await self.library.deleteForever(id) }
  }

  func drop(_ ids: [String], before target: String?) {
    let order = visible
    for id in ids {
      guard let b = library.bookmark(id) else { continue }
      let rest = order.filter { $0.id != id }
      let index = target.flatMap { t in rest.firstIndex { $0.id == t } } ?? rest.count
      run { try await self.library.drop(b, order: rest, index: index) }
    }
  }
}

/// The search box: the server's search (debounced, in pages), or the kept
/// library's when the server can't be reached.
@MainActor @Observable
final class SearchModel {
  weak var app: AppModel?
  var text = "" {
    didSet { if text != oldValue { schedule() } }
  }
  private(set) var hits: [SearchHit] = []
  private(set) var total: Int?
  private(set) var searching = false
  private(set) var offline = false
  private(set) var recent: [String] = UserDefaults.standard.stringArray(forKey: "lofu.recentSearches") ?? []
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var generation = 0

  var isActive: Bool { Query.hasQuery(text) }

  func clear() {
    text = ""
    hits = []
    total = nil
  }

  func remember() {
    let q = text.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return }
    recent = Array(([q] + recent.filter { $0 != q }).prefix(10))
    UserDefaults.standard.set(recent, forKey: "lofu.recentSearches")
  }

  func forgetRecent() {
    recent = []
    UserDefaults.standard.removeObject(forKey: "lofu.recentSearches")
  }

  private func schedule() {
    task?.cancel()
    guard isActive else {
      hits = []
      total = nil
      searching = false
      return
    }
    searching = true
    task = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      await self?.run(offset: 0)
    }
  }

  func loadMore() {
    guard !searching, let total, hits.count < total else { return }
    searching = true
    task = Task { [weak self] in await self?.run(offset: self?.hits.count ?? 0) }
  }

  /// The query with the filter's conditions, and the source's as filters.
  private func request() -> (String, APIClient.SearchFilter) {
    guard let app else { return (text, .init()) }
    var f = APIClient.SearchFilter(tz: Query.tzOffset)
    switch app.source {
    case .collection(let id): f.collectionId = id
    case .unsorted: f.collectionId = "unsorted"
    case .tag(let name): f.tags = name
    case .favorites: f.favorite = true
    case .type(let t): f.type = t
    case .trash: f.trashed = true
    case .highlights, .all: break
    }
    let terms = app.filter.searchTerms
    let extra = app.source == .highlights ? " highlights:true" : ""
    return ([text, terms].filter { !$0.isEmpty }.joined(separator: " ") + extra, f)
  }

  private func run(offset: Int) async {
    guard let app else { return }
    generation += 1
    let mine = generation
    let (q, f) = request()
    defer { if mine == generation { searching = false } }
    if let api = app.library.api, !offline || offset == 0 {
      do {
        let r = try await api.search(q, filter: f, offset: offset)
        guard mine == generation else { return }
        offline = false
        let narrowed = r.hits.filter { app.filter.meets($0.bookmark, highlightCount: app.library.highlightCount) }
        hits = offset == 0 ? narrowed : hits + narrowed
        total = r.estimatedTotal ?? hits.count
        return
      } catch let e as APIError where e.isOffline || e == .notConfigured {
        offline = true
      } catch {
        if mine == generation { app.error = error.localizedDescription }
        return
      }
    }
    guard mine == generation else { return }
    hits = localSearch(q)
    total = hits.count
  }

  /// The kept library's FTS5 index, with the query's conditions checked here.
  func localSearch(_ q: String) -> [SearchHit] {
    guard let app else { return [] }
    let lib = app.library
    let parsed = Query.parse(q)
    let ids = parsed.text.isEmpty ? lib.bookmarks.map { LocalStore.LocalHit(id: $0.id, snippet: nil) } : lib.store.search(parsed.text)
    let tz = Query.tzOffset
    return ids.compactMap { hit -> SearchHit? in
      guard let b = lib.bookmark(hit.id), lib.matches(app.source, b) || app.source == .highlights else { return nil }
      guard parsed.terms.allSatisfy({ Query.matches(b, $0, highlights: lib.highlightCount(b.id), offsetMinutes: tz) }) else { return nil }
      guard app.filter.meets(b, highlightCount: lib.highlightCount) else { return nil }
      if app.source == .trash ? !b.trashed : b.trashed { return nil }
      return SearchHit(bookmark: b, snippet: hit.snippet)
    }
  }
}
