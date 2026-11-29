import Foundation
import Observation

/// Which articles are fetched ahead for reading offline.
public enum KeepMode: String, Codable, Sendable, CaseIterable {
  case recent, unread, all, opened

  /// How many unread articles `recent` fetches ahead.
  public static let ahead = 80

  public var label: String {
    switch self {
    case .recent: "The newest \(KeepMode.ahead) unread"
    case .unread: "Everything unread"
    case .all: "Everything outside the Trash"
    case .opened: "Only what I open"
    }
  }
}

/// An article kept on the device: its Markdown, images and formulas (paths
/// absolute), and its highlights as last seen.
public struct KeptArticle: Codable, Sendable, Equatable {
  public var markdown: String?
  public var images: [ArticleImage]
  public var formulas: [ArticleFormula]
  public var highlights: [Highlight]

  public init(
    markdown: String?, images: [ArticleImage] = [], formulas: [ArticleFormula] = [],
    highlights: [Highlight] = []
  ) {
    self.markdown = markdown
    self.images = images
    self.formulas = formulas
    self.highlights = highlights
  }

  /// The inks formula pictures are kept in (`inks` in look.ts): light and dark.
  public static let inks = ["#1f1b16", "#ece4d6"]

  /// Every picture the reader may load (images, and each formula in both inks).
  public var pictureURLs: [String] {
    var urls = images.map { $0.proxy ?? $0.src }
    for f in formulas { urls += KeptArticle.inks.map(f.url(ink:)) }
    var seen = Set<String>()
    return urls.filter {
      $0.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil
        && seen.insert($0).inserted
    }
  }
}

/// Which bookmarks `mode` keeps, in the order given (newest first).
public func toKeep(_ all: [Bookmark], mode: KeepMode, opensAsPage: (Bookmark) -> Bool) -> [Bookmark] {
  if mode == .opened { return [] }
  let readable = all.filter {
    !$0.trashed && $0.deletedAt == nil && $0.contentStatus == .ok && !opensAsPage($0)
  }
  if mode == .all { return readable }
  let unread = readable.filter(\.isUnread)
  return mode == .unread ? unread : Array(unread.prefix(KeepMode.ahead))
}

/// FNV-1a: a short, stable file name for a picture's URL.
public func fnv1a(_ s: String) -> String {
  var h: UInt32 = 0x811c_9dc5
  for u in s.utf16 { h = (h ^ UInt32(u)) &* 0x0100_0193 }
  return String(h, radix: 36)
}

/// Articles kept on the device (Application Support/…/articles), and their
/// pictures beside them, for reading offline. Every article opened is kept,
/// and after a sync the ones `mode` asks for are fetched in the background.
@MainActor @Observable
public final class ArticleCache {
  public let root: URL
  public var mode: KeepMode {
    didSet { UserDefaults.standard.set(mode.rawValue, forKey: "lofu.keepMode") }
  }
  /// Fetching ahead: how far along it is, while it runs.
  public private(set) var downloading: (done: Int, total: Int)?
  public private(set) var keptIds: Set<String> = []

  @ObservationIgnored private var prefetching = false
  @ObservationIgnored private var again = false
  /// Not asked again this session (no text, or pictures that couldn't be reached).
  @ObservationIgnored private var later = Set<String>()
  @ObservationIgnored private var pictured: Set<String>
  static let atOnce = 3

