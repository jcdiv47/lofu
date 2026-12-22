/** How a time of day is shown: as the system has it, or on a 12- or 24-hour clock. */
export type TimeFormat = "system" | "12h" | "24h";

/** "3:43 PM" (or "15:43") on `clock`. */
export function timeOfDay(d: Date, clock: TimeFormat = "system"): string {
  if (clock === "system")
    return d.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  const m = String(d.getMinutes()).padStart(2, "0");
  const h = d.getHours();
  if (clock === "24h") return `${String(h).padStart(2, "0")}:${m}`;
  return `${h % 12 || 12}:${m} ${h < 12 ? "AM" : "PM"}`;
}

/** "3:43 PM" today (on `clock`), "Nov 4" this year, "Nov 4, 2024" before. */
export function shortDate(iso: string, now = new Date(), clock: TimeFormat = "system"): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  if (d.toDateString() === now.toDateString()) return timeOfDay(d, clock);
  const sameYear = d.getFullYear() === now.getFullYear();
  return d.toLocaleDateString(undefined, {
    month: "short",
    day: "numeric",
    ...(sameYear ? {} : { year: "numeric" }),
  });
}

/**
 * How long ago, for the wide list's rows: "just now", "12 min ago", "22 h ago"
 * within a day, then the date as `shortDate` gives it ("Dec 5").
 */
export function timeAgo(iso: string, now = new Date()): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  const min = Math.floor((now.getTime() - d.getTime()) / 60_000);
  if (min < 1) return "just now";
  if (min < 60) return `${min} min ago`;
  if (min < 24 * 60) return `${Math.floor(min / 60)} h ago`;
  const sameYear = d.getFullYear() === now.getFullYear();
  return d.toLocaleDateString(undefined, {
    month: "short",
    day: "numeric",
    ...(sameYear ? {} : { year: "numeric" }),
  });
}

/**
 * Time to read at ~230 words a minute (CJK counts as characters, which the
 * server counts as words): "9 min", "1 hr 20 min", and for a book "43 hr".
 */
export function readingTime(words: number | null): string {
  if (!words) return "";
  const min = Math.max(1, Math.round(words / 230));
  if (min < 60) return `${min} min`;
  const h = Math.floor(min / 60);
  const m = min % 60;
  if (h >= 10) return `${Math.round(min / 60).toLocaleString()} hr`;
  return m ? `${h} hr ${m} min` : `${h} hr`;
}

/** Search snippets come with `<mark>` around hits; split them into runs. */
export function markRuns(snippet: string): { text: string; hit: boolean }[] {
  const runs: { text: string; hit: boolean }[] = [];
  const re = /<mark>([\s\S]*?)<\/mark>/g;
  let at = 0;
  for (let m = re.exec(snippet); m; m = re.exec(snippet)) {
    if (m.index > at) runs.push({ text: snippet.slice(at, m.index), hit: false });
    runs.push({ text: m[1] ?? "", hit: true });
    at = m.index + m[0].length;
  }
  if (at < snippet.length) runs.push({ text: snippet.slice(at), hit: false });
  return runs.map((r) => ({ ...r, text: decodeEntities(r.text) }));
}

const entities: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', "#39": "'" };
const decodeEntities = (s: string) => s.replace(/&(amp|lt|gt|quot|#39);/g, (_, e) => entities[e]);

/**
 * Excerpts saved before the server cleaned them can hold Markdown links and
 * escapes (`[\[email protected\]](…)`) and footnote markers (`frequently[^1]`);
 * show their text. Most hold none, and every launch goes over the whole
 * library: they're only looked at for a bracket or a backslash, which each
 * of the Markdown's patterns needs.
 */
export function plainExcerpt(s: string | null): string | null {
  if (!s) return s;
  const text =
    s.includes("[") || s.includes("\\")
      ? s
          .replace(/\[\^[^\]\s]+\]:?/g, "")
          .replace(/!\[(?:\\.|[^\]\\])*]\([^)]*\)/g, " ")
          .replace(/\[((?:\\.|[^\]\\])*)]\([^)]*\)/g, "$1")
          .replace(/\\([\\`*_{}[\]()#+\-.!|<>])/g, "$1")
      : s;
  return (/ {2}|[^\S ]/.test(text) ? text.replace(/\s+/g, " ") : text).trim();
}
