# lofu app (Android, macOS, iOS, web)

The lofu app on [Native Shell](https://nsh.dev) (nsh 0.11.1): one TSX codebase that runs as a native app on Android, an AppKit app on macOS, a UIKit app on iOS, and in the browser. Android packaging, installation, and physical-device tests are documented in [android/README.md](android/README.md).

What it does: the library (collections, tags, favorites, highlights, filters, the Trash) with list, card, headline and moodboard views and a manual drag-and-drop order; search on the server, or on the device when offline; a reader for the saved article with highlights anchored by their quote; the original page in an in-app browser; saving from the clipboard, the app, or other apps' share sheets (iOS and Android); and a local mirror kept by `/v1/sync`, with an outbox for changes made offline and articles kept for offline reading. On iOS 26 and macOS 26 it uses the system's own controls (Liquid Glass buttons, menus, sidebar, window toolbar, edit menu), registered from Rust in `src/`. Everything the app draws itself is built from [nsh-ui](https://github.com/native-shell/nsh-ui), NSH's component library, in its `soft` style with lofu's palette (`nsh.json` `theme`); `components/` composes it. Why each platform workaround exists is commented where it lives.

nsh and nsh-ui move together: a line of nsh-ui is made for one line of nsh ([NSH versions](https://github.com/native-shell/nsh-ui#nsh-versions)), here nsh-ui 0.2 for nsh 0.11. A newer `nsh` refuses to build the app until nsh-ui has a line for it; raise both at once, with CI's `NSH_VERSION`.

## Run it

```sh
nsh run apps/reader                     # GTK window on Linux, AppKit on macOS
nsh run apps/reader/App.tsx --target web   # http://127.0.0.1:8790 (server needs LOFU_CORS_ORIGINS=http://127.0.0.1:8790)
nsh run apps/reader --target ios        # on a Mac with Xcode
```

Building now compiles `src/lib.rs` into the app's runner, so it needs Rust and the target's toolchain: `rustup target add aarch64-apple-ios aarch64-apple-ios-sim` for iOS, and for the web `wasm32-unknown-unknown` plus a clang that targets wasm (Homebrew's `llvm`; Apple's clang can't build nsh's `zstd-sys` for wasm).

The first launch asks for the server address and a token (never shown as it's typed), and checks them before saving. `nsh package App.tsx --target macos --sign -` makes a `.app` with an ad hoc signature (without `--sign` it's unsigned); `--target ios-simulator --run` installs one in the simulator. For a phone, `IPHONEOS_DEPLOYMENT_TARGET=17.0 nsh package App.tsx --target ios --sign "Apple Development: …" --profile <app.lofu.reader's .mobileprovision>`, then `xcrun devicectl device install app --device <udid> .nsh/out/lofu.ipa`.

The app's icon is `design/logo/logo.png`, which `nsh.json` names: every `nsh package` target takes it from there, the web build's favicon and touch icon too. The browser extension's icons come from the same folder (`bun run --cwd apps/extension icons`).

### With the share extension (iOS)

nsh can't build app extensions, so `share/package.ts` packages the app with `nsh package`, builds the extension with xcodegen and xcodebuild, puts it in `lofu.app/PlugIns/` and signs the app again, with the shared Keychain group added to its entitlements:

```sh
bun share/package.ts ios-simulator --install            # .nsh/out/lofu.app, installed in the booted simulator
bun share/package.ts ios --sign <identity or its SHA-1> --profile <app.lofu.reader's .mobileprovision> [--install --device <udid>]
```

It needs `xcodegen` (Homebrew). For a phone, Xcode has to be signed in to your team (Settings › Accounts): xcodebuild registers `app.lofu.reader.share` and makes its profile. On the simulator the entitlements go into the binaries (`__TEXT,__entitlements`, as Xcode does), passed to nsh's link through `RUSTFLAGS`, since an ad hoc signature with entitlements doesn't launch. A plain `nsh package` or `nsh run` makes an app without the extension; it works as before and has no Keychain group to share.

### TestFlight (CI)

Every push to `main` that changes the app uploads both apps to TestFlight (`.github/workflows/testflight.yml`), so a merged PR shows up in TestFlight once Apple has processed it; Actions › TestFlight › Run workflow uploads one platform, or another branch. Both platforms are one App Store Connect record under the bundle id `dev.jcdiv47.lofu`, which CI packages with `--id`; local builds keep `nsh.json`'s `app.lofu.reader`. The version is `nsh.json`'s `version`; the build number is one past the highest App Store Connect has (`release/asc.ts next-build`), so `build` is never raised by hand. iOS goes through `share/package.ts` (with `--build`), macOS through `nsh package --target macos --format pkg`, which signs the app sandboxed (`macos.entitlements`) and wraps it in an installer package; `nsh publish ios|macos --testflight-only` uploads each and waits for processing, so a rejected build fails the run.

CI needs the App Store Connect team key (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`: the `.p8`, base64; Admin role) and the signing certificates, which `bun release/asc.ts bootstrap` makes once: it has App Store Connect issue an Apple Distribution and a Mac Installer Distribution certificate for a new key and stores them as `APPLE_SIGNING_P12` and `APPLE_SIGNING_P12_PASSWORD`. Provisioning profiles aren't stored: each run fetches the App Store profiles for the app, its share extension and the Mac app (`release/asc.ts profile`), making them if there are none, so nothing expires in a secret.

By hand, sign both with Apple Distribution and App Store profiles: `--sign <Apple Distribution> --profile <the app's> --share-profile <the extension's>`, then upload with `nsh publish ios --testflight-only .nsh/out/lofu.ipa`, after raising `build` in `nsh.json`. The app's Apple ID in App Store Connect is `store.ios.appId` in `nsh.json`; the API key comes from `NSH_APP_STORE_KEY_ID` and `NSH_APP_STORE_ISSUER_ID` in the environment, its `.p8` from `~/.appstoreconnect/private_keys/AuthKey_<key id>.p8`. `nsh publish doctor ios` checks them without uploading; packaged with `--id`, it reports that `nsh.json`'s `id` isn't the store app's, which the upload doesn't mind (it reads the IPA's). `nsh.json`'s `store.ios.usesNonExemptEncryption` (`false`: the app uses only HTTPS and the system's crypto) answers export compliance for each build, which Apple otherwise holds until it's answered. A team that doesn't own `app.lofu.reader` packages it under its own id with `--id <id>` (the extension is `<id>.share`).

## Checks

```sh
cd apps/reader && nsh test                    # headless (QuickJS, as on devices)
nsh test --target web --browser <chromium>    # the same tests in a real browser
bun e2e/web.ts                                # the highlight loop with real mouse/keyboard input in Chrome
```

The web target's runtime builds C (zstd) for wasm from nsh 0.7.0, so it needs LLVM's `clang` and `llvm-ar` on `PATH` (Homebrew's `llvm` isn't linked: `export PATH="$(brew --prefix llvm)/bin:$PATH"`). `e2e/web.ts` needs the web dev server, a lofu server with the test articles (listed at the top of the file), and `LOFU_URL`/`LOFU_TOKEN`. It writes screenshots to `e2e/screens/`.

The same flow on the real platforms, with the platform's own clicks and touches against a running server (some bookmarks in a few collections; the test opens the `MLDL` collection and "Mixture of Experts Explained"):

```sh
LOFU_URL=http://127.0.0.1:8787 LOFU_TOKEN=lofu_… bun e2e/apps/run.ts macos [light|dark]
LOFU_URL=… LOFU_TOKEN=… bun e2e/apps/run.ts ios [light|dark]       # the booted simulator
```

It signs in, searches, opens a collection and an article, and writes `e2e/screens/<platform>-<scheme>-*.png`. Look at them: layout regressions don't fail assertions.

How long things take over a library of 3,000 bookmarks and 300 tags (`e2e/perf`); `Work.test.tsx` holds what must not come back (rows no one sees, the library asked for again at each launch):

```sh
bun e2e/perf/run.ts [ios]                     # headless, or on the booted simulator
nsh package App.tsx --target web && bun e2e/perf/web.ts   # the packaged site in Chrome, slowed to a phone's
```

## Verified by hand

Checked with real input, beyond what `nsh test` shows: long and CJK articles, selecting, highlighting and removing a highlight, and highlights saved without context, on the web; signing in, the library, search, an article, light and dark mode and native back on macOS and iOS (`e2e/apps`).

**Not verified yet:**
- **Selecting text with a long press (iOS) or a drag (macOS), and so highlighting there.** On nsh 0.5.0 in the iOS 27.3 simulator, a long press on a word brings up UIKit's edit menu (*Select All*) but selects nothing, so no **Highlight** bubble shows. `nsh test`'s synthetic long press and drag over the read-only `RichEditor` select nothing too. Try it by hand: open an article, long-press a word, and look for the **Highlight** bubble.
- **Linux GTK: deferred.** A Linux desktop app isn't a goal for now. Verifying it would need a headless X server (`xorg-server-xvfb` and `xdotool`).
