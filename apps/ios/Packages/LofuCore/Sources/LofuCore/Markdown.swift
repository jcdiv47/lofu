import Foundation

/// Turns an article's Markdown (as the server keeps it: CommonMark with GFM
/// tables, footnotes and `$…$` / `$$…$$` formulas) into HTML for the reader's
/// web view. Raw HTML in the source is shown as text, never run. Images and
/// formulas go through `resolveImage` / `formula`, so the reader serves them
/// from the device's copies.
public struct MarkdownRenderer {
  /// The URL to load an image from (the server's proxy, a kept file…), given its `src`.
  public var resolveImage: (String) -> String
  /// HTML for a formula's TeX (nil: set as text).
  public var formula: (_ tex: String, _ display: Bool) -> String?
  /// The size an image is known to have.
  public var imageSize: (String) -> (Int, Int)?

  public init(
    resolveImage: @escaping (String) -> String = { $0 },
    formula: @escaping (String, Bool) -> String? = { _, _ in nil },
    imageSize: @escaping (String) -> (Int, Int)? = { _ in nil }
  ) {
    self.resolveImage = resolveImage
    self.formula = formula
    self.imageSize = imageSize
  }

  // MARK: Blocks

  private var footnotes: [(id: String, html: String)] = []
  private var footnoteOrder: [String] = []
  private var footnoteDefs: [String: String] = [:]

