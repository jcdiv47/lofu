import Foundation

/// A W3C Web Annotation TextQuoteSelector: exact text plus a little context.
public struct TextQuote: Codable, Sendable, Hashable {
  public var quote: String
  public var prefix: String
  public var suffix: String

  public init(quote: String, prefix: String = "", suffix: String = "") {
    self.quote = quote
    self.prefix = prefix
    self.suffix = suffix
  }
}

/// Port of `packages/shared/src/anchor.ts`. Offsets are UTF-16 code units, as
/// JavaScript (and the reader's DOM) counts them, so a range found here is the
/// same range the web view finds.
public enum Anchor {
  /// Context kept on each side of a quote.
  public static let contextChars = 32

  struct Normalized {
    var text: [UInt16]
    /// For each unit of `text`, its index in the original.
    var map: [Int]
  }

  static func isSpace(_ u: UInt16) -> Bool {
    guard let s = Unicode.Scalar(u) else { return false }
    return s.properties.isWhitespace || u == 0xFEFF
  }

  /// Collapses every whitespace run to one space (and trims), remembering original indices.
  static func normalize(_ s: [UInt16]) -> Normalized {
    var text: [UInt16] = []
    var map: [Int] = []
    text.reserveCapacity(s.count)
    map.reserveCapacity(s.count)
    var pending = -1
    for (i, c) in s.enumerated() {
      if isSpace(c) {
        if pending < 0 && !text.isEmpty { pending = i }
        continue
      }
      if pending >= 0 {
        text.append(0x20)
        map.append(pending)
        pending = -1
      }
      text.append(c)
      map.append(i)
    }
    return Normalized(text: text, map: map)
  }

  static func collapse(_ s: [UInt16]) -> [UInt16] { normalize(s).text }
  static func units(_ s: String) -> [UInt16] { Array(s.utf16) }
  static func string(_ u: some Swift.Collection<UInt16>) -> String { String(decoding: Array(u), as: UTF16.self) }

  /// The selector for `text[start..<end]` (UTF-16), with up to `context` units around it.
  public static func quoteAt(_ text: String, start: Int, end: Int, context: Int = contextChars)
    -> TextQuote
  {
    let u = units(text)
    let s = max(0, min(start, u.count))
    let e = max(s, min(end, u.count))
    let quote = collapse(Array(u[s..<e]))
    let before = collapse(Array(u[max(0, s - context * 2)..<s]))
    let after = collapse(Array(u[e..<min(u.count, e + context * 2)]))
    return TextQuote(
      quote: string(quote),
      prefix: string(before.suffix(context)),
      suffix: string(after.prefix(context)))
  }

  private static func commonSuffix(_ a: ArraySlice<UInt16>, _ b: ArraySlice<UInt16>) -> Int {
    var n = 0
    var i = a.endIndex
    var j = b.endIndex
    while i > a.startIndex && j > b.startIndex {
      i -= 1
      j -= 1
      if a[i] != b[j] { break }
      n += 1
    }
    return n
  }

  private static func commonPrefix(_ a: ArraySlice<UInt16>, _ b: ArraySlice<UInt16>) -> Int {
    var n = 0
    for (x, y) in zip(a, b) {
      if x != y { break }
      n += 1
    }
    return n
  }

  private static func trimEnd(_ s: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    var e = s.endIndex
    while e > s.startIndex && isSpace(s[e - 1]) { e -= 1 }
    return s[s.startIndex..<e]
  }

  private static func trimStart(_ s: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    var b = s.startIndex
    while b < s.endIndex && isSpace(s[b]) { b += 1 }
    return s[b..<s.endIndex]
  }

  private static func indexOf(_ hay: [UInt16], _ needle: [UInt16], from: Int) -> Int? {
    guard !needle.isEmpty, needle.count <= hay.count else { return nil }
    var i = max(0, from)
    let first = needle[0]
    while i + needle.count <= hay.count {
      if hay[i] == first && hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
      i += 1
    }
    return nil
  }

  /// Finds `q` in `text`: the UTF-16 range in the original string, or nil when
  /// the quoted text no longer appears. Among repeats, the one whose
  /// surroundings best match the context wins; with no context, the first.
  public static func findQuote(_ text: String, _ q: TextQuote) -> Range<Int>? {
    let quote = collapse(units(q.quote))
    if quote.isEmpty { return nil }
    let norm = normalize(units(text))
    let prefix = collapse(units(q.prefix))
    let suffix = collapse(units(q.suffix))
    let prefixT = trimEnd(prefix[...])
    let suffixT = trimStart(suffix[...])
    let perfect = trimStart(trimEnd(prefix[...])).count + trimStart(trimEnd(suffix[...])).count

    var best = -1
    var bestScore = -1
    var at = indexOf(norm.text, quote, from: 0)
    while let a = at {
      let beforeStart = max(0, a - prefix.count - 1)
      let before = trimEnd(norm.text[beforeStart..<a])
      let afterStart = a + quote.count
      let afterEnd = min(norm.text.count, afterStart + suffix.count + 1)
      let after = trimStart(norm.text[afterStart..<afterEnd])
      let score = commonSuffix(before, prefixT) + commonPrefix(after, suffixT)
      if score > bestScore {
        best = a
        bestScore = score
        if score == perfect { break }
      }
      at = indexOf(norm.text, quote, from: a + 1)
    }
    if best < 0 { return nil }
    return norm.map[best]..<(norm.map[best + quote.count - 1] + 1)
  }

  /// `findQuote`'s range as a range of `text`'s characters.
  public static func findQuoteRange(_ text: String, _ q: TextQuote) -> Range<String.Index>? {
    guard let r = findQuote(text, q) else { return nil }
    let u = text.utf16
    let s = u.index(u.startIndex, offsetBy: r.lowerBound)
    let e = u.index(u.startIndex, offsetBy: r.upperBound)
    guard let a = s.samePosition(in: text), let b = e.samePosition(in: text) else { return nil }
    return a..<b
  }
}
