import AppKit
import LofuCore
import SwiftUI
import WebKit

/// The reader's documents and pictures come from `lofu-asset:`, served from
/// the article cache, so a kept article opens offline with its pictures,
/// without `file://` and its rules about what a page may load.
///
///   lofu-asset://reader/<id>        the article's page
///   lofu-asset://reader/reader.css  the stylesheet (and reader.js)
///   lofu-asset://img/<id>?u=<url>   a picture: the kept copy, or fetched and kept
enum Asset {
  static let scheme = "lofu-asset"

  static func picture(_ bookmarkId: String, _ url: String) -> String {
    var c = URLComponents()
    c.scheme = scheme
    c.host = "img"
    c.path = "/" + bookmarkId
    c.queryItems = [URLQueryItem(name: "u", value: url)]
    return c.url?.absoluteString ?? url
  }

  static func page(_ bookmarkId: String) -> URL {
    URL(string: "\(scheme)://reader/\(bookmarkId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookmarkId)")!
  }
}

/// Builds the reader's page for a kept article.
enum ReaderDocument {
  static func html(_ b: Bookmark, _ a: KeptArticle, library: Library, clock: TimeFormat) -> String {
    var md = a.markdown ?? ""
    let title = b.displayTitle
    // The article starts with its title in the header, unless the text does already.
    let first = md.drop { $0.isWhitespace }.prefix { $0 != "\n" }
    if first.hasPrefix("#") {
      let t = first.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
      if !t.isEmpty && (t == title || title.hasPrefix(t) || t.hasPrefix(title)) {
        md = String(md.drop { $0.isWhitespace }.drop { $0 != "\n" })
      }
    }
    let bySrc = Dictionary(a.images.map { ($0.src, $0) }, uniquingKeysWith: { f, _ in f })
    var imageIndex = 0
    let images = a.images
    let renderer = MarkdownRenderer(
      image: { src in
        defer { imageIndex += 1 }
        let img = bySrc[src] ?? (imageIndex < images.count ? images[imageIndex] : nil)
        let remote = img?.proxy ?? src
        let url =
          remote.hasPrefix("data:") ? remote
          : remote.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil
            ? Asset.picture(b.id, remote) : remote
        return .init(src: url, width: img?.width, height: img?.height)
      },
      formula: { tex, display in
        guard let f = a.formulas.first(where: { $0.tex.trimmingCharacters(in: .whitespaces) == tex && $0.display == display })
          ?? a.formulas.first(where: { $0.tex.trimmingCharacters(in: .whitespaces) == tex })
        else { return nil }
        return .init(
          light: Asset.picture(b.id, f.url(ink: KeptArticle.inks[0])),
          dark: Asset.picture(b.id, f.url(ink: KeptArticle.inks[1])), width: f.width,
          height: f.height, depth: f.depth)
      })
    let body = viaAssets(renderer.render(md), b.id)
    let esc = { (s: String) in
      s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    var meta = ["<a href=\"\(esc(b.url))\">\(esc(b.site))</a>"]
    if let c = b.collectionId, !library.collectionName(c).isEmpty { meta.append(esc(library.collectionName(c))) }
    let rt = Format.readingTime(b.wordCount)
    if !rt.isEmpty { meta.append(rt) }
    meta.append(esc(Format.shortDate(b.createdAt, clock: clock)))
    if !b.tags.isEmpty { meta.append("<span class=\"lofu-tags\">\(b.tags.map { "#" + esc($0) }.joined(separator: " "))</span>") }
    let note = b.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let noteHTML =
      note.isEmpty
      ? ""
      : "<blockquote class=\"lofu-note\">"
        + note.components(separatedBy: "\n\n").map { "<p>\(esc($0).replacingOccurrences(of: "\n", with: "<br>"))</p>" }.joined()
        + "</blockquote>"
    return """
      <!doctype html>
      <html lang="\(esc(Locale.current.language.languageCode?.identifier ?? "en"))">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src lofu-asset: data:; style-src 'unsafe-inline' lofu-asset:; script-src lofu-asset:; font-src lofu-asset:">
      <title>\(esc(title))</title>
      <style>\(Palette.css)</style>
      <link rel="stylesheet" href="\(Asset.scheme)://reader/reader.css">
      </head>
      <body>
      <main>
      <header class="lofu-head"><h1>\(esc(title))</h1><div class="lofu-meta">\(meta.joined(separator: "<span>·</span>"))</div>\(noteHTML)</header>
      <article id="article">
      \(body)
      </article>
      </main>
      <script src="\(Asset.scheme)://reader/reader.js"></script>
      </body>
      </html>
      """
  }
}

extension ReaderDocument {
  /// Pictures in the raw HTML the Markdown kept load through the cache too.
  static func viaAssets(_ html: String, _ id: String) -> String {
    let re = try! NSRegularExpression(pattern: #"(<img\b[^>]*?\ssrc=")(https?://[^"]+)""#, options: [.caseInsensitive])
    var out = html
    for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
      guard let r = Range(m.range(at: 2), in: out) else { continue }
      let url = String(out[r]).replacingOccurrences(of: "&amp;", with: "&")
      out.replaceSubrange(r, with: Asset.picture(id, url).replacingOccurrences(of: "&", with: "&amp;"))
    }
    return out
  }
}

/// Serves `lofu-asset:` (see `Asset`).
final class AssetSchemeHandler: NSObject, WKURLSchemeHandler {
  /// The page for a bookmark id.
  var page: (String) -> String? = { _ in nil }
  weak var app: AppModel?
  private var active = Set<ObjectIdentifier>()

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, let host = url.host() else { return fail(task) }
    let path = url.path().removingPercentEncoding?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
    switch host {
    case "reader":
      if path == "reader.css" || path == "reader.js",
        let file = Bundle.main.url(forResource: String(path.split(separator: ".")[0]), withExtension: String(path.split(separator: ".")[1])),
        let data = try? Data(contentsOf: file)
      {
        return respond(task, url, data, path.hasSuffix(".css") ? "text/css" : "text/javascript")
      }
      if let html = page(path) { return respond(task, url, Data(html.utf8), "text/html") }
      fail(task)
    case "img":
      let id = path
      guard let remote = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "u" })?.value,
        let app = app
      else { return fail(task) }
      if let (data, mime) = MainActor.assumeIsolated({ app.cache.picture(id, remote) }) {
        return respond(task, url, data, mime)
      }
      guard let api = MainActor.assumeIsolated({ app.library.api }), let remoteURL = URL(string: remote),
        ["http", "https"].contains(remoteURL.scheme?.lowercased() ?? "")
      else {
        return fail(task)
      }
      let key = ObjectIdentifier(task)
      active.insert(key)
      Task { @MainActor in
        do {
          let (data, _) = try await api.download(remoteURL)
          app.cache.storePicture(id, remote, data)
          guard self.active.remove(key) != nil else { return }
          self.respond(task, url, data, ArticleCache.mime(of: data))
        } catch {
          guard self.active.remove(key) != nil else { return }
          self.fail(task)
        }
      }
    default:
      fail(task)
    }
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    active.remove(ObjectIdentifier(task))
  }

