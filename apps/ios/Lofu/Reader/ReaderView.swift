import LofuCore
import SwiftUI
import UIKit
import WebKit

/// Serves an article's pictures to the reader (`lofu-asset://picture/<id>?u=<url>`):
/// from the device's copy, or fetched once and kept, so the article reads offline.
final class AssetSchemeHandler: NSObject, WKURLSchemeHandler {
  let files: ArticleFiles
  private var active = Set<ObjectIdentifier>()

  init(files: ArticleFiles) { self.files = files }

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, url.host() == "picture", let remote = ReaderDocument.remote(of: url),
      let source = URL(string: remote), ["http", "https"].contains(source.scheme?.lowercased() ?? "")
    else {
      task.didFailWithError(URLError(.badURL))
      return
    }
    let id = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if let (data, type) = files.picture(id, url: remote) {
      respond(task, url: url, data: data, type: type)
      return
    }
    let key = ObjectIdentifier(task)
    active.insert(key)
    let files = self.files
    Task { @MainActor in
      do {
        let (data, res) = try await URLSession.shared.data(from: source)
        let type = (res as? HTTPURLResponse)?.value(forHTTPHeaderField: "content-type") ?? ArticleFiles.sniff(data)
        guard self.active.remove(key) != nil else { return }
        if (res as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false, type.hasPrefix("image/") {
          files.keepPicture(id, url: remote, data: data, type: type)
        }
        self.respond(task, url: url, data: data, type: type)
      } catch {
        guard self.active.remove(key) != nil else { return }
        task.didFailWithError(error)
      }
    }
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    active.remove(ObjectIdentifier(task))
  }

  private func respond(_ task: any WKURLSchemeTask, url: URL, data: Data, type: String) {
    let res = HTTPURLResponse(
      url: url, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "max-age=86400"])!
    task.didReceive(res)
    task.didReceive(data)
    task.didFinish()
  }
}

/// The reader's web view: adds *Highlight* to the system's edit menu over a
/// selection, beside Copy, through the public `buildMenu(with:)`.
final class ReaderWebView: WKWebView {
  var onHighlight: (() -> Void)?

  override func buildMenu(with builder: any UIMenuBuilder) {
    super.buildMenu(with: builder)
    guard onHighlight != nil else { return }
    let action = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in
      self?.onHighlight?()
    }
    let menu = UIMenu(identifier: UIMenu.Identifier("app.lofu.highlight"), options: .displayInline, children: [action])
    if builder.menu(for: .standardEdit) != nil {
      builder.insertSibling(menu, afterMenu: .standardEdit)
    } else {
      builder.insertChild(menu, atStartOfMenu: .root)
    }
  }
}

