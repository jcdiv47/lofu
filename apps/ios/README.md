# lofu for iPhone and iPad (native Swift)

The lofu reader as a native iOS app: SwiftUI with UIKit and WebKit where they
do better, plus its share extension. It is a port of the Native Shell app in
[`apps/reader`](../reader/README.md), with the same API contract, palette and
features. That app stays in the repository, and its CI, until this one replaces it.

```
apps/ios/
├── project.yml              XcodeGen spec: the Lofu app and the LofuShare extension
├── Packages/LofuCore/       business logic, no SwiftUI/UIKit (swift test)
│   ├── Sources/LofuCore/    models, API client, SQLite store + FTS5, sync and outbox,
│   │                        offline article cache, Markdown → HTML, and ports of
│   │                        packages/shared (url.ts, links.ts, anchor.ts) and
│   │                        apps/reader/lib (manual.ts, prefs.ts, filters.ts, format.ts)
│   └── Tests/LofuCoreTests/
├── Lofu/                    the app: App/ (model, palette), Library/ (Home, lists,
│                            menus, sheets), Reader/ (reader + original page), Settings/
└── LofuShare/               the share extension
```

## Architecture

- **LofuCore** holds everything that isn't UI. It imports only Foundation,
  Observation, Security and SQLite3, so `swift test` runs it on the Mac in a
  second and the macOS app can share it.
  - `LocalStore`: SQLite in WAL mode. Rows keep the server's JSON (fields the
    app doesn't read yet survive). An FTS5 trigram index (titles, addresses,
    excerpts, notes, tags) serves offline search and handles CJK and partial
    words. Sync metadata (`cursor`, `generation`, server) and the durable outbox
    are stored here too. Migrations are append-only (`LocalStore.migrations`),
    and statements are cached by SQL with a bounded set of shapes.
  - `Library` (`@MainActor @Observable`): the device's copy, with counts, tags
    and per-source lists. Every change applies locally at once and then goes
    into the outbox. The outbox is sent in order before each sync. When the
    server can't be reached, changes wait. When the server refuses a change,
    it's undone: a refused bookmark change re-reads that bookmark, refused
    collection or tag changes trigger a full pull, and saves and highlights
    made offline are removed. Consecutive edits to one bookmark merge into a
    single entry (reading progress, for example). Offline saves, highlights
    and collections get UUIDv7 ids made on the device, which the server keeps.
  - Sync is a delta over `GET /v1/sync?since=<cursor>`. When `generation`
    changes (a backup was restored), the app clears its copy and pulls again
    from 0. The changes still waiting are applied over every synced page.
  - `APIClient`: URLSession behind an `HTTPTransport` protocol, so tests can
    answer instead of a server. It separates `offline` from `refused` errors.
  - `LoginStore`: the server and token are stored in the Keychain under the
    same item the Native Shell app used (service `app.lofu.reader`, account
    `login`, JSON `{server, token}`). The item lives in the access group
    `$(AppIdentifierPrefix)app.lofu.shared`, which the share extension can read.
  - `OfflineCache` / `ArticleFiles`: articles (`?content=markdown` with
    measured `images` and `formulas`) and their pictures are kept in
    `Application Support/lofu/offline`. Formula SVGs are kept in both inks.
    Keep modes are the newest 80 unread, all unread, everything outside the
    Trash, or only what you open. Articles are fetched three at a time after
    each sync.
  - `MarkdownRenderer` + `ReaderDocument`: the server's Markdown becomes HTML,
    with tables, fenced code, footnotes, task lists, `$…$`/`$$…$$` as the
    server's MathJax SVGs and figures through the server's proxy. Raw HTML
    in the source is shown as text, and only http(s)/mailto links are kept.
- **The app** uses `NavigationStack` on iPhone, which opens on *Library*, and
  `NavigationSplitView` in regular width (iPad), with Library as the sidebar.
  It's built from system parts: inset-grouped sections that fold away, glass
  bars and bottom search on iOS 26, `.swipeActions`, `.contextMenu`, `Menu` and
  `.searchable`. Liquid Glass comes from the system bars and controls, and
  modifiers that need iOS 26 are guarded with `#available`.
