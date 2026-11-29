import Foundation

// The subset of the lofu API the app uses. Shapes follow
// `packages/shared/src/schemas.ts`; fields older servers leave out decode to
// their defaults so a mirror never fails on one missing key.

public enum BookmarkType: String, Codable, Sendable, CaseIterable, Hashable {
  case article, video, image, audio, document, link

  /// As the library names a source of one kind.
  public var title: String {
    switch self {
    case .article: "Articles"
    case .video: "Videos"
    case .image: "Images"
    case .audio: "Audio"
    case .document: "Documents"
    case .link: "Links"
    }
  }

  /// SF Symbol, as `apps/reader/lib/filters.ts` `typeChoices`.
  public var symbol: String {
    switch self {
    case .article: "doc.plaintext"
    case .video: "play.rectangle"
    case .image: "photo"
    case .audio: "waveform"
    case .document: "doc.richtext"
    case .link: "link"
    }
  }

  /// The order of `typeChoices`.
  public static let ordered: [BookmarkType] = [.article, .video, .image, .audio, .document, .link]
}

public enum ContentStatus: String, Codable, Sendable, Hashable {
  case pending, ok, failed, skipped
}

public struct Bookmark: Codable, Sendable, Hashable, Identifiable {
  public var id: String
  public var url: String
  public var title: String
  public var excerpt: String?
  public var note: String?
  public var coverUrl: String?
  public var coverProxy: String?
  public var faviconUrl: String?
  public var domain: String
  public var type: BookmarkType
  public var tags: [String]
  public var collectionId: String?
  public var favorite: Bool
  public var trashed: Bool
  public var readProgress: Double
  public var wordCount: Int?
  public var contentStatus: ContentStatus
  public var contentError: String?
  /// Its place in the manual order; older servers send none (`manualKey`).
  public var sort: Double?
  public var createdAt: String
  public var updatedAt: String
  public var deletedAt: String?
  public var seq: Int

  public init(
    id: String, url: String, title: String = "", excerpt: String? = nil, note: String? = nil,
    coverUrl: String? = nil, coverProxy: String? = nil, faviconUrl: String? = nil,
    domain: String = "", type: BookmarkType = .link, tags: [String] = [],
    collectionId: String? = nil, favorite: Bool = false, trashed: Bool = false,
    readProgress: Double = 0, wordCount: Int? = nil, contentStatus: ContentStatus = .pending,
    contentError: String? = nil, sort: Double? = nil, createdAt: String, updatedAt: String? = nil,
    deletedAt: String? = nil, seq: Int = 0
  ) {
    self.id = id
    self.url = url
    self.title = title
    self.excerpt = excerpt
    self.note = note
    self.coverUrl = coverUrl
    self.coverProxy = coverProxy
    self.faviconUrl = faviconUrl
    self.domain = domain
    self.type = type
    self.tags = tags
    self.collectionId = collectionId
    self.favorite = favorite
    self.trashed = trashed
    self.readProgress = readProgress
    self.wordCount = wordCount
    self.contentStatus = contentStatus
    self.contentError = contentError
    self.sort = sort
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
    self.deletedAt = deletedAt
    self.seq = seq
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    url = try c.decode(String.self, forKey: .url)
    title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
    excerpt = try c.decodeIfPresent(String.self, forKey: .excerpt)
    note = try c.decodeIfPresent(String.self, forKey: .note)
    coverUrl = try c.decodeIfPresent(String.self, forKey: .coverUrl)
    coverProxy = try c.decodeIfPresent(String.self, forKey: .coverProxy)
    faviconUrl = try c.decodeIfPresent(String.self, forKey: .faviconUrl)
    domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
    type = (try? c.decodeIfPresent(BookmarkType.self, forKey: .type)) ?? .link
    tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    collectionId = try c.decodeIfPresent(String.self, forKey: .collectionId)
    favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
    // Servers from before the Trash called it `archived`.
    trashed = try c.decodeIfPresent(Bool.self, forKey: .trashed) ?? false
    readProgress = try c.decodeIfPresent(Double.self, forKey: .readProgress) ?? 0
    wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount)
    contentStatus =
      (try? c.decodeIfPresent(ContentStatus.self, forKey: .contentStatus)) ?? .pending
    contentError = try c.decodeIfPresent(String.self, forKey: .contentError)
    sort = try c.decodeIfPresent(Double.self, forKey: .sort)
    createdAt = try c.decode(String.self, forKey: .createdAt)
    updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? createdAt
    deletedAt = try c.decodeIfPresent(String.self, forKey: .deletedAt)
    seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
  }

  /// Read: what the cards mark *Read* (`isUnread` in filters.ts).
  public var isUnread: Bool { readProgress < 0.98 }

  /// A bookmark's name: its title, or its address without the scheme.
  public var displayTitle: String {
    if !title.isEmpty { return title }
    return url.replacingOccurrences(
      of: #"^https?://(www\.)?"#, with: "", options: [.regularExpression])
  }

  public var site: String {
    domain.hasPrefix("www.") ? String(domain.dropFirst(4)) : domain
  }

  public var createdDate: Date { ISODate.parse(createdAt) ?? .distantPast }
}

