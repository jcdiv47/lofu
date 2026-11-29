import AppKit
import LofuCore
import SwiftUI

/// Every sheet the window shows.
struct SheetView: View {
  @Environment(AppModel.self) private var app
  let sheet: Sheet

  var body: some View {
    switch sheet {
    case .add: AddBookmarkSheet()
    case .edit(let id): EditBookmarkSheet(id: id)
    case .newCollection:
      NameSheet(title: "New Collection", placeholder: "Name", initial: "", action: "Create") { name in
        try await app.library.createCollection(name)
      }
    case .renameCollection(let id):
      NameSheet(title: "Rename Collection", placeholder: "Name", initial: app.library.collectionName(id), action: "Rename") { name in
        try await app.library.renameCollection(id, to: name)
      }
    case .renameTag(let tag):
      NameSheet(
        title: "Rename #\(tag)", placeholder: "Tag", initial: tag, action: "Rename",
        note: "Bookmarks that already have the new tag keep one copy of it (a merge)."
      ) { name in
        try await app.library.renameTag(tag, to: name)
        if app.source == .tag(tag) { app.source = .tag(name.lowercased()) }
      }
    }
  }
}

struct NameSheet: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  let placeholder: String
  @State var initial: String
  let action: String
  var note: String?
  let save: (String) async throws -> Void
  @State private var busy = false
  @State private var error: String?

  init(title: String, placeholder: String, initial: String, action: String, note: String? = nil, save: @escaping (String) async throws -> Void) {
    self.title = title
    self.placeholder = placeholder
    _initial = State(initialValue: initial)
    self.action = action
    self.note = note
    self.save = save
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(.headline)
      TextField(placeholder, text: $initial).textFieldStyle(.roundedBorder).onSubmit(submit)
      if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
      if let error { Text(error).font(.callout).foregroundStyle(Palette.stamp) }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(action, action: submit).keyboardShortcut(.defaultAction)
          .disabled(initial.trimmingCharacters(in: .whitespaces).isEmpty || busy)
      }
    }
    .padding(20)
    .frame(width: 360)
  }

  private func submit() {
    let name = initial.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    busy = true
    Task {
      do {
        try await save(name)
        dismiss()
      } catch {
        self.error = error.localizedDescription
        busy = false
      }
    }
  }
}