/// What the reader shows and does: the article from the device's copy (and
/// the server), its highlights, and where the reader got to.
@MainActor @Observable
final class ReaderModel: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
  enum Phase: Equatable {
    case loading
    case ready
    /// The server couldn't read the page, or has no text for it.
    case unreadable(String)
    /// Not kept on the device, and the server can't be reached.
    case unavailable(String)
  }

  var phase = Phase.loading
  var highlights: [Highlight] = []
  var orphans: [String] = []
  var tapped: Highlight?
  @ObservationIgnored var webView: ReaderWebView?
  @ObservationIgnored private var bookmarkId = ""
  @ObservationIgnored private var model: AppModel?
  @ObservationIgnored private var lastProgress: Double?
  @ObservationIgnored private var started = false

  static let script: String = {
    let url = Bundle.main.url(forResource: "reader", withExtension: "js")
    return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
  }()
  static let css: String = {
    let url = Bundle.main.url(forResource: "reader", withExtension: "css")
    return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
  }()

  func makeWebView(files: ArticleFiles) -> ReaderWebView {
    if let webView { return webView }
    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(AssetSchemeHandler(files: files), forURLScheme: ReaderDocument.scheme)
    let controller = WKUserContentController()
    controller.add(WeakHandler(self), name: "lofu")
    controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    config.userContentController = controller
    config.dataDetectorTypes = []
    let web = ReaderWebView(frame: .zero, configuration: config)
    web.isOpaque = false
    web.backgroundColor = Look.paperUI
    web.scrollView.backgroundColor = Look.paperUI
    web.navigationDelegate = self
    web.allowsLinkPreview = false
    web.scrollView.contentInsetAdjustmentBehavior = .automatic
    web.onHighlight = { [weak self] in self?.highlightSelection() }
    #if DEBUG
      if #available(iOS 16.4, *) { web.isInspectable = true }
    #endif
    webView = web
    return web
  }

  func reload(_ id: String, model: AppModel) async {
    started = false
    phase = .loading
    await load(id, model: model)
  }

  func load(_ id: String, model: AppModel) async {
    guard !started else { return }
    started = true
    bookmarkId = id
    self.model = model
    guard let b = model.library.bookmark(id) else {
      phase = .unavailable("This bookmark is gone.")
      return
    }
    highlights = model.library.highlights(of: id)
    var article = model.offline.article(id)
    let fresh = article == nil
    if article == nil {
      if let client = model.client {
        do {
          article = try await model.offline.fetch(id, client: client)
        } catch let e as APIError where e.isOffline {
          phase = .unavailable("This article isn't kept on this device, and \(model.login?.server ?? "the server") can't be reached.")
          return
        } catch {
          article = nil
        }
      }
    }
    guard let article, let _ = article.markdown else {
      phase = .unreadable(b.contentError ?? (b.contentStatus == .pending ? "lofu is still reading this page." : "lofu couldn't read this page."))
      return
    }
    render(b, article)
    // Keep its pictures, and catch up with the server's copy and highlights.
    Task {
      if let client = model.client, !fresh, let newer = try? await client.article(id), newer.markdown != nil {
        model.offline.keep(id, newer)
      }
      await model.library.refreshHighlights(id)
      let now = model.library.highlights(of: id)
      if now != highlights {
        highlights = now
        call("lofu.setHighlights", now.map(json))
      }
      if let a = model.offline.article(id) { await model.offline.keepPictures(id, a) }
    }
  }

  private func render(_ b: Bookmark, _ a: Article) {
    let body = ReaderDocument.body(a, bookmarkId: b.id, pageURL: b.url)
    let esc = MarkdownRenderer.escape
    let meta = [b.site, Format.readingTime(b.wordCount)].filter { !$0.isEmpty }.joined(separator: " · ")
    let note = (b.note ?? "").isEmpty ? "" : "<aside class=\"note\">\(esc(b.note!))</aside>"
    let tags = b.tags.isEmpty ? "" : " · <span class=\"tags\">\(b.tags.map { "#" + esc($0) }.joined(separator: " "))</span>"
    let html = """
      <!doctype html><html><head><meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src lofu-asset: data:; style-src 'unsafe-inline'; script-src 'none'">
      <style>\(Self.css)</style></head><body><article>
      <header class="lofu"><div class="site">\(esc(b.site))</div><h1 class="title">\(esc(b.displayTitle))</h1>
      <div class="meta">\(esc(meta))\(tags)</div>\(note)</header>
      <div id="content">\(body)</div></article></body></html>
      """
    webView?.loadHTMLString(html, baseURL: URL(string: "\(ReaderDocument.scheme)://article/\(ArticleFiles.safe(b.id))/"))
  }

  private func json(_ h: Highlight) -> [String: String] {
    ["id": h.id, "quote": h.quote, "prefix": h.prefix, "suffix": h.suffix]
  }

  private func call(_ fn: String, _ arg: Any) {
    guard let webView, let data = try? JSONSerialization.data(withJSONObject: arg, options: [.fragmentsAllowed]),
      let s = String(data: data, encoding: .utf8)
    else { return }
    webView.evaluateJavaScript("\(fn)(\(s))", completionHandler: nil)
  }

  func highlightSelection() {
    webView?.evaluateJavaScript("lofu.highlightSelection()")
  }

  func remove(_ h: Highlight) {
    guard let model else { return }
    highlights.removeAll { $0.id == h.id }
    orphans.removeAll { $0 == h.id }
    Task {
      call("lofu.removeHighlight", h.id)
      do { try await model.library.removeHighlight(h) } catch { model.alert = error.localizedDescription }
    }
  }

  /// Keeps how far the reader got.
  func saveProgress() {
    guard let model, let p = lastProgress else { return }
    model.library.setReadProgress(bookmarkId, p)
  }

  // MARK: WKNavigationDelegate

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard let model else { return }
    let progress = model.library.bookmark(bookmarkId)?.readProgress ?? 0
    Task {
      call("lofu.start", ["highlights": highlights.map(json), "progress": progress] as [String: Any])
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let scheme = action.request.url?.scheme?.lowercased() ?? ""
    if action.navigationType == .other, scheme == ReaderDocument.scheme || scheme == "about" {
      decisionHandler(.allow)
    } else {
      // Links go to the system's browser (the script sends most of them first).
      if let u = action.request.url, ["http", "https", "mailto"].contains(scheme) { UIApplication.shared.open(u) }
      decisionHandler(.cancel)
    }
  }

  // MARK: WKScriptMessageHandler

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let m = message.body as? [String: Any], let type = m["type"] as? String, let model else { return }
    switch type {
    case "ready":
      phase = .ready
    case "progress":
      if let v = m["value"] as? Double {
        lastProgress = v
        // Every few seconds' worth of scrolling is kept as it goes (the outbox merges them).
        model.library.setReadProgress(bookmarkId, v)
      }
    case "orphans":
      orphans = (m["ids"] as? [String]) ?? []
    case "tap":
      if let id = m["id"] as? String { tapped = highlights.first { $0.id == id } }
    case "link":
      if let s = m["href"] as? String, let u = URL(string: s),
        ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "")
      {
        UIApplication.shared.open(u)
      }
    case "highlight":
      let q = TextQuote(
        quote: m["quote"] as? String ?? "", prefix: m["prefix"] as? String ?? "", suffix: m["suffix"] as? String ?? "")
      guard !q.quote.isEmpty else { return }
      Task {
        do {
          let h = try await model.library.addHighlight(bookmarkId, q)
          highlights.append(h)
          call("lofu.addHighlight", json(h))
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
          model.alert = error.localizedDescription
        }
      }
    default:
      break
    }
  }
}

