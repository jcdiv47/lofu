import Foundation
import Testing

@testable import LofuCore

// The cases of packages/shared/test/*.test.ts, run against the Swift ports.

@Suite struct URLNormalizeTests {
  @Test(arguments: [
    ("https://www.Example.com/", "example.com"),
    ("http://example.com:80/a?b=1", "example.com/a?b=1"),
    ("https://example.com:8443/a", "example.com:8443/a"),
    ("https://example.com/a?utm_source=x&b=2&a=1&fbclid=z", "example.com/a?a=1&b=2"),
    ("https://example.com/a#section", "example.com/a"),
    ("https://example.com/#/route", "example.com#/route"),
    ("https://m.example.com/post", "example.com/post"),
    ("https://youtu.be/abc?si=tracking", "youtu.be/abc"),
    ("https://www.youtube.com/watch?v=abc&si=x&t=10", "youtube.com/watch?t=10&v=abc"),
    ("https://example.com/Path/Keep/", "example.com/Path/Keep/"),
  ])
  func normalizes(input: String, expected: String) throws {
    #expect(try URLNormalize.normalize(input) == expected)
  }

  @Test func httpAndHttpsCollapse() throws {
    #expect(try URLNormalize.normalize("http://a.com/x") == URLNormalize.normalize("https://a.com/x"))
  }

  @Test func rejectsNonHttp() {
    #expect(throws: (any Error).self) { try URLNormalize.normalize("javascript:alert(1)") }
    #expect(throws: (any Error).self) { try URLNormalize.normalize("ftp://a.com") }
  }

  @Test func siteDomain() {
    #expect(URLNormalize.siteDomain("https://www.example.com/a") == "example.com")
    #expect(URLNormalize.siteDomain("*.Example.com") == "example.com")
    #expect(URLNormalize.siteDomain("x.com") == "x.com")
    #expect(URLNormalize.siteDomain("not a site") == nil)
    #expect(URLNormalize.siteDomain("") == nil)
  }

  @Test func onSite() {
    #expect(URLNormalize.onSite("mobile.x.com", ["x.com"]))
    #expect(URLNormalize.onSite("x.com", ["x.com"]))
    #expect(!URLNormalize.onSite("notx.com", ["x.com"]))
  }
}

@Suite struct LinksTests {
  /// Share text and what it saves (EXTRACT in links.test.ts).
  static let extract: [(String, String?)] = [
    ("https://example.com/a", "https://example.com/a"),
    ("  https://zh.wikipedia.org/wiki/中文  ", "https://zh.wikipedia.org/wiki/中文"),
    (
      "【好物分享】 http://xhslink.com/a/AbC123 复制本条信息，打开【小红书】App查看精彩内容！",
      "http://xhslink.com/a/AbC123"
    ),
    ("7.43 复制打开抖音 https://v.douyin.com/iRxYz12/ 看看【作品】", "https://v.douyin.com/iRxYz12/"),
    ("Read this: https://example.com/post.", "https://example.com/post"),
    ("(see https://en.wikipedia.org/wiki/Foo_(bar))", "https://en.wikipedia.org/wiki/Foo_(bar)"),
    ("链接：https://example.com/x，快看", "https://example.com/x"),
    ("Great thread https://t.co/AbCdEf via @someone", "https://t.co/AbCdEf"),
    ("example.com", "https://example.com"),
    ("www.example.com", "https://www.example.com"),
    ("check xhslink.com/a/xyz now", "https://xhslink.com/a/xyz"),
    ("I use Node.js, e.g. daily", nil),
    ("no link here", nil),
    ("", nil),
    ("javascript:alert(1)", nil),
  ]

  @Test func extractUrl() {
    for (input, expected) in Self.extract {
      #expect(Links.extractUrl(input) == expected, "\(input)")
    }
  }

  @Test(arguments: [
    ("https://weibo.cn/sinaurl?u=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1", "https://example.com/a?b=1"),
    ("https://weibo.cn/sinaurl?toasturl=https%3A%2F%2Fexample.com%2F", "https://example.com/"),
    ("https://link.zhihu.com/?target=https%3A//github.com/x/y", "https://github.com/x/y"),
    ("https://www.google.com/url?q=https://example.com/&sa=D", "https://example.com/"),
    ("https://l.facebook.com/l.php?u=https%253A%252F%252Fexample.com%252F", "https://example.com/"),
    ("https://weibo.cn/status/123", "https://weibo.cn/status/123"),
    (
      "https://link.zhihu.com/?target=javascript:alert(1)",
      "https://link.zhihu.com/?target=javascript:alert(1)"
    ),
    ("https://example.com/?u=https://other.com", "https://example.com/?u=https://other.com"),
  ])
  func unwrapUrl(input: String, expected: String) {
    #expect(Links.unwrapUrl(input) == expected)
  }

  @Test func isRedirectLink() {
    #expect(Links.isRedirectLink("https://t.co/abc"))
    #expect(Links.isRedirectLink("http://t.cn/A6xyz"))
    #expect(Links.isRedirectLink("https://weibo.cn/sinaurl?u=https%3A%2F%2Fexample.com"))
    #expect(!Links.isRedirectLink("https://x.com/user/status/1"))
    #expect(!Links.isRedirectLink("not a url"))
  }
}

