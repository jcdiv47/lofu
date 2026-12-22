import { PopupMenu } from "lofu/native";
import { Clipboard, openUrl, platform, signal } from "nsh";
import { AlertDialog } from "nsh/base";
import { isAvailable, Menu } from "nsh/desktop";
import { promptText } from "../components/Prompt";
import { api, type Bookmark } from "./api";
import { feel } from "./haptics";
import { glideNext } from "./motion";
import { type OpenIn, prefs, sortedCollections } from "./prefs";
import { share, shareAvailable } from "./share";
import { opensAsPage } from "./sites";
import {
  collectionName,
  collections,
  countFor,
  createCollection,
  deleteCollection,
  deleteForever,
  deleteTag,
  inTrash,
  moveBookmark,
  moveCollection,
  renameCollection,
  renameTag,
  restoreBookmark,
  type Source,
  sync,
  trashBookmark,
  updateBookmark,
} from "./store";

/**
 * Where the app can show a page itself (`WebView` is WKWebView on Apple
 * platforms and Android's WebView). The web build would have to frame the
 * page, which most sites refuse, and the Linux app is deferred.
 */
export const hasBrowser =
  platform.os === "ios" || platform.os === "macos" || platform.os === "android";

let browse: ((b: Bookmark) => void) | null = null;
let read: ((b: Bookmark) => void) | null = null;

/** The app's stack registers how it shows a page in the app. */
export function setBrowser(show: ((b: Bookmark) => void) | null) {
  browse = show;
}

/** The app's stack registers how it opens a bookmark in the reader. */
export function setReader(show: ((b: Bookmark) => void) | null) {
  read = show;
}

let edit: ((b: Bookmark) => void) | null = null;

/** The app registers how it edits a bookmark: a dialog on desktops, a page on phones. */
export function setEditor(show: ((b: Bookmark) => void) | null) {
  edit = show;
}

let searchFocus: (() => void) | null = null;

/** The library registers its search field, for ⌘F. */
export function setSearchFocus(focus: (() => void) | null) {
  searchFocus = focus;
}
export const focusSearch = () => searchFocus?.();

/** What went wrong, with an OK (and the failure's haptic). */
export const notice = (title: string, description: string) => {
  feel.failed();
  return AlertDialog.show({
    title,
    description,
    actions: [{ id: "ok", label: "OK", role: "cancel" }],
  });
};

/** Edits a bookmark's title, tags and note. */
export const editBookmark = (b: Bookmark) => edit?.(b);

/** Outside the app: the system's browser. */
export const openInBrowser = (url: string) => void openUrl(url).catch(() => {});

/** The bookmark's page: in the app where it can, else in the system's browser. */
export function openOriginal(b: Bookmark) {
  if (hasBrowser && browse) browse(b);
  else openInBrowser(b.url);
}

/** The saved text, in the reader; a site opened as a page (Settings) opens as its page. */
export const openInReader = (b: Bookmark) => (opensAsPage(b) ? openOriginal(b) : read?.(b));

/**
 * The ways a bookmark opens, in the order menus list them. Without a
 * browser of the app's own (the web build) there are two: the original
 * opens in the system's browser.
 */
export const openWays = (): { id: OpenIn; label: string; short: string; symbol: string }[] => [
  { id: "reader", label: "Open in Reader", short: "Reader", symbol: "doc.plaintext" },
  {
    id: "app",
    label: "Open Original",
    short: "Original",
    symbol: hasBrowser ? "globe" : "safari",
  },
  ...(hasBrowser
    ? [{ id: "browser" as const, label: "Open in Browser", short: "Browser", symbol: "safari" }]
    : []),
];

/** The ways this bookmark opens: no reader for a site opened as a page (Settings). */
export const openWaysFor = (b: Bookmark) =>
  opensAsPage(b) ? openWays().filter((w) => w.id !== "reader") : openWays();

/**
 * Opens a bookmark the way given, or the way a tap does (Settings › Open
 * bookmarks in). A site opened as a page opens in the app instead of the reader.
 */
export function openBookmark(b: Bookmark, how: OpenIn = prefs().openIn) {
  if (how === "reader" && opensAsPage(b)) how = "app";
  if (how === "browser" || (how === "app" && !hasBrowser)) openInBrowser(b.url);
  else if (how === "app") openOriginal(b);
  else openInReader(b);
}

/** A point in the window, where a menu points from. */
export type At = { x: number; y: number };

/**
 * Whether there is a share sheet (`lib/share.ts`, `"share"` in `nsh.json`):
 * iOS, Android, macOS and browsers with `navigator.share`. Elsewhere the
 * menus offer *Copy link* only. Known once `shareAvailable()` answers.
 */
