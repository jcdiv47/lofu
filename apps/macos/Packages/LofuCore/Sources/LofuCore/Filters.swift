import Foundation

/// The library's *Filter* (apps/reader/lib/filters.ts): what narrows a list
/// within the source open. Kept while the window is open, not on the device.
public enum FilterToggle: String, CaseIterable, Sendable, Hashable, Codable {
  case unread, favorite, highlights, note, notag

  public var label: String {
    switch self {
    case .unread: "Unread"
    case .favorite: "Favorites"
    case .highlights: "With highlights"
    case .note: "With a note"
    case .notag: "Without tags"
    }
  }

  public var symbol: String {
    switch self {
    case .unread: "circle"
    case .favorite: "star"
    case .highlights: "highlighter"
    case .note: "note.text"
    case .notag: "number"
    }
  }
}

public struct ListFilter: Equatable, Sendable, Hashable {
  /// Each one narrows further (and), in the order they were picked.
  public var toggles: [FilterToggle]
  public var type: BookmarkType?

  public init(toggles: [FilterToggle] = [], type: BookmarkType? = nil) {
    self.toggles = toggles
    self.type = type
  }

  public static let none = ListFilter()

  public var isFiltered: Bool { !toggles.isEmpty || type != nil }

  public func meets(_ b: Bookmark, highlightCount: (String) -> Int) -> Bool {
    if let type, b.type != type { return false }
    for t in toggles {
      let ok: Bool =
        switch t {
        case .unread: b.isUnread
        case .favorite: b.favorite
        case .highlights: highlightCount(b.id) > 0
        case .note: !(b.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        case .notag: b.tags.isEmpty
        }
      if !ok { return false }
    }
    return true
  }

  public func apply(_ list: [Bookmark], highlightCount: (String) -> Int) -> [Bookmark] {
    isFiltered ? list.filter { meets($0, highlightCount: highlightCount) } : list
  }

  public func toggled(_ t: FilterToggle) -> ListFilter {
    var f = self
    if let i = f.toggles.firstIndex(of: t) { f.toggles.remove(at: i) } else { f.toggles.append(t) }
    return f
  }

  /// The conditions the server's search understands (all but *Unread*), to add to a query.
  public var searchTerms: String {
    var parts: [String] = []
    if let type { parts.append("type:\(type.rawValue)") }
    for t in toggles where t != .unread { parts.append("\(t.rawValue):true") }
    return parts.joined(separator: " ")
  }

  public struct Part: Hashable, Sendable {
    public var key: String
    public var label: String
  }

  /// What each part of a filter is called, in order: its chips.
  public var parts: [Part] {
    var out: [Part] = []
    if let type { out.append(Part(key: "type", label: type.title)) }
    for c in FilterToggle.allCases where toggles.contains(c) {
      out.append(Part(key: c.rawValue, label: c.label))
    }
    return out
  }

  /// The filter without one of its parts (a chip's ✕).
  public func without(_ key: String) -> ListFilter {
    var f = self
    if key == "type" { f.type = nil } else { f.toggles.removeAll { $0.rawValue == key } }
    return f
  }

  /// The toggles a source offers: none that every bookmark of it meets already.
  public static func toggles(for s: Source) -> [FilterToggle] {
    FilterToggle.allCases.filter { t in
      !(t == .favorite && s == .favorites) && !(t == .highlights && s == .highlights)
    }
  }

  public static func offersType(_ s: Source) -> Bool {
    if case .type = s { return false }
    return true
  }

  /// How many of `list` each choice would leave, within what the rest of the filter leaves.
  public func counts(_ list: [Bookmark], highlightCount: (String) -> Int)
    -> (toggles: [FilterToggle: Int], types: [BookmarkType: Int])
  {
    var toggles: [FilterToggle: Int] = [:]
    for t in FilterToggle.allCases {
      var with = self
      with.toggles = with.toggles.filter { $0 != t } + [t]
      toggles[t] = list.reduce(0) { $0 + (with.meets($1, highlightCount: highlightCount) ? 1 : 0) }
    }
    var types: [BookmarkType: Int] = [:]
    var rest = self
    rest.type = nil
    for b in list where rest.meets(b, highlightCount: highlightCount) {
      types[b.type, default: 0] += 1
    }
    return (toggles, types)
  }
}
