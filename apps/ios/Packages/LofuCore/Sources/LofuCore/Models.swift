import Foundation

/// The kinds of page the server tells apart (`BookmarkType` in packages/shared/src/schemas.ts).
public enum BookmarkType: String, Codable, CaseIterable, Sendable, Hashable {
  case article, video, image, audio, document, link

  /// As the library names them.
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

  /// SF Symbol, as `typeChoices` in apps/reader/lib/filters.ts.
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
}

public enum ContentStatus: String, Codable, Sendable, Hashable {
  case pending, ok, failed, skipped
}

/// A bookmark as the server sends it (`Bookmark` in packages/shared/src/schemas.ts).
/// Fields newer servers added decode as absent from older ones.
public struct Bookmark: Codable, Sendable, Hashable, Identifiable {
  public var id: String
  public var url: String
  public var title: String
  public var excerpt: String?
  public var note: String?
  public var coverUrl: String?
  /// The cover through the server's image proxy (a path), for sites that refuse hotlinks.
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
  /// Its place in its collection's manual order; `manualKey` stands in when absent.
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

  enum CodingKeys: String, CodingKey {
    case id, url, title, excerpt, note, coverUrl, coverProxy, faviconUrl, domain, type, tags,
      collectionId, favorite, trashed, readProgress, wordCount, contentStatus, contentError, sort,
      createdAt, updatedAt, deletedAt, seq
  }

  public init(from decoder: Decoder) throws {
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
    trashed = try c.decodeIfPresent(Bool.self, forKey: .trashed) ?? false
    readProgress = try c.decodeIfPresent(Double.self, forKey: .readProgress) ?? 0
    wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount)
    contentStatus = (try? c.decodeIfPresent(ContentStatus.self, forKey: .contentStatus)) ?? .pending
    contentError = try c.decodeIfPresent(String.self, forKey: .contentError)
    sort = try c.decodeIfPresent(Double.self, forKey: .sort)
    createdAt = try c.decode(String.self, forKey: .createdAt)
    updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? createdAt
    deletedAt = try c.decodeIfPresent(String.self, forKey: .deletedAt)
    seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
  }

  /// Not yet read to the end (what the cards mark *Read*).
  public var isUnread: Bool { readProgress < 0.98 }

  /// Its name: its title, or its address without the scheme.
  public var displayTitle: String {
    if !title.isEmpty { return title }
    return url.replacingOccurrences(
      of: "^https?://(www\\.)?", with: "", options: [.regularExpression, .caseInsensitive])
  }

  /// Its site, without `www.`.
  public var site: String {
    domain.hasPrefix("www.") ? String(domain.dropFirst(4)) : domain
  }

  /// When it was saved.
  public var created: Date { ISODate.parse(createdAt) ?? .distantPast }
}

/// A change to a bookmark (`UpdateBookmark`); nil fields are left alone.
/// `note`/`collectionId` use a double optional: `.some(nil)` clears.
public struct BookmarkPatch: Codable, Sendable, Hashable {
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

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    if c.contains(.note) { note = .some(try c.decodeIfPresent(String.self, forKey: .note)) }
    tags = try c.decodeIfPresent([String].self, forKey: .tags)
    if c.contains(.collectionId) {
      collectionId = .some(try c.decodeIfPresent(String.self, forKey: .collectionId))
    }
    favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite)
    trashed = try c.decodeIfPresent(Bool.self, forKey: .trashed)
    readProgress = try c.decodeIfPresent(Double.self, forKey: .readProgress)
    sort = try c.decodeIfPresent(Double.self, forKey: .sort)
  }

  /// Writes `null` for a cleared note or collection, and leaves out what's unchanged.
  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encodeIfPresent(title, forKey: .title)
    if let note { try c.encode(note, forKey: .note) }
    try c.encodeIfPresent(tags, forKey: .tags)
    if let collectionId { try c.encode(collectionId, forKey: .collectionId) }
    try c.encodeIfPresent(favorite, forKey: .favorite)
    try c.encodeIfPresent(trashed, forKey: .trashed)
    try c.encodeIfPresent(readProgress, forKey: .readProgress)
    try c.encodeIfPresent(sort, forKey: .sort)
  }

  /// This patch, then `later` over it.
  public func merged(with later: BookmarkPatch) -> BookmarkPatch {
    var p = self
    if let v = later.title { p.title = v }
    if let v = later.note { p.note = v }
    if let v = later.tags { p.tags = v }
    if let v = later.collectionId { p.collectionId = v }
    if let v = later.favorite { p.favorite = v }
    if let v = later.trashed { p.trashed = v }
    if let v = later.readProgress { p.readProgress = v }
    if let v = later.sort { p.sort = v }
    return p
  }

  public func applied(to b: Bookmark) -> Bookmark {
    var b = b
    if let v = title { b.title = v }
    if let v = note { b.note = v }
    if let v = tags { b.tags = v }
    if let v = collectionId { b.collectionId = v }
    if let v = favorite { b.favorite = v }
    if let v = trashed { b.trashed = v }
    if let v = readProgress { b.readProgress = v }
    if let v = sort { b.sort = v }
    return b
  }
}

