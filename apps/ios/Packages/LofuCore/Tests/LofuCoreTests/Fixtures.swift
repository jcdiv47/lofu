import Foundation

@testable import LofuCore

func bm(
  _ id: String, created: String = "2026-01-01T00:00:00.000Z", title: String = "", url: String? = nil,
  sort: Double? = nil, tags: [String] = [], collection: String? = nil, favorite: Bool = false,
  trashed: Bool = false, progress: Double = 0, type: BookmarkType = .article, note: String? = nil,
  domain: String = "example.com", status: ContentStatus = .ok
) -> Bookmark {
  Bookmark(
    id: id, url: url ?? "https://\(domain)/\(id)", title: title, note: note, domain: domain,
    type: type, tags: tags, collectionId: collection, favorite: favorite, trashed: trashed,
    readProgress: progress, contentStatus: status, sort: sort, createdAt: created)
}

/// Answers requests from a closure, or not at all (offline).
final class FakeServer: HTTPTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var _offline = false
  private var _requests: [(String, String, Data?)] = []
  var handler: (String, String, Data?) -> (Int, Any)

  init(_ handler: @escaping (String, String, Data?) -> (Int, Any)) { self.handler = handler }

  var offline: Bool {
    get { lock.withLock { _offline } }
    set { lock.withLock { _offline = newValue } }
  }

  var requests: [(method: String, path: String, body: Data?)] {
    lock.withLock { _requests.map { ($0.0, $0.1, $0.2) } }
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url!
    let path = url.path() + (url.query().map { "?\($0)" } ?? "")
    let method = request.httpMethod ?? "GET"
    let (offline, h) = lock.withLock { () -> (Bool, (String, String, Data?) -> (Int, Any)) in
      // Only what reached the server.
      if !_offline { _requests.append((method, path, request.httpBody)) }
      return (_offline, handler)
    }
    if offline { throw URLError(.notConnectedToInternet) }
    let (status, body) = h(method, path, request.httpBody)
    let data: Data =
      if let d = body as? Data { d } else if body is NSNull { Data() } else {
        try JSONSerialization.data(withJSONObject: body)
      }
    return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

func json(_ b: Bookmark) -> [String: Any] {
  try! JSONSerialization.jsonObject(with: JSONEncoder().encode(b)) as! [String: Any]
}

func page(
  cursor: Int, more: Bool = false, bookmarks: [Bookmark] = [], collections: [[String: Any]] = [],
  highlights: [[String: Any]] = [], generation: String = "g1"
) -> [String: Any] {
  [
    "cursor": cursor, "hasMore": more, "bookmarks": bookmarks.map(json), "collections": collections,
    "highlights": highlights, "generation": generation, "serverSeq": cursor,
  ]
}
