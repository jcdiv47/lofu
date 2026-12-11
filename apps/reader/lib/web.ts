/**
 * Whether a web view's error is only the page trying to leave the web: a
 * navigation to another app's scheme (`zhihu://articles/…`, `intent:`,
 * `weixin://`…), which nsh refuses as outside the `webview` capability.
 * Mobile pages do this to hand the reader to their app (Zhihu's columns
 * on iOS do it as they load). The navigation is cancelled and the page
 * that asked stays, so it isn't a page that failed to load.
 */
export function isAppLinkRefusal(e: { message: string; code?: string }): boolean {
  if (e.code !== "ERR_ACCESS_DENIED") return false;
  const url = /^navigation to (\S+)/.exec(e.message)?.[1];
  if (!url) return false;
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(url)?.[1]?.toLowerCase();
  return scheme != null && scheme !== "http" && scheme !== "https";
}

/**
 * Closes Zhihu's sign-in popup, on its own pages only (`zhihu.com` and its
 * columns, `zhuanlan.zhihu.com`), which opens over an article a moment after
 * it loads and again as you scroll. Given to the web view to run before each
 * page's own scripts: it watches the page for the popup and presses its own
 * close button, so Zhihu puts the page back as it does for a person (the
 * scrolling it locked). Its style hides the popup, and unlocks the scrolling,
 * in case the press comes late or Zhihu's button changes.
 */
export const DISMISS_SIGN_IN = `(() => {
  if (!/(^|\\.)zhihu\\.com$/.test(location.hostname)) return;
  /** What only the sign-in popup holds. */
  const SIGN_IN = "[class*=signFlowModal], .SignFlow, .SignContainer-content";
  const inside = SIGN_IN.split(", ").map((s) => ".Modal-wrapper " + s).join(", ");
  const style = document.createElement("style");
  style.textContent =
    ".Modal-wrapper:has(" + SIGN_IN + ") { display: none !important; }" +
    ":root:has(" + inside + "), :root:has(" + inside + ") body { overflow: auto !important; }";
  const pressed = new WeakSet();
  const close = () => {
    if (!style.isConnected && document.documentElement) document.documentElement.appendChild(style);
    document.querySelectorAll(".Modal-wrapper").forEach((m) => {
      if (pressed.has(m) || !m.querySelector(SIGN_IN)) return;
      const button = m.querySelector(".Modal-closeButton, button[aria-label='关闭']");
      if (!button) return;
      pressed.add(m);
      button.click();
    });
  };
  new MutationObserver(close).observe(document, { childList: true, subtree: true });
  close();
})(); true;`;
