import Foundation
import Security

/// Where the server address and API token are kept.
public protocol CredentialStore: Sendable {
  func load() -> ServerConfig?
  func save(_ config: ServerConfig) throws
  func clear()
}

/// The login Keychain (`Security`): the token never touches a plain file.
public struct KeychainCredentialStore: CredentialStore {
  public let service: String
  public let account = "default"

  public init(service: String = "app.lofu.mac") { self.service = service }

  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }

  public func load() -> ServerConfig? {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data
    else { return nil }
    return try? JSONDecoder().decode(ServerConfig.self, from: data)
  }

  public func save(_ config: ServerConfig) throws {
    let data = try JSONEncoder().encode(config)
    let update: [String: Any] = [kSecValueData as String: data]
    var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
    if status == errSecItemNotFound {
      var add = query
      add[kSecValueData as String] = data
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
      add[kSecAttrLabel as String] = "lofu server"
      status = SecItemAdd(add as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
  }

  public func clear() { SecItemDelete(query as CFDictionary) }
}

/// A file only the user can read, for unsigned development builds: an
/// ad-hoc-signed binary changes with every build, and the Keychain would ask
/// for the password after each one.
public struct FileCredentialStore: CredentialStore {
  public let url: URL
  public init(url: URL) { self.url = url }

  public func load() -> ServerConfig? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(ServerConfig.self, from: data)
  }

  public func save(_ config: ServerConfig) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(config).write(to: url, options: [.atomic])
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  public func clear() { try? FileManager.default.removeItem(at: url) }
}

/// Formats for what the library shows (apps/reader/lib/format.ts).
public enum Format {
  /// "3:43 PM" today, "Nov 4" this year, "Nov 4, 2024" before.
  public static func shortDate(_ iso: String, now: Date = Date(), clock: TimeFormat = .system,
    calendar: Calendar = .current, locale: Locale = .current) -> String
  {
    guard let d = ISODate.parse(iso) else { return "" }
    if calendar.isDate(d, inSameDayAs: now) {
      return timeOfDay(d, clock: clock, locale: locale, timeZone: calendar.timeZone)
    }
    let f = DateFormatter()
    f.locale = locale
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    let sameYear = calendar.component(.year, from: d) == calendar.component(.year, from: now)
    f.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "MMMdyyyy")
    return f.string(from: d)
  }

  public static func timeOfDay(
    _ d: Date, clock: TimeFormat = .system, locale: Locale = .current,
    timeZone: TimeZone = .current
  ) -> String {
    let f = DateFormatter()
    f.locale = locale
    f.timeZone = timeZone
    switch clock {
    case .system: f.setLocalizedDateFormatFromTemplate("jmm")
    case .h12:
      f.locale = Locale(identifier: "en_US_POSIX")
      f.dateFormat = "h:mm a"
    case .h24: f.dateFormat = "HH:mm"
    }
    return f.string(from: d)
  }

  /// Minutes to read at ~230 words a minute.
  public static func readingTime(_ words: Int?) -> String {
    guard let words, words > 0 else { return "" }
    return "\(max(1, Int((Double(words) / 230).rounded()))) min"
  }

  /// Search snippets come with `<mark>` around hits; split them into runs.
  public static func markRuns(_ snippet: String) -> [(text: String, hit: Bool)] {
    var runs: [(String, Bool)] = []
    var rest = Substring(snippet)
    while let open = rest.range(of: "<mark>") {
      if open.lowerBound > rest.startIndex { runs.append((String(rest[..<open.lowerBound]), false)) }
      let after = rest[open.upperBound...]
      if let close = after.range(of: "</mark>") {
        runs.append((String(after[..<close.lowerBound]), true))
        rest = after[close.upperBound...]
      } else {
        runs.append((String(after), true))
        rest = ""
      }
    }
    if !rest.isEmpty { runs.append((String(rest), false)) }
    return runs.map { (decodeEntities($0.0), $0.1) }
  }

  static func decodeEntities(_ s: String) -> String {
    s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&amp;", with: "&")
  }

  /// Excerpts saved before the server cleaned them can hold Markdown links and escapes.
  public static func plainExcerpt(_ s: String?) -> String? {
    guard let s else { return nil }
    var t = s
    t = t.replacingOccurrences(of: #"!\[(?:\\.|[^\]\\])*]\([^)]*\)"#, with: " ", options: .regularExpression)
    t = t.replacingOccurrences(of: #"\[((?:\\.|[^\]\\])*)]\([^)]*\)"#, with: "$1", options: .regularExpression)
    t = t.replacingOccurrences(of: #"\\([\\`*_{}\[\]()#+\-.!|<>])"#, with: "$1", options: .regularExpression)
    t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    return t.trimmingCharacters(in: .whitespaces)
  }

  public static func bytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
  }
}