public struct BookmarkCollection: Codable, Sendable, Hashable, Identifiable {
  public var id: String
  public var name: String
  public var parentId: String?
  public var sort: Double
  public var color: String?
  public var deletedAt: String?
  public var seq: Int

  public init(
    id: String, name: String, parentId: String? = nil, sort: Double = 0, color: String? = nil,
    deletedAt: String? = nil, seq: Int = 0
  ) {
    self.id = id
    self.name = name
    self.parentId = parentId
    self.sort = sort
    self.color = color
    self.deletedAt = deletedAt
    self.seq = seq
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
    sort = try c.decodeIfPresent(Double.self, forKey: .sort) ?? 0
    color = try c.decodeIfPresent(String.self, forKey: .color)
    deletedAt = try c.decodeIfPresent(String.self, forKey: .deletedAt)
    seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
  }
}

public struct Highlight: Codable, Sendable, Hashable, Identifiable {
  public var id: String
  public var bookmarkId: String
  public var quote: String
  public var prefix: String
  public var suffix: String
  public var note: String?
  public var color: String?
  public var createdAt: String?
  public var deletedAt: String?
  public var seq: Int?

  public init(
    id: String, bookmarkId: String, quote: String, prefix: String = "", suffix: String = "",
    note: String? = nil, color: String? = nil, createdAt: String? = nil, deletedAt: String? = nil,
    seq: Int? = nil
  ) {
    self.id = id
    self.bookmarkId = bookmarkId
    self.quote = quote
    self.prefix = prefix
    self.suffix = suffix
    self.note = note
    self.color = color
    self.createdAt = createdAt
    self.deletedAt = deletedAt
    self.seq = seq
  }

  public var textQuote: TextQuote { TextQuote(quote: quote, prefix: prefix, suffix: suffix) }
}

public struct SyncPage: Codable, Sendable {
  public var cursor: Int
  public var hasMore: Bool
  public var bookmarks: [Bookmark]
  public var collections: [BookmarkCollection]
  public var highlights: [Highlight]
  /// The server database's identity; older servers send none.
  public var generation: String?
  public var serverSeq: Int?

  public init(
    cursor: Int, hasMore: Bool = false, bookmarks: [Bookmark] = [], collections: [BookmarkCollection] = [],
    highlights: [Highlight] = [], generation: String? = nil, serverSeq: Int? = nil
  ) {
    self.cursor = cursor
    self.hasMore = hasMore
    self.bookmarks = bookmarks
    self.collections = collections
    self.highlights = highlights
    self.generation = generation
    self.serverSeq = serverSeq
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    cursor = try c.decode(Int.self, forKey: .cursor)
    hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    bookmarks = try c.decodeIfPresent([Bookmark].self, forKey: .bookmarks) ?? []
    collections = try c.decodeIfPresent([BookmarkCollection].self, forKey: .collections) ?? []
    highlights = try c.decodeIfPresent([Highlight].self, forKey: .highlights) ?? []
    generation = try c.decodeIfPresent(String.self, forKey: .generation)
    serverSeq = try c.decodeIfPresent(Int.self, forKey: .serverSeq)
  }
}

/// An image of an article (`ContentImage`).
public struct ArticleImage: Codable, Sendable, Hashable {
  public var src: String
  public var width: Int?
  public var height: Int?
  /// Relative to the server (as the API sends it), or null.
  public var proxy: String?

