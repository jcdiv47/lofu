import Foundation

/// How the library is arranged on this device (port of apps/reader/lib/prefs.ts).
public enum CollectionSort: String, Codable, CaseIterable, Sendable {
  case manual, name, count
}

public enum TagSort: String, Codable, CaseIterable, Sendable {
  case count, name
}

public enum HomeSection: String, Codable, CaseIterable, Sendable {
  case collections, filters, tags
}

/// The order of a source's bookmarks, as Raindrop's *Sort by*.
public enum BookmarkSort: String, Codable, CaseIterable, Sendable {
  case manual
  case dateDesc = "date-desc"
  case dateAsc = "date-asc"
  case nameAsc = "name-asc"
  case nameDesc = "name-desc"
  case siteAsc = "site-asc"
  case siteDesc = "site-desc"

  public var title: String {
    switch self {
    case .manual: "Manual (Drag'n'drop)"
    case .dateDesc: "By date ↓"
    case .dateAsc: "By date ↑"
    case .nameAsc: "By name (A-Z)"
    case .nameDesc: "By name (Z-A)"
    case .siteAsc: "Sites (A-Z)"
    case .siteDesc: "Sites (Z-A)"
    }
  }
}

/// How a source's bookmarks are laid out, as Raindrop's *View*.
public enum BookmarkView: String, Codable, CaseIterable, Sendable {
  case list, cards, headlines, moodboard

  public var title: String {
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

  /// The views whose covers have a size.
  public var isSized: Bool { self == .cards || self == .moodboard }
}

/// What a view shows of each bookmark, as Raindrop's *Show in …*.
public enum ShowField: String, Codable, CaseIterable, Sendable {
  case cover, title, note, description, highlights, tags, info

