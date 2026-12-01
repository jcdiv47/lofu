import { FetchError, type Fetcher, type FetchResult } from "../fetch.ts";
import type { SiteAdapter, SiteDocument, SiteElement } from "./types.ts";

// --- the post, as the transform reads it -------------------------------------

export interface XMedia {
  kind: "photo" | "video" | "gif";
  /** The picture, or a video's poster frame. */
  image: string;
  /** The best MP4 of a video or GIF. */
  video?: string;
  width?: number;
  height?: number;
  alt?: string;
  durationMs?: number;
}

/** A Draft.js block of an X Article, as X sends it. */
export interface XBlock {
  type: string;
  text: string;
  inline_style_ranges?: { offset: number; length: number; style: string }[];
  entity_ranges?: { key: number | string; offset: number; length: number }[];
  data?: { mentions?: TextSpan[]; urls?: TextSpan[] };
}

/** A mention or bare URL in a block's text (X has sent both spellings). */
interface TextSpan {
  from_index?: number;
  to_index?: number;
  fromIndex?: number;
  toIndex?: number;
  text: string;
}

export interface XEntity {
  type: string;
  data?: {
    url?: string;
    tweet_id?: string;
    tweetId?: string;
    markdown?: string;
    media_items?: { media_id?: string; mediaId?: string }[];
    mediaItems?: { media_id?: string; mediaId?: string }[];
  };
}

export interface XArticle {
  title: string;
  cover: string | null;
  blocks: XBlock[];
  entities: Record<string, XEntity>;
  media: Record<string, XMedia>;
  /** Posts the Article embeds, by id (those we could fetch). */
  embeds: Record<string, XPost>;
}

/** A post from either of X's APIs, in one shape. */
export interface XPost {
  id: string;
  handle: string;
  name: string;
  createdAt: string | null;
  text: string;
  /** Where each t.co link in `text` goes. */
  links: { url: string; href: string; display: string }[];
  media: XMedia[];
  quote: XPost | null;
  article: XArticle | null;
}

// --- URLs --------------------------------------------------------------------

const STATUS = /^\/(?:[A-Za-z0-9_]{1,15}|i(?:\/web)?)\/status(?:es)?\/(\d{1,20})(?:\/|$)/;

/** The post a URL points at (`/<user>/status/<id>`, `/i/status/<id>`), or null. */
export function xPostId(url: URL): string | null {
  return STATUS.exec(url.pathname)?.[1] ?? null;
}

const postUrl = (p: { id: string; handle: string }) =>
  `https://x.com/${p.handle || "i"}/status/${p.id}`;

// --- X's GraphQL API (what x.com itself uses, logged out) ---------------------

/**
 * The bearer token X's web app sends for logged-out visitors. It is public
 * (in x.com's JavaScript) and the same for everyone; the guest token it
 * buys is per client and lasts a few hours.
 */
const BEARER =
  "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA";
const GRAPHQL = "https://api.x.com/graphql/";
/**
 * Persisted queries of x.com's web app. When X retires one, requests fail
 * and posts fall back to the syndication API (complete for ordinary posts);
 * take the new id from x.com's JavaScript (`params:{id:…,name:<operation>}`).
 */
const POST_QUERY = "7mfQKAE_gOtxiR2qruTFCA/TweetResultByRestId";
const ARTICLE_QUERY = "mpMiKkMY_bltWmSnUpb7Ig/articleReaderModeByTweetIdQuery";
const GUEST_TTL_MS = 60 * 60 * 1000;

/**
 * Feature switches the queries require as variables. A query that wants one
 * more says so (HTTP 422 naming it) and it is added, off.
 */
const switches = new Set([
  "xclientsfeaturesappviewerisloggedinrelayprovider",
  "replydownvoteenabledrelayprovider",
  "xclientsfeaturestranslationgroktranslatedpostenabledrelayprovider",
  "xclientsfeaturestweetcomponentspostctapostctafetchenabledrelayprovider",
  "xclientsfeaturestweetcomponentsgrokanalyzepostrelayprovider",
  "xclientsfeaturestranslationnoteautotranslationenabledrelayprovider",
  "liveeventpostcontextenabledrelayprovider",
  "xclientsfeaturestweetsportspostcontextenabledrelayprovider",
]);
const MISSING_SWITCH = /"path":\["variable","__relay_internal__pv__([A-Za-z0-9_]+)"\]/;

