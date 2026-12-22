import { Storage, signal } from "nsh";
import {
  formatTerm,
  type Matchable,
  matchesTerm,
  parseQuery,
  pending,
  type Token,
  tokenize,
} from "../../../packages/shared/src/query";
import type { IconName } from "../components/ui";
import type { Bookmark } from "./api";
import {
  applyFilter,
  filterCounts,
  filterParts,
  type ListFilter,
  lift,
  NO_FILTER,
  type Toggle,
  toggleChoices,
  toggled,
  toggledTag,
} from "./filters";
import { shortDate } from "./format";
import { glyphColors } from "./look";
import { timeFormat } from "./prefs";
import { type BookmarkType, highlightCount, type Source, typeTitles } from "./store";

/*
 * The search box's suggestions: with nothing typed, the recent searches and
 * *Filter*, toggles of what narrows the list (with how many each would
 * leave, checked while on); while a condition is typed (`#`, `type:`,
 * `created:`), its values, which join the filter too; while a word is, a
 * row that searches for it and the collections and tags it names. The
 * language itself is packages/shared/src/query.ts, which the server
 * understands too.
 */

/** Minutes east of UTC, for the server's `created:` days. */
export const tzOffset = () => -new Date().getTimezoneOffset();

export const asMatchable = (b: Bookmark): Matchable => ({
  url: b.url,
  title: b.title,
  excerpt: b.excerpt,
  note: b.note,
  type: b.type,
  tags: b.tags,
  favorite: b.favorite,
  created: Date.parse(b.createdAt),
  highlights: highlightCount(b.id),
});

/** The bookmarks of `list` that meet every condition of `q` (its words aside). */
export function narrowed(list: Bookmark[], q: string): Bookmark[] {
  const { terms } = parseQuery(q);
  if (!terms.length) return list;
  const tz = tzOffset();
  return list.filter((b) => {
    const m = asMatchable(b);
    return terms.every((t) => matchesTerm(m, t, tz));
  });
}

// ---------------------------------------------------------------------------
// Recent searches, kept on the device, the newest first.

export interface Recent {
  query: string;
  /** Milliseconds since 1970. */
  at: number;
}

const RECENT_KEY = "search.recent.v1";
const RECENT_MAX = 10;
export const recent = signal<Recent[]>([]);

void Storage.getItem(RECENT_KEY)
  .then((raw) => {
    if (!raw) return;
    const list = JSON.parse(raw) as Recent[];
    if (Array.isArray(list)) recent.set(list.filter((r) => typeof r?.query === "string"));
  })
  .catch(() => {});

/** Puts a search at the top of the recent ones. */
export function remember(query: string, now = Date.now()) {
  const q = query.trim();
  if (!q) return;
  const next = [{ query: q, at: now }, ...recent().filter((r) => r.query !== q)].slice(
    0,
    RECENT_MAX,
  );
  recent.set(next);
  void Storage.setItem(RECENT_KEY, JSON.stringify(next)).catch(() => {});
}

// ---------------------------------------------------------------------------
// The suggestions.

export type SuggestAction =
  /** Replaces the token being typed (or follows the query); `commit` searches. */
  | { kind: "replace"; text: string; commit: boolean }
  /**
   * Narrows by this filter instead (`lib/filters.ts`): a chip, not words in
   * the field. `strip` drops the token being typed (`#ru` once #rust is
   * picked). The panel stays open, for another.
   */
  | { kind: "filter"; filter: ListFilter; strip: boolean }
  /** Searches for this query (a recent one: its conditions go to the filter). */
  | { kind: "query"; query: string }
  /** Searches for what's typed. */
  | { kind: "submit" }
  /** Opens a collection. */
  | { kind: "source"; source: Source };

export interface SuggestRow {
  key: string;
  /** None for a tag: its `#` is in the label, as everywhere else it's written. */
  icon?: IconName;
  /** The icon's own color (Notes yellow, Highlights purple), else the text's. */
  tint?: string;
  label: string;
  /** On the right: a count, a time, where it is. */
  detail?: string;
  /** A row that runs with Return (`Search "…"`), drawn with ↵. */
  enter?: boolean;
  /** A filter row that's on: checked, and a click turns it off. */
  checked?: boolean;
  action: SuggestAction;
}

export interface SuggestSection {
  title?: string;
  /** A paragraph under the title (the date's format). */
  help?: string;
  rows: SuggestRow[];
}

export interface SuggestInput {
  /** The field's text. */
  query: string;
  /** `narrow`: the filter button's list (the web's), of what narrows the results shown. */
  mode: "suggest" | "narrow";
  /** The bookmarks the counts are of: the source's, or what the words found. */
  base: Bookmark[];
  /** What narrows the list now. */
  filter: ListFilter;
  collections: { id: string; name: string }[];
  recent: Recent[];
  now?: Date;
}

