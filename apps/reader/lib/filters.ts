import {
  type DateSpec,
  dateRange,
  formatTerm,
  parseDate,
  parseQuery,
  type Term,
  tokenize,
} from "../../../packages/shared/src/query";
import type { Bookmark } from "./api";
import { type BookmarkType, highlightCount, type Source, typeTitles } from "./store";

/*
 * What narrows a list of bookmarks, as the Library page's filters do but
 * within the list open (Favorites in All bookmarks, Articles in a
 * collection): the toolbar's (phones: the list menu's) *Filter*, and every
 * condition picked in the search box's panel or typed into it (`#rust`,
 * `type:video`), which leave the field for the filter's chips once
 * they're finished. One filter, wherever it was set, so *Filter* never says
 * *Off* while the search narrows the list. Kept by the page while it's open,
 * not on the device: a list that came back narrowed after a relaunch would
 * look as if bookmarks were missing. A search keeps the filter, and its
 * conditions go to the server's search (`packages/shared/src/query.ts`), so
 * its pages of hits are already narrowed.
 */

export type Toggle = "favorite" | "highlights" | "note" | "notag";

export interface ListFilter {
  /** Each one narrows further (and). */
  toggles: Toggle[];
  /** One kind of page, or any. */
  type: BookmarkType | null;
  /** Tags the bookmarks have, every one (and), as the query writes them (lower case). */
  tags: string[];
  /** When they were saved, as `created:` takes it (`2026`, `2026-11`, `<2026-06-01`), or any time. */
  created: string | null;
}

export const NO_FILTER: ListFilter = { toggles: [], type: null, tags: [], created: null };

export const toggleChoices: { value: Toggle; label: string; symbol: string }[] = [
  { value: "favorite", label: "Favorites", symbol: "star" },
  { value: "highlights", label: "With highlights", symbol: "highlighter" },
  { value: "note", label: "With a note", symbol: "note.text" },
  { value: "notag", label: "Without tags", symbol: "number" },
];

/** The kinds of page, in the Library page's order. */
export const typeChoices: { value: BookmarkType; symbol: string }[] = [
  { value: "article", symbol: "doc.plaintext" },
  { value: "video", symbol: "play.rectangle" },
  { value: "image", symbol: "photo" },
  { value: "audio", symbol: "waveform" },
  { value: "document", symbol: "doc.richtext" },
  { value: "link", symbol: "link" },
];

const passes: Record<Toggle, (b: Bookmark) => boolean> = {
  favorite: (b) => b.favorite,
  highlights: (b) => highlightCount(b.id) > 0,
  note: (b) => !!b.note?.trim(),
  notag: (b) => b.tags.length === 0,
};

/** The toggles a source offers: none that every bookmark of it meets already. */
export const togglesFor = (s: Source) =>
  toggleChoices.filter(
    (c) =>
      !(c.value === "favorite" && s.kind === "favorites") &&
      !(c.value === "highlights" && s.kind === "highlights"),
  );
/** A source of one kind of page has no *Type* to pick. */
export const offersType = (s: Source) => s.kind !== "type";

export const isFiltered = (f: ListFilter) =>
  f.toggles.length > 0 || f.type !== null || f.tags.length > 0 || f.created !== null;

/** Minutes east of UTC: `created:` days are this device's. */
const tz = () => -new Date().getTimezoneOffset();

/** Whether a time falls within a `created:` date (one that doesn't parse leaves everything). */
const within = (created: string): ((createdAt: string) => boolean) => {
  const d = parseDate(created);
  if (!d) return () => true;
  const r = dateRange(d, tz());
  return (createdAt) => {
    const at = Date.parse(createdAt);
    return (r.from === undefined || at >= r.from) && (r.to === undefined || at < r.to);
  };
};

/** Whether a bookmark meets the filter, its date read once for a whole list. */
export const meeting = (f: ListFilter): ((b: Bookmark) => boolean) => {
  const saved = f.created === null ? null : within(f.created);
  return (b) =>
    (f.type === null || b.type === f.type) &&
    f.toggles.every((t) => passes[t](b)) &&
    f.tags.every((t) => b.tags.includes(t)) &&
    (saved === null || saved(b.createdAt));
};
export const meets = (f: ListFilter, b: Bookmark) => meeting(f)(b);

export const applyFilter = (f: ListFilter, list: Bookmark[]) =>
  isFiltered(f) ? list.filter(meeting(f)) : list;

const quoted = (s: string) => (/\s/.test(s) ? `"${s}"` : s);

/** The filter as the server's search understands it, to add to a query. */
export const searchTerms = (f: ListFilter) =>
  [
    ...(f.type ? [`type:${f.type}`] : []),
    ...f.toggles.map((t) => `${t}:true`),
    ...f.tags.map((t) => `#${quoted(t)}`),
    ...(f.created ? [`created:${f.created}`] : []),
  ].join(" ");