let guest: { token: string; at: number } | null = null;

/** For tests: forget the guest token. */
export function resetXGuest() {
  guest = null;
}

async function guestToken(fetcher: Fetcher): Promise<string | null> {
  if (guest && Date.now() - guest.at < GUEST_TTL_MS) return guest.token;
  const res = await fetcher.fetchText("https://api.x.com/1.1/guest/activate.json", {
    method: "POST",
    headers: { authorization: `Bearer ${BEARER}`, accept: "application/json" },
  });
  if (res.status !== 200) return null;
  try {
    const token = (JSON.parse(res.text) as { guest_token?: string }).guest_token;
    if (!token) return null;
    guest = { token, at: Date.now() };
    return token;
  } catch {
    return null;
  }
}

/** The query's `data`, or null when X wouldn't answer (rate limit, retired query, outage). */
async function graphql(
  fetcher: Fetcher,
  query: string,
  restId: string,
): Promise<Record<string, unknown> | null> {
  let renewed = false;
  for (let attempt = 0; attempt < 6; attempt++) {
    const token = await guestToken(fetcher);
    if (!token) return null;
    const vars: Record<string, unknown> = { restId, withFocalTweet: true };
    for (const s of switches) vars[`__relay_internal__pv__${s}`] = false;
    const res = await fetcher.fetchText(
      `${GRAPHQL}${query}?variables=${encodeURIComponent(JSON.stringify(vars))}`,
      {
        headers: {
          authorization: `Bearer ${BEARER}`,
          "x-guest-token": token,
          accept: "application/json",
        },
      },
    );
    const missing = res.status === 422 ? MISSING_SWITCH.exec(res.text)?.[1] : undefined;
    if (missing && !switches.has(missing)) {
      switches.add(missing);
      continue;
    }
    if ((res.status === 401 || res.status === 403) && !renewed) {
      // The guest token expired or was revoked.
      guest = null;
      renewed = true;
      continue;
    }
    if (res.status !== 200) return null;
    try {
      return (JSON.parse(res.text) as { data?: Record<string, unknown> }).data ?? null;
    } catch {
      return null;
    }
  }
  return null;
}

// GraphQL's shapes, as far as they are read.

interface GqlMedia {
  type?: string;
  media_url_https?: string;
  ext_alt_text?: string;
  original_info?: { width?: number; height?: number };
  video_info?: { duration_millis?: number; variants?: Variant[] };
}
interface Variant {
  bitrate?: number;
  content_type?: string;
  url?: string;
  src?: string;
  type?: string;
}
interface UrlEntity {
  url?: string;
  expanded_url?: string;
  display_url?: string;
}
interface GqlTweet {
  __typename?: string;
  rest_id?: string;
  tweet?: GqlTweet;
  core?: {
    user_results?: {
      result?: {
        core?: { name?: string; screen_name?: string };
        legacy?: { name?: string; screen_name?: string };
      };
    };
  };
  details?: { full_text?: string; created_at_ms?: number };
  legacy?: { full_text?: string; created_at?: string; entities?: { urls?: UrlEntity[] } };
  note_tweet?: {
    note_tweet_results?: { result?: { text?: string; entity_set?: { urls?: UrlEntity[] } } };
  };
  url_entities?: UrlEntity[];
  media_entities2?: GqlMedia[];
  quoted_tweet_results?: { result?: GqlTweet };
  article?: { article_results?: { result?: GqlArticle } };
}
interface GqlArticleMedia {
  media_id?: string;
  media_info?: {
    __typename?: string;
    original_img_url?: string;
    original_img_width?: number;
    original_img_height?: number;
    preview_image?: { original_img_url?: string };
    variants?: Variant[];
    duration_millis?: number;
  };
}
interface GqlArticle {
  title?: string;
  preview_text?: string;
  cover_media_results?: { result?: GqlArticleMedia };
  cover_media?: GqlArticleMedia;
  content_state?: { blocks?: XBlock[]; entity_map?: { key: string; value: XEntity }[] };
  media_entities?: GqlArticleMedia[];
}

const decode = (s: string) => s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");