export const canShare = signal(false);
void shareAvailable().then(
  (yes) => canShare.set(yes),
  () => canShare.set(false),
);

/**
 * Shares the bookmark's link with the system's share sheet (on an iPad and
 * the Mac, a popover at the middle of the window: nsh's points only at a
 * view); where it can't, the link goes on the clipboard.
 */
export function shareBookmark(b: Bookmark) {
  void share({ url: b.url, title: b.title || undefined }).catch(
    () => void Clipboard.writeText(b.url),
  );
}

/**
 * Where a bookmark can be moved: Unsorted and the collections, the one it's
 * in marked `here` (none for the Trash, out of which any of them moves it).
 */
export function destinations(b: Bookmark) {
  const at = inTrash(b) ? undefined : b.collectionId;
  return [
    { id: null as string | null, label: "Unsorted" },
    ...sortedCollections().map((c) => ({ id: c.id as string | null, label: c.name })),
  ].map((d) => ({ ...d, here: d.id === at }));
}

/** Whether the system's menu can open from a point (`src/lib.rs`): iOS 17.4 on. */
export const systemMenus = (() => {
  try {
    return PopupMenu.available();
  } catch {
    return false;
  }
})();

type SheetAction = { id: string; label: string; role?: "destructive" };

/** An item of the system's menu (`PopupMenu.show`); a separator starts a group. */
export type MenuEntry =
  | {
      id: string;
      title: string;
      subtitle?: string;
      /** An SF Symbol. */
      symbol?: string;
      destructive?: boolean;
      /** Drawn with a checkmark. */
      checked?: boolean;
      /** Shown dimmed: it can't be chosen now. */
      disabled?: boolean;
    }
  | {
      title: string;
      subtitle?: string;
      symbol?: string;
      children: MenuEntry[];
      /**
       * Drawn in place rather than as a submenu, its items side by side as
       * tiles (`medium`: up to three, symbol over title; `small`: symbols).
       */
      row?: "small" | "medium";
    }
  | { separator: true };

/**
 * The system's menu (iOS), from `at` (the navigation bar's right-hand button
 * without one). Resolves with the chosen item's id, or null.
 */
export async function systemMenu(
  title: string,
  items: MenuEntry[],
  at?: At,
): Promise<string | null> {
  const id = await PopupMenu.show(title, JSON.stringify(items), at?.x ?? -1, at?.y ?? -1);
  return id || null;
}

/** An action sheet with a Cancel, where there's no menu to open (Android). */
async function actionSheet(title: string, actions: SheetAction[]): Promise<string | null> {
  const { action } = await AlertDialog.show({
    title,
    presentation: platform.os === "web" ? "alert" : "actionSheet",
    closeOnBackdropPress: true,
    closeOnEscape: true,
    actions: [...actions, { id: "cancel", label: "Cancel", role: "cancel" }],
  });
  return action == null || action === "cancel" ? null : action;
}

const move = (b: Bookmark, to: string | null) => {
  if (!inTrash(b) && b.collectionId === to) return;
  feel.place();
  glideNext();
  void moveBookmark(b.id, to).catch(() => {});
};

/** The places a bookmark can move to, as items of the desktop's menu, where it is checked. */
const moveItems = (b: Bookmark) =>
  destinations(b).map((d) => ({
    label: d.label,
    checked: d.here,
    disabled: d.here,
    onSelect: () => move(b, d.id),
  }));

/**
 * Asks where to move a bookmark: a menu at the pointer on the desktop and
 * from `at` on iOS, an action sheet on Android, a dialog on the web.
 */
export async function chooseDestination(b: Bookmark, at?: At) {
  if (isAvailable) {
    await Menu.popup(moveItems(b), at);
    return;
  }
  if (systemMenus) {
    const id = await systemMenu("Move to", moveEntries(b), at);
    if (id?.startsWith("to:")) move(b, id.slice(3) || null);
    return;
  }
  const action = await actionSheet(
    "Move to",
    destinations(b)
      .filter((d) => !d.here)
      .map((d) => ({ id: d.id ?? "", label: d.label })),
  );
  if (action == null) return;
  move(b, action || null);
}

/**
 * The places a bookmark can move to, as items of the system's menu with ids
 * `to:<collection>` (`to:` for Unsorted), where it is checked.
 */
const moveEntries = (b: Bookmark): MenuEntry[] =>
  destinations(b).map((d) => ({
    id: `to:${d.id ?? ""}`,
    title: d.label,
    symbol: d.id == null ? "tray" : "folder",
    checked: d.here,
  }));

