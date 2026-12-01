import LofuCore
import SwiftUI
import UIKit

/// The search going on in a list: the server's pages of hits, or the
/// device's matches when the server can't be asked.
struct SearchState: Equatable {
  var hits: [SearchHit] = []
  var total: Int?
  var loading = false
  var exhausted = false
  /// Matched on the device (offline, or the server took too long).
  var local = false
}

/// A source's bookmarks (screens/Library.tsx on a phone): List, Cards,
/// Headlines or Moodboard, sorted and filtered from the bar's ••• menu,
/// searched as typed, with swipes and the bookmark's menu on every row.
struct BookmarkListView: View {
  let source: Source
  var initialQuery = ""

  @Environment(AppModel.self) private var model
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var query = ""
  @State private var filter = ListFilter.none
  @State private var search = SearchState()
  @State private var editMode: EditMode = .inactive
  @State private var moving: Bookmark?
  @State private var more: Bookmark?
  @State private var width: CGFloat = 390

  private var library: Library { model.library }
  private var view: BookmarkView { model.prefs.view(for: source) }
  private var sort: BookmarkSort { model.prefs.sort(for: source) }
  private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
  private var manual: Bool { sort == .manual && !searching && !filter.isFiltered }

  /// What the source holds, before the filter.
  private var all: [Bookmark] { library.bookmarks(in: source) }

  /// What's shown: the search's hits, or the source sorted and filtered.
  private var items: [(bookmark: Bookmark, snippet: String?)] {
    if searching {
      return search.hits.compactMap { h in
        // The device's copy is newer than the hit (changes waiting, say).
        let b = library.bookmark(h.bookmark.id) ?? h.bookmark
        guard search.local || library.matches(source, b) || source == .all,
          filter.meets(b, highlightCount: library.highlightCount)
        else { return nil }
        return (b, h.snippet)
      }
    }
    let list = filter.apply(all, highlightCount: library.highlightCount)
    return Arrange.sorted(list, by: sort).map { ($0, nil) }
  }

  var body: some View {
    let shown = items
    content(shown)
      .background(Look.paper)
      .navigationTitle(library.title(of: source))
      .navigationBarTitleDisplayMode(.large)
      .searchable(text: $query, prompt: source == .trash ? "Search the Trash" : "Search")
      .task(id: SearchKey(query: query, filter: filter, source: source)) { await runSearch() }
      .refreshable { await library.sync() }
      .toolbar { toolbar }
      .environment(\.editMode, $editMode)
      .onAppear { if query.isEmpty, !initialQuery.isEmpty { query = initialQuery } }
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .confirmationDialog("Move to", isPresented: binding($moving), titleVisibility: .visible, presenting: moving) { b in
        Button("Unsorted") { model.run { try await library.move(b.id, to: nil) } }
        ForEach(library.collections) { c in
          Button(c.name) { model.run { try await library.move(b.id, to: c.id) } }
        }
      }
      .confirmationDialog(more?.displayTitle ?? "", isPresented: binding($more), titleVisibility: .visible, presenting: more) { b in
        if !library.opensAsPage(b) { Button("Open in Reader") { model.push(.reader(b.id)) } }
        Button("Open Original") { model.push(.web(b.id)) }
        Button("Open in Browser") { model.openInBrowser(b) }
        Button("Copy Link") { UIPasteboard.general.string = b.url }
        Button(b.favorite ? "Unfavorite" : "Favorite") { model.run { try await library.setFavorite(b.id, !b.favorite) } }
        Button("Edit…") { model.editing = b }
        if !library.opensAsPage(b) { Button("Try Reading It Again") { model.run { try await library.refetch(b.id) } } }
      }
  }

  private func binding(_ b: Binding<Bookmark?>) -> Binding<Bool> {
    Binding(get: { b.wrappedValue != nil }, set: { if !$0 { b.wrappedValue = nil } })
  }

  struct SearchKey: Equatable {
    var query: String
    var filter: ListFilter
    var source: Source
  }

  // MARK: Layouts

  @ViewBuilder private func content(_ shown: [(bookmark: Bookmark, snippet: String?)]) -> some View {
    if shown.isEmpty && !search.loading {
      ScrollView {
        header(count: 0)
        ContentUnavailableView {
          Label(emptyTitle, systemImage: searching ? "magnifyingglass" : "tray")
        } description: {
          Text(emptyMessage)
        }
        .padding(.top, 40)
      }
    } else {
      switch view {
      case .list, .headlines: list(shown)
      case .cards: grid(shown)
      case .moodboard: moodboard(shown)
      }
    }
  }

  private var emptyTitle: String {
    if searching { return search.loading ? "Searching…" : "No Results" }
    if filter.isFiltered { return "Nothing Matches" }
    return source == .trash ? "The Trash Is Empty" : "No Bookmarks"
  }

  private var emptyMessage: String {
    if searching { return "Nothing matches “\(query)”." }
    if filter.isFiltered { return "No bookmark here meets the filter." }
    if !library.loaded { return "Syncing with your server…" }
    return source == .trash ? "Deleted bookmarks wait here." : "Save a page with + or from any app's share sheet."
  }

