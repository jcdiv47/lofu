import type { JSX } from "nsh/jsx-runtime";
import { ContextMenu, DropdownMenu, DropdownMenuItem, DropdownMenuSeparator } from "nsh-ui";
import { type BookmarkMenuOptions, bookmarkActions, hasBrowser, startsGroup } from "../lib/actions";
import type { Bookmark } from "../lib/api";
import { Icon, type IconName } from "./ui";

/*
 * The bookmark's menu drawn by the app, for the web build: there's no native
 * menu there (`nsh/desktop` is unavailable), and the action sheet the phones
 * use is pinned to the bottom of the window. On a desktop browser a right
 * click opens it at the pointer; on a touch screen a held finger opens it as
 * a sheet.
 */

const iconFor: Record<string, (b: Bookmark) => IconName> = {
  "open-reader": () => "forward",
  // The globe opens the page in the app; the compass, in the system's browser
  // (where the original goes on the web build, which has no browser of its own).
  "open-app": () => (hasBrowser ? "globe" : "compass"),
  "open-browser": () => "compass",
  copy: () => "link",
  share: () => "share",
  favorite: (b) => (b.favorite ? "starFill" : "star"),
  edit: () => "pencil",
  move: () => "folder",
  restore: () => "restore",
  refetch: () => "refresh",
  delete: () => "trash",
};

/** Made on each opening, so it reads the bookmark a recycled cell shows now. */
function items(b: Bookmark, o?: BookmarkMenuOptions) {
  const actions = bookmarkActions(b, o);
  return actions.flatMap((a, i) => [
    ...(startsGroup(actions, i) ? [<DropdownMenuSeparator />] : []),
    <DropdownMenuItem variant={a.destructive ? "destructive" : "default"} onSelect={a.run}>
      <Icon
        name={iconFor[a.id]?.(b) ?? "chevron"}
        size={16}
        class={
          a.destructive
            ? "tint-destructive"
            : a.id === "favorite" && b.favorite
              ? "tint-favorite"
              : "tint-ink-soft"
        }
      />
      {a.id === "move" ? `${a.label}…` : a.label}
    </DropdownMenuItem>,
  ]);
}

/** A card's or row's menu: right click or a held finger on `trigger`. */
export function BookmarkContextMenu(props: { b: Bookmark; trigger: JSX.Element }) {
  return (
    <ContextMenu trigger={props.trigger} contentClass="min-w-52">
      <>{items(props.b)}</>
    </ContextMenu>
  );
}

/** A toolbar button's menu, under the button at its right edge. */
export function BookmarkDropdown(props: {
  b: Bookmark;
  trigger: JSX.Element;
  options?: BookmarkMenuOptions;
}) {
  return (
    <DropdownMenu trigger={props.trigger} align="end" contentClass="min-w-52">
      <>{items(props.b, props.options)}</>
    </DropdownMenu>
  );
}
