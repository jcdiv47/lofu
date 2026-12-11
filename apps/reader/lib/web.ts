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
 * Closes Zhihu's sign-in prompts, on its own pages only (`zhihu.com` and its
 * columns, `zhuanlan.zhihu.com`). Given to the web view to run before each
 * page's own scripts, it watches the page for them:
 * - The sign-in popup over the article, after it loads and again as you
 *   scroll: it presses the popup's own close button, so Zhihu unlocks the
 *   scrolling as it does for a person. Its style hides the popup and unlocks
 *   the scrolling in case the press comes late or the button changes.
 * - The smaller cards that ask the same (the "登录即可查看" one in the
 *   corner, the "享受以下权益" one under the header): they have no lasting
 *   class names, but each is a layer of its own beside the page's root
 *   (`#root`), so the layers whose text asks you to sign in are hidden, and
 *   shown again if Zhihu reuses one for something else.
 */
export const DISMISS_SIGN_IN = `(() => {
  if (!/(^|\\.)zhihu\\.com$/.test(location.hostname)) return;
  /** What only the sign-in popup holds. */
  const SIGN_IN = "[class*=signFlowModal], .SignFlow, .SignContainer-content";
  const NAG = /登录即可查看|享受以下权益|立即登录/;
  const inside = SIGN_IN.split(", ").map((s) => ".Modal-wrapper " + s).join(", ");
  const style = document.createElement("style");
  style.textContent =
    ".Modal-wrapper:has(" + SIGN_IN + ") { display: none !important; }" +
    ":root:has(" + inside + "), :root:has(" + inside + ") body { overflow: auto !important; }";
  const pressed = new WeakSet();
  const hidden = new WeakSet();
  const close = () => {
    if (!style.isConnected && document.documentElement) document.documentElement.appendChild(style);
    document.querySelectorAll(".Modal-wrapper").forEach((m) => {
      if (pressed.has(m) || !m.querySelector(SIGN_IN)) return;
      const button = m.querySelector(".Modal-closeButton, button[aria-label='关闭']");
      if (!button) return;
      pressed.add(m);
      button.click();
    });
    for (const layer of document.body?.children ?? []) {
      if (layer.id === "root" || layer.tagName === "SCRIPT" || layer.classList.contains("Modal-wrapper")) continue;
      const nag = NAG.test(layer.textContent);
      if (nag && !hidden.has(layer)) {
        hidden.add(layer);
        layer.style.setProperty("display", "none", "important");
      } else if (!nag && hidden.has(layer)) {
        hidden.delete(layer);
        layer.style.removeProperty("display");
      }
    }
  };
  new MutationObserver(close).observe(document, { childList: true, subtree: true });
  close();
})(); true;`;