/** The MP4 with the highest bitrate (both APIs name the fields differently). */
function bestMp4(variants: Variant[] | undefined): string | undefined {
  const best = (variants ?? [])
    .filter((v) => (v.content_type ?? v.type) === "video/mp4" && (v.url ?? v.src))
    .sort((a, b) => (b.bitrate ?? 0) - (a.bitrate ?? 0))[0];
  return best?.url ?? best?.src;
}

function postMedia(m: GqlMedia): XMedia | null {
  if (!m.media_url_https) return null;
  const kind = m.type === "video" ? "video" : m.type === "animated_gif" ? "gif" : "photo";
  return {
    kind,
    image: kind === "photo" ? `${m.media_url_https}?name=large` : m.media_url_https,
    video: kind === "photo" ? undefined : bestMp4(m.video_info?.variants),
    width: m.original_info?.width,
    height: m.original_info?.height,
    alt: m.ext_alt_text || undefined,
    durationMs: m.video_info?.duration_millis,
  };
}

function links(entities: UrlEntity[] | undefined): XPost["links"] {
  return (entities ?? []).flatMap((u) =>
    u.url && u.expanded_url
      ? [{ url: u.url, href: u.expanded_url, display: u.display_url ?? u.expanded_url }]
      : [],
  );
}

function articleMedia(m: GqlArticleMedia): XMedia | null {
  const info = m.media_info;
  if (!info) return null;
  const video = bestMp4(info.variants);
  const image = info.original_img_url ?? info.preview_image?.original_img_url;
  if (!image) return null;
  return {
    kind: video ? (info.__typename === "ApiGif" ? "gif" : "video") : "photo",
    image,
    video,
    width: info.original_img_width,
    height: info.original_img_height,
    durationMs: info.duration_millis,
  };
}

/** A post from GraphQL's `tweet_result_by_rest_id.result`, or null for a tombstone. */
export function fromGraphql(raw: GqlTweet | undefined): XPost | null {
  const t = raw?.__typename === "TweetWithVisibilityResults" ? raw.tweet : raw;
  if (t?.__typename !== "Tweet" || !t.rest_id) return null;
  const user = t.core?.user_results?.result;
  const note = t.note_tweet?.note_tweet_results?.result;
  const created = t.details?.created_at_ms ?? Date.parse(t.legacy?.created_at ?? "");
  const a = t.article?.article_results?.result;
  return {
    id: t.rest_id,
    handle: user?.core?.screen_name ?? user?.legacy?.screen_name ?? "",
    name: user?.core?.name ?? user?.legacy?.name ?? "",
    createdAt: Number.isFinite(created) ? new Date(created).toISOString() : null,
    text: decode(note?.text ?? t.details?.full_text ?? t.legacy?.full_text ?? ""),
    links: links(note?.text ? note.entity_set?.urls : (t.url_entities ?? t.legacy?.entities?.urls)),
    media: (t.media_entities2 ?? []).map(postMedia).filter((m): m is XMedia => !!m),
    quote: fromGraphql(t.quoted_tweet_results?.result),
    article: a ? articleOf(a) : null,
  };
}

function articleOf(a: GqlArticle): XArticle {
  const cover = a.cover_media_results?.result ?? a.cover_media;
  const media: Record<string, XMedia> = {};
  for (const m of a.media_entities ?? []) {
    const x = m.media_id ? articleMedia(m) : null;
    if (x) media[m.media_id!] = x;
  }
  const entities: Record<string, XEntity> = {};
  for (const e of a.content_state?.entity_map ?? []) entities[String(e.key)] = e.value;
  return {
    title: a.title?.trim() ?? "",
    cover: cover ? (articleMedia(cover)?.image ?? null) : null,
    blocks: a.content_state?.blocks ?? [],
    entities,
    media,
    embeds: {},
  };
}

// --- the syndication API (what embedded posts on other sites use) -----------

interface SynMedia {
  type?: string;
  media_url_https?: string;
  ext_alt_text?: string;
  original_info?: { width?: number; height?: number };
  video_info?: { duration_millis?: number; variants?: Variant[] };
}
interface SynTweet {
  __typename?: string;
  id_str?: string;
  text?: string;
  created_at?: string;
  user?: { name?: string; screen_name?: string };
  entities?: { urls?: UrlEntity[] };
  mediaDetails?: SynMedia[];
  quoted_tweet?: SynTweet;
  /** Present (with only an id) when `text` is the first 280 characters of a long post. */
  note_tweet?: unknown;
  article?: { title?: string; preview_text?: string };
}

