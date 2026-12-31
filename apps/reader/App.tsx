import { Sidebar } from "lofu/native";
import {
  batch,
  cleanup,
  computed,
  effect,
  type JSX,
  lifecycle,
  mount,
  platform,
  Scroll,
  type Signal,
  signal,
  Text,
  untracked,
  View,
  type ViewStyle,
  windowSize,
} from "nsh";
import { createNavStack, Dialog, NavPage, NavStack } from "nsh/base";
import { isAvailable, Menu, titleBar, Window } from "nsh/desktop";
import { AddBookmark } from "./components/AddBookmark";
import { EditBookmark } from "./components/EditBookmark";
import { later } from "./components/Later";
import { PromptHost, prompting } from "./components/Prompt";
import { PhoneSheet } from "./components/Sheet";
import { GlassTint, RoundGlassButton } from "./components/ui";
import {
  deleteBookmark,
  editBookmark,
  focusSearch,
  newCollectionPrompt,
  openBookmark,
  openInBrowser,
  openOriginal,
  setBrowser,
  setEditor,
  setReader,
  shareBookmark,
  showBookmarkMenu,
  toggleFavorite,
} from "./lib/actions";
import { incomingShare, listenForShares } from "./lib/android";
import type { Bookmark } from "./lib/api";
import { loadSettings, shareLogin } from "./lib/api";
import { fonts, glass, hasGlass, look } from "./lib/look";
import { prefs, setPrefs } from "./lib/prefs";
import { screen } from "./lib/session";
import {
  bookmark as current,
  loaded,
  reset,
  type Source,
  sourceTitle,
  start,
  sync,
} from "./lib/store";
import { SWIPE_STACK, useSwipeBack } from "./lib/swipe";
import { contentLeft, nativeToolbar, toolbarBlocked, toolbarLead } from "./lib/toolbar";
import { Browser } from "./screens/Browser";
import { Home } from "./screens/Home";
import { Library } from "./screens/Library";
import {
  Connect,
  PhoneSettings,
  SettingsPanes,
  type SettingsTab,
  tabTitle,
} from "./screens/Settings";
import { Sources } from "./screens/Sidebar";

/** The article: with the editor it's drawn in, much the largest screen. */
const { Later: Reader, preload: preloadReader } = later(() =>
  import("./screens/Reader").then((m) => m.Reader),
);

type Route =
  | { name: "sources" }
  | { name: "library"; source: Source; query?: string }
  | { name: "reader"; bookmark: Bookmark }
  /** A bookmark's page, which keeps the bookmark for its ••• menu. */
  | { name: "browser"; url: string; domain: string; bookmark: Bookmark };

/**
 * The desktop's pages: the library, whose source is the sidebar's (one page
 * that follows it, rather than one per source), under the reader and the
 * original page.
 */
type DesktopRoute =
  | { name: "library" }
  | { name: "reader"; bookmark: Bookmark }
  | { name: "browser"; url: string; domain: string; bookmark: Bookmark };

/** The reader and "Open Original" push onto this stack while it's mounted. */
function useOpeners(push: (r: Extract<Route, { name: "reader" | "browser" }>) => void) {
  setReader((b) => push({ name: "reader", bookmark: b }));
  setBrowser((b) => push({ name: "browser", url: b.url, domain: b.domain, bookmark: b }));
  cleanup(() => {
    setReader(null);
    setBrowser(null);
  });
}

/** How often an open app catches up, besides coming to the front. */
const SYNC_EVERY = 5 * 60_000;

const SIDEBAR = 240;
/** The sidebar floats inset from the window's edges, as on macOS 26. */
const INSET = 8;
/** The window toolbar's height (the hidden title bar takes it from the toolbar). */
const TOOLBAR = 52;
/**
 * Show Sidebar, drawn by the app (no window toolbar): as big as the pages'
 * Back, centred on their bars' row (`TOOLBAR` tall, below 8 of padding).
 */
const SHOW_SIZE = 40;
const SHOW_LEFT = 12;
const SHOW_TOP = 8 + (TOOLBAR - SHOW_SIZE) / 2;

/**
 * The tallest a centred dialog may be. The Mac's toolbar is drawn in the title
 * bar above nsh's root view, so a dialog that reached into it would slide
 * under its buttons: it keeps clear of the toolbar, and as far from the foot.
 */
const dialogMaxHeight = () => windowSize().height - 2 * (TOOLBAR + 12);

/**
 * The Mac's sidebar is the system's own (`src/sidebar.rs`), drawn by AppKit
 * in Liquid Glass under nsh's root view; the app draws its rows over it.
 */