  /// The filter's chips and the search's status, over the bookmarks.
  @ViewBuilder private func header(count: Int) -> some View {
    let parts = filter.parts
    if !parts.isEmpty || searching {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(parts, id: \.key) { p in
            Button {
              filter = filter.without(p.key)
            } label: {
              HStack(spacing: 4) {
                Text(p.label)
                Image(systemName: "xmark").font(.caption2.weight(.bold))
              }
              .font(.subheadline.weight(.medium))
              .padding(.horizontal, 12)
              .padding(.vertical, 6)
              .foregroundStyle(Look.ink)
              .background(Look.selected, in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove filter \(p.label)")
          }
          if searching {
            if search.loading && search.hits.isEmpty {
              Text("Searching…")
            } else if search.local {
              Label("Matches on this device", systemImage: "iphone")
            } else if let t = search.total {
              Text("\(t) found")
            }
          } else if filter.isFiltered {
            Text("\(count) of \(all.count)")
          }
        }
        .font(.subheadline)
        .foregroundStyle(Look.inkFaint)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
      }
    }
  }

  private func open(_ b: Bookmark) {
    guard editMode == .inactive else { return }
    model.open(b)
  }

  private func list(_ shown: [(bookmark: Bookmark, snippet: String?)]) -> some View {
    List {
      header(count: shown.count)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      ForEach(shown, id: \.bookmark.id) { item in
        BookmarkRow(bookmark: item.bookmark, view: view, snippet: item.snippet)
          .onTapGesture { open(item.bookmark) }
          .contextMenu { BookmarkMenu(bookmark: item.bookmark) } preview: { preview(item.bookmark) }
          .swipeActions(edge: .leading) { leadingSwipe(item.bookmark) }
          .swipeActions(edge: .trailing, allowsFullSwipe: false) { trailingSwipe(item.bookmark) }
          .listRowBackground(Look.paper)
          .listRowSeparatorTint(Look.rule)
          .onAppear { if item.bookmark.id == shown.last?.bookmark.id { loadMore() } }
      }
      .onMove(perform: manual ? { from, to in move(shown.map(\.bookmark), from, to) } : nil)
      if search.loading && !search.hits.isEmpty {
        ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
  }

  private func preview(_ b: Bookmark) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Cover(bookmark: b)
      Text(b.displayTitle).font(.serif(.headline, weight: .semibold)).foregroundStyle(Look.ink).lineLimit(3)
      if let e = Format.plainExcerpt(b.excerpt) {
        Text(e).font(.subheadline).foregroundStyle(Look.inkSoft).lineLimit(4)
      }
    }
    .padding(12)
    .frame(width: 320)
    .background(Look.card)
    // The system hosts context-menu previews outside this view's hierarchy, so
    // they don't inherit the environment; Cover reads AppModel and would trap.
    .environment(model)
  }

  @ViewBuilder private func leadingSwipe(_ b: Bookmark) -> some View {
    if b.trashed {
      Button { model.run { try await library.restore(b.id) } } label: {
        Label("Put Back", systemImage: "arrow.uturn.backward")
      }
      .tint(Look.tag)
    } else {
      Button { moving = b } label: { Label("Move", systemImage: "folder") }
        .tint(Look.Glyph.folder)
    }
  }

  @ViewBuilder private func trailingSwipe(_ b: Bookmark) -> some View {
    Button(role: .destructive) { model.delete(b) } label: { Label("Delete", systemImage: "trash") }
      .tint(Look.stamp)
    Button { Share.present(b) } label: { Label("Share", systemImage: "square.and.arrow.up") }
      .tint(Look.Glyph.library)
    Button { more = b } label: { Label("More", systemImage: "ellipsis.circle") }
      .tint(Look.inkFaint)
  }

  /// Columns for cards and the moodboard: by the covers' size, one at accessibility text sizes.
  private var columnCount: Int {
    if typeSize.isAccessibilitySize { return 1 }
    let minimum: [CGFloat] = [120, 160, 210, 280, 360]
    let size = model.prefs.coverSize(view)
    return max(1, Int((width - 24) / minimum[max(0, min(4, size - 1))]))
  }

