import LofuCore
import SwiftUI

/// A source's bookmarks in its view: list, cards, headlines or moodboard.
struct BookmarkCollectionView: View {
  @Environment(AppModel.self) private var app
  var list: [Bookmark]

  var body: some View {
    let view = app.view
    let size = app.prefs.coverSize(view)
    ScrollView {
      Group {
        switch view {
        case .list:
          LazyVStack(spacing: 2) {
            ForEach(list) { b in BookmarkRow(bookmark: b).bookmarkInteractions(b) }
          }
        case .headlines:
          LazyVStack(spacing: 0) {
            ForEach(list) { b in HeadlineRow(bookmark: b).bookmarkInteractions(b) }
          }
        case .cards:
          LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(150 + size * 45)), spacing: 16)], spacing: 16) {
            ForEach(list) { b in BookmarkCard(bookmark: b).bookmarkInteractions(b) }
          }
        case .moodboard:
          Moodboard(list: list, size: size)
        }
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
    }
    .scrollContentBackground(.hidden)
  }
}

/// Masonry: columns of covers at their own proportions.
struct Moodboard: View {
  var list: [Bookmark]
  var size: Int

  var body: some View {
    GeometryReader { geo in
      let n = max(1, Int(geo.size.width / CGFloat(120 + size * 40)))
      HStack(alignment: .top, spacing: 12) {
        ForEach(0..<n, id: \.self) { col in
          LazyVStack(spacing: 12) {
            ForEach(Array(list.enumerated()).filter { $0.offset % n == col }, id: \.element.id) { _, b in
              MoodboardTile(bookmark: b).bookmarkInteractions(b)
            }
          }
          .frame(maxWidth: .infinity)
        }
      }
    }
    .frame(minHeight: CGFloat((list.count / 3 + 1) * (140 + size * 40)))
  }
}

// MARK: - Pieces

struct CoverImage: View {
  var url: URL?
  var domain: String
  var fit = false

  var body: some View {
    if fit {
      // The moodboard: the picture's own proportions set the height.
      ZStack {
        Palette.paperDeep
        picture
      }
    } else {
      // The frame the caller gives sets the size; a filled picture is laid
      // over it and cropped, so a wide cover can't widen its card.
      Palette.paperDeep
        .overlay { picture }
        .clipped()
    }
  }

  @ViewBuilder
  private var picture: some View {
    if let url {
      AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.15))) { phase in
        switch phase {
        case .success(let img):
          if fit {
            img.resizable().scaledToFit()
          } else {
            img.resizable().scaledToFill()
          }
        case .failure: Monogram(domain: domain, size: 28).opacity(0.6)
        default: Color.clear
        }
      }
    } else {
      Monogram(domain: domain, size: 28).opacity(0.6)
    }
  }
}

struct Favicon: View {
  var bookmark: Bookmark
  @Environment(AppModel.self) private var app

  var body: some View {
    if let u = app.library.faviconURL(bookmark) {
      AsyncImage(url: u) { phase in
        if case .success(let img) = phase {
          img.resizable().scaledToFit()
        } else {
          Monogram(domain: bookmark.domain, size: 14)
        }
      }
      .frame(width: 14, height: 14)
    } else {
      Monogram(domain: bookmark.domain, size: 14)
    }
  }
}

/// Site · collection · reading time · date, and marks for favorite and read.
struct InfoLine: View {
  @Environment(AppModel.self) private var app
  var bookmark: Bookmark
  /// Cards are too narrow for the collection's name.
  var showsCollection = true