const nativeSidebar = hasGlass && platform.os === "macos" && Sidebar.available();

/**
 * The Mac's window keeps room for the sidebar, the library's title and the
 * window toolbar's items beside it (`TITLE_ROOM` in `screens/Library.tsx`),
 * as Finder's does: the phone's Library page isn't made for a window (its
 * buttons lie under the traffic lights, its large title under the title bar).
 * The room is `nsh.json`'s `window.minSize`, which the window has from its
 * first frame, along with its hidden title bar.
 */
const macWindow = platform.os === "macos";

/**
 * Sidebar beside the content: always on the Mac (its window keeps the room),
 * and on tablets and browsers with room for it. A computed, so it changes only
 * when it crosses 640: the root mounts Desktop or Phone on it, and read
 * straight from `windowSize` every frame of a live resize mounted the whole
 * app again (a stalled drag, and the place lost).
 */
const wide = computed(() => macWindow || (platform.idiom !== "phone" && windowSize().width >= 640));

/** Pages slide in on phones and tablets, where the stack follows the swipe back. */
const pageAnimation = platform.os === "ios" || platform.os === "android" ? "default" : "none";

function App() {
  const ready = screen;
  cleanup(listenForShares());
  void loadSettings()
    .then((s) => {
      if (s.server && s.token) {
        // Logins from before the share extension reach it this way.
        shareLogin(s);
        // Before the app shows, which syncs: that waits for what's on the device.
        void start();
        ready.set("app");
      } else ready.set("settings");
    })
    .catch(() => ready.set("settings"));

  // Once the library has settled, so that opening an article doesn't wait for it.
  effect(() => {
    if (!loaded()) return;
    const timer = setTimeout(preloadReader, 1000);
    cleanup(() => clearTimeout(timer));
  });

  // Catch up whenever the app comes back to the front (a browser tab too).
  effect(() => {
    if (lifecycle() === "active" && ready() === "app") void sync();
  });
  // A window left open in front (the Mac's, a browser tab) stays current too.
  const timer = setInterval(() => {
    if (ready() === "app" && lifecycle() === "active") void sync();
  }, SYNC_EVERY);
  cleanup(() => clearInterval(timer));

  const onConnected = async () => {
    await reset();
    const started = start();
    ready.set("app");
    await started;
  };

  return (
    <View
      // The system's sidebar lies under the root: the desktop's layout paints its own paper.
      class={
        nativeSidebar && ready() === "app" && wide() && !prefs().sidebarHidden
          ? "flex-1"
          : "flex-1 bg-paper"
      }
    >
      {() => {
        const r = ready();
        if (!r) return null;
        if (r === "settings") return <Connect first onDone={onConnected} />;
        return wide() ? <Desktop onReconnect={onConnected} /> : <Phone onReconnect={onConnected} />;
      }}
      {() =>
        ready() === "app" && incomingShare() ? (
          <Dialog
            open
            onCancel={() => incomingShare.set("")}
            onOpenChange={(e) => {
              if (!e.open) incomingShare.set("");
            }}
            backdropClass="bg-black/40"
            class="m-auto overflow-hidden rounded-[20px] bg-paper"
            style={{ width: Math.min(440, windowSize().width - 32) }}
          >
            <View class="gap-5 bg-paper p-5">
              <Text class="text-ink" style={{ fontSize: 20, fontWeight: "700" }}>
                Save shared link
              </Text>
              <AddBookmark
                source={{ kind: "all" }}
                initialText={incomingShare()}
                onDone={() => incomingShare.set("")}
                onCancel={() => incomingShare.set("")}
              />
            </View>
          </Dialog>
        ) : null
      }
      <PromptHost />
    </View>
  );
}

