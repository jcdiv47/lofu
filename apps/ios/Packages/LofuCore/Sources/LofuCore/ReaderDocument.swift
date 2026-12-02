import Foundation

/// The article as the reader's web view shows it: the Markdown as HTML, its
/// pictures through the app's `lofu-asset:` scheme (served from the device's
/// copies, fetched and kept on first sight), formulas as the server's SVG in
/// the ink of each appearance.
public enum ReaderDocument {
  public static let scheme = "lofu-asset"

  /// The asset URL of a picture of bookmark `id` that lives at `remote`.
  public static func assetURL(_ id: String, remote: String) -> String {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=+?#")
    let u = remote.addingPercentEncoding(withAllowedCharacters: allowed) ?? remote
    return "\(scheme)://picture/\(ArticleFiles.safe(id))?u=\(u)"
  }

  /// The remote URL an asset URL stands for.
  public static func remote(of asset: URL) -> String? {
    URLComponents(url: asset, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "u" }?
      .value
  }

  /// The article's body HTML.
  public static func body(_ a: Article, bookmarkId id: String, pageURL: String) -> String {
    var images: [String: ContentImage] = [:]
    for i in a.images { images[i.src] = i }
    var formulas: [String: ContentFormula] = [:]
    for f in a.formulas { formulas[f.tex.trimmingCharacters(in: .whitespacesAndNewlines)] = f }
    let base = URL(string: pageURL)
    var r = MarkdownRenderer(
      resolveImage: { src in
        if let i = images[src], let proxy = i.proxy { return assetURL(id, remote: proxy) }
        if src.hasPrefix("data:") { return src }
        guard let u = URL(string: src, relativeTo: base)?.absoluteURL,
          ["http", "https"].contains(u.scheme?.lowercased() ?? "")
        else { return "" }
        return assetURL(id, remote: u.absoluteString)
      },
      formula: { tex, display in
        guard let f = formulas[tex.trimmingCharacters(in: .whitespacesAndNewlines)] else { return nil }
        // Sized for 18-pixel text; scaled with the reader's text by `em`.
        let w = String(format: "%.3f", f.width / 18)
        let h = String(format: "%.3f", f.height / 18)
        let depth = String(format: "%.3f", (f.depth ?? 0) / 18)
        let style =
          display
          ? "width:\(w)em;height:\(h)em"
          : "width:\(w)em;height:\(h)em;vertical-align:-\(depth)em"
        let alt = MarkdownRenderer.escape(tex)
        return zip(["ink-light", "ink-dark"], Inks.all).map { cls, ink in
          "<img class=\"formula \(cls)\" src=\"\(assetURL(id, remote: f.url(ink: ink)))\" alt=\"\(alt)\" style=\"\(style)\">"
        }.joined()
      },
      imageSize: { src in
        guard let i = images[src], let w = i.width, let h = i.height else { return nil }
        return (w, h)
      })
    return r.render(a.markdown ?? "")
  }
}