  var body: some View {
    let b = bookmark
    HStack(spacing: 5) {
      Favicon(bookmark: b)
      Text(b.site).lineLimit(1).layoutPriority(1)
      if showsCollection, let c = b.collectionId, app.source != .collection(c) {
        Text("·")
        Label(app.library.collectionName(c), systemImage: "folder").labelStyle(.titleAndIcon).lineLimit(1)
          .layoutPriority(-1)
      }
      if b.type == .article, !Format.readingTime(b.wordCount).isEmpty {
        Text("·")
        Text(Format.readingTime(b.wordCount)).fixedSize()
      }
      Text("·")
      // The site truncates; these keep their width so they never wrap.
      Text(Format.shortDate(b.createdAt, clock: app.prefs.timeFormat)).monospacedDigit().fixedSize()
      if b.favorite {
        Image(systemName: "star.fill").foregroundStyle(Palette.favorite).accessibilityLabel("Favorite")
      }
      if !b.isUnread {
        Text("Read").foregroundStyle(Palette.tag).fixedSize()
      } else if b.readProgress > 0.02 {
        Text("\(Int(b.readProgress * 100))%").monospacedDigit().fixedSize()
      }
      if b.contentStatus == .pending {
        ProgressView().controlSize(.mini).help("The server is reading the page")
      } else if b.contentStatus == .failed {
        Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.stamp).help(b.contentError ?? "Couldn't read the page")
      }
      if !app.cache.isKept(b.id) && app.library.offline && b.contentStatus == .ok {
        Image(systemName: "icloud.slash").help("Not on this Mac")
      }
    }
    .font(.system(size: 11.5))
    .foregroundStyle(Palette.inkFaint)
  }
}

struct TagLine: View {
  var tags: [String]
  var body: some View {
    Text(tags.map { "#\($0)" }.joined(separator: "  "))
      .font(.system(size: 12))
      .foregroundStyle(Palette.tag)
      .lineLimit(1)
  }
}

struct HighlightCount: View {
  var count: Int
  var body: some View {
    if count > 0 {
      Label("\(count)", systemImage: "highlighter")
        .font(.system(size: 11.5))
        .foregroundStyle(Palette.Glyph.highlights)
        .help("\(count) highlight\(count == 1 ? "" : "s")")
    }
  }
}

/// The note, as the reader shows it: a stamp-red rule beside it.
struct NoteBlock: View {
  var note: String
  var lines = 2
  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      RoundedRectangle(cornerRadius: 1).fill(Palette.stamp.opacity(0.53)).frame(width: 2)
      Text(note).font(.system(size: 13)).foregroundStyle(Palette.inkSoft).lineLimit(lines)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

// MARK: - Views

struct BookmarkRow: View {
  @Environment(AppModel.self) private var app
  var bookmark: Bookmark
  var snippet: String?
  @State private var hover = false

  var body: some View {
    let b = bookmark
    let show = { (f: ShowField) in app.prefs.shows(.list, f) }
    let cover = show(.cover) && app.library.coverURL(b) != nil ? AnyView(
      CoverImage(url: app.library.coverURL(b), domain: b.domain)
        .frame(width: 96, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))) : AnyView(EmptyView())
    HStack(alignment: .top, spacing: 14) {
      if app.prefs.coverPosition == .left { cover }
      VStack(alignment: .leading, spacing: 4) {
        if show(.title) {
          Text(b.displayTitle).font(.serif(15.5, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
        }
        if let snippet {
          Text(marked(snippet)).font(.system(size: 13)).foregroundStyle(Palette.inkSoft).lineLimit(3)
        } else if show(.description), let e = Format.plainExcerpt(b.excerpt), !e.isEmpty {
          Text(e).font(.system(size: 13)).foregroundStyle(Palette.inkSoft).lineLimit(2)
        }
        if show(.note), let n = b.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
          NoteBlock(note: n)
        }
        if show(.tags), !b.tags.isEmpty { TagLine(tags: b.tags) }
        HStack(spacing: 8) {
          if show(.info) { InfoLine(bookmark: b) }
          if show(.highlights) { HighlightCount(count: app.library.highlightCount(b.id)) }
        }
      }
      Spacer(minLength: 0)
      if app.prefs.coverPosition == .right { cover }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(RoundedRectangle(cornerRadius: 12).fill(hover || app.selection.contains(b.id) ? Palette.cardHover : .clear))
    .onHover { hover = $0 }
  }
}

struct HeadlineRow: View {
  @Environment(AppModel.self) private var app
  var bookmark: Bookmark
  @State private var hover = false

