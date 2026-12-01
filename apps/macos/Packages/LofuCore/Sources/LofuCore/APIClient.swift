import Foundation

/// Where the lofu server is and how to sign in to it.
public struct ServerConfig: Codable, Sendable, Equatable {
  public var server: String
  public var token: String

  public init(server: String, token: String) {
    self.server = ServerConfig.normalizeServer(server)
    self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public var isComplete: Bool { !server.isEmpty && !token.isEmpty }

  public static func normalizeServer(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    while t.hasSuffix("/") { t.removeLast() }
    return t
  }

  /// An absolute URL for a path the server handed out (its image proxy).
  public func absolute(_ path: String) -> String {
    if path.range(of: "^[a-z][a-z0-9+.-]*:", options: [.regularExpression, .caseInsensitive]) != nil {
      return path
    }
    return server + (path.hasPrefix("/") ? path : "/" + path)
  }
}

public enum APIError: Error, LocalizedError, Equatable {
  /// The server couldn't be reached: changes wait in the outbox.
  case offline(String)
  /// The server answered and refused.
  case refused(status: Int, code: String?, message: String)
  case unauthorized
  case notConfigured
  case decoding(String)

  public var errorDescription: String? {
    switch self {
    case .offline(let server): "Can't reach \(server)."
    case .refused(_, _, let message): message
    case .unauthorized: "The server didn't accept this token."
    case .notConfigured: "Set your lofu server in Settings."
    case .decoding(let m): "Unexpected answer from the server: \(m)"
    }
  }

  public var isOffline: Bool {
    if case .offline = self { return true }
    return false
  }
}

/// Sends a request; swapped out in tests.
public protocol HTTPTransport: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
  let session: URLSession
  public init(session: URLSession = .shared) { self.session = session }
  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, res) = try await session.data(for: request)
    guard let http = res as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return (data, http)
  }
}

/// The subset of the lofu API the app uses (packages/shared/src/schemas.ts).
public final class APIClient: Sendable {
  public let config: ServerConfig
  let transport: any HTTPTransport
  public static let searchPage = 60

  public init(config: ServerConfig, transport: any HTTPTransport = URLSessionTransport()) {
    self.config = config
    self.transport = transport
  }

