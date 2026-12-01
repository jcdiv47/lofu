import LofuCore
import SwiftUI
import UIKit
import WebKit

/// The page in the app (screens/Browser.tsx): back, forward, reload and
/// Safari on a bar of glass along the bottom, the bookmark's menu in the
/// header. A page that tries to hand the reader to its app (`zhihu://…`)
/// stays where it is; that refusal isn't shown as an error. A YouTube video
/// plays in the app's own player page instead (see `YouTube`). A playing
/// video can float in Picture in Picture, and does when the app is left.
@MainActor @Observable
final class BrowserModel: NSObject, WKNavigationDelegate, WKUIDelegate {
  var canGoBack = false
  var canGoForward = false
  var loading = false
  var progress = 0.0
  var title = ""
  var error: String?
  /// A video is playing in the page, so Picture in Picture can take it.
  var videoPlaying = false
  @ObservationIgnored var webView: WKWebView?
  @ObservationIgnored private let pip = PictureInPicture()
  /// The video the player page plays, when the bookmark is one.
  @ObservationIgnored private(set) var video: YouTube.Video?
  private let playerOrigin = YouTube.origin(bundleId: Bundle.main.bundleIdentifier)
  @ObservationIgnored private var observers: [NSKeyValueObservation] = []

  func make(_ url: URL, title: String) -> WKWebView {
    if let webView { return webView }
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.allowsPictureInPictureMediaPlayback = true
    // Players' own full-screen buttons (YouTube's included).
    config.preferences.isElementFullscreenEnabled = true
    pip.install(in: config)
    pip.onChange = { [weak self] playing in self?.videoPlaying = playing }
    // Leaving the app while a video plays floats it: WebKit pauses a video
    // in the background unless it floats. It goes back inline on return.
    // (Resigning, not entering the background: by then the video is paused.)
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    center.addObserver(
      self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    let web = WKWebView(frame: .zero, configuration: config)
    web.allowsBackForwardNavigationGestures = true
    web.navigationDelegate = self
    web.uiDelegate = self
    web.backgroundColor = Look.paperUI
    observers = [
      web.observe(\.canGoBack) { [weak self] w, _ in Task { @MainActor in self?.canGoBack = w.canGoBack } },
      web.observe(\.canGoForward) { [weak self] w, _ in Task { @MainActor in self?.canGoForward = w.canGoForward } },
      web.observe(\.isLoading) { [weak self] w, _ in Task { @MainActor in self?.loading = w.isLoading } },
      web.observe(\.estimatedProgress) { [weak self] w, _ in Task { @MainActor in self?.progress = w.estimatedProgress } },
      web.observe(\.title) { [weak self] w, _ in Task { @MainActor in self?.title = w.title ?? "" } },
    ]
    if let v = YouTube.video(url.absoluteString) {
      video = v
      web.backgroundColor = .black
      web.loadHTMLString(YouTube.playerHTML(v, title: title), baseURL: playerOrigin)
    } else {
      web.load(URLRequest(url: url))
    }
    webView = web
    return web
  }

  /// Floats the playing video in Picture in Picture.
  func pictureInPicture() {
    guard let webView else { return }
    Task { await pip.set(floating: true, in: webView) }
  }

  /// Floating because the app was left, so to come back inline on return.
  @ObservationIgnored private var floatedForBackground = false

  @objc private func willResignActive() {
    guard videoPlaying, PictureInPicture.supported, let webView else { return }
    floatedForBackground = true
    Task { await pip.set(floating: true, in: webView) }
  }

  @objc private func didBecomeActive() {
    guard floatedForBackground, let webView else { return }
    floatedForBackground = false
    Task { await pip.set(floating: false, in: webView) }
  }

  /// The page being shown, as the web knows it: the player page is the video on YouTube.
  var pageURL: URL? {
    let url = webView?.url
    if let url, url.host() == playerOrigin.host(), let video { return video.watchURL }
    return url
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let scheme = action.request.url?.scheme?.lowercased() ?? ""
    // Web pages only: an app's own scheme (zhihu://, weixin://) is ignored quietly.
    decisionHandler(["http", "https", "about", "blob", "data"].contains(scheme) ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { error = nil }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
    report(error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { report(error) }

  private func report(_ error: any Error) {
    let e = error as NSError
    // Cancelled, or interrupted by a refused navigation (an app's scheme): not a failure.
    if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
    self.error = e.localizedDescription
  }

  /// Links that open a new window load here.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if action.targetFrame == nil { webView.load(action.request) }
    return nil
  }
}

struct BrowserContainer: UIViewRepresentable {
  let browser: BrowserModel
  let url: URL
  let title: String
  func makeUIView(context: Context) -> WKWebView { browser.make(url, title: title) }
  func updateUIView(_ view: WKWebView, context: Context) {}
}

struct BrowserView: View {
  let bookmarkId: String
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var browser = BrowserModel()

  var body: some View {
    let b = model.library.bookmark(bookmarkId)
    Group {
      if let b, let url = URL(string: b.url) {
        BrowserContainer(browser: browser, url: url, title: b.displayTitle)
          .ignoresSafeArea(edges: .bottom)
          .overlay(alignment: .top) {
            if browser.loading {
              ProgressView(value: browser.progress).progressViewStyle(.linear).tint(Look.stamp)
            }
          }
          .overlay {
            if let e = browser.error {
              ContentUnavailableView {
                Label("Can't Open the Page", systemImage: "exclamationmark.triangle")
              } description: {
                Text(e)
              } actions: {
                Button("Try Again") { browser.webView?.reload() }
              }
              .background(Look.paper)
            }
          }
      } else {
        ContentUnavailableView("This bookmark is gone.", systemImage: "questionmark")
      }
    }
    .navigationTitle(browser.title.isEmpty ? (b?.site ?? "") : browser.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let b {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            BookmarkMenu(bookmark: b, place: .web) { dismiss() }
          } label: {
            Image(systemName: "ellipsis")
          }
          .accessibilityLabel("More")
        }
        ToolbarItemGroup(placement: .bottomBar) {
          Button { browser.webView?.goBack() } label: { Image(systemName: "chevron.backward") }
            .disabled(!browser.canGoBack)
            .accessibilityLabel("Back")
          Spacer()
          Button { browser.webView?.goForward() } label: { Image(systemName: "chevron.forward") }
            .disabled(!browser.canGoForward)
            .accessibilityLabel("Forward")
          Spacer()
          Button {
            if browser.loading { browser.webView?.stopLoading() } else { browser.webView?.reload() }
          } label: {
            Image(systemName: browser.loading ? "xmark" : "arrow.clockwise")
          }
          .accessibilityLabel(browser.loading ? "Stop" : "Reload")
          Spacer()
          if browser.videoPlaying && PictureInPicture.supported {
            Button { browser.pictureInPicture() } label: { Image(systemName: "pip.enter") }
              .accessibilityLabel("Picture in Picture")
            Spacer()
          }
          Button {
            if let u = browser.pageURL ?? URL(string: b.url) { UIApplication.shared.open(u) }
          } label: {
            Image(systemName: "safari")
          }
          .accessibilityLabel("Open in Safari")
        }
      }
    }
  }
}