  var body: some View {
    let b = bookmark
    HStack(spacing: 10) {
      Favicon(bookmark: b)
      Text(b.displayTitle).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.ink).lineLimit(1)
      if app.prefs.shows(.headlines, .tags), !b.tags.isEmpty { TagLine(tags: b.tags).layoutPriority(-1) }
      Spacer(minLength: 8)
      if app.prefs.shows(.headlines, .highlights) { HighlightCount(count: app.library.highlightCount(b.id)) }
      if app.prefs.shows(.headlines, .info) {
        Text(b.site).font(.system(size: 12)).foregroundStyle(Palette.inkFaint).lineLimit(1)
        Text(Format.shortDate(b.createdAt, clock: app.prefs.timeFormat))
          .font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.inkFaint)
      }
      if b.favorite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Palette.favorite) }
    }
    .padding(.horizontal, 12)
    .frame(height: 38)
    .background(RoundedRectangle(cornerRadius: 8).fill(hover || app.selection.contains(b.id) ? Palette.cardHover : .clear))
    .onHover { hover = $0 }
  }
}

struct BookmarkCard: View {
  @Environment(AppModel.self) private var app
  var bookmark: Bookmark
  @State private var hover = false

  var body: some View {
    let b = bookmark
    let show = { (f: ShowField) in app.prefs.shows(.cards, f) }
    VStack(alignment: .leading, spacing: 0) {
      if show(.cover), let cover = app.library.coverURL(b) {
        // Height follows the card's width. Without fixedSize the VStack hands
        // the cover a share of the row's height, and `.fit` then narrows the
        // picture to keep 16:10, leaving bands on both sides.
        CoverImage(url: cover, domain: b.domain)
          .aspectRatio(16 / 10, contentMode: .fit)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity)
      }
      VStack(alignment: .leading, spacing: 6) {
        if show(.title) {
          Text(b.displayTitle).font(.serif(14.5, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(3)
        }
        if show(.description) || app.library.coverURL(b) == nil, let e = Format.plainExcerpt(b.excerpt), !e.isEmpty {
          Text(e).font(.system(size: 12.5)).foregroundStyle(Palette.inkSoft).lineLimit(3)
        }
        if show(.note), let n = b.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
          NoteBlock(note: n, lines: 3)
        }
        if show(.tags), !b.tags.isEmpty { TagLine(tags: b.tags) }
        Spacer(minLength: 0)
        HStack {
          if show(.info) { InfoLine(bookmark: b, showsCollection: false) }
          Spacer(minLength: 0)
          if show(.highlights) { HighlightCount(count: app.library.highlightCount(b.id)) }
        }
      }
      .padding(12)
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(hover ? Palette.cardHover : Palette.card)
    .clipShape(RoundedRectangle(cornerRadius: 16))
    .overlay(
      RoundedRectangle(cornerRadius: 16)
        .strokeBorder(app.selection.contains(b.id) ? Palette.stamp : hover ? Palette.ruleStrong : Palette.ruleSoft, lineWidth: 1))
    .shadow(color: .black.opacity(hover ? 0.14 : 0.05), radius: hover ? 14 : 3, y: hover ? 8 : 1)
    .scaleEffect(hover ? 1.01 : 1)
    .animation(.easeOut(duration: 0.15), value: hover)
    .onHover { hover = $0 }
  }
}

struct MoodboardTile: View {
  @Environment(AppModel.self) private var app
  var bookmark: Bookmark
  @State private var hover = false

