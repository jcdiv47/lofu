import {
  type Bounds,
  batch,
  cleanup,
  computed,
  effect,
  keymap,
  signal,
  untracked,
  type ViewRef,
} from "nsh";
import {
  formatTerm,
  hasQuery,
  parseCondition,
  parseQuery,
  pending,
} from "../../../packages/shared/src/query";
import type { Bookmark } from "../lib/api";
import { combined, type ListFilter, lift, NO_FILTER } from "../lib/filters";
import {
  applySuggestion,
  filterRows,
  firstRowIsDefault,
  narrowed,
  recent,
  remember,
  type SuggestRow,
  suggestions,
  typing,
  withoutTyping,
} from "../lib/search";
import { bookmarksIn, collections, type Source } from "../lib/store";
import { setToolbarSuggesting } from "../lib/toolbar";
import { SearchSuggestions } from "./SearchSuggestions";

/**
 * The library's search box: what's typed (`query`), what the list shows
 * (`applied`), and the page's filter (`lib/filters.ts`), which the box
 * shares with the toolbar's *Filter*. A search runs as it's typed. On wide
 * windows, while the field has the keyboard, a panel under it offers the
 * recent searches and the filter's toggles, checked while on, and, as a
 * condition is typed, its values (`lib/search.ts`). Whatever narrows (a
 * toggle, a picked value, or a condition typed and finished with a space,
 * `#rust `) leaves the field for the filter, whose chips show it; the field
 * keeps the words. A condition still being typed (`#ru`) waits for its
 * value, and a search is remembered, with its filter, once it's committed
 * (Return, a suggestion, a recent search). Phones have no panel: the same
 * toggles are pills over the keyboard (`pills`).
 */
