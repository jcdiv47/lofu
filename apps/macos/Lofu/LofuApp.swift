import AppKit
import LofuCore
import SwiftUI

@main
struct LofuApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var app = AppModel.shared
  @Environment(\.scenePhase) private var phase

  init() {
    // Covers and favicons: kept on disk between launches.
    URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
  }

  var body: some Scene {
    Window("lofu", id: "main") {
      RootView()
        .environment(app)
        .frame(minWidth: 800, minHeight: 480)
    }
    .defaultSize(width: 1200, height: 780)
    .windowToolbarStyle(.unified)
    .commands { LofuCommands(app: app) }

    Settings {
      SettingsView().environment(app)
    }
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidBecomeActive(_ notification: Notification) {
    MainActor.assumeIsolated { AppModel.shared.becameActive() }
  }

  func applicationDidResignActive(_ notification: Notification) {
    MainActor.assumeIsolated { AppModel.shared.resignedActive() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct RootView: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    @Bindable var app = app
    Group {
      if app.isConnected {
        NavigationSplitView(columnVisibility: $app.columnVisibility) {
          SidebarView()
        } detail: {
          NavigationStack(path: $app.path) {
            LibraryView()
              .navigationDestination(for: Route.self) { r in
                switch r {
                case .reader(let id): ReaderView(id: id).id(id)
                case .original(let id): BrowserView(id: id).id(id)
                }
              }
          }
        }
        .onChange(of: app.columnVisibility) { _, v in app.prefs.sidebarHidden = v == .detailOnly }
        .task { app.syncNow() }
      } else {
        ConnectView()
      }
    }
    .tint(Palette.stamp)
    .sheet(item: $app.sheet) {
      SheetView(sheet: $0).environment(app).presentationBackground(Palette.paper)
    }
    .alert("Something went wrong", isPresented: Binding(get: { app.error != nil }, set: { if !$0 { app.error = nil } })) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(app.error ?? "")
    }
    .confirmationDialog(confirmTitle, isPresented: Binding(get: { app.confirm != nil }, set: { if !$0 { app.confirm = nil } }), presenting: app.confirm) { c in
      Button("Delete", role: .destructive) {
        switch c {
        case .deleteForever(let id): app.deleteForever(id)
        case .deleteCollection(let id):
          if app.source == .collection(id) { app.source = .all }
          app.run { try await app.library.deleteCollection(id) }
        case .deleteTag(let name):
          if app.source == .tag(name) { app.source = .all }
          app.run { try await app.library.deleteTag(name) }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { c in
      switch c {
      case .deleteForever: Text("It's deleted on every device. This can't be undone.")
      case .deleteCollection: Text("Its bookmarks go to Unsorted.")
      case .deleteTag: Text("The tag is taken off every bookmark.")
      }
    }
    .onExitCommand {
      if !app.path.isEmpty { app.back() } else if app.search.isActive { app.search.clear() } else if app.filter.isFiltered { app.filter = .none }
    }
  }

  private var confirmTitle: String {
    switch app.confirm {
    case .deleteForever: "Delete permanently?"
    case .deleteCollection(let id): "Delete “\(app.library.collectionName(id))”?"
    case .deleteTag(let n): "Delete #\(n)?"
    case nil: ""
    }
  }
}

/// The menu bar: saving, finding, syncing, the fixed views, and what can be
/// done to the bookmark being read (or the one selected).
struct LofuCommands: Commands {
  let app: AppModel

  var body: some Commands {
    CommandGroup(replacing: .newItem) {
      Button("New Bookmark…") { app.sheet = .add }.keyboardShortcut("n").disabled(!app.isConnected)
      Button("New Collection…") { app.sheet = .newCollection }.keyboardShortcut("n", modifiers: [.command, .shift])
        .disabled(!app.isConnected)
    }
    CommandGroup(replacing: .textEditing) {
      Button("Find") { app.path = []; app.searchFocused = true }.keyboardShortcut("f")
    }
    CommandGroup(before: .sidebar) {
      Button(app.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { app.toggleSidebar() }.keyboardShortcut("b")
      Divider()
      Picker("View", selection: Binding(get: { app.view }, set: { app.view = $0 })) {
        ForEach(BookmarkView.allCases, id: \.self) { Text("as \($0.label)").tag($0) }
      }
      Divider()
      Button("Sync Now") { app.syncNow() }.keyboardShortcut("r")
      Divider()
    }
    CommandMenu("Go") {
      Button("Back") { app.back() }.keyboardShortcut("[").disabled(app.path.isEmpty)
      Divider()
      Button("All Bookmarks") { app.go(.all) }.keyboardShortcut("1")
      Button("Unsorted") { app.go(.unsorted) }.keyboardShortcut("2")
      Button("Favorites") { app.go(.favorites) }.keyboardShortcut("3")
      Button("Highlights") { app.go(.highlights) }.keyboardShortcut("4")
      Button("Trash") { app.go(.trash) }.keyboardShortcut("5")
    }
    CommandMenu("Bookmark") {
      let b = app.current
      Button(b?.favorite == true ? "Remove from Favorites" : "Add to Favorites") { if let b { app.toggleFavorite(b) } }
        .keyboardShortcut("d").disabled(b == nil || b?.trashed == true)
      Button(b?.isUnread == false ? "Mark as Unread" : "Mark as Read") { if let b { app.toggleRead(b) } }
        .disabled(b == nil)
      Button("Edit Title, Tags and Note…") { if let b { app.sheet = .edit(b.id) } }.keyboardShortcut("e").disabled(b == nil)
      Divider()
      Button("Open in Reader") { if let b { app.open(b, in: .reader) } }.disabled(b == nil)
      Button("Open Original") { if let b { app.open(b, in: .app) } }.keyboardShortcut("o").disabled(b == nil)
      Button("Open in Browser") { if let b { app.openInBrowser(b) } }.keyboardShortcut("o", modifiers: [.command, .shift])
        .disabled(b == nil)
      Button("Copy Link") { if let b { app.copyLink(b) } }.disabled(b == nil)
      Button("Share…") { if let b { app.share(b) } }.disabled(b == nil)
      Divider()
      Button(b?.trashed == true ? "Delete Permanently…" : "Move to Trash") { if let b { app.delete(b) } }
        .keyboardShortcut(.delete, modifiers: .command).disabled(b == nil)
    }
  }
}
