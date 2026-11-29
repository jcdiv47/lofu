import Foundation

/// Port of packages/shared/src/links.ts (and apps/reader/share/Sources/Links.swift):
/// the link inside share text ("【Title】 http://xhslink.com/a/xyz 复制本条信息…"),
/// the target inside a "you are leaving" wrapper, and which hosts only redirect.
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
    if !matches(space, t),
      t.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil,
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

  static func isHttp(_ s: String) -> Bool {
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

  // MARK: Wrappers and short links

  private struct Wrapper {
    var path: String?
    var params: [String]
  }

  private static let wrappers: [String: Wrapper] = [
    "weibo.cn": Wrapper(path: "/sinaurl", params: ["u", "toasturl"]),
    "m.weibo.cn": Wrapper(path: "/sinaurl", params: ["u", "toasturl"]),
    "link.zhihu.com": Wrapper(params: ["target"]),
    "link.juejin.cn": Wrapper(params: ["target"]),
    "link.csdn.net": Wrapper(params: ["target"]),
    "jianshu.com": Wrapper(path: "/go-wild", params: ["url"]),
    "douban.com": Wrapper(path: "/link2", params: ["url"]),
    "google.com": Wrapper(path: "/url", params: ["q", "url"]),
    "youtube.com": Wrapper(path: "/redirect", params: ["q"]),
    "l.facebook.com": Wrapper(path: "/l.php", params: ["u"]),
    "lm.facebook.com": Wrapper(path: "/l.php", params: ["u"]),
    "l.instagram.com": Wrapper(params: ["u"]),
    "out.reddit.com": Wrapper(params: ["url"]),
    "steamcommunity.com": Wrapper(path: "/linkfilter", params: ["url", "u"]),
    "t.umblr.com": Wrapper(path: "/redirect", params: ["z"]),
  ]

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
      guard let u = URL(string: current), u.scheme != nil,
        let c = URLComponents(url: u, resolvingAgainstBaseURL: false)
      else { return current }
      guard let w = wrappers[bareHost(c)] else { return current }
      if let path = w.path, !c.path.hasPrefix(path) { return current }
      var next: String?
      for p in w.params {
        guard var v = c.queryItems?.first(where: { $0.name == p })?.value else { continue }
        if v.range(of: "^https?%3a", options: [.regularExpression, .caseInsensitive]) != nil {
          v = v.removingPercentEncoding ?? v
        }
        if isHttp(v) {
          next = v
          break
        }
      }
      guard let next else { return current }
      current = next
    }
    return current
  }

  /// Whether `url` is a short link or a wrapper page, which the server follows before saving.
  public static func isRedirectLink(_ url: String) -> Bool {
    guard let u = URL(string: url), u.scheme != nil,
      let c = URLComponents(url: u, resolvingAgainstBaseURL: false), c.host != nil
    else { return false }
    return shorteners.contains(bareHost(c)) || unwrapUrl(url) != url
  }
}