  private func grid(_ shown: [(bookmark: Bookmark, snippet: String?)]) -> some View {
    ScrollView {
      header(count: shown.count)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columnCount), spacing: 12) {
        ForEach(Array(shown.enumerated()), id: \.element.bookmark.id) { i, item in
          card(item, at: i, in: shown)
        }
      }
      .padding(.horizontal, 12)
      .padding(.bottom, 24)
    }
  }

  /// The moodboard: the bookmarks dealt to columns in turn, the covers at their own shape.
  private func moodboard(_ shown: [(bookmark: Bookmark, snippet: String?)]) -> some View {
    let n = columnCount
    return ScrollView {
      header(count: shown.count)
      HStack(alignment: .top, spacing: 12) {
        ForEach(0..<n, id: \.self) { col in
          LazyVStack(spacing: 12) {
            ForEach(Array(shown.enumerated()).filter { $0.offset % n == col }, id: \.element.bookmark.id) { i, item in
              card(item, at: i, in: shown)
            }
          }
        }
      }
      .padding(.horizontal, 12)
      .padding(.bottom, 24)
    }
  }

  @ViewBuilder private func card(
    _ item: (bookmark: Bookmark, snippet: String?), at i: Int, in shown: [(bookmark: Bookmark, snippet: String?)]
  ) -> some View {
    let c = BookmarkCard(bookmark: item.bookmark, view: view, snippet: item.snippet)
      .onTapGesture { open(item.bookmark) }
      .contextMenu { BookmarkMenu(bookmark: item.bookmark) }
      .onAppear { if i == shown.count - 1 { loadMore() } }
    if manual {
      c.draggable(item.bookmark.id) { Cover(bookmark: item.bookmark).frame(width: 120) }
        .dropDestination(for: String.self) { ids, _ in
          guard let id = ids.first, let b = library.bookmark(id), id != item.bookmark.id else { return false }
          let order = shown.map(\.bookmark).filter { $0.id != id }
          let at = order.firstIndex { $0.id == item.bookmark.id } ?? order.count
          model.run { try await library.drop(b, in: order, at: at) }
          return true
        }
    } else {
      c
    }
  }

  private func move(_ list: [Bookmark], _ from: IndexSet, _ to: Int) {
    guard let f = from.first else { return }
    let b = list[f]
    var order = list
    order.remove(at: f)
    let at = to > f ? to - 1 : to
    model.run { try await library.drop(b, in: order, at: at) }
  }

  // MARK: The bar

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      if editMode == .active {
        Button("Done") { withAnimation { editMode = .inactive } }
      } else {
        ListMenu(source: source, filter: $filter, all: all, reorder: {
          withAnimation { editMode = .active }
        }, canReorder: manual && (view == .list || view == .headlines))
      }
    }
    if #available(iOS 26.0, *) {
      DefaultToolbarItem(kind: .search, placement: .bottomBar)
      ToolbarSpacer(.flexible, placement: .bottomBar)
    }
    ToolbarItem(placement: .bottomBar) {
      if source != .trash {
        Button { model.add(into: source) } label: { Image(systemName: "plus") }
          .accessibilityLabel("Add Bookmark")
      }
    }
  }

  // MARK: Search

  private func searchFilter() -> (APIClient.SearchFilter, String) {
    var f = APIClient.SearchFilter(trashed: source == .trash)
    f.tz = TimeZone.current.secondsFromGMT() / 60
    var extra = ""
    switch source {
    case .collection(let id): f.collectionId = id
    case .tag(let name): f.tags = name
    case .favorites: f.favorite = true
    case .type(let t): f.type = t
    case .highlights: extra = "highlights:true"
    default: break
    }
    return (f, [extra, filter.searchTerms].filter { !$0.isEmpty }.joined(separator: " "))
  }

  /// Asks the server 180 ms after the last key; offline, or after 15 s
  /// without an answer, matches on the device instead.
  private func runSearch() async {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else {
      search = SearchState()
      return
    }
    search.loading = true
    try? await Task.sleep(for: .milliseconds(180))
    guard !Task.isCancelled else { return }
    await fetch(q, offset: 0)
  }

  private func fetch(_ q: String, offset: Int) async {
    guard let client = model.client else { return local(q) }
    let (f, extra) = searchFilter()
    let full = [q, extra].filter { !$0.isEmpty }.joined(separator: " ")
    do {
      let r = try await withTimeout(15) { try await client.search(full, filter: f, offset: offset) }
      guard !Task.isCancelled else { return }
      var s = offset == 0 ? SearchState() : search
      s.hits += r.hits
      s.total = r.estimatedTotal
      s.exhausted = r.hits.count < APIClient.searchPage
      s.loading = false
      search = s
    } catch is CancellationError {
      return
    } catch {
      if offset == 0 { local(q) } else { search.loading = false }
    }
  }

  private func local(_ q: String) {
    let found = library.localSearch(q, in: source)
    search = SearchState(hits: found.map { SearchHit(bookmark: $0) }, total: found.count, exhausted: true, local: true)
  }

  private func loadMore() {
    guard searching, !search.loading, !search.exhausted, !search.local else { return }
    search.loading = true
    let q = query.trimmingCharacters(in: .whitespaces)
    let offset = search.hits.count
    Task { await fetch(q, offset: offset) }
  }
}

struct TimeoutError: Error {}

func withTimeout<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
  try await withThrowingTaskGroup(of: T.self) { g in
    g.addTask { try await op() }
    g.addTask {
      try await Task.sleep(for: .seconds(seconds))
      throw TimeoutError()
    }
    defer { g.cancelAll() }
    return try await g.next()!
  }
}

/// The system's share sheet for a bookmark's address.
enum Share {
  @MainActor static func present(_ b: Bookmark) {
    guard let url = URL(string: b.url),
      let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: {
        $0.activationState == .foregroundActive
      }),
      var top = scene.keyWindow?.rootViewController
    else { return }
    while let p = top.presentedViewController { top = p }
    let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    vc.popoverPresentationController?.sourceView = top.view
    vc.popoverPresentationController?.sourceRect = CGRect(
      x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
    top.present(vc, animated: true)
  }
}
