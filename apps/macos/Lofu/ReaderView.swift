import AppKit
import LofuCore
import SwiftUI
import WebKit

/// One article open in the reader: its kept copy at once, the server's
/// fresh one when it can be had, highlights and reading progress.
@MainActor @Observable
final class ReaderModel {
  enum Phase: Equatable {
    case loading
    case ready
    /// No text to show, and why (the page failed, or has none).
    case noText(String)
    case pending
    case offlineMissing
  }

  let id: String
  private(set) var phase = Phase.loading
  private(set) var article: KeptArticle?
  private(set) var orphans: [Highlight] = []
  private(set) var hasSelection = false
  @ObservationIgnored let bridge = ReaderBridge()
  @ObservationIgnored weak var app: AppModel?
  @ObservationIgnored private var html: String?
  @ObservationIgnored private var pageReady = false
  @ObservationIgnored private var pendingProgress: Double?
  @ObservationIgnored private var progressTask: Task<Void, Never>?

  init(id: String) { self.id = id }

  func attach(_ app: AppModel) {
    self.app = app
    bridge.handler.app = app
    bridge.handler.page = { [weak self] path in self?.id == path ? self?.html : nil }
    bridge.onReady = { [weak self] in self?.pageLoaded() }
    bridge.onMessage = { [weak self] m in self?.received(m) }
    bridge.onLink = { url in
      if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
    }
    bridge.webView.onHighlight = { [weak self] in self?.highlightSelection() }
  }

  private var bookmark: Bookmark? { app?.library.bookmark(id) }

  /// Shows the kept copy, then reads the server's.
  func load() async {
    guard let app, let b = bookmark else { return }
    if let kept = app.cache.kept(id), kept.markdown != nil {
      show(kept)
    } else {
      phase = noTextPhase(b) ?? .loading
    }
    guard let api = app.library.api, b.contentStatus == .ok || article == nil else { return }
    do {
      let fresh = try await app.cache.fetch(id, api: api, library: app.library)
      if fresh.markdown == nil {
        if article == nil { phase = noTextPhase(b) ?? .noText("This page has no saved text.") }
      } else if fresh.markdown != article?.markdown || fresh.images != article?.images || article == nil {
        show(fresh)
      } else {
        article = fresh
        await applyHighlights()
      }
      if let a = article { Task { await app.cache.keepPictures(id, a, api: api) } }
    } catch let e as APIError where e.isOffline {
      if article == nil { phase = .offlineMissing }
    } catch let APIError.refused(status, code, message) {
      if article == nil {
        if code == "CONTENT_PENDING" || status == 409 { phase = .pending } else { phase = noTextPhase(b) ?? .noText(message) }
      }
    } catch {
      if article == nil { phase = .noText(error.localizedDescription) }
    }
  }

  private func noTextPhase(_ b: Bookmark) -> Phase? {
    switch b.contentStatus {
    case .pending: .pending
    case .failed: .noText(b.contentError.map { "lofu couldn't read this page: \($0)" } ?? "lofu couldn't read this page.")
    case .skipped: .noText("This page has no saved text.")
    case .ok: nil
    }
  }

  private func show(_ a: KeptArticle) {
    guard let app, let b = bookmark else { return }
    article = a
    html = ReaderDocument.html(b, a, library: app.library, clock: app.prefs.timeFormat)
    pageReady = false
    phase = .ready
    bridge.load(id)
  }

  /// Re-renders the header (title, note, tags changed).
  func refreshDocument() {
    if let a = article, phase == .ready { show(a) }
  }

  private func pageLoaded() {
    pageReady = true
    guard let app else { return }
    let hs = app.library.highlights(of: id)
    let progress = bookmark?.readProgress ?? 0
    struct Init: Encodable {
      var highlights: [Highlight]
      var progress: Double
    }
    Task { _ = await bridge.call("lofu.init(\(ReaderBridge.json(Init(highlights: hs, progress: progress))))") }
  }

  func applyHighlights() async {
    guard pageReady, let app else { return }
    let hs = app.library.highlights(of: id)
    _ = await bridge.call("lofu.apply(\(ReaderBridge.json(hs)))")
  }

