<div align="center">
  <img src="design/logo/icon-192.png" alt="lofu logo" width="96" height="96" />
  <h1>lofu</h1>
  <p><strong>Self-hosted bookmarks and read-later, built for speed, offline reading, and AI agents.</strong></p>
  <p>
    <a href="https://github.com/jcdiv47/lofu/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/jcdiv47/lofu/ci.yml?branch=main&logo=githubactions&logoColor=white&label=CI" alt="CI" /></a>
    <a href="https://github.com/jcdiv47/lofu/commits/main"><img src="https://img.shields.io/github/last-commit/jcdiv47/lofu" alt="Last Commit" /></a>
    <a href="https://github.com/jcdiv47/lofu/issues"><img src="https://img.shields.io/github/issues/jcdiv47/lofu" alt="Open Issues" /></a>
    <a href="https://github.com/jcdiv47/lofu/pkgs/container/lofu-server"><img src="https://img.shields.io/badge/ghcr.io-lofu--server-2496ED?logo=docker&logoColor=white" alt="Container Image" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/github/license/jcdiv47/lofu" alt="MIT License" /></a>
  </p>
  <p>
    <a href="#features">Features</a> &middot;
    <a href="#quick-start">Quick Start</a> &middot;
    <a href="#self-hosting">Self-Hosting</a> &middot;
    <a href="#clients">Clients</a> &middot;
    <a href="#importing-from-raindropio">Migration</a> &middot;
    <a href="#api">API</a> &middot;
    <a href="#development">Development</a>
  </p>
</div>

**lofu** is a self-hosted bookmark manager and read-later server in the spirit of Raindrop.io and Pocket. It runs on your home server and is reached privately over your LAN or Tailscale, with native apps for macOS, iOS, Android, and the web, a browser extension for Chromium and Firefox, and a fast Rust CLI designed for both humans and AI agents.

## Features

