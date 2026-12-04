import { expect, test } from "nsh/test";
import type { Bookmark } from "./lib/api";
import {
  applyFilter,
  combined,
  createdTitle,
  filterCounts,
  filterParts,
  type ListFilter,
  lift,
  NO_FILTER,
  searchTerms,
  toggled,
  togglesFor,
  without,
} from "./lib/filters";
import { filterRows, recentTitle, suggestions, withoutTyping } from "./lib/search";

const b = (id: string, over: Partial<Bookmark> = {}): Bookmark => ({
  id,
  url: `https://example.com/${id}`,
  title: id,
  excerpt: null,
  note: null,
  coverUrl: null,
  faviconUrl: null,
  domain: "example.com",
  type: "article",
  tags: [],
  collectionId: null,
  favorite: false,
  trashed: false,
  wordCount: 1000,
  contentStatus: "ok",
  contentError: null,
  createdAt: "2026-11-05T10:00:00.000Z",
  updatedAt: "2026-11-05T10:00:00.000Z",
  deletedAt: null,
  seq: 1,
  ...over,
});

const ids = (list: Bookmark[]) => list.map((x) => x.id);

const list = [
  b("plain"),
  b("fav", { favorite: true }),
  b("noted", { note: "  why  ", tags: ["x"] }),
  b("blank-note", { note: "   " }),
  b("video", { type: "video", favorite: true, tags: ["y"] }),
];

test("no filter leaves the list as it is", () => {
  expect(applyFilter(NO_FILTER, list)).toBe(list);
});

test("toggles narrow together", () => {
  const fav = toggled(NO_FILTER, "favorite");
  expect(ids(applyFilter(fav, list))).toEqual(["fav", "video"]);
  expect(ids(applyFilter(toggled(fav, "notag"), list))).toEqual(["fav"]);
  // Toggling again drops it.
  expect(toggled(fav, "favorite")).toEqual(NO_FILTER);
});

test("a note of spaces is no note; a type narrows to one kind of page", () => {
  expect(ids(applyFilter(toggled(NO_FILTER, "note"), list))).toEqual(["noted"]);
  expect(ids(applyFilter({ toggles: [], type: "video", tags: [], created: null }, list))).toEqual([
    "video",
  ]);
  expect(
    ids(applyFilter({ toggles: ["notag"], type: "article", tags: [], created: null }, list)),
  ).toEqual(["plain", "fav", "blank-note"]);
});

test("the search gets the conditions it knows", () => {
  expect(
    searchTerms({ toggles: ["favorite", "notag"], type: "video", tags: [], created: null }),
  ).toBe("type:video favorite:true notag:true");
  expect(searchTerms(NO_FILTER)).toBe("");
});

test("counts are of what the rest of the filter leaves", () => {
  const n = filterCounts({ toggles: ["favorite"], type: null, tags: [], created: null }, list);
  expect(n.toggles.get("favorite")).toBe(2);
  expect(n.toggles.get("notag")).toBe(1);
  expect(n.types.get("video")).toBe(1);
  expect(n.types.get("article")).toBe(1);
  // The type's own counts ignore the type picked.
  const typed = filterCounts({ toggles: [], type: "video", tags: [], created: null }, list);
  expect(typed.types.get("article")).toBe(4);
});

test("chips name the parts in order, and each drops its own", () => {
  const filter: ListFilter = {
    toggles: ["notag", "favorite"],
    type: "video",
    tags: [],
    created: null,
  };
  expect(filterParts(filter).map((p) => p.label)).toEqual(["Videos", "Favorites", "Without tags"]);
  expect(without(filter, "type")).toEqual({
    toggles: ["notag", "favorite"],
    type: null,
    tags: [],
    created: null,
  });
  expect(without(filter, "favorite")).toEqual({
    toggles: ["notag"],
    type: "video",
    tags: [],
    created: null,
  });
});

test("a source doesn't offer what all its bookmarks are", () => {
  const values = (s: Parameters<typeof togglesFor>[0]) => togglesFor(s).map((c) => c.value);
  expect(values({ kind: "favorites" })).not.toContain("favorite");
  expect(values({ kind: "highlights" })).not.toContain("highlights");
  expect(values({ kind: "all" })).toContain("favorite");
});