/// Breaks the retain cycle between the content controller and its handler.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
  weak var target: (any WKScriptMessageHandler)?
  init(_ target: any WKScriptMessageHandler) { self.target = target }
  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
    target?.userContentController(c, didReceive: m)
  }
}

struct ReaderWebContainer: UIViewRepresentable {
  let reader: ReaderModel
  let files: ArticleFiles

  func makeUIView(context: Context) -> ReaderWebView { reader.makeWebView(files: files) }
  func updateUIView(_ view: ReaderWebView, context: Context) {}
}

/// The saved text of a bookmark (screens/Reader.tsx).
struct ReaderView: View {
  let bookmarkId: String
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var reader = ReaderModel()
  @State private var showOrphans = false
  @State private var retrying = false

  var body: some View {
    let b = model.library.bookmark(bookmarkId)
    ZStack {
      Look.paper.ignoresSafeArea()
      switch reader.phase {
      case .unreadable(let why):
        unreadable(why)
      case .unavailable(let why):
        ContentUnavailableView {
          Label("Not Available Offline", systemImage: "wifi.slash")
        } description: {
          Text(why)
        } actions: {
          if let b { Button("Open Original") { model.push(.web(b.id)) } }
        }
      default:
        ReaderWebContainer(reader: reader, files: model.offline.files)
          .ignoresSafeArea(edges: .bottom)
        if reader.phase == .loading { ProgressView().controlSize(.large) }
      }
    }
    .navigationTitle(b?.site ?? "")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { if let b { toolbar(b) } }
    .task { await reader.load(bookmarkId, model: model) }
    .onChange(of: b?.contentStatus) { _, status in
      if status == .ok, reader.phase != .ready {
        Task { await reader.reload(bookmarkId, model: model) }
      }
    }
    .onDisappear { reader.saveProgress() }
    .confirmationDialog(
      "Highlight", isPresented: Binding(get: { reader.tapped != nil }, set: { if !$0 { reader.tapped = nil } }),
      presenting: reader.tapped
    ) { h in
      Button("Copy") { UIPasteboard.general.string = h.quote }
      Button("Remove Highlight", role: .destructive) { reader.remove(h) }
    } message: { h in
      Text("“\(h.quote.prefix(160))”")
    }
    .sheet(isPresented: $showOrphans) { orphansSheet }
  }

