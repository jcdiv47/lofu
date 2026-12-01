import AppKit
import LofuCore
import SwiftUI
import WebKit

/// The original page in the app, with Back, Forward, Reload and Open in Browser.
/// A YouTube video plays in the app's own player page instead (see `YouTube`).
@MainActor @Observable
final class BrowserModel: NSObject, WKNavigationDelegate, WKUIDelegate {
  let webView: WKWebView
  private(set) var canGoBack = false
  private(set) var canGoForward = false
  private(set) var loading = false
  private(set) var title = ""
  private(set) var url: URL?
  /// The video the player page plays, when the bookmark is one.
  private(set) var video: YouTube.Video?
  private let playerOrigin = YouTube.origin(bundleId: Bundle.main.bundleIdentifier)
  @ObservationIgnored private var observers: [NSKeyValueObservation] = []

  override init() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .default()
    // Players' own full-screen buttons (YouTube's included).
    config.preferences.isElementFullscreenEnabled = true
    webView = WKWebView(frame: .zero, configuration: config)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    webView.allowsMagnification = true
    observers = [
      webView.observe(\.canGoBack) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
      webView.observe(\.canGoForward) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
      webView.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.loading = w.isLoading } },
      webView.observe(\.title) { [weak self] w, _ in MainActor.assumeIsolated { self?.title = w.title ?? "" } },
      webView.observe(\.url) { [weak self] w, _ in MainActor.assumeIsolated { self?.url = w.url } },
    ]
  }

  func open(_ url: URL, title: String) {
    guard webView.url == nil else { return }
    if let v = YouTube.video(url.absoluteString) {
      video = v
      webView.loadHTMLString(YouTube.playerHTML(v, title: title), baseURL: playerOrigin)
    } else {
      webView.load(URLRequest(url: url))
    }
  }

  /// The page being shown, as the web knows it: the player page is the video on YouTube.
  var pageURL: URL? {
    if let url, url.host() == playerOrigin.host(), let video { return video.watchURL }
    return url
  }

  /// Links that open a new window open here instead.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let u = navigationAction.request.url { webView.load(URLRequest(url: u)) }
    return nil
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    if let u = action.request.url, let s = u.scheme?.lowercased(), !["http", "https", "about", "data", "blob"].contains(s) {
      // Only open external handlers on explicit link clicks (never automatic redirects or file://).
      if action.navigationType == .linkActivated && s == "mailto" { NSWorkspace.shared.open(u) }
      return decisionHandler(.cancel)
    }
    decisionHandler(.allow)
  }
}

struct BrowserView: View {
  @Environment(AppModel.self) private var app
  let id: String
  @State private var model = BrowserModel()

  var body: some View {
    let b = app.library.bookmark(id)
    WebViewHost(webView: model.webView)
      .overlay(alignment: .top) {
        if model.loading { ProgressView().progressViewStyle(.linear).tint(Palette.stamp).frame(height: 2) }
      }
      .navigationTitle(model.title.isEmpty ? (b?.displayTitle ?? "") : model.title)
      .navigationSubtitle(model.pageURL?.host() ?? b?.site ?? "")
      .onAppear { if let b, let u = URL(string: b.url) { model.open(u, title: b.displayTitle) } }
      // The labelled Library button replaces the stack's own back chevron,
      // which looked the same as the page's Back.
      .navigationBarBackButtonHidden(true)
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Button {
            app.back()
          } label: {
            Label("Library", systemImage: "chevron.backward").labelStyle(.titleAndIcon)
          }
          .help("Back to the Library (⌘[)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
          Button {
            model.webView.goBack()
          } label: {
            Label("Back", systemImage: "chevron.backward")
          }
          .disabled(!model.canGoBack)
          .help("Back")
          Button {
            model.webView.goForward()
          } label: {
            Label("Forward", systemImage: "chevron.forward")
          }
          .disabled(!model.canGoForward)
          .help("Forward")
          Button {
            if model.loading { model.webView.stopLoading() } else { model.webView.reload() }
          } label: {
            Label(model.loading ? "Stop" : "Reload", systemImage: model.loading ? "xmark" : "arrow.clockwise")
          }
          .help(model.loading ? "Stop" : "Reload")
        }
        if #available(macOS 26.0, *) {
          ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
          Button {
            if let u = model.pageURL ?? b.flatMap({ URL(string: $0.url) }) { NSWorkspace.shared.open(u) }
          } label: {
            Label("Open in browser", systemImage: "safari")
          }
          .help("Open in Browser (⇧⌘O)")
        }
        if #available(macOS 26.0, *) {
          ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        if let b {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              BookmarkMenu(bookmark: b)
            } label: {
              Label("More", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help("More")
          }
        }
      }
  }
}