export const NOTE_TINT = glyphColors.note;
export const HIGHLIGHT_TINT = glyphColors.highlight;

export const TYPE_ICONS: Record<BookmarkType, IconName> = {
  link: "link",
  article: "article",
  video: "video",
  image: "image",
  audio: "audio",
  document: "document",
};

const TOGGLE_ICONS: Record<Toggle, { icon: IconName; tint?: string }> = {
  favorite: { icon: "star" },
  highlights: { icon: "highlighter", tint: HIGHLIGHT_TINT },
  note: { icon: "note", tint: NOTE_TINT },
  notag: { icon: "hash" },
};

/** The token being typed: the last, unless a space follows it. */
export function typing(query: string): Token | null {
  if (!query || /\s$/.test(query)) return null;
  return tokenize(query).at(-1) ?? null;
}

/** The query once a suggestion's text is put in; a committed one ends with a space. */
export function applySuggestion(
  query: string,
  action: Extract<SuggestAction, { kind: "replace" }>,
): string {
  const t = typing(query);
  const tail = action.commit ? " " : "";
  if (t) return `${query.slice(0, t.start)}${action.text}${tail}${query.slice(t.end)}`;
  const lead = query.trim() ? `${query.trimEnd()} ` : "";
  return `${lead}${action.text}${tail}`;
}

/** The query without the token being typed (a picked value replaces it as a chip). */
export function withoutTyping(query: string): string {
  const t = typing(query);
  if (!t) return query;
  const rest = `${query.slice(0, t.start)}${query.slice(t.end)}`.trimEnd();
  return rest ? `${rest} ` : "";
}

const tagCounts = (list: Bookmark[]) => {
  const c = new Map<string, number>();
  for (const b of list) for (const t of b.tags) c.set(t, (c.get(t) ?? 0) + 1);
  return c;
};

const monthKey = (b: Bookmark) => {
  const d = new Date(b.createdAt);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}`;
};

const monthTitle = (key: string) => {
  const [y, m] = key.split("-").map(Number);
  return new Date(y!, m! - 1, 1).toLocaleDateString(undefined, { month: "long", year: "numeric" });
};

/**
 * A recent search as words: what was typed, then its conditions by name
 * (`rust · Videos · #homelab`), rather than the query's syntax.
 */
export function recentTitle(query: string): string {
  const { query: words, filter } = lift(`${query} `, NO_FILTER);
  return [words.trim(), ...filterParts(filter).map((p) => p.label)].filter(Boolean).join(" · ");
}

const recentRows = (list: Recent[], now: Date): SuggestRow[] =>
  list.map((r) => ({
    key: `recent:${r.query}`,
    icon: "clock",
    label: recentTitle(r.query),
    detail: shortDate(new Date(r.at).toISOString(), now, timeFormat()),
    action: { kind: "query", query: r.query },
  }));

/** The recent searches the empty box offers. */
const RECENT_SHOWN = 3;
/** The kinds of page *Filter* offers, the most common first (and the one picked). */
const TYPES_SHOWN = 3;
/** The tags *Filter* offers, the most used first (and the ones picked). */
const TAGS_SHOWN = 5;

type Counts = ReturnType<typeof filterCounts>;

/** A row that turns a filter on (with how many it'd leave) or, checked, off. */
function filterRow(
  /** How many bookmarks are left with it on. */
  count: number,
  o: {
    key: string;
    icon?: IconName;
    tint?: string;
    label: string;
    on: boolean;
    /** The filter with it on, and with it off. */
    with: ListFilter;
    without: ListFilter;
    strip?: boolean;
  },
): SuggestRow & { count: number } {
  return {
    key: o.key,
    icon: o.icon,
    tint: o.tint,
    label: o.label,
    checked: o.on,
    count,
    ...(o.on ? {} : { detail: count.toLocaleString() }),
    action: { kind: "filter", filter: o.on ? o.without : o.with, strip: o.strip ?? false },
  };
}

const typeRow = (input: SuggestInput, counts: Counts, t: BookmarkType, strip = false) => {
  const f = input.filter;
  return filterRow(counts.types.get(t) ?? 0, {
    key: `type:${t}`,
    icon: TYPE_ICONS[t],
    label: typeTitles[t] ?? t,
    on: f.type === t,
    with: { ...f, type: t },
    without: { ...f, type: null },
    strip,
  });
};

