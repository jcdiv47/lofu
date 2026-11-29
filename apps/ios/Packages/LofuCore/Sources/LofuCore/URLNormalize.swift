import Foundation

/// Port of packages/shared/src/url.ts: the dedupe key the server compares
/// bookmarks by, and the site helpers of *Open as web pages*.
public enum URLKey {
  private static let trackingPrefixes = ["utm_", "pk_", "mtm_", "hsa_", "__hs", "_hs"]
  private static let tracking: Set<String> = [
    "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid",
    "ttclid", "li_fat_id", "igshid", "igsh", "mc_cid", "mc_eid", "_ga", "_gl", "oly_anon_id",
    "oly_enc_id", "vero_id", "wickedid", "rb_clickid", "s_cid", "ref_src", "ref_url", "spm", "scm",
  ]
  private static let hostSpecific: [String: Set<String>] = [
    "youtube.com": ["si", "feature", "pp"],
    "youtu.be": ["si", "feature"],
    "open.spotify.com": ["si"],
    "twitter.com": ["s", "t"],
    "x.com": ["s", "t"],
    "instagram.com": ["igsh", "utm_source"],
    "linkedin.com": ["trk", "trackingId", "lipi"],
  ]

  private static func isTracking(host: String, key: String) -> Bool {
    if tracking.contains(key) { return true }
    if hostSpecific[host]?.contains(key) == true { return true }
    return trackingPrefixes.contains { key.hasPrefix($0) }
  }

  public enum Failure: Error, Equatable { case invalid, unsupportedScheme }

  /// The canonical dedupe key (`normalizeUrl`).
  public static func normalize(_ input: String) throws -> String {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed),
      let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = c.scheme?.lowercased()
    else { throw Failure.invalid }
    guard scheme == "http" || scheme == "https" else { throw Failure.unsupportedScheme }
    guard var host = c.host?.lowercased(), !host.isEmpty else { throw Failure.invalid }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    if host.hasPrefix("m."), host.split(separator: ".").count > 2 { host.removeFirst(2) }
    let port = c.port.map { $0 != 80 && $0 != 443 ? ":\($0)" : "" } ?? ""

    var kept: [(String, String)] = []
    for item in c.queryItems ?? [] where !isTracking(host: host, key: item.name) {
      kept.append((item.name, item.value ?? ""))
    }
    kept.sort { a, b in
      if a.0 != b.0 { return a.0.utf16.lexicographicallyPrecedes(b.0.utf16) }
      return a.1.utf16.lexicographicallyPrecedes(b.1.utf16)
    }
    let query =
      kept.isEmpty ? "" : "?" + kept.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&")
    let fragment = c.percentEncodedFragment.map { "#\($0)" } ?? ""
    let hash = fragment.hasPrefix("#/") || fragment.hasPrefix("#!") ? fragment : ""
    let rawPath = c.percentEncodedPath
    let path = rawPath == "/" || rawPath.isEmpty ? "" : rawPath
    return "\(host)\(port)\(path)\(query)\(hash)"
  }

  /// `application/x-www-form-urlencoded`, as `URLSearchParams.toString()` writes it.
  private static func formEncode(_ s: String) -> String {
    let allowed = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._ ")
    let encoded = s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    return encoded.replacingOccurrences(of: " ", with: "+")
  }

  /// The key, or nil for an address that has none.
  public static func key(_ input: String) -> String? { try? normalize(input) }

  /// A bookmark's domain: its host, lowercase, without `www.`.
  public static func domain(of input: String) -> String {
    guard let host = URL(string: input)?.host()?.lowercased() else { return "" }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// The site a user typed (`siteDomain`): a bare host, or nil when it isn't one.
  public static func siteDomain(_ input: String) -> String? {
    var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if s.hasPrefix("*.") { s.removeFirst(2) }
    if s.isEmpty { return nil }
    if s.range(of: "^[a-z][a-z0-9+.-]*://", options: .regularExpression) == nil { s = "http://\(s)" }
    guard let url = URL(string: s), var host = url.host(percentEncoded: true) else { return nil }
    if host.hasSuffix(".") { host.removeLast() }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    let name = host.range(of: "^[a-z0-9-]+(\\.[a-z0-9-]+)*$", options: .regularExpression) != nil
    let ip = host.range(of: "^\\[?[0-9a-f:.]+\\]?$", options: .regularExpression) != nil && host.contains(":")
    return name || ip ? host : nil
  }

  /// Whether `domain` is one of `sites` or under one of them (`m.x.com` is under `x.com`).
  public static func onSite(_ domain: String, _ sites: [String]) -> Bool {
    let d = domain.lowercased()
    return sites.contains { d == $0 || d.hasSuffix(".\($0)") }
  }
}
