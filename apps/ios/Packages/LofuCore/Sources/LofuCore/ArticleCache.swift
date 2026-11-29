import Foundation
import Observation

/// Articles kept on the device for reading offline (port of
/// apps/reader/lib/articles.ts): every article opened, and after each sync
/// the ones `KeepMode` asks for, three at a time. Their pictures (images and
/// formulas, in both inks) are kept beside them as files. Lives in
/// Application Support, which the system doesn't clear.
public final class ArticleFiles: @unchecked Sendable {
  public let root: URL
  private let fm = FileManager.default

  public init(root: URL) {
    self.root = root
    try? fm.createDirectory(at: articles, withIntermediateDirectories: true)
    try? fm.createDirectory(at: pictures, withIntermediateDirectories: true)
  }

  /// `Application Support/lofu/offline`.
  public static func standard() -> ArticleFiles {
    let base =
      (try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? FileManager.default.temporaryDirectory
    return ArticleFiles(root: base.appending(path: "lofu/offline", directoryHint: .isDirectory))
  }

  var articles: URL { root.appending(path: "articles", directoryHint: .isDirectory) }
  var pictures: URL { root.appending(path: "pictures", directoryHint: .isDirectory) }

  private func file(_ id: String) -> URL { articles.appending(path: "\(Self.safe(id)).json") }
  private func pictureDir(_ id: String) -> URL {
    pictures.appending(path: Self.safe(id), directoryHint: .isDirectory)
  }

  public static func safe(_ id: String) -> String {
    id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
  }

  /// FNV-1a, 64-bit: a short, stable name for a picture's URL.
  public static func hash(_ s: String) -> String {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for b in s.utf8 {
      h ^= UInt64(b)
      h = h &* 0x100_0000_01b3
    }
    return String(h, radix: 36)
  }

  public func article(_ id: String) -> Article? {
    guard let data = try? Data(contentsOf: file(id)) else { return nil }
    return try? JSONDecoder().decode(Article.self, from: data)
  }

  public func keep(_ id: String, _ a: Article) {
    guard let data = try? JSONEncoder().encode(a) else { return }
    try? data.write(to: file(id), options: .atomic)
  }

  public func remove(_ id: String) {
    try? fm.removeItem(at: file(id))
    try? fm.removeItem(at: pictureDir(id))
  }

  public func clear() {
    try? fm.removeItem(at: root)
    try? fm.createDirectory(at: articles, withIntermediateDirectories: true)
    try? fm.createDirectory(at: pictures, withIntermediateDirectories: true)
  }

  /// Ids of the articles on the device.
  public func keptIds() -> Set<String> {
    let names = (try? fm.contentsOfDirectory(atPath: articles.path)) ?? []
    return Set(names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) })
  }

  /// The file a picture of an article is kept in (whether or not it's there yet).
  public func pictureFile(_ id: String, url: String) -> URL {
    pictureDir(id).appending(path: Self.hash(url))
  }

  public func picture(_ id: String, url: String) -> (Data, String)? {
    let f = pictureFile(id, url: url)
    guard let data = try? Data(contentsOf: f) else { return nil }
    let type = (try? String(contentsOf: f.appendingPathExtension("type"), encoding: .utf8)) ?? Self.sniff(data)
    return (data, type)
  }

  public func keepPicture(_ id: String, url: String, data: Data, type: String) {
    try? fm.createDirectory(at: pictureDir(id), withIntermediateDirectories: true)
    let f = pictureFile(id, url: url)
    try? data.write(to: f, options: .atomic)
    try? Data(type.utf8).write(to: f.appendingPathExtension("type"))
  }

  public func hasPicture(_ id: String, url: String) -> Bool {
    fm.fileExists(atPath: pictureFile(id, url: url).path)
  }

  /// The bytes the kept articles take, with their pictures.
  public func bytes() -> Int64 {
    var total: Int64 = 0
    if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) {
      for case let u as URL in e {
        total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
      }
    }
    return total
  }

  public static func sniff(_ d: Data) -> String {
    let b = [UInt8](d.prefix(12))
    if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
    if b.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
    if b.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
    if b.count >= 12, b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
    if let s = String(data: d.prefix(512), encoding: .utf8), s.contains("<svg") { return "image/svg+xml" }
    return "application/octet-stream"
  }
}

/// The inks formulas are kept in: both appearances' (`look.ts`).
public enum Inks {
  public static let light = "#1f1b16"
  public static let dark = "#ece4d6"
  public static let all = [light, dark]
}

/// Which bookmarks a keep mode keeps, newest first.
public func toKeep(_ all: [Bookmark], mode: KeepMode, skipDomains: [String]) -> [Bookmark] {
  if mode == .opened { return [] }
  let readable = all.filter {
    !$0.trashed && $0.deletedAt == nil && $0.contentStatus == .ok
      && !URLKey.onSite($0.domain, skipDomains)
  }
  if mode == .all { return readable }
  let unread = readable.filter(\.isUnread)
  return mode == .unread ? unread : Array(unread.prefix(KeepMode.ahead))
}

/// Where an article's pictures load from.
public func pictureURLs(_ a: Article) -> [String] {
  var urls = a.images.map { $0.proxy ?? $0.src }
  for f in a.formulas { urls += Inks.all.map { f.url(ink: $0) } }
  var seen = Set<String>()
  return urls.filter {
    $0.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil
      && seen.insert($0).inserted
  }
}

