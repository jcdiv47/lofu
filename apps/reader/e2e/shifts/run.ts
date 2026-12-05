/**
 * Records the layout shifts of the web build as it assembles on a slow
 * server, at a phone's width and a desktop's, and writes a report and a
 * video per flow, with each element that moved outlined in red.
 *
 *   nsh run apps/reader/App.tsx --target web      # the dev server, :8790
 *   bun e2e/shifts/run.ts <label>                 # e.g. before, after
 *   bun e2e/shifts/run.ts --compare before after  # side-by-side videos
 *
 * The server is `mock.ts`, answering after seconds (the library 1.8 s, an
 * article 1.5 s, every picture 2.5 s); the browser runs with its cache off
 * and, at the phone's width, a CPU slowed 4×. The app's own files come from
 * the dev server unthrottled: nothing is drawn until they're in, so they
 * can't move anything, and throttling them only makes each run minutes long.
 * Output: e2e/screens/shifts/<label>/.
 */
import { mkdirSync, readdirSync, rmSync } from "node:fs";
import { join } from "node:path";
import { launch } from "../cdp";
import { serve } from "./mock";

const APP = process.env.LOFU_WEB ?? "http://127.0.0.1:8790";
const PORT = 8799;
const SERVER = `http://127.0.0.1:${PORT}`;
const root = join(import.meta.dir, "../screens/shifts");

if (process.argv[2] === "--compare") {
  const [, , , a = "before", b = "after"] = process.argv;
  const out = join(root, "compare");
  mkdirSync(out, { recursive: true });
  for (const f of readdirSync(join(root, a)).filter((f) => f.endsWith(".mp4"))) {
    Bun.spawnSync([
      "ffmpeg",
      "-y",
      "-loglevel",
      "error",
      "-i",
      join(root, a, f),
      "-i",
      join(root, b, f),
      "-filter_complex",
      "[0:v]scale=-2:900[l];[1:v]scale=-2:900[r];[l][r]hstack=shortest=0",
      join(out, f),
    ]);
    console.log(join(out, f));
  }
  process.exit(0);
}

const label = process.argv[2] ?? "before";
const outDir = join(root, label);
rmSync(outDir, { recursive: true, force: true });
mkdirSync(outDir, { recursive: true });
const mock = serve(PORT, () => SERVER);

/** Runs in the page before the app: records each shift and outlines what moved. */
const observer = `(() => {
  window.__shifts = [];
  const describe = (n) => {
    const el = n && (n.nodeType === 1 ? n : n.parentElement);
    if (!el) return "?";
    const label = el.closest("[aria-label]")?.getAttribute("aria-label");
    const text = (el.textContent || "").trim().replace(/\\s+/g, " ").slice(0, 60);
    return (label ? "[" + label.slice(0, 50) + "] " : "") + (text || el.tagName.toLowerCase());
  };
  const r = (b) => Math.round(b.x) + "," + Math.round(b.y) + " " + Math.round(b.width) + "x" + Math.round(b.height);
  new PerformanceObserver((list) => {
    for (const e of list.getEntries()) {
      window.__shifts.push({
        t: Math.round(e.startTime), value: +e.value.toFixed(4), input: e.hadRecentInput,
        sources: (e.sources || []).map((s) => ({ what: describe(s.node), from: r(s.previousRect), to: r(s.currentRect) })),
      });
      for (const s of e.sources || []) {
        const b = s.currentRect, o = document.createElement("div");
        o.style.cssText = "position:fixed;pointer-events:none;z-index:99999;border:2px solid red;left:" + b.x + "px;top:" + b.y + "px;width:" + b.width + "px;height:" + b.height + "px";
        document.documentElement.appendChild(o);
        setTimeout(() => o.remove(), 700);
      }
    }
  }).observe({ type: "layout-shift", buffered: true });
})()`;

type Page = Awaited<ReturnType<typeof launch>>;
type Shift = {
  t: number;
  value: number;
  input: boolean;
  sources: { what: string; from: string; to: string }[];
};
const report: string[] = [`# Layout shifts: ${label}`, ""];