/**
 * Deletes a bookmark: out of the library into the Trash, or, from the Trash,
 * for good once the user confirms. Resolves with whether it went.
 */
export async function deleteBookmark(b: Bookmark): Promise<boolean> {
  if (!inTrash(b)) {
    feel.remove();
    glideNext();
    void trashBookmark(b.id).catch(() => {});
    return true;
  }
  const { action } = await AlertDialog.show({
    title: "Delete permanently?",
    description: `“${b.title || b.domain}” will be deleted from all your devices. This can't be undone.`,
    actions: [
      { id: "delete", label: "Delete", role: "destructive" },
      { id: "cancel", label: "Cancel", role: "cancel" },
    ],
  });
  if (action !== "delete") return false;
  feel.remove();
  glideNext();
  void deleteForever(b.id).catch(() => {});
  return true;
}

/** Out of the Trash, back where it was. */
export function putBack(b: Bookmark) {
  feel.place();
  glideNext();
  void restoreBookmark(b.id).catch(() => {});
}

/** Makes it a favorite, or no longer one. */
export function toggleFavorite(b: Bookmark) {
  feel.toggle();
  void updateBookmark(b.id, { favorite: !b.favorite }).catch(() => {});
}

/**
 * A menu's groups, drawn apart: how to open it, its link, the bookmark
 * itself, and Delete.
 */
export type ActionGroup = "open" | "link" | "bookmark" | "delete";

export interface BookmarkAction {
  id: string;
  label: string;
  /** Under its symbol, where the menu sets actions side by side (iOS). */
  short?: string;
  /** An SF Symbol, for the system's menu (iOS). */
  symbol: string;
  group: ActionGroup;
  run: () => void;
  /** Drawn in red. */
  destructive?: boolean;
}

export interface BookmarkMenuOptions {
  /** Where the menu opens from, and the share picker with it. */
  at?: At;
  /** The reader's own menu: no *Open in Reader*. */
  inReader?: boolean;
  /** Actions left out, which buttons beside the menu already do (the reader's toolbar). */
  omit?: readonly string[];
  /** Called once the bookmark is deleted, so a reader showing it can go back. */
  onGone?: () => void;
}

/** What the reader's toolbar does itself, left out of its ••• menu. */
export const toolbarActions = ["favorite", "share", "edit", "delete"] as const;

/** What can be done to a bookmark from its card, its row or the reader, in the menus' order. */
export function bookmarkActions(b: Bookmark, o: BookmarkMenuOptions = {}): BookmarkAction[] {
  const trashed = inTrash(b);
  const actions: (BookmarkAction | false | undefined)[] = [
    ...openWaysFor(b)
      .filter((w) => !(o.inReader && w.id === "reader"))
      .map(
        (w): BookmarkAction => ({
          id: `open-${w.id}`,
          label: w.label,
          short: w.short,
          symbol: w.symbol,
          group: "open",
          run: () => openBookmark(b, w.id),
        }),
      ),
    {
      id: "copy",
      label: "Copy Link",
      symbol: "link",
      group: "link",
      run: () => void Clipboard.writeText(b.url),
    },
    canShare() && {
      id: "share",
      label: "Share…",
      symbol: "square.and.arrow.up",
      group: "link",
      run: () => shareBookmark(b),
    },
    !trashed && {
      id: "favorite",
      label: b.favorite ? "Remove from Favorites" : "Add to Favorites",
      symbol: b.favorite ? "star.slash" : "star",
      group: "bookmark",
      run: () => toggleFavorite(b),
    },
    !!edit && {
      id: "edit",
      label: "Edit Title, Tags and Note…",
      symbol: "pencil",
      group: "bookmark",
      run: () => editBookmark(b),
    },
    {
      id: "move",
      label: "Move to",
      symbol: "folder",
      group: "bookmark",
      run: () => void chooseDestination(b, o.at),
    },
    trashed && {
      id: "restore",
      label: "Put Back",
      symbol: "arrow.uturn.backward",
      group: "bookmark",
      run: () => putBack(b),
    },
    b.contentStatus === "failed" &&
      !opensAsPage(b) && {
        id: "refetch",
        label: "Try Reading It Again",
        symbol: "arrow.clockwise",
        group: "bookmark",
        run: async () => {
          await api.refetch(b.id).catch(() => {});
          setTimeout(() => void sync(), 4000);
        },
      },
    {
      id: "delete",
      label: trashed ? "Delete Permanently…" : "Delete",
      symbol: "trash",
      group: "delete",
      destructive: true,
      run: () =>
        void deleteBookmark(b).then((gone) => {
          if (gone) o.onGone?.();
        }),
    },
  ];
  return actions.filter((a): a is BookmarkAction => !!a && !o.omit?.includes(a.id));
}

