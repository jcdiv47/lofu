import LofuCore
import SwiftUI

/// The detail column: a source's bookmarks in its view, or search results,
/// under the window toolbar's View, Sort and Filter menus and `+`.
struct LibraryView: View {
  @Environment(AppModel.self) private var app
  @FocusState private var searchFocus: Bool

  var body: some View {
    @Bindable var search = app.search
    let list = app.visible
    VStack(spacing: 0) {
      if app.filter.isFiltered { FilterChips(count: search.isActive ? search.hits.count : list.count) }
      if search.isActive {
        SearchResultsView()
      } else if list.isEmpty {
        EmptyState(searching: false)
      } else {
        BookmarkCollectionView(list: list)
      }
    }
    .background(Palette.paper)
    .navigationTitle(app.library.title(of: app.source))
    .navigationSubtitle(subtitle(list.count))
    .searchable(text: $search.text, placement: .toolbar, prompt: "Search")
    .searchFocused($searchFocus)
    .onChange(of: app.searchFocused) { _, on in
      if on {
        searchFocus = true
        app.searchFocused = false
      }
    }
    .searchSuggestions { SearchSuggestionRows() }
    .onSubmit(of: .search) { app.search.remember() }
    .toolbar { LibraryToolbar() }
  }

  private func subtitle(_ n: Int) -> String {
    if app.search.isActive {
      let t = app.search.total ?? app.search.hits.count
      return app.search.offline ? "\(t) on this Mac" : "\(t) found"
    }
    return n == 1 ? "1 bookmark" : "\(n) bookmarks"
  }
}

// MARK: - Toolbar

struct LibraryToolbar: ToolbarContent {
  @Environment(AppModel.self) private var app

  var body: some ToolbarContent {
    ToolbarItemGroup(placement: .primaryAction) {
      ViewMenu()
      SortMenu()
      FilterMenu()
    }
    if #available(macOS 26.0, *) {
      // The button is its own glass circle; the toolbar's shared glass
      // behind it would draw a second one.
      ToolbarItem(placement: .primaryAction) { addButton }.sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .primaryAction) { addButton }
    }
  }

  private var addButton: some View {
    Button {
      app.sheet = .add
    } label: {
      Label("Add Bookmark", systemImage: "plus")
    }
    .help("New Bookmark (⌘N)")
    .prominentGlassButton()
    .buttonBorderShape(.circle)
  }
}

struct ViewMenu: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    @Bindable var app = app
    let v = app.view
    Menu {
      Picker("View", selection: $app.view) {
        ForEach(BookmarkView.allCases, id: \.self) { Label($0.label, systemImage: $0.symbol).tag($0) }
      }
      .pickerStyle(.inline)
      Section("Show in \(v.label)") {
        ForEach(ShowField.allCases, id: \.self) { f in
          Toggle(f.label, isOn: Binding(get: { app.prefs.shows(v, f) }, set: { _ in app.prefs.toggleShow(v, f) }))
        }
      }
      if v.hasCoverSize {
        Picker("Cover Size", selection: Binding(get: { app.prefs.coverSize(v) }, set: { app.prefs.setCoverSize(v, $0) })) {
          ForEach(1...Prefs.coverSizeCount, id: \.self) { Text("\($0)").tag($0) }
        }
      }
      if v == .list {
        Picker("Cover Position", selection: $app.prefs.coverPosition) {
          Text("Left").tag(CoverPosition.left)
          Text("Right").tag(CoverPosition.right)
        }
      }
      Divider()
      Button("Apply to All") { app.prefs.applyToAll(v) }
    } label: {
      Label("View", systemImage: v.symbol)
    }
    .help("View")
  }
}

struct SortMenu: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    @Bindable var app = app
    Menu {
      Picker("Sort", selection: $app.sort) {
        ForEach(BookmarkSort.allCases.filter { $0 != .manual || app.source.hasManualOrder }, id: \.self) {
          Text($0.label).tag($0)
        }
      }
      .pickerStyle(.inline)
    } label: {
      Label("Sort", systemImage: "arrow.up.arrow.down")
    }
    .help("Sort: \(app.sort.label)")
  }
}

struct FilterMenu: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let base = app.library.bookmarks(in: app.source)
    let counts = app.filter.counts(base, highlightCount: app.library.highlightCount)
    Menu {
      ForEach(ListFilter.toggles(for: app.source), id: \.self) { t in
        Toggle(isOn: Binding(get: { app.filter.toggles.contains(t) }, set: { _ in app.filter = app.filter.toggled(t) })) {
          Label("\(t.label)  \(counts.toggles[t] ?? 0)", systemImage: t.symbol)
        }
      }
      if ListFilter.offersType(app.source) {
        Section("Type") {
          ForEach(BookmarkType.ordered, id: \.self) { type in
            Toggle(isOn: Binding(get: { app.filter.type == type }, set: { on in app.filter.type = on ? type : nil })) {
              Label("\(type.title)  \(counts.types[type] ?? 0)", systemImage: type.symbol)
            }
          }
        }
      }
      if app.filter.isFiltered {
        Divider()
        Button("Clear Filter") { app.filter = .none }
      }
    } label: {
      Label("Filter", systemImage: app.filter.isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
    }
    .help("Filter")
  }
}

