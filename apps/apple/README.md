# lofu for iOS and macOS (MyGo)

The lofu reader for iPhone and Mac, written in Go on [MyGo](https://github.com/egoist/mygo) `v1.0.0-beta.6` (pinned in `go.mod`, the CLI too, as a `tool`). Its interface is MyGo's native UI (package `ui`), drawn on the GPU with Metal on both platforms: no webview, no JavaScript, one Go codebase. It replaces the nsh app (`apps/reader`) on Apple platforms; that app still builds Android and the web.

- **Mac (any window wider than a phone):** a sidebar (All Bookmarks, Unsorted, Favorites, Highlights, then Collections, Kinds and Tags under headings that fold, and the Trash), each with its count, beside the library: its title and count, a search field, List or Cards, and a red **+**. The title bar is hidden and the views draw under the traffic lights; ⌘B hides the sidebar. The menu bar has New Bookmark (⌘N), New Collection (⇧⌘N), Sync Now (⌘R), Settings (⌘,), As List/As Cards (⌘1/⌘2) and Find (⌘F).
- **iPhone:** a stack of pages that opens on *Library*, a large serif title over inset groups of the same sources, with search and **+** on Liquid Glass (`plugins/glass`) floating at the foot. A source's page lists its bookmarks; a long press on one opens its actions in a sheet. iOS's edge swipe goes back (`ui.Router`).
- **Library:** a mirror of the server kept with `/v1/sync` (`store.go`), saved as a file in the app's data directory so it shows at once and offline, synced at launch, on activation and every five minutes. Favorite, move, edit, trash, delete and highlight apply at once; offline they wait in an outbox that's sent in order before the next sync, and a change the server refuses is undone.
- **Search** asks `/v1/search` 180 ms after the last key and shows its snippets with the matches marked; offline (or after 15 s) it matches on the device and says so.
- **Reader:** the article's Markdown in a read-only `richtext.Editor` (virtualized, so long articles open at once) set in Source Serif 4, under a head of title, site, collection, reading time, date, tags and note. Pictures take the size the server measured and load through its image proxy, kept as files for offline reading. **Highlights** are W3C text-quote selectors (`anchor.go`, a port of `packages/shared/src/anchor.ts`): select text and choose *Highlight* (the floating button, the toolbar, the context menu, or H on the Mac); click inside one to remove it. Highlights whose words the text no longer has are listed under *N not found*.
- **Original page** in a `ui.WebView` (WKWebView) with back, forward, reload and *Open in Browser*; pages that try to open their own app (`zhihu://…`) stay put.
- **Saving:** *New Bookmark* takes a link or share text with one in it (`links.go`, a port of `extractUrl`), and saves into the source shown.
- **Settings:** the connection (server, library size, last sync, changes waiting, Sync Now, Sign Out), what a tap opens, the server's *Open as web pages* list, and the articles kept offline. The token lives in the Keychain on iOS; the Mac keeps it with the app's preferences, as the nsh app did, so unsigned builds don't ask for the keychain password after every rebuild.

## Run it

```sh
cd apps/apple
go tool mygo dev                        # the Mac app, rebuilt as Go files change
go tool mygo dev -platform ios          # the booted iOS simulator
LOFU_PHONE=1 go tool mygo dev           # the iPhone layout in a Mac window
go tool mygo build                      # build/darwin-arm64/lofu.app and a .dmg
go tool mygo build -platform ios/simulator
go tool mygo build -platform ios        # a signed .ipa (needs a provisioning profile)
```

`mygo.config.ts` builds **lofu dev** (`app.lofu.reader.dev`) with `LOFU_DEV=1`, which installs beside the release (`dev.jcdiv47.lofu`) and the nsh builds (`app.lofu.reader`) rather than replacing them:

```sh
LOFU_DEV=1 go tool mygo build -skip-dmg && ditto "build/darwin-arm64/lofu dev.app" "/Applications/lofu dev.app"
LOFU_DEV=1 LOFU_IOS_TEAM=<team id> go tool mygo build -platform ios   # signed with the team's development profile
xcrun devicectl device install app --device <udid> build/ios-arm64/lofu-dev-2.0.0.ipa
```

The first launch asks for the server and a token. `LOFU_URL` and `LOFU_TOKEN` in the environment sign in without asking, for tests (`SIMCTL_CHILD_LOFU_URL` on a simulator).

## Checks

```sh
go -C apps/apple vet ./... && go -C apps/apple test ./...   # bun run check runs these when apps/apple changes
```

The tests cover anchoring (whitespace, CJK, repeats), link extraction, reading times and dates, and that highlights found in the reader's text land on the same offsets in the editor through pictures, tables and lists.

### Verified against a production server (Dec 2026)

On macOS 27.3 and an iPhone 18 Pro simulator (iOS 27.3), driving the apps with the platforms' own input against a lofu server with ~900 bookmarks: signing in (and a refused token), the first sync and the snapshot at the next launch, sidebar and Library counts, collections, list and card views, server search with marked snippets, the reader (English and Chinese, tables, code, links, pictures through the proxy), adding and removing a highlight (checked on the server), favoriting and editing, the original page, saving a link from share text, moving it to the Trash with Undo, and deleting it for good (a tombstone on the server), and Settings.

## Not here yet

What the nsh app has that this one doesn't, yet: the iOS share extension, sorting (by name, site, manual drag), the Headlines and Moodboard views and the *Show in* options, filter chips and conditions typed into search (`#tag`, `type:`), swipe actions on rows (a long press opens the same actions), formulas as pictures and numbered footnotes, prefetching articles for offline reading (only the ones opened are kept), the Mac's `NSToolbar` and system sidebar (MyGo draws its own), the system share sheet on the Mac (MyGo's `Share` is phones only; *Copy Link* is there), and TestFlight CI, which still uploads the nsh build.

MyGo beta.6 draws no new frames for a window while it's in the background: what changes meanwhile (a sync finishing while another app is in front) shows as the window comes forward.
