import LofuCore
import SwiftUI

/// The Settings window (⌘,): the connection, reading, and offline reading.
struct SettingsView: View {
  var body: some View {
    TabView {
      ConnectionSettings().tabItem { Label("Connection", systemImage: "server.rack") }
      ReadingSettings().tabItem { Label("Reading", systemImage: "book") }
      OfflineSettings().tabItem { Label("Offline", systemImage: "arrow.down.circle") }
    }
    .frame(width: 520)
    .scenePadding()
  }
}

struct ConnectionSettings: View {
  @Environment(AppModel.self) private var app
  @State private var server = ""
  @State private var token = ""
  @State private var busy = false
  @State private var message: String?
  @State private var failed = false

  var body: some View {
    Form {
      Section {
        TextField("Address", text: $server, prompt: Text("https://lofu.example.com"))
        SecureField("Token", text: $token)
        HStack {
          Text(message ?? "The lofu server on your network or tailnet.")
            .font(.callout).foregroundStyle(failed ? Palette.stamp : .secondary)
          Spacer()
          Button(busy ? "Connecting…" : "Connect") { connect() }
            .disabled(busy || server.isEmpty || token.isEmpty)
        }
      } header: {
        Text("Server")
      }
      if app.isConnected {
        Section {
          LabeledContent("Library", value: "\(app.library.counts.all) bookmarks, \(app.library.collections.count) collections")
          LabeledContent("Waiting to send", value: "\(app.library.outbox.count)")
          LabeledContent("Last synced") {
            TimelineView(.periodic(from: .now, by: 15)) { _ in
              Text(syncStatus).foregroundStyle(app.library.syncError != nil ? Palette.stamp : .secondary)
            }
          }
          HStack {
            Button("Sync Now") { app.syncNow() }
            Spacer()
            Button("Sign Out…", role: .destructive) { app.disconnect() }
          }
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      server = app.config?.server ?? ""
      token = app.config?.token ?? ""
    }
  }

  private var syncStatus: String {
    let lib = app.library
    if lib.syncing { return "Syncing…" }
    let when = lib.lastSynced.map { $0.formatted(.relative(presentation: .named)) }
    let problem = lib.offline ? "Offline" : lib.syncError
    switch (problem, when) {
    case let (p?, w?): return "\(p) · last \(w)"
    case let (p?, nil): return p
    case let (nil, w?): return w
    case (nil, nil): return "Not yet"
    }
  }

  private func connect() {
    busy = true
    message = nil
    Task {
      do {
        try await app.connect(server: server, token: token)
        message = "Connected."
        failed = false
      } catch {
        message = error.localizedDescription
        failed = true
      }
      busy = false
    }
  }
}

struct ReadingSettings: View {
  @Environment(AppModel.self) private var app
  @State private var site = ""
  @State private var error: String?

  var body: some View {
    @Bindable var app = app
    Form {
      Section("Opening bookmarks") {
        Picker("Open bookmarks in", selection: $app.prefs.openIn) {
          ForEach(OpenIn.allCases, id: \.self) { Text($0.label).tag($0) }
        }
      }
      Section {
        ForEach(app.library.skipDomains, id: \.self) { d in
          HStack {
            Text(d)
            Spacer()
            Button {
              save(app.library.skipDomains.filter { $0 != d })
            } label: {
              Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(d)")
          }
        }
        HStack {
          TextField("Add a site", text: $site, prompt: Text("example.com")).onSubmit(add)
          Button("Add", action: add).disabled(site.isEmpty)
        }
        if let error { Text(error).font(.callout).foregroundStyle(Palette.stamp) }
      } header: {
        Text("Open as web pages")
      } footer: {
        Text("Bookmarks from these sites open as the page itself. The server doesn't read them.")
      }
      Section("Dates and times") {
        Picker("Time format", selection: $app.prefs.timeFormat) {
          ForEach(TimeFormat.allCases, id: \.self) { Text($0.label).tag($0) }
        }
      }
    }
    .formStyle(.grouped)
  }

  private func add() {
    guard let d = URLNormalize.siteDomain(site) else {
      error = "Type a site as example.com, or paste an address on it."
      return
    }
    error = nil
    site = ""
    if !app.library.skipDomains.contains(d) { save(app.library.skipDomains + [d]) }
  }

  private func save(_ list: [String]) {
    Task {
      do { try await app.library.setSkipDomains(list) } catch { self.error = error.localizedDescription }
    }
  }
}

struct OfflineSettings: View {
  @Environment(AppModel.self) private var app
  @State private var bytes: Int64 = 0
  @State private var confirmClear = false

  var body: some View {
    @Bindable var cache = app.cache
    Form {
      Section {
        Picker("Download ahead", selection: $cache.mode) {
          ForEach(KeepMode.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .onChange(of: cache.mode) { _, _ in download(retry: false) }
        LabeledContent("On this Mac", value: summary)
        if let d = app.cache.downloading {
          ProgressView(value: Double(d.done), total: Double(max(1, d.total))) {
            Text("Downloading \(d.done) of \(d.total)…")
          }
        }
        HStack {
          Button("Download Now") { download(retry: true) }.disabled(app.cache.downloading != nil)
          Spacer()
          Button("Remove from This Mac…", role: .destructive) { confirmClear = true }
            .disabled(app.cache.keptCount == 0)
        }
      } header: {
        Text("Reading offline")
      } footer: {
        Text("Articles you open are kept too, with their pictures, so they open without the server.")
      }
    }
    .formStyle(.grouped)
    .task(id: app.cache.keptCount) { bytes = app.cache.bytes() }
    .confirmationDialog("Remove the articles kept on this Mac?", isPresented: $confirmClear) {
      Button("Remove", role: .destructive) {
        app.cache.clear()
        app.library.store.clearArticleText()
        bytes = app.cache.bytes()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("They download again as Download ahead says, or when opened.")
    }
  }

  private var summary: String {
    let n = app.cache.keptCount
    if n == 0 { return "No articles yet" }
    return "\(n) article\(n == 1 ? "" : "s"), \(Format.bytes(bytes))"
  }

  private func download(retry: Bool) {
    Task {
      await app.cache.prefetch(library: app.library, retry: retry)
      bytes = app.cache.bytes()
    }
  }
}
