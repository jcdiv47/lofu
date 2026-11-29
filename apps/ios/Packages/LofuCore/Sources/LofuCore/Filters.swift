import Foundation

/// The list's *Filter* (port of apps/reader/lib/filters.ts): what narrows the
/// list open. Kept while the page is open, not on the device.
public enum FilterToggle: String, CaseIterable, Codable, Sendable {
  case unread, favorite, highlights, note, notag

  public var title: String {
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

public struct ListFilter: Equatable, Sendable {
  /// Each one narrows further.
  public var toggles: [FilterToggle] = []
  /// One kind of page, or any.
  public var type: BookmarkType?

  public init(toggles: [FilterToggle] = [], type: BookmarkType? = nil) {
    self.toggles = toggles
    self.type = type
  }

  public static let none = ListFilter()

  public var isFiltered: Bool { !toggles.isEmpty || type != nil }

  /// The toggles a source offers: none every bookmark of it meets already.
  public static func toggles(for s: Source) -> [FilterToggle] {
    FilterToggle.allCases.filter {
      !($0 == .favorite && s == .favorites) && !($0 == .highlights && s == .highlights)
    }
  }

  /// A source of one kind of page has no type to pick.
  public static func offersType(_ s: Source) -> Bool {
    if case .type = s { return false }
    return true
  }

  public func meets(_ b: Bookmark, highlightCount: (String) -> Int) -> Bool {
    if let type, b.type != type { return false }
    return toggles.allSatisfy { t in
      switch t {
      case .unread: b.isUnread
      case .favorite: b.favorite
      case .highlights: highlightCount(b.id) > 0
      case .note: !(b.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      case .notag: b.tags.isEmpty
      }
    }
  }

  public func apply(_ list: [Bookmark], highlightCount: (String) -> Int) -> [Bookmark] {
    isFiltered ? list.filter { meets($0, highlightCount: highlightCount) } : list
  }

  /// The conditions the server's search understands (all but *Unread*).
  public var searchTerms: String {
    var parts: [String] = []
    if let type { parts.append("type:\(type.rawValue)") }
    for t in toggles where t != .unread { parts.append("\(t.rawValue):true") }
    return parts.joined(separator: " ")
  }

  public func toggled(_ t: FilterToggle) -> ListFilter {
    var f = self
    if let i = f.toggles.firstIndex(of: t) { f.toggles.remove(at: i) } else { f.toggles.append(t) }
    return f
  }

  /// Its chips: a key and a label each, in order.
  public var parts: [(key: String, label: String)] {
    var out: [(String, String)] = []
    if let type { out.append(("type", type.title)) }
    for t in FilterToggle.allCases where toggles.contains(t) { out.append((t.rawValue, t.title)) }
    return out
  }

  /// Without one of its parts (a chip's ✕).
  public func without(_ key: String) -> ListFilter {
    var f = self
    if key == "type" { f.type = nil } else { f.toggles.removeAll { $0.rawValue == key } }
    return f
  }

  /// How many of `list` each choice would leave, within what the rest of the filter leaves.
  public func counts(_ list: [Bookmark], highlightCount: (String) -> Int) -> (
    toggles: [FilterToggle: Int], types: [BookmarkType: Int]
  ) {
    var toggles: [FilterToggle: Int] = [:]
    for t in FilterToggle.allCases {
      var with = self
      with.toggles = self.toggles.filter { $0 != t } + [t]
      toggles[t] = list.filter { with.meets($0, highlightCount: highlightCount) }.count
    }
    var rest = self
    rest.type = nil
    var types: [BookmarkType: Int] = [:]
    for b in list where rest.meets(b, highlightCount: highlightCount) { types[b.type, default: 0] += 1 }
    return (toggles, types)
  }
}

// MARK: Formatting

public enum Format {
  /// "3:43 PM" (or "15:43") on `clock`.
  public static func timeOfDay(_ d: Date, clock: TimeFormat = .system, calendar: Calendar = .current)
    -> String
  {
    let h = calendar.component(.hour, from: d)
    let m = String(format: "%02d", calendar.component(.minute, from: d))
    switch clock {
    case .system:
      let f = DateFormatter()
      f.timeStyle = .short
      f.dateStyle = .none
      return f.string(from: d)
    case .h24: return String(format: "%02d", h) + ":\(m)"
    case .h12: return "\(h % 12 == 0 ? 12 : h % 12):\(m) \(h < 12 ? "AM" : "PM")"
    }
  }

  /// A time today, "Nov 4" this year, "Nov 4, 2024" before.
  public static func shortDate(
    _ iso: String, now: Date = Date(), clock: TimeFormat = .system, calendar: Calendar = .current
  ) -> String {
    guard let d = ISODate.parse(iso) else { return "" }
    if calendar.isDate(d, inSameDayAs: now) { return timeOfDay(d, clock: clock, calendar: calendar) }
    let f = DateFormatter()
    f.calendar = calendar
    f.setLocalizedDateFormatFromTemplate(
      calendar.component(.year, from: d) == calendar.component(.year, from: now) ? "MMMd" : "yMMMd")
    return f.string(from: d)
  }

  /// Minutes to read at ~230 words a minute.
  public static func readingTime(_ words: Int?) -> String {
    guard let words, words > 0 else { return "" }
    return "\(max(1, Int((Double(words) / 230).rounded()))) min"
  }

  /// Search snippets come with `<mark>` around hits: runs of text, marked or not.
  public static func markRuns(_ snippet: String) -> [(text: String, hit: Bool)] {
    var runs: [(String, Bool)] = []
    var rest = Substring(snippet)
    while let open = rest.range(of: "<mark>") {
      if open.lowerBound > rest.startIndex { runs.append((String(rest[..<open.lowerBound]), false)) }
      let after = rest[open.upperBound...]
      if let close = after.range(of: "</mark>") {
        runs.append((String(after[..<close.lowerBound]), true))
        rest = after[close.upperBound...]
      } else {
        runs.append((String(after), true))
        rest = ""
      }
    }
    if !rest.isEmpty { runs.append((String(rest), false)) }
    return runs.map { (decodeEntities($0.0), $0.1) }
  }

  static func decodeEntities(_ s: String) -> String {
    s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&amp;", with: "&")
  }

  /// Excerpts saved before the server cleaned them can hold Markdown links and escapes.
  public static func plainExcerpt(_ s: String?) -> String? {
    guard var s, !s.isEmpty else { return s }
    s = s.replacingOccurrences(
      of: #"!\[(?:\\.|[^\]\\])*]\([^)]*\)"#, with: " ", options: .regularExpression)
    s = s.replacingOccurrences(
      of: #"\[((?:\\.|[^\]\\])*)]\([^)]*\)"#, with: "$1", options: .regularExpression)
    s = s.replacingOccurrences(
      of: #"\\([\\`*_{}\[\]()#+\-.!|<>])"#, with: "$1", options: .regularExpression)
    s = s.replacingOccurrences(of: #"\[\^[^\]]+\]"#, with: "", options: .regularExpression)
    s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// "1.2 MB".
  public static func bytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
  }
}
