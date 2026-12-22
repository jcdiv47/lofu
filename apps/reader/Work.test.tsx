import { expect, open, test } from "nsh/test";

/** What the app doesn't do: rows no one sees, files written for nothing. */
const S = "https://lofu.test";
const signedIn = { server: S, token: "lofu_test" };
const mac = { platform: "macos" as const, width: 1200, height: 800 };
const clock = { time: new Date("2026-12-01T12:00:00Z") };
const SYNC_EVERY = 5 * 60_000;

const bookmark = (id: string, over: Record<string, unknown> = {}) => ({
  id,
  url: `https://example.test/${id}`,
  title: `Article ${id}`,
  excerpt: null,
  note: null,
  coverUrl: null,
  faviconUrl: null,
  domain: "example.test",
  type: "article",
  tags: [] as string[],
  collectionId: null,
  favorite: false,
  trashed: false,
  wordCount: 1200,
  contentStatus: "ok",
  contentError: null,
  createdAt: "2026-11-05T10:00:00.000Z",
  updatedAt: "2026-11-05T10:00:00.000Z",
  deletedAt: null,
  seq: 1,
  ...over,
});
const page = (cursor: number, bookmarks: unknown[] = [], hasMore = false) => ({
  body: { cursor, hasMore, bookmarks, collections: [], highlights: [] },
});
const since = (r: { url: string }) => Number(/since=(\d+)/.exec(r.url)?.[1]);

// Names that sort as they're numbered, all used once.
const TAGS = 200;
const tag = (i: number) => `tag${String(i).padStart(3, "0")}`;
const tagged = {
  [`GET ${S}/v1/sync*`]: page(
    9,
    Array.from({ length: TAGS }, (_, i) => bookmark(`b${i}`, { tags: [tag(i)] })),
  ),
};
const tagsShown = (texts: string[]) => texts.filter((t) => /^tag\d+$/.test(t));

for (const [name, options, height] of [
  ["desktop", mac, 31],
  ["phone", {}, 52],
] as const) {
  test(`${name}: only the tags near the view are made, and one scrolled to is itself`, async () => {
    const app = await open("./App.tsx", { ...options, storage: signedIn, network: tagged });
    await app.waitFor(`text:${tag(0)}`);
    expect(tagsShown(app.texts()).length).toBeLessThan(80);
    expect(app.shows(`text:${tag(50)}`)).toBe(false);

    // No further than it takes: the harness scrolls a page in real time (CI's is slow).
    await app.scroll("id:sources", height * 40);
    await app.waitFor(`text:${tag(50)}`);
    expect(tagsShown(app.texts()).length).toBeLessThan(80);
    // Its cell showed another tag before.
    await app.press(`text:${tag(50)}`);
    await app.waitFor("text:Article b50");
    expect(app.shows("text:Article b49")).toBe(false);
  });
}

test("deleting the tag that's open goes to All Bookmarks, though its row's cell shows another by then", async () => {
  const app = await open("./App.tsx", {
    ...mac,
    storage: signedIn,
    network: { ...tagged, [`DELETE ${S}/v1/tags/*`]: { body: { updated: 1 } } },
  });
  await app.press(`text:${tag(1)}`);
  await app.waitUntil(() => app.shows("text:Article b1") && !app.shows("text:Article b0"));
  app.onDialog(() => "Delete");
  await app.rightClick(`text:${tag(1)}`);
  await app.chooseMenuItem("Delete Tag…");
  await app.waitFor("text:Article b0");
});

/** The device's files, in memory: what's written to the snapshot. */
const files = (snapshot: string | null = null) => {
  const written: { cursor: number; bookmarks: { id: string; coverUrl: string | null }[] }[] = [];
  return {
    written,
    modules: {
      "lofu/native": {
        "Files.available": true,
        "Files.read": (name: string) => (name === "library.v3" ? snapshot : null),
        "Files.write": (name: string, text: string) => {
          if (name === "library.v3") written.push(JSON.parse(text));
          return true;
        },
        "Files.remove": () => true,
        "Files.list": () => [],
        "Files.size": () => 0,
      },
    },
  };
};
const kept = { ...signedIn, "offline.v1": "opened" };

