import Foundation

/// Why a request failed: the server couldn't be reached (changes wait in the
/// outbox), or it answered and refused (the change is undone).
public enum APIError: LocalizedError, Equatable, Sendable {
  case offline(String)
  case unauthorized
  case refused(status: Int, message: String, code: String?)
  case notConfigured
  case badResponse

  public var errorDescription: String? {
    switch self {
    case .offline(let server): "Can't reach \(server)."
    case .unauthorized: "The server didn't accept this token."
    case .refused(_, let message, _): message
    case .notConfigured: "Set your lofu server in Settings."
    case .badResponse: "The server's answer couldn't be read."
    }
  }

  public var isOffline: Bool {
    if case .offline = self { return true }
    return false
  }
}

/// Sends requests; injectable so tests can answer without a server.
public protocol HTTPTransport: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
  public let session: URLSession
  public init(session: URLSession = .shared) { self.session = session }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return (data, http)
  }
}

/// The subset of the lofu API the app uses (shapes from packages/shared/src/schemas.ts).
public struct APIClient: Sendable {
  public var login: Login
  public let transport: HTTPTransport
  /// Search results come in pages of this many.
  public static let searchPage = 60

  public init(login: Login, transport: HTTPTransport = URLSessionTransport()) {
    self.login = login
    self.transport = transport
  }

  /// An absolute URL for a path the server handed out (its image proxy).
  public func absolute(_ path: String) -> String {
    path.hasPrefix("/") ? "\(login.server)\(path)" : path
  }

