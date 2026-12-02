import Foundation

/// A W3C Web Annotation TextQuoteSelector: the quoted text and a little
/// context on each side.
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

/// Port of packages/shared/src/anchor.ts. Offsets are UTF-16 code units, as
/// JavaScript's (and the reader's DOM's) are, so the same numbers mean the
/// same place on the server, in the extension and in the reader.
public enum Anchor {
  /// Context kept on each side of a quote.
  public static let contextChars = 32

  /// JavaScript's `\s`.
  static func isSpace(_ c: UInt16) -> Bool {
    switch c {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
      0xFEFF:
      true
    default: false
    }
  }

  struct Normalized {
    var text: [UInt16]
    /// For each unit of `text`, its index in the original.
    var map: [Int]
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

  private static func str(_ u: [UInt16]) -> String { String(decoding: u, as: UTF16.self) }
  private static func units(_ s: String) -> [UInt16] { Array(s.utf16) }

  /// The selector for UTF-16 range `start..<end` of `text`, with up to `context` units around it.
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
      quote: str(quote),
      prefix: str(Array(before.suffix(context))),
      suffix: str(Array(after.prefix(context))))
  }

  private static func commonSuffix(_ a: ArraySlice<UInt16>, _ b: [UInt16]) -> Int {
    var n = 0
    var i = a.endIndex - 1
    var j = b.count - 1
    while n < a.count && n < b.count && a[i] == b[j] {
      n += 1
      i -= 1
      j -= 1
    }
    return n
  }

  private static func commonPrefix(_ a: ArraySlice<UInt16>, _ b: [UInt16]) -> Int {
    var n = 0
    var i = a.startIndex
    while n < a.count && n < b.count && a[i] == b[n] {
      n += 1
      i += 1
    }
    return n
  }

  private static func trimEnd(_ s: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    var s = s
    while let l = s.last, isSpace(l) { s = s.dropLast() }
    return s
  }

  private static func trimStart(_ s: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    var s = s
    while let f = s.first, isSpace(f) { s = s.dropFirst() }
    return s
  }

  private static func indexOf(_ hay: [UInt16], _ needle: [UInt16], from: Int) -> Int? {
    guard !needle.isEmpty, hay.count >= needle.count, from <= hay.count - needle.count else {
      return nil
    }
    let first = needle[0]
    var i = from
    let last = hay.count - needle.count
    while i <= last {
      if hay[i] == first {
        var k = 1
        while k < needle.count && hay[i + k] == needle[k] { k += 1 }
        if k == needle.count { return i }
      }
      i += 1
    }
    return nil
  }

  /// Finds `q` in `text`: the UTF-16 range in the original string, or nil when
  /// the quoted text no longer appears. Among repeats, the one whose
  /// surroundings best match the prefix and suffix wins; with no context, the first.
  public static func findQuote(_ text: String, _ q: TextQuote) -> Range<Int>? {
    let quote = collapse(units(q.quote))
    if quote.isEmpty { return nil }
    let norm = normalize(units(text))
    let prefix = collapse(units(q.prefix))
    let suffix = collapse(units(q.suffix))
    let prefixT = Array(trimEnd(prefix[...]))
    let suffixT = Array(trimStart(suffix[...]))
    let perfect = prefixT.count + suffixT.count  // `prefix.trim()`: collapsed, so ends only

    var best = -1
    var bestScore = -1
    var at = indexOf(norm.text, quote, from: 0)
    while let a = at {
      let before = trimEnd(norm.text[max(0, a - prefix.count - 1)..<a])
      let afterStart = a + quote.count
      let after = trimStart(
        norm.text[afterStart..<min(norm.text.count, afterStart + suffix.count + 1)])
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
}