test("tags and a date narrow too, and go to the search", () => {
  const f: ListFilter = { ...NO_FILTER, tags: ["x"] };
  expect(ids(applyFilter(f, list))).toEqual(["noted"]);
  expect(ids(applyFilter({ ...NO_FILTER, created: "2025" }, list))).toEqual([]);
  expect(applyFilter({ ...NO_FILTER, created: "2026-11" }, list).length).toBe(list.length);
  expect(searchTerms({ ...NO_FILTER, tags: ["x", "two words"], created: "2026" })).toBe(
    '#x #"two words" created:2026',
  );
  expect(
    filterParts({ ...NO_FILTER, tags: ["x"], created: "2026-11" }).map((p) => p.label),
  ).toEqual(["#x", "Saved Nov 2026"]);
  expect(without({ ...NO_FILTER, tags: ["x", "y"] }, "tag:x").tags).toEqual(["y"]);
  expect(createdTitle("<2026-06-01")).toBe("Before Jun 1, 2026");
});

test("finished conditions leave the query for the filter; words and the one being typed stay", () => {
  const l = lift("rust #homelab type:video favorite:true ", NO_FILTER);
  expect(l.query).toBe("rust ");
  expect(l.filter).toEqual({
    toggles: ["favorite"],
    type: "video",
    tags: ["homelab"],
    created: null,
  });
  // Still being typed: `#home` may become `#homelab`.
  expect(lift("rust #home", NO_FILTER)).toEqual({ query: "rust #home", filter: NO_FILTER });
  // Leaving out, and `info:`, stay words; nothing lifted is the same filter.
  const kept = lift("-#x info:go ", NO_FILTER);
  expect(kept.query).toBe("-#x info:go ");
  expect(kept.filter).toBe(NO_FILTER);
  // Twice is once.
  const twice = lift("notag:true notag:true ", NO_FILTER);
  expect(twice.filter.toggles).toEqual(["notag"]);
  expect(twice.query).toBe("");
  expect(combined("rust", l.filter)).toBe("rust type:video favorite:true #homelab");
});

test("the search box's Filter: toggles with what each leaves, checked while on", () => {
  const input = (filter: ListFilter, query = "") => ({
    query,
    mode: "suggest" as const,
    base: list,
    filter,
    collections: [],
    recent: [],
    now: new Date("2026-12-03T12:00:00Z"),
  });
  const rows = filterRows(input(NO_FILTER));
  const row = (key: string, r = rows) => r.find((x) => x.key === key);
  expect(row("favorite")?.detail).toBe("2");
  expect(row("favorite")?.checked).toBe(false);
  expect(row("type:article")?.detail).toBe("4");
  // A tag's `#` is in its name, as everywhere it's written: no `#` icon too.
  expect(row("tag:x")?.label).toBe("#x");
  expect(row("tag:x")?.icon).toBe(undefined);
  // Nothing has highlights: no row that would leave nothing.
  expect(row("highlights")).toBe(undefined);

  // On: checked, no count, and a click turns it off (never twice).
  const fav = row("favorite")!;
  expect(fav.action).toEqual({
    kind: "filter",
    filter: toggled(NO_FILTER, "favorite"),
    strip: false,
  });
  const on = filterRows(input(toggled(NO_FILTER, "favorite")));
  expect(row("favorite", on)?.checked).toBe(true);
  expect(row("favorite", on)?.detail).toBe(undefined);
  expect(row("favorite", on)?.action).toEqual({ kind: "filter", filter: NO_FILTER, strip: false });
  // The others count within it.
  expect(row("type:video", on)?.detail).toBe("1");

  // A kind of page is one at a time: another replaces it.
  const video = filterRows(input({ ...NO_FILTER, type: "video" }));
  expect(row("type:article", video)?.action).toEqual({
    kind: "filter",
    filter: { ...NO_FILTER, type: "article" },
    strip: false,
  });

  // A tag typed after `#` is picked into the filter, the `#x` dropped from the field.
  const typed = suggestions(input(NO_FILTER, "rust #"));
  expect(typed[0]?.title).toBe("Tags");
  expect(typed[0]?.rows[0]?.action).toEqual({
    kind: "filter",
    filter: { ...NO_FILTER, tags: ["x"] },
    strip: true,
  });
  expect(withoutTyping("rust #x")).toBe("rust ");
  expect(withoutTyping("#x")).toBe("");
});

test("a recent search reads as words, not the query's syntax", () => {
  expect(recentTitle("rust type:video #homelab")).toBe("rust · Videos · #homelab");
  expect(recentTitle("notag:true")).toBe("Without tags");
});
