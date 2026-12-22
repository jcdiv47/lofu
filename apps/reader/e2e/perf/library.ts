/**
 * A large library for the performance runs (`run.ts`): 3,000 bookmarks in 40
 * collections with 300 tags, 500 highlights and a long article, the same on
 * every run.
 */
const S = "https://lofu.test";
const N = 3000;
const COLLECTIONS = 40;
const TAGS = 300;
const words =
  "latency kernel storage 分布式 reading compiler garden network 设计 systems memory essay".split(
    " ",
  );
const w = (i: number) => words[i % words.length];
const bm = (i: number) => ({
  id: `b${String(i).padStart(5, "0")}`,
  url: `https://www.site${i % 97}.test/posts/${i}?ref=${i * 7}`,
  title: `${w(i)} ${w(i * 5 + 1)} and ${w(i * 3 + 2)}, part ${i}`,
  // One in ten from before the server cleaned excerpts.
  excerpt: `About ${w(i)}: ${i % 10 ? "a link" : `a [link](https://x.test/${i}) and a footnote[^1]`} on ${w(i + 3)} with enough words to look like an excerpt a page would have, number ${i}.`,
  note: i % 9 === 0 ? `Note ${i}` : null,
  coverUrl: i % 3 === 0 ? `https://www.site${i % 97}.test/cover/${i}.jpg` : null,
  faviconUrl: "/favicon.ico",
  domain: `www.site${i % 97}.test`,
  type: ["article", "article", "article", "video", "document", "link"][i % 6],
  tags: [`tag${(i * 7) % TAGS}`, `tag${(i * i) % TAGS}`].filter((t, k, a) => a.indexOf(t) === k),
  collectionId: i % 4 === 0 ? null : `c${i % COLLECTIONS}`,
  favorite: i % 11 === 0,
  trashed: i % 50 === 49,
  wordCount: 300 + ((i * 37) % 5000),
  contentStatus: "ok",
  contentError: null,
  sort: null,
  createdAt: new Date(1_790_000_000_000 - ((i * 7919) % N) * 3_600_000).toISOString(),
  updatedAt: "2026-11-05T10:00:00.000Z",
  deletedAt: null,
  seq: i + 1,
});
const all = Array.from({ length: N }, (_, i) => bm(i));
const collections = Array.from({ length: COLLECTIONS }, (_, i) => ({
  id: `c${i}`,
  name: `Collection ${w(i)} ${i}`,
  parentId: null,
  sort: i,
  color: null,
  deletedAt: null,
  seq: i + 1,
}));
const highlights = Array.from({ length: 500 }, (_, i) => ({
  id: `h${i}`,
  bookmarkId: all[i * 3]!.id,
}));
const page = (from: number) => ({
  cursor: Math.min(N, from + 1000),
  hasMore: from + 1000 < N,
  bookmarks: all.slice(from, from + 1000),
  collections: from === 0 ? collections : [],
  highlights: from === 0 ? highlights : [],
});
const quiet = { cursor: N, hasMore: false, bookmarks: [], collections: [], highlights: [] };
const article = Array.from({ length: 400 }, (_, i) =>
  i % 12 === 0
    ? `## Section ${i}`
    : `Paragraph ${i} with **bold**, a [link](https://x.test/${i}) and ${"some running text ".repeat(12)}`,
).join("\n\n");
const snapshot = JSON.stringify({
  server: S,
  cursor: N,
  generation: null,
  bookmarks: all,
  collections,
  highlights,
});
const routes = (sync: (since: number) => unknown) => ({
  [`GET ${S}/v1/sync*`]: (r: { url: string }) => ({
    body: sync(Number(/since=(\d+)/.exec(r.url)?.[1] ?? 0)),
  }),
  [`GET ${S}/v1/settings`]: { body: { skipDomains: [] } },
  [`GET ${S}/v1/bookmarks/*?content=markdown`]: {
    body: { content: article, images: [], formulas: [] },
  },
  [`GET ${S}/v1/bookmarks/*/highlights`]: { body: { items: [] } },
  [`PATCH ${S}/v1/bookmarks/*`]: (r: { url: string; body?: string }) => {
    const id = /bookmarks\/([^/?]+)/.exec(r.url)![1];
    return { body: { ...all.find((b) => b.id === id), ...JSON.parse(r.body ?? "{}") } };
  },
});

/** Set by a run: the next sync brings one changed bookmark. */
export const server = { change: false, changes: 0 };
const live = (since: number) => {
  if (since < N) return page(since);
  if (!server.change) return quiet;
  return { ...quiet, bookmarks: [{ ...all[1500], title: `Changed ${++server.changes}` }] };
};
export const network = routes(live);
/** Signed in, with the library on the device. */
export const saved = { server: S, token: "lofu_test", "library.v3": snapshot };
/** Signed in, with nothing on the device: the first sync brings the library. */
export const fresh = { server: S, token: "lofu_test" };
