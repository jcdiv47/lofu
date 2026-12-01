import { beforeEach, describe, expect, test } from "bun:test";
import { FetchError, type Fetcher, type TextResponse } from "../src/extract/fetch.ts";
import { siteFor } from "../src/extract/sites/index.ts";
import { resetXGuest, x, xPostId } from "../src/extract/sites/x.ts";
import { setupServer } from "./harness.ts";

const { sys, api } = setupServer();

/** Saves `html` as if the extension uploaded it for `url`, and returns the result. */
async function saveRendered(url: string, html: string) {
  const r = await api("POST", "/v1/bookmarks", { url, html });
  await sys.runner.idle();
  const b = (await api("GET", `/v1/bookmarks/${r.data.id}?content=markdown`)).data;
  const row = sys.ctx.db
    .query<{ extractor: string | null }, [string]>(
      "SELECT extractor FROM contents WHERE bookmark_id = ?",
    )
    .get(r.data.id);
  const type = sys.ctx.db
    .query<{ type: string }, [string]>("SELECT type FROM bookmarks WHERE id = ?")
    .get(r.data.id)?.type;
  return { ...b, extractor: row?.extractor, type };
}

type Reply = { status: number; body: unknown };
type Route = (url: URL, method: string) => Reply | undefined;

/** A fetcher answering X's endpoints from `routes` (first match wins); anything else is a 404. */
function stub(...routes: Route[]) {
  const calls: string[] = [];
  const fetcher = {
    fetchText: async (url: string, req: { method?: string } = {}): Promise<TextResponse> => {
      calls.push(`${req.method ?? "GET"} ${url}`);
      const u = new URL(url);
      let reply: Reply = { status: 404, body: "not found" };
      if (u.pathname === "/1.1/guest/activate.json" && req.method === "POST") {
        reply = { status: 200, body: { guest_token: "g1" } };
      }
      for (const r of routes) {
        const hit = r(u, req.method ?? "GET");
        if (hit) {
          reply = hit;
          break;
        }
      }
      return {
        status: reply.status,
        text: typeof reply.body === "string" ? reply.body : JSON.stringify(reply.body),
        contentType: "application/json",
        finalUrl: url,
        headers: new Headers(),
      };
    },
  } as unknown as Fetcher;
  return { calls, ctx: { fetcher, githubToken: null } };
}

const vars = (u: URL) => JSON.parse(u.searchParams.get("variables") ?? "{}");
const gql =
  (op: string, result: unknown): Route =>
  (u) =>
    u.hostname === "api.x.com" && u.pathname.endsWith(`/${op}`)
      ? { status: 200, body: { data: { tweet_result_by_rest_id: { result } } } }
      : undefined;
const syndication =
  (byId: Record<string, Reply>): Route =>
  (u) =>
    u.hostname === "cdn.syndication.twimg.com" ? byId[u.searchParams.get("id") ?? ""] : undefined;

const user = (name: string, screen_name: string) => ({
  user_results: { result: { __typename: "User", core: { name, screen_name } } },
});

/** A long post (note tweet) with a link, a video and a quoted post, as GraphQL sends it. */
const LONG = {
  __typename: "Tweet",
  rest_id: "100",
  core: user("Ada", "ada"),
  details: {
    full_text: "Truncated at 280… https://t.co/media",
    created_at_ms: Date.parse("2026-11-28T00:26:06Z"),
  },
  note_tweet: {
    note_tweet_results: {
      result: {
        text: "First line &amp; more\n\nSee https://t.co/link via @bob https://t.co/media https://t.co/quote",
        entity_set: {
          urls: [
            {
              url: "https://t.co/link",
              expanded_url: "https://example.com/a",
              display_url: "example.com/a",
            },
          ],
        },
      },
    },
  },
  media_entities2: [
    {
      type: "video",
      media_url_https: "https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/poster.jpg",
      original_info: { width: 1280, height: 720 },
      video_info: {
        duration_millis: 16394,
        variants: [
          { content_type: "application/x-mpegURL", url: "https://video.twimg.com/1.m3u8" },
          { bitrate: 632000, content_type: "video/mp4", url: "https://video.twimg.com/low.mp4" },
          { bitrate: 2176000, content_type: "video/mp4", url: "https://video.twimg.com/high.mp4" },
        ],
      },
    },
  ],
  quoted_tweet_results: {
    result: {
      __typename: "Tweet",
      rest_id: "99",
      core: user("Bob", "bob"),
      details: { full_text: "the quoted post", created_at_ms: 0 },
      media_entities2: [{ type: "photo", media_url_https: "https://pbs.twimg.com/media/q.jpg" }],
    },
  },
};

