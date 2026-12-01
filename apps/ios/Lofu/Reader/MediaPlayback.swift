import AVFoundation
import AVKit
import WebKit

/// Video and audio in pages opened in the app: they play with the silent
/// switch on, keep playing when the app leaves the screen (the `audio`
/// background mode), and a video can float in Picture in Picture.
enum MediaPlayback {
  /// At launch. The session only becomes active (and pauses other apps'
  /// audio) when a page starts playing.
  static func configureAudioSession() {
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
  }
}

/// Finds the playing video in any frame of a page (YouTube's sits in a
/// cross-origin iframe the page can't reach) and puts it in Picture in
/// Picture. Runs in its own content world, out of the page's sight.
@MainActor
final class PictureInPicture: NSObject, WKScriptMessageHandler {
  private static let world = WKContentWorld.world(name: "lofu-media")
  private static let handler = "lofuMedia"
  private static let script = """
    (() => {
      const post = (playing) => {
        try { webkit.messageHandlers.\(handler).postMessage({ playing }); } catch {}
      };
      const videos = () => [...document.querySelectorAll("video")];
      const playing = () => videos().some((v) => !v.paused && !v.ended);
      const isVideo = (e) => e.target instanceof HTMLVideoElement;
      document.addEventListener("playing", (e) => { if (isVideo(e)) post(true); }, true);
      for (const name of ["pause", "ended", "emptied"]) {
        document.addEventListener(name, (e) => { if (isVideo(e)) post(playing()); }, true);
      }
      // Floats the playing video (or brings it back inline). WebKit's own
      // presentation mode first; the standard API where only it exists.
      globalThis.lofuPictureInPicture = (float) => {
        const all = videos();
        const v = float ? (all.find((v) => !v.paused && !v.ended) ?? all[0])
          : all.find((v) => v.webkitPresentationMode === "picture-in-picture");
        if (!v) return false;
        if (!float) { v.webkitSetPresentationMode("inline"); return true; }
        v.disablePictureInPicture = false;
        if (v.webkitSupportsPresentationMode?.("picture-in-picture")) {
          v.webkitSetPresentationMode("picture-in-picture");
          return true;
        }
        if (document.pictureInPictureEnabled) {
          v.requestPictureInPicture().catch(() => {});
          return true;
        }
        return false;
      };
    })();
    """

  /// Whether a video is playing in some frame; the frame it last played in.
  private(set) var playing = false
  private var frame: WKFrameInfo?
  var onChange: ((Bool) -> Void)?

  /// Adds the script to every frame of pages made with `config`.
  func install(in config: WKWebViewConfiguration) {
    let controller = config.userContentController
    controller.addUserScript(
      WKUserScript(
        source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: Self.world))
    controller.add(WeakHandler(self), contentWorld: Self.world, name: Self.handler)
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let now = (message.body as? [String: Any])?["playing"] as? Bool else { return }
    if now { frame = message.frameInfo }
    playing = now
    onChange?(now)
  }

  /// The device can float videos (iPhones and iPads can; the Simulator can't).
  static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

  /// Floats the video that played last, or brings it back inline. False when there is none.
  @discardableResult
  func set(floating: Bool, in webView: WKWebView) async -> Bool {
    guard let frame else { return false }
    let result = try? await webView.callAsyncJavaScript(
      "return lofuPictureInPicture(float)", arguments: ["float": floating], in: frame,
      contentWorld: Self.world)
    return result as? Bool ?? false
  }

  /// The user content controller keeps its handlers; this one doesn't keep the page alive.
  private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: PictureInPicture?
    init(_ target: PictureInPicture) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
      MainActor.assumeIsolated { target?.userContentController(c, didReceive: message) }
    }
  }
}
