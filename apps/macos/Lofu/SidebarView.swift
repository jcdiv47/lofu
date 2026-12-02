import LofuCore
import SwiftUI

/// The sidebar: the fixed views, collections, tags and the Trash, with
/// counts, and at the foot what sync is doing, when it's doing something.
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
          sectionTitle("Collections")
          Spacer()
          Button {
            app.sheet = .newCollection
          } label: {
            Image(systemName: "plus")
          }
          .buttonStyle(.borderless)
          .help("New Collection (⇧⌘N)")
          .accessibilityLabel("New Collection")
          // Ends where the rows' counts end; any further right and the overlay
          // scroll bar covers it while the pointer is over the list.
          .padding(.trailing, 17)
        }
      }

      if !lib.tags.isEmpty {
        Section {
          ForEach(lib.tags) { t in
            row(.tag(t.name), t.name, "number", Palette.Glyph.tag)
              .contextMenu {
                Button("Rename or Merge…") { app.sheet = .renameTag(t.name) }
                Divider()
                Button("Delete Tag…", role: .destructive) { app.confirm = .deleteTag(t.name) }
              }
          }
        } header: {
          sectionTitle("Tags")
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

  /// A section header's title, starting where the rows' icons start (the
  /// sidebar style puts it 5pt further left).
  private func sectionTitle(_ title: String) -> some View {
    Text(title).padding(.leading, 5)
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

/// Out of the way while all is well: nothing when synced (the time is in
/// Settings → Connection), a faint spinner while a sync runs or articles
/// download, and only offline or a failed sync stays, since those need you.
/// A sync that finishes quickly shows nothing at all.
struct SyncFooter: View {
  @Environment(AppModel.self) private var app
  /// Whether a sync has run long enough to show.
  @State private var slowSync = false

  var body: some View {
    let lib = app.library
    VStack(spacing: 0) {
      if let problem {
        Button {
          app.syncNow()
        } label: {
          HStack(spacing: 6) {
            if lib.syncing {
              ProgressView().controlSize(.mini)
            } else {
              Image(systemName: lib.offline ? "icloud.slash" : "exclamationmark.icloud")
                .foregroundStyle(Palette.stamp)
            }
            Text(problem).lineLimit(2).font(.caption).foregroundStyle(Palette.inkSoft)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Try Again (⌘R)")
        .accessibilityLabel("\(problem). Click to try again.")
        .transition(.opacity)
      } else if let activity {
        HStack(spacing: 6) {
          ProgressView().controlSize(.mini)
          Text(activity).lineLimit(1).font(.caption).foregroundStyle(Palette.inkFaint)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.2), value: problem)
    .animation(.easeOut(duration: 0.2), value: activity)
    .task(id: lib.syncing) {
      guard lib.syncing else {
        slowSync = false
        return
      }
      // The first sync of an empty library shows at once; later ones only
      // once they take a moment.
      if lib.count(.all) > 0 { try? await Task.sleep(for: .milliseconds(700)) }
      if !Task.isCancelled { slowSync = true }
    }
  }

  /// Offline or a failed sync, with the changes waiting to go.
  private var problem: String? {
    let lib = app.library
    let waiting = lib.outbox.count
    let pending = waiting > 0 ? " · \(waiting) change\(waiting == 1 ? "" : "s") waiting" : ""
    if lib.offline { return "Offline" + pending }
    if let e = lib.syncError { return e + pending }
    return nil
  }

  private var activity: String? {
    if slowSync && app.library.syncing {
      return app.library.count(.all) == 0 ? "Setting up your library…" : "Syncing…"
    }
    if let d = app.cache.downloading { return "Downloading \(d.done) of \(d.total) for offline…" }
    return nil
  }
}