beforeEach(() => resetXGuest());

describe("x urls", () => {
  test("finds the post in status URLs only", () => {
    const id = (u: string) => xPostId(new URL(u));
    expect(id("https://x.com/jack/status/20")).toBe("20");
    expect(id("https://twitter.com/jack/status/20?s=20")).toBe("20");
    expect(id("https://mobile.x.com/jack/status/20/photo/1")).toBe("20");
    expect(id("https://x.com/i/web/status/1902059299591090335")).toBe("1902059299591090335");
    expect(id("https://x.com/i/status/20")).toBe("20");
    expect(id("https://x.com/jack")).toBeNull();
    expect(id("https://x.com/i/article/2126752482105921536")).toBeNull();
    expect(id("https://x.com/jack/status/20abc")).toBeNull();
    expect(siteFor("https://mobile.twitter.com/a/status/1")?.name).toBe("x");
    expect(siteFor("https://notx.com/a/status/1")).toBeNull();
  });
});

describe("x posts", () => {
  test("a long post comes whole from GraphQL, with its link, video and quote", async () => {
    const { calls, ctx } = stub(gql("TweetResultByRestId", LONG));
    const page = await x.fetch!(new URL("https://x.com/whoever/status/100?s=20"), ctx);
    expect(page?.kind).toBe("html");
    if (page?.kind !== "html") return;
    expect(page.finalUrl).toBe("https://x.com/ada/status/100");
    expect(page.html).toContain('og:type" content="video.other"');
    // One guest token, one query, nothing else (no Article, no syndication).
    expect(calls.map((c) => c.split("?")[0])).toEqual([
      "POST https://api.x.com/1.1/guest/activate.json",
      "GET https://api.x.com/graphql/7mfQKAE_gOtxiR2qruTFCA/TweetResultByRestId",
    ]);
    const q = new URL(calls[1]!.slice(4));
    expect(vars(q).restId).toBe("100");

    const b = await saveRendered("https://x.com/ada/status/100", page.html);
    expect([b.contentStatus, b.extractor, b.title, b.author, b.type]).toEqual([
      "ok",
      "x",
      "First line & more",
      "Ada",
      "video",
    ]);
    expect(b.publishedAt).toBe("2026-11-28T00:26:06.000Z");
    expect(b.content).toContain("First line & more");
    expect(b.content).toContain("[example.com/a](https://example.com/a)");
    expect(b.content).toContain("[@bob](https://x.com/bob)");
    // The best MP4 behind the poster; the attachment's own t.co links are gone.
    expect(b.content).toContain("](https://video.twimg.com/high.mp4)");
    expect(b.content).toContain("Play video (0:16)");
    expect(b.content).not.toContain("t.co");
    expect(b.content).toContain("[Bob (@bob)](https://x.com/bob/status/99)");
    expect(b.content).toContain("the quoted post");
    expect(b.content).toContain("https://pbs.twimg.com/media/q.jpg?name=large");
    expect(b.coverUrl).toBe("https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/poster.jpg");
  });

  test("a feature switch the query asks for is added and the query retried", async () => {
    let asked = 0;
    const { ctx } = stub((u) => {
      if (!u.pathname.endsWith("/TweetResultByRestId")) return undefined;
      asked++;
      if (!("__relay_internal__pv__somethingnewrelayprovider" in vars(u))) {
        return {
          status: 422,
          body: {
            errors: [
              {
                message: "must be defined",
                path: ["variable", "__relay_internal__pv__somethingnewrelayprovider"],
              },
            ],
          },
        };
      }
      return gql("TweetResultByRestId", LONG)(u, "GET");
    });
    const page = await x.fetch!(new URL("https://x.com/ada/status/100"), ctx);
    expect(page?.kind === "html" && page.finalUrl).toBe("https://x.com/ada/status/100");
    expect(asked).toBe(2);
  });

  test("an expired guest token is replaced once", async () => {
    let tokens = 0;
    const { ctx } = stub(
      (u, m) =>
        u.pathname === "/1.1/guest/activate.json" && m === "POST"
          ? { status: 200, body: { guest_token: `g${++tokens}` } }
          : undefined,
      (u) =>
        u.pathname.endsWith("/TweetResultByRestId") && tokens < 2
          ? { status: 403, body: { errors: [{ code: 239, message: "Bad guest token" }] } }
          : undefined,
      gql("TweetResultByRestId", LONG),
    );
    expect((await x.fetch!(new URL("https://x.com/ada/status/100"), ctx))?.kind).toBe("html");
    expect(tokens).toBe(2);
  });

  test("without GraphQL, an ordinary post comes from the syndication API", async () => {
    const { calls, ctx } = stub(
      (u) =>
        u.hostname === "api.x.com" && u.pathname.startsWith("/graphql/")
          ? { status: 404, body: "" }
          : undefined,
      syndication({
        "20": {
          status: 200,
          body: {
            __typename: "Tweet",
            id_str: "20",
            text: "just setting up my twttr",
            created_at: "2006-03-21T20:50:14.000Z",
            user: { name: "jack", screen_name: "jack" },
          },
        },
      }),
    );
    const page = await x.fetch!(new URL("https://x.com/jack/status/20"), ctx);
    expect(page?.kind === "html" && page.finalUrl).toBe("https://x.com/jack/status/20");
    expect(calls.at(-1)).toContain("https://cdn.syndication.twimg.com/tweet-result?id=20&token=");
    if (page?.kind !== "html") return;
    const b = await saveRendered("https://x.com/jack/status/20", page.html);
    expect([b.contentStatus, b.title, b.author, b.publishedAt]).toEqual([
      "ok",
      "just setting up my twttr",
      "jack",
      "2006-03-21T20:50:14.000Z",
    ]);
  });

  test("a long post or Article only syndication has is retried, not stored cut short", async () => {
    const graphqlDown: Route = (u) =>
      u.pathname.startsWith("/graphql/") ? { status: 429, body: "" } : undefined;
    const long = stub(
      graphqlDown,
      syndication({
        "5": {
          status: 200,
          body: { id_str: "5", text: "x".repeat(279), note_tweet: { id: "n" }, user: {} },
        },
      }),
    );
    const err = await x.fetch!(new URL("https://x.com/a/status/5"), long.ctx).catch((e) => e);
    expect(err).toBeInstanceOf(Error);
    expect(err).not.toBeInstanceOf(FetchError);
    expect((err as Error).message).toContain("full post is unavailable");
  });

  test("a deleted or protected post fails for good", async () => {
    const { ctx } = stub(gql("TweetResultByRestId", undefined), syndication({}));
    const err = await x.fetch!(new URL("https://x.com/a/status/7"), ctx).catch((e) => e);
    expect(err).toBeInstanceOf(FetchError);
    expect((err as FetchError).permanent).toBe(true);
    expect((err as Error).message).toContain("no such post");
  });

  test("anything but a post is left to the generic path", async () => {
    const { calls, ctx } = stub();
    expect(await x.fetch!(new URL("https://x.com/jack"), ctx)).toBeNull();
    expect(calls).toEqual([]);
  });

  test("a page from the extension (rendered x.com) is left to Defuddle", async () => {
    const b = await saveRendered(
      "https://x.com/jack/status/20",
      `<html><head><title>jack on X</title></head><body><article data-testid="tweet">
<div data-testid="User-Name"><a href="/jack">jack</a><a href="/jack">@jack</a></div>
<div data-testid="tweetText">just setting up my twttr, a post long enough to count as content here</div>
</article></body></html>`,
    );
    expect(b.extractor).not.toBe("x");
  });
});