/** A post from the syndication API, and whether it is all there. */
export function fromSyndication(t: SynTweet): { post: XPost; complete: boolean } | null {
  if (!t.id_str) return null;
  const created = Date.parse(t.created_at ?? "");
  const quote = t.quoted_tweet ? fromSyndication(t.quoted_tweet) : null;
  return {
    post: {
      id: t.id_str,
      handle: t.user?.screen_name ?? "",
      name: t.user?.name ?? "",
      createdAt: Number.isFinite(created) ? new Date(created).toISOString() : null,
      text: decode(t.text ?? ""),
      links: links(t.entities?.urls),
      media: (t.mediaDetails ?? []).map(postMedia).filter((m): m is XMedia => !!m),
      quote: quote?.post ?? null,
      article: null,
    },
    // Long posts are cut at 280 characters and Articles come as a preview.
    complete: !t.note_tweet && !t.article,
  };
}

const syndicationToken = (id: string) =>
  ((Number(id) / 1e15) * Math.PI).toString(36).replace(/(0+|\.)/g, "");

/** The post, `"gone"` when X says there is none, or null when it couldn't be asked. */
async function syndication(
  fetcher: Fetcher,
  id: string,
): Promise<{ post: XPost; complete: boolean } | "gone" | null> {
  const res = await fetcher.fetchText(
    `https://cdn.syndication.twimg.com/tweet-result?id=${id}&token=${syndicationToken(id)}&lang=en`,
    { headers: { accept: "application/json" } },
  );
  if (res.status === 404) return "gone";
  if (res.status !== 200) return null;
  try {
    const t = JSON.parse(res.text) as SynTweet;
    if (t.__typename === "TweetTombstone") return "gone";
    return fromSyndication(t);
  } catch {
    return null;
  }
}

// --- the adapter -------------------------------------------------------------

/** Marks the HTML `fetch` builds, so `transform` reads the post from it. */
const POST_SCRIPT_ID = "lofu-x-post";
/** Posts an Article embeds that are fetched to show inline (the rest stay links). */
const MAX_EMBEDS = 20;

async function fetchPost(fetcher: Fetcher, id: string): Promise<XPost> {
  const data = await graphql(fetcher, POST_QUERY, id).catch(() => null);
  const found = data
    ? fromGraphql((data.tweet_result_by_rest_id as { result?: GqlTweet } | undefined)?.result)
    : null;
  if (found) {
    if (found.article) {
      // The post query has the Article's title and cover; its body comes from reader mode.
      const reader = await graphql(fetcher, ARTICLE_QUERY, id).catch(() => null);
      const full = reader
        ? fromGraphql((reader.tweet_result_by_rest_id as { result?: GqlTweet } | undefined)?.result)
            ?.article
        : null;
      if (!full?.blocks.length) {
        throw new Error("X: the Article's text is unavailable right now");
      }
      found.article = { ...full, cover: full.cover ?? found.article.cover };
      await addEmbeds(fetcher, found.article);
    }
    return found;
  }
  // GraphQL refused or has no such post: the syndication API answers for public posts.
  const syn = await syndication(fetcher, id);
  if (syn === "gone") {
    throw new FetchError("X: no such post (deleted, or the account is protected)", true);
  }
  if (!syn) throw new Error("X didn't answer for this post");
  if (!syn.complete) throw new Error("X: the full post is unavailable right now");
  return syn.post;
}

/** Fetches the posts an Article embeds, so they read inline. Failures leave a link. */
async function addEmbeds(fetcher: Fetcher, article: XArticle) {
  const ids = [
    ...new Set(
      Object.values(article.entities)
        .filter((e) => e.type === "TWEET")
        .map((e) => e.data?.tweet_id ?? e.data?.tweetId)
        .filter((i): i is string => !!i && /^\d{1,20}$/.test(i)),
    ),
  ].slice(0, MAX_EMBEDS);
  const found = await Promise.all(ids.map((i) => syndication(fetcher, i).catch(() => null)));
  for (const r of found) {
    if (r && r !== "gone") article.embeds[r.post.id] = r.post;
  }
}

