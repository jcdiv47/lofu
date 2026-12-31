import type { TouchProps, ViewStyle } from "nsh";
import { cleanup, effect, PanResponder, reduceMotion, Scroll, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { PageList } from "../components/PageList";
import {
  focusRing,
  Icon,
  IconButton,
  type IconName,
  SyncStatus,
  syncStatus,
} from "../components/ui";
import { newCollectionPrompt, showSourceMenu } from "../lib/actions";
import { fonts, glyphColors, look } from "../lib/look";
import { css, curve, motion } from "../lib/motion";
import {
  isCollapsed,
  prefs,
  type Section,
  sortedCollections,
  sortedTags,
  toggleSection,
} from "../lib/prefs";
import {
  type BookmarkType,
  countFor,
  loaded,
  moveCollectionTo,
  offline,
  outbox,
  type Source,
  sameSource,
  sync,
  syncError,
  syncing,
  typeTitles,
} from "../lib/store";

/** The colored glyphs of the filters, on the phone's Home and the desktop's sidebar. */
export const tint = glyphColors;

const types: { type: BookmarkType; icon: IconName; color: string }[] = [
  { type: "article", icon: "article", color: glyphColors.article },
  { type: "video", icon: "video", color: glyphColors.video },
  { type: "image", icon: "image", color: glyphColors.image },
  { type: "audio", icon: "audio", color: glyphColors.audio },
  { type: "document", icon: "document", color: glyphColors.document },
];

/** Favorites, Highlights and the kinds of bookmark there are any of. */
export const filters = () =>
  [
    { source: { kind: "favorites" } as Source, icon: "star" as IconName, color: tint.favorites },
    {
      source: { kind: "highlights" } as Source,
      icon: "highlighter" as IconName,
      color: tint.highlights,
    },
    ...types
      .filter((t) => countFor({ kind: "type", type: t.type }) > 0)
      .map((t) => ({
        source: { kind: "type", type: t.type } as Source,
        icon: t.icon,
        color: t.color,
      })),
  ].map((f) => ({
    ...f,
    label:
      f.source.kind === "type"
        ? typeTitles[f.source.type]
        : f.source.kind[0].toUpperCase() + f.source.kind.slice(1),
  }));

/** A value, or a function of one: a row kept by `Each` reads what may change (a renamed collection). */
export type Live<T> = T | (() => T);
export const read = <T,>(v: Live<T>): T => (typeof v === "function" ? (v as () => T)() : v);

/** A sidebar row's height and the gap under it: where a dragged collection lands. */
const ROW = 31;

/**
 * Where the library can be looked at from, in the desktop's sidebar: All
 * Bookmarks, Unsorted, Favorites and Highlights, then collections and tags
 * under headings that fold their section away when clicked, and the Trash
 * last (phones have `Home`). Settings are in the app menu (⌘,), or behind a
 * gear at the foot where there is none.
 */
export function Sources(props: {
  selected: () => Source | null;
  onSelect: (s: Source) => void;
  /** No app menu to open Settings from (the web, an iPad): a gear does. */
  onSettings?: () => void;
}) {
  // On glass, selection and hover darken what's behind instead of covering it.
  const row = (
    /** Reactive in a recycled row (the tags'), whose kind of source stays the same. */
    of: Live<Source>,
    icon: IconName,
    /** Reactive where it can change in place: a collection renamed. */
    label: Live<string>,
    testID?: string,
    /** A data color (a filter's glyph); else the ink, the accent while selected. */
    color?: Live<string | undefined>,
    /** A collection's row while it can be dragged: its touch handlers and how it's drawn mid-drag. */
    drag?: { handlers: TouchProps; style: () => ViewStyle | undefined },
  ) => {
    const source = () => read(of);
    const kind = source().kind;
    const active = () => {
      const s = props.selected();
      return !!s && sameSource(s, source());
    };
    return (
      <View
        role="button"
        accessibilityLabel={read(label)}
        accessibilityState={{ selected: active() }}
        testID={testID}
        onPress={() => props.onSelect(source())}
        onContextMenu={
          kind === "collection" || kind === "tag"
            ? (e) => {
                // By the time it's gone, a recycled row shows another.
                const target = source();
                void showSourceMenu(target, e.pagePosition, () => {
                  const s = props.selected();
                  if (s && sameSource(s, target)) props.onSelect({ kind: "all" });
                });
              }
            : undefined
        }
        {...(drag?.handlers ?? {})}
        class={`flex-row items-center rounded-lg hover:bg-ink/5 active:bg-ink/9 ${focusRing} ${
          active() ? "bg-ink/8 hover:bg-ink/8" : ""
        }`}
        style={{ height: 30, gap: 7, paddingLeft: 6, paddingRight: 10, ...drag?.style() }}
      >
        {/* The icons' lane: the headings' text starts at its left edge. */}
        <View class="items-center justify-center" style={{ width: 22, height: 20 }}>
          <Icon name={icon} size={17} color={read(color)} />
        </View>
        <Text
          class="flex-1 truncate text-ink"
          style={{ fontSize: 13, fontWeight: active() ? "500" : "400" }}
        >
          {read(label)}
        </Text>
        <Text class="text-ink-faint" style={{ fontSize: 11, fontVariant: ["tabular-nums"] }}>
          {countFor(source()) ? countFor(source()).toLocaleString() : ""}
        </Text>
      </View>
    );
  };

  /**
   * Clicking a section's name folds it away, as Raindrop's sidebar does: a
   * chevron after the name points down while it's open and turns to point
   * at the name when folded. Only the name and its chevron take the hover,
   * so the heading reads as a label with a control, not as one more row. A
   * section that things can be added to has a + at the end of its heading.
   */
  const heading = (
    section: Section,
    label: Live<string>,
    add?: { label: string; testID: string; run: () => void },
  ) => (
    // Room above parts it from the section before; its rows follow close under it.
    <View class="mx-2 flex-row items-center justify-between" style={{ marginTop: 10, height: 26 }}>
      {/* A disclosure: screen readers hear whether it's open (`Button` has no `expanded`). */}
      <View
        role="button"
        accessibilityLabel={isCollapsed(section) ? `Show ${read(label)}` : `Hide ${read(label)}`}
        accessibilityState={{ expanded: !isCollapsed(section) }}
        testID={`section-${section}`}
        onPress={() => toggleSection(section)}
        // Its text in the icons' lane, as the design lines headings up with the rows' icons.
        class={`h-6 min-w-0 shrink flex-row items-center rounded-md hover:bg-ink/5 active:bg-ink/9 ${focusRing}`}
        style={{ paddingLeft: 6, paddingRight: 4, gap: 3 }}
      >
        <Text
          class="shrink truncate text-ink-faint"
          style={{ fontSize: 11, fontWeight: "600", letterSpacing: 0.2 }}
        >
          {read(label)}
        </Text>
        <View
          style={{
            transform: `rotate(${isCollapsed(section) ? 0 : 90}deg)`,
            transitionProperty: "transform",
            transitionDuration: reduceMotion() ? 0 : motion.fast,
            transitionTimingFunction: css(curve.out) as `cubic-bezier(${string})`,
          }}
        >
          <Icon name="chevron" size={10} class="tint-ink-faint" />
        </View>
      </View>
      {add ? (
        <Button
          accessibilityLabel={add.label}
          testID={add.testID}
          onPress={add.run}
          // Its glyph in the counts' lane, in the stamp: the section's one action.
          class={`h-6 w-6 items-center justify-center rounded-md hover:bg-ink/5 active:bg-ink/9 ${focusRing}`}
          style={{ marginRight: 2 }}
        >
          <Icon name="plus" size={12} class="tint-stamp" />
        </Button>
      ) : null}
    </View>
  );

  /**
   * Collections are put in order by dragging them, as in Raindrop: the row
   * follows the pointer, faded, a line in the accent color marks where it will
   * land, and the rest stay put until it's dropped. Only in manual order (the
   * other orders aren't the user's to set); a click still selects.
   */
  const dragging = signal<{ id: string; from: number; dy: number } | null>(null);
  /** Where the dragged row lands, the gap nearest its middle: before the collection at this index (the count: at the end). */
  const slot = () => {
    const d = dragging();
    if (!d) return -1;
    const n = sortedCollections().length;
    return Math.max(0, Math.min(n, Math.round(d.from + 0.5 + d.dy / ROW)));
  };
  const draggable = (id: string, index: () => number) => {
    const handlers = PanResponder.create({
      onMoveShouldSetPanResponder: (_, g) =>
        prefs().collectionSort === "manual" && Math.abs(g.dy) > 4,
      onPanResponderGrant: () => dragging.set({ id, from: index(), dy: 0 }),
      onPanResponderMove: (_, g) => dragging.set({ id, from: index(), dy: g.dy }),
      onPanResponderRelease: () => {
        const to = slot();
        const from = dragging()?.from ?? -1;
        dragging.set(null);
        if (from >= 0 && to >= 0) void moveCollectionTo(id, to > from ? to - 1 : to);
      },
      onPanResponderTerminate: () => dragging.set(null),
    }).panHandlers;
    const style = (): ViewStyle | undefined => {
      const d = dragging();
      if (d?.id !== id) return undefined;
      return {
        transform: `translateY(${d.dy}px)`,
        opacity: 0.6,
        zIndex: 2,
        backgroundColor: `${look().ink}17`,
        cursor: "grabbing",
      };
    };
    return { handlers, style };
  };

  return (
    <View class="flex-1">
      <Scroll testID="sources" class="flex-1" contentClass="pb-4">
        <View class="gap-px px-2">
          {row({ kind: "all" }, "all", "All Bookmarks", "source-all", tint.library)}
          {row({ kind: "unsorted" }, "inbox", "Unsorted", "source-unsorted", tint.trash)}
          <Each of={filters().filter((f) => f.source.kind !== "type")} key={(f) => f.label}>
            {(f) =>
              row(
                f().source,
                f().icon,
                () => f().label,
                `source-${f().label.toLowerCase()}`,
                () => f().color,
              )
            }
          </Each>
        </View>
        {heading("collections", "Collections", {
          label: "New collection",
          testID: "new-collection",
          run: () => void newCollectionPrompt((id) => props.onSelect({ kind: "collection", id })),
        })}
        {/*
          The collections, tags and Trash wait for the library (the snapshot
          on the device, or the first sync): drawn before it, the Trash sat
          under the headings and moved down as they filled.
        */}
        <If when={loaded()}>
          {/* None yet: say so, as the phone's Library page does, not a bare heading. */}
          <If when={!isCollapsed("collections") && !sortedCollections().length}>
            <Text
              class="text-ink-faint"
              style={{ fontSize: 12, paddingLeft: 16, paddingVertical: 4 }}
            >
              No collections yet
            </Text>
          </If>
          <If when={!isCollapsed("collections")}>
            <View class="gap-px px-2" testID="collections">
              <Each of={sortedCollections()} key={(c) => c.id}>
                {(c, i) =>
                  // Kept by id: the name follows a rename in place.
                  row(
                    { kind: "collection", id: c().id },
                    "folder",
                    () => c().name,
                    `collection-${c().id}`,
                    tint.folder,
                    draggable(c().id, i),
                  )
                }
              </Each>
              <If when={slot() >= 0}>
                <View
                  testID="drop-line"
                  class="absolute right-2 left-2 rounded-[1px] bg-stamp"
                  style={{
                    pointerEvents: "none",
                    zIndex: 1,
                    top: slot() * ROW - 1.5,
                    height: 2,
                  }}
                />
              </If>
            </View>
          </If>
          {/* The kinds of page are in the toolbar's Filter menu, not here. */}
          <If when={sortedTags().length}>
            {heading("tags", "Tags")}
            <If when={!isCollapsed("tags")}>
              <View class="px-2">
                <PageList each={sortedTags()} id={(t) => t.name} size={ROW - 1} gap={1}>
                  {(t) =>
                    row(
                      () => ({ kind: "tag", name: t().name }),
                      "hash",
                      () => t().name,
                      undefined,
                      tint.tag,
                    )
                  }
                </PageList>
              </View>
            </If>
          </If>
          {/* The Trash last, apart from the rest. */}
          <View class="gap-px px-2" style={{ paddingTop: 14 }}>
            {row({ kind: "trash" }, "trash", "Trash", "source-trash", tint.trash)}
          </View>
        </If>
      </Scroll>
      <SyncFoot onSettings={props.onSettings} />
    </View>
  );
}

/**
 * The sidebar's foot: empty while sync is fine. Offline, a failed sync or
 * changes waiting to be sent show there, as a pill that tries again (⌘R
 * too); a sync that takes a while shows a faint "Syncing…". When it last
 * synced is in Settings, whose gear is here where no app menu has them.
 */
function SyncFoot(props: { onSettings?: () => void }) {
  const slow = signal(false);
  effect(() => {
    if (!syncing()) {
      slow.set(false);
      return;
    }
    const timer = setTimeout(() => slow.set(true), 3000);
    cleanup(() => clearTimeout(timer));
  });
  const shown = () => offline() || !!syncError() || outbox().length > 0 || slow();
  return (
    <View
      testID="sync-foot"
      // Says how sync goes even while the foot is empty.
      accessibilityLabel={syncStatus()}
      class="flex-row items-center gap-1 px-2.5"
      style={{ minHeight: 12, paddingBottom: 10 }}
    >
      <If when={props.onSettings}>
        <IconButton
          name="settings"
          label="Settings"
          testID="settings"
          onPress={() => props.onSettings?.()}
        />
      </If>
      <If when={shown()}>
        <Button
          accessibilityLabel={`${syncStatus()}. Sync now`}
          testID="sidebar-sync"
          disabled={syncing()}
          onPress={() => void sync()}
          class={`h-7 flex-row items-center gap-1.5 rounded-full bg-ink/6 px-2.5 hover:bg-ink/9 active:opacity-60 ${focusRing}`}
          style={{ flexShrink: 1 }}
        >
          <SyncStatus class="min-w-0 shrink" />
        </Button>
      </If>
    </View>
  );
}

/** The wordmark, as on the extension's card. */
export function Wordmark(props: { size?: number }) {
  void import("../lib/italics");
  return (
    <Text
      class="text-ink"
      style={{
        fontSize: props.size ?? 22,
        fontStyle: "italic",
        fontFamily: fonts.serif,
      }}
    >
      lofu
    </Text>
  );
}