  private func received(_ m: [String: Any]) {
    guard let app else { return }
    switch m["type"] as? String {
    case "progress":
      if let v = m["value"] as? Double { saveProgress(v) }
    case "selection":
      hasSelection = m["on"] as? Bool ?? false
    case "orphans":
      let ids = Set(m["ids"] as? [String] ?? [])
      orphans = app.library.highlights(of: id).filter { ids.contains($0.id) }
    case "highlight":
      guard let hid = m["id"] as? String, let h = app.library.highlights(of: id).first(where: { $0.id == hid }) else { return }
      let x = m["x"] as? Double ?? 0
      let y = m["y"] as? Double ?? 0
      showHighlightMenu(h, at: CGPoint(x: x, y: y))
    default: break
    }
  }

  /// Reading progress, sent once the reader stops a moment.
  private func saveProgress(_ v: Double) {
    pendingProgress = v
    progressTask?.cancel()
    progressTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.5))
      guard !Task.isCancelled else { return }
      self?.flushProgress()
    }
  }

  func flushProgress() {
    guard let v = pendingProgress, let app else { return }
    pendingProgress = nil
    app.library.setReadProgress(id, v)
  }

  func highlightSelection() {
    Task {
      guard let app, let q = await bridge.call("lofu.selectionQuote()") as? [String: Any],
        let quote = q["quote"] as? String, !quote.isEmpty
      else { return }
      let tq = TextQuote(quote: quote, prefix: q["prefix"] as? String ?? "", suffix: q["suffix"] as? String ?? "")
      do {
        try await app.library.addHighlight(id, tq)
        _ = await bridge.call("lofu.clearSelection()")
        await applyHighlights()
        keepHighlights()
      } catch {
        app.error = "Couldn't highlight: \(error.localizedDescription)"
      }
    }
  }

  func remove(_ hs: [Highlight]) {
    Task {
      guard let app else { return }
      for h in hs {
        do { try await app.library.removeHighlight(h) } catch { app.error = "Couldn't remove it: \(error.localizedDescription)" }
      }
      await applyHighlights()
      keepHighlights()
    }
  }

  /// The kept copy keeps the highlights as they are now.
  private func keepHighlights() {
    guard let app, var a = article else { return }
    a.highlights = app.library.highlights(of: id)
    article = a
    app.cache.keep(id, a)
  }

  private func showHighlightMenu(_ h: Highlight, at p: CGPoint) {
    let menu = NSMenu()
    let remove = MenuAction(title: "Remove Highlight") { [weak self] in self?.remove([h]) }
    let copy = MenuAction(title: "Copy") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(h.quote, forType: .string)
    }
    menu.addItem(remove.item)
    menu.addItem(copy.item)
    let view = bridge.webView
    let point = view.isFlipped ? p : CGPoint(x: p.x, y: view.bounds.height - p.y)
    objc_setAssociatedObject(menu, &MenuAction.key, [remove, copy], .OBJC_ASSOCIATION_RETAIN)
    menu.popUp(positioning: nil, at: point, in: view)
  }
}

/// An NSMenuItem running a closure.
final class MenuAction: NSObject {
  nonisolated(unsafe) static var key = 0
  let run: () -> Void
  let item: NSMenuItem
  init(title: String, run: @escaping () -> Void) {
    self.run = run
    item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    super.init()
    item.target = self
    item.action = #selector(fire)
  }
  @objc func fire() { run() }
}

struct ReaderView: View {
  @Environment(AppModel.self) private var app
  let id: String
  @State private var model: ReaderModel
  @State private var showOrphans = false

  init(id: String) {
    self.id = id
    _model = State(initialValue: ReaderModel(id: id))
  }

  var body: some View {
    let b = app.library.bookmark(id)
    ZStack {
      Palette.paper.ignoresSafeArea()
      WebViewHost(webView: model.bridge.webView)
        .opacity(model.phase == .ready ? 1 : 0)
      switch model.phase {
      case .ready: EmptyView()
      case .loading: ProgressView()
      case .pending:
        message("The server is still reading this page…", detail: "It shows here as soon as it's done.", busy: true)
      case .offlineMissing:
        message("You're offline, and this article isn't on this Mac yet.", detail: "It's kept for reading offline once it has been opened online.")
      case .noText(let why):
        message(why, detail: nil)
      }
    }
    .navigationTitle(b?.displayTitle ?? "")
    .navigationSubtitle(b?.site ?? "")
    .toolbar { if let b { ReaderToolbar(bookmark: b, model: model, showOrphans: $showOrphans) } }
    .task(id: id) {
      model.attach(app)
      await model.load()
    }
    .onChange(of: b?.contentStatus) { _, now in
      if now == .ok && model.phase != .ready { Task { await model.load() } }
    }
    .onChange(of: [b?.title, b?.note, b?.tags.joined(separator: ",")]) { _, _ in model.refreshDocument() }
    .onChange(of: app.library.highlightCount(id)) { _, _ in Task { await model.applyHighlights() } }
    .onDisappear { model.flushProgress() }
  }