/** Whether a menu draws a line before `list[i]`: where a group starts. */
export const startsGroup = (list: readonly BookmarkAction[], i: number) =>
  i > 0 && list[i - 1].group !== list[i].group;

/**
 * Menus the platform draws: a context menu on the desktop apps, the
 * system's menu on iOS, an action sheet on Android. The web build has neither (its action sheet is pinned to
 * the bottom of the window), so its cards use the app's `ContextMenu`
 * (`components/BookmarkMenu.tsx`), which opens at the pointer.
 */
export const nativeMenus = platform.os !== "web";

/**
 * The bookmark's actions as the system's menu (iOS): the ways to open it as
 * a row of tiles at the top, then its link, the bookmark itself and Delete,
 * each a group. The collections are a submenu of *Move to*, the one it's in
 * checked. The edit item is short, with what it edits under it, since the
 * menu is narrow. `page`: the menu of the page showing the bookmark (the
 * reader, the original), which says what it is: the ways to open it are
 * symbols alone, Favorite is checked when it is one, and Edit is "Edit…".
 */
function menuEntries(b: Bookmark, actions: BookmarkAction[], page = false): MenuEntry[] {
  const entry = (a: BookmarkAction): MenuEntry =>
    a.id === "move"
      ? { title: a.label, symbol: a.symbol, children: moveEntries(b) }
      : a.id === "edit"
        ? page
          ? { id: a.id, title: "Edit…", symbol: a.symbol }
          : { id: a.id, title: "Edit", subtitle: "Title, tags and note", symbol: a.symbol }
        : page && a.id === "favorite"
          ? { id: a.id, title: "Favorite", symbol: "star", checked: b.favorite }
          : { id: a.id, title: a.label, symbol: a.symbol, destructive: a.destructive };
  const opens = actions.filter((a) => a.group === "open");
  const rest = actions.filter((a) => a.group !== "open");
  const row: MenuEntry[] =
    opens.length > 1
      ? [
          {
            // Untitled: an inline menu's title is drawn as a heading.
            title: "",
            row: page ? "small" : "medium",
            children: opens.map((a) => ({ id: a.id, title: a.short ?? a.label, symbol: a.symbol })),
          },
        ]
      : opens.map(entry);
  return [
    ...row,
    ...rest.flatMap((a, i): MenuEntry[] => [
      ...((row.length > 0 && i === 0) || startsGroup(rest, i)
        ? [{ separator: true as const }]
        : []),
      entry(a),
    ]),
  ];
}

/**
 * A native context menu on the desktop, the system's menu from `at` on iOS
 * (from the navigation bar's ••• without it), an action sheet on Android.
 */
export async function showBookmarkMenu(b: Bookmark, o: BookmarkMenuOptions = {}) {
  const actions = bookmarkActions(b, o);
  if (isAvailable) {
    await Menu.popup(
      actions.flatMap((a, i) => [
        ...(startsGroup(actions, i) ? [{ type: "separator" as const }] : []),
        a.id === "move"
          ? { label: a.label, submenu: moveItems(b) }
          : { label: a.label, onSelect: a.run },
      ]),
      o.at,
    );
    return;
  }
  if (systemMenus) {
    // Untitled: the menu grows out of the row or the reader, which already say
    // which bookmark it is, and a long title took the top of the menu.
    const page = !!o.inReader || !!o.omit?.includes("open-app");
    const id = await systemMenu("", menuEntries(b, actions, page), o.at);
    if (id?.startsWith("to:")) move(b, id.slice(3) || null);
    else actions.find((a) => a.id === id)?.run();
    return;
  }
  const action = await actionSheet(
    b.title || b.domain,
    actions.map((a) => ({
      id: a.id,
      label: a.id === "move" ? `${a.label}…` : a.label,
      role: a.destructive ? ("destructive" as const) : undefined,
    })),
  );
  actions.find((a) => a.id === action)?.run();
}

/**
 * What can be done to a collection or a tag, from its row's menu: rename,
 * move up or down (collections, in their own order: dimmed at the ends and
 * when they're sorted otherwise), delete. `onGone` runs when it no longer
 * exists (deleted, or renamed: a tag's name is its id).
 */
