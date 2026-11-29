import LofuCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "lofu" in another app's share sheet: saves the shared link straight away,
/// says so, and closes. The bookmark lands in Unsorted and the server reads
/// the page afterwards. The login comes from the Keychain group the app
/// shares (`LoginStore`), the link from `Links.extractUrl` (LofuCore).
final class ShareViewController: UIViewController {
  private let model = ShareModel()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(ShareLook.paper)
    let card = UIHostingController(
      rootView: ShareCard(
        model: model,
        retry: { [weak self] in
          guard let self else { return }
          Task {
            await self.model.retry()
            await self.finishIfSaved()
          }
        },
        close: { [weak self] in self?.close() }))
    card.view.backgroundColor = .clear
    addChild(card)
    card.view.frame = view.bounds
    card.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(card.view)
    card.didMove(toParent: self)

    let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
    Task {
      await model.save(items)
      await finishIfSaved()
    }
  }

  private func finishIfSaved() async {
    guard case .saved = model.state else { return }
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    try? await Task.sleep(for: .seconds(1.2))
    close()
  }

  private var closed = false

  private func close() {
    guard !closed else { return }
    closed = true
    extensionContext?.completeRequest(returningItems: nil)
  }
}

@MainActor @Observable
final class ShareModel {
  enum State: Equatable {
    case saving
    case saved(title: String, domain: String, isNew: Bool)
    case failed(String)
  }

  private(set) var state = State.saving
  private var link: String?

  func save(_ items: [NSExtensionItem]) async {
    link = await sharedLink(in: items)
    await retry()
  }

  func retry() async {
    guard let link else {
      state = .failed("There's no web address in what was shared.")
      return
    }
    guard let login = LoginStore.fromBundle().load() else {
      state = .failed("Open lofu and connect it to your server, then share again.")
      return
    }
    state = .saving
    do {
      let (b, created) = try await APIClient(login: login).create(link)
      state = .saved(title: b.displayTitle, domain: b.site, isNew: created)
    } catch let e as APIError {
      state = .failed(
        e == .unauthorized ? "The server didn't accept lofu's token." : e.localizedDescription)
    } catch {
      state = .failed(error.localizedDescription)
    }
  }

  var address: String {
    guard let link, let u = URL(string: link) else { return link ?? "" }
    return (u.host() ?? link).replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
  }
}

/// The web link in what was shared: a URL (Safari, most apps) before text,
/// which may be share text with the link inside.
@MainActor func sharedLink(in items: [NSExtensionItem]) async -> String? {
  let providers = items.flatMap { $0.attachments ?? [] }
  for p in providers where p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
    if let s = await load(p, .url), let u = URL(string: s),
      ["http", "https"].contains(u.scheme?.lowercased() ?? "")
    {
      return s
    }
  }
  var texts: [String] = []
  for p in providers where p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
    if let s = await load(p, .plainText) { texts.append(s) }
  }
  texts += items.compactMap { $0.attributedContentText?.string }
  return texts.lazy.compactMap(Links.extractUrl).first
}

@MainActor private func load(_ provider: NSItemProvider, _ type: UTType) async -> String? {
  await withCheckedContinuation { done in
    provider.loadItem(forTypeIdentifier: type.identifier) { item, _ in
      switch item {
      case let u as URL: done.resume(returning: u.absoluteString)
      case let s as String: done.resume(returning: s)
      case let s as NSAttributedString: done.resume(returning: s.string)
      case let d as Data:
        done.resume(
          returning: type == .url
            ? URL(dataRepresentation: d, relativeTo: nil)?.absoluteString
            : String(data: d, encoding: .utf8))
      default: done.resume(returning: nil)
      }
    }
  }
}

/// The palette of `lib/look.ts`: warm paper, iron-gall ink, the red stamp.
enum ShareLook {
  static let paper = dynamic(0xF3ECE0, 0x1B1915)
  static let ink = dynamic(0x1F1B16, 0xECE4D6)
  static let inkSoft = dynamic(0x5D554A, 0xB3A998)
  static let stamp = dynamic(0xC2412D, 0xF0694F)

  private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(
      uiColor: UIColor { t in
        let v = t.userInterfaceStyle == .dark ? dark : light
        return UIColor(
          red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
          blue: CGFloat(v & 0xFF) / 255, alpha: 1)
      })
  }
}

struct ShareCard: View {
  let model: ShareModel
  let retry: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("lofu")
          .font(.system(.title2, design: .serif).italic())
          .foregroundStyle(ShareLook.ink)
        Spacer()
        Button("Done", action: close)
          .font(.headline)
          .foregroundStyle(ShareLook.ink)
      }
      .padding(.horizontal, 20)
      .padding(.top, 18)

      Spacer()
      VStack(spacing: 14) {
        status.frame(height: 56)
        Text(headline)
          .font(.system(.title, design: .serif).weight(.semibold))
          .foregroundStyle(ShareLook.ink)
        Text(detail)
          .font(.callout)
          .foregroundStyle(isFailed ? ShareLook.stamp : ShareLook.inkSoft)
          .multilineTextAlignment(.center)
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 32)
      .frame(maxWidth: 520)
      .accessibilityElement(children: .combine)
      Spacer()

      if isFailed {
        Button(action: retry) {
          Text("Try again")
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(ShareLook.paper)
            .background(ShareLook.ink, in: .capsule)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: 520)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShareLook.paper)
    .animation(.snappy, value: model.state)
  }

  @ViewBuilder private var status: some View {
    switch model.state {
    case .saving:
      ProgressView().controlSize(.large).tint(ShareLook.inkSoft)
    case .saved:
      Image(systemName: "checkmark.circle.fill")
        .font(.system(size: 52))
        .foregroundStyle(ShareLook.ink)
        .transition(.scale.combined(with: .opacity))
    case .failed:
      Image(systemName: "exclamationmark.circle.fill")
        .font(.system(size: 52))
        .foregroundStyle(ShareLook.stamp)
    }
  }

  private var isFailed: Bool {
    if case .failed = model.state { true } else { false }
  }

  private var headline: String {
    switch model.state {
    case .saving: "Saving…"
    case .saved(_, _, let isNew): isNew ? "Saved" : "Already saved"
    case .failed: "Couldn't save"
    }
  }

  private var detail: String {
    switch model.state {
    case .saving: model.address
    case .saved(_, let domain, _): domain.isEmpty ? model.address : domain
    case .failed(let message): message
    }
  }
}
