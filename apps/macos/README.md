# lofu for macOS (SwiftUI + AppKit)

A native macOS client for the lofu server, written in Swift: SwiftUI for the
window, AppKit and WebKit where SwiftUI stops. It is the native successor of the
Native Shell app in [`apps/reader`](../reader), and follows it closely: the API
contracts and the shared logic of `packages/shared`, the catalog-card palette, and the
same features and keyboard shortcuts. `apps/reader` stays as it is for now.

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
    ReaderView.swift          the article reader: highlights, progress, orphans, failed pages
    ReaderWeb.swift           lofu-asset: scheme handler, the reader's page, the JS bridge
    BrowserView.swift         the original page in a WKWebView
    Sheets.swift              add, edit, name sheets; first-launch connect
    SettingsView.swift        Settings (⌘,): Connection, Reading, Offline
    Theme.swift               the palette (apps/reader/lib/look.ts) for both appearances
    Resources/reader.{js,css} the reader's page script (anchor.ts port) and style
    Assets.xcassets           app icon, generated from design/logo/logo.png
  Packages/LofuCore/          business logic, no SwiftUI/AppKit (shareable with iOS)
    Models, APIClient         API shapes (packages/shared/src/schemas.ts) and requests
    LocalStore, SQLite        SQLite mirror (WAL), FTS5 search, cursor/generation, outbox
    Library, Outbox           delta sync, optimistic changes, replay, rollback
    ArticleCache              articles and pictures kept for reading offline
    URLNormalize, Links,      ports of packages/shared: url.ts, links.ts, anchor.ts,
    Anchor, Query             query.ts
    Manual, Prefs, Filters    manual order (apps/reader/lib/manual.ts), sorts, views, filters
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
  newest 80 unread, everything unread, everything outside the Trash, or only what is opened.
- **The reader** is a `WKWebView` whose page, stylesheet, script and pictures come from a
  `lofu-asset:` scheme handler (kept copy first, otherwise fetched and kept), under a strict CSP.
  Highlights are W3C TextQuoteSelectors anchored by `reader.js`, a port of
  `packages/shared/src/anchor.ts` (the Swift port in `LofuCore/Anchor.swift` is unit-tested against
  the same cases). Select text, then *Highlight* in the context menu (beside Copy) or the toolbar;
  click a highlight to remove it. Highlights the text no longer has show as *N not found*. Reading
  progress is the share of the text above the top of the view, as the nsh reader measures it, and
  the reader reopens there.
- **Credentials.** Release builds keep the server and token in the login Keychain. Debug builds are
  signed ad hoc, so the Keychain would prompt after every rebuild: they keep them in
  `~/Library/Containers/app.lofu.mac/Data/Library/Application Support/lofu/dev-login.json` (mode 0600)
  instead. Set `LOFU_KEYCHAIN=1` to use the Keychain in a Debug build.

## Keyboard

⌘N new bookmark · ⇧⌘N new collection · ⌘F search · ⌘R sync · ⌘B sidebar · ⌘, settings ·
⌘1–⌘5 All, Unsorted, Favorites, Highlights, Trash · ⌘D favorite · ⌘E edit · ⌘O open original ·
⇧⌘O open in browser · ⌘⌫ delete · ⌘[ back · Esc back / clear search / clear filter.

## Known gaps

- Highlight notes and colors aren't shown or edited (the nsh app doesn't edit them either); the
  Highlights source lists the bookmarks that have highlights.
- Subcollections (`parentId`) are listed flat, as in the nsh app.
- No share extension yet (the nsh build's iOS one lives in `apps/reader/share`).
- Not in CI yet: `.github/workflows/ci.yml` is untouched in this change.