/** Sidebar, and a stack of the library and the reader beside it. */
function Desktop(props: { onReconnect: () => void }) {
  const source = signal<Source>({ kind: "all" });
  /**
   * The library's page stays for every source (`Library` follows `source`):
   * picking one in the sidebar only goes back to it from the reader, so the
   * page, its toolbar and its search field aren't made again on each click.
   */
  const nav = createNavStack<DesktopRoute>([{ name: "library" }]);
  const settingsOpen = signal(false);
  const settingsTab = signal<SettingsTab>("connection");
  const adding = signal(false);
  const editing = signal<Bookmark | null>(null);
  // What the add and edit dialogs show stays until their fade out ends
  // (`onGone`), so it's set as they open, not cleared as they close.
  const edited = signal<Bookmark | null>(null);
  const addShown = signal(false);
  const edit = (b: Bookmark) =>
    batch(() => {
      edited.set(b);
      editing.set(b);
    });
  const add = () =>
    batch(() => {
      addShown.set(true);
      adding.set(true);
    });
  useOpeners((r) => nav.push(r));
  setEditor(edit);
  cleanup(() => setEditor(null));
  /** View › Hide Sidebar (⌘B) folds it away, kept on the device. */
  const sidebarShown = () => !prefs().sidebarHidden;
  const showSidebar = () => setPrefs({ sidebarHidden: false });
  /**
   * With the sidebar hidden, Show Sidebar takes its place at the top left,
   * past the traffic lights: the window toolbar's first item on the Mac,
   * elsewhere a button over the pages' bars. Where it ends, from the window's
   * left edge (the Mac's toolbar says, once it has laid it out).
   */
  const toggleEnd = signal<number | null>(null);
  const hiddenLeft = () =>
    toggleEnd() ?? titleBar().left + (nativeToolbar ? 8 : SHOW_LEFT) + SHOW_SIZE;
  /** With the sidebar hidden, the pages keep clear of the traffic lights and Show Sidebar. */
  const toolbarInset = () => (sidebarShown() ? 0 : hiddenLeft());
  // The window toolbar's leading items line up with the content (`lib/toolbar.ts`).
  effect(() => contentLeft.set(sidebarShown() ? SIDEBAR + INSET : hiddenLeft()));
  if (nativeToolbar) {
    effect(() =>
      toolbarLead.set(
        sidebarShown()
          ? []
          : [
              {
                kind: "button",
                id: "show-sidebar",
                symbol: "sidebar.left",
                label: "Show Sidebar",
                onPress: showSidebar,
              },
              { kind: "mark", id: "sidebar-end", onPlace: (_right, left) => toggleEnd.set(left) },
            ],
      ),
    );
    cleanup(() => toolbarLead.set([]));
  }
  // The window toolbar can't be covered by a dialog: it waits while one is open.
  // Settings is a window of its own on the Mac: the library's toolbar stays.
  effect(() =>
    toolbarBlocked.set((settingsOpen() && !macWindow) || !!editing() || adding() || prompting()),
  );
  cleanup(() => toolbarBlocked.set(false));
  const select = (s: Source) =>
    batch(() => {
      source.set(s);
      if (nav.routes().length > 1) nav.popToRoot();
    });
  /** The bookmark open in the reader, for the Bookmark menu. */
  const reading = () => {
    const top = nav.routes().at(-1);
    return top?.name === "reader" ? (current(top.bookmark.id) ?? top.bookmark) : null;
  };
  if (nativeSidebar) {
    effect(() => {
      if (sidebarShown()) Sidebar.show(SIDEBAR + INSET);
      else Sidebar.hide();
    });
    cleanup(() => Sidebar.hide());
  }
  useMenuBar({
    select,
    reading,
    add,
    newCollection: () => void newCollectionPrompt((id) => select({ kind: "collection", id })),
    settings: () => settingsOpen.set(true),
    sidebarShown,
    toggleSidebar: () => setPrefs({ sidebarHidden: sidebarShown() }),
    back: () => {
      if (nav.routes().length > 1) nav.pop();
    },
  });
  // Two fingers right on the trackpad slide the page back, as in Safari, unless a dialog is open.
  useSwipeBack(
    () => nav.routes().length > 1 && !toolbarBlocked(),
    () => {
      if (nav.routes().length > 1) nav.pop();
    },
  );
  return (
    <View class="flex-1 flex-row">
      <If when={sidebarShown()}>
        <View
          // The system's sidebar is flush with the window's edges, as Finder's;
          // the app's own floats inset on its glass.
          class={nativeSidebar ? undefined : "overflow-hidden rounded-[18px]"}
          style={
            nativeSidebar
              ? { width: SIDEBAR + INSET, paddingLeft: INSET / 2, paddingRight: INSET / 2 }
              : {
                  ...glass(),
                  width: SIDEBAR,
                  margin: INSET,
                  marginRight: 0,
                  borderCurve: "continuous",
                }
          }
        >
          {nativeSidebar ? null : <GlassTint radius={18} />}
          <View
            desktop={{ windowDrag: true }}
            class="flex-row items-center justify-end"
            style={{
              paddingRight: 10,
              height: nativeSidebar ? TOOLBAR : TOOLBAR - INSET,
              paddingLeft: Math.max(0, titleBar().left - INSET),
            }}
          >
            {/* The sidebar's toggle, where the design has it: at the sidebar's
                top right, past the traffic lights (⌘B too). */}
            <RoundGlassButton
              name="sidebar"
              label="Hide Sidebar"
              testID="sidebar-toggle"
              diameter={32}
              size={16}
              color={look().inkSoft}
              onPress={() => setPrefs({ sidebarHidden: true })}
            />
          </View>
          <Sources
            selected={() => source()}
            onSelect={select}
            onSettings={isAvailable ? undefined : () => settingsOpen.set(true)}
          />
        </View>
      </If>
      <View class="flex-1 bg-paper">
        <NavStack state={nav} testID={SWIPE_STACK} class="flex-1">
          {(route) => {
            if (route.name === "browser") {
              return (
                <NavPage animation={pageAnimation} header={<View />} title="">
                  <Browser
                    url={route.url}
                    wide
                    bookmark={route.bookmark}
                    // Back to what opened it: the reader, or the library.
                    backLabel={nav.routes().at(-2)?.name === "reader" ? "Reader" : "Library"}
                    toolbarInset={toolbarInset()}
                    onClose={() => nav.pop()}
                  />
                </NavPage>
              );
            }
            if (route.name === "reader") {
              return (
                <NavPage animation={pageAnimation} header={<View />} title="">
                  <Reader
                    bookmark={route.bookmark}
                    wide
                    toolbarInset={toolbarInset()}
                    onBack={() => nav.pop()}
                  />
                </NavPage>
              );
            }
            return (
              <NavPage animation={pageAnimation} header={<View />} title={sourceTitle(source())}>
                <Library
                  source={source()}
                  wide
                  onSource={select}
                  onOpen={(b) => openBookmark(b)}
                  onAdd={add}
                  toolbarInset={toolbarInset()}
                />
              </NavPage>
            );
          }}
        </NavStack>
        {/* Without the Mac's window toolbar, Show Sidebar floats over the pages' bars. */}
        <If when={!sidebarShown() && !nativeToolbar}>
          <View class="absolute" style={{ top: SHOW_TOP, left: titleBar().left + SHOW_LEFT }}>
            <RoundGlassButton
              name="sidebar"
              label="Show Sidebar"
              testID="sidebar-show"
              diameter={SHOW_SIZE}
              size={16}
              color={look().inkSoft}
              onPress={showSidebar}
            />
          </View>
        </If>
      </View>
      <SettingsHost
        open={settingsOpen()}
        tab={settingsTab}
        onClose={() => settingsOpen.set(false)}
        onReconnect={props.onReconnect}
      />
      <GlassDialog
        open={!!editing()}
        onClose={() => editing.set(null)}
        onGone={() => {
          if (!untracked(editing)) edited.set(null);
        }}
        backdropClass="bg-black/25"
        class={dialogClass(480)}
        style={dialogStyle()}
      >
        <GlassTint radius={18} color={look().sheetTint} />
        <If when={edited()}>
          {(b) => (
            <View class="gap-4 p-5">
              <DialogTitle text="Edit Bookmark" />
              <EditBookmark
                b={b()}
                onCancel={() => editing.set(null)}
                onDone={() => editing.set(null)}
              />
            </View>
          )}
        </If>
      </GlassDialog>
      <GlassDialog
        open={adding()}
        onClose={() => adding.set(false)}
        onGone={() => {
          if (!untracked(adding)) addShown.set(false);
        }}
        backdropClass="bg-black/25"
        class={dialogClass(440)}
        style={dialogStyle()}
      >
        <GlassTint radius={18} color={look().sheetTint} />
        <If when={addShown()}>
          <View class="gap-4 p-5">
            <DialogTitle text="New Bookmark" />
            <AddBookmark
              source={source()}
              onCancel={() => adding.set(false)}
              onDone={() => adding.set(false)}
            />
          </View>
        </If>
      </GlassDialog>
    </View>
  );
}

