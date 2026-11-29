import LofuCore
import SwiftUI

/// The first page on a phone, and the sidebar on an iPad (screens/Home.tsx):
/// collections, filters and tags in inset groups that fold away, the Trash
/// last; Settings and a ••• menu in the bar; search and *+* at the bottom.
/// Typing in the search narrows the page to what matches by name, under a
/// row that searches the bookmarks' text instead.
struct HomeView: View {
  @Environment(AppModel.self) private var model
  @State private var query = ""

  private var library: Library { model.library }
  private var needle: String { query.trimmingCharacters(in: .whitespaces).lowercased() }
  private func shows(_ name: String) -> Bool { needle.isEmpty || name.lowercased().contains(needle) }

  var body: some View {
    @Bindable var model = model
    List(selection: $model.selected) {
      if !needle.isEmpty {
        Section {
          Button {
            model.push(.search(query.trimmingCharacters(in: .whitespaces)))
          } label: {
            Label("Search bookmarks for “\(query.trimmingCharacters(in: .whitespaces))”", systemImage: "magnifyingglass")
              .foregroundStyle(Look.ink)
          }
          .accessibilityIdentifier("home-search-text")
        }
      }

      Section {
        if shows("All bookmarks") { row(.all, "tray.full", Look.Glyph.library) }
        if shows("Unsorted") { row(.unsorted, "tray", Look.Glyph.library) }
      }

      section(.collections, "Collections") {
        ForEach(sortedCollections.filter { shows($0.name) }) { c in
          row(.collection(c.id), "folder", Look.Glyph.folder)
            .contextMenu { collectionMenu(c) }
        }
      } action: {
        Button { model.newCollection() } label: { Image(systemName: "plus") }
          .accessibilityLabel("New Collection")
      }

      section(.filters, "Filters") {
        if shows("Favorites") { row(.favorites, "star", Look.Glyph.favorites) }
        if shows("Highlights") { row(.highlights, "highlighter", Look.Glyph.highlights) }
        ForEach(BookmarkType.allCases.filter { library.counts.types[$0, default: 0] > 0 && shows($0.title) }, id: \.self) { t in
          row(.type(t), t.symbol, Look.Glyph.type(t.rawValue))
        }
      }

      if !library.tags.isEmpty {
        section(.tags, "Tags") {
          ForEach(sortedTags.filter { shows($0.name) }) { t in
            row(.tag(t.name), "number", Look.Glyph.tag)
              .contextMenu {
                Button("Rename or Merge…", systemImage: "pencil") { model.renameTag(t.name) }
                Button("Delete Tag…", systemImage: "trash", role: .destructive) { model.deleteTag(t.name) }
              }
          }
        }
      }

      if shows("Trash") {
        Section {
          row(.trash, "trash", Look.Glyph.trash)
        } footer: {
          SyncStatus().padding(.top, 8)
        }
      }
    }
    .listStyle(.insetGrouped)
    .paperBackground()
    .refreshable { await library.sync() }
    .navigationTitle("Library")
    .searchable(text: $query, placement: searchPlacement, prompt: "Search")
    .onSubmit(of: .search) {
      let q = query.trimmingCharacters(in: .whitespaces)
      if !q.isEmpty { model.push(.search(q)) }
    }
    .toolbar { toolbar }
  }

