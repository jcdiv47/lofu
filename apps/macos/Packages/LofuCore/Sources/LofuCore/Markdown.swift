import Foundation

/// Markdown (as the server's extraction writes it: CommonMark plus GFM
/// tables, footnotes, strikethrough, `$`/`$$` math and the raw HTML Defuddle
/// keeps) to HTML for the reader's web view. Not a full CommonMark
/// implementation, but it covers what lofu's extraction produces, and it is
/// safe: raw HTML is sanitized (no scripts, frames, handlers or `javascript:`).
public struct MarkdownRenderer {
  public struct Image: Sendable, Equatable {
    public var src: String
    public var width: Int?
    public var height: Int?
    public init(src: String, width: Int? = nil, height: Int? = nil) {
      self.src = src
      self.width = width
      self.height = height
    }
  }

  public struct Formula: Sendable, Equatable {
    /// One picture per ink: light and dark.
    public var light: String
    public var dark: String
    public var width: Int
    public var height: Int
    public var depth: Int
    public init(light: String, dark: String, width: Int, height: Int, depth: Int) {
      self.light = light
      self.dark = dark
      self.width = width
      self.height = height
      self.depth = depth
    }
  }

  /// Where an image of the Markdown loads from (and its size), by its URL as written.
  public var image: (String) -> Image?
  /// A formula's pictures by its TeX and whether it's on a line of its own.
  public var formula: (String, Bool) -> Formula?

  public init(
    image: @escaping (String) -> Image? = { _ in nil },
    formula: @escaping (String, Bool) -> Formula? = { _, _ in nil }
  ) {
    self.image = image
    self.formula = formula
  }

  // MARK: Entry

