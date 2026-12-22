import {
  effect,
  Keyboard,
  keyboardFrame,
  pixelRatio,
  Scroll,
  type Signal,
  safeArea,
  signal,
  Text,
  untracked,
  View,
} from "nsh";
import { Button } from "nsh/base";
import type { JSX } from "nsh/jsx-runtime";
import { EntryMenu } from "../components/ListControls";
import { nativeScrollEdges, ScrollEdge } from "../components/native";
import { PageList } from "../components/PageList";
import { SearchField } from "../components/SearchField";
import {
  BottomEdge,
  FOOT_H,
  focusRing,
  footBottom,
  Icon,
  type IconName,
  RoundGlassButton,
  SyncCaption,
  TopEdge,
} from "../components/ui";
import {
  type MenuEntry,
  newCollectionPrompt,
  showSourceMenu,
  systemMenu,
  systemMenus,
} from "../lib/actions";
import { feel } from "../lib/haptics";
import { fonts, look } from "../lib/look";
import {
  type CollectionSort,
  isCollapsed,
  prefs,
  type Section,
  setPrefs,
  sortedCollections,
  sortedTags,
  type TagSort,
  toggleSection,
} from "../lib/prefs";
import { countFor, loaded, type Source } from "../lib/store";
import { filters, type Live, read, tint } from "./Sidebar";

/** The top bar's height under the status bar: iOS 26's bar, or room for the app's round buttons. */
const BAR = 54;
const BUTTON = 46;
/** A row's height. */
const ROW = 52;

/**
 * Names a new collection (the system's alert, with its text field) and
 * opens it once it's made. The keyboard goes with the alert: UIKit would
 * otherwise hand it to the search field at the page's foot.
 */
const newCollection = (open: (s: Source) => void) =>
  void newCollectionPrompt((id) => open({ kind: "collection", id })).finally(() =>
    Keyboard.dismiss(),
  );

/**
 * The phone's first page: where the library can be looked at from, in inset
 * groups that fold away, under round glass buttons for settings and a menu,
 * with search and "add" on glass at the bottom (iOS 26's layout). Typing in
 * the search field narrows the page to the collections, filters and tags
 * whose names match, under a row that searches the bookmarks' text instead.
 */
