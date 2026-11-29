import LofuCore
import SwiftUI
import UIKit

/// Saves a page by its address (components/AddBookmark.tsx). Pasted share
/// text ("【Title】 http://xhslink.com/a/… 复制本条信息…") becomes its link;
/// from a collection, a tag or Favorites it saves there.
struct AddBookmarkSheet: View {
  let into: Source
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  @State private var saving = false
  @State private var error: String?
  @FocusState private var focused: Bool

  private var link: String? { Links.extractUrl(text) }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("https://… or shared text", text: $text, axis: .vertical)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .lineLimit(1...4)
            .focused($focused)
            .accessibilityIdentifier("add-url")
          PasteButton(payloadType: String.self) { strings in
            if let s = strings.first { text = s }
          }
          .labelStyle(.titleAndIcon)
        } footer: {
          if let link, link != text.trimmingCharacters(in: .whitespacesAndNewlines) {
            Text("Saves \(link)")
          } else if into != .all {
            Text("Saves into \(model.library.title(of: into)).")
          }
        }
        if let error {
          Section { Text(error).foregroundStyle(Look.stamp) }
        }
      }
      .paperBackground()
      .navigationTitle("Add Bookmark")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { save() }
            .disabled(link == nil || saving)
            .accessibilityIdentifier("add-save")
        }
      }
      .onAppear {
        focused = true
        // A link on the clipboard (checked without reading it, so iOS doesn't ask).
        if UIPasteboard.general.hasURLs, let u = UIPasteboard.general.url?.absoluteString,
          u.hasPrefix("http")
        {
          text = u
        }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func save() {
    guard let link else { return }
    saving = true
    Task {
      do {
        let r = try await model.library.add(link, into: into)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if r.existing { model.alert = "Already saved: \(r.bookmark.displayTitle)" }
        dismiss()
      } catch {
        self.error = error.localizedDescription
        saving = false
      }
    }
  }
}

/// *Edit title, tags and note…* (components/EditBookmark.tsx): tags as chips
/// that complete from the ones in use.
struct EditBookmarkSheet: View {
  let bookmark: Bookmark
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var title = ""
  @State private var note = ""
  @State private var tags: [String] = []
  @State private var tagInput = ""
  @State private var collectionId: String?
  @State private var favorite = false
  @State private var saving = false

  private var suggestions: [String] {
    let q = tagInput.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return [] }
    return model.library.tags.map(\.name).filter { $0.contains(q) && !tags.contains($0) }.prefix(8).map { $0 }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Title") {
          TextField(bookmark.displayTitle, text: $title, axis: .vertical)
            .font(.serif(.body))
            .lineLimit(1...4)
        }
        Section("Tags") {
          if !tags.isEmpty {
            FlowChips(tags: tags) { t in tags.removeAll { $0 == t } }
          }
          TextField("Add a tag", text: $tagInput)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit { addTag(tagInput) }
            .onChange(of: tagInput) { _, v in
              if v.hasSuffix(",") || v.hasSuffix("，") { addTag(String(v.dropLast())) }
            }
          ForEach(suggestions, id: \.self) { s in
            Button { addTag(s) } label: { Label(s, systemImage: "number") }
          }
        }
        Section {
          Picker("Collection", selection: $collectionId) {
            Text("Unsorted").tag(String?.none)
            ForEach(model.library.collections) { c in Text(c.name).tag(String?.some(c.id)) }
          }
          Toggle("Favorite", isOn: $favorite)
        }
        Section("Note") {
          TextField("A note", text: $note, axis: .vertical)
            .lineLimit(3...10)
        }
      }
      .paperBackground()
      .navigationTitle("Edit Bookmark")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(saving) }
      }
      .onAppear {
        title = bookmark.title
        note = bookmark.note ?? ""
        tags = bookmark.tags
        collectionId = bookmark.collectionId
        favorite = bookmark.favorite
      }
    }
  }

  private func addTag(_ raw: String) {
    for part in raw.split(whereSeparator: { $0 == "," || $0 == "，" }) {
      let t = part.trimmingCharacters(in: .whitespaces).lowercased()
      if !t.isEmpty, !tags.contains(t) { tags.append(t) }
    }
    tagInput = ""
  }

  private func save() {
    if !tagInput.isEmpty { addTag(tagInput) }
    var p = BookmarkPatch()
    if title != bookmark.title { p.title = title }
    let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
    if n != (bookmark.note ?? "") { p.note = .some(n.isEmpty ? nil : n) }
    if tags != bookmark.tags { p.tags = tags }
    if collectionId != bookmark.collectionId { p.collectionId = .some(collectionId) }
    if favorite != bookmark.favorite { p.favorite = favorite }
    saving = true
    Task {
      do {
        if p != BookmarkPatch() { try await model.library.update(bookmark.id, p) }
        dismiss()
      } catch {
        model.alert = error.localizedDescription
        saving = false
      }
    }
  }
}

/// Tag chips that wrap, each with ✕.
struct FlowChips: View {
  let tags: [String]
  let remove: (String) -> Void

  var body: some View {
    WrapLayout(spacing: 6) {
      ForEach(tags, id: \.self) { t in
        Button { remove(t) } label: {
          HStack(spacing: 4) {
            Text("#\(t)")
            Image(systemName: "xmark").font(.caption2.weight(.bold))
          }
          .font(.subheadline.weight(.medium))
          .foregroundStyle(Look.tag)
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(Look.tag.opacity(0.12), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove tag \(t)")
      }
    }
  }
}

struct WrapLayout: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 320
    var x: CGFloat = 0
    var y: CGFloat = 0
    var row: CGFloat = 0
    for s in subviews {
      let size = s.sizeThatFits(.unspecified)
      if x + size.width > width, x > 0 {
        x = 0
        y += row + spacing
        row = 0
      }
      x += size.width + spacing
      row = max(row, size.height)
    }
    return CGSize(width: width, height: y + row)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    var y = bounds.minY
    var row: CGFloat = 0
    for s in subviews {
      let size = s.sizeThatFits(.unspecified)
      if x + size.width > bounds.maxX, x > bounds.minX {
        x = bounds.minX
        y += row + spacing
        row = 0
      }
      s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
      x += size.width + spacing
      row = max(row, size.height)
    }
  }
}