function pageFor(post: XPost): FetchResult {
  const json = JSON.stringify(post).replace(/</g, "\\u003c");
  // A post whose first attachment is a video files under Videos.
  const og =
    !post.article && post.media[0]?.kind === "video"
      ? '<meta property="og:type" content="video.other">'
      : "";
  const html = `<!doctype html><html><head><meta charset="utf-8">${og}</head><body><script type="application/json" id="${POST_SCRIPT_ID}">${json}</script></body></html>`;
  return { kind: "html", html, finalUrl: postUrl(post), bytes: Buffer.byteLength(html) };
}

function postFrom(doc: SiteDocument): XPost | null {
  const json = doc.querySelector(`script#${POST_SCRIPT_ID}`)?.textContent;
  if (!json) return null;
  try {
    return JSON.parse(json) as XPost;
  } catch {
    return null;
  }
}

/**
 * X (Twitter) posts and Articles. x.com is a JavaScript app that shows
 * logged-out visitors little, so posts come from X's own APIs: the GraphQL
 * queries x.com uses (with a guest token), which have long posts' full text,
 * quoted posts, videos and Articles' bodies, and else the syndication API
 * behind embedded posts, which has ordinary posts. A long post or Article
 * that only the syndication API answered for is retried rather than stored
 * cut short.
 *
 * Pages from the extension (a logged-in, rendered x.com) have no post data
 * and go to Defuddle's own X extractors.
 */
export const x: SiteAdapter = {
  name: "x",
  hosts: ["x.com", "twitter.com"],

  async fetch(url, { fetcher }) {
    const id = xPostId(url);
    return id ? pageFor(await fetchPost(fetcher, id)) : null;
  },

  transform(doc) {
    const post = postFrom(doc);
    if (!post) return null;

    const article = doc.createElement("article");
    const a = post.article;
    if (a) {
      if (a.cover) article.append(picture(doc, { kind: "photo", image: a.cover }));
      appendArticle(doc, article, a);
    } else {
      appendPost(doc, article, post);
      if (post.quote) article.append(quoteOf(doc, post.quote));
    }
    doc.body.replaceChildren(article);

    const text = plainText(post);
    const firstMedia = post.media[0] ?? post.quote?.media[0];
    return {
      complete: true,
      meta: {
        title: a?.title || titleOf(text) || (post.name ? `Post by ${post.name}` : null),
        author: post.name || (post.handle ? `@${post.handle}` : null),
        publishedAt: post.createdAt,
        excerpt: (a ? articleText(a) : text).replace(/\s+/g, " ").trim().slice(0, 280) || null,
        coverUrl: a?.cover ?? firstMedia?.image ?? null,
      },
    };
  },
};

// --- rendering (in the worker) -----------------------------------------------

const TCO = /https?:\/\/t\.co\/[A-Za-z0-9]+/g;
const MENTION = /(^|[^\w@])@(\w{1,15})\b/g;
const esc = (s: string) =>
  s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/**
 * A post's text as HTML: t.co links point where they go, @mentions link to
 * the profile. Unknown t.co links in a post with media or a quote are the
 * attachment's own link and are dropped.
 */
function textHtml(post: XPost): string {
  const byUrl = new Map(post.links.map((l) => [l.url, l]));
  const attached = post.media.length > 0 || !!post.quote || !!post.article;
  const html = esc(post.text.trim())
    .replace(TCO, (u) => {
      const l = byUrl.get(u);
      if (l) return `<a href="${esc(l.href)}">${esc(l.display)}</a>`;
      return attached ? "" : `<a href="${u}">${u}</a>`;
    })
    .replace(MENTION, (_, pre, h) => `${pre}<a href="https://x.com/${h}">@${h}</a>`);
  return html
    .trim()
    .split(/\n\s*\n/)
    .filter((p) => p.trim())
    .map((p) => `<p>${p.trim().replace(/\n/g, "<br>")}</p>`)
    .join("");
}

/** The text as a reader sees it, for the title and excerpt. */
function plainText(post: XPost): string {
  const byUrl = new Map(post.links.map((l) => [l.url, l.display]));
  return post.text.replace(TCO, (u) => byUrl.get(u) ?? "").trim();
}