  public init(root: URL, defaults: UserDefaults = .standard) {
    self.root = root
    mode = KeepMode(rawValue: defaults.string(forKey: "lofu.keepMode") ?? "") ?? .recent
    pictured = Set(defaults.stringArray(forKey: "lofu.pictured") ?? [])
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    keptIds = Set(names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) })
  }

  private func file(_ id: String) -> URL { root.appendingPathComponent("\(safe(id)).json") }
  private func pictures(_ id: String) -> URL { root.appendingPathComponent(safe(id), isDirectory: true) }
  private func safe(_ id: String) -> String {
    String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
  }

  private func savePictured() {
    UserDefaults.standard.set(Array(pictured), forKey: "lofu.pictured")
  }

  public var keptCount: Int { keptIds.count }
  public func isKept(_ id: String) -> Bool { keptIds.contains(id) }

  /// The bytes the kept articles take, with their pictures.
  public func bytes() -> Int64 {
    guard let e = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
    else { return 0 }
    var total: Int64 = 0
    for case let url as URL in e {
      let v = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
      total += Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
    }
    return total
  }

  public func kept(_ id: String) -> KeptArticle? {
    guard let data = try? Data(contentsOf: file(id)) else { return nil }
    return try? JSONDecoder().decode(KeptArticle.self, from: data)
  }

  public func keep(_ id: String, _ a: KeptArticle) {
    guard let data = try? JSONEncoder().encode(a) else { return }
    if (try? data.write(to: file(id), options: .atomic)) != nil { keptIds.insert(id) }
  }

  public func remove(_ id: String) {
    try? FileManager.default.removeItem(at: file(id))
    try? FileManager.default.removeItem(at: pictures(id))
    keptIds.remove(id)
    if pictured.remove(id) != nil { savePictured() }
  }

  public func clear() {
    try? FileManager.default.removeItem(at: root)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    keptIds = []
    pictured = []
    later = []
    savePictured()
  }

  // MARK: Pictures

  public func pictureFile(_ id: String, _ url: String) -> URL {
    pictures(id).appendingPathComponent(fnv1a(url))
  }

  /// A kept picture and its type, if it's on the device.
  public func picture(_ id: String, _ url: String) -> (Data, String)? {
    guard let data = try? Data(contentsOf: pictureFile(id, url)) else { return nil }
    return (data, ArticleCache.mime(of: data))
  }

  public func storePicture(_ id: String, _ url: String, _ data: Data) {
    try? FileManager.default.createDirectory(at: pictures(id), withIntermediateDirectories: true)
    try? data.write(to: pictureFile(id, url), options: .atomic)
  }

  /// The picture's type, from its first bytes.
  public static func mime(of d: Data) -> String {
    let b = [UInt8](d.prefix(16))
    if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
    if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
    if b.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
    if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] {
      return "image/webp"
    }
    if b.count >= 12, b[4...7] == [0x66, 0x74, 0x79, 0x70] { return "image/avif" }
    let head = String(decoding: d.prefix(256), as: UTF8.self).lowercased()
    if head.contains("<svg") || head.hasPrefix("<?xml") { return "image/svg+xml" }
    return "application/octet-stream"
  }

  // MARK: Fetching

  /// The article and its highlights from the server, kept for next time.
  public func fetch(_ id: String, api: APIClient, library: Library) async throws -> KeptArticle {
    async let article = api.article(id)
    async let highlights = api.highlights(id)
    let (a, hs) = try await (article, highlights)
    let kept = KeptArticle(
      markdown: a.content, images: a.images ?? [], formulas: a.formulas ?? [], highlights: hs)
    if let md = kept.markdown {
      keep(id, kept)
      library.store.setArticleText(id, PlainText.of(markdown: md))
    }
    library.takeHighlights(id, hs)
    return kept
  }

  /// Downloads the article's pictures not kept yet, a few at a time. Resolves
  /// with whether it got all it could (a picture gone from its site is given
  /// up on; one that couldn't be reached is tried again later).
  @discardableResult
  public func keepPictures(_ id: String, _ a: KeptArticle, api: APIClient) async -> Bool {
    let todo = a.pictureURLs.filter {
      !FileManager.default.fileExists(atPath: pictureFile(id, $0).path)
    }
    var unreachable = false
    await withTaskGroup(of: (String, Data?, Bool).self) { group in
      var it = todo.makeIterator()
      func next() {
        guard let u = it.next(), let url = URL(string: u) else { return }
        group.addTask {
          do {
            let (data, type) = try await api.download(url)
            let ok = type?.hasPrefix("image/") ?? !data.isEmpty
            return (u, ok ? data : nil, false)
          } catch let e as APIError where e.isOffline {
            return (u, nil, true)
          } catch {
            return (u, nil, false)
          }
        }
      }
      for _ in 0..<ArticleCache.atOnce { next() }
      for await (u, data, offline) in group {
        if offline { unreachable = true }
        if let data { storePicture(id, u, data) }
        if !unreachable { next() }
      }
    }
    if !unreachable && pictured.insert(id).inserted { savePictured() }
    return !unreachable
  }

  /// Fetches the articles `mode` asks for that aren't kept yet (and their
  /// pictures), and forgets those deleted or in the Trash. Asked while it
  /// runs, it goes over the library again afterwards. `retry` (Download Now)
  /// tries what this session gave up on.
  public func prefetch(library: Library, retry: Bool = false) async {
    guard let api = library.api else { return }
    if retry { later = [] }
    if prefetching {
      again = true
      return
    }
    prefetching = true
    defer {
      prefetching = false
      downloading = nil
    }
    repeat {
      again = false
      for id in keptIds {
        let b = library.bookmark(id)
        if b == nil || b!.trashed { remove(id) }
      }
      let todo = toKeep(library.bookmarks, mode: mode, opensAsPage: library.opensAsPage).filter {
        !later.contains($0.id) && !(keptIds.contains($0.id) && pictured.contains($0.id))
      }
      if todo.isEmpty { continue }
      var done = 0
      var unreachable = false
      downloading = (0, todo.count)
      for chunk in stride(from: 0, to: todo.count, by: ArticleCache.atOnce) {
        if unreachable { break }
        let part = todo[chunk..<min(todo.count, chunk + ArticleCache.atOnce)]
        for b in part {
          do {
            let a: KeptArticle
            if let k = kept(b.id) { a = k } else { a = try await fetch(b.id, api: api, library: library) }
            if a.markdown == nil { later.insert(b.id) } else if !(await keepPictures(b.id, a, api: api)) {
              later.insert(b.id)
            }
          } catch let e as APIError where e.isOffline {
            unreachable = true
          } catch {
            later.insert(b.id)
          }
          done += 1
          downloading = (done, todo.count)
        }
      }
    } while again
  }
}