  public init(src: String, width: Int? = nil, height: Int? = nil, proxy: String? = nil) {
    self.src = src
    self.width = width
    self.height = height
    self.proxy = proxy
  }
}

/// A formula drawn by the server (`ContentFormula`).
public struct ArticleFormula: Codable, Sendable, Hashable {
  public var tex: String
  public var display: Bool
  public var width: Int
  public var height: Int
  public var depth: Int
  /// Relative to the server; add `&c=<rrggbb>` for its ink.
  public var src: String

  public init(
    tex: String, display: Bool = true, width: Int, height: Int, depth: Int = 0, src: String
  ) {
    self.tex = tex
    self.display = display
    self.width = width
    self.height = height
    self.depth = depth
    self.src = src
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    tex = try c.decode(String.self, forKey: .tex)
    display = try c.decodeIfPresent(Bool.self, forKey: .display) ?? true
    width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
    height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
    depth = try c.decodeIfPresent(Int.self, forKey: .depth) ?? 0
    src = try c.decode(String.self, forKey: .src)
  }

  /// The URL of the picture in an ink (`formulaUrl` in api.ts).
  public func url(ink: String) -> String {
    "\(src)&c=\(ink.replacingOccurrences(of: "#", with: ""))"
  }
}

/// `GET /v1/bookmarks/{id}?content=markdown`.
public struct BookmarkWithContent: Decodable, Sendable {
  public var bookmark: Bookmark
  public var content: String?
  public var contentFormat: String?
  public var images: [ArticleImage]?
  public var formulas: [ArticleFormula]?
  public var highlights: [Highlight]?

  enum CodingKeys: String, CodingKey {
    case content, contentFormat, images, formulas, highlights
  }

  public init(from decoder: any Decoder) throws {
    bookmark = try Bookmark(from: decoder)
    let c = try decoder.container(keyedBy: CodingKeys.self)
    content = try c.decodeIfPresent(String.self, forKey: .content)
    contentFormat = try c.decodeIfPresent(String.self, forKey: .contentFormat)
    images = try c.decodeIfPresent([ArticleImage].self, forKey: .images)
    formulas = try c.decodeIfPresent([ArticleFormula].self, forKey: .formulas)
    highlights = try c.decodeIfPresent([Highlight].self, forKey: .highlights)
  }
}

public struct SearchHit: Codable, Sendable, Hashable, Identifiable {
  public var bookmark: Bookmark
  /// Matched content with `<mark>` around hits.
  public var snippet: String?
  public var id: String { bookmark.id }

  public init(bookmark: Bookmark, snippet: String? = nil) {
    self.bookmark = bookmark
    self.snippet = snippet
  }
}

public struct SearchResult: Codable, Sendable {
  public var hits: [SearchHit]
  public var estimatedTotal: Int?
  public var engine: String?

  public init(hits: [SearchHit], estimatedTotal: Int? = nil, engine: String? = nil) {
    self.hits = hits
    self.estimatedTotal = estimatedTotal
    self.engine = engine
  }
}

public struct HighlightList: Codable, Sendable {
  public var items: [Highlight]
}

public struct TagChange: Codable, Sendable {
  public var updated: Int
}

/// Settings kept on the server for every device.
public struct SharedSettings: Codable, Sendable, Equatable {
  public var skipDomains: [String]
  public init(skipDomains: [String]) { self.skipDomains = skipDomains }
}

public struct APIErrorBody: Codable, Sendable {
  public var error: String?
  public var code: String?
}

/// A partial update of a bookmark (`UpdateBookmark`). `nil` leaves a field
/// alone; `.some(nil)` (for the nullable ones) clears it.
public struct BookmarkPatch: Codable, Sendable, Equatable {
  public var title: String?
  public var note: String??
  public var tags: [String]?
  public var collectionId: String??
  public var favorite: Bool?
  public var trashed: Bool?
  public var readProgress: Double?
  public var sort: Double?

  public init(
    title: String? = nil, note: String?? = nil, tags: [String]? = nil,
    collectionId: String?? = nil, favorite: Bool? = nil, trashed: Bool? = nil,
    readProgress: Double? = nil, sort: Double? = nil
  ) {
    self.title = title
    self.note = note
    self.tags = tags
    self.collectionId = collectionId
    self.favorite = favorite
    self.trashed = trashed
    self.readProgress = readProgress
    self.sort = sort
  }