function titleOf(text: string): string | null {
  const line = text
    .split("\n")
    .find((l) => l.trim())
    ?.trim();
  if (!line) return null;
  const chars = [...line];
  return chars.length > 60 ? `${chars.slice(0, 60).join("")}…` : line;
}

const duration = (ms: number) => {
  const s = Math.round(ms / 1000);
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
};

/**
 * A picture in a paragraph of its own (Defuddle drops image-only lists). A
 * video shows its poster linked to the MP4, which plays in any browser.
 */
function picture(doc: SiteDocument, m: XMedia): SiteElement {
  const p = doc.createElement("p");
  const img = doc.createElement("img");
  img.setAttribute("src", m.image);
  if (m.alt) img.setAttribute("alt", m.alt);
  if (m.width && m.height) {
    img.setAttribute("width", String(m.width));
    img.setAttribute("height", String(m.height));
  }
  if (m.kind === "photo" || !m.video) {
    p.append(img);
    return p;
  }
  const poster = doc.createElement("a");
  poster.setAttribute("href", m.video);
  poster.append(img);
  const play = doc.createElement("a");
  play.setAttribute("href", m.video);
  play.textContent =
    m.kind === "gif"
      ? "▶ GIF"
      : `▶ Play video${m.durationMs ? ` (${duration(m.durationMs)})` : ""}`;
  p.append(poster, doc.createElement("br"), play);
  return p;
}

function appendPost(doc: SiteDocument, into: SiteElement, post: XPost) {
  const body = doc.createElement("div");
  body.innerHTML = textHtml(post);
  into.append(body);
  for (const m of post.media) into.append(picture(doc, m));
}

/** A quoted or embedded post: who wrote it, what it says, and a link to it. */
function quoteOf(doc: SiteDocument, post: XPost): SiteElement {
  const quote = doc.createElement("blockquote");
  const who = doc.createElement("p");
  const a = doc.createElement("a");
  a.setAttribute("href", postUrl(post));
  a.textContent =
    post.name && post.handle
      ? `${post.name} (@${post.handle})`
      : post.handle
        ? `@${post.handle}`
        : "Post";
  who.append(a);
  quote.append(who);
  appendPost(doc, quote, post);
  if (post.quote) {
    const p = doc.createElement("p");
    const link = doc.createElement("a");
    link.setAttribute("href", postUrl(post.quote));
    link.textContent = `Quoting @${post.quote.handle || "a post"}`;
    p.append(link);
    quote.append(p);
  }
  return quote;
}

function articleText(a: XArticle): string {
  return a.blocks
    .filter((b) => b.type !== "atomic")
    .map((b) => b.text)
    .join("\n");
}

const HEADINGS: Record<string, string> = {
  "header-one": "h2",
  "header-two": "h3",
  "header-three": "h4",
};

function appendArticle(doc: SiteDocument, into: SiteElement, a: XArticle) {
  let list: SiteElement | null = null;
  let listType = "";
  for (const b of a.blocks) {
    const isList = b.type === "unordered-list-item" || b.type === "ordered-list-item";
    if (isList) {
      const tag = b.type === "ordered-list-item" ? "ol" : "ul";
      if (!list || listType !== tag) {
        list = doc.createElement(tag);
        listType = tag;
        into.append(list);
      }
      const li = doc.createElement("li");
      appendInline(doc, li, b, a.entities);
      list.append(li);
      continue;
    }
    list = null;
    if (b.type === "atomic") {
      for (const el of atomic(doc, b, a)) into.append(el);
      continue;
    }
    if (!b.text.trim()) continue;
    if (b.type === "code-block") {
      const pre = doc.createElement("pre");
      const code = doc.createElement("code");
      code.textContent = b.text;
      pre.append(code);
      into.append(pre);
      continue;
    }
    const tag = HEADINGS[b.type] ?? (b.type === "blockquote" ? "blockquote" : "p");
    const el = doc.createElement(tag);
    if (tag === "blockquote") {
      const p = doc.createElement("p");
      appendInline(doc, p, b, a.entities);
      el.append(p);
    } else appendInline(doc, el, b, a.entities);
    into.append(el);
  }
}

