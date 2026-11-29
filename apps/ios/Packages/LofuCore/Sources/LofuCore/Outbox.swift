import Foundation

/// Changes waiting for the server, kept in SQLite and sent in order before
/// each sync. Every change applies to the device's copy at once; one the
/// server refuses is undone.
public enum Outbox {
  public enum Op: Codable, Sendable, Hashable {
    case create(id: String, url: String, fields: APIClient.CreateFields)
    case patch(id: String, patch: BookmarkPatch)
    case delete(id: String)
    case addHighlight(Highlight)
    case removeHighlight(id: String, bookmarkId: String)
    case createCollection(id: String, name: String)
    case updateCollection(id: String, patch: APIClient.CollectionPatch)
    case deleteCollection(id: String)
    case renameTag(from: String, to: String)
    case deleteTag(name: String)

    /// The bookmark it changes, if it changes one.
    public var bookmarkId: String? {
      switch self {
      case .create(let id, _, _), .patch(let id, _), .delete(let id): id
      case .addHighlight(let h): h.bookmarkId
      case .removeHighlight(_, let b): b
      default: nil
      }
    }

    var label: String {
      switch self {
      case .create: "save"
      case .patch: "edit"
      case .delete: "delete"
      case .addHighlight: "highlight"
      case .removeHighlight: "remove highlight"
      case .createCollection: "new collection"
      case .updateCollection: "collection change"
      case .deleteCollection: "delete collection"
      case .renameTag: "rename tag"
      case .deleteTag: "delete tag"
      }
    }
  }

  public struct Entry: Codable, Sendable, Hashable {
    /// Its place in the queue (the row number).
    public var n: Int
    public var op: Op

    public init(n: Int = 0, op: Op) {
      self.n = n
      self.op = op
    }

    enum CodingKeys: String, CodingKey { case op }
    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      n = 0
      op = try c.decode(Op.self, forKey: .op)
    }
    public func encode(to encoder: Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(op, forKey: .op)
    }
  }
}