- **The reader** is a `WKWebView` with a `WKURLSchemeHandler` (`lofu-asset:`).
  The handler serves pictures from the device's copy, or fetches one and keeps
  it, so a kept article reads fully offline. A CSP blocks every other load.
  - An injected script (`Reader/reader.js`) ports `anchor.ts`: it places
    highlights as `<mark>` elements and turns selections into text-quote
    selectors, using UTF-16 offsets like the server and the extension.
  - *Highlight* is added to the system edit menu beside Copy by overriding the
    public `WKWebView.buildMenu(with:)`. Tapping a highlight offers to remove it.
  - *N not found* lists highlights that can't be placed in the current text.
  - Reading progress is the scroll fraction. It's stored as `readProgress` and
    restored on the next open, before the text fades in.
  - Pages the server couldn't read offer *Try Reading It Again* (refetch).
  - Sites listed under *Open as web pages* skip the reader and open directly
    in the original-page view.
- **The original page** is a plain `WKWebView`. It has back, forward,
  reload/stop and Safari on the bottom glass bar, and the bookmark's menu
  under •••. Navigations to non-web schemes (`zhihu://`) are cancelled
  quietly, and WebKit's "interrupted" error isn't shown.
- **The share extension** reuses LofuCore (`Links.extractUrl`, `LoginStore`,
  `APIClient.create`). It saves to Unsorted, shows *Saved* or *Already saved*,
  then closes. When saving fails it shows why and offers *Try again*.

## Build and run

Requires Xcode 26 or later (built here with Xcode 27.3 / Swift 6.4) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
The app has no third-party dependencies.

```sh
cd apps/ios
(cd Packages/LofuCore && swift test)          # LofuCore's unit tests
xcodegen generate                             # → Lofu.xcodeproj (not checked in)
xcodebuild -project Lofu.xcodeproj -scheme Lofu \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath build/dd build             # builds Lofu and the embedded LofuShare
xcrun simctl install booted build/dd/Build/Products/Debug-iphonesimulator/Lofu.app
xcrun simctl launch booted app.lofu.reader
```

Or open `Lofu.xcodeproj` and run the **Lofu** scheme. On first launch the app
asks for the server's address and an API token
(`bun run --cwd apps/server token create phone`) and checks them before saving.
A server on the Mac at `http://127.0.0.1:8787` works from the simulator.
App Transport Security allows plain http, because home servers and tailnets
often don't use TLS.

## Devices, signing and TestFlight

Both targets use automatic signing. Pass your team ID; Xcode then registers
`app.lofu.reader`, `app.lofu.reader.share` and the Keychain group
`<TEAM>.app.lofu.shared`:

```sh
xcodebuild -project Lofu.xcodeproj -scheme Lofu -destination 'generic/platform=iOS' \
  DEVELOPMENT_TEAM=ABCDE12345 -allowProvisioningUpdates build
```

A team that doesn't own `app.lofu.reader` should change the
`PRODUCT_BUNDLE_IDENTIFIER`s in `project.yml` (the extension's must stay
`<app id>.share`).

For TestFlight, raise `CURRENT_PROJECT_VERSION` (and `MARKETING_VERSION` for a
release) in `project.yml`, then archive and upload:

```sh
xcodegen generate
xcodebuild -project Lofu.xcodeproj -scheme Lofu -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/Lofu.xcarchive \
  DEVELOPMENT_TEAM=ABCDE12345 -allowProvisioningUpdates archive
xcodebuild -exportArchive -archivePath build/Lofu.xcarchive -exportPath build/export \
  -exportOptionsPlist ExportOptions.plist -allowProvisioningUpdates
xcrun altool --upload-app -f build/export/Lofu.ipa -t ios \
  --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>
```

`ExportOptions.plist` needs `method` set to `app-store-connect`, along with
your `teamID`. You can also upload from Xcode's Organizer (Product › Archive).
`ITSAppUsesNonExemptEncryption` is `false` because the app only uses HTTPS and
the system's crypto, so builds aren't held for export compliance.

The app icon comes from `design/logo/logo.png`, copied into
`Lofu/Resources/Assets.xcassets/AppIcon.appiconset` as a single 1024-pixel
universal icon.

## Not yet carried over

- The Mac app. LofuCore is ready to be shared with it.
- Drag-to-reorder collections. Collections have *Move Up*/*Move Down* in
  their context menu, as on the phone before. Bookmarks in *Manual* order
  are reordered by dragging (*Reorder…* in List and Headlines, drag and drop
  in Cards and Moodboard).
- Search suggestions and recent searches from the web/Mac search box.