async function record(
  page: Page,
  name: string,
  steps: (mark: () => Promise<void>) => Promise<void>,
) {
  const frames: { at: number; data: string }[] = [];
  const dir = join(outDir, `${name}-frames`);
  mkdirSync(dir, { recursive: true });
  // biome-ignore lint/suspicious/noExplicitAny: CDP event payloads are untyped JSON
  const onFrame = (m: any) => {
    if (m.method !== "Page.screencastFrame") return;
    frames.push({ at: m.params.metadata.timestamp, data: m.params.data });
    void page.send("Page.screencastFrameAck", { sessionId: m.params.sessionId });
  };
  page.listeners.add(onFrame);
  await page.send("Page.startScreencast", { format: "jpeg", quality: 70 });
  // A shift counts from the step's start: earlier ones belong to the step before.
  let since = 0;
  const mark = async () => {
    since = await page.eval<number>("performance.now()");
  };
  await steps(mark);
  await Bun.sleep(1500);
  await page.send("Page.stopScreencast");
  page.listeners.delete(onFrame);
  const shifts = (await page.eval<Shift[]>("window.__shifts || []")).filter((s) => s.t >= since);
  const cls = shifts.filter((s) => !s.input).reduce((a, s) => a + s.value, 0);
  report.push(`## ${name}  (CLS ${cls.toFixed(4)}, ${shifts.length} shifts)`, "");
  for (const s of shifts) {
    report.push(`- ${s.t - Math.round(since)} ms  ${s.value}${s.input ? "  (after input)" : ""}`);
    for (const x of s.sources) report.push(`  - ${x.what}: ${x.from} → ${x.to}`);
  }
  report.push("");
  // The frames at their own times, as a video.
  if (frames.length > 1) {
    const list: string[] = [];
    for (const [i, f] of frames.entries()) {
      const file = join(dir, `${String(i).padStart(5, "0")}.jpg`);
      await Bun.write(file, Buffer.from(f.data, "base64"));
      const next = frames[i + 1];
      list.push(
        `file '${file}'`,
        `duration ${next ? Math.max(0.01, next.at - f.at).toFixed(3) : 0.5}`,
      );
    }
    await Bun.write(join(dir, "list.txt"), list.join("\n"));
    Bun.spawnSync([
      "ffmpeg",
      "-y",
      "-loglevel",
      "error",
      "-f",
      "concat",
      "-safe",
      "0",
      "-i",
      join(dir, "list.txt"),
      "-vf",
      "scale=trunc(iw/2)*2:trunc(ih/2)*2,fps=30",
      "-pix_fmt",
      "yuv420p",
      join(outDir, `${name}.mp4`),
    ]);
  }
  rmSync(dir, { recursive: true, force: true });
  console.log(`${name}: CLS ${cls.toFixed(4)}, ${shifts.length} shifts`);
}

async function session(width: number, height: number, phone: boolean) {
  const tag = phone ? "phone" : "desktop";
  const profile = join("/tmp", `lofu-shifts-${tag}-${Date.now()}`);
  const page = await launch({ profile, width, height });
  await page.send("Emulation.setDeviceMetricsOverride", {
    width,
    height,
    deviceScaleFactor: 2,
    mobile: phone,
  });
  if (phone) await page.send("Emulation.setCPUThrottlingRate", { rate: 4 });
  await page.send("Network.enable");
  await page.send("Network.setCacheDisabled", { cacheDisabled: true });
  await page.send("Page.addScriptToEvaluateOnNewDocument", { source: observer });
  const library = phone ? "All bookmarks" : "All Bookmarks";

  const signIn = async (token: string) => {
    await page.waitForText("Your Server", 60_000);
    const inputs = await page.eval<{ x: number; y: number }[]>(
      `[...document.querySelectorAll("input,textarea")].map(e => { const b = e.getBoundingClientRect(); return { x: b.left + 20, y: b.top + b.height / 2 }; })`,
    );
    await page.click(inputs[0]!.x, inputs[0]!.y);
    await page.type(SERVER);
    await page.click(inputs[1]!.x, inputs[1]!.y);
    await page.type(token);
    await Bun.sleep(300);
    await page.clickText("Connect");
  };

  // 0. A token the server refuses: its answer comes seconds after the press.
  await page.goto(APP);
  await record(page, `${tag}-refused`, async (mark) => {
    await signIn("lofu_wrong");
    await mark();
    await Bun.sleep(4000);
  });

  // 1. First launch: sign in, and the library arrives from the slow server.
  await page.goto(APP);
  await record(page, `${tag}-first-sync`, async (mark) => {
    await signIn("lofu_test");
    await mark();
    await page.waitForText(library, 30_000);
    await Bun.sleep(4000);
    if (phone) {
      await page.clickText(library);
      await Bun.sleep(4000);
    }
  });

  // 2. A later launch: the snapshot on the device, then the sync.
  await record(page, `${tag}-relaunch`, async (mark) => {
    await page.send("Page.reload", { ignoreCache: true });
    await mark();
    await page.waitForText(library, 60_000);
    await Bun.sleep(4000);
    if (phone) {
      await page.clickText(library);
      await Bun.sleep(4000);
    }
  });

  // 3. An article: its text, then its pictures.
  await record(page, `${tag}-article`, async (mark) => {
    await page.clickText("Scaling Laws").catch(async (e) => {
      await page.screenshot(outDir, `${tag}-article-missing`);
      throw e;
    });
    await mark();
    await Bun.sleep(7000);
  });
  await page.close();
  rmSync(profile, { recursive: true, force: true });
}

try {
  await session(390, 844, true);
  await session(1440, 900, false);
} finally {
  mock.stop(true);
}
await Bun.write(join(outDir, "report.md"), report.join("\n"));
console.log(join(outDir, "report.md"));
process.exit(0);