export const toggled = (f: ListFilter, t: Toggle): ListFilter => ({
  ...f,
  toggles: f.toggles.includes(t) ? f.toggles.filter((x) => x !== t) : [...f.toggles, t],
});

/** A filter with a tag, or without it if it has it. */
export const toggledTag = (f: ListFilter, tag: string): ListFilter => ({
  ...f,
  tags: f.tags.includes(tag) ? f.tags.filter((x) => x !== tag) : [...f.tags, tag],
});

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

/** A `created:` date as a chip says it: *2026*, *Nov 2026*, *Before Jun 1, 2026*. */
export function createdTitle(created: string): string {
  const d = parseDate(created);
  if (!d) return created;
  const when = d.month
    ? d.day
      ? `${MONTHS[d.month - 1]} ${d.day}, ${d.year}`
      : `${MONTHS[d.month - 1]} ${d.year}`
    : String(d.year);
  return d.op === "<" ? `Before ${when}` : d.op === ">" ? `After ${when}` : `Saved ${when}`;
}

/** What each part of a filter is called, in order: its chips. */
export const filterParts = (f: ListFilter) => [
  ...(f.type ? [{ key: "type", label: typeTitles[f.type] }] : []),
  ...toggleChoices
    .filter((c) => f.toggles.includes(c.value))
    .map((c) => ({ key: c.value as string, label: c.label })),
  ...f.tags.map((t) => ({ key: `tag:${t}`, label: `#${t}` })),
  ...(f.created ? [{ key: "created", label: createdTitle(f.created) }] : []),
];

/** A filter without one of its parts (a chip's ✕). */
export const without = (f: ListFilter, key: string): ListFilter => {
  if (key === "type") return { ...f, type: null };
  if (key === "created") return { ...f, created: null };
  if (key.startsWith("tag:")) return { ...f, tags: f.tags.filter((t) => t !== key.slice(4)) };
  return { ...f, toggles: f.toggles.filter((t) => t !== key) };
};

/**
 * How many of `list` each choice (a toggle, a kind of page, a tag) would
 * leave, within what the rest of the filter leaves: in one pass, as the
 * search box asks for them all at every key.
 */
export function filterCounts(f: ListFilter, list: Bookmark[]) {
  const toggles = new Map<Toggle, number>(toggleChoices.map((c) => [c.value, 0]));
  const types = new Map<BookmarkType, number>();
  const tags = new Map<string, number>();
  const rest = meeting({ ...f, type: null });
  for (const b of list) {
    if (!rest(b)) continue;
    types.set(b.type, (types.get(b.type) ?? 0) + 1);
    if (f.type !== null && b.type !== f.type) continue;
    for (const c of toggleChoices)
      if (passes[c.value](b)) toggles.set(c.value, (toggles.get(c.value) ?? 0) + 1);
    for (const t of b.tags) tags.set(t, (tags.get(t) ?? 0) + 1);
  }
  return { toggles, types, tags };
}

// ---------------------------------------------------------------------------
// The filter and the query: a condition finished in the search box joins the
// filter, and a recent search keeps both as one query.

const dateText = (d: DateSpec) => formatTerm({ kind: "created", date: d, not: false }).slice(8);

/** The filter with a condition of the query in it, or null for one it doesn't hold (`-#x`, `info:`). */
export function withTerm(f: ListFilter, t: Term): ListFilter | null {
  if (t.not) return null;
  switch (t.kind) {
    case "type":
      return { ...f, type: t.type };
    case "favorite":
    case "highlights":
    case "note":
    case "notag":
      return f.toggles.includes(t.kind) ? f : { ...f, toggles: [...f.toggles, t.kind] };
    case "tag":
      return f.tags.includes(t.tag) ? f : { ...f, tags: [...f.tags, t.tag] };
    case "created":
      return { ...f, created: dateText(t.date) };
    default:
      return null;
  }
}

/**
 * Moves the finished conditions the filter holds out of a query into the
 * filter: `rust #homelab type:video` is `rust` and a filter of Videos and
 * #homelab. The token still being typed (no space after it yet) stays.
 */
export function lift(query: string, f: ListFilter): { query: string; filter: ListFilter } {
  const tokens = tokenize(query);
  const open = !/\s$/.test(query) ? tokens.at(-1) : undefined;
  let filter = f;
  const kept: string[] = [];
  for (const tok of tokens) {
    const term = tok === open ? null : (parseQuery(tok.raw).terms[0] ?? null);
    const next = term ? withTerm(filter, term) : null;
    if (next) filter = next;
    else kept.push(tok.raw);
  }
  if (filter === f) return { query, filter };
  const text = kept.join(" ");
  // What's left keeps its trailing space, so the next word starts apart.
  return { query: text && /\s$/.test(query) ? `${text} ` : text, filter };
}

/** A search and its filter as one query, as a recent search keeps it. */
export const combined = (query: string, f: ListFilter) =>
  [query.trim(), searchTerms(f)].filter(Boolean).join(" ");