/// Keeps articles ahead and reports what's kept, for Settings and the lists.
@MainActor @Observable
public final class OfflineCache {
  public let files: ArticleFiles
  public private(set) var keptIds: Set<String>
  /// Fetching ahead: how far along it is, while it runs.
  public private(set) var progress: (done: Int, total: Int)?
  @ObservationIgnored private var running = false
  @ObservationIgnored private var again: (() -> Void)?
  /// Not asked again this session: no text, or pictures that couldn't be reached.
  @ObservationIgnored private var later: Set<String> = []
  @ObservationIgnored private var pictured: Set<String> = []

  public init(files: ArticleFiles) {
    self.files = files
    keptIds = files.keptIds()
  }

  public func isKept(_ id: String) -> Bool { keptIds.contains(id) }
  public var keptCount: Int { keptIds.count }
  public func bytes() -> Int64 { files.bytes() }

  public func article(_ id: String) -> Article? { files.article(id) }

  public func keep(_ id: String, _ a: Article) {
    files.keep(id, a)
    keptIds.insert(id)
  }

  public func remove(_ id: String) {
    files.remove(id)
    keptIds.remove(id)
    pictured.remove(id)
  }

  public func clear() {
    files.clear()
    keptIds = []
    pictured = []
    later = []
  }

  /// The article from the server, kept for next time.
  public func fetch(_ id: String, client: APIClient) async throws -> Article {
    let a = try await client.article(id)
    if a.markdown != nil { keep(id, a) }
    return a
  }

  /// Downloads an article's pictures not kept yet, three at a time. Whether it
  /// got all it could (a picture its site no longer has is given up on).
  @discardableResult
  public func keepPictures(_ id: String, _ a: Article, session: URLSession = .shared) async -> Bool {
    let todo = pictureURLs(a).filter { !files.hasPicture(id, url: $0) }
    let files = self.files
    let reached = await withTaskGroup(of: Bool.self) { group in
      var it = todo.makeIterator()
      var ok = true
      func next() -> String? { it.next() }
      for _ in 0..<3 {
        guard let url = next() else { break }
        group.addTask { await Self.download(url, id: id, files: files, session: session) }
      }
      while let r = await group.next() {
        ok = ok && r
        if let url = next() {
          group.addTask { await Self.download(url, id: id, files: files, session: session) }
        }
      }
      return ok
    }
    if reached { pictured.insert(id) }
    return reached
  }

  /// False when the picture's server couldn't be reached.
  nonisolated static func download(_ url: String, id: String, files: ArticleFiles, session: URLSession)
    async -> Bool
  {
    guard let u = URL(string: url) else { return true }
    do {
      let (data, res) = try await session.data(from: u)
      let type = (res as? HTTPURLResponse)?.value(forHTTPHeaderField: "content-type") ?? ""
      guard let http = res as? HTTPURLResponse, (200..<300).contains(http.statusCode),
        type.hasPrefix("image/")
      else { return true }
      files.keepPicture(id, url: url, data: data, type: type)
      return true
    } catch {
      return false
    }
  }

  /// Fetches the articles `mode` asks for that aren't kept yet (and their
  /// pictures), and forgets those deleted or in the Trash. Stops quietly
  /// when the server can't be reached; asked while running, goes again after.
  public func prefetch(
    _ all: [Bookmark], mode: KeepMode, skipDomains: [String], client: APIClient, retry: Bool = false
  ) async {
    if running {
      again = { [weak self] in
        Task { await self?.prefetch(all, mode: mode, skipDomains: skipDomains, client: client, retry: retry) }
      }
      return
    }
    if retry { later = [] }
    running = true
    defer {
      running = false
      progress = nil
      let next = again
      again = nil
      next?()
    }
    let live = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for id in keptIds where live[id] == nil || live[id]?.trashed == true { remove(id) }
    let todo = toKeep(all, mode: mode, skipDomains: skipDomains).filter {
      !later.contains($0.id) && !(keptIds.contains($0.id) && pictured.contains($0.id))
    }
    guard !todo.isEmpty else { return }
    progress = (0, todo.count)
    var done = 0
    var unreachable = false
    for chunk in stride(from: 0, to: todo.count, by: 3).map({ Array(todo[$0..<min($0 + 3, todo.count)]) }) {
      if unreachable { break }
      await withTaskGroup(of: (String, Article?, Bool).self) { group in
        for b in chunk {
          let kept = files.article(b.id)
          group.addTask {
            if let kept { return (b.id, kept, false) }
            do {
              return (b.id, try await client.article(b.id), false)
            } catch let e as APIError where e.isOffline {
              return (b.id, nil, true)
            } catch {
              return (b.id, nil, false)
            }
          }
        }
        for await (id, a, offline) in group {
          if offline { unreachable = true }
          if let a, a.markdown != nil {
            if !keptIds.contains(id) { keep(id, a) }
            if !(await keepPictures(id, a)) { later.insert(id) }
          } else if !offline {
            later.insert(id)
          }
          done += 1
          progress = (done, todo.count)
        }
      }
    }
  }
}
