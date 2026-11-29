import AppKit
import SwiftUI

/// The catalog-card palette shared with the browser extension and the reader
/// (apps/reader/lib/look.ts): warm paper, iron-gall ink, a red stamp,
/// bookcloth-green tags, highlighter yellow. Each color follows the system
/// appearance.
enum Palette {
  static func dynamic(_ light: UInt32, _ dark: UInt32, alpha: (CGFloat, CGFloat) = (1, 1)) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      return NSColor(hex: isDark ? dark : light, alpha: isDark ? alpha.1 : alpha.0)
    })
  }

  static let paper = dynamic(0xf3ece0, 0x1b1915)
  static let paperDeep = dynamic(0xe9e0d0, 0x24211c)
  static let sidebar = dynamic(0xebe3d5, 0x161411)
  static let card = dynamic(0xfbf8f2, 0x24211c)
  static let cardHover = dynamic(0xfffdf9, 0x2a2620)
  static let field = dynamic(0xe4dbca, 0x2a2620)
  static let selected = dynamic(0xddd2bf, 0x332e27)
  static let ink = dynamic(0x1f1b16, 0xece4d6)
  static let inkSoft = dynamic(0x5d554a, 0xb3a998)
  static let inkFaint = dynamic(0x968c7d, 0x7d7567)
  static let rule = dynamic(0xd8cdbb, 0x39332b)
  static let ruleSoft = dynamic(0xe3dacb, 0x2e2a24)
  static let ruleStrong = dynamic(0xb8ab95, 0x5a5145)
  static let stamp = dynamic(0xc2412d, 0xf0694f)
  static let stampSoft = dynamic(0xc2412d, 0xf0694f, alpha: (0.12, 0.14))
  static let tag = dynamic(0x3d7262, 0x82b8a6)
  static let favorite = dynamic(0xd4952a, 0xe8b04a)
  static let highlight = dynamic(0xf2d37a, 0x6e5a24)

  /// Data colors, the same in both appearances: a site's initial, the glyphs.
  static let monograms: [Color] = [0xb4654a, 0x5f7f6a, 0x5b6f93, 0x8a6a9a, 0xa5803f, 0x6b7d7d]
    .map { Color(nsColor: NSColor(hex: $0)) }

  enum Glyph {
    static let library = Color(nsColor: NSColor(hex: 0x4f7fc9))
    static let folder = Color(nsColor: NSColor(hex: 0x4f7fc9))
    static let favorites = Color(nsColor: NSColor(hex: 0xe0a030))
    static let highlights = Color(nsColor: NSColor(hex: 0xb8569e))
    static let trash = Color(nsColor: NSColor(hex: 0x8d8577))
    static let tag = Color(nsColor: NSColor(hex: 0x8d8577))
    static let unsorted = Color(nsColor: NSColor(hex: 0x8d8577))
  }

  /// CSS for the reader's web view: both appearances, as `look.ts` has them.
  static let css = """
    :root {
      --paper: #f3ece0; --paper-deep: #e9e0d0; --card: #fbf8f2; --ink: #1f1b16; --ink-soft: #5d554a;
      --ink-faint: #968c7d; --rule: #d8cdbb; --rule-soft: #e3dacb; --stamp: #c2412d; --tag: #3d7262;
      --highlight: #f2d37a; --code: #e9e0d0;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --paper: #1b1915; --paper-deep: #24211c; --card: #24211c; --ink: #ece4d6; --ink-soft: #b3a998;
        --ink-faint: #7d7567; --rule: #39332b; --rule-soft: #2e2a24; --stamp: #f0694f; --tag: #82b8a6;
        --highlight: #6e5a24; --code: #24211c;
      }
    }
    """
}

extension NSColor {
  convenience init(hex: UInt32, alpha: CGFloat = 1) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
      blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
  }
}

extension Font {
  /// Serif for reading and the wordmark (`fonts.serif`).
  static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .serif)
  }
}

/// A site's initial on its color, where there's no favicon.
struct Monogram: View {
  var domain: String
  var size: CGFloat = 16

  var body: some View {
    let letter = domain.replacingOccurrences(of: "www.", with: "").first.map { String($0).uppercased() } ?? "•"
    let k = domain.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
    RoundedRectangle(cornerRadius: size * 0.25)
      .fill(Palette.monograms[k % Palette.monograms.count])
      .frame(width: size, height: size)
      .overlay(
        Text(letter).font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(.white))
  }
}

extension View {
  /// Liquid Glass where the system has it (macOS 26), the material before.
  @ViewBuilder
  func glassBackground(cornerRadius: CGFloat = 12) -> some View {
    if #available(macOS 26.0, *) {
      self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    } else {
      self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
    }
  }

  /// A round, filled button (the toolbar's `+`). Without `.circle` the glass
  /// style draws a capsule as wide as the toolbar item.
  @ViewBuilder
  func prominentGlassButton() -> some View {
    if #available(macOS 26.0, *) {
      self.buttonStyle(.glassProminent).buttonBorderShape(.circle)
    } else {
      self.buttonStyle(.borderedProminent).buttonBorderShape(.circle)
    }
  }

  /// A bar pinned to the bottom of a scroll view that content scrolls under
  /// without showing through: the system's hard scroll edge on macOS 26, a
  /// material before.
  @ViewBuilder
  func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
    if #available(macOS 26.0, *) {
      self.safeAreaBar(edge: .bottom, spacing: 0, content: bar).scrollEdgeEffectStyle(.hard, for: .bottom)
    } else {
      self.safeAreaInset(edge: .bottom, spacing: 0) { bar().background(.bar) }
    }
  }
}