  @ViewBuilder
  private func message(_ title: String, detail: String?, busy: Bool = false) -> some View {
    VStack(spacing: 12) {
      if busy { ProgressView() }
      Text(title).font(.serif(19, weight: .semibold)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
      if let detail { Text(detail).foregroundStyle(Palette.inkFaint).multilineTextAlignment(.center) }
      if let b = app.library.bookmark(id) {
        HStack {
          if b.contentStatus != .pending {
            Button("Try reading it again") { app.refetch(b) }.prominentGlassButton()
          }
          Button("Open original") { app.open(b, in: .app) }
        }
        .padding(.top, 6)
      }
    }
    .frame(maxWidth: 420)
    .padding(40)
  }
}

struct ReaderToolbar: ToolbarContent {
  @Environment(AppModel.self) private var app
  let bookmark: Bookmark
  let model: ReaderModel
  @Binding var showOrphans: Bool

  var body: some ToolbarContent {
    let b = bookmark
    ToolbarItemGroup(placement: .primaryAction) {
      if model.hasSelection {
        Button {
          model.highlightSelection()
        } label: {
          Label("Highlight", systemImage: "highlighter")
        }
        .help("Highlight the selection")
      }
      if !model.orphans.isEmpty {
        Button {
          showOrphans = true
        } label: {
          Label("\(model.orphans.count) not found", systemImage: "exclamationmark.bubble").labelStyle(.titleAndIcon)
        }
        .help("Highlights not found in the text")
        .popover(isPresented: $showOrphans) { OrphansPopover(model: model, shown: $showOrphans) }
      }
      Button {
        app.toggleFavorite(b)
      } label: {
        Label(b.favorite ? "Remove from favorites" : "Add to favorites", systemImage: b.favorite ? "star.fill" : "star")
      }
      .help(b.favorite ? "Remove from Favorites (⌘D)" : "Add to Favorites (⌘D)")
      if let url = URL(string: b.url) {
        ShareLink(item: url, subject: Text(b.displayTitle)) { Label("Share", systemImage: "square.and.arrow.up") }
      }
      Button {
        app.sheet = .edit(b.id)
      } label: {
        Label("Edit title, tags and note", systemImage: "pencil")
      }
      .help("Edit (⌘E)")
      Button {
        app.open(b, in: .app)
      } label: {
        Label("Open original", systemImage: "safari")
      }
      .help("Open Original (⌘O)")
      Button(role: .destructive) {
        app.delete(b)
      } label: {
        Label(b.trashed ? "Delete permanently" : "Delete", systemImage: "trash")
      }
      .help(b.trashed ? "Delete Permanently (⌘⌫)" : "Move to Trash (⌘⌫)")
      Menu {
        BookmarkMenu(bookmark: b)
      } label: {
        Label("More", systemImage: "ellipsis")
      }
      .help("More")
    }
  }
}

/// The highlights the text no longer has (the page changed since).
struct OrphansPopover: View {
  let model: ReaderModel
  @Binding var shown: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(model.orphans.count == 1 ? "1 highlight isn't in the text" : "\(model.orphans.count) highlights aren't in the text")
        .font(.headline)
      Text("The page changed since they were made.").font(.callout).foregroundStyle(.secondary)
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(model.orphans) { h in
            Text("“\(h.quote)”").font(.serif(14)).lineLimit(4).padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Palette.highlight.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
          }
        }
      }
      .frame(maxHeight: 260)
      HStack {
        Spacer()
        Button("Keep") { shown = false }
        Button(model.orphans.count == 1 ? "Remove it" : "Remove them", role: .destructive) {
          model.remove(model.orphans)
          shown = false
        }
      }
    }
    .padding(16)
    .frame(width: 340)
  }
}