/// The parts of the filter, each with a ✕, and how many it leaves.
struct FilterChips: View {
  @Environment(AppModel.self) private var app
  var count: Int

  var body: some View {
    HStack(spacing: 6) {
      ForEach(app.filter.parts, id: \.self) { p in
        Button {
          app.filter = app.filter.without(p.key)
        } label: {
          HStack(spacing: 4) {
            Text(p.label)
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
          }
          .font(.callout)
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .background(Capsule().fill(Palette.stampSoft))
          .foregroundStyle(Palette.stamp)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove filter \(p.label)")
      }
      Text("\(count) shown").font(.callout).foregroundStyle(Palette.inkFaint)
      Spacer()
      Button("Clear") { app.filter = .none }.buttonStyle(.link)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 8)
  }
}

// MARK: - Empty

struct EmptyState: View {
  @Environment(AppModel.self) private var app
  var searching: Bool

  var body: some View {
    let (title, body) = text
    VStack(spacing: 8) {
      if !app.library.loaded { ProgressView().padding(.bottom, 8) }
      Text(title).font(.title3.weight(.semibold)).foregroundStyle(Palette.inkSoft)
      if !body.isEmpty {
        Text(body).foregroundStyle(Palette.inkFaint).multilineTextAlignment(.center).frame(maxWidth: 360)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(40)
  }

  private var text: (String, String) {
    let lib = app.library
    if !lib.loaded { return ("Loading your library…", "") }
    if searching && app.search.searching { return ("Searching…", "") }
    if let e = lib.syncError, lib.count(.all) == 0 { return ("Can't reach your server", e) }
    if searching { return ("No matches", "Try fewer or different words.") }
    if app.filter.isFiltered { return ("Nothing matches the filter", "Clear it or pick another.") }
    switch app.source {
    case .favorites: return ("No favorites yet", "Star a bookmark to keep it here.")
    case .highlights: return ("No highlights yet", "Select text while reading to highlight it.")
    case .trash:
      return ("Trash is empty", "Deleted bookmarks wait here. Delete them again to remove them for good.")
    default: return ("Nothing here yet", "Save a page with +, the browser extension or `lofu add`.")
    }
  }
}

// MARK: - Search

struct SearchSuggestionRows: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let text = app.search.text
    if text.isEmpty {
      if !app.search.recent.isEmpty {
        Section("Recent") {
          ForEach(app.search.recent, id: \.self) { q in
            Label(q, systemImage: "clock").searchCompletion(q)
          }
        }
      }
      Section("Narrow by") {
        ForEach(hints, id: \.0) { hint in
          Label(hint.1, systemImage: hint.2).searchCompletion(hint.0 + " ")
        }
        ForEach(app.library.tags.prefix(5)) { t in
          Label("#\(t.name)", systemImage: "number").searchCompletion("#\(t.name) ")
        }
      }
    } else if let last = text.split(separator: " ").last, last.hasPrefix("#") {
      let typed = last.dropFirst().lowercased()
      let head = text.dropLast(last.count)
      ForEach(app.library.tags.filter { typed.isEmpty || $0.name.hasPrefix(typed) }.prefix(8)) { t in
        Label("#\(t.name)  \(t.count)", systemImage: "number").searchCompletion("\(head)#\(t.name) ")
      }
    }
  }

  private var hints: [(String, String, String)] {
    [
      ("type:article", "Articles", "doc.plaintext"),
      ("type:video", "Videos", "play.rectangle"),
      ("favorite:true", "Favorites", "star"),
      ("highlights:true", "With highlights", "highlighter"),
      ("note:true", "With a note", "note.text"),
      ("notag:true", "Without tags", "number"),
      ("created:\(Calendar.current.component(.year, from: Date()))", "Saved this year", "calendar"),
    ]
  }
}

struct SearchResultsView: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let s = app.search
    if s.hits.isEmpty {
      EmptyState(searching: true)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          if s.offline {
            Label("Offline: searching what's on this Mac", systemImage: "icloud.slash")
              .font(.callout).foregroundStyle(Palette.inkFaint).padding(.bottom, 6)
          }
          ForEach(s.hits) { hit in
            let b = app.library.bookmark(hit.bookmark.id) ?? hit.bookmark
            BookmarkRow(bookmark: b, snippet: hit.snippet)
              .bookmarkInteractions(b)
              .onAppear { if hit.id == s.hits.last?.id { s.loadMore() } }
          }
          if s.searching { ProgressView().frame(maxWidth: .infinity).padding() }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
      }
    }
  }
}

/// `<mark>`ed text as highlighted runs.
func marked(_ snippet: String) -> AttributedString {
  var out = AttributedString()
  for run in Format.markRuns(snippet) {
    var a = AttributedString(run.text)
    if run.hit {
      a.backgroundColor = Palette.highlight
      a.foregroundColor = Palette.ink
    }
    out += a
  }
  return out
}