export function useSearchBox(o: {
  source: () => Source;
  /** Phones: no panel, and every token applies as it's typed. */
  live: boolean;
  initial?: string;
  /** The bookmarks the server found for the applied search, once it has. */
  results: () => Bookmark[] | null;
  /** Opens a collection a suggestion names. */
  onSource?: (s: Source) => void;
  /** Puts the keyboard back in the field. */
  focusField: () => void;
  /** The page's filter, which the box's toggles and finished conditions set. */
  filter: () => ListFilter;
  setFilter: (f: ListFilter) => void;
  /** The Mac's toolbar field: the keys come from it rather than the app's keymap. */
  nativeField: boolean;
}) {
  const query = signal(o.initial ?? "");
  const applied = signal(o.initial ?? "");
  const open = signal(false);
  /** Whether the field has the keyboard (phones: the pills show meanwhile). */
  const focused = signal(false);
  const mode = signal<"suggest" | "narrow">("suggest");
  const active = signal(-1);
  const anchor = signal<ViewRef | Bounds | null>(null);

  /** The search a query asks for, however it's spaced or unfinished. */
  const meaning = (q: string) => {
    const p = parseQuery(q);
    return [p.text, ...p.terms.map(formatTerm)].join(" ");
  };
  /** Runs a search, unless it's the one already run: a space or a lone `#` doesn't ask again. */
  const apply = (q: string) => {
    const next = q.trim();
    if (meaning(next) !== meaning(applied()) || (!next && applied())) applied.set(next);
  };
  /**
   * What the wide window searches for as it's typed: the query, less a
   * condition still being typed (`#ru` would find nothing until it's
   * `#rust`), whose values the panel offers.
   */
  const asTyped = (q: string) => {
    const t = typing(q);
    if (!t || !(parseCondition(t.raw) || pending(t.raw))) return q;
    return q.slice(0, t.start) + q.slice(t.end);
  };

  /**
   * What the counts are of: the source, narrowed by the conditions typed
   * and not yet lifted into the filter (each row counts the filter itself).
   */
  const base = (): Bookmark[] => {
    const q = query();
    const t = mode() === "suggest" ? typing(q) : null;
    const others = t ? q.slice(0, t.start) + q.slice(t.end) : q;
    const words = parseQuery(others).text;
    const found = o.results();
    // Words only the server can match: the results found for them.
    const start =
      words && found && words === parseQuery(applied()).text ? found : bookmarksIn(o.source());
    return narrowed(start, others);
  };
  const sections = computed(() =>
    open()
      ? suggestions({
          query: query(),
          mode: mode(),
          base: base(),
          filter: o.filter(),
          collections: collections().map((c) => ({ id: c.id, name: c.name })),
          recent: recent(),
        })
      : [],
  );
  const rows = () => sections().flatMap((s) => s.rows);

  const show = (m: "suggest" | "narrow") =>
    batch(() => {
      mode.set(m);
      open.set(true);
      untracked(() => {
        const q = query();
        active.set(firstRowIsDefault({ query: q, mode: m }) ? 0 : -1);
      });
    });
  const close = () =>
    batch(() => {
      open.set(false);
      active.set(-1);
    });
  /** Empties the field and the search, the panel closed. */
  const clear = () =>
    batch(() => {
      close();
      query.set("");
      applied.set("");
    });

  /**
   * Moves the finished conditions of `q` (all of them with `done`, as Return
   * finishes the last) into the filter; the field keeps the rest.
   */
  const lifted = (q: string, done = false) => {
    const l = lift(done && q.trim() ? `${q.trimEnd()} ` : q, o.filter());
    if (l.filter !== o.filter()) o.setFilter(l.filter);
    return done ? l.query.trimEnd() : l.query;
  };

  const commit = (q = query()) => {
    let words = q;
    batch(() => {
      words = lifted(q, true);
      if (words !== query().trimEnd()) query.set(words ? `${words} ` : "");
      close();
      apply(words);
    });
    const all = combined(words, o.filter());
    if (hasQuery(all)) remember(all);
  };

  const pick = (row: SuggestRow) => {
    const a = row.action;
    switch (a.kind) {
      case "replace": {
        const next = applySuggestion(query(), a);
        batch(() => {
          query.set(next);
          if (a.commit) commit(next);
          else show("suggest");
        });
        if (!a.commit) o.focusField();
        return;
      }
      case "filter": {
        // A chip, not words: the panel stays open for another.
        batch(() => {
          if (a.strip) {
            const next = withoutTyping(query());
            query.set(next);
            apply(next);
          }
          o.setFilter(a.filter);
          if (!o.live) show(mode());
        });
        if (!o.live) o.focusField();
        return;
      }
      case "query": {
        // A recent search: its words in the field, its conditions the filter.
        const l = lift(`${a.query} `, NO_FILTER);
        batch(() => {
          o.setFilter(l.filter);
          query.set(l.query);
          commit(l.query);
        });
        return;
      }
      case "submit":
        commit();
        return;
      case "source":
        clear();
        o.onSource?.(a.source);
    }
  };

  const onChange = (v: string) =>
    batch(() => {
      // A condition finished with a space becomes a chip (`#rust ` → #rust).
      const next = /\s$/.test(v) && v.length > query().length ? lifted(v) : v;
      query.set(next);
      apply(o.live ? next : asTyped(next));
      if (!o.live) show("suggest");
    });

  const key = (k: "up" | "down" | "enter" | "escape") => {
    if (k === "escape") return close();
    if (k === "enter") {
      const row = open() ? rows()[active()] : undefined;
      return row ? pick(row) : commit();
    }
    const n = rows().length;
    if (!open() || !n) return;
    const i = active();
    active.set(k === "down" ? (i + 1) % n : i <= 0 ? n - 1 : i - 1);
  };

  // Losing the keyboard closes the panel, a moment later: a press on one of
  // its rows takes the keyboard from the field first.
  let blurTimer: ReturnType<typeof setTimeout> | undefined;
  const onFocus = (at?: ViewRef | Bounds) => {
    if (blurTimer) clearTimeout(blurTimer);
    focused.set(true);
    if (at) anchor.set(at);
    if (!o.live && !open()) show("suggest");
  };
  const onBlur = () => {
    if (blurTimer) clearTimeout(blurTimer);
    blurTimer = setTimeout(() => {
      focused.set(false);
      if (mode() === "suggest") close();
    }, 250);
  };
  cleanup(() => blurTimer && clearTimeout(blurTimer));

  /** The filter button (the web's): the filter's toggles, or closes them. */
  const toggleNarrow = (at?: ViewRef | Bounds) => {
    if (at) anchor.set(at);
    if (open() && mode() === "narrow") return close();
    // It narrows the results shown: a search typed but not run is put back.
    batch(() => {
      query.set(applied());
      show("narrow");
    });
  };

  /**
   * Phones: the filter's toggles as pills, over the keyboard while the field
   * has it (the wide window's panel, as the system's search tokens are).
   */
  const pills = computed(() =>
    focused()
      ? filterRows({
          query: query(),
          mode: "suggest",
          base: base(),
          filter: o.filter(),
          collections: [],
          recent: [],
        })
      : [],
  );

  // The arrows move through the rows (Return reaches the field's submit,
  // which is `key("enter")`); the Mac's toolbar field hands them over
  // itself (`setToolbarSuggesting`).
  effect(() => {
    const on = open() && rows().length > 0;
    if (o.nativeField) {
      setToolbarSuggesting(on);
      return;
    }
    if (!on) return;
    const off = keymap.bind(
      {
        up: () => key("up"),
        down: () => key("down"),
      },
      { when: "always", repeat: true },
    );
    cleanup(off);
  });
  cleanup(() => {
    if (o.nativeField) setToolbarSuggesting(false);
  });

  const panel = () => (
    <If when={open() && anchor() && (rows().length > 0 || sections().some((s) => s.help))}>
      <SearchSuggestions
        anchor={() => anchor()}
        sections={sections}
        active={active}
        onActive={(i) => active.set(i)}
        onPick={pick}
        onClose={close}
      />
    </If>
  );

  return {
    query,
    applied,
    open,
    focused,
    pills,
    pick,
    onChange,
    onFocus,
    onBlur,
    key,
    commit,
    clear,
    toggleNarrow,
    setAnchor: (a: ViewRef | Bounds) => anchor.set(a),
    panel,
  };
}
