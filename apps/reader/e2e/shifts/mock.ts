/**
 * A slow stand-in for the lofu server, for the layout-shift run (`run.ts`):
 * the worst-case library (`../worst/fixtures.ts`), an article with
 * pictures, covers and favicons, each answered after a delay so the app
 * assembles itself the way it does on a train.
 */
import { states } from "../worst/fixtures";

const DELAY = { sync: 1800, article: 1500, image: 2500, search: 1200 };
const wait = (ms: number) => new Promise((r) => setTimeout(r, ms));

const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "*",
  "access-control-allow-methods": "GET, POST, PATCH, DELETE, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...cors },
  });

/** A picture of the given size: an SVG, so no files are needed. */
const picture = (w: number, h: number, hue: number) =>
  new Response(
    `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><rect width="100%" height="100%" fill="hsl(${hue} 40% 70%)"/></svg>`,
    { headers: { "content-type": "image/svg+xml", "cache-control": "no-store", ...cors } },
  );

export function serve(port: number, server: () => string) {
  // The worst case, with covers that load slowly, at their own shapes.
  const library = structuredClone(states.worst);
  const covers: Record<string, [number, number]> = {
    w1: [1200, 630],
    w4: [800, 1200],
    w6: [1280, 720],
    w9: [600, 600],
  };
  for (const b of library.bookmarks as {
    id: string;
    coverUrl: string | null;
    faviconUrl: string | null;
  }[]) {
    const c = covers[b.id];
    if (c) b.coverUrl = `${server()}/img/${c[0]}x${c[1]}?${b.id}`;
    if (b.faviconUrl) b.faviconUrl = `${server()}/img/32x32?fav-${b.id}`;
  }
  const article = [
    "# Scaling Laws Revisited",
    "",
    "We revisit the empirical scaling laws for transformer language models.",
    "",
    `![Figure 1](${server()}/img/1600x900?fig1)`,
    "",
    "Contrary to prior work, data repetition up to sixteen epochs incurs negligible loss.",
    "",
    `![Figure 2](${server()}/img/900x1200?fig2)`,
    "",
    ...Array.from(
      { length: 30 },
      (_, i) => `Paragraph ${i + 1}: the text goes on, as articles do.\n`,
    ),
  ].join("\n");

  return Bun.serve({
    port,
    async fetch(req) {
      const url = new URL(req.url);
      if (req.method === "OPTIONS") return new Response(null, { headers: cors });
      const img = /^\/img\/(\d+)x(\d+)$/.exec(url.pathname);
      if (img) {
        await wait(DELAY.image);
        return picture(Number(img[1]), Number(img[2]), (url.search.length * 47) % 360);
      }
      if (url.pathname === "/v1/sync") {
        await wait(DELAY.sync);
        if (req.headers.get("authorization")?.endsWith("lofu_wrong"))
          return json({ error: "unauthorized" }, 401);
        return json(
          url.searchParams.get("limit") === "1" ? { ...library, bookmarks: [] } : library,
        );
      }
      if (url.pathname === "/v1/settings") return json({ skipDomains: [] });
      if (url.pathname === "/v1/search") {
        await wait(DELAY.search);
        const q = (url.searchParams.get("q") ?? "").toLowerCase();
        const hits = library.bookmarks
          .filter((b) => !b.trashed && `${b.title} ${b.excerpt}`.toLowerCase().includes(q))
          .map((bookmark) => ({ bookmark, snippet: null }));
        return json({ hits, estimatedTotal: hits.length });
      }
      const hl = /^\/v1\/bookmarks\/([^/]+)\/highlights$/.exec(url.pathname);
      if (hl) return json({ items: library.highlights.filter((h) => h.bookmarkId === hl[1]) });
      const bm = /^\/v1\/bookmarks\/([^/]+)$/.exec(url.pathname);
      if (bm) {
        const b = library.bookmarks.find((x) => x.id === bm[1]);
        if (!b) return json({ error: "not found" }, 404);
        if (url.searchParams.get("content") !== "markdown") return json(b);
        await wait(DELAY.article);
        return json({
          ...b,
          content: article,
          images: [
            { src: `${server()}/img/1600x900?fig1`, width: 1600, height: 900, proxy: null },
            { src: `${server()}/img/900x1200?fig2`, width: 900, height: 1200, proxy: null },
          ],
          formulas: [],
        });
      }
      return json({ error: "not found" }, 404);
    },
  });
}
