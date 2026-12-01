# lofu for macOS (SwiftUI + AppKit)

A native macOS client for the lofu server, written in Swift: SwiftUI for the
window, AppKit and WebKit where SwiftUI stops. It shares the API contracts, the
logic of `packages/shared`, the catalog-card palette and its features with the
[iOS app](../ios/README.md).

No third-party dependencies: Foundation, SQLite3, Security, WebKit, SwiftUI,
AppKit. Builds are offline and deterministic.

## Layout

```
apps/macos/
  project.yml                 XcodeGen spec (the .xcodeproj is generated, not checked in)
  Lofu/                       the app target (SwiftUI + AppKit)
    LofuApp.swift             scenes, the window, menu bar commands
    AppModel.swift            app state: login, prefs, navigation, search (server + offline)
    SidebarView.swift         sources, collections, tags, Trash, sync footer
    LibraryView.swift         toolbar (View/Sort/Filter/+), search, filter chips, empty states
    BookmarkViews.swift       list / cards / headlines / moodboard, context menu, drag and drop
    ReaderView.swift          the article reader: highlights, orphans, failed pages
    ReaderWeb.swift           lofu-asset: scheme handler, the reader's page, the JS bridge
    BrowserView.swift         the original page in a WKWebView; YouTube videos in a player page
    Sheets.swift              add, edit, name sheets; first-launch connect
    SettingsView.swift        Settings (⌘,): Connection, Reading, Offline
    Theme.swift               the catalog-card palette for both appearances
    Resources/reader.{js,css} the reader's page script (anchor.ts port) and style
    Assets.xcassets           app icon, generated from design/logo/logo.png
  Packages/LofuCore/          business logic, no SwiftUI/AppKit (shareable with iOS)
    Models, APIClient         API shapes (packages/shared/src/schemas.ts) and requests
    LocalStore, SQLite        SQLite mirror (WAL), FTS5 search, cursor/generation, outbox
    Library, Outbox           delta sync, optimistic changes, replay, rollback
    ArticleCache              articles and pictures kept for reading offline
    URLNormalize, Links,      ports of packages/shared: url.ts, links.ts, anchor.ts,
    Anchor, Query             query.ts
    Manual, Prefs, Filters    manual order, sorts, views, filters
    Markdown                  Markdown → sanitized HTML for the reader
    Credentials               Keychain (and a dev-build file store)
```

## Build, test, run

Requires Xcode 26+ (macOS 15 deployment target; Liquid Glass on macOS 26 behind `#available`)
and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
cd apps/macos
xcodegen generate                                   # writes Lofu.xcodeproj (gitignored)
xcodebuild -project Lofu.xcodeproj -scheme Lofu -configuration Debug \
  -derivedDataPath build/DerivedData build          # the app
open build/DerivedData/Build/Products/Debug/lofu.app

# The core's unit tests, fast and without the Xcode project:
(cd Packages/LofuCore && swift test)
# or through the scheme:
xcodebuild -project Lofu.xcodeproj -scheme Lofu -derivedDataPath build/DerivedData test
```

To try it against a local server: `bun run dev` (or `LOFU_PORT=… LOFU_DATA_DIR=… bun apps/server/src/main.ts`),
create a token with `bun run --cwd apps/server token create mac`, and enter both on first launch.
The app checks them against `/v1/sync` before keeping them.

## TestFlight

The Mac app ships in the iOS app's App Store Connect record (universal purchase): its bundle id is
`dev.jcdiv47.lofu`, registered as Universal, instead of the `app.lofu.mac` that local builds use.

**From CI.** Set `MARKETING_VERSION` in `project.yml` (in step with `apps/ios`), merge, then push a
`macos/v<version>` tag, e.g. `git tag macos/v1.2.0 && git push origin macos/v1.2.0`.
`.github/workflows/testflight.yml` checks the tag against `project.yml`, numbers the build from the run
number, archives, and uploads. Tags are namespaced per app (`ios/v…`, `macos/v…`) because the repo
also holds the server, web app, CLI and extension; no other tag starts it. *Run workflow* on the
Actions tab uploads a branch without a tag. It needs the secrets listed at the top of the workflow.

**By hand.** Raise `CURRENT_PROJECT_VERSION` above the last uploaded build (CI builds are 100 and up),
then:

```sh
xcodegen generate
xcodebuild -project Lofu.xcodeproj -scheme Lofu -configuration Release \
  -destination 'generic/platform=macOS' -archivePath build/Lofu.xcarchive \
  DEVELOPMENT_TEAM=<TEAM> LOFU_BUNDLE_ID=dev.jcdiv47.lofu \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" -allowProvisioningUpdates archive
