import { host, platform } from "nsh";
import type { ShareContent } from "nsh-extra";

/**
 * The system's share sheet. The web asks its page for the browser's
 * (`web/host.js`) and doesn't link `nsh-extra` (`nsh.json` `targets`): its
 * Rust calls the browser, and a web runtime with a crate that does ships
 * whole, instead of the article's editor coming after the first screen.
 */
const native = async () => (await import("./shareSheet")).Share;

/** Whether there is one. */
export const shareAvailable = async (): Promise<boolean> =>
  platform.os === "web"
    ? (await host.call("lofu.share.available")) === true
    : (await native()).available();

/** Shows it; rejects where it can't (closing it isn't an error). */
export const share = async (content: Pick<ShareContent, "url" | "title">): Promise<void> => {
  if (platform.os === "web") await host.call("lofu.share.show", { ...content });
  else await (await native()).show(content);
};
