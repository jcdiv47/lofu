import type { SiteAdapter } from "./types.ts";

const VIDEO_ID = /^[\w-]{11}$/;
const PATH_ID = /^\/(?:shorts|live|embed|v)\/([\w-]{11})(?:[/?#]|$)/;

/** The video a YouTube URL plays, or null for channels, playlists and the like. */
export function youtubeVideoId(url: URL): string | null {
  const host = url.hostname.toLowerCase();
  if (host === "youtu.be") {
    const id = url.pathname.split("/")[1] ?? "";
    return VIDEO_ID.test(id) ? id : null;
  }
  if (url.pathname === "/watch") {
    const id = url.searchParams.get("v") ?? "";
    return VIDEO_ID.test(id) ? id : null;
  }
  return url.pathname.match(PATH_ID)?.[1] ?? null;
}

/**
 * YouTube is a single-page app: moving from one page to a video doesn't
 * update `<head>`, so a tab the extension captures after clicking into a
 * video from the home page carries the home page's `og:image` (the YouTube
 * logo card), or the previous video's thumbnail. The cover is taken from the
 * URL's video id instead, keeping the page's own image only when it is this
 * video's (it is often the larger `maxresdefault`, which not every video has;
 * `hqdefault` always exists).
 */
export const youtube: SiteAdapter = {
  name: "youtube",
  hosts: ["youtube.com", "youtu.be"],

  transform(doc, url) {
    const id = youtubeVideoId(url);
    if (!id) return null;
    const og = doc.querySelector('meta[property="og:image"]')?.getAttribute("content") ?? "";
    if (og.includes(`/${id}/`)) return {};
    return { meta: { coverUrl: `https://i.ytimg.com/vi/${id}/hqdefault.jpg` } };
  },
};