xcodebuild -exportArchive -archivePath build/Lofu.xcarchive -exportPath build/export \
  -exportOptionsPlist ExportOptions.plist -allowProvisioningUpdates
xcrun altool --upload-app -f build/export/lofu.pkg -t macos --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>
```

The committed `ExportOptions.plist` (`app-store-connect`, automatic signing) takes the team from the
archive; CI adds `teamID` and switches `destination` to `upload`. The export makes the Mac installer
certificate the `.pkg` is signed with, the first time. A different
bundle id means a different sandbox container, so a TestFlight build starts with its own library and
login, apart from `app.lofu.mac` builds.

## How it works

- **Sync.** `Library` keeps a mirror of the server in SQLite (`library.sqlite`, WAL) and pulls
  `GET /v1/sync?since=<cursor>` page by page. A different `generation` (a backup restored) clears the
  mirror and syncs again from 0. It syncs at launch, when the app becomes active, every 5 minutes
  while it is, and on ⌘R or a click on the sidebar's footer.
- **Changes** apply to the mirror at once. With nothing waiting they go straight to the server; a
  refusal rolls the change back and shows why. When the server can't be reached they wait in the
  outbox (a SQLite table), are replayed in order before the next sync, and consecutive edits of one
  bookmark merge. Things made offline (bookmarks, collections, highlights) get UUIDv7 ids, which the
  server keeps. A queued change the server refuses later is dropped and the bookmark read back.
- **Search** goes to `/v1/search` (debounced, 60 a page, `<mark>` snippets, the query language of
  `packages/shared/src/query.ts`). Offline it falls back to an FTS5 (trigram) index of titles,
  descriptions, notes, addresses, tags, highlights and the text of kept articles, with the query's
  conditions checked locally.
- **Reading offline.** Articles (`?content=markdown` with measured images and formula pictures in both
  inks) are kept under Application Support with their pictures. *Download ahead* chooses which: the
  newest 80, everything outside the Trash, or only what is opened.
- **The reader** is a `WKWebView` whose page, stylesheet, script and pictures come from a
  `lofu-asset:` scheme handler (kept copy first, otherwise fetched and kept), under a strict CSP.
  Highlights are W3C TextQuoteSelectors anchored by `reader.js`, a port of
  `packages/shared/src/anchor.ts` (the Swift port in `LofuCore/Anchor.swift` is unit-tested against
  the same cases). Select text, then *Highlight* in the context menu (beside Copy) or the toolbar;
  click a highlight to remove it. Highlights the text no longer has show as *N not found*.
- **Credentials.** Release builds keep the server and token in the login Keychain. Debug builds are
  signed ad hoc, so the Keychain would prompt after every rebuild: they keep them in
  `~/Library/Containers/app.lofu.mac/Data/Library/Application Support/lofu/dev-login.json` (mode 0600)
  instead. Set `LOFU_KEYCHAIN=1` to use the Keychain in a Debug build.

## Keyboard

⌘N new bookmark · ⇧⌘N new collection · ⌘F search · ⌘R sync · ⌘B sidebar · ⌘, settings ·
⌘1–⌘5 All, Unsorted, Favorites, Highlights, Trash · ⌘D favorite · ⌘E edit · ⌘O open original ·
⇧⌘O open in browser · ⌘⌫ delete · ⌘[ back · Esc back / clear search / clear filter.

## Known gaps

- Highlight notes and colors aren't shown or edited; the Highlights source lists the bookmarks
  that have highlights.
- Subcollections (`parentId`) are listed flat.
- No share extension yet (the iOS app has one, in `apps/ios/LofuShare`).
- Not in CI yet.
