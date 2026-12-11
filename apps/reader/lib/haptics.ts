import { platform } from "nsh";
import { Haptics } from "nsh/mobile";

/** iOS only for now: Android plays the closest haptic it has, not checked on a device. */
const on = platform.os === "ios";

/**
 * The app's haptics, named for what happened rather than how it feels, so a
 * moment feels the same wherever it happens. They are for the app's own
 * gestures and outcomes. UIKit already plays its own haptics for its
 * controls (`UIMenu` choices, the long press's context menu,
 * `UIRefreshControl`, switches), so those get none here.
 */
export const feel = {
  /** A swiped row snapped open; a dragged bookmark's landing place moved. */
  tick: () => on && Haptics.selection(),
  /**
   * A held finger opened a menu, or lifted a bookmark to drag it. The
   * system's long-press menu plays this, and `PopupMenu` (a button's
   * menu, `src/lib.rs`) doesn't.
   */
  lift: () => on && Haptics.impact("medium"),
  /** A bookmark settled somewhere: dropped into place, moved, put back. */
  place: () => on && Haptics.impact("light"),
  /** A state the user switched: a favorite, a highlight. */
  toggle: () => on && Haptics.impact("light"),
  /** Something went: to the Trash, or for good. */
  remove: () => on && Haptics.impact("medium"),
  /** A task the user waited on succeeded: a link saved, a server connected. */
  done: () => on && Haptics.notification("success"),
  /** It was refused, but nothing is wrong: the link is saved already. */
  warn: () => on && Haptics.notification("warning"),
  /** It failed: the reason is on screen. */
  failed: () => on && Haptics.notification("error"),
};
