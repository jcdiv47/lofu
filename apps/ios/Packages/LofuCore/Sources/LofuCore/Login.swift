import Foundation
import Security

/// The server address and API token. Kept in a Keychain group the app and
/// its share extension share, under the same item the Native Shell app wrote
/// (service `app.lofu.reader`, account `login`, JSON `{server, token}`), so a
/// login carries over. The group's name is in both Info.plists
/// (`LofuKeychainGroup`).
public struct Login: Codable, Sendable, Equatable {
  public var server: String
  public var token: String

  public init(server: String, token: String) {
    self.server = Login.normalize(server)
    self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The address without blanks or trailing slashes; `http://` added when no scheme was typed.
  public static func normalize(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    while t.hasSuffix("/") { t.removeLast() }
    if !t.isEmpty, t.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) == nil {
      t = "http://\(t)"
    }
    return t
  }

  public var isComplete: Bool { !server.isEmpty && !token.isEmpty }
}

/// Reads and writes the login in the Keychain.
public struct LoginStore: Sendable {
  public static let service = "app.lofu.reader"
  public static let account = "login"

  /// The shared access group; nil keeps the item in the app's own group.
  public let group: String?

  public init(group: String?) {
    self.group = group?.isEmpty == false ? group : nil
  }

  /// The group named in the bundle's Info.plist (`LofuKeychainGroup`).
  public static func fromBundle(_ bundle: Bundle = .main) -> LoginStore {
    LoginStore(group: bundle.object(forInfoDictionaryKey: "LofuKeychainGroup") as? String)
  }

  private func base(group: String?) -> [CFString: Any] {
    var q: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: LoginStore.service,
      kSecAttrAccount: LoginStore.account,
    ]
    if let group { q[kSecAttrAccessGroup] = group }
    return q
  }

  public func load() -> Login? {
    // The shared group first, then the app's own (a build without the group).
    for g in [group, nil] as [String?] {
      var q = base(group: g)
      q[kSecReturnData] = true
      q[kSecMatchLimit] = kSecMatchLimitOne
      var out: CFTypeRef?
      if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
        let login = try? JSONDecoder().decode(Login.self, from: data), login.isComplete
      {
        return login
      }
      if group == nil { break }
    }
    return nil
  }

  /// Saves the login; returns whether the Keychain took it.
  @discardableResult
  public func save(_ login: Login) -> Bool {
    guard let data = try? JSONEncoder().encode(login) else { return false }
    for g in [group, nil] as [String?] {
      let q = base(group: g)
      let attrs: [CFString: Any] = [
        kSecValueData: data,
        kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
      ]
      var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
      if status == errSecItemNotFound {
        var add = q
        for (k, v) in attrs { add[k] = v }
        status = SecItemAdd(add as CFDictionary, nil)
      }
      if status == errSecSuccess { return true }
      if group == nil { break }
    }
    return false
  }

  public func clear() {
    SecItemDelete(base(group: group) as CFDictionary)
    if group != nil { SecItemDelete(base(group: nil) as CFDictionary) }
  }
}
