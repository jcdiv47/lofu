import LofuCore
import SwiftUI

@main
struct LofuApp: App {
  @Environment(\.scenePhase) private var phase

  init() {
    // Covers and favicons: kept by the system's URL cache between launches.
    URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
    Appearance.apply()
    MediaPlayback.configureAudioSession()
  }

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(AppModel.shared)
        .tint(Look.stamp)
    }
    .onChange(of: phase) { _, now in
      switch now {
      case .active: AppModel.shared.becameActive()
      case .background: AppModel.shared.resignedActive()
      default: break
      }
    }
  }
}

struct RootView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.horizontalSizeClass) private var width

  var body: some View {
    @Bindable var model = model
    Group {
      if model.login == nil {
        OnboardingView()
      } else if width == .regular {
        SplitRoot()
      } else {
        NavigationStack(path: $model.path) {
          HomeView()
            .withRoutes()
        }
      }
    }
    .sheet(isPresented: $model.showSettings) { SettingsView() }
    .sheet(isPresented: $model.showAdd) { AddBookmarkSheet(into: model.addInto) }
    .sheet(item: $model.editing) { b in EditBookmarkSheet(bookmark: b) }
    .promptAlert($model.prompt)
    .confirmDialog($model.confirm)
    .alert(
      "Couldn't do that", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(model.alert ?? "")
    }
  }
}

/// iPad and wide windows: the Library page as a sidebar beside the bookmarks.
struct SplitRoot: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    NavigationSplitView {
      HomeView()
        .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
    } detail: {
      NavigationStack(path: $model.path) {
        BookmarkListView(source: model.selected ?? .all)
          .id(model.selected ?? .all)
          .withRoutes()
      }
    }
    .onAppear {
      model.split = true
      model.path = []
      if model.selected == nil { model.selected = .all }
    }
    .onDisappear { model.split = false }
  }
}

extension View {
  func withRoutes() -> some View {
    navigationDestination(for: Route.self) { r in
      switch r {
      case .source(let s): BookmarkListView(source: s)
      case .search(let q): BookmarkListView(source: .all, initialQuery: q)
      case .reader(let id): ReaderView(bookmarkId: id)
      case .web(let id): BrowserView(bookmarkId: id)
      }
    }
  }

  /// The system's alert with a text field, asked again with the server's error until it takes the name.
  func promptAlert(_ prompt: Binding<Prompt?>) -> some View {
    modifier(PromptModifier(prompt: prompt))
  }

  func confirmDialog(_ confirm: Binding<Confirm?>) -> some View {
    modifier(ConfirmModifier(confirm: confirm))
  }
}

private struct PromptModifier: ViewModifier {
  @Binding var prompt: Prompt?
  @State private var text = ""
  @State private var error: String?
  @Environment(AppModel.self) private var model

  func body(content: Content) -> some View {
    content
      .alert(
        prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
        presenting: prompt
      ) { p in
        TextField(p.placeholder, text: $text)
          .textInputAutocapitalization(.sentences)
        Button("Cancel", role: .cancel) { prompt = nil }
        Button(p.action) {
          let value = text
          Task {
            do {
              try await p.run(value)
              error = nil
            } catch {
              // Ask again, saying why.
              var again = p
              again.message = error.localizedDescription
              again.text = value
              prompt = again
            }
          }
        }
      } message: { p in
        if let m = p.message { Text(m) }
      }
      .onChange(of: prompt?.id) { _, _ in text = prompt?.text ?? "" }
  }
}

private struct ConfirmModifier: ViewModifier {
  @Binding var confirm: Confirm?
  @Environment(AppModel.self) private var model

  func body(content: Content) -> some View {
    content.confirmationDialog(
      confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
      titleVisibility: .visible, presenting: confirm
    ) { c in
      Button(c.action, role: .destructive) { model.run(c.run) }
      Button("Cancel", role: .cancel) {}
    } message: { c in
      if let m = c.message { Text(m) }
    }
  }
}