  public mutating func render(_ markdown: String) -> String {
    var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    // Footnote definitions come out first: they're listed at the end, in order of reference.
    footnoteDefs = [:]
    footnoteOrder = []
    var kept: [String] = []
    var i = 0
    while i < lines.count {
      let line = lines[i]
      if let m = line.firstMatch(of: /^\[\^([^\]]+)\]:\s?(.*)$/) {
        var body = String(m.2)
        i += 1
        while i < lines.count, lines[i].hasPrefix("    ") || lines[i].hasPrefix("\t") {
          body += "\n" + lines[i].trimmingCharacters(in: .whitespaces)
          i += 1
        }
        footnoteDefs[String(m.1)] = body
        continue
      }
      kept.append(line)
      i += 1
    }
    lines = kept
    var html = blocks(lines[...])
    if !footnoteOrder.isEmpty {
      html += "<section class=\"footnotes\"><hr><ol>"
      for (n, id) in footnoteOrder.enumerated() {
        let body = inline(footnoteDefs[id] ?? "")
        html +=
          "<li id=\"fn-\(n + 1)\">\(body) <a class=\"fn-back\" href=\"#fnref-\(n + 1)\">↩︎</a></li>"
      }
      html += "</ol></section>"
    }
    return html
  }

  private static func isBlank(_ s: Substring) -> Bool { s.allSatisfy(\.isWhitespace) }
  private static func isBlank(_ s: String) -> Bool { s.allSatisfy(\.isWhitespace) }

  private static func indent(_ s: String) -> Int {
    var n = 0
    for c in s {
      if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break }
    }
    return n
  }

  private static func dropIndent(_ s: String, _ n: Int) -> String {
    var k = 0
    var idx = s.startIndex
    while idx < s.endIndex, k < n {
      if s[idx] == " " { k += 1 } else if s[idx] == "\t" { k += 4 } else { break }
      idx = s.index(after: idx)
    }
    return String(s[idx...])
  }

  private func listMarker(_ line: String) -> (ordered: Bool, start: Int, width: Int, task: Bool?)? {
    let t = line.drop(while: { $0 == " " })
    let lead = line.count - t.count
    guard lead < 4 else { return nil }
    if let m = t.firstMatch(of: /^([-*+])(\s+|$)/) {
      let rest = t[m.range.upperBound...]
      if t.hasPrefix("* * *") || t.hasPrefix("- - -") || t.allSatisfy({ "-* ".contains($0) }) && t.filter({ $0 != " " }).count >= 3 {
        return nil
      }
      let task: Bool? = rest.hasPrefix("[ ] ") ? false : rest.lowercased().hasPrefix("[x] ") ? true : nil
      return (false, 1, lead + m.0.count, task)
    }
    if let m = t.firstMatch(of: /^(\d{1,9})[.)](\s+|$)/) {
      return (true, Int(m.1) ?? 1, lead + m.0.count, nil)
    }
    return nil
  }

  private mutating func blocks(_ lines: ArraySlice<String>) -> String {
    var out = ""
    var i = lines.startIndex
    var para: [String] = []

    func flushPara(_ out: inout String, _ para: inout [String], _ r: inout MarkdownRenderer) {
      guard !para.isEmpty else { return }
      out += "<p>\(r.inline(para.joined(separator: "\n")))</p>\n"
      para = []
    }

    while i < lines.endIndex {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      if MarkdownRenderer.isBlank(line) {
        flushPara(&out, &para, &self)
        i += 1
        continue
      }
      // Fenced code.
      if let m = trimmed.firstMatch(of: /^(`{3,}|~{3,})\s*([^`\s]*)/) {
        flushPara(&out, &para, &self)
        let fence = String(m.1)
        let lang = String(m.2)
        var code: [String] = []
        i += 1
        while i < lines.endIndex,
          !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence)
        {
          code.append(lines[i])
          i += 1
        }
        i += 1
        let cls = lang.isEmpty ? "" : " class=\"language-\(MarkdownRenderer.escape(lang))\""
        out += "<pre><code\(cls)>\(MarkdownRenderer.escape(code.joined(separator: "\n")))</code></pre>\n"
        continue
      }
      // Display math.
      if trimmed.hasPrefix("$$") {
        flushPara(&out, &para, &self)
        var tex = String(trimmed.dropFirst(2))
        if tex.hasSuffix("$$"), tex.count >= 2 {
          tex = String(tex.dropLast(2))
          i += 1
        } else {
          i += 1
          while i < lines.endIndex {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
            if l.hasSuffix("$$") {
              tex += "\n" + l.dropLast(2)
              break
            }
            tex += "\n" + l
          }
        }
        let t = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        out +=
          "<div class=\"math display\">\(formula(t, true) ?? "<code class=\"tex\">\(MarkdownRenderer.escape(t))</code>")</div>\n"
        continue
      }
      // Headings.
      if let m = trimmed.firstMatch(of: /^(#{1,6})\s+(.*?)\s*#*\s*$/), para.isEmpty || true {
        flushPara(&out, &para, &self)
        let level = m.1.count
        out += "<h\(level)>\(inline(String(m.2)))</h\(level)>\n"
        i += 1
        continue
      }
      // Rules.
      if trimmed.firstMatch(of: /^([-*_])(\s*\1){2,}\s*$/) != nil {
        if trimmed.hasPrefix("-"), !para.isEmpty {
          // A setext heading's underline.
          let text = para.joined(separator: "\n")
          para = []
          out += "<h2>\(inline(text))</h2>\n"
        } else {
          flushPara(&out, &para, &self)
          out += "<hr>\n"
        }
        i += 1
        continue
      }
      if !para.isEmpty, trimmed.firstMatch(of: /^=+\s*$/) != nil {
        let text = para.joined(separator: "\n")
        para = []
        out += "<h1>\(inline(text))</h1>\n"
        i += 1
        continue
      }
      // Block quotes.
      if trimmed.hasPrefix(">") {
        flushPara(&out, &para, &self)
        var inner: [String] = []
        while i < lines.endIndex {
          let t = lines[i].trimmingCharacters(in: .whitespaces)
          if t.hasPrefix(">") {
            var s = t.dropFirst()
            if s.hasPrefix(" ") { s = s.dropFirst() }
            inner.append(String(s))
          } else if !MarkdownRenderer.isBlank(lines[i]), !inner.isEmpty,
            !MarkdownRenderer.isBlank(inner.last ?? "")
          {
            inner.append(lines[i])  // Lazy continuation.
          } else {
            break
          }
          i += 1
        }
        out += "<blockquote>\n\(blocks(inner[...]))</blockquote>\n"
        continue
      }
      // Tables.
      if line.contains("|"), i + 1 < lines.endIndex,
        lines[i + 1].trimmingCharacters(in: .whitespaces).firstMatch(
          of: /^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$/) != nil
      {
        flushPara(&out, &para, &self)
        let head = MarkdownRenderer.cells(line)
        let aligns = MarkdownRenderer.cells(lines[i + 1]).map { c -> String in
          let l = c.hasPrefix(":")
          let r = c.hasSuffix(":")
          return l && r ? "center" : r ? "right" : l ? "left" : ""
        }
        func align(_ k: Int) -> String {
          k < aligns.count && !aligns[k].isEmpty ? " style=\"text-align:\(aligns[k])\"" : ""
        }
        var t = "<div class=\"table\"><table><thead><tr>"
        for (k, c) in head.enumerated() { t += "<th\(align(k))>\(inline(c))</th>" }
        t += "</tr></thead><tbody>"
        i += 2
        while i < lines.endIndex, lines[i].contains("|"), !MarkdownRenderer.isBlank(lines[i]) {
          t += "<tr>"
          for (k, c) in MarkdownRenderer.cells(lines[i]).enumerated() {
            t += "<td\(align(k))>\(inline(c))</td>"
          }
          t += "</tr>"
          i += 1
        }
        out += t + "</tbody></table></div>\n"
        continue
      }
      // Lists.
      if let marker = listMarker(line), para.isEmpty || !marker.ordered || marker.start == 1 {
        flushPara(&out, &para, &self)
        let ordered = marker.ordered
        var items: [(lines: [String], task: Bool?)] = []
        var loose = false
        var sawBlank = false
        while i < lines.endIndex {
          let l = lines[i]
          if let m = listMarker(l), m.ordered == ordered, Self.indent(l) < marker.width {
            if sawBlank { loose = true }
            sawBlank = false
            var first = String(l.dropFirst(m.width))
            if m.task != nil { first = String(first.dropFirst(4)) }
            items.append(([first], m.task))
            i += 1
            continue
          }
          if MarkdownRenderer.isBlank(l) {
            sawBlank = true
            items[items.count - 1].lines.append("")
            i += 1
            continue
          }
          if Self.indent(l) >= 2 {
            if sawBlank { loose = true }
            sawBlank = false
            items[items.count - 1].lines.append(Self.dropIndent(l, min(marker.width, Self.indent(l))))
            i += 1
            continue
          }
          if !sawBlank, listMarker(l) == nil {
            items[items.count - 1].lines.append(l)  // Lazy continuation.
            i += 1
            continue
          }
          break
        }
        let tag = ordered ? "ol" : "ul"
        let start = ordered && marker.start != 1 ? " start=\"\(marker.start)\"" : ""
        out += "<\(tag)\(start)>"
        for item in items {
          var body = item.lines
          while body.last.map(MarkdownRenderer.isBlank) == true { body.removeLast() }
          let inner = blocks(body[...])
          let tight =
            !loose && inner.hasPrefix("<p>")
            ? inner.replacingOccurrences(of: "<p>", with: "").replacingOccurrences(
              of: "</p>\n", with: "\n")
            : inner
          let box = item.task.map { "<input type=\"checkbox\" disabled\($0 ? " checked" : "")> " } ?? ""
          out += "<li>\(box)\(tight.trimmingCharacters(in: .whitespacesAndNewlines))</li>"
        }
        out += "</\(tag)>\n"
        continue
      }
      // Indented code.
      if para.isEmpty, Self.indent(line) >= 4 {
        var code: [String] = []
        while i < lines.endIndex, Self.indent(lines[i]) >= 4 || MarkdownRenderer.isBlank(lines[i]) {
          code.append(Self.dropIndent(lines[i], 4))
          i += 1
        }
        while code.last.map(MarkdownRenderer.isBlank) == true { code.removeLast() }
        out += "<pre><code>\(MarkdownRenderer.escape(code.joined(separator: "\n")))</code></pre>\n"
        continue
      }
      // Leading blanks go; trailing ones stay (two spaces: a line break).
      para.append(String(line.drop(while: { $0 == " " || $0 == "\t" })))
      i += 1
    }
    flushPara(&out, &para, &self)
    return out
  }

  private static func cells(_ line: String) -> [String] {
    var t = line.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("|") { t.removeFirst() }
    if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
    var cells: [String] = []
    var cur = ""
    var esc = false
    var code = false
    for c in t {
      if esc {
        cur.append(c == "|" ? "|" : "\\\(c)")
        esc = false
      } else if c == "\\" {
        esc = true
      } else if c == "`" {
        code.toggle()
        cur.append(c)
      } else if c == "|", !code {
        cells.append(cur.trimmingCharacters(in: .whitespaces))
        cur = ""
      } else {
        cur.append(c)
      }
    }
    cells.append(cur.trimmingCharacters(in: .whitespaces))
    return cells
  }

  // MARK: Inlines

  public static func escape(_ s: String) -> String {
    var o = ""
    o.reserveCapacity(s.count)
    for c in s {
      switch c {
      case "&": o += "&amp;"
      case "<": o += "&lt;"
      case ">": o += "&gt;"
      case "\"": o += "&quot;"
      default: o.append(c)
      }
    }
    return o
  }

  /// Only web and mail links are followed; anything else (javascript:) is dropped.
  static func safeHref(_ url: String) -> String? {
    let u = url.trimmingCharacters(in: .whitespaces)
    if u.hasPrefix("#") { return u }
    let lower = u.lowercased()
    if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") {
      return u
    }
    return nil
  }

  private static let punct = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

  mutating func inline(_ text: String) -> String {
    let chars = Array(text)
    var out = Pieces()
    var i = 0
    /// Open emphasis delimiters: (marker, count, index in `parts`).
    var stack: [(Character, Int, Int)] = []

    func find(_ c: Character, from: Int) -> Int? {
      var k = from
      while k < chars.count {
        if chars[k] == "\\" {
          k += 2
          continue
        }
        if chars[k] == c { return k }
        k += 1
      }
      return nil
    }

    /// `[text](url "title")` starting at `at` (the `[`): the label, the URL and where it ends.
    func link(_ at: Int) -> (label: String, url: String, end: Int)? {
      var depth = 0
      var k = at
      while k < chars.count {
        if chars[k] == "\\" {
          k += 2
          continue
        }
        if chars[k] == "[" { depth += 1 }
        if chars[k] == "]" {
          depth -= 1
          if depth == 0 { break }
        }
        k += 1
      }
      guard k < chars.count, k + 1 < chars.count, chars[k + 1] == "(" else { return nil }
      let label = String(chars[(at + 1)..<k])
      var j = k + 2
      var paren = 1
      var dest = ""
      if j < chars.count, chars[j] == "<" {
        guard let close = find(">", from: j + 1) else { return nil }
        dest = String(chars[(j + 1)..<close])
        j = close + 1
        while j < chars.count, chars[j] != ")" { j += 1 }
        guard j < chars.count else { return nil }
        return (label, dest, j + 1)
      }
      while j < chars.count {
        let c = chars[j]
        if c == "\\", j + 1 < chars.count {
          dest.append(chars[j + 1])
          j += 2
          continue
        }
        if c == "(" { paren += 1 }
        if c == ")" {
          paren -= 1
          if paren == 0 { break }
        }
        dest.append(c)
        j += 1
      }
      guard j < chars.count else { return nil }
      // Drop a title.
      var url = dest.trimmingCharacters(in: .whitespaces)
      if let sp = url.firstIndex(where: { $0 == " " }) { url = String(url[..<sp]) }
      return (label, url, j + 1)
    }

    while i < chars.count {
      let c = chars[i]
      switch c {
      case "\\" where i + 1 < chars.count && MarkdownRenderer.punct.contains(chars[i + 1]):
        out += MarkdownRenderer.escape(String(chars[i + 1]))
        i += 2
      case "\\" where i + 1 < chars.count && chars[i + 1] == "\n":
        out += "<br>"
        i += 2
      case "`":
        var n = 0
        while i + n < chars.count, chars[i + n] == "`" { n += 1 }
        let fence = String(repeating: "`", count: n)
        let rest = String(chars[(i + n)...])
        if let r = rest.range(of: fence) {
          let code = String(rest[..<r.lowerBound])
          let trimmedCode =
            code.hasPrefix(" ") && code.hasSuffix(" ") && code.count > 2
            ? String(code.dropFirst().dropLast()) : code
          out += "<code>\(MarkdownRenderer.escape(trimmedCode.replacingOccurrences(of: "\n", with: " ")))</code>"
          i += n + rest.distance(from: rest.startIndex, to: r.upperBound)
        } else {
          out += fence
          i += n
        }
      case "$":
        // `$…$`: no space just inside, not a price ("$5 and $6").
        let display = i + 1 < chars.count && chars[i + 1] == "$"
        let open = display ? 2 : 1
        var k = i + open
        var found: Int?
        while k < chars.count {
          if chars[k] == "\\" {
            k += 2
            continue
          }
          if chars[k] == "$" {
            if display {
              if k + 1 < chars.count, chars[k + 1] == "$" { found = k }
            } else {
              found = k
            }
            break
          }
          if chars[k] == "\n" && !display { break }
          k += 1
        }
        if let f = found, f > i + open, !chars[i + open].isWhitespace, !chars[f - 1].isWhitespace,
          display || !(f + 1 < chars.count && chars[f + 1].isNumber)
        {
          let tex = String(chars[(i + open)..<f])
          if let html = formula(tex, display) {
            out += html
          } else {
            out += "<code class=\"tex\">\(MarkdownRenderer.escape(tex))</code>"
          }
          i = f + open
        } else {
          out += "$"
          i += 1
        }
      case "!" where i + 1 < chars.count && chars[i + 1] == "[":
        if let l = link(i + 1) {
          let src = l.url
          let alt = MarkdownRenderer.escape(l.label)
          let size = imageSize(src).map { " width=\"\($0.0)\" height=\"\($0.1)\"" } ?? ""
          out +=
            "<img src=\"\(MarkdownRenderer.escape(resolveImage(src)))\" alt=\"\(alt)\"\(size) loading=\"lazy\">"
          i = l.end
        } else {
          out += "!"
          i += 1
        }
      case "[":
        if i + 1 < chars.count, chars[i + 1] == "^", let close = find("]", from: i + 2) {
          let id = String(chars[(i + 2)..<close])
          if footnoteDefs[id] != nil {
            if !footnoteOrder.contains(id) { footnoteOrder.append(id) }
            let n = (footnoteOrder.firstIndex(of: id) ?? 0) + 1
            out += "<sup class=\"fnref\"><a id=\"fnref-\(n)\" href=\"#fn-\(n)\">\(n)</a></sup>"
            i = close + 1
            continue
          }
        }
        if let l = link(i) {
          let label = inline(l.label)
          if let href = MarkdownRenderer.safeHref(l.url) {
            out += "<a href=\"\(MarkdownRenderer.escape(href))\">\(label)</a>"
          } else {
            out += label
          }
          i = l.end
        } else {
          out += "["
          i += 1
        }
      case "<":
        if let close = find(">", from: i + 1) {
          let inner = String(chars[(i + 1)..<close])
          if inner.range(of: "^(https?://|mailto:)[^\\s<>]+$", options: [.regularExpression, .caseInsensitive]) != nil {
            out += "<a href=\"\(MarkdownRenderer.escape(inner))\">\(MarkdownRenderer.escape(inner))</a>"
            i = close + 1
            continue
          }
          if inner.lowercased() == "br" || inner.lowercased() == "br/" || inner.lowercased() == "br /" {
            out += "<br>"
            i = close + 1
            continue
          }
          if ["sup", "/sup", "sub", "/sub"].contains(inner.lowercased()) {
            out += "<\(inner.lowercased())>"
            i = close + 1
            continue
          }
        }
        out += "&lt;"
        i += 1
      case "*", "_", "~":
        var n = 0
        while i + n < chars.count, chars[i + n] == c { n += 1 }
        let before: Character = i > 0 ? chars[i - 1] : " "
        let after: Character = i + n < chars.count ? chars[i + n] : " "
        if c == "~" && n != 2 {
          out += String(repeating: "~", count: n)
          i += n
          continue
        }
        // Intraword `_` isn't emphasis (snake_case).
        let leftFlank = !after.isWhitespace && !(c == "_" && before.isLetter || c == "_" && before.isNumber)
        let rightFlank = !before.isWhitespace && !(c == "_" && (after.isLetter || after.isNumber))
        if rightFlank, let j = stack.lastIndex(where: { $0.0 == c }) {
          // Close against the nearest opener: strong, em, or both (`***`).
          let open = stack[j]
          let take = c == "~" ? 2 : min(open.1, n) >= 2 ? 2 : 1
          let tag = c == "~" ? "del" : take == 2 ? "strong" : "em"
          stack.removeSubrange(j...)
          let left = open.1 - take
          out.items[open.2] = String(repeating: c, count: left)
          out.items.insert("<\(tag)>", at: open.2 + 1)
          if left > 0 { stack.append((c, left, open.2)) }
          out.items.append("</\(tag)>")
          var remaining = n - take
          if remaining > 0, let k = stack.lastIndex(where: { $0.0 == c }), c != "~" {
            let o2 = stack[k]
            let take2 = min(o2.1, remaining) >= 2 ? 2 : 1
            let tag2 = take2 == 2 ? "strong" : "em"
            stack.removeSubrange(k...)
            out.items[o2.2] = String(repeating: c, count: o2.1 - take2)
            out.items.insert("<\(tag2)>", at: o2.2 + 1)
            out.items.append("</\(tag2)>")
            remaining -= take2
          }
          if remaining > 0 { out.items.append(String(repeating: c, count: remaining)) }
          i += n
        } else if leftFlank {
          stack.append((c, n, out.items.count))
          out.items.append(String(repeating: c, count: n))
          i += n
        } else {
          out += String(repeating: c, count: n)
          i += n
        }
      case "\n":
        if out.hasSuffix("  ") {
          out.removeLast(2)
          out += "<br>"
        } else {
          out += "\n"
        }
        i += 1
      default:
        // Bare links.
        if c == "h", chars.count - i > 8 {
          let rest = String(chars[i..<min(chars.count, i + 2048)])
          if let m = rest.firstMatch(of: /^https?:\/\/[^\s<>"]+/) {
            var url = String(m.0)
            while let l = url.last, ".,;:!?)".contains(l) { url.removeLast() }
            out += "<a href=\"\(MarkdownRenderer.escape(url))\">\(MarkdownRenderer.escape(url))</a>"
            i += url.count
            continue
          }
        }
        out += MarkdownRenderer.escape(String(c))
        i += 1
      }
    }
    return out.items.joined()
  }
}

/// The inline output: pieces, so an emphasis opener can be rewritten once it's closed.
struct Pieces {
  var items: [String] = []

  static func += (l: inout Pieces, r: String) { l.items.append(r) }

  func hasSuffix(_ s: String) -> Bool { items.last?.hasSuffix(s) ?? false }

  mutating func removeLast(_ n: Int) {
    guard var last = items.popLast() else { return }
    last.removeLast(min(n, last.count))
    items.append(last)
  }
}
