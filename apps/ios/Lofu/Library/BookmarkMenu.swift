import LofuCore
import SwiftUI
import UIKit

/// A bookmark's menu (components/BookmarkMenu.tsx): the ways to open it as a
/// row at the top, then Copy Link, Share, Favorite, Mark as Read, Edit, Move
/// to, Try Reading It Again, and Delete. Sites opened as pages leave out
/// *Open in Reader*; the reader leaves out what its own bar has.
struct BookmarkMenu: View {
  let bookmark: Bookmark
  enum Place { case list, reader, web }
  var place: Place = .list
  /// After deleting from the reader or the page: back to the list.
  var onLeave: (() -> Void)?
  @Environment(AppModel.self) private var model

  var body: some View {
    let b = model.library.bookmark(bookmark.id) ?? bookmark
    let lib = model.library
    ControlGroup {
      if place != .reader, !lib.opensAsPage(b) {
        Button("Reader", systemImage: "doc.richtext") { model.push(.reader(b.id)) }
      }
      if place != .web {
        Button("Original", systemImage: "globe") { model.push(.web(b.id)) }
      }
      Button("Browser", systemImage: "safari") { model.openInBrowser(b) }
    }
    .controlGroupStyle(.compactMenu)

    Section {
      Button("Copy Link", systemImage: "link") { UIPasteboard.general.string = b.url }
      if let u = URL(string: b.url) {
        ShareLink(item: u, subject: Text(b.displayTitle)) { Label("Share…", systemImage: "square.and.arrow.up") }
      }
    }
    Section {
      Button(b.favorite ? "Unfavorite" : "Favorite", systemImage: b.favorite ? "star.slash" : "star") {
        model.run { try await lib.setFavorite(b.id, !b.favorite) }
      }
      Button(
        b.isUnread ? "Mark as Read" : "Mark as Unread",
        systemImage: b.isUnread ? "checkmark.circle" : "circle"
      ) {
        model.run { try await lib.update(b.id, BookmarkPatch(readProgress: b.isUnread ? 1 : 0)) }
      }
      Button("Edit…", systemImage: "pencil") { model.editing = b }
      MoveMenu(bookmark: b)
    }
    Section {
      if b.contentStatus != .skipped, !lib.opensAsPage(b) {
        Button("Try Reading It Again", systemImage: "arrow.clockwise") { model.run { try await lib.refetch(b.id) } }
      }
      if b.trashed {
        Button("Put Back", systemImage: "arrow.uturn.backward") { model.run { try await lib.restore(b.id) } }
      }
      Button(b.trashed ? "Delete for Good…" : "Delete", systemImage: "trash", role: .destructive) {
        model.delete(b, then: onLeave)
      }
    }
  }
}

/// *Move to*: Unsorted or a collection, the one it's in checked.
struct MoveMenu: View {
  let bookmark: Bookmark
  @Environment(AppModel.self) private var model

  var body: some View {
    let lib = model.library
    Menu {
      Button {
        model.run { try await lib.move(bookmark.id, to: nil) }
      } label: {
        if bookmark.collectionId == nil && !bookmark.trashed {
          Label("Unsorted", systemImage: "checkmark")
        } else {
          Label("Unsorted", systemImage: "tray")
        }
      }
      ForEach(lib.collections) { c in
        Button {
          model.run { try await lib.move(bookmark.id, to: c.id) }
        } label: {
          if bookmark.collectionId == c.id && !bookmark.trashed {
            Label(c.name, systemImage: "checkmark")
          } else {
            Label(c.name, systemImage: "folder")
          }
        }
      }
      Divider()
      Button("New Collection…", systemImage: "folder.badge.plus") {
        model.prompt = Prompt(title: "New Collection", message: nil, text: "", placeholder: "Name", action: "Create") {
          name in
          let c = try await lib.createCollection(name)
          try await lib.move(bookmark.id, to: c.id)
        }
      }
    } label: {
      Label("Move to", systemImage: "folder")
    }
  }
}