export function Home(props: {
  /** The "…" menu, open or not (the system bar's button opens it on iOS). */
  menu: Signal<boolean>;
  /** iOS: the system bar shows Settings and the menu; elsewhere the page draws them. */
  systemBar: boolean;
  onSelect: (s: Source) => void;
  onSettings: () => void;
  /** Search the bookmarks (their text, on the server) for a query. */
  onSearch: (query: string) => void;
  onAdd: () => void;
  /** Typing in the search field: the bar's buttons give way, as the title does. */
  onSearching?: (on: boolean) => void;
}) {
  const menu = props.menu;
  // iOS: the system's menu (Liquid Glass) from the bar's •••.
  effect(() => {
    if (!systemMenus || !menu()) return;
    // Down at once, not when the menu's done (a second or two after it's
    // gone), so that the next tap opens it again (`Library`'s menu too).
    untracked(() => {
      menu.set(false);
      void systemMenu("", homeMenuEntries()).then((id) => applyHomeChoice(id, props.onSelect));
    });
  });
  const query = signal("");
  const top = () => safeArea().top;
  // The search field rides up with the keyboard; without it, it sits where
  // every page's foot does (`footBottom`).
  const bottom = () =>
    keyboardFrame().height > 0 ? keyboardFrame().height + 10 : footBottom(safeArea().bottom);
  const needle = () => query().trim().toLocaleLowerCase();
  const searching = () => needle().length > 0;
  effect(() => {
    const on = searching();
    untracked(() => props.onSearching?.(on));
  });
  /** × in place of +: the search ends, the keyboard goes. */
  const endSearch = () => {
    query.set("");
    Keyboard.dismiss();
  };
  const matches = (name: string) => name.toLocaleLowerCase().includes(needle());
  const submit = () => {
    const q = query().trim();
    if (!q) return;
    Keyboard.dismiss();
    props.onSearch(q);
  };

  const row = (
    /** Reactive in a recycled row (the tags'), whose kind of source stays the same. */
    of: Live<Source>,
    icon: IconName,
    /** A data color: the glyph's (a collection's own, once it has one). */
    color: Live<string>,
    /** Reactive where it can change in place: a collection renamed. */
    label: Live<string>,
    /** Reactive: rows are kept while the list around them changes (sorting, filtering). */
    last: Live<boolean>,
    testID?: string,
  ) => {
    const source = () => read(of);
    const kind = source().kind;
    const held = kind === "collection" || kind === "tag";
    // A view, not a `Button`: a long press opens the row's menu where it was pressed.
    return (
      <View
        role="button"
        accessibilityLabel={read(label)}
        testID={testID}
        onPress={() => props.onSelect(source())}
        onLongPress={
          held
            ? (e) => {
                feel.lift();
                void showSourceMenu(source(), e.pagePosition);
              }
            : undefined
        }
        onContextMenu={held ? (e) => void showSourceMenu(source(), e.pagePosition) : undefined}
        class={`h-[52px] flex-row items-center gap-3.5 pr-5 pl-4 active:bg-selected ${focusRing}`}
      >
        <Icon name={icon} size={22} color={read(color)} />
        <Text class="flex-1 truncate text-ink" style={{ fontSize: 17 }}>
          {read(label)}
        </Text>
        <Text class="text-ink-faint" style={{ fontSize: 17, fontVariant: ["tabular-nums"] }}>
          {countFor(source()) ? countFor(source()).toLocaleString() : ""}
        </Text>
        <If when={!read(last)}>
          {/* iOS's inset separator, from the label's leading edge. */}
          <View
            class="absolute right-0 bottom-0 bg-rule"
            style={{ left: 52, height: 1 / pixelRatio() }}
          />
        </If>
      </View>
    );
  };

  const group = (children: JSX.Element) => (
    <View class="mx-4 overflow-hidden rounded-[24px] bg-card" style={{ borderCurve: "continuous" }}>
      {children}
    </View>
  );

  /** A section's heading: its name folds it away, `action` sits at the other end. */
  const heading = (section: Section, label: string, action?: JSX.Element) => (
    <View class="flex-row items-center pt-7 pr-4 pb-2.5 pl-5">
      {/* A disclosure: screen readers hear whether it's open (`Button` has no `expanded`). */}
      <View
        role="button"
        accessibilityLabel={isCollapsed(section) ? `Show ${label}` : `Hide ${label}`}
        accessibilityState={{ expanded: !isCollapsed(section) }}
        testID={`section-${section}`}
        onPress={() => toggleSection(section)}
        class={`flex-row items-center rounded-lg active:opacity-60 ${focusRing}`}
      >
        <Text class="text-ink" style={{ fontSize: 17, fontWeight: "600" }}>
          {label}
        </Text>
      </View>
      <View class="flex-1" />
      {action}
    </View>
  );

  /** A heading for search results: it doesn't fold. */
  const label = (text: string) => (
    <Text class="pt-7 pr-4 pb-2.5 pl-5 text-ink" style={{ fontSize: 17, fontWeight: "600" }}>
      {text}
    </Text>
  );

  const libraryHits = () =>
    [
      {
        source: { kind: "all" } as Source,
        icon: "all" as IconName,
        color: tint.library,
        label: "All bookmarks",
      },
      {
        source: { kind: "unsorted" } as Source,
        icon: "inbox" as IconName,
        color: tint.library,
        label: "Unsorted",
      },
      {
        source: { kind: "trash" } as Source,
        icon: "trash" as IconName,
        color: tint.trash,
        label: "Trash",
      },
    ].filter((f) => matches(f.label));
  const filterHits = () => filters().filter((f) => matches(f.label));
  const collectionHits = () => sortedCollections().filter((c) => matches(c.name));
  const tagHits = () => sortedTags().filter((t) => matches(t.name));

  const results = () => (
    <>
      {group(
        <Button
          accessibilityLabel={`Search bookmarks for ${query().trim()}`}
          testID="search-bookmarks"
          onPress={submit}
          class={`h-[52px] flex-row items-center gap-3.5 pr-5 pl-4 active:bg-selected ${focusRing}`}
        >
          <Icon name="search" size={20} class="tint-ink-soft" />
          <Text class="flex-1 truncate text-ink" style={{ fontSize: 17 }}>
            {`Search bookmarks for “${query().trim()}”`}
          </Text>
        </Button>,
      )}
      <If when={libraryHits().length}>
        {label("Library")}
        {group(
          <Each of={libraryHits()} key={(f) => f.label}>
            {(f, i) =>
              row(
                f().source,
                f().icon,
                () => f().color,
                () => f().label,
                () => i() === libraryHits().length - 1,
              )
            }
          </Each>,
        )}
      </If>
      {/* The page's sections stay, narrowed to what matches. */}
      {label("Collections")}
      <If when={collectionHits().length}>
        {group(
          <Each of={collectionHits()} key={(c) => c.id}>
            {(c, i) =>
              row(
                { kind: "collection", id: c().id },
                "folder",
                () => c().color ?? tint.folder,
                () => c().name,
                () => i() === collectionHits().length - 1,
              )
            }
          </Each>,
        )}
      </If>
      {label("Filters")}
      <If when={filterHits().length}>
        {group(
          <Each of={filterHits()} key={(f) => f.label}>
            {(f, i) =>
              row(
                f().source,
                f().icon,
                () => f().color,
                () => f().label,
                () => i() === filterHits().length - 1,
              )
            }
          </Each>,
        )}
      </If>
      <If when={sortedTags().length}>
        {label("Tags")}
        <If when={tagHits().length}>
          {group(
            <PageList each={tagHits()} id={(t) => t.name} size={ROW}>
              {(t, i) =>
                row(
                  () => ({ kind: "tag", name: t().name }),
                  "hash",
                  tint.tag,
                  () => `#${t().name}`,
                  () => i() === tagHits().length - 1,
                )
              }
            </PageList>,
          )}
        </If>
      </If>
    </>
  );

  return (
    <View class="flex-1 bg-paper">
      <Scroll
        testID="sources"
        class="flex-1"
        keyboardDismissMode="on-drag"
        // A tap on a result opens it at once, instead of only hiding the keyboard.
        keyboardShouldPersistTaps="handled"
        // iOS: UIKit insets the page under the bar and its large title (`TopEdge`).
        contentStyle={{
          paddingTop: props.systemBar ? 4 : top() + BAR + 4,
          paddingBottom: bottom() + 96,
        }}
      >
        {/*
          Elsewhere the page draws its title (iOS: the bar's large title).
          Searching, the results take the title's place, as the design has it.
        */}
        <If when={!props.systemBar && !searching()}>
          <View class="px-4 pb-3" style={{ paddingTop: 6 }}>
            <Text
              class="text-ink"
              style={{
                fontFamily: fonts.serif,
                fontSize: 34,
                fontWeight: "700",
                lineHeight: 41,
                letterSpacing: -0.34,
              }}
            >
              Library
            </Text>
          </View>
        </If>

        <If when={!searching()} else={results()}>
          {group(
            <>
              {row({ kind: "all" }, "all", tint.library, "All bookmarks", false, "source-all")}
              {row(
                { kind: "unsorted" },
                "inbox",
                tint.library,
                "Unsorted",
                true,
                "source-unsorted",
              )}
            </>,
          )}

          {/*
            The sections wait for the library (the snapshot on the device, a
            moment after the first frame, or the first sync): drawn before it,
            the Trash and "No collections yet." sat under the headings and
            were pushed off the screen as the collections, filters and tags
            came in. Nothing is under them, so they arrive without moving anything.
          */}
          <If when={loaded()}>
            {heading(
              "collections",
              "Collections",
              <Button
                accessibilityLabel="New collection"
                testID="new-collection"
                onPress={() => newCollection(props.onSelect)}
                class={`h-9 w-9 items-center justify-center rounded-full active:opacity-60 ${focusRing}`}
              >
                <Icon name="plus" size={20} class="tint-ink" />
              </Button>,
            )}
            <If when={!isCollapsed("collections")}>
              <If
                when={sortedCollections().length}
                else={
                  <Text class="px-5 text-ink-faint" style={{ fontSize: 15 }}>
                    No collections yet.
                  </Text>
                }
              >
                {group(
                  <Each of={sortedCollections()} key={(c) => c.id}>
                    {(c, i) =>
                      // Kept by id: a rename or a new color shows in place.
                      row(
                        { kind: "collection", id: c().id },
                        "folder",
                        () => c().color ?? tint.folder,
                        () => c().name,
                        () => i() === sortedCollections().length - 1,
                      )
                    }
                  </Each>,
                )}
              </If>
            </If>

            {heading("filters", "Filters")}
            <If when={!isCollapsed("filters")}>
              {group(
                <Each of={filters()} key={(f) => f.label}>
                  {(f, i) =>
                    row(
                      f().source,
                      f().icon,
                      () => f().color,
                      () => f().label,
                      () => i() === filters().length - 1,
                      `source-${f().label.toLowerCase()}`,
                    )
                  }
                </Each>,
              )}
            </If>

            <If when={sortedTags().length}>
              {heading("tags", "Tags")}
              <If when={!isCollapsed("tags")}>
                {group(
                  <PageList each={sortedTags()} id={(t) => t.name} size={ROW}>
                    {(t, i) =>
                      row(
                        () => ({ kind: "tag", name: t().name }),
                        "hash",
                        tint.tag,
                        () => t().name,
                        () => i() === sortedTags().length - 1,
                      )
                    }
                  </PageList>,
                )}
              </If>
            </If>

            {/* The Trash, last: deleted bookmarks wait there until they're deleted again. */}
            <View class="pt-7">
              {group(row({ kind: "trash" }, "trash", tint.trash, "Trash", true, "source-trash"))}
            </View>
            {/* When it last synced, or what keeps it from syncing. */}
            <View class="items-center pt-4">
              <SyncCaption />
            </View>
          </If>
        </If>
      </Scroll>

      {/* iOS: hands UIKit the scroll view, which folds the large title into the bar. */}
      <TopEdge largeTitle={props.systemBar} soft layout={props.systemBar ? "home" : undefined} />

      {/* Round glass buttons over the scroll edge, where there is no system bar to hold them. */}
      <If when={!props.systemBar && !searching()}>
        <View
          class="absolute right-0 left-0 flex-row justify-between px-4"
          style={{ top: top() + 6, pointerEvents: "box-none" }}
        >
          <RoundGlassButton
            name="settings"
            label="Settings"
            testID="settings"
            diameter={BUTTON}
            size={22}
            color={look().stamp}
            onPress={props.onSettings}
          />
          {/* The menu opens from its trigger: a sheet on phones, a popup under it in a wide browser. */}
          <EntryMenu
            testID="home-menu-panel"
            entries={homeMenuEntries}
            onPick={(id) => applyHomeChoice(id, props.onSelect)}
            trigger={
              <RoundGlassButton
                name="more"
                label="More"
                testID="home-menu"
                diameter={BUTTON}
                size={22}
                color={look().stamp}
              />
            }
          />
        </View>
      </If>

      {/* Search and add, on glass at the bottom, in reach of the thumb. */}
      {/* The bottom scroll edge: the rows blur out under the glass. */}
      <BottomEdge height={bottom() + FOOT_H + 24} />
      <View
        class="absolute right-0 left-0 flex-row items-center gap-3"
        style={{ bottom: bottom(), paddingHorizontal: 26, pointerEvents: "box-none" }}
      >
        {nativeScrollEdges && <ScrollEdge edge="bottom" />}
        <View class="flex-1">
          <SearchField
            value={query}
            onChange={(v) => query.set(v)}
            onSubmit={submit}
            placeholder="Search"
            height={48}
            testID="home-search"
          />
        </View>
        <If
          when={searching()}
          else={
            <RoundGlassButton
              name="plus"
              label="Add bookmark"
              testID="add"
              diameter={48}
              size={24}
              color={look().stamp}
              onPress={props.onAdd}
            />
          }
        >
          <RoundGlassButton
            name="close"
            label="End search"
            testID="end-search"
            diameter={48}
            size={20}
            color={look().ink}
            onPress={endSearch}
          />
        </If>
      </View>
    </View>
  );
}

