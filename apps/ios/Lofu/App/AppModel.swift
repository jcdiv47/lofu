import LofuCore
import Observation
import SwiftUI
import UIKit

/// Where a navigation stack can go.
enum Route: Hashable {
  case source(Source)
  /// The bookmarks' text searched for a query (from the Library page's search).
  case search(String)
  case reader(String)
  case web(String)
}

/// A name asked for with the system's alert (new collection, rename…).
struct Prompt: Identifiable {
  let id = UUID()
  var title: String
  var message: String?
  var text: String
  var placeholder: String
  var action: String
  var run: (String) async throws -> Void
}

/// A question before something that can't be undone.
struct Confirm: Identifiable {
  let id = UUID()
  var title: String
  var message: String?
  var action: String
  var run: () async throws -> Void
}

/// The app's state: the login, the library and its sync, the device's
/// article copies, the arrangement prefs, and what's on screen.
@MainActor @Observable
final class AppModel {
  static let shared = AppModel()

  let loginStore = LoginStore.fromBundle()
  private(set) var login: Login?
  let library: Library
  let offline: OfflineCache
  var prefs: Prefs {
    didSet { prefsStore.save(prefs) }
  }
  private let prefsStore = PrefsStore()

  /// The phone's stack, and the iPad's detail stack.
  var path: [Route] = []
  /// The iPad's sidebar selection.
  var selected: Source? = .all
  /// The sidebar layout is showing (iPad, wide windows).
  var split = false
  var showSettings = false
  var showAdd = false
  var addInto: Source = .all
  var editing: Bookmark?
  var prompt: Prompt?
  var confirm: Confirm?
  /// A message from a failed action.
  var alert: String?

  private var timer: Timer?

  private init() {
    let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    prefs = PrefsStore().load(isPhone: isPhone)
    let store: LocalStore
    do {
      store = try LocalStore(path: AppModel.databasePath())
    } catch {
      store = try! LocalStore.inMemory()
    }
    let saved = LoginStore.fromBundle().load()
    login = saved
    library = Library(store: store, client: saved.map { APIClient(login: $0) })
    offline = OfflineCache(files: .standard())
    library.onSynced = { [weak self] in self?.prefetch() }
    library.onRefused = { [weak self] message in self?.alert = message }
    library.onRemoved = { [weak self] id in self?.offline.remove(id) }
    if let login { loginStore.save(login) }  // Into the shared group, for the share extension.
  }

  static func databasePath() -> String {
    let dir =
      (try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? FileManager.default.temporaryDirectory
    let lofu = dir.appending(path: "lofu", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: lofu, withIntermediateDirectories: true)
    return lofu.appending(path: "library.sqlite").path
  }

  var client: APIClient? { library.client }

  // MARK: Login

  /// Checks an address and token against the server, then keeps them.
  func connect(server: String, token: String) async throws {
    let l = Login(server: server, token: token)
    guard l.isComplete, URL(string: l.server)?.host() != nil else {
      throw APIError.refused(status: 0, message: "Enter the server's address and a token.", code: nil)
    }
    try await APIClient(login: l).check()
    let changed = l != login
    loginStore.save(l)
    login = l
    if changed {
      library.reset(client: APIClient(login: l))
      offline.clear()
    }
    path = []
    await library.sync()
  }

  func signOut() {
    loginStore.clear()
    login = nil
    library.reset(client: nil)
    offline.clear()
    path = []
  }

  // MARK: Syncing

  /// The scene came to the front: sync now and every five minutes while it stays.
  func becameActive() {
    guard login != nil else { return }
    Task { await library.sync() }
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
      Task { @MainActor in await AppModel.shared.library.sync() }
    }
  }

  func resignedActive() {
    timer?.invalidate()
    timer = nil
  }

  /// Keeps the articles *Reading offline* asks for.
  func prefetch(retry: Bool = false) {
    guard let client else { return }
    let all = library.bookmarks
    let mode = prefs.keepMode
    let skip = library.skipDomains
    Task { await offline.prefetch(all, mode: mode, skipDomains: skip, client: client, retry: retry) }
  }

  // MARK: Opening

  func push(_ r: Route) { path.append(r) }

  func select(_ s: Source) {
    if split {
      selected = s
      path = []
    } else {
      path.append(.source(s))
    }
  }

  /// Opens a bookmark as Settings › Open bookmarks in says (sites opened as
  /// pages have no reader; YouTube videos open in the player, the reader a menu item away).
  func open(_ b: Bookmark) {
    let page = library.opensAsPage(b) || YouTube.video(b.url) != nil
    let how: OpenIn = page && prefs.openIn == .reader ? .app : prefs.openIn
    switch how {
    case .reader: push(.reader(b.id))
    case .app: push(.web(b.id))
    case .browser: openInBrowser(b)
    }
  }

  func openInBrowser(_ b: Bookmark) {
    if let u = URL(string: b.url) { UIApplication.shared.open(u) }
  }

  // MARK: Actions with feedback

  /// Runs a change; a refusal is shown (the change is already undone).
  func run(_ action: @escaping () async throws -> Void) {
    Task {
      do { try await action() } catch { alert = error.localizedDescription }
    }
  }

  func newCollection(open: Bool = true) {
    prompt = Prompt(
      title: "New Collection", message: nil, text: "", placeholder: "Name", action: "Create"
    ) { [weak self] name in
      guard let self, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
      let c = try await self.library.createCollection(name)
      if open { self.select(.collection(c.id)) }
    }
  }

  func renameCollection(_ c: Collection) {
    prompt = Prompt(title: "Rename Collection", message: nil, text: c.name, placeholder: "Name", action: "Rename") {
      [weak self] name in try await self?.library.renameCollection(c.id, name)
    }
  }

  func deleteCollection(_ c: Collection) {
    confirm = Confirm(
      title: "Delete “\(c.name)”?", message: "Its bookmarks go to Unsorted.", action: "Delete Collection"
    ) { [weak self] in try await self?.library.deleteCollection(c.id) }
  }

  func renameTag(_ name: String) {
    prompt = Prompt(
      title: "Rename Tag", message: "Give it the name of another tag to merge the two.", text: name,
      placeholder: "Tag", action: "Rename"
    ) { [weak self] to in try await self?.library.renameTag(name, to: to) }
  }

  func deleteTag(_ name: String) {
    confirm = Confirm(
      title: "Delete #\(name)?", message: "It's taken off every bookmark.", action: "Delete Tag"
    ) { [weak self] in try await self?.library.deleteTag(name) }
  }

  /// *Delete*: to the Trash, or for good from the Trash (asked first).
  func delete(_ b: Bookmark, then: (() -> Void)? = nil) {
    if b.trashed {
      confirm = Confirm(
        title: "Delete for good?", message: "“\(b.displayTitle)” can't be brought back.",
        action: "Delete"
      ) { [weak self] in
        try await self?.library.deleteForever(b.id)
        then?()
      }
    } else {
      run { [weak self] in try await self?.library.trash(b.id) }
      then?()
    }
  }

  func add(into source: Source) {
    addInto = source
    showAdd = true
  }
}
