// The web page's host (`nsh.json` `web.host`), run in the page before the
// app. nsh writes the page's `theme-color` and background as plain white and
// black, so on a phone the browser's bar and an installed app's status bar
// were white over the warm paper (and black over the dark one), and the page
// showed white before the first frame and past the edges. They take the
// paper's colors here, one per appearance, as the app follows the system's.
//
// Headless tests run this module too, where there is no page: it does
// nothing there. `call` answers the app's `lib/share.ts`.

/** `theme.cssVars.*.paper` in nsh.json. */
const PAPER = { light: "#f3ece0", dark: "#1b1915" };

/** The page's share sheet: absent, or not for this page (`canShare`), means none. */
const canShare = () => {
  const nav = typeof navigator === "undefined" ? undefined : navigator;
  return !!nav?.share && (nav.canShare?.({ text: "share" }) ?? true);
};
/** The app's functions, by name. */
const functions = {
  "lofu.share.available": canShare,
  /** Whether it was shared: false when the sheet was closed. */
  "lofu.share.show": async (content) => {
    if (!canShare()) throw new Error("This browser has no share sheet for this page.");
    try {
      await navigator.share(content);
      return true;
    } catch (e) {
      if (e?.name === "AbortError") return false;
      throw e;
    }
  },
};

export function createHost() {
  if (typeof document !== "undefined") {
    const head = document.head;
    for (const m of head.querySelectorAll('meta[name="theme-color"]')) m.remove();
    for (const scheme of ["light", "dark"]) {
      const m = document.createElement("meta");
      m.name = "theme-color";
      m.content = PAPER[scheme];
      m.media = `(prefers-color-scheme: ${scheme})`;
      head.appendChild(m);
    }
    const style = document.createElement("style");
    // Under a finger, the phone's 17px fields everywhere: iOS zooms the page
    // into a field under 16px (and stays zoomed). The app sizes its fields
    // by layout, and a wide window on a tablet takes the desktop's 13–15px
    // ones; this goes by the pointer instead, so a mouse keeps them small.
    // Controls: no wait for a double tap (pinching still zooms), and no
    // iOS callout (Save Image) from a long press on a card's cover: a
    // press there is the bookmark's, not the picture's. The page's own
    // tap flash off: every control has its pressed look.
    style.textContent = `html, body { background: ${PAPER.light}; }
@media (prefers-color-scheme: dark) { html, body { background: ${PAPER.dark}; } }
@media (pointer: coarse) { input, textarea { font-size: 17px !important; } }
html { -webkit-tap-highlight-color: transparent; }
[role="button"], button, a { touch-action: manipulation; -webkit-touch-callout: none; }`;
    head.appendChild(style);
  }
  return {
    call(method, args) {
      if (Object.hasOwn(functions, method)) return functions[method](args);
      throw new Error(`lofu's page answers no host call (${method})`);
    },
  };
}