  private var searchPlacement: SearchFieldPlacement {
    model.split ? .sidebar : .automatic
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Button { model.showSettings = true } label: { Image(systemName: "gearshape") }
        .accessibilityLabel("Settings")
    }
    ToolbarItem(placement: .topBarTrailing) { homeMenu }
    if #available(iOS 26.0, *) {
      DefaultToolbarItem(kind: .search, placement: .bottomBar)
      ToolbarSpacer(.flexible, placement: .bottomBar)
    }
    ToolbarItem(placement: .bottomBar) {
      Button { model.add(into: model.selected.map(addTarget) ?? .all) } label: {
        Image(systemName: "plus")
      }
      .accessibilityLabel("Add Bookmark")
    }
  }

  private func addTarget(_ s: Source) -> Source { model.split ? s : .all }

  private var homeMenu: some View {
    @Bindable var model = model
    return Menu {
      Button("New Collection", systemImage: "folder.badge.plus") { model.newCollection() }
      Section {
        Button("Fold All Sections", systemImage: "chevron.up") {
          model.prefs.collapsed = HomeSection.allCases
        }
        Button("Unfold All Sections", systemImage: "chevron.down") { model.prefs.collapsed = [] }
      }
      Section {
        Picker(selection: $model.prefs.collectionSort) {
          Text("Manual").tag(CollectionSort.manual)
          Text("By Name").tag(CollectionSort.name)
          Text("By Count").tag(CollectionSort.count)
        } label: {
          Label("Sort Collections", systemImage: "folder")
        }
        .pickerStyle(.menu)
        Picker(selection: $model.prefs.tagSort) {
          Text("Most Used").tag(TagSort.count)
          Text("By Name").tag(TagSort.name)
        } label: {
          Label("Sort Tags", systemImage: "number")
        }
        .pickerStyle(.menu)
      }
    } label: {
      Image(systemName: "ellipsis")
    }
    .accessibilityLabel("More")
  }

  private var sortedCollections: [Collection] {
    let list = library.collections
    switch model.prefs.collectionSort {
    case .manual: return list
    case .name: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    case .count:
      return list.sorted {
        let a = library.counts.collections[$0.id, default: 0]
        let b = library.counts.collections[$1.id, default: 0]
        return a != b ? a > b : $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
    }
  }

  private var sortedTags: [TagCount] {
    model.prefs.tagSort == .count
      ? library.tags : library.tags.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  @ViewBuilder private func collectionMenu(_ c: Collection) -> some View {
    Button("Rename…", systemImage: "pencil") { model.renameCollection(c) }
    if model.prefs.collectionSort == .manual, let i = library.collections.firstIndex(of: c) {
      Button("Move Up", systemImage: "arrow.up") { model.run { try await library.moveCollection(c.id, to: i - 1) } }
        .disabled(i == 0)
      Button("Move Down", systemImage: "arrow.down") { model.run { try await library.moveCollection(c.id, to: i + 1) } }
        .disabled(i == library.collections.count - 1)
    }
    Button("Delete Collection…", systemImage: "trash", role: .destructive) { model.deleteCollection(c) }
  }

  /// A section whose heading folds it away (kept on the device); searching unfolds it.
  @ViewBuilder private func section<Content: View, Action: View>(
    _ s: HomeSection, _ title: String, @ViewBuilder content: () -> Content,
    @ViewBuilder action: () -> Action = { EmptyView() }
  ) -> some View {
    @Bindable var model = model
    Section(
      isExpanded: Binding(
        get: { !needle.isEmpty || !model.prefs.isCollapsed(s) },
        set: { open in if open == model.prefs.isCollapsed(s) { model.prefs.toggle(s) } })
    ) {
      content()
    } header: {
      HStack {
        Text(title)
        Spacer()
        action()
      }
      .font(.headline)
      .foregroundStyle(Look.ink)
    }
  }

  private func row(_ s: Source, _ symbol: String, _ color: Color) -> some View {
    let n = library.counts.count(s)
    let label = HStack(spacing: 14) {
      Image(systemName: symbol)
        .font(.title3)
        .foregroundStyle(color)
        .frame(width: 28)
      Text(library.title(of: s))
        .foregroundStyle(Look.ink)
        .lineLimit(1)
      Spacer(minLength: 8)
      if n > 0 {
        Text(n, format: .number)
          .monospacedDigit()
          .foregroundStyle(Look.inkFaint)
      }
    }
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("source-\(s.key)")
    return Group {
      if model.split {
        NavigationLink(value: s) { label }.tag(s)
      } else {
        Button { model.select(s) } label: { label }
          .buttonStyle(.plain)
      }
    }
    .listRowBackground(Look.card)
  }
}

/// How the sync is going: the sidebar's foot.
struct SyncStatus: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let lib = model.library
    HStack(spacing: 6) {
      if lib.syncing {
        ProgressView().controlSize(.mini)
        Text("Syncing…")
      } else if lib.offline {
        Image(systemName: "wifi.slash")
        Text("Offline")
      } else if let e = lib.syncError {
        Image(systemName: "exclamationmark.triangle")
        Text(e).lineLimit(2)
      } else if let d = lib.lastSynced {
        Text("Synced \(d, format: .relative(presentation: .named))")
      }
      if lib.pending > 0 {
        Text("· \(lib.pending) waiting")
      }
    }
    .font(.footnote)
    .foregroundStyle(Look.inkFaint)
    .frame(maxWidth: .infinity, alignment: .center)
    .accessibilityIdentifier("sync-status")
  }
}
