import Foundation

/// YouTube videos play in the app's own player page: YouTube's privacy-enhanced
/// embed (youtube-nocookie.com) on a black page, instead of the whole site.
///
/// The embed refuses to play without a referrer (error 153) or with youtube.com
/// as one (error 152), so the page is loaded with the app's own origin,
/// `https://<bundle id>/`, which is how YouTube asks apps to identify themselves.
public enum YouTube {
  public struct Video: Equatable, Sendable {
    public let id: String
    /// Where to start, in seconds (the link's `t=`).
    public let start: Int
    /// A Short: an upright video.
    public let short: Bool

    public init(id: String, start: Int = 0, short: Bool = false) {
      self.id = id
      self.start = start
      self.short = short
    }

    /// The video on youtube.com, at the same moment.
    public var watchURL: URL {
      var c = URLComponents(string: "https://www.youtube.com/watch")!
      c.queryItems = [URLQueryItem(name: "v", value: id)]
      if start > 0 { c.queryItems?.append(URLQueryItem(name: "t", value: "\(start)s")) }
      return c.url!
    }
  }

  private static let hosts: Set<String> = [
    "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
    "youtube-nocookie.com", "www.youtube-nocookie.com",
  ]

  /// The video a link plays, or nil for anything else (channels, playlists, search).
  public static func video(_ url: String) -> Video? {
    guard let c = URLComponents(string: url), let host = c.host?.lowercased() else { return nil }
    let parts = c.path.split(separator: "/").map(String.init)
    let query = c.queryItems ?? []
    func param(_ name: String) -> String? { query.first { $0.name == name }?.value }

    var id: String?
    var short = false
    if host == "youtu.be" || host == "www.youtu.be" {
      id = parts.first
    } else if hosts.contains(host) {
      switch parts.first {
      case "watch": id = param("v")
      case "shorts": id = parts.dropFirst().first; short = true
      case "live", "embed", "v", "e": id = parts.dropFirst().first
      default: id = nil
      }
    }
    guard let id, id.count == 11,
      id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
    else { return nil }
    let fragmentT = c.fragment.flatMap { f in
      f.split(separator: "&").first { $0.hasPrefix("t=") }.map { String($0.dropFirst(2)) }
    }
    let start = seconds(param("t") ?? param("start") ?? fragmentT ?? "") ?? 0
    return Video(id: id, start: start, short: short)
  }

  /// `90`, `90s`, `1m30s`, `1h2m3s` → seconds.
  static func seconds(_ s: String) -> Int? {
    if let n = Int(s) { return max(0, n) }
    guard let m = s.lowercased().wholeMatch(of: /(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?/), !s.isEmpty else {
      return nil
    }
    return (Int(m.1 ?? "") ?? 0) * 3600 + (Int(m.2 ?? "") ?? 0) * 60 + (Int(m.3 ?? "") ?? 0)
  }

  /// The origin the player page is loaded with.
  public static func origin(bundleId: String?) -> URL {
    let host = (bundleId ?? "").lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    return URL(string: "https://\(host.isEmpty ? "localhost" : host)/")!
  }

  /// The embed's address.
  public static func embedURL(_ v: Video) -> URL {
    var c = URLComponents(string: "https://www.youtube-nocookie.com/embed/\(v.id)")!
    var items = [
      URLQueryItem(name: "playsinline", value: "1"),
      URLQueryItem(name: "rel", value: "0"),
    ]
    if v.start > 0 { items.append(URLQueryItem(name: "start", value: "\(v.start)")) }
    c.queryItems = items
    return c.url!
  }

  /// The player page: the video as large as the window allows, on black.
  public static func playerHTML(_ v: Video, title: String) -> String {
    let ratio = v.short ? "9 / 16" : "16 / 9"
    let width = v.short ? "min(100vw, calc(100vh * 9 / 16))" : "min(100vw, calc(100vh * 16 / 9))"
    let t = escape(title)
    return """
      <!doctype html>
      <html><head><meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
      <meta name="referrer" content="strict-origin-when-cross-origin">
      <title>\(t)</title>
      <style>
      html, body { margin: 0; height: 100%; background: #000; overflow: hidden; }
      body { display: flex; align-items: center; justify-content: center; }
      iframe { border: 0; display: block; width: \(width); aspect-ratio: \(ratio); }
      </style></head>
      <body><iframe src="\(escape(embedURL(v).absoluteString))" title="\(t)"
      allow="autoplay; encrypted-media; picture-in-picture; fullscreen; web-share"
      allowfullscreen referrerpolicy="strict-origin-when-cross-origin"></iframe></body></html>
      """
  }

  private static func escape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
  }
}