const tagRow = (input: SuggestInput, counts: Counts, t: string, strip = false) => {
  const f = input.filter;
  const on = f.tags.includes(t);
  return filterRow(counts.tags.get(t) ?? 0, {
    key: `tag:${t}`,
    label: `#${t}`,
    on,
    with: on ? f : toggledTag(f, t),
    without: on ? toggledTag(f, t) : f,
    strip,
  });
};

/**
 * *Filter*: what a library is most often narrowed by, each a toggle with how
 * many it would leave (checked while it's on, a click turns it off): the
 * commonest kinds of page, favorites, highlights, notes, untagged, this
 * year, then the most used tags. The same filter as the toolbar's *Filter*,
 * whose chips show what's on. Also what phones show as pills over the
 * keyboard. Rows that would leave nothing are left out, unless they're on.
 */
export function filterRows(input: SuggestInput, now = input.now ?? new Date()): SuggestRow[] {
  const { base, filter: f } = input;
  const counts = filterCounts(f, base);
  const types = new Map<BookmarkType, number>();
  for (const b of base) types.set(b.type, (types.get(b.type) ?? 0) + 1);
  const shownTypes = [...types.entries()]
    .sort((a, b) => b[1] - a[1])
    .slice(0, TYPES_SHOWN)
    .map(([t]) => t);
  if (f.type && !shownTypes.includes(f.type)) shownTypes.push(f.type);
  const year = String(now.getFullYear());
  const yearOn = f.created === year;
  const tags = [...tagCounts(base).entries()]
    .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
    .slice(0, TAGS_SHOWN)
    .map(([t]) => t);
  for (const t of f.tags) if (!tags.includes(t)) tags.push(t);
  const rows = [
    ...shownTypes.map((t) => typeRow(input, counts, t)),
    ...toggleChoices.map((c) => {
      const on = f.toggles.includes(c.value);
      return filterRow(counts.toggles.get(c.value) ?? 0, {
        key: c.value,
        ...TOGGLE_ICONS[c.value],
        label: c.label,
        on,
        with: on ? f : toggled(f, c.value),
        without: on ? toggled(f, c.value) : f,
      });
    }),
    filterRow(applyFilter({ ...f, created: year }, base).length, {
      key: "created",
      icon: "calendar",
      label: "Saved this year",
      on: yearOn,
      with: { ...f, created: year },
      without: { ...f, created: null },
    }),
    ...tags.map((t) => tagRow(input, counts, t)),
  ];
  return rows.filter((r) => r.checked || r.count > 0).map(({ count: _, ...r }) => r);
}

/** `info:` and `link:` for the words typed (the web's filter button). */
function wordRows(input: SuggestInput): SuggestRow[] {
  const { text: words, terms } = parseQuery(input.query);
  if (!words) return [];
  const rest = terms.map(formatTerm).join(" ");
  return (["info", "link"] as const).map((kind) => {
    const term = { kind, text: words, not: false } as const;
    const count = input.base.filter((b) => matchesTerm(asMatchable(b), term)).length;
    return {
      key: kind,
      icon: kind,
      label: kind === "info" ? "Only in title/description" : "Only in URL",
      detail: count.toLocaleString(),
      action: { kind: "query", query: `${rest ? `${rest} ` : ""}${kind}:${quoted(words)}` },
    };
  });
}

const quoted = (s: string) => (/\s/.test(s) ? `"${s}"` : s);

