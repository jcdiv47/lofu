import LofuCore
import SwiftUI

/// The sidebar: the fixed views, collections, tags and the Trash, with
/// counts, and the sync status at the foot (click to sync).
struct SidebarView: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    @Bindable var app = app
    let lib = app.library
    List(selection: Binding(get: { app.source }, set: { if let s = $0 { app.go(s) } })) {
      Section {
        row(.all, "All Bookmarks", "tray.full", Palette.Glyph.library)
        row(.unsorted, "Unsorted", "tray", Palette.Glyph.unsorted)
        row(.favorites, "Favorites", "star", Palette.Glyph.favorites)
        row(.highlights, "Highlights", "highlighter", Palette.Glyph.highlights)
      }

      Section {
        ForEach(Array(lib.collections.enumerated()), id: \.element.id) { i, c in
          row(.collection(c.id), c.name, "folder", Palette.Glyph.folder)
            .contextMenu {
              Button("Rename…") { app.sheet = .renameCollection(c.id) }
              Button("Move Up") { app.run { try await lib.moveCollection(c.id, by: -1) } }
                .disabled(i == 0)
              Button("Move Down") { app.run { try await lib.moveCollection(c.id, by: 1) } }
                .disabled(i == lib.collections.count - 1)
              Divider()
              Button("Delete Collection…", role: .destructive) { app.confirm = .deleteCollection(c.id) }
            }
            .dropDestination(for: String.self) { ids, _ in
              for id in ids { if let b = lib.bookmark(id) { app.move(b, to: c.id) } }
              return true
            }
        }
        .onMove { from, to in
          guard let i = from.first else { return }
          let id = lib.collections[i].id
          app.run { try await lib.moveCollection(id, to: to > i ? to - 1 : to) }
        }
      } header: {
        HStack {
          Text("Collections")
          Spacer()
          Button {
            app.sheet = .newCollection
          } label: {
            Image(systemName: "plus")
          }
          .buttonStyle(.borderless)
          .help("New Collection (⇧⌘N)")
          .accessibilityLabel("New Collection")
          .padding(.trailing, 8)
        }
      }

      if !lib.tags.isEmpty {
        Section("Tags") {
          ForEach(lib.tags) { t in
            row(.tag(t.name), t.name, "number", Palette.Glyph.tag)
              .contextMenu {
                Button("Rename or Merge…") { app.sheet = .renameTag(t.name) }
                Divider()
                Button("Delete Tag…", role: .destructive) { app.confirm = .deleteTag(t.name) }
              }
          }
        }
      }

      Section {
        row(.trash, "Trash", "trash", Palette.Glyph.trash)
          .dropDestination(for: String.self) { ids, _ in
            for id in ids { if let b = lib.bookmark(id) { app.delete(b) } }
            return true
          }
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
    .bottomBar { SyncFooter() }
    .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
  }

  private func row(_ s: Source, _ title: String, _ symbol: String, _ tint: Color) -> some View {
    let n = app.library.count(s)
    return Label {
      Text(title).lineLimit(1)
    } icon: {
      Image(systemName: symbol).foregroundStyle(tint)
    }
    .badge(n > 0 ? Text("\(n)").monospacedDigit() : nil)
    .tag(s)
    .dropDestination(for: String.self) { ids, _ in
      guard s == .unsorted || s == .favorites else { return false }
      for id in ids {
        guard let b = app.library.bookmark(id) else { continue }
        if s == .unsorted { app.move(b, to: nil) } else if !b.favorite { app.toggleFavorite(b) }
      }
      return true
    }
  }
}

/// Synced when, offline, or waiting changes; click to sync now.
struct SyncFooter: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let lib = app.library
    Button {
      app.syncNow()
    } label: {
      HStack(spacing: 6) {
        if lib.syncing || app.cache.downloading != nil {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: lib.offline ? "icloud.slash" : lib.syncError != nil ? "exclamationmark.icloud" : "checkmark.icloud")
            .foregroundStyle(lib.offline || lib.syncError != nil ? Palette.stamp : Palette.inkFaint)
        }
        Text(status).lineLimit(2).font(.caption).foregroundStyle(Palette.inkSoft)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Sync Now (⌘R)")
    .accessibilityLabel("Sync status: \(status). Click to sync.")
  }

  private var status: String {
    let lib = app.library
    if lib.syncing { return "Syncing…" }
    if let d = app.cache.downloading { return "Downloading \(d.done) of \(d.total) for offline…" }
    let waiting = lib.outbox.count
    if lib.offline {
      return waiting > 0 ? "Offline · \(waiting) change\(waiting == 1 ? "" : "s") waiting" : "Offline"
    }
    if let e = lib.syncError { return e }
    if let t = lib.lastSynced {
      return "Synced \(t.formatted(.relative(presentation: .named)))"
    }
    return "Not synced yet"
  }
}