/// Saves a link (pasted, or the first link in pasted text) into the source open.
struct AddBookmarkSheet: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  @State private var busy = false
  @State private var error: String?
  @State private var existing: Bookmark?

  var body: some View {
    let url = Links.extractUrl(text)
    VStack(alignment: .leading, spacing: 12) {
      Text("New Bookmark").font(.headline)
      TextField("Paste a link, or text with one", text: $text, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .lineLimit(1...4)
        .onSubmit(submit)
      if let url, url != text.trimmingCharacters(in: .whitespacesAndNewlines) {
        Label(url, systemImage: "link").font(.callout).foregroundStyle(.secondary).lineLimit(1)
      }
      if let existing {
        HStack {
          Text("Already saved: \(existing.displayTitle)").font(.callout).foregroundStyle(Palette.tag).lineLimit(2)
          Spacer()
          Button("Open") {
            dismiss()
            app.open(existing)
          }
        }
      }
      if let error { Text(error).font(.callout).foregroundStyle(Palette.stamp) }
      if case .all = app.source {} else {
        Text("Saves into \(app.library.title(of: app.source)).").font(.callout).foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(busy ? "Saving…" : "Save", action: submit).keyboardShortcut(.defaultAction).disabled(url == nil || busy)
      }
    }
    .padding(20)
    .frame(width: 440)
    .onAppear {
      // A link on the clipboard is the likely one.
      if let s = NSPasteboard.general.string(forType: .string), Links.extractUrl(s) != nil, s.count < 2000 {
        text = s.trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
  }

  private func submit() {
    guard let url = Links.extractUrl(text), !busy else { return }
    busy = true
    error = nil
    let into: Source =
      switch app.source {
      case .collection, .tag, .favorites: app.source
      default: .all
      }
    Task {
      do {
        let r = try await app.library.add(url: url, into: into)
        if r.existing {
          existing = r.bookmark
          busy = false
        } else {
          dismiss()
        }
      } catch {
        self.error = error.localizedDescription
        busy = false
      }
    }
  }
}

struct EditBookmarkSheet: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  let id: String
  @State private var title = ""
  @State private var tags = ""
  @State private var note = ""
  @State private var collection: String?
  @State private var loaded = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Edit Bookmark").font(.headline)
      Form {
        TextField("Title", text: $title)
        TextField("Tags", text: $tags, prompt: Text("Separated by commas"))
        Picker("Collection", selection: $collection) {
          Text("Unsorted").tag(String?.none)
          ForEach(app.library.collections) { Text($0.name).tag(String?.some($0.id)) }
        }
        VStack(alignment: .leading) {
          Text("Note")
          TextEditor(text: $note)
            .font(.body)
            .frame(minHeight: 90)
            .scrollContentBackground(.hidden)
            .background(Palette.field.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
      }
      .formStyle(.columns)
      if let error { Text(error).font(.callout).foregroundStyle(Palette.stamp) }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save", action: save).keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 480)
    .onAppear {
      guard !loaded, let b = app.library.bookmark(id) else { return }
      loaded = true
      title = b.title
      tags = b.tags.joined(separator: ", ")
      note = b.note ?? ""
      collection = b.collectionId
    }
  }

  private func save() {
    guard let b = app.library.bookmark(id) else { return dismiss() }
    let newTags = uniqTags(tags)
    let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
    var p = BookmarkPatch()
    if title != b.title { p.title = title }
    if newTags != b.tags { p.tags = newTags }
    if trimmedNote != (b.note ?? "") { p.note = .some(trimmedNote.isEmpty ? nil : trimmedNote) }
    if collection != b.collectionId { p.collectionId = .some(collection) }
    Task {
      do {
        try await app.library.update(id, p)
        dismiss()
      } catch {
        self.error = error.localizedDescription
      }
    }
  }

  private func uniqTags(_ s: String) -> [String] {
    var seen = Set<String>()
    return s.split(whereSeparator: { $0 == "," || $0 == "\n" })
      .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "").lowercased() }
      .filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}

/// First launch: the server and a token, checked against the server before they're kept.
struct ConnectView: View {
  @Environment(AppModel.self) private var app
  var onCancel: (() -> Void)?
  @State private var server = ""
  @State private var token = ""
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    VStack(spacing: 18) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
      Text("lofu").font(.serif(34, weight: .bold)).foregroundStyle(Palette.ink)
      Text("Connect to your lofu server to read your bookmarks here.")
        .foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
      VStack(alignment: .leading, spacing: 10) {
        TextField("Server address", text: $server, prompt: Text("https://lofu.example.com"))
          .textContentType(.URL)
        SecureField("API token", text: $token, prompt: Text("Token"))
        Text(error ?? "A token comes from `bun run stack:token create <name>` on the server.")
          .font(.callout).foregroundStyle(error == nil ? Palette.inkFaint : Palette.stamp)
          .fixedSize(horizontal: false, vertical: true)
      }
      .textFieldStyle(.roundedBorder)
      .frame(width: 360)
      HStack {
        if let onCancel { Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction) }
        Button(busy ? "Connecting…" : "Connect", action: connect)
          .keyboardShortcut(.defaultAction)
          .prominentGlassButton()
          .disabled(busy || server.isEmpty || token.isEmpty)
      }
    }
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.paper)
    .onAppear {
      server = app.config?.server ?? ""
      token = app.config?.token ?? ""
    }
  }

  private func connect() {
    busy = true
    error = nil
    Task {
      do {
        try await app.connect(server: server, token: token)
        onCancel?()
      } catch {
        self.error = error.localizedDescription
      }
      busy = false
    }
  }
}