const collectionSorts: [CollectionSort, string][] = [
  ["manual", "Manual"],
  ["name", "By name"],
  ["count", "By count"],
];
const tagSorts: [TagSort, string][] = [
  ["count", "By count"],
  ["name", "By name"],
];
const allSections: Section[] = ["collections", "filters", "tags"];

/**
 * The "…" menu: New Collection, fold or unfold every section, and the sorts
 * as submenus, the current one checked and named under them. The system's
 * menu draws it on iOS (`UIMenu`), nsh's `Menu` elsewhere (`EntryMenu`).
 */
function homeMenuEntries(): MenuEntry[] {
  const sortEntries = (prefix: string, sorts: [string, string][], now: string): MenuEntry[] =>
    sorts.map(([v, title]) => ({ id: `${prefix}:${v}`, title, checked: v === now }));
  const label = (sorts: [string, string][], now: string) => sorts.find(([v]) => v === now)?.[1];
  return [
    { id: "new", title: "New Collection", symbol: "folder.badge.plus" },
    { separator: true },
    { id: "fold", title: "Fold All Sections", symbol: "chevron.up" },
    { id: "unfold", title: "Unfold All Sections", symbol: "chevron.down" },
    { separator: true },
    {
      title: "Sort Collections",
      subtitle: label(collectionSorts, prefs().collectionSort),
      symbol: "folder",
      children: sortEntries("collections", collectionSorts, prefs().collectionSort),
    },
    {
      title: "Sort Tags",
      subtitle: label(tagSorts, prefs().tagSort),
      symbol: "number",
      children: sortEntries("tags", tagSorts, prefs().tagSort),
    },
  ];
}

/** Does what was picked from the "…" menu (an entry's id), if anything; `open` shows a new collection. */
function applyHomeChoice(id: string | null, open: (s: Source) => void) {
  if (id === "new") newCollection(open);
  else if (id === "fold") setPrefs({ collapsed: allSections });
  else if (id === "unfold") setPrefs({ collapsed: [] });
  else if (id?.startsWith("collections:"))
    setPrefs({ collectionSort: id.slice(12) as CollectionSort });
  else if (id?.startsWith("tags:")) setPrefs({ tagSort: id.slice(5) as TagSort });
}