  enum CodingKeys: String, CodingKey {
    case title, note, tags, collectionId, favorite, trashed, readProgress, sort
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    if c.contains(.note) {
      note = .some(try c.decodeNil(forKey: .note) ? nil : try c.decode(String.self, forKey: .note))
    }
    tags = try c.decodeIfPresent([String].self, forKey: .tags)
    if c.contains(.collectionId) {
      collectionId = .some(
        try c.decodeNil(forKey: .collectionId)
          ? nil : try c.decode(String.self, forKey: .collectionId))
    }
    favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite)
    trashed = try c.decodeIfPresent(Bool.self, forKey: .trashed)
    readProgress = try c.decodeIfPresent(Double.self, forKey: .readProgress)
    sort = try c.decodeIfPresent(Double.self, forKey: .sort)
  }

  /// Explicit `null` for cleared fields: the server reads a missing key as "leave it".
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encodeIfPresent(title, forKey: .title)
    if let note {
      if let n = note { try c.encode(n, forKey: .note) } else { try c.encodeNil(forKey: .note) }
    }
    try c.encodeIfPresent(tags, forKey: .tags)
    if let collectionId {
      if let v = collectionId {
        try c.encode(v, forKey: .collectionId)
      } else {
        try c.encodeNil(forKey: .collectionId)
      }
    }
    try c.encodeIfPresent(favorite, forKey: .favorite)
    try c.encodeIfPresent(trashed, forKey: .trashed)
    try c.encodeIfPresent(readProgress, forKey: .readProgress)
    try c.encodeIfPresent(sort, forKey: .sort)
  }

  /// `later` applied over this one (consecutive edits merge in the outbox).
  public func merged(with later: BookmarkPatch) -> BookmarkPatch {
    var p = self
    if let v = later.title { p.title = v }
    if let v = later.note { p.note = .some(v) }
    if let v = later.tags { p.tags = v }
    if let v = later.collectionId { p.collectionId = .some(v) }
    if let v = later.favorite { p.favorite = v }
    if let v = later.trashed { p.trashed = v }
    if let v = later.readProgress { p.readProgress = v }
    if let v = later.sort { p.sort = v }
    return p
  }

  public var isEmpty: Bool { self == BookmarkPatch() }
}

extension Bookmark {
  /// The bookmark with `patch` applied locally.
  public func applying(_ patch: BookmarkPatch) -> Bookmark {
    var b = self
    if let v = patch.title { b.title = v }
    if let v = patch.note { b.note = v }
    if let v = patch.tags { b.tags = v }
    if let v = patch.collectionId { b.collectionId = v }
    if let v = patch.favorite { b.favorite = v }
    if let v = patch.trashed { b.trashed = v }
    if let v = patch.readProgress { b.readProgress = v }
    if let v = patch.sort { b.sort = v }
    return b
  }
}

/// ISO-8601 with or without fractional seconds, as the server writes them.
public enum ISODate {
  nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()
  private static let lock = NSLock()

  public static func parse(_ s: String) -> Date? {
    lock.lock()
    defer { lock.unlock() }
    return fractional.date(from: s) ?? plain.date(from: s)
  }

  public static func string(_ d: Date) -> String {
    lock.lock()
    defer { lock.unlock() }
    return fractional.string(from: d)
  }
}

/// A UUIDv7-layout id for things made offline (time first, so ids sort by when made).
public func newId(now: Date = Date()) -> String {
  let ms = UInt64(max(0, now.timeIntervalSince1970 * 1000))
  var bytes = [UInt8](repeating: 0, count: 16)
  for i in 0..<6 { bytes[i] = UInt8((ms >> (8 * (5 - UInt64(i)))) & 0xff) }
  for i in 6..<16 { bytes[i] = UInt8.random(in: 0...255) }
  bytes[6] = (bytes[6] & 0x0f) | 0x70
  bytes[8] = (bytes[8] & 0x3f) | 0x80
  let hex = bytes.map { String(format: "%02x", $0) }.joined()
  let a = hex.startIndex
  func s(_ from: Int, _ to: Int) -> Substring {
    hex[hex.index(a, offsetBy: from)..<hex.index(a, offsetBy: to)]
  }
  return "\(s(0, 8))-\(s(8, 12))-\(s(12, 16))-\(s(16, 20))-\(s(20, 32))"
}