/** The Mac's small dialogs (New Bookmark, Edit Bookmark): a card of paper-tinted glass. */
const dialogClass = (width: number) => `m-auto w-[${width}px] overflow-hidden rounded-[18px]`;
const dialogStyle = (): ViewStyle => ({ ...glass(), borderCurve: "continuous" });

/** A small dialog's title, at its top left, as the Mac's sheets have it. */
function DialogTitle(props: { text: string }) {
  return (
    <Text class="text-ink" style={{ fontSize: 13, fontWeight: "700" }}>
      {props.text}
    </Text>
  );
}

/**
 * Settings on a desktop: on the Mac a window of its own (⌘,), with the
 * system's title bar naming the tab shown; elsewhere (the web, an iPad's
 * wide layout) a dialog over the library, with Done.
 */
function SettingsHost(props: {
  open: boolean;
  tab: Signal<SettingsTab>;
  onClose: () => void;
  onReconnect: () => void;
}) {
  const panes = (onDone?: () => void, title?: () => string) => (
    <SettingsPanes
      title={title}
      tab={props.tab}
      onTab={(t) => props.tab.set(t)}
      onReconnect={props.onReconnect}
      onDone={onDone}
    />
  );
  if (macWindow)
    return (
      <Window
        id="settings"
        open={props.open}
        onOpenChange={(e) => {
          if (!e.open) props.onClose();
        }}
        title={tabTitle(props.tab())}
        // The app draws the title over its tabs, on the same paper.
        titleBar={{ style: "hidden", height: 28 }}
        kind="normal"
        defaultSize={{ width: 560, height: 460 }}
        defaultPosition="center"
        minimizable={false}
        maximizable={false}
        resizable={false}
        sizeToContent="height"
        closeOnEscape
      >
        {panes(undefined, () => tabTitle(props.tab()))}
      </Window>
    );
  return (
    <GlassDialog
      open={props.open}
      onClose={props.onClose}
      backdropClass="bg-black/40"
      class="m-auto w-[560px] overflow-hidden rounded-[18px]"
      // Taller than a short window: it scrolls inside it.
      style={{ ...glass(), borderCurve: "continuous", maxHeight: dialogMaxHeight() }}
    >
      <GlassTint radius={18} color={look().sheetTint} />
      <Scroll class="shrink" keyboardShouldPersistTaps="handled">
        {panes(props.onClose)}
      </Scroll>
    </GlassDialog>
  );
}

