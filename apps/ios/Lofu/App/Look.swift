import SwiftUI
import UIKit

/// lofu's catalog-card palette (as macOS's Theme.swift): warm paper,
/// iron-gall ink, a red stamp, bookcloth-green tags, highlighter yellow;
/// each in its light and dark appearance.
enum Look {
  static let paper = dynamic(0xF3ECE0, 0x1B1915)
  static let paperDeep = dynamic(0xE9E0D0, 0x24211C)
  static let card = dynamic(0xFBF8F2, 0x24211C)
  static let field = dynamic(0xE4DBCA, 0x2A2620)
  static let selected = dynamic(0xDDD2BF, 0x332E27)
  static let ink = dynamic(0x1F1B16, 0xECE4D6)
  static let inkSoft = dynamic(0x5D554A, 0xB3A998)
  static let inkFaint = dynamic(0x968C7D, 0x7D7567)
  static let rule = dynamic(0xD8CDBB, 0x39332B)
  static let stamp = dynamic(0xC2412D, 0xF0694F)
  static let tag = dynamic(0x3D7262, 0x82B8A6)
  static let favorite = dynamic(0xD4952A, 0xE8B04A)
  static let highlight = dynamic(0xF2D37A, 0x6E5A24)

  /// Data colors, the same in both appearances: a site's initial, the library's glyphs.
  static let monograms: [Color] = [0xB4654A, 0x5F7F6A, 0x5B6F93, 0x8A6A9A, 0xA5803F, 0x6B7D7D].map(rgb)
  enum Glyph {
    static let library = rgb(0x4F7FC9)
    static let folder = rgb(0x4F7FC9)
    static let favorites = rgb(0xE0A030)
    static let highlights = rgb(0xB8569E)
    static let trash = rgb(0x8D8577)
    static let tag = rgb(0x8D8577)
    static func type(_ t: String) -> Color {
      switch t {
      case "article": rgb(0xE3843A)
      case "video": rgb(0xA35BD6)
      case "image": rgb(0x3E9E72)
      case "audio": rgb(0xD6566A)
      case "document": rgb(0x33A39B)
      default: rgb(0x8D8577)
      }
    }
  }

  static func rgb(_ v: UInt32) -> Color {
    Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
  }

  static func uiColor(_ light: UInt32, _ dark: UInt32) -> UIColor {
    UIColor { t in
      let v = t.userInterfaceStyle == .dark ? dark : light
      return UIColor(
        red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
        blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
  }

  private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(uiColor: uiColor(light, dark))
  }

  static let paperUI = uiColor(0xF3ECE0, 0x1B1915)
  static let inkUI = uiColor(0x1F1B16, 0xECE4D6)
  static let stampUI = uiColor(0xC2412D, 0xF0694F)
}

extension Font {
  /// Serif for reading and the wordmark, scaled with Dynamic Type.
  static func serif(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
    .system(style, design: .serif).weight(weight)
  }
}

extension View {
  /// Liquid Glass on iOS 26 and later; a material elsewhere.
  @ViewBuilder func glassCapsule(interactive: Bool = true) -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
    } else {
      self.background(.regularMaterial, in: .capsule)
    }
  }

  @ViewBuilder func glassCircle() -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(.regular.tint(Look.stamp).interactive(), in: .circle)
    } else {
      self.background(Look.stamp, in: .circle)
    }
  }

  /// The app's paper behind lists and pages.
  func paperBackground() -> some View {
    self.scrollContentBackground(.hidden).background(Look.paper)
  }
}

/// Applies the app's tint and bar look to UIKit-drawn chrome.
enum Appearance {
  @MainActor static func apply() {
    let nav = UINavigationBar.appearance()
    nav.tintColor = Look.stampUI
    if #unavailable(iOS 26.0) {
      let a = UINavigationBarAppearance()
      a.configureWithDefaultBackground()
      a.largeTitleTextAttributes = [
        .font: UIFont.preferredFont(forTextStyle: .largeTitle).withDesign(.serif, weight: .bold)
      ]
      nav.standardAppearance = a
      nav.scrollEdgeAppearance = a
    }
    let large = UIFont.preferredFont(forTextStyle: .largeTitle).withDesign(.serif, weight: .bold)
    nav.largeTitleTextAttributes = [.font: large, .foregroundColor: Look.inkUI]
    nav.titleTextAttributes = [
      .font: UIFont.preferredFont(forTextStyle: .headline).withDesign(.serif, weight: .semibold),
      .foregroundColor: Look.inkUI,
    ]
  }
}

extension UIFont {
  func withDesign(_ design: UIFontDescriptor.SystemDesign, weight: UIFont.Weight) -> UIFont {
    let d = fontDescriptor.withDesign(design)?.addingAttributes([
      .traits: [UIFontDescriptor.TraitKey.weight: weight]
    ])
    return d.map { UIFont(descriptor: $0, size: 0) } ?? self
  }
}