/** Pictures, videos, embedded posts, code and rules: the atomic blocks' entities. */
function atomic(doc: SiteDocument, b: XBlock, a: XArticle): SiteElement[] {
  const out: SiteElement[] = [];
  for (const r of b.entity_ranges ?? []) {
    const e = a.entities[String(r.key)];
    if (!e) continue;
    switch (e.type) {
      case "MEDIA": {
        for (const item of e.data?.media_items ?? e.data?.mediaItems ?? []) {
          const m = a.media[item.media_id ?? item.mediaId ?? ""];
          if (m) out.push(picture(doc, m));
        }
        break;
      }
      case "TWEET": {
        const id = e.data?.tweet_id ?? e.data?.tweetId;
        if (!id) break;
        const embed = a.embeds[id];
        if (embed) out.push(quoteOf(doc, embed));
        else {
          const p = doc.createElement("p");
          const link = doc.createElement("a");
          link.setAttribute("href", `https://x.com/i/status/${id}`);
          link.textContent = "View the post on X";
          p.append(link);
          out.push(p);
        }
        break;
      }
      case "MARKDOWN": {
        const md = e.data?.markdown ?? "";
        const fence = /^```([\w+-]*)\n([\s\S]*?)\n?```\s*$/.exec(md);
        const pre = doc.createElement("pre");
        const code = doc.createElement("code");
        if (fence?.[1]) code.setAttribute("class", `language-${fence[1]}`);
        code.textContent = fence ? (fence[2] ?? "") : md;
        pre.append(code);
        out.push(pre);
        break;
      }
      case "DIVIDER":
        out.push(doc.createElement("hr"));
        break;
    }
  }
  return out;
}

interface Span {
  from: number;
  to: number;
  style?: string;
  href?: string;
}

const STYLE_TAGS: Record<string, string> = {
  bold: "strong",
  italic: "em",
  strikethrough: "s",
  code: "code",
};

/** A block's text with its bold/italic/code runs and links (Draft.js ranges, UTF-16 offsets). */
function appendInline(
  doc: SiteDocument,
  into: SiteElement,
  b: XBlock,
  entities: Record<string, XEntity>,
) {
  const text = b.text;
  const spans: Span[] = [];
  for (const r of b.inline_style_ranges ?? []) {
    const tag = STYLE_TAGS[r.style.toLowerCase()];
    if (tag) spans.push({ from: r.offset, to: r.offset + r.length, style: tag });
  }
  for (const r of b.entity_ranges ?? []) {
    const e = entities[String(r.key)];
    if (e?.type === "LINK" && e.data?.url && /^https?:/i.test(e.data.url)) {
      spans.push({ from: r.offset, to: r.offset + r.length, href: e.data.url });
    }
  }
  const range = (t: TextSpan) => ({
    from: t.from_index ?? t.fromIndex ?? -1,
    to: t.to_index ?? t.toIndex ?? -1,
  });
  for (const m of b.data?.mentions ?? []) {
    spans.push({ ...range(m), href: `https://x.com/${m.text}` });
  }
  for (const u of b.data?.urls ?? []) {
    const { from, to } = range(u);
    const href = /^https?:/i.test(u.text) ? u.text : `https://${u.text}`;
    if (!spans.some((s) => s.href && s.from <= from && s.to >= to)) spans.push({ from, to, href });
  }
  const valid = spans.filter((s) => s.from >= 0 && s.to > s.from && s.to <= text.length);
  spans.length = 0;
  spans.push(...valid);
  const cuts = [...new Set([0, text.length, ...spans.flatMap((s) => [s.from, s.to])])]
    .filter((c) => c >= 0 && c <= text.length)
    .sort((m, n) => m - n);
  for (let i = 0; i + 1 < cuts.length; i++) {
    const from = cuts[i]!;
    const to = cuts[i + 1]!;
    const on = spans.filter((s) => s.from <= from && s.to >= to);
    let node: SiteElement | string = text.slice(from, to);
    for (const tag of [...new Set(on.flatMap((s) => (s.style ? [s.style] : [])))]) {
      const el = doc.createElement(tag);
      el.append(node);
      node = el;
    }
    const href = on.find((s) => s.href)?.href;
    if (href) {
      const a = doc.createElement("a");
      a.setAttribute("href", href);
      a.append(node);
      node = a;
    }
    into.append(node);
  }
}
