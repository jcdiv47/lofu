import Foundation

/// Port of `packages/shared/src/query.ts`: the search box's little language.
/// The server understands it; the app uses it to search offline and to count
/// what the conditions would leave.
public enum Query {
  public struct DateSpec: Equatable, Sendable {
    public enum Op: String, Sendable { case eq = "=", lt = "<", gt = ">" }
    public var op: Op
    public var year: Int
    public var month: Int?
    public var day: Int?
  }

  public enum Condition: Equatable, Sendable {
    case tag(String)
    case type(BookmarkType)
    case notag, note, highlights, favorite
    case created(DateSpec)
    case info(String)
    case link(String)
  }

  public struct Term: Equatable, Sendable {
    public var condition: Condition
    public var not: Bool
  }

  public struct Parsed: Equatable, Sendable {
    /// The words to search for, as typed.
    public var text: String
    public var terms: [Term]
  }

  /// Splits at spaces outside quotes. An unclosed quote runs to the end.
  public static func tokenize(_ q: String) -> [String] {
    var out: [String] = []
    var cur = ""
    var quoted = false
    for ch in q {
      if ch.isWhitespace && !quoted {
        if !cur.isEmpty { out.append(cur) }
        cur = ""
        continue
      }
      if ch == "\"" { quoted.toggle() }
      cur.append(ch)
    }
    if !cur.isEmpty { out.append(cur) }
    return out
  }

  static func unquote(_ s: String) -> String {
    var t = Substring(s)
    if t.hasPrefix("\"") {
      t = t.dropFirst()
      if t.hasSuffix("\"") && s.count > 1 { t = t.dropLast() }
    }
    return t.trimmingCharacters(in: .whitespaces)
  }

  public static func parseDate(_ raw: String) -> DateSpec? {
    let s = raw.trimmingCharacters(in: .whitespaces)
    guard
      let m = s.wholeMatch(of: /([<>]?)(\d{4})(?:-(\d{1,2})(?:-(\d{1,2}))?)?/)
    else { return nil }
    let year = Int(m.2)!
    let month = m.3.flatMap { Int($0) }
    let day = m.4.flatMap { Int($0) }
    if let month, !(1...12).contains(month) { return nil }
    if let day, !(1...31).contains(day) { return nil }
    return DateSpec(op: DateSpec.Op(rawValue: String(m.1)) ?? .eq, year: year, month: month, day: day)
  }

  static let keys = ["type", "notag", "note", "highlights", "favorite", "created", "info", "link"]

  public static func parseCondition(_ raw: String) -> Term? {
    let not = raw.hasPrefix("-") && raw.count > 1
    let body = not ? String(raw.dropFirst()) : raw
    if body.hasPrefix("#") {
      let tag = unquote(String(body.dropFirst())).lowercased()
      return tag.isEmpty ? nil : Term(condition: .tag(tag), not: not)
    }
    guard let colon = body.firstIndex(of: ":"), colon > body.startIndex else { return nil }
    let key = body[..<colon].lowercased()
    let value = unquote(String(body[body.index(after: colon)...]))
    switch key {
    case "type":
      return BookmarkType(rawValue: value.lowercased()).map { Term(condition: .type($0), not: not) }
    case "notag", "note", "highlights", "favorite":
      let v = value.lowercased()
      guard v == "true" || v == "false" else { return nil }
      let c: Condition =
        key == "notag" ? .notag : key == "note" ? .note : key == "highlights" ? .highlights : .favorite
      return Term(condition: c, not: v == "true" ? not : !not)
    case "created":
      return parseDate(value).map { Term(condition: .created($0), not: not) }
    case "info":
      return value.isEmpty ? nil : Term(condition: .info(value), not: not)
    case "link":
      return value.isEmpty ? nil : Term(condition: .link(value), not: not)
    default:
      return nil
    }
  }

  /// Whether a token is a condition being typed that narrows nothing yet.
  public static func pending(_ raw: String) -> Bool {
    let body = raw.hasPrefix("-") ? String(raw.dropFirst()) : raw
    if body == "#" || body == "#\"" { return true }
    guard let colon = body.firstIndex(of: ":"), colon > body.startIndex else { return false }
    return keys.contains(body[..<colon].lowercased()) && parseCondition(raw) == nil
  }

  public static func parse(_ q: String) -> Parsed {
    var words: [String] = []
    var terms: [Term] = []
    for raw in tokenize(q) {
      if let t = parseCondition(raw) {
        terms.append(t)
      } else if !pending(raw) && raw != "-" {
        words.append(raw)
      }
    }
    return Parsed(text: words.joined(separator: " "), terms: terms)
  }

  public static func hasQuery(_ q: String) -> Bool {
    let p = parse(q)
    return !p.text.isEmpty || !p.terms.isEmpty
  }

  /// The milliseconds a date covers, `[from, to)`, `offsetMinutes` east of UTC.
  public static func dateRange(_ d: DateSpec, offsetMinutes: Int = 0) -> (from: Double?, to: Double?) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    func utc(_ y: Int, _ m: Int, _ day: Int) -> Double {
      let date = cal.date(from: DateComponents(year: y, month: m, day: day))!
      return date.timeIntervalSince1970 * 1000
    }
    let shift = Double(offsetMinutes) * 60_000
    let start = utc(d.year, d.month ?? 1, d.day ?? 1) - shift
    let end: Double
    if let day = d.day {
      end = utc(d.year, d.month ?? 1, day + 1) - shift
    } else if let month = d.month {
      end = utc(d.year, month + 1, 1) - shift
    } else {
      end = utc(d.year + 1, 1, 1) - shift
    }
    switch d.op {
    case .lt: return (nil, start)
    case .gt: return (end, nil)
    case .eq: return (start, end)
    }
  }

  static func contains(_ hay: String?, _ needle: String) -> Bool {
    guard let hay else { return false }
    return hay.lowercased().contains(needle.lowercased())
  }

  /// Whether a bookmark meets a condition, as the server's filter decides it.
  public static func matches(
    _ b: Bookmark, _ t: Term, highlights: Int, offsetMinutes: Int = 0
  ) -> Bool {
    let hit: Bool
    switch t.condition {
    case .tag(let tag): hit = b.tags.contains(tag)
    case .type(let type): hit = b.type == type
    case .notag: hit = b.tags.isEmpty
    case .note: hit = !(b.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    case .highlights: hit = highlights > 0
    case .favorite: hit = b.favorite
    case .created(let d):
      let r = dateRange(d, offsetMinutes: offsetMinutes)
      let ms = b.createdDate.timeIntervalSince1970 * 1000
      hit = (r.from.map { ms >= $0 } ?? true) && (r.to.map { ms < $0 } ?? true)
    case .info(let s): hit = contains(b.title, s) || contains(b.excerpt, s)
    case .link(let s): hit = contains(b.url, s)
    }
    return t.not ? !hit : hit
  }

  /// Minutes east of UTC, for the server's `created:` days.
  public static var tzOffset: Int { TimeZone.current.secondsFromGMT() / 60 }
}