  private func respond(_ task: any WKURLSchemeTask, _ url: URL, _ data: Data, _ mime: String) {
    let res = HTTPURLResponse(
      url: url, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": mime, "Content-Length": String(data.count), "Cache-Control": "no-store"])!
    task.didReceive(res)
    task.didReceive(data)
    task.didFinish()
  }

  private func fail(_ task: any WKURLSchemeTask) {
    task.didFailWithError(URLError(.fileDoesNotExist))
  }
}

/// A web view whose text menu has *Highlight* beside Copy.
final class ReaderWKWebView: WKWebView {
  var onHighlight: (() -> Void)?

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    // Not what a reader needs: reloading the page, or opening it in a frame.
    menu.items.removeAll { ["WKMenuItemIdentifierReload", "WKMenuItemIdentifierOpenFrameInNewWindow"].contains($0.identifier?.rawValue ?? "") }
    if let i = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }) {
      let item = NSMenuItem(title: "Highlight", action: #selector(highlightSelection), keyEquivalent: "")
      item.target = self
      item.image = NSImage(systemSymbolName: "highlighter", accessibilityDescription: nil)
      menu.insertItem(item, at: i + 1)
    }
  }

  @objc func highlightSelection() { onHighlight?() }
}

/// What the page tells the app, and what the app asks of it.
@MainActor
final class ReaderBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
  let webView: ReaderWKWebView
  let handler = AssetSchemeHandler()
  var onReady: (() -> Void)?
  var onMessage: (([String: Any]) -> Void)?
  var onLink: ((URL) -> Void)?

  override init() {
    let config = WKWebViewConfiguration()
    config.setURLSchemeHandler(handler, forURLScheme: Asset.scheme)
    config.websiteDataStore = .nonPersistent()
    let controller = WKUserContentController()
    config.userContentController = controller
    webView = ReaderWKWebView(frame: .zero, configuration: config)
    super.init()
    controller.add(WeakHandler(self), name: "lofu")
    webView.navigationDelegate = self
    webView.setValue(false, forKey: "drawsBackground")
    webView.allowsMagnification = true
  }

  func load(_ bookmarkId: String) {
    webView.load(URLRequest(url: Asset.page(bookmarkId)))
  }

  func call(_ js: String) async -> Any? {
    try? await webView.evaluateJavaScript(js)
  }

  static func json(_ v: some Encodable) -> String {
    (try? String(decoding: JSONEncoder().encode(v), as: UTF8.self)) ?? "null"
  }

  nonisolated func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
    MainActor.assumeIsolated {
      if let body = message.body as? [String: Any] { onMessage?(body) }
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onReady?() }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = action.request.url else { return decisionHandler(.cancel) }
    if url.scheme == Asset.scheme {
      return decisionHandler(.allow)
    }
    if action.navigationType == .linkActivated { onLink?(url) }
    decisionHandler(.cancel)
  }
}

/// Script handlers are kept strongly by the web view: this breaks the cycle.
final class WeakHandler: NSObject, WKScriptMessageHandler {
  weak var target: (any WKScriptMessageHandler)?
  init(_ t: any WKScriptMessageHandler) { target = t }
  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
    target?.userContentController(c, didReceive: m)
  }
}

struct WebViewHost: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}
