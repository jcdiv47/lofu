import { FetchError, type FetchResult } from "../fetch.ts";
import type { SiteAdapter, SiteDocument } from "./types.ts";
import { parseDate, titleOf } from "./util.ts";

/** FxEmbed's public API (https://docs.fxembed.com/api/twitter/): no key, 1,000 requests a minute. */
const API = "https://api.fxtwitter.com/2/thread/";

/** The parts of the API's `APITwitterStatus` used here (https://api.fxtwitter.com/2/openapi.json). */
interface Status {
  type: "status";
  id: string;
  url: string;
  text?: string;
  /** The text as X stores it: `&`, `<` and `>` escaped, links as t.co. */
  raw_text?: {
    text: string;
    /** Leaves out a reply's leading mentions and the trailing link to the post's own media. */
    display_text_range?: [number, number];
    facets?: Facet[];
  };
  is_note_tweet?: boolean;
  author?: { screen_name?: string };
  created_at?: string;
  lang?: string | null;
  media?: { all?: Media[] };
  poll?: { choices: { label: string; percentage: number }[] };
  card?: { url: string; title?: string; image?: { url?: string } };
  quote?: Status | Tombstone;
  article?: Article;
}

/** A deleted, private or otherwise hidden post. */
interface Tombstone {
  type: "tombstone";
  reason: string;
  message: string;
  url?: string;
}

/** A link, mention or style in the text; `indices` count code points. */
interface Facet {
  type: string;
  indices: [number, number];
  original?: string;
  replacement?: string;
  display?: string;
}

interface Media {
  type: string;
  url?: string;
  thumbnail_url?: string | null;
  width?: number;
  height?: number;
  altText?: string;
}

/** An X article: Draft.js content, whose offsets count UTF-16 units. */
interface Article {
  title?: string;
  preview_text?: string;
  created_at?: string;
  cover_media?: { media_info?: MediaInfo };
  content?: { blocks?: Block[]; entityMap?: { key: string; value: Entity }[] };
  media_entities?: { media_id: string; media_info?: MediaInfo }[];
}

interface Block {
  type: string;
  text: string;
  inlineStyleRanges?: { offset: number; length: number; style: string }[];
  entityRanges?: { offset: number; length: number; key: number }[];
  data?: Partial<
    Record<"mentions" | "urls", { fromIndex: number; toIndex: number; text: string }[]>
  >;
}

interface Entity {
  type: string;
  data: {
    url?: string;
    caption?: string;
    markdown?: string;
    tweetId?: string;
    mediaItems?: { mediaId: string }[];
  };
}

/** A picture, or a video or GIF with its preview picture. */
interface MediaInfo {
  original_img_url?: string;
  original_img_width?: number;
  original_img_height?: number;
  preview_image?: MediaInfo;
  variants?: { content_type?: string; bit_rate?: number; url: string }[];
}

/**
 * The post a URL points at, or null for anything else (profiles, search).
 * `x.com/<user>/article/<id>` has the id of the article's post, but
 * `x.com/i/article/<id>` has the article's own, which the API doesn't know.
 */
export function xPostId(url: URL): string | null {
  const m = /^\/(?:i\/web|([^/]+))\/(status|statuses|article)\/(\d{2,20})(?:\/|$)/.exec(
    url.pathname,
  );
  if (!m || (m[1] === "i" && m[2] === "article")) return null;
  return m[3]!;
}

// --- text --------------------------------------------------------------------