describe("x articles", () => {
  const POST = {
    __typename: "Tweet",
    rest_id: "200",
    core: user("Ernie", "ernie"),
    details: { full_text: "https://t.co/art", created_at_ms: Date.parse("2026-11-28T19:31:58Z") },
    article: {
      article_results: {
        result: {
          title: "Agentic data update ",
          preview_text: "Over Black Friday…",
          cover_media_results: {
            result: {
              media_info: {
                __typename: "ApiImage",
                original_img_url: "https://pbs.twimg.com/media/cover.jpg",
              },
            },
          },
        },
      },
    },
  };
  const READER = {
    ...POST,
    article: {
      article_results: {
        result: {
          title: "Agentic data update ",
          content_state: {
            blocks: [
              {
                type: "unstyled",
                text: "Over Black Friday, @Stripe followed the data.",
                inline_style_ranges: [{ offset: 0, length: 17, style: "Bold" }],
                entity_ranges: [],
                data: { mentions: [{ from_index: 19, to_index: 26, text: "Stripe" }] },
              },
              {
                type: "header-two",
                text: "What we saw",
                inline_style_ranges: [],
                entity_ranges: [],
                data: {},
              },
              {
                type: "unordered-list-item",
                text: "Historically, spending cools",
                inline_style_ranges: [{ offset: 14, length: 8, style: "Italic" }],
                entity_ranges: [{ key: 4, offset: 0, length: 12 }],
                data: {},
              },
              {
                type: "unordered-list-item",
                text: "Agentic spend doubled",
                inline_style_ranges: [],
                entity_ranges: [],
                data: {},
              },
              {
                type: "atomic",
                text: " ",
                inline_style_ranges: [],
                entity_ranges: [{ key: 5, offset: 0, length: 1 }],
                data: {},
              },
              {
                type: "atomic",
                text: " ",
                inline_style_ranges: [],
                entity_ranges: [{ key: 6, offset: 0, length: 1 }],
                data: {},
              },
              {
                type: "atomic",
                text: " ",
                inline_style_ranges: [],
                entity_ranges: [{ key: 7, offset: 0, length: 1 }],
                data: {},
              },
              {
                type: "atomic",
                text: " ",
                inline_style_ranges: [],
                entity_ranges: [{ key: 8, offset: 0, length: 1 }],
                data: {},
              },
              {
                type: "unstyled",
                text: "The end, with enough words in it to read as an article.",
                inline_style_ranges: [],
                entity_ranges: [],
                data: {},
              },
            ],
            entity_map: [
              {
                key: "4",
                value: { type: "LINK", data: { url: "https://opportunityinsights.org/data" } },
              },
              {
                key: "5",
                value: {
                  type: "MEDIA",
                  data: { media_items: [{ media_category: "DraftTweetImage", media_id: "m1" }] },
                },
              },
              { key: "6", value: { type: "TWEET", data: { tweet_id: "300" } } },
              { key: "7", value: { type: "TWEET", data: { tweet_id: "301" } } },
              {
                key: "8",
                value: { type: "MARKDOWN", data: { markdown: "```ts\nconst a = 1;\n```" } },
              },
            ],
          },
          media_entities: [
            {
              media_id: "m1",
              media_info: {
                __typename: "ApiImage",
                original_img_url: "https://pbs.twimg.com/media/chart.jpg",
                original_img_width: 1540,
                original_img_height: 1114,
              },
            },
          ],
        },
      },
    },
  };

  test("an Article's body comes from reader mode, its embedded posts from syndication", async () => {
    const { calls, ctx } = stub(
      gql("TweetResultByRestId", POST),
      gql("articleReaderModeByTweetIdQuery", READER),
      syndication({
        "300": {
          status: 200,
          body: {
            id_str: "300",
            text: "an embedded post",
            user: { name: "Nate", screen_name: "nate" },
          },
        },
      }),
    );
    const page = await x.fetch!(new URL("https://x.com/ernie/status/200"), ctx);
    expect(calls.filter((c) => c.includes("syndication")).length).toBe(2);
    if (page?.kind !== "html") throw new Error("no page");
    expect(page.html).not.toContain("og:type");

    const b = await saveRendered("https://x.com/ernie/status/200", page.html);
    expect([b.contentStatus, b.extractor, b.title, b.author, b.type]).toEqual([
      "ok",
      "x",
      "Agentic data update",
      "Ernie",
      "link",
    ]);
    expect(b.coverUrl).toBe("https://pbs.twimg.com/media/cover.jpg");
    const md = b.content as string;
    expect(md).toContain("**Over Black Friday**");
    expect(md).toContain("[@Stripe](https://x.com/Stripe)");
    expect(md).toContain("### What we saw");
    expect(md).toContain("- [Historically](https://opportunityinsights.org/data), *spending*");
    expect(md).toContain("- Agentic spend doubled");
    expect(md).toContain("![](https://pbs.twimg.com/media/chart.jpg)");
    expect(md).toContain("[Nate (@nate)](https://x.com/nate/status/300)");
    expect(md).toContain("an embedded post");
    // The embed syndication didn't answer for stays a link.
    expect(md).toContain("[View the post on X](https://x.com/i/status/301)");
    expect(md).toContain("```ts\nconst a = 1;\n```");
    expect(md).toContain("The end");
    // The post's own text is only the t.co link to the Article.
    expect(md).not.toContain("t.co");
  });

  test("an Article whose body X won't give is retried", async () => {
    const { ctx } = stub(gql("TweetResultByRestId", POST));
    const err = await x.fetch!(new URL("https://x.com/ernie/status/200"), ctx).catch((e) => e);
    expect(err).not.toBeInstanceOf(FetchError);
    expect((err as Error).message).toContain("Article's text is unavailable");
  });
});