  @ToolbarContentBuilder private func toolbar(_ b: Bookmark) -> some ToolbarContent {
    ToolbarItemGroup(placement: .topBarTrailing) {
      Button {
        model.run { try await model.library.setFavorite(b.id, !b.favorite) }
      } label: {
        Image(systemName: b.favorite ? "star.fill" : "star")
      }
      .accessibilityLabel(b.favorite ? "Unfavorite" : "Favorite")
      Button { model.editing = b } label: { Image(systemName: "pencil") }
        .accessibilityLabel("Edit")
      Menu {
        BookmarkMenu(bookmark: b, place: .reader) { dismiss() }
      } label: {
        Image(systemName: "ellipsis")
      }
      .accessibilityLabel("More")
    }
    ToolbarItemGroup(placement: .bottomBar) {
      if let u = URL(string: b.url) {
        ShareLink(item: u) { Image(systemName: "square.and.arrow.up") }
      }
      Spacer()
      if !reader.highlights.isEmpty {
        Button {
          if !reader.orphans.isEmpty { showOrphans = true }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "highlighter")
            Text(
              reader.orphans.isEmpty
                ? "\(reader.highlights.count) highlight\(reader.highlights.count == 1 ? "" : "s")"
                : "\(reader.highlights.count) · \(reader.orphans.count) not found")
          }
          .font(.subheadline.weight(.medium))
          .fixedSize()
        }
        .accessibilityIdentifier("highlight-count")
      }
      Spacer()
      Button { model.push(.web(b.id)) } label: { Image(systemName: "globe") }
        .accessibilityLabel("Open Original")
    }
  }

  private func unreadable(_ why: String) -> some View {
    ContentUnavailableView {
      Label("lofu Couldn't Read This Page", systemImage: "doc.questionmark")
    } description: {
      Text("\(why)\n\nPages behind a login save in full from the browser extension.")
    } actions: {
      Button {
        retrying = true
        Task {
          defer { retrying = false }
          do {
            try await model.library.refetch(bookmarkId)
            await reader.reload(bookmarkId, model: model)
          } catch {
            model.alert = error.localizedDescription
          }
        }
      } label: {
        if retrying { ProgressView() } else { Text("Try Reading It Again") }
      }
      .disabled(retrying)
      .buttonStyle(.borderedProminent)
      Button("Open Original") { model.push(.web(bookmarkId)) }
    }
  }

  /// Highlights whose words the saved text no longer has: kept, or removed.
  private var orphansSheet: some View {
    NavigationStack {
      List {
        Section {
          ForEach(reader.highlights.filter { reader.orphans.contains($0.id) }) { h in
            Text("“\(h.quote)”").font(.serif(.body)).foregroundStyle(Look.ink)
              .swipeActions {
                Button("Remove", role: .destructive) { reader.remove(h) }
              }
          }
        } footer: {
          Text("The article changed since these were made, so they can't be placed in it. Swipe to remove one.")
        }
      }
      .paperBackground()
      .navigationTitle("\(reader.orphans.count) Not Found")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showOrphans = false } } }
    }
    .presentationDetents([.medium, .large])
  }
}