/**
 * A dialog on glass that fades in and out. Since nsh 0.6 a fade keeps the
 * dialog's live views, glass and backdrop included, until it ends
 * (longbridge/nsh#1719); before, it faded out a picture without them.
 */
function GlassDialog(props: {
  open: boolean;
  onClose: () => void;
  /** It has gone, its fade out over. */
  onGone?: () => void;
  backdropClass: string;
  class: string;
  style: ViewStyle;
  children: JSX.Element;
}) {
  return (
    <Dialog
      open={props.open}
      animation="fade"
      onOpenChange={(e) => {
        if (!e.open) props.onClose();
      }}
      onClose={() => props.onGone?.()}
      backdropClass={props.backdropClass}
      class={props.class}
      style={props.style}
    >
      {props.children}
    </Dialog>
  );
}

/**
 * The Mac's menu bar (and the shortcuts of the window's menu on Windows and
 * Linux): saving, finding, syncing, going between the fixed views, and what
 * can be done to the bookmark being read.
 */
function useMenuBar(app: {
  select: (s: Source) => void;
  reading: () => Bookmark | null;
  add: () => void;
  newCollection: () => void;
  settings: () => void;
  sidebarShown: () => boolean;
  toggleSidebar: () => void;
  back: () => void;
}) {
  if (!isAvailable) return;
  effect(() => {
    const b = app.reading();
    const sidebarShown = app.sidebarShown();
    const go = (label: string, shortcut: string, s: Source) => ({
      label,
      shortcut,
      onSelect: () => app.select(s),
    });
    Menu.setApplicationMenu([
      {
        label: "lofu",
        submenu: [
          { role: "about" },
          { type: "separator" },
          { label: "Settings…", shortcut: "mod+,", onSelect: app.settings },
          { type: "separator" },
          { role: "hide" },
          { role: "hideOthers" },
          { role: "showAll" },
          { type: "separator" },
          { role: "quit" },
        ],
      },
      {
        label: "File",
        submenu: [
          { label: "New Bookmark…", shortcut: "mod+n", onSelect: app.add },
          { label: "New Collection…", shortcut: "mod+shift+n", onSelect: app.newCollection },
          { type: "separator" },
          { role: "close" },
        ],
      },
      {
        label: "Edit",
        submenu: [
          { role: "undo" },
          { role: "redo" },
          { type: "separator" },
          { role: "cut" },
          { role: "copy" },
          { role: "paste" },
          { role: "selectAll" },
          { type: "separator" },
          { label: "Find", shortcut: "mod+f", onSelect: () => focusSearch() },
        ],
      },
      {
        label: "View",
        submenu: [
          {
            label: sidebarShown ? "Hide Sidebar" : "Show Sidebar",
            shortcut: "mod+b",
            onSelect: app.toggleSidebar,
          },
          { type: "separator" },
          { label: "Sync Now", shortcut: "mod+r", onSelect: () => void sync() },
          { type: "separator" },
          { role: "toggleFullScreen" },
        ],
      },
      {
        label: "Go",
        submenu: [
          { label: "Back", shortcut: "mod+[", when: "notEditing", onSelect: app.back },
          { type: "separator" },
          go("All Bookmarks", "mod+1", { kind: "all" }),
          go("Unsorted", "mod+2", { kind: "unsorted" }),
          go("Favorites", "mod+3", { kind: "favorites" }),
          go("Highlights", "mod+4", { kind: "highlights" }),
          go("Trash", "mod+5", { kind: "trash" }),
        ],
      },
      {
        label: "Bookmark",
        submenu: [
          {
            label: b?.favorite ? "Remove from Favorites" : "Add to Favorites",
            shortcut: "mod+d",
            disabled: !b || b.trashed,
            onSelect: () => b && toggleFavorite(b),
          },
          {
            label: "Edit Title, Tags and Note…",
            shortcut: "mod+e",
            disabled: !b,
            onSelect: () => b && editBookmark(b),
          },
          {
            label: "Open Original",
            shortcut: "mod+o",
            disabled: !b,
            onSelect: () => b && openOriginal(b),
          },
          {
            label: "Open in Browser",
            shortcut: "mod+shift+o",
            disabled: !b,
            onSelect: () => b && openInBrowser(b.url),
          },
          {
            label: "Share…",
            disabled: !b,
            onSelect: () => b && shareBookmark(b),
          },
          { type: "separator" },
          {
            label: b?.trashed ? "Delete Permanently…" : "Move to Trash",
            shortcut: "mod+backspace",
            when: "notEditing",
            disabled: !b,
            onSelect: () =>
              b &&
              void deleteBookmark(b).then((gone) => {
                if (gone) app.back();
              }),
          },
        ],
      },
      { label: "Window", submenu: [{ role: "minimize" }, { role: "zoom" }] },
    ]);
  });
  cleanup(() => Menu.setApplicationMenu(null));
}

