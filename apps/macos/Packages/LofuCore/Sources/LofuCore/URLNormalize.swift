import Foundation

/// Port of `packages/shared/src/url.ts`: the dedupe key for bookmarks, the
/// site a user typed, and whether a domain is on one of several sites.
public enum URLNormalize {
  static let trackingPrefixes = ["utm_", "pk_", "mtm_", "hsa_", "__hs", "_hs"]
  static let trackingParams: Set<String> = [
    "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid",
    "ttclid", "li_fat_id", "igshid", "igsh", "mc_cid", "mc_eid", "_ga", "_gl", "oly_anon_id",
    "oly_enc_id", "vero_id", "wickedid", "rb_clickid", "s_cid", "ref_src", "ref_url", "spm", "scm",
  ]
  static let hostSpecific: [String: Set<String>] = [
    "youtube.com": ["si", "feature", "pp"],
    "youtu.be": ["si", "feature"],
    "open.spotify.com": ["si"],
    "twitter.com": ["s", "t"],
    "x.com": ["s", "t"],
    "instagram.com": ["igsh", "utm_source"],
    "linkedin.com": ["trk", "trackingId", "lipi"],
  ]

  static func isTracking(host: String, key: String) -> Bool {
    if trackingParams.contains(key) { return true }
    if hostSpecific[host]?.contains(key) == true { return true }
    return trackingPrefixes.contains { key.hasPrefix($0) }
  }

  public enum Failure: Error, Equatable {
    case invalid
    case unsupportedScheme(String)
  }

  /// A canonical dedupe key. Throws on a non-http(s) or unparsable URL.
  public static func normalize(_ input: String) throws -> String {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed),
      let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = comps.scheme?.lowercased()
    else { throw Failure.invalid }
    guard scheme == "http" || scheme == "https" else { throw Failure.unsupportedScheme(scheme) }
    guard var host = comps.host?.lowercased(), !host.isEmpty else { throw Failure.invalid }

    if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
    if host.hasPrefix("m."), host.split(separator: ".").count > 2 {
      host = String(host.dropFirst(2))
    }
    let port = comps.port.map { $0 != 80 && $0 != 443 ? ":\($0)" : "" } ?? ""

    var kept: [(String, String)] = []
    for (k, v) in FormEncoding.parse(comps.percentEncodedQuery ?? "")
    where !isTracking(host: host, key: k) {
      kept.append((k, v))
    }
    kept.sort { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }
    let query = kept.isEmpty ? "" : "?" + FormEncoding.serialize(kept)

    // Fragments are dropped, except hash-routed SPAs (#/ and #!) where they are the route.
    var hash = ""
    if let f = comps.percentEncodedFragment, f.hasPrefix("/") || f.hasPrefix("!") { hash = "#" + f }

    let rawPath = comps.percentEncodedPath
    let path = rawPath == "/" || rawPath.isEmpty ? "" : rawPath
    return "\(host)\(port)\(path)\(query)\(hash)"
  }

  /// Like `normalize`, nil instead of throwing.
  public static func key(_ input: String) -> String? { try? normalize(input) }

  public static func domainOf(_ input: String) -> String? {
    guard let host = URL(string: input)?.host()?.lowercased() else { return nil }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// The site a user typed, as a bare host without `www.`; nil when it isn't one.
  public static func siteDomain(_ input: String) -> String? {
    var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if s.hasPrefix("*.") { s = String(s.dropFirst(2)) }
    if s.isEmpty { return nil }
    if s.range(of: #"^[a-z][a-z0-9+.-]*://"#, options: .regularExpression) == nil {
      s = "http://\(s)"
    }
    guard var host = URLComponents(string: s)?.host?.lowercased(), !host.isEmpty else {
      return nil
    }
    if host.hasSuffix(".") { host.removeLast() }
    if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
    let name = #"^[a-z0-9-]+(\.[a-z0-9-]+)*$"#
    let ip = #"^\[[0-9a-f:.]+\]$"#
    if host.range(of: name, options: .regularExpression) != nil
      || host.range(of: ip, options: .regularExpression) != nil
    {
      return host
    }
    return nil
  }

  /// Whether `domain` is one of `sites` or under one of them.
  public static func onSite(_ domain: String, _ sites: [String]) -> Bool {
    let d = domain.lowercased()
    return sites.contains { d == $0 || d.hasSuffix(".\($0)") }
  }
}

/// `application/x-www-form-urlencoded`, as `URLSearchParams` reads and writes it.
enum FormEncoding {
  static func parse(_ query: String) -> [(String, String)] {
    query.split(separator: "&", omittingEmptySubsequences: true).map { part in
      let pieces = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let k = decode(String(pieces[0]))
      let v = pieces.count > 1 ? decode(String(pieces[1])) : ""
      return (k, v)
    }
  }

  static func decode(_ s: String) -> String {
    let plus = s.replacingOccurrences(of: "+", with: " ")
    return plus.removingPercentEncoding ?? plus
  }

  private static let allowed: CharacterSet = {
    var c = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    c.insert(charactersIn: "0123456789*-._ ")
    return c
  }()

  static func encode(_ s: String) -> String {
    (s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s)
      .replacingOccurrences(of: " ", with: "+")
  }

  static func serialize(_ pairs: [(String, String)]) -> String {
    pairs.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
  }
}