const ESCAPES: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" };
const esc = (s: string) => s.replace(/[&<>"]/g, (c) => ESCAPES[c]!);
const decode = (s: string) => s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");

/** `inner` linked to `href`, or as it is when that isn't a web address. */
const link = (href: string | undefined, inner: string) =>
  href && /^https?:\/\//i.test(href) ? `<a href="${esc(href)}">${inner}</a>` : inner;
const profile = (handle: string) => `https://x.com/${handle.replace(/^@/, "")}`;

/** Part of a text to mark up, by UTF-16 offsets; `text` replaces what it covers. */
interface Range {
  start: number;
  end: number;
  wrap: (inner: string) => string;
  text?: string;
}

/** HTML of `text` between two offsets. Ranges nest; one crossing another's end goes on after it. */
function markUp(text: string, ranges: Range[], from = 0, to = text.length): string {
  const sorted = ranges
    .map((r) => ({ ...r, start: Math.max(r.start, from), end: Math.min(r.end, to) }))
    .filter((r) => r.start < r.end)
    .sort((a, b) => a.start - b.start || b.end - a.end);
  let out = "";
  let pos = from;
  sorted.forEach((r, i) => {
    if (r.end <= pos) return;
    const start = Math.max(r.start, pos);
    out += esc(text.slice(pos, start));
    out += r.wrap(
      r.text === undefined ? markUp(text, sorted.slice(i + 1), start, r.end) : esc(r.text),
    );
    pos = r.end;
  });
  return (out + esc(text.slice(pos, to))).replace(/\n/g, "<br>");
}

const tag = (name: string) => (inner: string) => `<${name}>${inner}</${name}>`;
const STYLES: Record<string, (inner: string) => string> = {
  bold: tag("strong"),
  italic: tag("em"),
  strikethrough: tag("del"),
  code: tag("code"),
};

/** A post's text with its links in place. */
function postText(status: Status): { text: string; ranges: Range[] } {
  const raw = status.raw_text;
  if (!raw) return { text: status.text ?? "", ranges: [] };
  const chars = [...raw.text];
  // The range of a long post may be that of its short version.
  const [from, to] = (!status.is_note_tweet && raw.display_text_range) || [0, chars.length];
  const part = (a: number, b: number) => decode(chars.slice(a, b).join(""));
  const ranges: Range[] = [];
  for (const f of raw.facets ?? []) {
    const [a, b] = [Math.max(f.indices[0], from), Math.min(f.indices[1], to)];
    if (a >= b) continue;
    const start = part(from, a).length;
    const range = { start, end: start + part(a, b).length };
    const covers = part(a, b).toLowerCase();
    const original = f.original?.toLowerCase();
    // A long post's media links keep the short version's offsets: only a
    // link that is where it says is replaced.
    if (f.type === "url" && covers === original) {
      const href = f.replacement ?? f.original;
      // The post's own article, which follows it.
      const own = status.article && /\/i\/article\/\d+/.test(href ?? "");
      ranges.push(
        own
          ? { ...range, wrap: () => "" }
          : { ...range, wrap: (s) => link(href, s), text: f.display ?? href },
      );
    } else if (f.type === "media" && covers === original) {
      ranges.push({ ...range, wrap: () => "" });
    } else if (f.type === "mention" && original && covers === `@${original}`) {
      ranges.push({ ...range, wrap: (s) => link(profile(original), s) });
    } else if (STYLES[f.type]) {
      ranges.push({ ...range, wrap: STYLES[f.type]! });
    }
  }
  let text = part(from, to);
  // Not every article's link comes with a facet.
  if (status.article) text = text.replace(/\s*https:\/\/t\.co\/\w+$/, "");
  return { text, ranges };
}

/** The text as paragraphs. */
function paragraphs(text: string, ranges: Range[]): string {
  let out = "";
  let at = 0;
  for (const para of text.split(/(\n\s*\n)/)) {
    const html = para.trim() ? markUp(text, ranges, at, at + para.length).trim() : "";
    if (html) out += `<p>${html}</p>`;
    at += para.length;
  }
  return out;
}

const plainText = (status: Status) =>
  (status.text ?? "").replace(/\s*https:\/\/x\.com\/i\/article\/\d+$/, "").trim();

// --- posts -------------------------------------------------------------------

function image(src: string, alt = "", width?: number, height?: number): string {
  const size = width && height ? ` width="${Number(width)}" height="${Number(height)}"` : "";
  return `<img src="${esc(src)}" alt="${esc(alt)}"${size}>`;
}

/** Players can't be shown: a video is its preview picture and a link. */
const video = (src: string | undefined, preview: string) =>
  [preview, link(src, "Video")].filter(Boolean).join("<br>");

function mediaHtml(m: Media): string {
  if (!m.url) return "";
  if (m.type === "photo") return `<p>${image(m.url, m.altText, m.width, m.height)}</p>`;
  if (m.type !== "video" && m.type !== "gif") return "";
  const preview = m.thumbnail_url ? image(m.thumbnail_url, m.altText, m.width, m.height) : "";
  return `<p>${video(m.url, preview)}</p>`;
}

function postHtml(status: Status): string {
  const { text, ranges } = postText(status);
  let out = paragraphs(text, ranges);
  for (const m of status.media?.all ?? []) out += mediaHtml(m);
  if (status.poll) {
    const choices = status.poll.choices.map((c) => `<li>${esc(c.label)}: ${c.percentage}%</li>`);
    out += `<ul>${choices.join("")}</ul>`;
  }
  const { card, quote } = status;
  if (card?.title) {
    const picture = card.image?.url ? `${image(card.image.url)}<br>` : "";
    out += `<p>${picture}${link(card.url, esc(card.title))}</p>`;
  }
  if (quote?.type === "tombstone") {
    out += `<blockquote><p>${link(quote.url, esc(quote.message))}</p></blockquote>`;
  } else if (quote) {
    const who = link(quote.url, `@${esc(quote.author?.screen_name ?? "")}`);
    const { article } = quote;
    const about = article
      ? `<p>${link(quote.url, esc(article.title ?? "Article"))}</p><p>${esc(article.preview_text ?? "")}</p>`
      : "";
    out += `<blockquote><p>${who}</p>${postHtml({ ...quote, quote: undefined })}${about}</blockquote>`;
  }
  return out;
}

// --- articles ----------------------------------------------------------------

const BLOCKS: Record<string, string> = {
  "header-one": "h2",
  "header-two": "h2",
  "header-three": "h3",
  "header-four": "h4",
  blockquote: "blockquote",
  "code-block": "pre",
};
const LISTS: Record<string, string> = {
  "unordered-list-item": "ul",
  "ordered-list-item": "ol",
};

function infoHtml(info: MediaInfo | undefined): string {
  if (info?.original_img_url) {
    return image(info.original_img_url, "", info.original_img_width, info.original_img_height);
  }
  const best = (info?.variants ?? [])
    .filter((v) => v.content_type === "video/mp4")
    .sort((a, b) => (b.bit_rate ?? 0) - (a.bit_rate ?? 0))[0];
  const preview = info?.preview_image?.original_img_url ? infoHtml(info.preview_image) : "";
  return best || preview ? video(best?.url, preview) : "";
}

function articleHtml(article: Article): string {
  const entities = new Map((article.content?.entityMap ?? []).map((e) => [e.key, e.value]));
  const media = new Map((article.media_entities ?? []).map((m) => [m.media_id, m.media_info]));

  const inline = (b: Block) => {
    const ranges: Range[] = [];
    for (const r of b.entityRanges ?? []) {
      const url = entities.get(String(r.key))?.data.url;
      if (url)
        ranges.push({ start: r.offset, end: r.offset + r.length, wrap: (s) => link(url, s) });
    }
    // Names and addresses X links by itself, unless the author linked the same words.
    const auto = [
      ...(b.data?.mentions ?? []).map((m) => ({ ...m, href: profile(m.text) })),
      ...(b.data?.urls ?? []).map((u) => ({
        ...u,
        href: /^https?:\/\//i.test(u.text) ? u.text : `https://${u.text}`,
      })),
    ];
    for (const { fromIndex: start, toIndex: end, href } of auto) {
      if (ranges.some((r) => r.start < end && start < r.end)) continue;
      ranges.push({ start, end, wrap: (s) => link(href, s) });
    }
    for (const r of b.inlineStyleRanges ?? []) {
      const wrap = STYLES[r.style.toLowerCase()];
      if (wrap) ranges.push({ start: r.offset, end: r.offset + r.length, wrap });
    }
    return markUp(b.text, ranges);
  };

  const embed = ({ type, data }: Entity): string => {
    switch (type) {
      case "MEDIA": {
        // Not a <figure>: Defuddle keeps only its picture, not a video's link.
        const items = (data.mediaItems ?? []).map((i) => infoHtml(media.get(i.mediaId)));
        return [...items, esc(data.caption ?? "")]
          .filter(Boolean)
          .map((html) => `<p>${html}</p>`)
          .join("");
      }
      case "MARKDOWN": // Code and tables.
        return Bun.markdown.html(data.markdown ?? "", { noHtmlBlocks: true, noHtmlSpans: true });
      case "TWEET": {
        const url = `https://x.com/i/status/${data.tweetId}`;
        return `<p>${link(url, url)}</p>`;
      }
      case "DIVIDER":
        return "<hr>";
      default:
        return data.url ? `<p>${link(data.url, esc(data.url))}</p>` : "";
    }
  };

  let out = infoHtml(article.cover_media?.media_info);
  if (out) out = `<p>${out}</p>`;
  let list: string | null = null;
  for (const b of article.content?.blocks ?? []) {
    const kind = LISTS[b.type] ?? null;
    if (kind !== list) {
      if (list) out += `</${list}>`;
      if (kind) out += `<${kind}>`;
      list = kind;
    }
    if (kind) {
      out += `<li>${inline(b)}</li>`;
    } else if (b.type === "atomic") {
      for (const r of b.entityRanges ?? []) {
        const entity = entities.get(String(r.key));
        if (entity) out += embed(entity);
      }
    } else if (b.text.trim()) {
      const name = BLOCKS[b.type] ?? "p";
      out += `<${name}>${inline(b)}</${name}>`;
    }
  }
  return list ? `${out}</${list}>` : out;
}

// --- threads -----------------------------------------------------------------

/**
 * The author's own thread around a post, in order. The API's has every post
 * above it as well, so a reply to someone comes with what it answers: only
 * the unbroken run by the post's author counts. Hidden posts are left out.
 */
function ownThread(post: Status, thread: (Status | Tombstone)[] | null | undefined): Status[] {
  const posts = (thread ?? []).filter((p): p is Status => p.type === "status");
  const at = posts.findIndex((p) => p.id === post.id);
  const author = post.author?.screen_name;
  if (at < 0 || !author) return [post];
  let from = at;
  let to = at + 1;
  while (posts[from - 1]?.author?.screen_name === author) from--;
  while (posts[to]?.author?.screen_name === author) to++;
  return posts.slice(from, to);
}

/** A thread reads as one text; an article in it is set apart. */
function threadHtml(posts: Status[]): string {
  return posts
    .map((p, i) => {
      const rule = i > 0 && (p.article || posts[i - 1]!.article) ? "<hr>" : "";
      return rule + postHtml(p) + (p.article ? articleHtml(p.article) : "");
    })
    .join("");
}

// --- adapter -----------------------------------------------------------------

/** Marks the HTML `fetch` builds, so `transform` reads the post from it. */
const THREAD_SCRIPT_ID = "lofu-x-thread";

function threadFrom(doc: SiteDocument): Status[] | null {
  const own = doc.querySelector(`script#${THREAD_SCRIPT_ID}`)?.textContent;
  if (!own) return null;
  try {
    return JSON.parse(own) as Status[];
  } catch {
    return null;
  }
}

/**
 * Posts and articles on X. Pages are a JavaScript app behind a login wall, so
 * they come from FxEmbed's API and are rebuilt here: text with its links,
 * full-size pictures, a quoted post, an article's headings, lists, tables and
 * code. A post in its author's thread comes with the whole thread, others'
 * replies left out.
 *
 * The same goes for posts the extension sends. Its page is read, by Defuddle,
 * when the API doesn't have the post (a private one). X's other pages
 * (profiles, search) are left to Defuddle too.
 */
export const x: SiteAdapter = {
  name: "x",
  hosts: ["x.com", "twitter.com"],
  preferFetch: true,

  async fetch(url, { fetcher }): Promise<FetchResult | null> {
    const id = xPostId(url);
    if (!id) return null;
    const res = await fetcher.fetchText(API + id, { headers: { accept: "application/json" } });
    if (res.status === 429) fetcher.penalize(API);
    let body: {
      code?: number;
      status?: Status | Tombstone | null;
      thread?: (Status | Tombstone)[] | null;
    };
    try {
      body = JSON.parse(res.text);
    } catch {
      throw new Error(`FxEmbed API: HTTP ${res.status}, not JSON`);
    }
    const { status } = body;
    if (status?.type === "tombstone") throw new FetchError(`X: ${status.message}`, true);
    const code = body.code ?? res.status;
    if (code === 401) {
      throw new FetchError("X: private post; save it from your browser with the extension", true);
    }
    if (code === 404) throw new FetchError("X: post not found", true);
    // A rate limit or an outage: retried later.
    if (code !== 200 || !status) throw new Error(`FxEmbed API: HTTP ${code}`);

    const json = JSON.stringify(ownThread(status, body.thread)).replace(/</g, "\\u003c");
    // X's codes for no language: `und`, `zxx`, `qme` and the like.
    const lang = /^[a-z]{2}(-[a-z]+)?$/i.test(status.lang ?? "") ? ` lang="${status.lang}"` : "";
    const html = `<!doctype html><html${lang}><head><meta charset="utf-8"></head><body><script type="application/json" id="${THREAD_SCRIPT_ID}">${json}</script></body></html>`;
    return { kind: "html", html, finalUrl: url.href, bytes: Buffer.byteLength(html) };
  },

  transform(doc, url) {
    const posts = threadFrom(doc);
    if (!posts?.length) return null;
    // A thread goes by its first post, unless the link is to an article further on.
    const status = posts.find((p) => p.article && p.id === xPostId(url)) ?? posts[0]!;
    const { article } = status;
    // Not an <article>: with a link to a post in it, Defuddle takes that for X's own page.
    const main = doc.createElement("main");
    main.innerHTML = threadHtml(posts);
    doc.body.replaceChildren(main);

    const text = plainText(status);
    const quote = status.quote?.type === "status" ? status.quote : null;
    const media = [status, ...(quote ? [quote] : []), ...posts].flatMap((p) => p.media?.all ?? []);
    const cover = article?.cover_media?.media_info;
    const handle = status.author?.screen_name;
    return {
      complete: true,
      meta: {
        title:
          article?.title ||
          titleOf(text) ||
          titleOf(quote ? plainText(quote) : "") ||
          (handle ? `Post by @${handle} on X` : null),
        author: handle ? `@${handle}` : null,
        publishedAt: parseDate(article?.created_at) ?? parseDate(status.created_at),
        excerpt: (article?.preview_text || text).replace(/\s+/g, " ").slice(0, 280) || null,
        coverUrl:
          cover?.original_img_url ??
          cover?.preview_image?.original_img_url ??
          media.map((m) => (m.type === "photo" ? m.url : m.thumbnail_url)).find(Boolean) ??
          status.card?.image?.url,
      },
    };
  },
};