  public var title: String {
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

public enum CoverPosition: String, Codable, CaseIterable, Sendable { case left, right }

/// Where a tap opens a bookmark: the saved text, the page in the app, or the system's browser.
public enum OpenIn: String, Codable, CaseIterable, Sendable {
  case reader, app, browser

  public var title: String {
    switch self {
    case .reader: "Reader"
    case .app: "Original page in lofu"
    case .browser: "Browser"
    }
  }
}

public enum TimeFormat: String, Codable, CaseIterable, Sendable {
  case system
  case h12 = "12h"
  case h24 = "24h"

  public var title: String {
    switch self {
    case .system: "System"
    case .h12: "12-hour"
    case .h24: "24-hour"
    }
  }
}

/// Which articles are kept on the device ahead of being opened.
public enum KeepMode: String, Codable, CaseIterable, Sendable {
  case recent, unread, all, opened

  /// How many unread articles `.recent` keeps.
  public static let ahead = 80

  public var title: String {
    switch self {
    case .recent: "The newest \(KeepMode.ahead) unread"
    case .unread: "Everything unread"
    case .all: "Everything"
    case .opened: "Only what I open"
    }
  }
}

public struct Prefs: Codable, Sendable, Equatable {
  public var collectionSort: CollectionSort = .manual
  public var tagSort: TagSort = .count
  public var collapsed: [HomeSection] = []
  public var openIn: OpenIn = .reader
  /// Each source's sort and view, by `Source.key`.
  public var sorts: [String: BookmarkSort] = [:]
  public var views: [String: BookmarkView] = [:]
  /// The view of sources without their own: what *Apply to all* sets.
  public var view: BookmarkView
  public var show: [String: [ShowField]] = [:]
  public var coverSizes: [String: Int] = [:]
  public var coverPosition: CoverPosition = .right
  public var timeFormat: TimeFormat = .system
  public var keepMode: KeepMode = .recent
  /// Phones start in the list; wide windows in cards.
  public var isPhone: Bool

  public init(isPhone: Bool = true) {
    self.isPhone = isPhone
    view = isPhone ? .list : .cards
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    isPhone = try c.decodeIfPresent(Bool.self, forKey: .isPhone) ?? true
    view = try c.decodeIfPresent(BookmarkView.self, forKey: .view) ?? (isPhone ? .list : .cards)
    collectionSort = try c.decodeIfPresent(CollectionSort.self, forKey: .collectionSort) ?? .manual
    tagSort = try c.decodeIfPresent(TagSort.self, forKey: .tagSort) ?? .count
    collapsed = try c.decodeIfPresent([HomeSection].self, forKey: .collapsed) ?? []
    openIn = try c.decodeIfPresent(OpenIn.self, forKey: .openIn) ?? .reader
    sorts = try c.decodeIfPresent([String: BookmarkSort].self, forKey: .sorts) ?? [:]
    views = try c.decodeIfPresent([String: BookmarkView].self, forKey: .views) ?? [:]
    show = try c.decodeIfPresent([String: [ShowField]].self, forKey: .show) ?? [:]
    coverSizes = try c.decodeIfPresent([String: Int].self, forKey: .coverSizes) ?? [:]
    coverPosition = try c.decodeIfPresent(CoverPosition.self, forKey: .coverPosition) ?? .right
    timeFormat = try c.decodeIfPresent(TimeFormat.self, forKey: .timeFormat) ?? .system
    keepMode = try c.decodeIfPresent(KeepMode.self, forKey: .keepMode) ?? .recent
  }

  public func isCollapsed(_ s: HomeSection) -> Bool { collapsed.contains(s) }

  public mutating func toggle(_ s: HomeSection) {
    if let i = collapsed.firstIndex(of: s) { collapsed.remove(at: i) } else { collapsed.append(s) }
  }

  public static func defaultSort(_ s: Source) -> BookmarkSort { s.hasManualOrder ? .manual : .dateDesc }

  public func sort(for s: Source) -> BookmarkSort {
    if let chosen = sorts[s.key], chosen != .manual || s.hasManualOrder { return chosen }
    return Prefs.defaultSort(s)
  }

  public func view(for s: Source) -> BookmarkView { views[s.key] ?? view }

  public mutating func setSort(_ sort: BookmarkSort, for s: Source) { sorts[s.key] = sort }
  public mutating func setView(_ v: BookmarkView, for s: Source) { views[s.key] = v }

  /// *Apply to all*: this view everywhere, the sources' own forgotten.
  public mutating func applyToAll(_ v: BookmarkView) {
    views = [:]
    view = v
  }

  static let showDefaults: [BookmarkView: [ShowField]] = [
    .list: [.cover, .title, .note, .highlights, .tags, .info],
    .cards: [.cover, .title, .highlights, .info],
    .headlines: [.title, .highlights, .info],
    .moodboard: [.cover, .title, .info],
  ]
  /// The phone's list starts as its rows always were: the excerpt, no note or tags.
  static let phoneList: [ShowField] = [.cover, .title, .description, .highlights, .info]

  public func shown(in v: BookmarkView) -> [ShowField] {
    show[v.rawValue] ?? (v == .list && isPhone ? Prefs.phoneList : Prefs.showDefaults[v] ?? [])
  }

  public func shows(_ v: BookmarkView, _ f: ShowField) -> Bool { shown(in: v).contains(f) }

  public mutating func toggleShow(_ v: BookmarkView, _ f: ShowField) {
    var now = shown(in: v)
    if let i = now.firstIndex(of: f) { now.remove(at: i) } else { now.append(f) }
    show[v.rawValue] = now
  }

  public static let coverSizeCount = 5
  public func coverSize(_ v: BookmarkView) -> Int { coverSizes[v.rawValue] ?? 2 }
  public mutating func setCoverSize(_ v: BookmarkView, _ n: Int) {
    coverSizes[v.rawValue] = max(1, min(Prefs.coverSizeCount, n))
  }
}

/// Persists `Prefs` in `UserDefaults` as JSON.
public struct PrefsStore: Sendable {
  public let key: String
  nonisolated(unsafe) let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard, key: String = "prefs.v1") {
    self.defaults = defaults
    self.key = key
  }

  public func load(isPhone: Bool) -> Prefs {
    guard let data = defaults.data(forKey: key),
      var p = try? JSONDecoder().decode(Prefs.self, from: data)
    else { return Prefs(isPhone: isPhone) }
    p.isPhone = isPhone
    return p
  }

  public func save(_ p: Prefs) {
    if let data = try? JSONEncoder().encode(p) { defaults.set(data, forKey: key) }
  }
}

// MARK: Sorting

public enum Arrange {
  /// A bookmark's place in the manual order (servers before it sent none: minus the save time).
  public static func manualKey(_ b: Bookmark) -> Double {
    b.sort ?? -(b.created.timeIntervalSince1970 * 1000).rounded()
  }