/** Library → bookmarks → reader, as a native stack that opens on the Library page. */
function Phone(props: { onReconnect: () => void }) {
  const nav = createNavStack<Route>([{ name: "sources" }]);
  /** The Library page's "…" menu: the system bar's button opens it on iOS. */
  const homeMenu = signal(false);
  /** The Library page's search has text: its bar's buttons give way. */
  const homeSearching = signal(false);
  // Settings, Add and Edit are sheets over the page they came from. What a
  // sheet shows stays until its slide out ends (`onGone`).
  const settingsOpen = signal(false);
  const adding = signal<Source | null>(null);
  const addingShown = signal<Source | null>(null);
  const editing = signal<Bookmark | null>(null);
  const editingShown = signal<Bookmark | null>(null);
  const add = (s: Source) =>
    batch(() => {
      addingShown.set(s);
      adding.set(s);
    });
  useOpeners((r) => nav.push(r));
  setEditor((b) =>
    batch(() => {
      editingShown.set(b);
      editing.set(b);
    }),
  );
  cleanup(() => setEditor(null));
  // No header background: iOS 26 draws its bar as Liquid Glass over the page,
  // with the content scrolling under it; the app only tints it.
  const headerClass = `${platform.os === "android" ? "bg-paper " : ""}text-ink tint-stamp`;
  /** Pages that keep an opaque bar (forms, the web view) draw it in the paper. */
  const solidHeaderClass = `bg-paper ${headerClass}`;
  return (
    <>
      <NavStack state={nav} class="flex-1 bg-paper">
        {(route) => {
          switch (route.name) {
            case "sources":
              return (
                <NavPage
                  animation={pageAnimation}
                  title="Library"
                  // iOS: the system's large title (in serif, `src/titles.rs`),
                  // as every list's: scrolled, it folds into the bar between
                  // Settings and the menu, the system's own glass buttons,
                  // instead of sliding sharp under them. Leaving a page whose
                  // bar is hidden would lay out the next page's large title
                  // without its margin.
                  headerVisible={platform.os === "ios"}
                  headerLargeTitle={platform.os === "ios"}
                  headerTransparent
                  headerTitle={platform.os === "ios" ? undefined : <View />}
                  headerBackTitle="Library"
                  headerClass={headerClass}
                  ios={
                    homeSearching()
                      ? {}
                      : { headerLeftSymbol: "gearshape", headerRightSymbol: "ellipsis" }
                  }
                  headerLeft={
                    <View
                      role="button"
                      accessibilityLabel="Settings"
                      testID="settings"
                      onPress={() => settingsOpen.set(true)}
                    />
                  }
                  headerRight={
                    <View
                      role="button"
                      accessibilityLabel="More"
                      testID="home-menu"
                      onPress={() => homeMenu.set(true)}
                    />
                  }
                  class="bg-paper"
                >
                  <Home
                    menu={homeMenu}
                    systemBar={platform.os === "ios"}
                    onSelect={(s) => nav.push({ name: "library", source: s })}
                    onSettings={() => settingsOpen.set(true)}
                    onSearch={(query) =>
                      nav.push({ name: "library", source: { kind: "all" }, query })
                    }
                    onAdd={() => add({ kind: "all" })}
                    onSearching={(on) => homeSearching.set(on)}
                  />
                </NavPage>
              );
            case "library": {
              /** The list's ••• menu: View, Sort by, Filter, Show in … (`components/ListControls.tsx`). */
              const listMenu = signal(false);
              /** A filter is on: the bar's button says so, filled, in place of •••. */
              const listFiltered = signal(false);
              return (
                <NavPage
                  animation={pageAnimation}
                  title={sourceTitle(route.source)}
                  headerLargeTitle={platform.os === "ios"}
                  headerTransparent={platform.os === "ios"}
                  headerClass={headerClass}
                  class="bg-paper"
                  ios={{
                    headerRightSymbol: listFiltered()
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "ellipsis",
                  }}
                  headerRight={
                    <View
                      role="button"
                      accessibilityLabel="View, sort and filter"
                      testID="list-menu"
                      onPress={() => listMenu.set(true)}
                    >
                      {platform.os === "android" ? (
                        <RoundGlassButton
                          name="more"
                          label="View, sort and filter"
                          onPress={() => listMenu.set(true)}
                        />
                      ) : null}
                    </View>
                  }
                >
                  <WebBar title={sourceTitle(route.source)} onBack={() => nav.pop()} />
                  <Library
                    source={route.source}
                    wide={false}
                    initialQuery={route.query}
                    menu={listMenu}
                    onFiltered={(on) => listFiltered.set(on)}
                    onOpen={(b) => openBookmark(b)}
                    onAdd={() => add(route.source)}
                  />
                </NavPage>
              );
            }
            case "reader": {
              const b = () => current(route.bookmark.id) ?? route.bookmark;
              /** Off the stack, once deleted; only if it's still on top (a menu can outlive it). */
              const onTop = () => {
                const top = nav.routes().at(-1);
                return top?.name === "reader" && top.bookmark.id === route.bookmark.id;
              };
              const back = () => {
                if (onTop()) nav.pop();
              };
              const site = route.bookmark.domain.replace(/^www\./, "");
              return (
                <NavPage
                  animation={pageAnimation}
                  title={site}
                  // iOS: the site in the reading serif.
                  headerTitle={platform.os === "ios" ? <HeaderTitle text={site} /> : undefined}
                  headerTransparent={platform.os === "ios"}
                  headerClass={headerClass}
                  class="bg-paper"
                  ios={{
                    // Favorite, Edit and ••• on one capsule (the first item is the trailing one).
                    headerRightItems: [
                      {
                        key: "reader-menu",
                        symbol: "ellipsis",
                        label: "More",
                        onPress: () => void showBookmarkMenu(b(), { inReader: true, onGone: back }),
                      },
                      {
                        key: "reader-edit",
                        symbol: "pencil",
                        label: "Edit title, tags and note",
                        onPress: () => editBookmark(b()),
                      },
                      {
                        key: "reader-favorite",
                        symbol: b().favorite ? "star.fill" : "star",
                        label: b().favorite ? "Remove from favorites" : "Add to favorites",
                        onPress: () => toggleFavorite(b()),
                      },
                    ],
                  }}
                  headerRight={
                    <View
                      role="button"
                      accessibilityLabel="More"
                      onPress={() => void showBookmarkMenu(b(), { inReader: true, onGone: back })}
                    >
                      {platform.os === "android" ? (
                        <RoundGlassButton
                          name="more"
                          label="More"
                          testID="reader-menu"
                          onPress={() =>
                            void showBookmarkMenu(b(), { inReader: true, onGone: back })
                          }
                        />
                      ) : null}
                    </View>
                  }
                >
                  <WebBar
                    title={route.bookmark.domain.replace(/^www\./, "")}
                    onBack={() => nav.pop()}
                    onMore={(at) =>
                      void showBookmarkMenu(b(), { at, inReader: true, onGone: back })
                    }
                  />
                  <Reader
                    bookmark={route.bookmark}
                    wide={false}
                    onBack={() => nav.pop()}
                    // Another page, or the Edit sheet, is over it: its overlays stand down.
                    covered={() => !onTop() || !!editing()}
                  />
                </NavPage>
              );
            }
            case "browser": {
              const b = () => current(route.bookmark.id) ?? route.bookmark;
              /** Off the stack, once deleted; only if it's still on top (a menu can outlive it). */
              const back = () => {
                const top = nav.routes().at(-1);
                if (top?.name === "browser" && top.bookmark.id === route.bookmark.id) nav.pop();
              };
              // The bookmark's menu, as the reader's: a site opened as a page (Settings)
              // has no reader, so this is where its actions are. Already the original here.
              const more = () => void showBookmarkMenu(b(), { omit: ["open-app"], onGone: back });
              /** The page's own title once it says, in the bar (iOS, in the reading serif). */
              const pageTitle = signal("");
              const title = () => pageTitle() || route.domain.replace(/^www\./, "");
              return (
                <NavPage
                  animation={pageAnimation}
                  title={title()}
                  headerTitle={platform.os === "ios" ? <HeaderTitle text={title()} /> : undefined}
                  headerClass={solidHeaderClass}
                  class="bg-paper"
                  ios={{ headerRightSymbol: "ellipsis" }}
                  headerRight={
                    <View
                      role="button"
                      accessibilityLabel="More"
                      testID="browser-menu"
                      onPress={more}
                    >
                      {platform.os === "android" ? (
                        <RoundGlassButton name="more" label="More" onPress={more} />
                      ) : null}
                    </View>
                  }
                >
                  <Browser
                    url={route.url}
                    wide={false}
                    bookmark={route.bookmark}
                    onClose={() => nav.pop()}
                    onTitle={(t) => pageTitle.set(t)}
                  />
                </NavPage>
              );
            }
          }
        }}
      </NavStack>
      <PhoneSheet
        open={settingsOpen()}
        label="Settings"
        testID="settings-sheet"
        onClose={() => settingsOpen.set(false)}
      >
        <PhoneSettings onClose={() => settingsOpen.set(false)} onReconnect={props.onReconnect} />
      </PhoneSheet>
      <PhoneSheet
        open={!!adding()}
        label="Add Bookmark"
        detents={["medium", "large"]}
        onClose={() => adding.set(null)}
        onGone={() => {
          if (!untracked(adding)) addingShown.set(null);
        }}
      >
        <If when={addingShown()}>
          {(s) => (
            <AddBookmark
              sheet
              source={s()}
              onCancel={() => adding.set(null)}
              onDone={() => adding.set(null)}
            />
          )}
        </If>
      </PhoneSheet>
      <PhoneSheet
        open={!!editing()}
        label="Edit Bookmark"
        onClose={() => editing.set(null)}
        onGone={() => {
          if (!untracked(editing)) editingShown.set(null);
        }}
      >
        <If when={editingShown()}>
          {(b) => (
            <EditBookmark
              sheet
              b={b()}
              onCancel={() => editing.set(null)}
              onDone={() => editing.set(null)}
            />
          )}
        </If>
      </PhoneSheet>
    </>
  );
}

