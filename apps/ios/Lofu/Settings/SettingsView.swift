import LofuCore
import SwiftUI

/// The first launch: the server's address and a token, checked before they're kept.
struct OnboardingView: View {
  @Environment(AppModel.self) private var model
  @State private var server = ""
  @State private var token = ""
  @State private var checking = false
  @State private var error: String?
  var isSheet = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section {
          VStack(alignment: .leading, spacing: 10) {
            Image("Logo")
              .resizable()
              .frame(width: 72, height: 72)
              .clipShape(.rect(cornerRadius: 16, style: .continuous))
              .accessibilityHidden(true)
            Text("lofu")
              .font(.system(size: 44, weight: .regular, design: .serif).italic())
              .foregroundStyle(Look.ink)
            Text("Read what you save, on your own server.")
              .font(.serif(.title3))
              .foregroundStyle(Look.inkSoft)
          }
          .padding(.vertical, 12)
          .listRowBackground(Color.clear)
        }
        Section {
          TextField("https://lofu.example.com", text: $server)
            .keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("server-field")
          SecureField("API token (lofu_…)", text: $token)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("token-field")
        } header: {
          Text("Your Server")
        } footer: {
          Text("Make a token on the server with `lofu token create`. The share extension uses this login too.")
        }
        if let error {
          Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Look.stamp) }
        }
        Section {
          Button {
            connect()
          } label: {
            HStack {
              Spacer()
              if checking { ProgressView() } else { Text("Connect").font(.headline) }
              Spacer()
            }
          }
          .disabled(server.isEmpty || token.isEmpty || checking)
          .accessibilityIdentifier("connect")
        }
      }
      .paperBackground()
      .navigationTitle(isSheet ? "Connection" : "")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if isSheet { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      }
      .onAppear {
        if let l = model.login {
          server = l.server
          token = l.token
        }
      }
    }
  }

  private func connect() {
    checking = true
    error = nil
    Task {
      do {
        try await model.connect(server: server, token: token)
        if isSheet { dismiss() }
      } catch {
        self.error = error.localizedDescription
      }
      checking = false
    }
  }
}

/// Settings: the connection, how bookmarks open and read, and what's kept for reading offline.
struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var changingLogin = false
  @State private var bytes: Int64 = 0
  @State private var newSite = ""
  @State private var siteError: String?

  var body: some View {
    @Bindable var model = model
    NavigationStack {
      Form {
        Section("Connection") {
          LabeledContent("Server", value: model.login?.server ?? "—")
          LabeledContent("Token", value: model.login.map { String($0.token.prefix(9)) + "…" } ?? "—")
          Button("Change Server or Token…") { changingLogin = true }
          Button("Sync Now") { Task { await model.library.sync() } }
            .disabled(model.library.syncing)
          SyncStatus().frame(maxWidth: .infinity, alignment: .leading)
          Button("Sign Out", role: .destructive) {
            model.signOut()
            dismiss()
          }
        }

        Section("Reading") {
          Picker("Open bookmarks in", selection: $model.prefs.openIn) {
            ForEach(OpenIn.allCases, id: \.self) { Text($0.title).tag($0) }
          }
          Picker("Time format", selection: $model.prefs.timeFormat) {
            ForEach(TimeFormat.allCases, id: \.self) { Text($0.title).tag($0) }
          }
          NavigationLink {
            sites
          } label: {
            LabeledContent("Open as web pages", value: "\(model.library.skipDomains.count)")
          }
        }

        Section {
          Picker("Keep", selection: $model.prefs.keepMode) {
            ForEach(KeepMode.allCases, id: \.self) { Text($0.title).tag($0) }
          }
          LabeledContent("Articles kept", value: "\(model.offline.keptCount)")
          LabeledContent("Space used", value: Format.bytes(bytes))
          if let p = model.offline.progress {
            ProgressView(value: Double(p.done), total: Double(max(1, p.total))) {
              Text("Downloading \(p.done) of \(p.total)…").font(.footnote)
            }
          }
          Button("Download Now") { model.prefetch(retry: true) }
            .disabled(model.offline.progress != nil)
          Button("Clear Cache", role: .destructive) {
            model.offline.clear()
            bytes = model.offline.bytes()
          }
        } header: {
          Text("Offline Reading")
        } footer: {
          Text("Articles you open are always kept. Pictures are kept beside them.")
        }

        Section {
          LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        }
      }
      .paperBackground()
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .sheet(isPresented: $changingLogin) { OnboardingView(isSheet: true) }
      .onChange(of: model.prefs.keepMode) { _, _ in model.prefetch() }
      .task {
        while !Task.isCancelled {
          bytes = model.offline.bytes()
          try? await Task.sleep(for: .seconds(2))
        }
      }
    }
  }

  /// Sites whose bookmarks open as the page itself, with no reader. Kept on
  /// the server for every device.
  private var sites: some View {
    Form {
      Section {
        HStack {
          TextField("example.com", text: $newSite)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(addSite)
          Button("Add", action: addSite).disabled(URLKey.siteDomain(newSite) == nil)
        }
        if let siteError { Text(siteError).foregroundStyle(Look.stamp).font(.footnote) }
      } footer: {
        Text("Their bookmarks open as the page in the app, and the server doesn't read them. A site taken off the list is read again.")
      }
      Section {
        ForEach(model.library.skipDomains, id: \.self) { Text($0) }
          .onDelete { idx in
            var list = model.library.skipDomains
            list.remove(atOffsets: idx)
            setSites(list)
          }
      }
    }
    .paperBackground()
    .navigationTitle("Open as Web Pages")
  }

  private func addSite() {
    guard let d = URLKey.siteDomain(newSite) else { return }
    var list = model.library.skipDomains
    if !list.contains(d) { list.append(d) }
    newSite = ""
    setSites(list)
  }

  private func setSites(_ list: [String]) {
    Task {
      do {
        try await model.library.setSkipDomains(list)
        siteError = nil
      } catch {
        siteError = error.localizedDescription
      }
    }
  }
}