- **Clean content extraction**: Extracts readable Markdown, HTML, and plain text on a worker-thread pool with site-specific adapters (GitHub, X/Twitter via [FxEmbed](https://docs.fxembed.com/api/twitter/), WeChat, V2EX, Xiaohongshu, Zhihu, arXiv), PDF full-text extraction via Poppler, headless Chromium fallback for JS-only and bot-walled pages, inline SVG figure & MathJax rendering, and zstd storage compression.
- **Fast full-text search**: Meilisearch-backed indexing (including CJK) hydrated from SQLite with local snippet highlighting.
- **Native offline-first clients**: Cross-platform [Native Shell](https://nsh.dev) reader for macOS, iOS, Android, and web with delta sync (`/v1/sync`), offline article caching, W3C text-quote highlights, collections, and tags.
- **Browser extension**: Saves pages directly from your logged-in browser session (handling login walls and bot checks), shows a saved-page badge on the toolbar, and offers opt-in auto-repair for failed extractions.
- **Rust CLI & AI agent skill**: A 2.6 MB static `lofu` binary with sub-millisecond startup, compact JSON output when piped, and a ready-to-use [`SKILL.md`](skills/lofu/SKILL.md) for coding agents.
- **Zero-trust home-server deployment**: Tailscale sidecar for automatic HTTPS without exposing ports to the public internet, immutable CI-built GHCR images with rollback, automated SQLite snapshots, and SSRF/container isolation.
- **Raindrop.io migration**: Idempotent CSV importer preserving collections, tags, notes, highlights, favorites, and original save timestamps.

## Repository Layout

| Path | Description |
| --- | --- |
| [`apps/server`](apps/server) | Bun + Hono API, SQLite storage, durable job queue, extraction workers, search indexer |
| [`apps/reader`](apps/reader/README.md) | Cross-platform [Native Shell](https://nsh.dev) app (macOS, iOS, Android, web) for library, search, reading, and highlights |
| [`apps/extension`](apps/extension) | WXT browser extension for Chrome, Edge, Brave, and Firefox |
| [`crates/lofu-cli`](crates/lofu-cli) | Static Rust CLI (`lofu`) for humans and AI agents |
| [`packages/shared`](packages/shared) | Zod schemas (API contract &rarr; OpenAPI 3.1), URL normalization, and highlight anchoring |
| [`skills/lofu`](skills/lofu/SKILL.md) | Agent skill documenting the `lofu` CLI |
| [`docker/`](docker) | Production and development Compose stacks, Tailscale sidecar, Dockerfile, and backup units |

## Quick Start

**Prerequisites:** [Bun](https://bun.sh) 1.4+, Docker (for Meilisearch), and [Rust](https://rustup.rs) (optional, for the CLI).

```sh
bun install
cp .env.example .env                             # set MEILI_MASTER_KEY
bun run services:up                              # Meilisearch in Docker on 127.0.0.1:7700
bun run --cwd apps/server token create laptop    # prints an API token once (--scopes read,write,delete,admin)
bun run dev                                      # API on http://127.0.0.1:8787
```

Build and try the CLI:

```sh
bun run cli:build                                # → target/release/lofu
./target/release/lofu login --url http://127.0.0.1:8787 --token lofu_...
lofu add https://www.paulgraham.com/greatwork.html -t essays
lofu search great work
```

### Local Docker Stack

To run the full containerized stack built from your checkout (compose project `lofu` on `127.0.0.1:8787`, data in `data/`, configured via `docker/.env` from [`docker/.env.example`](docker/.env.example)):

```sh
bun run stack:up
```

`stack:up` runs through [`docker/compose.sh`](docker/compose.sh), which automatically includes an untracked `docker/compose.override.yaml` if present. Use that override to publish the API on your LAN or allow extra CORS origins on a single machine while keeping [`docker/compose.yaml`](docker/compose.yaml) loopback-only.

## Self-Hosting

Production runs from its own directory (`~/lofu-prod`, configurable via `LOFU_PROD_DIR`), with its own data, Compose project, and ports so work in a git checkout never touches production. It runs immutable images built by CI for commits on `main` (`ghcr.io/jcdiv47/lofu-server:<sha>` and, for the web app, `ghcr.io/jcdiv47/lofu-web:<sha>`), never a local build.

```sh
docker/prod.sh init                              # writes ~/lofu-prod/.env with a fresh MEILI_MASTER_KEY
$EDITOR ~/lofu-prod/.env                         # add a Tailscale auth key (TS_AUTHKEY)
docker/prod.sh deploy                            # deploys origin/main, or: docker/prod.sh deploy <commit>
docker/prod.sh exec server bun src/admin.ts token create phone
docker/prod.sh status                            # shows deployed commit, web app and API addresses
```

`deploy` refuses commits CI hasn't built or whose tests failed, snapshots the database, and checks that every container is healthy and `/health` reports the commit; `docker/prod.sh rollback` restores the previous release and its database snapshot. Two stacks must never share a data directory (both `prod.sh` and `docker/compose.sh` refuse to). Other arguments go to `docker compose` (`docker/prod.sh logs -f server`).

### Tailscale Networking

lofu joins your tailnet as its own node through a Tailscale sidecar ([`docker/compose.tailscale.yaml`](docker/compose.tailscale.yaml)) with a valid certificate (iOS requires one):

| Address | Serves |
| --- | --- |
| `https://<TS_HOSTNAME>.<tailnet>.ts.net` | The web app |
| `https://<TS_HOSTNAME>.<tailnet>.ts.net:8443` | The API: the server address for the apps, the extension and the CLI |

Set `LOFU_CORS_ORIGINS` in `.env` to the web app's address so that it can call the API at the API's. The web app's address answers API requests too ([`docker/Caddyfile`](docker/Caddyfile)), so clients set up when it was the API's keep working. Funnel is off, and Tailscale HTTPS is the only way in. `TS_AUTHKEY` is used once; the node's identity stays in `<LOFU_DATA>/tailscale`.

To serve from the host's own Tailscale daemon instead, leave `TS_HOSTNAME` empty in `.env` and run:

```sh
tailscale serve --bg --https=443 http://127.0.0.1:8789    # the web app
tailscale serve --bg --https=8443 http://127.0.0.1:8788   # the API
```

### Backups

Back up `<LOFU_DATA>/server/lofu.db` using `docker/prod.sh backup` rather than `cp` — copying a live SQLite database can produce a torn file. The command writes an integrity-checked snapshot (`VACUUM INTO`) to `<LOFU_DATA>/server/backups/`, retains the newest 14 snapshots, and optionally mirrors each snapshot to `LOFU_BACKUP_COPY_TO` (a local/mounted directory or an `rsync` target) when configured in `.env`.

To schedule nightly backups with a systemd user timer:

```sh
mkdir -p ~/.config/systemd/user
cp docker/systemd/lofu-backup.* ~/.config/systemd/user/   # edit the path in the .service if your checkout isn't ~/Code/lofu
systemctl --user enable --now lofu-backup.timer
loginctl enable-linger "$USER"                            # keep running while logged out
```

`<LOFU_DATA>/meili/` is derived data: delete it and run `admin.ts reindex` to rebuild the search index at any time.

### Updates

The Bun base image, Meilisearch, and headless Chromium are pinned by digest. Dependabot ([`.github/dependabot.yml`](.github/dependabot.yml)) opens PRs when updates land — merge headless browser updates promptly since it executes scripts on saved pages. Merging a PR triggers CI to publish new server and web images, which you roll out with `docker/prod.sh deploy`.

Dependabot tracks Meilisearch patch updates only. Because minor Meilisearch releases cannot open an index from an earlier minor version, upgrade manually: bump the tag, delete `<LOFU_DATA>/meili`, deploy, and run `admin.ts reindex`.

### Security Model

Saving a web page means fetching untrusted URLs and, for JS-only sites, executing untrusted scripts. lofu enforces the following boundaries:

- **SSRF protection (no private network requests)**: Page fetches, every redirect hop, image probes, the image proxy, short-link expansion, and browser requests must resolve to public IP addresses ([`apps/server/src/extract/netguard.ts`](apps/server/src/extract/netguard.ts)). Loopback, private, link-local, CGNAT/Tailscale, and IPv6 equivalents are blocked so a saved page cannot reach your router, tailnet, or sibling containers. Set `LOFU_FETCH_PRIVATE=1` only if you intentionally bookmark internal LAN pages. *(Known residual gaps: a DNS server returning a different IP on a second lookup could send one blind request, and browser WebSockets are not filtered.)*
- **Isolated headless browser**: In Docker, Chromium (`chromedp/headless-shell`) runs in its own container as `nobody`, read-only filesystem, all capabilities dropped, no volumes, on a private network shared only with the server — a browser exploit cannot reach the database or API keys. Outside Docker, the server spawns local Chromium on demand.
- **Sandboxed stored content**: `/content?format=html` and `/img` are served with sandbox CSP headers so stored HTML cannot execute on the API's origin.
- **Loopback-only auth bypass**: `LOFU_AUTH_DISABLED=1` is refused unless the server binds to loopback.

## Clients

### Reader App (macOS, iOS, Android, Web)

The reader app in [`apps/reader`](apps/reader/README.md) is a single TSX + Rust codebase built on [Native Shell](https://nsh.dev), running natively on macOS (AppKit), iOS (UIKit), Android, and the web. It maintains an offline local mirror via `/v1/sync`, caches articles for offline reading, and supports collections, tags, search, and W3C-anchored highlights.

```sh
nsh run apps/reader                      # native desktop window (macOS)
bun run reader:web                       # web target on http://127.0.0.1:8790
nsh run apps/reader --target ios         # iOS Simulator (requires Xcode)
```

See [`apps/reader/README.md`](apps/reader/README.md) for packaging, iOS share extension builds, and platform notes, and [`apps/reader/android/README.md`](apps/reader/android/README.md) for Android APK builds and physical-device testing.

### Browser Extension (Chromium & Firefox)

```sh
bun run ext:build                        # → apps/extension/.output/chrome-mv3 and firefox-mv3
```

- **Chrome / Edge / Brave**: Open `chrome://extensions`, enable *Developer mode*, and click *Load unpacked* pointing to `apps/extension/.output/chrome-mv3`.
- **Firefox**: Open `about:debugging` &rarr; *Load Temporary Add-on* (or run `bun run --cwd apps/extension zip` to package a signed-ready zip).
- Open the extension's options page to configure your server URL and API token.

Key capabilities:

- **Saved-page indicator**: Displays a persistent blue `✓` badge on the toolbar icon for pages already in your library (excluding Trash). Status checks query URLs only; page contents are never sent during checks.
- **One-action saving**: Clicking the toolbar button or pressing <kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>S</kbd> saves immediately; tags, collection, note, and favorite autosave. Context menus save the current page or any link.
- **Browser-rendered capture**: Sends the DOM as rendered in your browser (gzip-compressed over 32 KB), letting pages behind logins and bot checks (Zhihu, Medium, V2EX) save in full. X posts, threads and articles come from the FxEmbed API here too, with the captured page as the fallback (e.g. private posts).
- **Opt-in auto-repair**: Revisiting a bookmark that the server previously failed to extract automatically submits the rendered page from a local repair list. The options page lists pages waiting for a visit.
- **Minimal permissions**: `tabs` reads URLs for the saved-page badge; saving relies on `activeTab`. All-sites access is requested only if you enable auto-repair.

Run end-to-end extension tests against a real server in Chrome for Testing with `bun run ext:e2e` (screenshots are written to `apps/extension/e2e/screens/`).

### CLI & AI Agent Skill

[`crates/lofu-cli`](crates/lofu-cli) builds a 2.6 MB static Rust binary (`bun run cli:build`). When stdout is not a TTY, it outputs compact JSON directly from the API — making it straightforward to script or pair with coding agents via [`skills/lofu/SKILL.md`](skills/lofu/SKILL.md).

```sh
lofu add https://example.com/article -t reading,systems --note "Great overview"
lofu search "consensus algorithms" -t systems -n 5
lofu content <id> --format text          # clean extracted text for LLM context
lofu ls -c unsorted                      # the Trash is left out; --trashed true|all to see it
```

### Saving from iOS Share Sheet

The iOS app includes a native share extension ([`apps/reader/share`](apps/reader/share); see [`apps/reader/README.md`](apps/reader/README.md)) that adds **lofu** to every app's share sheet.

If you're running a build without the share extension (e.g., plain `nsh package`), you can achieve the same zero-launch save with an Apple Shortcut. Create a shortcut, open **ⓘ**, enable *Show in Share Sheet*, and allow **URLs**, **Safari web pages**, and **Text**, then add:

1. **Get URLs from Input** (*Shortcut Input*) — extracts links even from wrapped share text (e.g., Xiaohongshu or Douyin).
2. **Get Item from List**: *First Item*.
3. **Get Contents of URL**: `https://<your-server>/v1/bookmarks` — Method `POST`, header `Authorization: Bearer lofu_…`, JSON body with `url` set to *Item from List*.
4. **Show Notification**: `"Saved to lofu"`.

> **Tip:** For apps that share nothing, or for Back Tap / Action button triggers, insert **Get Clipboard** before step 1 when *Shortcut Input* is empty. Short links (`t.co`, `t.cn`, etc.) are expanded server-side automatically.

## Importing from Raindrop.io

Export your library from Raindrop.io (*Settings &rarr; Export* or the `raindrop` CLI) and pipe or pass the CSV to `lofu`:

```sh
raindrop bookmark export --format csv | lofu import raindrop -
# or from a file:
lofu import raindrop export.csv
```

The import is idempotent: folders become collections, and tags, notes, highlights, favorites and save dates are kept. Pages are fetched in the background at bulk priority, throttled per host by `LOFU_FETCH_HOST_INTERVAL_MS`.

## API

The server describes itself: `GET /openapi.json` is the OpenAPI 3.1 document, generated from the Zod schemas in [`packages/shared`](packages/shared), with an `operationId`, tags and a summary on every operation. Its description gives the rules they share: the error shape and its `code`s, the Trash, token scopes and compressed request bodies. `lofu` and [`skills/lofu/SKILL.md`](skills/lofu/SKILL.md) cover everyday use from a shell or an agent.

## Development

```sh
bun run check                    # lint, typecheck and tests, plus the CLI, extension and reader checks for what you touched
bun run check --all              # every check (--plan lists them without running)
```

The architecture's invariants are tests ([`apps/server/test/invariants.test.ts`](apps/server/test/invariants.test.ts)), and so are the docs' checkable claims ([`scripts/docs.test.ts`](scripts/docs.test.ts)).

## License

Licensed under the [MIT License](LICENSE).

Reader icons are from [Lucide](https://lucide.dev) (ISC). See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for full third-party license notices.
