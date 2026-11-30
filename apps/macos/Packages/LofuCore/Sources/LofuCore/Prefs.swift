import Foundation

/// What the library is showing (`Source` in apps/reader/lib/store.ts).
public enum Source: Hashable, Sendable, Codable {
  case all, unsorted, favorites, highlights, trash
  case collection(String)
  case tag(String)
  case type(BookmarkType)

  /// What a source's sort and view are kept under (`sourceKey`).
  public var key: String {
    switch self {
    case .all: "all"
    case .unsorted: "unsorted"
    case .favorites: "favorites"
    case .highlights: "highlights"
    case .trash: "trash"
    case .collection(let id): "collection:\(id)"
    case .tag(let name): "tag:\(name)"
    case .type(let t): "type:\(t.rawValue)"
    }
  }

  /// Sources with a manual order: a collection, and Unsorted.
  public var hasManualOrder: Bool {
    switch self {
    case .collection, .unsorted: true
    default: false
    }
  }

  public var defaultSort: BookmarkSort { hasManualOrder ? .manual : .dateDesc }
}

/// The order of a source's bookmarks, as Raindrop's *Sort by*.
public enum BookmarkSort: String, Codable, Sendable, CaseIterable, Hashable {
  case manual
  case dateDesc = "date-desc"
  case dateAsc = "date-asc"
  case nameAsc = "name-asc"
  case nameDesc = "name-desc"
  case siteAsc = "site-asc"
  case siteDesc = "site-desc"

  public var label: String {
    switch self {
    case .manual: "Manual"
    case .dateDesc: "By date ↓"
    case .dateAsc: "By date ↑"
    case .nameAsc: "By name (A–Z)"
    case .nameDesc: "By name (Z–A)"
    case .siteAsc: "Sites (A–Z)"
    case .siteDesc: "Sites (Z–A)"
    }
  }
}

/// How a window lays out a source's bookmarks, as Raindrop's *View*.
public enum BookmarkView: String, Codable, Sendable, CaseIterable, Hashable {
  case list, cards, headlines, moodboard

  public var label: String {
    switch self {
    case .list: "List"
    case .cards: "Cards"
    case .headlines: "Headlines"
    case .moodboard: "Moodboard"
    }
  }

  public var symbol: String {
    switch self {
    case .list: "list.bullet"
    case .cards: "square.grid.2x2"
    case .headlines: "text.justify.left"
    case .moodboard: "rectangle.3.group"
    }
  }

  /// Views whose covers have a size.
  public var hasCoverSize: Bool { self == .cards || self == .moodboard }
}

/// What a view shows of each bookmark, as Raindrop's *Show in …*.
public enum ShowField: String, Codable, Sendable, CaseIterable, Hashable {
  case cover, title, note, description, highlights, tags, info

  public var label: String {
    switch self {
    case .cover: "Cover"
    case .title: "Title"
    case .note: "Note"
    case .description: "Description"
    case .highlights: "Highlights"
    case .tags: "Tags"
    case .info: "Bookmark info"
    }
  }
}

public enum CoverPosition: String, Codable, Sendable, CaseIterable { case left, right }

/// Where opening a bookmark goes.
public enum OpenIn: String, Codable, Sendable, CaseIterable {
  case reader, app, browser

  public var label: String {
    switch self {
    case .reader: "Reader, with highlights"
    case .app: "Original page, in lofu"
    case .browser: "Original page, in your browser"
    }
  }
}

public enum TimeFormat: String, Codable, Sendable, CaseIterable {
  case system, h12 = "12h", h24 = "24h"

  public var label: String {
    switch self {
    case .system: "System"
    case .h12: "12-hour"
    case .h24: "24-hour"
    }
  }
}

/// How the library's lists are arranged, kept on the device (`Prefs` in prefs.ts).
public struct Prefs: Codable, Sendable, Equatable {
  public var openIn: OpenIn = .reader
  public var sorts: [String: BookmarkSort] = [:]
  public var views: [String: BookmarkView] = [:]
  public var view: BookmarkView = .cards
  public var show: [String: [ShowField]] = [:]
  public var coverSizes: [String: Int] = [:]
  public var coverPosition: CoverPosition = .right
  public var sidebarHidden: Bool = false
  public var timeFormat: TimeFormat = .system