  var body: some View {
    let b = bookmark
    let show = { (f: ShowField) in app.prefs.shows(.moodboard, f) }
    VStack(alignment: .leading, spacing: 6) {
      if show(.cover), let cover = app.library.coverURL(b) {
        CoverImage(url: cover, domain: b.domain, fit: true)
          .frame(maxWidth: .infinity, minHeight: 60)
          .clipShape(RoundedRectangle(cornerRadius: 12))
      }
      if show(.title) {
        Text(b.displayTitle).font(.serif(13.5, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
      }
      if show(.tags), !b.tags.isEmpty { TagLine(tags: b.tags) }
      if show(.info) { InfoLine(bookmark: b, showsCollection: false) }
    }
    .padding(8)
    .background(RoundedRectangle(cornerRadius: 14).fill(hover ? Palette.cardHover : Palette.card))
    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(hover ? Palette.ruleStrong : Palette.ruleSoft))
    .onHover { hover = $0 }
  }
}

// MARK: - Interactions

extension View {
  /// Click to open, the bookmark's menu, and dragging (to a collection, the
  /// Trash, or another place in the manual order).
  func bookmarkInteractions(_ b: Bookmark) -> some View { modifier(BookmarkInteractions(bookmark: b)) }
}

struct BookmarkInteractions: ViewModifier {
  @Environment(AppModel.self) private var app
  var bookmark: Bookmark
  @State private var dropTarget = false

  func body(content: Content) -> some View {
    let manual = app.sort == .manual && app.source.hasManualOrder && !app.search.isActive
    content
      .contentShape(Rectangle())
      .onTapGesture {
        app.selection = [bookmark.id]
        app.open(bookmark)
      }
      .contextMenu { BookmarkMenu(bookmark: bookmark) }
      .draggable(bookmark.id) {
        Text(bookmark.displayTitle).padding(8).background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
      }
      .dropDestination(for: String.self) { ids, _ in
        guard manual else { return false }
        app.drop(ids.filter { $0 != bookmark.id }, before: bookmark.id)
        return true
      } isTargeted: { dropTarget = manual && $0 }
      .overlay(alignment: .top) {
        if dropTarget { Rectangle().fill(Palette.stamp).frame(height: 2).offset(y: -3) }
      }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isButton)
      .accessibilityAction(named: "Open") { app.open(bookmark) }
  }
}

/// Everything that can be done to a bookmark (its right-click menu and •••).
struct BookmarkMenu: View {
  @Environment(AppModel.self) private var app
  var bookmark: Bookmark

  var body: some View {
    let b = bookmark
    let lib = app.library
    if b.trashed {
      Button("Put Back") { app.restore(b) }
      Button("Delete Permanently…", role: .destructive) { app.confirm = .deleteForever(b.id) }
      Divider()
    }
    if !lib.opensAsPage(b) { Button("Open in Reader") { app.open(b, in: .reader) } }
    Button("Open Original") { app.open(b, in: .app) }
    Button("Open in Browser") { app.openInBrowser(b) }
    Divider()
    Button("Copy Link") { app.copyLink(b) }
    if let url = URL(string: b.url) {
      ShareLink("Share…", item: url, subject: Text(b.displayTitle))
    }
    Divider()
    Button(b.favorite ? "Remove from Favorites" : "Add to Favorites") { app.toggleFavorite(b) }
    Button(b.isUnread ? "Mark as Read" : "Mark as Unread") { app.toggleRead(b) }
    Button("Edit Title, Tags and Note…") { app.sheet = .edit(b.id) }
    Menu("Move to") {
      Button("Unsorted") { app.move(b, to: nil) }.disabled(b.collectionId == nil && !b.trashed)
      if !lib.collections.isEmpty { Divider() }
      ForEach(lib.collections) { c in
        Button(c.name) { app.move(b, to: c.id) }.disabled(b.collectionId == c.id && !b.trashed)
      }
    }
    if b.contentStatus == .failed || b.contentStatus == .skipped || b.contentStatus == .ok {
      Button("Try Reading It Again") { app.refetch(b) }
    }
    if !b.trashed {
      Divider()
      Button("Delete", role: .destructive) { app.delete(b) }
    }
  }
}