  static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys]
    return e
  }()

  struct Empty: Decodable {}

  func raw(_ method: String, _ path: String, body: Data? = nil, accept: String = "application/json")
    async throws -> (Data, HTTPURLResponse)
  {
    guard config.isComplete else { throw APIError.notConfigured }
    guard let url = URL(string: config.server + path) else { throw APIError.notConfigured }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    req.httpMethod = method
    req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
    req.setValue(accept, forHTTPHeaderField: "Accept")
    if let body {
      req.httpBody = body
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let data: Data
    let res: HTTPURLResponse
    do {
      (data, res) = try await transport.send(req)
    } catch {
      throw APIError.offline(config.server)
    }
    if res.statusCode == 401 { throw APIError.unauthorized }
    if !(200..<300).contains(res.statusCode) {
      let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
      throw APIError.refused(
        status: res.statusCode, code: body?.code, message: body?.error ?? "HTTP \(res.statusCode)")
    }
    return (data, res)
  }

  func request<T: Decodable>(
    _ method: String, _ path: String, body: (any Encodable)? = nil, as: T.Type = T.self
  ) async throws -> T {
    let data = try body.map { try APIClient.encoder.encode($0) }
    let (out, _) = try await raw(method, path, body: data)
    if T.self == Empty.self { return Empty() as! T }
    do {
      return try JSONDecoder().decode(T.self, from: out.isEmpty ? Data("null".utf8) : out)
    } catch {
      throw APIError.decoding(String(describing: error))
    }
  }

  func send(_ method: String, _ path: String, body: (any Encodable)? = nil) async throws {
    _ = try await request(method, path, body: body, as: Empty.self)
  }

  static func q(_ s: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-_.~")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }

  // MARK: Endpoints

  /// Checks a server address and token before they're saved.
  public func check() async throws -> SyncPage {
    try await request("GET", "/v1/sync?since=0&limit=1")
  }

  public func sync(since: Int, limit: Int = 1000) async throws -> SyncPage {
    try await request("GET", "/v1/sync?since=\(since)&limit=\(limit)")
  }

  public struct SearchFilter: Sendable, Equatable {
    public var collectionId: String?
    public var tags: String?
    public var favorite: Bool?
    public var type: BookmarkType?
    public var trashed: Bool?
    public var tz: Int?
    public init(
      collectionId: String? = nil, tags: String? = nil, favorite: Bool? = nil,
      type: BookmarkType? = nil, trashed: Bool? = nil, tz: Int? = nil
    ) {
      self.collectionId = collectionId
      self.tags = tags
      self.favorite = favorite
      self.type = type
      self.trashed = trashed
      self.tz = tz
    }
  }

  public static func searchPath(_ query: String, _ f: SearchFilter, offset: Int) -> String {
    var p = ["q=\(q(query))", "limit=\(searchPage)", "offset=\(offset)"]
    if let tz = f.tz, tz != 0 { p.append("tz=\(tz)") }
    if let t = f.trashed { p.append("trashed=\(t)") }
    if let t = f.type { p.append("type=\(t.rawValue)") }
    if let c = f.collectionId { p.append("collectionId=\(q(c))") }
    if let t = f.tags { p.append("tags=\(q(t))") }
    if f.favorite == true { p.append("favorite=true") }
    return "/v1/search?" + p.joined(separator: "&")
  }

  public func search(_ query: String, filter: SearchFilter = .init(), offset: Int = 0) async throws
    -> SearchResult
  {
    try await request("GET", APIClient.searchPath(query, filter, offset: offset))
  }

  public struct CreateFields: Codable, Sendable, Equatable {
    public var tags: [String]?
    public var collectionId: String?
    public var favorite: Bool?
    public init(tags: [String]? = nil, collectionId: String? = nil, favorite: Bool? = nil) {
      self.tags = tags
      self.collectionId = collectionId
      self.favorite = favorite
    }
  }

  struct CreateBody: Encodable {
    var id: String?
    var url: String
    var tags: [String]?
    var collectionId: String?
    var favorite: Bool?
  }

  /// `created` is false when the URL was already saved (HTTP 200); a new
  /// bookmark, or one brought back from the Trash or a deletion, is 201.
  public func create(url: String, fields: CreateFields = .init(), id: String? = nil) async throws
    -> (bookmark: Bookmark, created: Bool)
  {
    let body = try APIClient.encoder.encode(
      CreateBody(
        id: id, url: url, tags: fields.tags, collectionId: fields.collectionId,
        favorite: fields.favorite))
    let (out, res) = try await raw("POST", "/v1/bookmarks", body: body)
    do {
      return (try JSONDecoder().decode(Bookmark.self, from: out), res.statusCode == 201)
    } catch {
      throw APIError.decoding(String(describing: error))
    }
  }

  public func bookmark(_ id: String) async throws -> Bookmark {
    try await request("GET", "/v1/bookmarks/\(APIClient.q(id))")
  }

  public func update(_ id: String, _ patch: BookmarkPatch) async throws -> Bookmark {
    try await request("PATCH", "/v1/bookmarks/\(APIClient.q(id))", body: patch)
  }

  public func remove(_ id: String) async throws {
    try await send("DELETE", "/v1/bookmarks/\(APIClient.q(id))")
  }

  public func refetch(_ id: String) async throws -> Bookmark {
    try await request("POST", "/v1/bookmarks/\(APIClient.q(id))/refetch")
  }

  struct NameBody: Encodable {
    var id: String?
    var name: String
  }
  struct CollectionItems: Decodable { var items: [BookmarkCollection] }
  struct CollectionPatch: Encodable {
    var name: String?
    var sort: Double?
  }

  public func createCollection(name: String, id: String? = nil) async throws -> BookmarkCollection {
    try await request("POST", "/v1/collections", body: NameBody(id: id, name: name))
  }

  public func collections() async throws -> [BookmarkCollection] {
    let list: CollectionItems = try await request("GET", "/v1/collections")
    return list.items
  }

  public func updateCollection(_ id: String, name: String? = nil, sort: Double? = nil) async throws
    -> BookmarkCollection
  {
    try await request(
      "PATCH", "/v1/collections/\(APIClient.q(id))", body: CollectionPatch(name: name, sort: sort))
  }

  public func removeCollection(_ id: String) async throws {
    try await send("DELETE", "/v1/collections/\(APIClient.q(id))")
  }

  struct RenameBody: Encodable {
    var from: String
    var to: String
  }

  public func renameTag(from: String, to: String) async throws {
    _ = try await request("POST", "/v1/tags/rename", body: RenameBody(from: from, to: to), as: TagChange.self)
  }

  public func removeTag(_ name: String) async throws {
    _ = try await request("DELETE", "/v1/tags/\(APIClient.q(name))", as: TagChange.self)
  }

  public func settings() async throws -> SharedSettings {
    try await request("GET", "/v1/settings")
  }

  public func updateSettings(_ s: SharedSettings) async throws -> SharedSettings {
    try await request("PATCH", "/v1/settings", body: s)
  }

  /// The saved text as Markdown, with its images and formulas (paths absolute).
  public func article(_ id: String) async throws -> BookmarkWithContent {
    var a: BookmarkWithContent = try await request(
      "GET", "/v1/bookmarks/\(APIClient.q(id))?content=markdown")
    a.images = a.images?.map { i in
      var i = i
      i.proxy = i.proxy.map(config.absolute)
      return i
    }
    a.formulas = a.formulas?.map { f in
      var f = f
      f.src = config.absolute(f.src)
      return f
    }
    return a
  }

  /// The saved text as HTML (`/content?format=html`), for clients that want it.
  public func articleHTML(_ id: String) async throws -> String {
    let (data, _) = try await raw(
      "GET", "/v1/bookmarks/\(APIClient.q(id))/content?format=html", accept: "text/html")
    return String(decoding: data, as: UTF8.self)
  }

  public func highlights(_ bookmarkId: String) async throws -> [Highlight] {
    let list: HighlightList = try await request(
      "GET", "/v1/bookmarks/\(APIClient.q(bookmarkId))/highlights")
    return list.items
  }

  struct HighlightBody: Encodable {
    var id: String?
    var quote: String
    var prefix: String
    var suffix: String
  }

  public func addHighlight(_ bookmarkId: String, _ q: TextQuote, id: String? = nil) async throws
    -> Highlight
  {
    try await request(
      "POST", "/v1/bookmarks/\(APIClient.q(bookmarkId))/highlights",
      body: HighlightBody(id: id, quote: q.quote, prefix: q.prefix, suffix: q.suffix))
  }

  public func removeHighlight(_ id: String) async throws {
    try await send("DELETE", "/v1/highlights/\(APIClient.q(id))")
  }

  /// Bytes from an absolute URL (images), with the token only for the server's own.
  public func download(_ url: URL) async throws -> (Data, String?) {
    var req = URLRequest(url: url, timeoutInterval: 30)
    if url.absoluteString.hasPrefix(config.server + "/") {
      req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
    }
    let (data, res): (Data, HTTPURLResponse)
    do {
      (data, res) = try await transport.send(req)
    } catch {
      throw APIError.offline(url.host() ?? config.server)
    }
    guard (200..<300).contains(res.statusCode) else {
      throw APIError.refused(status: res.statusCode, code: nil, message: "HTTP \(res.statusCode)")
    }
    return (data, res.value(forHTTPHeaderField: "Content-Type"))
  }
}