  public func render(_ markdown: String) -> String {
    var footnotes: [(id: String, text: String)] = []
    var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    // Footnote definitions go to the end.
    var kept: [String] = []
    var i = 0
    while i < lines.count {
      let line = lines[i]
      if let m = line.firstMatch(of: /^\[\^([^\]]+)\]:\s?(.*)$/) {
        var text = String(m.2)
        i += 1
        while i < lines.count, lines[i].hasPrefix("    ") || lines[i].hasPrefix("\t") {
          text += "\n" + lines[i].trimmingCharacters(in: .whitespaces)
          i += 1
        }
        footnotes.append((String(m.1), text))
        continue
      }
      kept.append(line)
      i += 1
    }
    lines = kept
    var ctx = Context(footnoteIds: footnotes.map(\.id))
    var html = blocks(lines[...], &ctx)
    if !footnotes.isEmpty {
      html += "<section class=\"footnotes\"><hr><ol>"
      for f in footnotes {
        let id = Self.slug(f.id)
        html += "<li id=\"fn-\(id)\">\(inline(f.text, &ctx)) <a href=\"#fnref-\(id)\" class=\"footnote-back\">↩</a></li>"
      }
      html += "</ol></section>"
    }
    return html
  }

  struct Context {
    var footnoteIds: [String]
  }

  // MARK: Blocks

  static func indent(_ s: some StringProtocol) -> Int {
    var n = 0
    for c in s {
      if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break }
    }
    return n
  }

  static func isBlank(_ s: some StringProtocol) -> Bool { s.allSatisfy { $0 == " " || $0 == "\t" } }

  static func dedent(_ s: String, _ n: Int) -> String {
    var out = Substring(s)
    var left = n
    while left > 0, let c = out.first, c == " " || c == "\t" {
      left -= c == "\t" ? 4 : 1
      out = out.dropFirst()
    }
    return String(out)
  }

  static let blockTags: Set<String> = [
    "div", "table", "figure", "svg", "details", "p", "pre", "blockquote", "ul", "ol", "section",
    "aside", "header", "footer", "dl", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "math", "center",
    "picture", "video", "audio", "iframe", "script", "style", "object", "embed", "article", "nav",
    "figcaption", "summary", "img",
  ]

  struct ListMarker {
    var ordered: Bool
    var start: Int
    var width: Int
    var indent: Int
  }

  static func listMarker(_ line: String) -> ListMarker? {
    let ind = indent(line)
    let t = line.drop { $0 == " " || $0 == "\t" }
    if let m = t.prefixMatch(of: /([-*+])( +|$)/) {
      return ListMarker(ordered: false, start: 1, width: ind + m.0.count, indent: ind)
    }
    if let m = t.prefixMatch(of: /(\d{1,9})([.)])( +|$)/) {
      return ListMarker(ordered: true, start: Int(m.1) ?? 1, width: ind + m.0.count, indent: ind)
    }
    return nil
  }

  static func isHR(_ line: String) -> Bool {
    let t = line.replacingOccurrences(of: " ", with: "")
    guard t.count >= 3, let c = t.first, "-*_".contains(c) else { return false }
    return t.allSatisfy { $0 == c } && indent(line) < 4
  }

  func blocks(_ lines: ArraySlice<String>, _ ctx: inout Context) -> String {
    var out = ""
    var i = lines.startIndex
    var para: [String] = []

    func flushPara(_ ctx: inout Context) {
      guard !para.isEmpty else { return }
      let text = para.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
      para = []
      if text.isEmpty { return }
      out += "<p>\(inline(text, &ctx))</p>\n"
    }

    while i < lines.endIndex {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      if Self.isBlank(line) {
        flushPara(&ctx)
        i += 1
        continue
      }

      // Fenced code.
      if let m = trimmed.prefixMatch(of: /(`{3,}|~{3,})\s*([^`\s]*)/), Self.indent(line) < 4 {
        flushPara(&ctx)
        let fence = String(m.1)
        let lang = String(m.2)
        var code: [String] = []
        i += 1
        while i < lines.endIndex {
          let l = lines[i]
          if l.trimmingCharacters(in: .whitespaces).hasPrefix(fence)
            && l.trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == fence.first })
          {
            i += 1
            break
          }
          code.append(l)
          i += 1
        }
        let cls = lang.isEmpty ? "" : " class=\"language-\(Self.escape(lang))\""
        out += "<pre><code\(cls)>\(Self.escape(code.joined(separator: "\n")))</code></pre>\n"
        continue
      }

      // Display math.
      if trimmed.hasPrefix("$$") {
        flushPara(&ctx)
        var tex = String(trimmed.dropFirst(2))
        if tex.hasSuffix("$$") && tex.count >= 2 {
          tex = String(tex.dropLast(2))
          i += 1
        } else {
          i += 1
          while i < lines.endIndex {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            if l.hasSuffix("$$") {
              tex += "\n" + String(l.dropLast(2))
              i += 1
              break
            }
            tex += "\n" + l
            i += 1
          }
        }
        out += displayMath(tex.trimmingCharacters(in: .whitespacesAndNewlines)) + "\n"
        continue
      }

      // ATX heading.
      if let m = trimmed.wholeMatch(of: /(#{1,6})(?:\s+(.*?))?\s*#*\s*/), Self.indent(line) < 4 {
        flushPara(&ctx)
        let level = m.1.count
        let text = String(m.2 ?? "")
        out += "<h\(level)>\(inline(text, &ctx))</h\(level)>\n"
        i += 1
        continue
      }

      // Setext heading.
      if !para.isEmpty, Self.indent(line) < 4,
        trimmed.wholeMatch(of: /=+/) != nil || (trimmed.wholeMatch(of: /-+/) != nil && para.count >= 1)
      {
        let level = trimmed.hasPrefix("=") ? 1 : 2
        let text = para.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        para = []
        out += "<h\(level)>\(inline(text, &ctx))</h\(level)>\n"
        i += 1
        continue
      }

      if Self.isHR(line) {
        flushPara(&ctx)
        out += "<hr>\n"
        i += 1
        continue
      }

      // Blockquote.
      if trimmed.hasPrefix(">") && Self.indent(line) < 4 {
        flushPara(&ctx)
        var inner: [String] = []
        while i < lines.endIndex {
          let t = lines[i].trimmingCharacters(in: .whitespaces)
          if t.hasPrefix(">") {
            var rest = t.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
            inner.append(String(rest))
          } else if !Self.isBlank(lines[i]) && !(inner.last.map(Self.isBlank) ?? true) {
            inner.append(lines[i])  // Lazy continuation.
          } else {
            break
          }
          i += 1
        }
        out += "<blockquote>\n\(blocks(inner[...], &ctx))</blockquote>\n"
        continue
      }

      // Table.
      if line.contains("|"), i + 1 < lines.endIndex,
        lines[i + 1].trimmingCharacters(in: .whitespaces)
          .wholeMatch(of: /\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?/) != nil
      {
        flushPara(&ctx)
        let head = Self.cells(line)
        let aligns = Self.cells(lines[i + 1]).map { c -> String in
          let l = c.hasPrefix(":")
          let r = c.hasSuffix(":")
          return l && r ? "center" : r ? "right" : l ? "left" : ""
        }
        i += 2
        var html = "<div class=\"table\"><table><thead><tr>"
        for (k, c) in head.enumerated() {
          let a = k < aligns.count && !aligns[k].isEmpty ? " style=\"text-align:\(aligns[k])\"" : ""
          html += "<th\(a)>\(inline(c, &ctx))</th>"
        }
        html += "</tr></thead><tbody>"
        while i < lines.endIndex, lines[i].contains("|"), !Self.isBlank(lines[i]) {
          let row = Self.cells(lines[i])
          html += "<tr>"
          for k in 0..<max(head.count, 1) {
            let c = k < row.count ? row[k] : ""
            let a = k < aligns.count && !aligns[k].isEmpty ? " style=\"text-align:\(aligns[k])\"" : ""
            html += "<td\(a)>\(inline(c, &ctx))</td>"
          }
          html += "</tr>"
          i += 1
        }
        out += html + "</tbody></table></div>\n"
        continue
      }

      // List.
      if let marker = Self.listMarker(line), Self.indent(line) < 4 {
        if !para.isEmpty && (marker.ordered && marker.start != 1) {
          para.append(line)
          i += 1
          continue
        }
        flushPara(&ctx)
        var items: [[String]] = []
        var current: [String] = []
        var loose = false
        var sawBlank = false
        while i < lines.endIndex {
          let l = lines[i]
          if let m = Self.listMarker(l), m.indent <= marker.indent + 1, m.ordered == marker.ordered {
            if !current.isEmpty { items.append(current) }
            if sawBlank && !items.isEmpty { loose = true }
            sawBlank = false
            // The item's text: the line after its marker.
            let body = String(l.dropFirst(min(l.count, m.width)))
            current = [body]
            i += 1
            continue
          }
          if Self.isBlank(l) {
            sawBlank = true
            current.append("")
            i += 1
            continue
          }
          if Self.indent(l) > marker.indent {
            if sawBlank { loose = true }
            sawBlank = false
            current.append(Self.dedent(l, marker.width))
            i += 1
            continue
          }
          if !sawBlank && Self.listMarker(l) == nil && !l.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            current.append(l)  // Lazy continuation.
            i += 1
            continue
          }
          break
        }
        if !current.isEmpty { items.append(current) }
        let tag = marker.ordered ? "ol" : "ul"
        let start = marker.ordered && marker.start != 1 ? " start=\"\(marker.start)\"" : ""
        out += "<\(tag)\(start)>\n"
        for var item in items {
          while item.last.map(Self.isBlank) == true { item.removeLast() }
          var task = ""
          if let first = item.first, let m = first.prefixMatch(of: /\[([ xX])\]\s+/) {
            task = m.1 == " " ? "<input type=\"checkbox\" disabled> " : "<input type=\"checkbox\" checked disabled> "
            item[0] = String(first.dropFirst(m.0.count))
          }
          let inner = blocks(item[...], &ctx)
          if !loose, inner.hasPrefix("<p>"), let end = inner.range(of: "</p>\n") {
            // Tight: the first paragraph without <p>.
            let p = inner[inner.index(inner.startIndex, offsetBy: 3)..<end.lowerBound]
            out += "<li>\(task)\(p)\(inner[end.upperBound...])</li>\n"
          } else {
            out += "<li>\(task)\(inner)</li>\n"
          }
        }
        out += "</\(tag)>\n"
        continue
      }

      // Indented code (not inside a paragraph).
      if para.isEmpty && Self.indent(line) >= 4 {
        var code: [String] = []
        while i < lines.endIndex, Self.indent(lines[i]) >= 4 || Self.isBlank(lines[i]) {
          code.append(Self.dedent(lines[i], 4))
          i += 1
        }
        while code.last.map(Self.isBlank) == true { code.removeLast() }
        out += "<pre><code>\(Self.escape(code.joined(separator: "\n")))</code></pre>\n"
        continue
      }

      // Raw HTML block.
      if para.isEmpty, let m = trimmed.prefixMatch(of: /<\/?([a-zA-Z][a-zA-Z0-9-]*)/),
        Self.blockTags.contains(m.1.lowercased())
      {
        var html: [String] = []
        let tag = m.1.lowercased()
        var depth = 0
        while i < lines.endIndex {
          let l = lines[i]
          if Self.isBlank(l) && depth <= 0 { break }
          html.append(l)
          depth += Self.count(l, "<\(tag)") - Self.count(l, "</\(tag)")
          i += 1
          if depth <= 0 && (i >= lines.endIndex || Self.isBlank(lines[i])) { break }
        }
        out += Sanitizer.clean(html.joined(separator: "\n")) + "\n"
        continue
      }

      para.append(line)
      i += 1
    }
    flushPara(&ctx)
    return out
  }

  static func count(_ s: String, _ needle: String) -> Int {
    s.lowercased().components(separatedBy: needle).count - 1
  }

  static func cells(_ line: String) -> [String] {
    var t = line.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("|") { t.removeFirst() }
    if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
    var out: [String] = []
    var cur = ""
    var code = false
    var prev: Character = " "
    for c in t {
      if c == "`" { code.toggle() }
      if c == "|" && !code && prev != "\\" {
        out.append(cur.trimmingCharacters(in: .whitespaces))
        cur = ""
      } else {
        if c == "|" && prev == "\\" { cur.removeLast() }
        cur.append(c)
      }
      prev = c
    }
    out.append(cur.trimmingCharacters(in: .whitespaces))
    return out
  }

  func displayMath(_ tex: String) -> String {
    if let f = formula(tex, true) {
      return "<div class=\"math display\">\(Self.formulaImages(f, tex))</div>"
    }
    return "<div class=\"math display tex\">\(Self.escape(tex))</div>"
  }

  static func formulaImages(_ f: Formula, _ tex: String) -> String {
    let w = Double(f.width) / 18.0
    let h = Double(f.height) / 18.0
    let d = Double(f.depth) / 18.0
    let style = String(format: "width:%.3fem;height:%.3fem;vertical-align:-%.3fem", w, h, d)
    let alt = escape(tex)
    return "<img class=\"formula ink-light\" src=\"\(escape(f.light))\" alt=\"\(alt)\" style=\"\(style)\">"
      + "<img class=\"formula ink-dark\" src=\"\(escape(f.dark))\" alt=\"\(alt)\" style=\"\(style)\">"
  }

  // MARK: Inline

  static func escape(_ s: some StringProtocol) -> String {
    var out = ""
    out.reserveCapacity(s.count)
    for c in s {
      switch c {
      case "&": out += "&amp;"
      case "<": out += "&lt;"
      case ">": out += "&gt;"
      case "\"": out += "&quot;"
      default: out.append(c)
      }
    }
    return out
  }

  static func slug(_ s: String) -> String {
    String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
  }

  static func safeURL(_ raw: String) -> String? {
    let t = raw.trimmingCharacters(in: .whitespaces)
    let scheme = t.lowercased().filter { $0 > " " }
    if scheme.hasPrefix("javascript:") || scheme.hasPrefix("vbscript:") || scheme.hasPrefix("data:text") {
      return nil
    }
    return t
  }

  private static let open: Character = "\u{E000}"
  private static let close: Character = "\u{E001}"

  /// Parses `[text](url "title")` / `![alt](src)` starting at `i` (at the `[`).
  private func linkAt(_ chars: [Character], _ i: Int) -> (text: String, url: String, title: String?, end: Int)? {
    guard i < chars.count, chars[i] == "[" else { return nil }
    var depth = 0
    var j = i
    var closeBracket = -1
    while j < chars.count {
      let c = chars[j]
      if c == "\\" { j += 2; continue }
      if c == "[" { depth += 1 }
      if c == "]" {
        depth -= 1
        if depth == 0 {
          closeBracket = j
          break
        }
      }
      j += 1
    }
    guard closeBracket > 0, closeBracket + 1 < chars.count, chars[closeBracket + 1] == "(" else {
      return nil
    }
    var k = closeBracket + 2
    var paren = 1
    var dest = ""
    var angle = false
    while k < chars.count, chars[k] == " " { k += 1 }
    if k < chars.count, chars[k] == "<" {
      angle = true
      k += 1
    }
    var title: String?
    while k < chars.count {
      let c = chars[k]
      if angle {
        if c == ">" {
          angle = false
          k += 1
          continue
        }
        dest.append(c)
        k += 1
        continue
      }
      if c == "\\" && k + 1 < chars.count {
        dest.append(chars[k + 1])
        k += 2
        continue
      }
      if c == "(" { paren += 1 }
      if c == ")" {
        paren -= 1
        if paren == 0 { break }
      }
      if c == " " || c == "\n" {
        // A title follows.
        var t = k + 1
        while t < chars.count, chars[t] == " " { t += 1 }
        if t < chars.count, chars[t] == "\"" || chars[t] == "'" {
          let q = chars[t]
          var e = t + 1
          var s = ""
          while e < chars.count, chars[e] != q {
            s.append(chars[e])
            e += 1
          }
          title = s
          k = e + 1
          while k < chars.count, chars[k] == " " { k += 1 }
          if k < chars.count, chars[k] == ")" { paren = 0 }
          break
        }
        k += 1
        continue
      }
      dest.append(c)
      k += 1
    }
    guard paren == 0, k < chars.count else { return nil }
    return (String(chars[(i + 1)..<closeBracket]), dest, title, k + 1)
  }

  func inline(_ text: String, _ ctx: inout Context) -> String {
    var stash: [String] = []
    func keep(_ html: String) -> String {
      stash.append(html)
      return "\(Self.open)\(stash.count - 1)\(Self.close)"
    }
    let chars = Array(text)
    var out = ""
    var i = 0
    while i < chars.count {
      let c = chars[i]
      // Escapes.
      if c == "\\", i + 1 < chars.count {
        let n = chars[i + 1]
        if n == "\n" {
          out += keep("<br>")
          i += 2
          continue
        }
        if "\\`*_{}[]()#+-.!|<>$~\"'".contains(n) {
          out += keep(Self.escape(String(n)))
          i += 2
          continue
        }
      }
      // Code spans.
      if c == "`" {
        var n = 0
        while i + n < chars.count, chars[i + n] == "`" { n += 1 }
        let fence = String(repeating: "`", count: n)
        let rest = String(chars[(i + n)...])
        if let r = rest.range(of: fence) {
          var code = String(rest[..<r.lowerBound]).replacingOccurrences(of: "\n", with: " ")
          if code.hasPrefix(" ") && code.hasSuffix(" ") && code.count > 2 {
            code = String(code.dropFirst().dropLast())
          }
          out += keep("<code>\(Self.escape(code))</code>")
          i += n + rest.distance(from: rest.startIndex, to: r.upperBound)
          continue
        }
        out += String(repeating: "`", count: n)
        i += n
        continue
      }
      // Math.
      if c == "$" {
        let display = i + 1 < chars.count && chars[i + 1] == "$"
        let start = i + (display ? 2 : 1)
        if start < chars.count, display || chars[start] != " " {
          var j = start
          while j < chars.count {
            if chars[j] == "\\" {
              j += 2
              continue
            }
            if chars[j] == "$" {
              if display {
                if j + 1 < chars.count, chars[j + 1] == "$" { break }
              } else {
                break
              }
            }
            j += 1
          }
          if j < chars.count, j > start, display || chars[j - 1] != " " {
            let tex = String(chars[start..<j])
            // `$5 and $6` is money, not math: only those with no digit right after.
            let after = j + (display ? 2 : 1)
            let money = !display && after < chars.count && chars[after].isNumber
            if !money {
              if let f = formula(tex.trimmingCharacters(in: .whitespaces), display) {
                out += keep(
                  display
                    ? "<span class=\"math display\">\(Self.formulaImages(f, tex))</span>"
                    : "<span class=\"math inline\">\(Self.formulaImages(f, tex))</span>")
              } else {
                out += keep("<span class=\"math tex\">\(Self.escape(tex))</span>")
              }
              i = after
              continue
            }
          }
        }
      }
      // Images.
      if c == "!", let l = linkAt(chars, i + 1) {
        out += keep(imageHTML(alt: l.text, src: l.url, title: l.title))
        i = l.end
        continue
      }
      // Footnote references.
      if c == "[", i + 1 < chars.count, chars[i + 1] == "^" {
        if let close = chars[(i + 2)...].firstIndex(of: "]") {
          let id = String(chars[(i + 2)..<close])
          if ctx.footnoteIds.contains(id), close + 1 >= chars.count || chars[close + 1] != "(" {
            let n = (ctx.footnoteIds.firstIndex(of: id) ?? 0) + 1
            let s = Self.slug(id)
            out += keep("<sup class=\"footnote-ref\" id=\"fnref-\(s)\"><a href=\"#fn-\(s)\">\(n)</a></sup>")
            i = close + 1
            continue
          }
        }
      }
      // Links.
      if c == "[", let l = linkAt(chars, i) {
        let inner = inline(l.text, &ctx)
        if let url = Self.safeURL(l.url) {
          let t = l.title.map { " title=\"\(Self.escape($0))\"" } ?? ""
          out += keep("<a href=\"\(Self.escape(url))\"\(t)>") + keep(inner) + keep("</a>")
        } else {
          out += keep(inner)
        }
        i = l.end
        continue
      }
      // Autolinks and raw inline HTML.
      if c == "<" {
        let rest = String(chars[i...])
        if let m = rest.prefixMatch(of: /<(https?:\/\/[^\s>]+)>/) {
          let url = String(m.1)
          out += keep("<a href=\"\(Self.escape(url))\">\(Self.escape(url))</a>")
          i += m.0.count
          continue
        }
        if let m = rest.prefixMatch(of: /<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s[^<>]*)?\/?>/) {
          out += keep(Sanitizer.clean(String(m.0)))
          i += m.0.count
          continue
        }
      }
      // Hard breaks: two spaces before a newline.
      if c == "\n" {
        if out.hasSuffix("  ") {
          while out.hasSuffix(" ") { out.removeLast() }
          out += keep("<br>")
        } else {
          out.append("\n")
        }
        i += 1
        continue
      }
      out.append(c)
      i += 1
    }
    var html = Self.escape(out)
    html = Self.emphasis(html)
    // Restore what was kept (it may nest).
    var guardCount = 0
    while html.contains(Self.open), guardCount < 8 {
      guardCount += 1
      var restored = ""
      var digits = ""
      var inside = false
      for ch in html {
        if ch == Self.open {
          inside = true
          digits = ""
        } else if ch == Self.close, inside {
          inside = false
          restored += Int(digits).flatMap { $0 < stash.count ? stash[$0] : nil } ?? ""
        } else if inside {
          digits.append(ch)
        } else {
          restored.append(ch)
        }
      }
      html = restored
    }
    return html
  }

  private static let emphasisRules: [(NSRegularExpression, String)] = [
    (#"\*\*\*(?=\S)(.+?)(?<=\S)\*\*\*"#, "<strong><em>$1</em></strong>"),
    (#"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, "<strong>$1</strong>"),
    (#"(?<![\w\\])__(?=\S)(.+?)(?<=\S)__(?!\w)"#, "<strong>$1</strong>"),
    (#"~~(?=\S)(.+?)(?<=\S)~~"#, "<del>$1</del>"),
    (#"(?<![\*\w])\*(?=[^\s\*])(.+?)(?<=[^\s\*])\*(?!\*)"#, "<em>$1</em>"),
    (#"(?<![\w\\])_(?=[^\s_])(.+?)(?<=[^\s_])_(?!\w)"#, "<em>$1</em>"),
  ].map { (try! NSRegularExpression(pattern: $0.0, options: [.dotMatchesLineSeparators]), $0.1) }

  static func emphasis(_ s: String) -> String {
    var h = s
    for (re, template) in emphasisRules {
      h = re.stringByReplacingMatches(
        in: h, range: NSRange(h.startIndex..., in: h), withTemplate: template)
    }
    return h
  }

  func imageHTML(alt: String, src: String, title: String?) -> String {
    let resolved = image(src)
    let url = resolved?.src ?? src
    guard let safe = Self.safeURL(url) else { return Self.escape(alt) }
    var attrs = "src=\"\(Self.escape(safe))\" alt=\"\(Self.escape(alt))\" loading=\"lazy\""
    if let w = resolved?.width, let h = resolved?.height, w > 0, h > 0 {
      attrs += " width=\"\(w)\" height=\"\(h)\" style=\"aspect-ratio:\(w)/\(h)\""
    }
    if let title { attrs += " title=\"\(Self.escape(title))\"" }
    let figure = src.hasPrefix("lofu:figure/") ? " class=\"figure\"" : ""
    return "<img\(figure) \(attrs)>"
  }
}

/// Removes what may run script from raw HTML kept in the Markdown.
public enum Sanitizer {
  private static let rules: [(NSRegularExpression, String)] = [
    (#"<(script|style|iframe|object|embed|frame|frameset|noscript|template)\b.*?(</\1\s*>|\z)"#, ""),
    (#"</?(script|style|iframe|object|embed|frame|frameset|meta|link|base|form)\b[^>]*>"#, ""),
    (#"\s+on[a-z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, ""),
    (
      #"(href|src|xlink:href|action|formaction)\s*=\s*("\s*(?:javascript|vbscript|data:text/html)[^"]*"|'\s*(?:javascript|vbscript|data:text/html)[^']*'|(?:javascript|vbscript):[^\s>]*)"#,
      "$1=\"#\""
    ),
  ].map {
    (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive, .dotMatchesLineSeparators]), $0.1)
  }

  public static func clean(_ html: String) -> String {
    var h = html
    for (re, template) in rules {
      h = re.stringByReplacingMatches(in: h, range: NSRange(h.startIndex..., in: h), withTemplate: template)
    }
    return h
  }
}

/// Text of rendered Markdown, roughly as the server indexes it (for searching offline).
public enum PlainText {
  public static func of(markdown: String) -> String {
    var t = markdown
    for (pattern, template) in [
      (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),
      (#"\[([^\]]*)\]\([^)]*\)"#, "$1"),
      (#"<[^>]+>"#, " "),
      (#"(?m)^\s{0,3}(#{1,6}|>|[-*+]|\d+[.)])\s+"#, ""),
      (#"[*_`~|]+"#, ""),
    ] {
      t = t.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
    return t
  }
}
