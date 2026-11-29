import Foundation

/// A change waiting for the server. Every change applies to the mirror at
/// once; one the server can't be reached for waits here (in SQLite) and is
/// sent, in order, before the next sync. Things made offline carry ids made
/// here (UUIDv7), which the server keeps.
public enum OutboxOp: Codable, Sendable, Equatable {
  case create(id: String, url: String, fields: APIClient.CreateFields)
  case patch(id: String, patch: BookmarkPatch)
  case delete(id: String)
  case refetch(id: String)
  case addHighlight(bookmarkId: String, id: String, quote: TextQuote)
  case removeHighlight(bookmarkId: String, id: String)
  case createCollection(id: String, name: String)
  case updateCollection(id: String, name: String?, sort: Double?)
  case deleteCollection(id: String)
  case renameTag(from: String, to: String)
  case deleteTag(name: String)

  /// The bookmark it changes, if it changes one.
  public var bookmarkId: String? {
    switch self {
    case .create(let id, _, _), .patch(let id, _), .delete(let id), .refetch(let id): id
    case .addHighlight(let b, _, _), .removeHighlight(let b, _): b
    default: nil
    }
  }

  /// The op with every mention of bookmark `from` changed to `to` (the server
  /// answered a create with a bookmark it already had).
  func renamingBookmark(_ from: String, to: String) -> OutboxOp {
    switch self {
    case .patch(let id, let p) where id == from: .patch(id: to, patch: p)
    case .delete(let id) where id == from: .delete(id: to)
    case .refetch(let id) where id == from: .refetch(id: to)
    case .addHighlight(let b, let id, let q) where b == from: .addHighlight(bookmarkId: to, id: id, quote: q)
    case .removeHighlight(let b, let id) where b == from: .removeHighlight(bookmarkId: to, id: id)
    default: self
    }
  }
}

/// The outbox's rules for adding an op (`enqueue` in apps/reader/lib/store.ts).
public enum Outbox {
  /// `ops` with `op` added: consecutive edits of one bookmark merge (unless
  /// the last is already on its way), and removing a highlight that was never
  /// sent forgets both.
  public static func enqueue(_ ops: [OutboxOp], _ op: OutboxOp, sendingFirst: Bool = false)
    -> [OutboxOp]
  {
    var ops = ops
    let lastSending = sendingFirst && ops.count == 1
    if case .patch(let id, let patch) = op, case .patch(let lid, let lp)? = ops.last, lid == id,
      !lastSending
    {
      ops[ops.count - 1] = .patch(id: id, patch: lp.merged(with: patch))
      return ops
    }
    if case .removeHighlight(_, let hid) = op {
      if let i = ops.firstIndex(where: {
        if case .addHighlight(_, let aid, _) = $0, aid == hid { return true }
        return false
      }), !(sendingFirst && i == 0) {
        ops.remove(at: i)
        return ops
      }
    }
    if case .updateCollection(let id, let name, let sort) = op,
      case .updateCollection(let lid, let ln, let ls)? = ops.last, lid == id, !lastSending
    {
      ops[ops.count - 1] = .updateCollection(id: id, name: name ?? ln, sort: sort ?? ls)
      return ops
    }
    ops.append(op)
    return ops
  }

  /// The bookmark as the waiting changes leave it (nil: deleted).
  public static func overlay(_ b: Bookmark, _ ops: [OutboxOp]) -> Bookmark? {
    var out = b
    for op in ops {
      switch op {
      case .patch(let id, let p) where id == b.id: out = out.applying(p)
      case .delete(let id) where id == b.id: return nil
      case .renameTag(let from, let to) where out.tags.contains(from):
        out.tags = uniq(out.tags.map { $0 == from ? to : $0 })
      case .deleteTag(let name): out.tags.removeAll { $0 == name }
      case .deleteCollection(let id) where out.collectionId == id: out.collectionId = nil
      default: break
      }
    }
    return out
  }

  /// Highlight ids the waiting changes remove, and the highlights they add, of a bookmark.
  public static func pendingHighlights(_ bookmarkId: String, server: [Highlight], ops: [OutboxOp])
    -> [Highlight]
  {
    var removed = Set<String>()
    var added: [Highlight] = []
    for op in ops {
      switch op {
      case .removeHighlight(let b, let id) where b == bookmarkId: removed.insert(id)
      case .addHighlight(let b, let id, let q) where b == bookmarkId:
        added.append(Highlight(id: id, bookmarkId: b, quote: q.quote, prefix: q.prefix, suffix: q.suffix))
      default: break
      }
    }
    let have = Set(server.map(\.id))
    return (server + added.filter { !have.contains($0.id) }).filter { !removed.contains($0.id) }
  }
}

func uniq(_ list: [String]) -> [String] {
  var seen = Set<String>()
  return list.filter { seen.insert($0).inserted }
}