  static let decoder = JSONDecoder()
  static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys]
    return e
  }()

  struct ServerError: Decodable {
    let error: String
    let code: String?
  }

  public func data(_ method: String, _ path: String, body: Data? = nil, timeout: TimeInterval = 30)
    async throws -> Data
  {
    guard login.isComplete, let url = URL(string: "\(login.server)\(path)") else {
      throw APIError.notConfigured
    }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = method
    req.setValue("Bearer \(login.token)", forHTTPHeaderField: "authorization")
    if let body {
      req.httpBody = body
      req.setValue("application/json", forHTTPHeaderField: "content-type")
    }
    let data: Data
    let res: HTTPURLResponse
    do {
      (data, res) = try await transport.send(req)
    } catch {
      throw APIError.offline(login.server)
    }
    guard (200..<300).contains(res.statusCode) else {
      if res.statusCode == 401 { throw APIError.unauthorized }
      let e = try? APIClient.decoder.decode(ServerError.self, from: data)
      throw APIError.refused(
        status: res.statusCode, message: e?.error ?? "HTTP \(res.statusCode)", code: e?.code)
    }
    return data
  }

  public func request<T: Decodable>(
    _ method: String, _ path: String, body: (some Encodable)? = Optional<Int>.none,
    as: T.Type = T.self
  ) async throws -> T {
    let encoded = try body.map { try APIClient.encoder.encode($0) }
    let data = try await data(method, path, body: encoded)
    do {
      return try APIClient.decoder.decode(T.self, from: data)
    } catch {
      throw APIError.badResponse
    }
  }

  func send(_ method: String, _ path: String, body: (some Encodable)? = Optional<Int>.none)
    async throws
  {
    let encoded = try body.map { try APIClient.encoder.encode($0) }
    _ = try await data(method, path, body: encoded)
  }

  static func q(_ s: String) -> String {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=+?#/:")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }

  static func pathComponent(_ s: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/?#")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }

  // MARK: Endpoints

  /// Checks an address and token before they're saved.
  public func check() async throws {
    _ = try await request("GET", "/v1/sync?since=0&limit=1", as: SyncPage.self)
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
    /// Minutes east of UTC, where the query's `created:` days start.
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

  public static func searchPath(_ query: String, filter: SearchFilter, offset: Int) -> String {
    var params = ["q=\(q(query))", "limit=\(searchPage)", "offset=\(offset)"]
    if let tz = filter.tz, tz != 0 { params.append("tz=\(tz)") }
    if let t = filter.trashed { params.append("trashed=\(t)") }
    if let t = filter.type { params.append("type=\(t.rawValue)") }
    if let c = filter.collectionId { params.append("collectionId=\(q(c))") }
    if let t = filter.tags { params.append("tags=\(q(t))") }
    if filter.favorite == true { params.append("favorite=true") }
    return "/v1/search?" + params.joined(separator: "&")
  }

  public func search(_ query: String, filter: SearchFilter, offset: Int = 0) async throws
    -> SearchResult
  {
    try await request("GET", APIClient.searchPath(query, filter: filter, offset: offset))
  }

  public struct CreateFields: Codable, Sendable, Hashable {
    public var id: String?
    public var tags: [String]?
    public var collectionId: String?
    public var favorite: Bool?
    public init(
      id: String? = nil, tags: [String]? = nil, collectionId: String? = nil, favorite: Bool? = nil
    ) {
      self.id = id
      self.tags = tags
      self.collectionId = collectionId
      self.favorite = favorite
    }
  }

  struct CreateBody: Encodable {
    let url: String
    let fields: CreateFields
    enum K: String, CodingKey { case url, id, tags, collectionId, favorite }
    func encode(to encoder: Encoder) throws {
      var c = encoder.container(keyedBy: K.self)
      try c.encode(url, forKey: .url)
      try c.encodeIfPresent(fields.id, forKey: .id)
      try c.encodeIfPresent(fields.tags, forKey: .tags)
      try c.encodeIfPresent(fields.collectionId, forKey: .collectionId)
      try c.encodeIfPresent(fields.favorite, forKey: .favorite)
    }
  }

  /// Saves a URL; the server reads the page afterwards. `created` is false when
  /// it was already saved (200 rather than 201).
  public func create(_ url: String, fields: CreateFields = CreateFields()) async throws -> (
    bookmark: Bookmark, created: Bool
  ) {
    guard login.isComplete, let endpoint = URL(string: "\(login.server)/v1/bookmarks") else {
      throw APIError.notConfigured
    }
    var req = URLRequest(url: endpoint, timeoutInterval: 30)
    req.httpMethod = "POST"
    req.setValue("Bearer \(login.token)", forHTTPHeaderField: "authorization")
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.httpBody = try APIClient.encoder.encode(CreateBody(url: url, fields: fields))
    let data: Data
    let res: HTTPURLResponse
    do {
      (data, res) = try await transport.send(req)
    } catch {
      throw APIError.offline(login.server)
    }
    guard (200..<300).contains(res.statusCode) else {
      if res.statusCode == 401 { throw APIError.unauthorized }
      let e = try? APIClient.decoder.decode(ServerError.self, from: data)
      throw APIError.refused(
        status: res.statusCode, message: e?.error ?? "The server answered HTTP \(res.statusCode).",
        code: e?.code)
    }
    guard let b = try? APIClient.decoder.decode(Bookmark.self, from: data) else {
      throw APIError.badResponse
    }
    return (b, res.statusCode == 201)
  }

  public func bookmark(_ id: String) async throws -> Bookmark {
    try await request("GET", "/v1/bookmarks/\(Self.pathComponent(id))")
  }

  @discardableResult
  public func update(_ id: String, _ patch: BookmarkPatch) async throws -> Bookmark {
    try await request("PATCH", "/v1/bookmarks/\(Self.pathComponent(id))", body: patch)
  }

  /// Deletes for good (the server keeps a tombstone for sync).
  public func remove(_ id: String) async throws {
    try await send("DELETE", "/v1/bookmarks/\(Self.pathComponent(id))")
  }

  public func refetch(_ id: String) async throws -> Bookmark {
    try await request("POST", "/v1/bookmarks/\(Self.pathComponent(id))/refetch")
  }

  public func createCollection(id: String?, name: String) async throws -> Collection {
    struct Body: Encodable {
      let id: String?
      let name: String
    }
    return try await request("POST", "/v1/collections", body: Body(id: id, name: name))
  }

  public struct CollectionPatch: Codable, Sendable, Hashable {
    public var name: String?
    public var sort: Double?
    public init(name: String? = nil, sort: Double? = nil) {
      self.name = name
      self.sort = sort
    }
  }

  @discardableResult
  public func updateCollection(_ id: String, _ patch: CollectionPatch) async throws -> Collection {
    try await request("PATCH", "/v1/collections/\(Self.pathComponent(id))", body: patch)
  }

  public func removeCollection(_ id: String) async throws {
    try await send("DELETE", "/v1/collections/\(Self.pathComponent(id))")
  }

  public func renameTag(from: String, to: String) async throws {
    try await send("POST", "/v1/tags/rename", body: ["from": from, "to": to])
  }

  public func removeTag(_ name: String) async throws {
    try await send("DELETE", "/v1/tags/\(Self.pathComponent(name))")
  }

  public func settings() async throws -> SharedSettings {
    try await request("GET", "/v1/settings")
  }

  public func updateSettings(skipDomains: [String]) async throws -> SharedSettings {
    try await request("PATCH", "/v1/settings", body: SharedSettings(skipDomains: skipDomains))
  }

  struct ArticleResponse: Decodable {
    let content: String?
    let images: [ContentImage]?
    let formulas: [ContentFormula]?
  }

  /// The saved text as Markdown, with its images and formulas (URLs made absolute).
  public func article(_ id: String) async throws -> Article {
    let r: ArticleResponse = try await request(
      "GET", "/v1/bookmarks/\(Self.pathComponent(id))?content=markdown")
    return Article(
      markdown: r.content,
      images: (r.images ?? []).map { i in
        var i = i
        i.proxy = i.proxy.map(absolute)
        return i
      },
      formulas: (r.formulas ?? []).map { f in
        var f = f
        f.src = absolute(f.src)
        return f
      })
  }

  public func highlights(_ bookmarkId: String) async throws -> [Highlight] {
    struct Items: Decodable { let items: [Highlight] }
    let r: Items = try await request(
      "GET", "/v1/bookmarks/\(Self.pathComponent(bookmarkId))/highlights")
    return r.items
  }

  public func addHighlight(_ h: Highlight) async throws -> Highlight {
    struct Body: Encodable {
      let id: String
      let quote: String
      let prefix: String
      let suffix: String
    }
    return try await request(
      "POST", "/v1/bookmarks/\(Self.pathComponent(h.bookmarkId))/highlights",
      body: Body(id: h.id, quote: h.quote, prefix: h.prefix, suffix: h.suffix))
  }

  public func removeHighlight(_ id: String) async throws {
    try await send("DELETE", "/v1/highlights/\(Self.pathComponent(id))")
  }
}