  static func newestFirst(_ a: Bookmark, _ b: Bookmark) -> Int {
    a.createdAt < b.createdAt ? 1 : a.createdAt > b.createdAt ? -1 : 0
  }

  static func compare(_ a: String, _ b: String) -> Int {
    switch a.lowercased().localizedStandardCompare(b.lowercased()) {
    case .orderedAscending: -1
    case .orderedDescending: 1
    case .orderedSame: 0
    }
  }

  /// `list` in `sort`'s order. Names and sites that tie keep the newest first.
  public static func sorted(_ list: [Bookmark], by sort: BookmarkSort) -> [Bookmark] {
    func by(_ cmp: (Bookmark, Bookmark) -> Int) -> [Bookmark] {
      list.sorted { cmp($0, $1) < 0 }
    }
    switch sort {
    case .manual:
      return by { a, b in
        let ka = manualKey(a)
        let kb = manualKey(b)
        if ka != kb { return ka < kb ? -1 : 1 }
        let n = newestFirst(a, b)
        if n != 0 { return n }
        return a.id < b.id ? -1 : 1
      }
    case .dateDesc: return by(newestFirst)
    case .dateAsc: return by { newestFirst($1, $0) }
    case .nameAsc, .nameDesc:
      let k = sort == .nameAsc ? 1 : -1
      return by { a, b in
        let c = k * compare(a.displayTitle, b.displayTitle)
        return c != 0 ? c : newestFirst(a, b)
      }
    case .siteAsc, .siteDesc:
      let k = sort == .siteAsc ? 1 : -1
      return by { a, b in
        let c = k * compare(a.site, b.site)
        return c != 0 ? c : newestFirst(a, b)
      }
    }
  }

  /// Where a bookmark dropped between `prev` and `next` goes: their midpoint,
  /// or a step past the end. Nil when they're too close for a number between.
  public static func slotBetween(_ prev: Bookmark?, _ next: Bookmark?) -> Double? {
    switch (prev, next) {
    case (nil, nil): return nil
    case (nil, let n?): return manualKey(n) - 1024
    case (let p?, nil): return manualKey(p) + 1024
    case (let p?, let n?):
      let a = manualKey(p)
      let b = manualKey(n)
      let mid = a + (b - a) / 2
      return mid > a && mid < b ? mid : nil
    }
  }

  /// The least room between two places, below which a stretch is spaced out again.
  static let room = 1e-3

  /// The new places a drop of `b` at `index` of `order` (its source's manual
  /// order, without it) gives: those that change (apps/reader/lib/manual.ts).
  public static func placesFor(_ b: Bookmark, in order: [Bookmark], at index: Int) -> [(
    id: String, sort: Double
  )] {
    let at = max(0, min(order.count, index))
    if let sort = slotBetween(at > 0 ? order[at - 1] : nil, at < order.count ? order[at] : nil) {
      return sort == manualKey(b) ? [] : [(b.id, sort)]
    }
    var list = order
    list.insert(b, at: at)
    let keys = list.map(manualKey)
    var lo = at
    var hi = at
    func fits() -> Bool {
      guard lo > 0, hi < list.count - 1 else { return true }
      return (keys[hi + 1] - keys[lo - 1]) / Double(hi - lo + 2) > room
    }
    while !fits() {
      if lo > 0 { lo -= 1 }
      if !fits() && hi < list.count - 1 { hi += 1 }
    }
    let below: Double? = lo > 0 ? keys[lo - 1] : nil
    let above: Double? = hi < list.count - 1 ? keys[hi + 1] : nil
    let n = Double(hi - lo + 1)
    let step: Double = {
      if let below, let above { return (above - below) / (n + 1) }
      return 1024
    }()
    let first: Double = {
      if let below { return below + step }
      if let above { return above - n * step }
      return 0
    }()
    var out: [(id: String, sort: Double)] = []
    for k in 0...(hi - lo) {
      let x = list[lo + k]
      let s = first + Double(k) * step
      if manualKey(x) != s { out.append((x.id, s)) }
    }
    return out
  }
}