export async function showSourceMenu(s: Source, at?: At, onGone?: () => void) {
  if (s.kind !== "collection" && s.kind !== "tag") return;
  const actions: (SheetAction & { run: () => void; symbol: string; disabled?: boolean })[] = [];
  if (s.kind === "collection") {
    const list = collections();
    const i = list.findIndex((c) => c.id === s.id);
    const manual = prefs().collectionSort === "manual";
    actions.push({
      id: "rename",
      label: "Rename…",
      symbol: "pencil",
      run: () => void renameCollectionPrompt(s.id),
    });
    actions.push({
      id: "up",
      label: "Move Up",
      symbol: "arrow.up",
      disabled: !manual || i <= 0,
      run: () => void moveCollection(s.id, -1),
    });
    actions.push({
      id: "down",
      label: "Move Down",
      symbol: "arrow.down",
      disabled: !manual || i < 0 || i >= list.length - 1,
      run: () => void moveCollection(s.id, 1),
    });
    actions.push({
      id: "delete",
      label: "Delete Collection…",
      role: "destructive",
      symbol: "trash",
      run: () => void confirmDeleteCollection(s.id, onGone),
    });
  } else {
    actions.push({
      id: "rename",
      label: "Rename or Merge…",
      symbol: "pencil",
      run: () => void renameTagPrompt(s.name, onGone),
    });
    actions.push({
      id: "delete",
      label: "Delete Tag…",
      role: "destructive",
      symbol: "trash",
      run: () => void confirmDeleteTag(s.name, onGone),
    });
  }
  if (isAvailable) {
    await Menu.popup(
      actions.flatMap((a) => [
        ...(a.role === "destructive" ? [{ type: "separator" as const }] : []),
        { label: a.label, disabled: a.disabled, onSelect: a.run },
      ]),
      at,
    );
    return;
  }
  const title = s.kind === "collection" ? collectionName(s.id) : `#${s.name}`;
  const chosen = systemMenus
    ? await systemMenu(
        title,
        actions.flatMap((a): MenuEntry[] => [
          ...(a.role === "destructive" ? [{ separator: true as const }] : []),
          {
            id: a.id,
            title: a.label,
            symbol: a.symbol,
            destructive: a.role === "destructive",
            disabled: a.disabled,
          },
        ]),
        at,
      )
    : await actionSheet(
        title,
        actions.filter((a) => !a.disabled),
      );
  actions.find((a) => a.id === chosen)?.run();
}

/** Asks for a new collection's name and makes it; `onCreated` gets it once the server has. */
export const newCollectionPrompt = (onCreated?: (id: string) => void) =>
  promptText({
    title: "New Collection",
    value: "",
    placeholder: "Name",
    confirm: "Create",
    run: async (name) => {
      const c = await createCollection(name);
      onCreated?.(c.id);
    },
  });

const renameCollectionPrompt = (id: string) =>
  promptText({
    title: "Rename Collection",
    value: collectionName(id),
    placeholder: "Name",
    confirm: "Rename",
    run: (name) => renameCollection(id, name),
  });

async function confirmDeleteCollection(id: string, onGone?: () => void) {
  const n = countFor({ kind: "collection", id });
  const { action } = await AlertDialog.show({
    title: `Delete “${collectionName(id)}”?`,
    description: n > 0 ? "Its bookmarks go to Unsorted." : "It's empty.",
    actions: [
      { id: "delete", label: "Delete", role: "destructive" },
      { id: "cancel", label: "Cancel", role: "cancel" },
    ],
  });
  if (action !== "delete") return;
  await deleteCollection(id).then(
    () => {
      feel.remove();
      onGone?.();
    },
    (e) => notice("Couldn't delete it", (e as Error).message),
  );
}

const renameTagPrompt = (name: string, onGone?: () => void) =>
  promptText({
    title: `Rename #${name}`,
    message: "Bookmarks that already have the new tag keep one copy of it (a merge).",
    value: name,
    placeholder: "Tag",
    confirm: "Rename",
    run: async (to) => {
      await renameTag(name, to);
      if (to.trim().toLowerCase() !== name) onGone?.();
    },
  });

async function confirmDeleteTag(name: string, onGone?: () => void) {
  const n = countFor({ kind: "tag", name });
  const { action } = await AlertDialog.show({
    title: `Delete #${name}?`,
    description: `It comes off ${n} bookmark${n === 1 ? "" : "s"}; the bookmarks stay.`,
    actions: [
      { id: "delete", label: "Delete", role: "destructive" },
      { id: "cancel", label: "Cancel", role: "cancel" },
    ],
  });
  if (action !== "delete") return;
  await deleteTag(name).then(
    () => {
      feel.remove();
      onGone?.();
    },
    (e) => notice("Couldn't delete it", (e as Error).message),
  );
}
