import Foundation

/// `extractUrl` from `packages/shared/src/links.ts`: the first web link in
/// shared text ("【Title】 http://xhslink.com/a/xyz 复制本条信息…"). The
/// server needs the link alone; it unwraps and follows short links itself.
/// LofuCoreTests runs the cases of `packages/shared/test/links.test.ts`.
public enum Links {
  /// Characters a link never contains in share text: spaces, CJK punctuation, quotes.
  private static let stop =
    #"\s<>"'`\u3000-\u303f\uff01-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65\u2018-\u201f\u4e00-\u9fff"#
  private static let withScheme = try! NSRegularExpression(
    pattern: "https?://[^\(stop)]+", options: .caseInsensitive)
  /// `www.example.com/…` or `xhslink.com/a/xyz`: a host with a dot, then a path or `www.`.
  private static let bare = try! NSRegularExpression(
    pattern: "(?:^|[\(stop)(])((?:[a-z0-9-]+\\.)+[a-z]{2,}(?::\\d+)?(?:/[^\(stop)]*)?)",
    options: .caseInsensitive)
  private static let space = try! NSRegularExpression(pattern: #"\s"#)
  private static let topLevel = try! NSRegularExpression(
    pattern: #"\.[a-z]{2,}$"#, options: .caseInsensitive)

  /// The first web link in `text`, or nil. Links without a scheme count when
  /// they start with `www.`, have a path, or are all of the text, so a
  /// sentence that mentions "e.g." or "Node.js" doesn't become a link.
  public static func extractUrl(_ text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return nil }
    // One link and nothing else: as it is, CJK path and all.
    if !matches(space, t), t.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil,
      isHttp(t)
    {
      return t
    }
    if let m = first(withScheme, t, group: 0) {
      let u = trimTail(m)
      if isHttp(u) { return u }
    }
    if let b = first(bare, t, group: 1) {
      let raw = trimTail(b)
      let host = String(raw.split(whereSeparator: { $0 == "/" || $0 == ":" }).first ?? "")
      let plausible = raw == t || raw.contains("/") || host.lowercased().hasPrefix("www.")
      if plausible, matches(topLevel, host), isHttp("https://\(raw)") { return "https://\(raw)" }
    }
    return nil
  }

  /// Drops the punctuation a sentence puts after a link, keeping balanced brackets.
  private static func trimTail(_ url: String) -> String {
    var u = url
    while let last = u.last {
      if ".,;:!?'\"*".contains(last) {
        u.removeLast()
      } else if last == ")", count(u, "(") < count(u, ")") {
        u.removeLast()
      } else if last == "]", count(u, "[") < count(u, "]") {
        u.removeLast()
      } else {
        break
      }
    }
    return u
  }

  private static func count(_ s: String, _ ch: Character) -> Int { s.filter { $0 == ch }.count }

  private static func isHttp(_ s: String) -> Bool {
    guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), let host = u.host() else {
      return false
    }
    return (scheme == "http" || scheme == "https") && host.contains(".")
  }

  private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
    re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
  }

  private static func first(_ re: NSRegularExpression, _ s: String, group: Int) -> String? {
    guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
      let r = Range(m.range(at: group), in: s)
    else { return nil }
    return String(s[r])
  }

  /// Wrapper pages that carry the real link in a query parameter: host → path prefix and params.
  private static let wrappers: [String: (path: String?, params: [String])] = [
    "weibo.cn": ("/sinaurl", ["u", "toasturl"]),
    "m.weibo.cn": ("/sinaurl", ["u", "toasturl"]),
    "link.zhihu.com": (nil, ["target"]),
    "link.juejin.cn": (nil, ["target"]),
    "link.csdn.net": (nil, ["target"]),
    "jianshu.com": ("/go-wild", ["url"]),
    "douban.com": ("/link2", ["url"]),
    "google.com": ("/url", ["q", "url"]),
    "youtube.com": ("/redirect", ["q"]),
    "l.facebook.com": ("/l.php", ["u"]),
    "lm.facebook.com": ("/l.php", ["u"]),
    "l.instagram.com": (nil, ["u"]),
    "out.reddit.com": (nil, ["url"]),
    "steamcommunity.com": ("/linkfilter", ["url", "u"]),
    "t.umblr.com": ("/redirect", ["z"]),
  ]

  /// Hosts that only redirect: a saved bookmark should be where they lead.
  private static let shorteners: Set<String> = [
    "t.co", "t.cn", "xhslink.com", "b23.tv", "v.douyin.com", "url.cn", "dwz.cn", "sourl.cn",
    "bit.ly", "j.mp", "tinyurl.com", "ow.ly", "buff.ly", "is.gd", "lnkd.in", "dlvr.it", "goo.gl",
    "rebrand.ly", "cutt.ly", "shorturl.at", "t.ly", "tiny.cc", "reurl.cc", "amzn.to", "a.co",
  ]

  private static func bareHost(_ c: URLComponents) -> String {
    let h = (c.host ?? "").lowercased()
    return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
  }

  /// The link a wrapper page leads to (`weibo.cn/sinaurl?u=…` → its `u`), or `url` itself.
  public static func unwrapUrl(_ url: String) -> String {
    var current = url
    for _ in 0..<3 {
      guard let c = URLComponents(string: current), c.scheme != nil else { return current }
      guard let w = wrappers[bareHost(c)] else { return current }
      if let p = w.path, !c.percentEncodedPath.hasPrefix(p) { return current }
      let params = FormEncoding.parse(c.percentEncodedQuery ?? "")
      var next: String?
      for name in w.params {
        guard var v = params.first(where: { $0.0 == name })?.1 else { continue }
        if v.range(of: "^https?%3a", options: [.regularExpression, .caseInsensitive]) != nil {
          v = v.removingPercentEncoding ?? v
        }
        if isHttp(v) {
          next = v
          break
        }
      }
      guard let n = next else { return current }
      current = n
    }
    return current
  }

  /// Whether `url` is a short link or a wrapper page, which the server follows before saving.
  public static func isRedirectLink(_ url: String) -> Bool {
    guard let c = URLComponents(string: url), c.scheme != nil, c.host != nil else { return false }
    return shorteners.contains(bareHost(c)) || unwrapUrl(url) != url
  }
}