/** What the panel under the search box shows. */
export function suggestions(input: SuggestInput): SuggestSection[] {
  const now = input.now ?? new Date();
  const tok = typing(input.query);
  const filter = (): SuggestSection => ({ title: "Filter", rows: filterRows(input, now) });
  if (input.mode === "narrow") {
    const words = wordRows(input);
    return words.length ? [filter(), { title: "Match the words", rows: words }] : [filter()];
  }
  if (!tok) {
    // The empty box: recent searches, then the filter.
    const recent =
      !input.query.trim() && input.recent.length
        ? [{ title: "Recent", rows: recentRows(input.recent.slice(0, RECENT_SHOWN), now) }]
        : [];
    return [...recent, filter()];
  }

  const raw = tok.raw;
  const neg = raw.startsWith("-") && raw.length > 1;
  const body = neg ? raw.slice(1) : raw;
  const lower = body.toLowerCase();
  const matchingRecent = recentRows(
    input.recent.filter((r) => r.query.toLowerCase().includes(raw.toLowerCase())).slice(0, 5),
    now,
  );
  const withRecent = (s: SuggestSection): SuggestSection[] =>
    matchingRecent.length ? [s, { title: "Recent", rows: matchingRecent }] : [s];

  if (body.startsWith("#")) {
    const needle = body.slice(1).replace(/^"/, "").replace(/"$/, "").toLowerCase();
    const matching = [...tagCounts(input.base).entries()]
      .filter(([t]) => t.includes(needle))
      .sort(
        (a, b) =>
          Number(b[0].startsWith(needle)) - Number(a[0].startsWith(needle)) ||
          b[1] - a[1] ||
          a[0].localeCompare(b[0]),
      )
      .slice(0, 50);
    const left = neg ? null : filterCounts(input.filter, input.base);
    // `-#tag` leaves a tag out: the filter only holds tags that are in, so it stays words.
    const rows = matching.map(
      ([t, n]): SuggestRow =>
        !left
          ? {
              key: `tag:${t}`,
              label: `Without #${t}`,
              detail: String(n),
              action: { kind: "replace", text: `-#${quoted(t)}`, commit: true },
            }
          : tagRow(input, left, t, true),
    );
    return withRecent({ title: "Tags", rows });
  }

  if (lower.startsWith("type:")) {
    const value = lower.slice(5);
    const counts = new Map<BookmarkType, number>();
    for (const b of input.base) counts.set(b.type, (counts.get(b.type) ?? 0) + 1);
    const left = filterCounts(input.filter, input.base);
    const rows = [...counts.entries()]
      .filter(([t]) => t.startsWith(value) || typeTitles[t].toLowerCase().startsWith(value))
      .sort((a, b) => b[1] - a[1])
      .map(
        ([t, n]): SuggestRow =>
          neg
            ? {
                key: `type:${t}`,
                icon: TYPE_ICONS[t],
                label: `Not ${typeTitles[t]}`,
                detail: String(n),
                action: { kind: "replace", text: `-type:${t}`, commit: true },
              }
            : typeRow(input, left, t, true),
      );
    return withRecent({ title: "Kind of page", rows });
  }

  if (lower.startsWith("created:")) {
    const value = body.slice(8);
    const op = /^[<>]/.test(value) ? value.charAt(0) : "";
    const typed = value.slice(op.length);
    const counts = new Map<string, number>();
    for (const b of input.base) counts.set(monthKey(b), (counts.get(monthKey(b)) ?? 0) + 1);
    const rows = [...counts.entries()]
      .filter(([m]) => m.startsWith(typed))
      .sort((a, b) => (a[0] < b[0] ? 1 : -1))
      .map(([m, n]): SuggestRow => {
        const date = `${op}${m}`;
        return neg
          ? {
              key: `created:${m}`,
              icon: "calendar",
              label: monthTitle(m),
              detail: String(n),
              action: { kind: "replace", text: `-created:${date}`, commit: true },
            }
          : {
              key: `created:${m}`,
              icon: "calendar",
              label: monthTitle(m),
              detail: String(n),
              checked: input.filter.created === date,
              action: {
                kind: "filter",
                filter: { ...input.filter, created: date },
                strip: true,
              },
            };
      });
    return [
      {
        help: "Search for a specific date in the format YYYY-MM-DD, a month (YYYY-MM) or a year (YYYY). Put < or > in front of a date to find what was saved before or after it.",
        rows,
      },
    ];
  }

  // `info:`, `link:` and the like take any words: nothing to pick from.
  if (pending(raw)) return withRecent({ rows: [] });

  // A word (or a finished condition): search for it, or for what it names.
  const word = lower.replace(/^"|"$/g, "");
  const search: SuggestRow = {
    key: "submit",
    icon: "search",
    label: `Search "${input.query.trim()}"`,
    enter: true,
    action: { kind: "submit" },
  };
  const isWord = !parseQuery(raw).terms.length && word.length > 0;
  const collections: SuggestRow[] = isWord
    ? input.collections
        .filter((c) => c.name.toLowerCase().includes(word))
        .slice(0, 5)
        .map((c) => ({
          key: `collection:${c.id}`,
          icon: "folder",
          label: c.name,
          detail: "My Collections",
          action: { kind: "source", source: { kind: "collection", id: c.id } },
        }))
    : [];
  const named =
    isWord && !neg
      ? [...tagCounts(input.base).entries()]
          .filter(([t]) => t.includes(word))
          .sort((a, b) => b[1] - a[1])
          .slice(0, 5)
      : [];
  const left = named.length ? filterCounts(input.filter, input.base) : null;
  const tags = left ? named.map(([t]) => tagRow(input, left, t, true)) : [];
  return [
    { rows: [search] },
    ...(collections.length || tags.length ? [{ rows: [...collections, ...tags] }] : []),
  ];
}

/** Whether Return picks the first row (typing a condition's value or a word) rather than searching. */
export const firstRowIsDefault = (input: Pick<SuggestInput, "query" | "mode">) =>
  input.mode === "suggest" && typing(input.query) !== null;