public struct Collection: Codable, Sendable, Hashable, Identifiable {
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

  enum CodingKeys: String, CodingKey { case id, name, parentId, sort, color, deletedAt, seq }

  public init(from decoder: Decoder) throws {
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

/// A highlight: a W3C TextQuoteSelector (`Highlight` in packages/shared/src/schemas.ts).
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

  public init(
    id: String, bookmarkId: String, quote: String, prefix: String = "", suffix: String = "",
    note: String? = nil, color: String? = nil, createdAt: String? = nil, deletedAt: String? = nil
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
  }

  public var textQuote: TextQuote { TextQuote(quote: quote, prefix: prefix, suffix: suffix) }
}

/// A page of `/v1/sync`.
public struct SyncPage: Codable, Sendable {
  public var cursor: Int
  public var hasMore: Bool
  public var bookmarks: [Bookmark]
  public var collections: [Collection]
  public var highlights: [Highlight]
  /// The server database's identity; another one means a backup was restored.
  public var generation: String?

  public init(
    cursor: Int, hasMore: Bool, bookmarks: [Bookmark] = [], collections: [Collection] = [],
    highlights: [Highlight] = [], generation: String? = nil
  ) {
    self.cursor = cursor
    self.hasMore = hasMore
    self.bookmarks = bookmarks
    self.collections = collections
    self.highlights = highlights
    self.generation = generation
  }
}

/// An image of an article (`ContentImage`).
public struct ContentImage: Codable, Sendable, Hashable {
  public var src: String
  public var width: Int?
  public var height: Int?
  /// Where to load it from instead, relative to the server (made absolute by the client).
  public var proxy: String?

  public init(src: String, width: Int? = nil, height: Int? = nil, proxy: String? = nil) {
    self.src = src
    self.width = width
    self.height = height
    self.proxy = proxy
  }
}

/// A formula the server drew as SVG (`ContentFormula`).
public struct ContentFormula: Codable, Sendable, Hashable {
  public var tex: String
  public var display: Bool?
  public var width: Double
  public var height: Double
  public var depth: Double?
  /// The picture's URL (absolute once fetched), without its color.
  public var src: String

  public init(
    tex: String, display: Bool? = nil, width: Double, height: Double, depth: Double? = nil,
    src: String
  ) {
    self.tex = tex
    self.display = display
    self.width = width
    self.height = height
    self.depth = depth
    self.src = src
  }

  /// The picture in an ink (`#rrggbb`).
  public func url(ink: String) -> String {
    "\(src)&c=\(ink.replacingOccurrences(of: "#", with: ""))"
  }
}

/// The saved text of a bookmark and what it shows.
public struct Article: Codable, Sendable, Hashable {
  public var markdown: String?
  public var images: [ContentImage]
  public var formulas: [ContentFormula]

  public init(markdown: String?, images: [ContentImage] = [], formulas: [ContentFormula] = []) {
    self.markdown = markdown
    self.images = images
    self.formulas = formulas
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
}

/// Settings kept on the server for every device.
public struct SharedSettings: Codable, Sendable, Hashable {
  public var skipDomains: [String]
  public init(skipDomains: [String]) { self.skipDomains = skipDomains }
}

/// What the library is showing.
public enum Source: Hashable, Codable, Sendable {
  case all, unsorted, favorites, highlights, trash
  case collection(String)
  case tag(String)
  case type(BookmarkType)

  /// What a source's sort and view are kept under (`sourceKey`).
  public var key: String {
    switch self {
    case .all: "all"
    case .unsorted: "unsorted"
    case .favorites: "favorites"
    case .highlights: "highlights"
    case .trash: "trash"
    case .collection(let id): "collection:\(id)"
    case .tag(let name): "tag:\(name)"
    case .type(let t): "type:\(t.rawValue)"
    }
  }

  /// Sources with a manual order: a collection, and Unsorted.
  public var hasManualOrder: Bool {
    switch self {
    case .collection, .unsorted: true
    default: false
    }
  }
}

/// ISO-8601 dates as the server writes them, with or without fractions.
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

/// An id made on the device (UUIDv7's layout: time first), which the server keeps.
public func newId(now: Date = Date()) -> String {
  let ms = UInt64(max(0, now.timeIntervalSince1970 * 1000))
  var bytes = [UInt8](repeating: 0, count: 16)
  for i in 0..<6 { bytes[i] = UInt8((ms >> (8 * (5 - UInt64(i)))) & 0xFF) }
  for i in 6..<16 { bytes[i] = UInt8.random(in: 0...255) }
  bytes[6] = (bytes[6] & 0x0F) | 0x70
  bytes[8] = (bytes[8] & 0x3F) | 0x80
  let hex = bytes.map { String(format: "%02x", $0) }.joined()
  let h = Array(hex)
  return "\(String(h[0..<8]))-\(String(h[8..<12]))-\(String(h[12..<16]))-\(String(h[16..<20]))-\(String(h[20..<32]))"
}
