# Third-party notices

lofu is MIT-licensed (see [LICENSE](LICENSE)). This file covers the work of
others that it ships or runs.

## Installed by package managers

Dependencies are fetched by `bun install` and `cargo`, not stored here, and
carry their own license files. All are permissive: MIT, ISC, BSD, Apache-2.0,
Zlib or Unicode-3.0, apart from those named below. The main ones:

| Dependency | Used for | License |
|---|---|---|
| [Defuddle](https://github.com/kepano/defuddle) | article extraction and Markdown | MIT |
| [linkedom](https://github.com/WebReflection/linkedom) | DOM for extraction workers | ISC |
| [MathJax](https://github.com/mathjax/MathJax-src) (`mathjax-full`) | TeX to SVG | Apache-2.0 |
| [Hono](https://github.com/honojs/hono), `@hono/zod-openapi` | HTTP API | MIT |
| [Zod](https://github.com/colinhacks/zod) | API schemas | MIT |
| [WXT](https://github.com/wxt-dev/wxt) | browser extension build | MIT |
| clap, serde, ureq | the CLI | MIT OR Apache-2.0 |
| Instrument Serif (`@fontsource/instrument-serif`) | the extension's serif, bundled into its builds | SIL OFL 1.1 |

When you distribute a build of the extension, include the fonts' OFL notices
(each `@fontsource` package has its `LICENSE`). Build tools that ship
nothing, such as lightningcss (MPL-2.0, used by WXT's bundler), are not
listed.

## Run as separate programs

These are not linked into lofu. It starts them or talks to them over the
network, so their licenses don't extend to lofu's code.

| Program | How it's used | License |
|---|---|---|
| [Meilisearch](https://github.com/meilisearch/meilisearch) (Community Edition) | search, its own container | MIT |
| Chromium (`chromedp/headless-shell`, or a local install) | rendering JavaScript-only pages, driven over CDP | BSD-3-Clause and others |
| [poppler-utils](https://poppler.freedesktop.org/) (`pdftotext`, `pdfinfo`) | PDF text, run as subprocesses; installed in the server's Docker image | GPL-2.0 or GPL-3.0 |

A server image you publish contains poppler-utils, a GPL package from
Debian. Its source is available from Debian.