mount(App);

/** iOS: a page's title in the system bar, in the reading serif (the reader, the original page). */
function HeaderTitle(props: { text: string }) {
  return (
    <Text
      class="truncate text-ink"
      style={{ fontFamily: fonts.serif, fontSize: 17, fontWeight: "600", maxWidth: 220 }}
    >
      {props.text}
    </Text>
  );
}

/**
 * The web draws no navigation header (on iOS the system's bar has the title
 * and Back): a phone-sized browser window gets a bar of the app's own.
 */
function WebBar(props: {
  title: string;
  onBack: () => void;
  onMore?: (at: { x: number; y: number }) => void;
}) {
  if (platform.os !== "web") return null;
  return (
    <View class="flex-row items-center gap-3 bg-paper px-3" style={{ height: 56 }}>
      <RoundGlassButton name="back" label="Back" testID="back" onPress={props.onBack} />
      <Text
        class="flex-1 truncate text-ink"
        style={{ fontSize: 17, fontWeight: "600", textAlign: "center" }}
      >
        {props.title}
      </Text>
      <If when={props.onMore} else={<View style={{ width: 40 }} />}>
        <RoundGlassButton
          name="more"
          label="More"
          onPress={(e) => props.onMore?.(e?.pagePosition ?? { x: 0, y: 0 })}
        />
      </If>
    </View>
  );
}