@Suite struct AnchorTests {
  static let article = """
    # Sourdough

    Bakers measure hydration carefully.

    Bakers measure hydration carefully, because flour absorbs water at different rates.

    Fermentation curves matter more than anything.
    """

  func at(_ s: String, _ needle: String) -> Int {
    s.utf16.distance(from: s.utf16.startIndex, to: s.range(of: needle)!.lowerBound.samePosition(in: s.utf16)!)
  }

  @Test func roundTripsASelection() {
    let a = Self.article
    let start = at(a, "flour absorbs")
    let len = "flour absorbs water".utf16.count
    let q = Anchor.quoteAt(a, start: start, end: start + len)
    #expect(q.quote == "flour absorbs water")
    #expect(Anchor.findQuote(a, q) == start..<(start + len))
  }

  @Test func contextPicksTheRightRepeat() {
    let a = Self.article
    let second = at(a, "Bakers measure hydration carefully,")
    let q = Anchor.quoteAt(a, start: second, end: second + "Bakers measure hydration".utf16.count)
    #expect(Anchor.findQuote(a, q)?.lowerBound == second)
    let first = at(a, "Bakers measure")
    #expect(Anchor.findQuote(a, TextQuote(quote: q.quote))?.lowerBound == first)
  }

  @Test func survivesDifferentWhitespace() {
    let a = Self.article
    let editor = a.replacingOccurrences(of: "\n\n", with: "\n")
    let s = at(editor, "rates.")
    let q = Anchor.quoteAt(editor, start: s, end: s + "rates.\nFermentation curves".utf16.count)
    let hit = Anchor.findQuoteRange(a, q)
    #expect(hit.map { String(a[$0]) } == "rates.\n\nFermentation curves")
  }

  @Test func cjkAndMissingQuotes() {
    let zh = "组件尽量写成纯函数，如果需要外部功能和副作用，就用钩子把外部代码钩进来。"
    let s = at(zh, "副作用")
    #expect(Anchor.findQuote(zh, Anchor.quoteAt(zh, start: s, end: s + 3)) == s..<(s + 3))
    #expect(Anchor.findQuote(zh, TextQuote(quote: "不存在")) == nil)
    #expect(Anchor.findQuote(zh, TextQuote(quote: "  ")) == nil)
  }

  @Test func contextIsBounded() {
    let long = String(repeating: "word ", count: 50) + "target" + String(repeating: " more", count: 50)
    let s = at(long, "target")
    let q = Anchor.quoteAt(long, start: s, end: s + 6)
    #expect(q.prefix.utf16.count <= Anchor.contextChars)
    #expect(q.suffix.utf16.count <= Anchor.contextChars)
    #expect(q.prefix.hasSuffix("word"))
  }
}

@Suite struct QueryTests {
  @Test func parsesConditionsAndWords() {
    let p = Query.parse("rust #perf -type:video note:false created:>2026-11 \"two words\" type:")
    #expect(p.text == "rust \"two words\"")
    #expect(p.terms.count == 4)
    #expect(p.terms[0] == .init(condition: .tag("perf"), not: false))
    #expect(p.terms[1] == .init(condition: .type(.video), not: true))
    #expect(p.terms[2] == .init(condition: .note, not: true))
    if case .created(let d) = p.terms[3].condition {
      #expect(d.op == .gt && d.year == 2026 && d.month == 11)
    } else {
      Issue.record("not a date")
    }
  }

  @Test func dateRangesInATimeZone() {
    let d = Query.parseDate("2026-12")!
    let r = Query.dateRange(d, offsetMinutes: 480)
    #expect(r.from == Double(1_796_083_200_000 - 480 * 60_000))
    #expect(r.to == Double(1_798_761_600_000 - 480 * 60_000))
  }

  @Test func matchesAsTheServer() {
    let b = Bookmark(
      id: "1", url: "https://rust-lang.org/a", title: "Rust", tags: ["perf"], note: " ",
      createdAt: "2026-11-05T10:00:00.000Z")
    #expect(Query.matches(b, Query.parseCondition("#perf")!, highlights: 0))
    #expect(!Query.matches(b, Query.parseCondition("note:true")!, highlights: 0))
    #expect(Query.matches(b, Query.parseCondition("link:rust-lang")!, highlights: 0))
    #expect(Query.matches(b, Query.parseCondition("created:2026-11")!, highlights: 0))
    #expect(!Query.matches(b, Query.parseCondition("created:<2026")!, highlights: 0))
    #expect(Query.pending("type:") && Query.pending("#") && !Query.pending("word"))
  }
}

extension Bookmark {
  init(
    id: String, url: String, title: String = "", tags: [String] = [], note: String? = nil,
    createdAt: String
  ) {
    self.init(id: id, url: url, title: title, note: note, tags: tags, createdAt: createdAt)
  }
}
