import Foundation
import Testing

@testable import LofuCore

/// packages/shared/test/url.test.ts
@Suite struct URLKeyTests {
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
  func normalizes(_ input: String, _ expected: String) throws {
    #expect(try URLKey.normalize(input) == expected)
  }

  @Test func httpAndHttpsCollapse() throws {
    #expect(try URLKey.normalize("http://a.com/x") == URLKey.normalize("https://a.com/x"))
  }

  @Test func rejectsOtherSchemes() {
    #expect(throws: URLKey.Failure.self) { try URLKey.normalize("javascript:alert(1)") }
    #expect(throws: URLKey.Failure.self) { try URLKey.normalize("ftp://a.com") }
  }

  @Test func sites() {
    #expect(URLKey.siteDomain("https://www.Example.com/a") == "example.com")
    #expect(URLKey.siteDomain("*.x.com") == "x.com")
    #expect(URLKey.siteDomain("not a site") == nil)
    #expect(URLKey.onSite("m.x.com", ["x.com"]))
    #expect(!URLKey.onSite("notx.com", ["x.com"]))
    #expect(URLKey.domain(of: "https://www.example.com/a") == "example.com")
  }
}

/// packages/shared/test/links.test.ts: the same cases the share extension ran.
@Suite struct LinksTests {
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

  @Test func extractsLinks() {
    for (input, expected) in Self.extract {
      #expect(Links.extractUrl(input) == expected, "\(input)")
    }
  }

  @Test(arguments: [
    (
      "https://weibo.cn/sinaurl?u=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1",
      "https://example.com/a?b=1"
    ),
    ("https://weibo.cn/sinaurl?toasturl=https%3A%2F%2Fexample.com%2F", "https://example.com/"),
    ("https://link.zhihu.com/?target=https%3A//github.com/x/y", "https://github.com/x/y"),
    ("https://www.google.com/url?q=https://example.com/&sa=D", "https://example.com/"),
    ("https://l.facebook.com/l.php?u=https%253A%252F%252Fexample.com%252F", "https://example.com/"),
    ("https://weibo.cn/status/123", "https://weibo.cn/status/123"),
    ("https://example.com/?u=https://other.com", "https://example.com/?u=https://other.com"),
  ])
  func unwraps(_ input: String, _ expected: String) {
    #expect(Links.unwrapUrl(input) == expected)
  }

  @Test func redirectLinks() {
    #expect(Links.isRedirectLink("https://t.co/abc"))
    #expect(Links.isRedirectLink("http://t.cn/A6xyz"))
    #expect(Links.isRedirectLink("https://weibo.cn/sinaurl?u=https%3A%2F%2Fexample.com"))
    #expect(!Links.isRedirectLink("https://x.com/user/status/1"))
    #expect(!Links.isRedirectLink("not a url"))
  }
}

/// packages/shared/test/anchor.test.ts
@Suite struct AnchorTests {
  let article = """
    # Sourdough

    Bakers measure hydration carefully.

    Bakers measure hydration carefully, because flour absorbs water at different rates.

    Fermentation curves matter more than anything.
    """

  func offset(_ s: String, _ needle: String) -> Int {
    s.utf16.distance(from: s.utf16.startIndex, to: s.range(of: needle)!.lowerBound.samePosition(in: s.utf16)!)
  }

  @Test func roundTrips() {
    let start = offset(article, "flour absorbs")
    let n = "flour absorbs water".utf16.count
    let q = Anchor.quoteAt(article, start: start, end: start + n)
    #expect(q.quote == "flour absorbs water")
    #expect(Anchor.findQuote(article, q) == start..<(start + n))
  }

  @Test func contextPicksTheRightRepeat() {
    let second = offset(article, "Bakers measure hydration carefully,")
    let q = Anchor.quoteAt(article, start: second, end: second + "Bakers measure hydration".utf16.count)
    #expect(Anchor.findQuote(article, q)?.lowerBound == second)
    let first = offset(article, "Bakers measure")
    #expect(Anchor.findQuote(article, TextQuote(quote: q.quote))?.lowerBound == first)
  }

  @Test func survivesDifferentWhitespace() {
    let editor = article.replacingOccurrences(of: "\n\n", with: "\n")
    let s = offset(editor, "rates.")
    let q = Anchor.quoteAt(editor, start: s, end: s + "rates.\nFermentation curves".utf16.count)
    let hit = Anchor.findQuote(article, q)!
    let u = Array(article.utf16)
    #expect(String(decoding: u[hit], as: UTF16.self) == "rates.\n\nFermentation curves")
  }

  @Test func cjkAndMissing() {
    let zh = "组件尽量写成纯函数，如果需要外部功能和副作用，就用钩子把外部代码钩进来。"
    let s = offset(zh, "副作用")
    #expect(Anchor.findQuote(zh, Anchor.quoteAt(zh, start: s, end: s + 3)) == s..<(s + 3))
    #expect(Anchor.findQuote(zh, TextQuote(quote: "不存在")) == nil)
    #expect(Anchor.findQuote(zh, TextQuote(quote: "  ")) == nil)
  }
}
