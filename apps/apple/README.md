# lofu for macOS and iOS

The Mac and iPhone app, in Rust on [Rune](https://github.com/anomalyco/rune), a GPU-rendered UI framework. It replaces the [Native Shell app](../reader/README.md) on Apple platforms; that one still serves Android and the web.

- **Layout:** a window 640 points wide or more (a Mac, an iPad) has a sidebar beside the list: *All Bookmarks*, *Unsorted*, *Favorites*, *Highlights*, then *Collections* (with + to make one), *Kinds* and *Tags* under headings that fold, and the Trash and the sync line at the foot. A narrower one (a phone) is a navigation stack: the *Library* page of inset groups, then a source's bookmarks, then the reader, with an edge swipe back and search and + floating at the foot (`ui/phone.rs`).
- **Look:** the nsh app's paper and ink, light and dark (`look.rs`), Source Serif 4 for titles and reading, the system font for the interface. On iOS, whose only Simplified Chinese font (PingFang) Rune can't draw, the interface's family list ends in a bundled Noto Sans SC cut to GB 2312 (`assets/fonts`, 2 MB, OFL).
- **List:** rows (meta line with the site's icon, title, excerpt or search snippet, tags, the cover beside) or cards (cover, or a catalog card of the site and excerpt), built only as they scroll into view (`ui/list.rs`). Right-click a bookmark on the Mac for the system's menu (open in the reader or the browser, copy link, favorite, move to a collection, read again, trash, delete forever); on a phone the reader's ••• has the same as a sheet.
- **Search:** the server's (`/v1/search`), 180 ms after the last key, within the source on view; offline it matches titles, addresses, excerpts, notes and tags on the device.
- **Reader:** the saved Markdown in the serif (`rune-kit`'s `Markdown`), its pictures through the server's image proxy, links in the accent, the bookmark's note and tags above it. Select text and press *Highlight* (⇧⌘H) to save a highlight; highlights are W3C text quotes placed in the Markdown source with whitespace and Markdown's marks ignored (`anchor.rs`), and listed under the text, where each can be removed. Imported ones whose words the text lacks say so. Pages lofu couldn't read offer *Try Reading It Again* and *Open in Browser*.
- **Data:** a mirror of the library kept with `/v1/sync` (`library.rs`), written to the app's data folder after each sync and read at launch, so the last library shows offline; it syncs at launch, every five minutes and with ⌘R, and starts over from 0 when the server's database was replaced (its `generation`). Articles opened are kept on the device and open from there when the server can't be reached. Favorite, move, trash, delete and highlights apply at once and are put back if the server refuses. The token is in the Keychain on iOS and in the data folder on macOS (an unsigned build would ask for the Keychain's password after every rebuild).
- **Threads:** network, files and the Keychain run on Rune's task threads and land in `poll` (`net.rs`); pictures load on a pool of six, newest first, with a bounded cache.

## Build and run

Rust, and for iOS Xcode with `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`. Rune is pinned to a `dev` rev in `Cargo.toml` with its `[patch.crates-io]` list at the same rev; iOS bundling uses Rune's `scripts/ios-app`, from a Rune checkout at `$RUNE` (default `~/GitHub/rune`).

```sh
apps/apple/bundle.sh mac --release --open        # target/macos/release/lofu.app
apps/apple/bundle.sh ios-sim --install           # installs in the booted simulator
apps/apple/bundle.sh ios --release -- --sign "Apple Development: …" --provisioning-profile … --ipa
cargo run --manifest-path apps/apple/Cargo.toml   # a debug window
```

The first launch asks for the server's address and an API token and checks them before keeping them. `LOFU_SERVER` and `LOFU_TOKEN` in the environment sign in without asking (tests, scripted runs).

## Checking it

`bun run check` runs `cargo fmt`, `clippy` and the unit tests when `apps/apple/` changes, and renders the app headlessly with `screens.sh` into `apps/apple/screens/` (gitignored): the Connect screen, or with `LOFU_SERVER` and `LOFU_TOKEN` set, the library, cards, a phone's Library page and the settings against that server. Rune's headless flags work on the debug binary too: `--snap`, `--tree`, `--script` (taps by element key: `src-highlights`, `row-<id>`, `highlight-button`…), `--video`; add `--realtime` so the app's network and `on_ready` run.

## Not yet carried over from the nsh app

The iOS share extension, the in-app web view for the original page (it opens in the browser), editing a bookmark's title, tags and note, renaming and deleting collections and tags, manual (drag) order, the Headlines and Moodboard views, list filters, offline changes queued for later (a change made offline is put back), swipe actions on phone rows, and the TestFlight pipeline, which still packages `apps/reader`.