  public init() {}

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = Prefs()
    openIn = (try? c.decodeIfPresent(OpenIn.self, forKey: .openIn)) ?? d.openIn
    sorts = (try? c.decodeIfPresent([String: BookmarkSort].self, forKey: .sorts)) ?? [:]
    views = (try? c.decodeIfPresent([String: BookmarkView].self, forKey: .views)) ?? [:]
    view = (try? c.decodeIfPresent(BookmarkView.self, forKey: .view)) ?? d.view
    show = (try? c.decodeIfPresent([String: [ShowField]].self, forKey: .show)) ?? [:]
    coverSizes = (try? c.decodeIfPresent([String: Int].self, forKey: .coverSizes)) ?? [:]
    coverPosition =
      (try? c.decodeIfPresent(CoverPosition.self, forKey: .coverPosition)) ?? d.coverPosition
    sidebarHidden = (try? c.decodeIfPresent(Bool.self, forKey: .sidebarHidden)) ?? false
    timeFormat = (try? c.decodeIfPresent(TimeFormat.self, forKey: .timeFormat)) ?? .system
  }

  public static let coverSizeCount = 5

  /// What each view shows at first.
  public static let showDefaults: [BookmarkView: [ShowField]] = [
    .list: [.cover, .title, .note, .highlights, .tags, .info],
    .cards: [.cover, .title, .highlights, .tags, .info],
    .headlines: [.title, .highlights, .info],
    .moodboard: [.cover, .title, .info],
  ]

  /// A source's sort: its own, else the default (manual only where there's a manual order).
  public func sort(for s: Source) -> BookmarkSort {
    if let chosen = sorts[s.key], chosen != .manual || s.hasManualOrder { return chosen }
    return s.defaultSort
  }

  public func view(for s: Source) -> BookmarkView { views[s.key] ?? view }

  public mutating func setSort(_ sort: BookmarkSort, for s: Source) { sorts[s.key] = sort }
  public mutating func setView(_ v: BookmarkView, for s: Source) { views[s.key] = v }

  /// *Apply to all*: this view everywhere, the sources' own ones forgotten.
  public mutating func applyToAll(_ v: BookmarkView) {
    views = [:]
    view = v
  }

  public func shown(in v: BookmarkView) -> [ShowField] {
    show[v.rawValue] ?? Prefs.showDefaults[v] ?? []
  }

  public func shows(_ v: BookmarkView, _ f: ShowField) -> Bool { shown(in: v).contains(f) }

  public mutating func toggleShow(_ v: BookmarkView, _ f: ShowField) {
    let now = shown(in: v)
    show[v.rawValue] = now.contains(f) ? now.filter { $0 != f } : now + [f]
  }

  public func coverSize(_ v: BookmarkView) -> Int { coverSizes[v.rawValue] ?? 2 }

  public mutating func setCoverSize(_ v: BookmarkView, _ n: Int) {
    coverSizes[v.rawValue] = max(1, min(Prefs.coverSizeCount, n))
  }
}

// MARK: - Sorting

public enum Sorting {
  static func newestFirst(_ a: Bookmark, _ b: Bookmark) -> Int {
    a.createdAt < b.createdAt ? 1 : a.createdAt > b.createdAt ? -1 : 0
  }

  static func compareNames(_ a: String, _ b: String) -> Int {
    switch a.lowercased().localizedStandardCompare(b.lowercased()) {
    case .orderedAscending: -1
    case .orderedDescending: 1
    case .orderedSame: 0
    }
  }

  /// `list` in `sort`'s order. Names and sites that tie keep the newest first.
  public static func sorted(_ list: [Bookmark], by sort: BookmarkSort) -> [Bookmark] {
    switch sort {
    case .manual:
      return list.sorted { a, b in
        let ka = Manual.key(a)
        let kb = Manual.key(b)
        if ka != kb { return ka < kb }
        let n = newestFirst(a, b)
        if n != 0 { return n < 0 }
        return a.id < b.id
      }
    case .dateDesc:
      return list.sorted { newestFirst($0, $1) < 0 }
    case .dateAsc:
      return list.sorted { newestFirst($1, $0) < 0 }
    case .nameAsc, .nameDesc:
      let k = sort == .nameAsc ? 1 : -1
      return list.sorted { a, b in
        let c = k * compareNames(a.displayTitle, b.displayTitle)
        return c != 0 ? c < 0 : newestFirst(a, b) < 0
      }
    case .siteAsc, .siteDesc:
      let k = sort == .siteAsc ? 1 : -1
      return list.sorted { a, b in
        let c = k * compareNames(a.site, b.site)
        return c != 0 ? c < 0 : newestFirst(a, b) < 0
      }
    }
  }
}