test("a sync that brings nothing leaves the snapshot be; one that does writes it", async () => {
  const { written, modules } = files();
  let next = page(1, [bookmark("a")]);
  const app = await open("./App.tsx", {
    ...mac,
    clock,
    storage: kept,
    modules,
    network: { [`GET ${S}/v1/sync*`]: () => next },
  });
  await app.waitFor("text:Article a");
  await app.waitUntil(() => written.length === 1);

  next = page(1);
  await app.clock?.fastForward(SYNC_EVERY);
  await app.clock?.fastForward(5000);
  expect(written.length).toBe(1);

  next = page(2, [bookmark("bb")]);
  await app.clock?.fastForward(SYNC_EVERY);
  await app.waitFor("text:Article bb");
  await app.waitUntil(() => written.length === 2);
  expect(written[1]?.cursor).toBe(2);
});

test("what a sync brought before it was cut short is written by the next, though that brings nothing", async () => {
  const { written, modules } = files();
  let online = false;
  const app = await open("./App.tsx", {
    ...mac,
    clock,
    storage: kept,
    modules,
    network: {
      [`GET ${S}/v1/sync*`]: (r) => {
        if (since(r) === 0) return page(1, [bookmark("a")], true);
        return online ? page(1) : { error: "offline" };
      },
    },
  });
  await app.waitFor("text:Article a");
  await app.clock?.fastForward(5000);
  expect(written.length).toBe(0);

  online = true;
  await app.clock?.fastForward(SYNC_EVERY);
  await app.waitUntil(() => written.length === 1);
  expect(written[0]?.bookmarks.map((b) => b.id)).toEqual(["a"]);
});

test("a launch asks for what changed since the snapshot, not for the library again", async () => {
  const { modules } = files(
    JSON.stringify({
      server: S,
      cursor: 5,
      bookmarks: [bookmark("a")],
      collections: [],
      highlights: [],
    }),
  );
  const asked: number[] = [];
  const app = await open("./App.tsx", {
    ...mac,
    clock,
    storage: kept,
    modules,
    network: {
      [`GET ${S}/v1/sync*`]: (r) => {
        asked.push(since(r));
        return page(6, [bookmark("bb")]);
      },
    },
  });
  await app.waitFor("text:Article a");
  await app.waitFor("text:Article bb");
  expect(asked).toEqual([5]);
});

test("covers from before the server resized them are asked for again, once, the library staying up", async () => {
  const cover = (id: string, sized: boolean) => ({
    coverUrl: `https://example.test/${id}.jpg`,
    coverProxy: `/img/s?u=${id}${sized ? "&w=800&v=2" : ""}`,
  });
  const old = ["a", "bb"].map((id) => bookmark(id, cover(id, false)));
  const now = ["a", "bb", "ccc"].map((id) => bookmark(id, cover(id, true)));
  const { written, modules } = files(
    JSON.stringify({ server: S, cursor: 5, bookmarks: old, collections: [], highlights: [] }),
  );
  const asked: number[] = [];
  let news = false;
  const app = await open("./App.tsx", {
    ...mac,
    clock,
    storage: kept,
    modules,
    network: {
      [`GET ${S}/v1/sync*`]: (r) => {
        asked.push(since(r));
        // An older server's answer first: nothing to ask again for.
        if (!news) return page(5);
        return since(r) === 0 ? page(6, now) : page(6, since(r) < 6 ? [now[2]] : []);
      },
    },
  });
  await app.waitFor("text:Article a");
  await app.waitUntil(() => asked.length > 0);
  expect(asked).not.toContain(0);

  news = true;
  await app.clock?.fastForward(SYNC_EVERY);
  await app.waitFor("text:Article ccc");
  await app.waitUntil(() => written.length > 0);
  await app.clock?.fastForward(SYNC_EVERY);
  expect(asked.filter((s) => s === 0).length).toBe(1);
  const covers = written.at(-1)?.bookmarks.map((b) => b.coverUrl) ?? [];
  expect(covers.length).toBe(3);
  expect(covers.every((c) => c?.endsWith("&w=800&v=2"))).toBe(true);
});
