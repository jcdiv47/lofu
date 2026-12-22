/**
 * Times a packaged web build in Chrome, at a phone's width with a CPU slowed
 * 4× and a 10 Mbit/s network: the first visit, the first sync of a large
 * library (`library.ts`), a later launch, and opening an article.
 *
 *   nsh package App.tsx --target web
 *   bun e2e/perf/web.ts [.nsh/out/lofu ...]     # several: compared
 */
import { existsSync, rmSync } from "node:fs";
import { join, normalize } from "node:path";
import { launch } from "../cdp";
import { network } from "./library";

const ROUNDS = 3;
const dirs = process.argv.slice(2);
if (!dirs.length) dirs.push(join(import.meta.dir, "../../.nsh/out/lofu"));

const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "*",
  "access-control-allow-methods": "GET, PATCH, OPTIONS",
};
/** The library's server: `library.ts`'s routes. */
const api = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  async fetch(req) {
    if (req.method === "OPTIONS") return new Response(null, { headers: cors });
    const u = new URL(req.url);
    const url = `https://lofu.test${u.pathname}${u.search}`;
    for (const [route, answer] of Object.entries(network)) {
      const [method, pattern = ""] = route.split(" ");
      const re = pattern
        .split("*")
        .map((s) => s.replace(/[.?/]/g, "\\$&"))
        .join(".*");
      if (method !== req.method || !new RegExp(`^${re}$`).test(url)) continue;
      const r = typeof answer === "function" ? answer({ url, body: await req.text() }) : answer;
      return Response.json(r.body, { headers: cors });
    }
    return Response.json({ error: "not found" }, { status: 404, headers: cors });
  },
});

/** The site as a good host has it: Brotli, and everything but the page cached for good. */
const site = (dir: string) =>
  Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    fetch(req) {
      const path = normalize(decodeURIComponent(new URL(req.url).pathname));
      const file = join(dir, path === "/" ? "index.html" : path);
      if (!existsSync(file)) return new Response(null, { status: 404 });
      const br = existsSync(`${file}.br`);
      return new Response(Bun.file(br ? `${file}.br` : file), {
        headers: {
          "content-type": Bun.file(file).type,
          "cache-control": file.endsWith("index.html") ? "no-cache" : "public, max-age=31536000",
          ...(br ? { "content-encoding": "br" } : {}),
        },
      });
    },
  });

/** Runs in the page before the app: long tasks, and when a text first shows. */
const observer = `(() => {
  window.__long = [];
  new PerformanceObserver((l) => { for (const e of l.getEntries()) __long.push(e.duration); }).observe({ type: "longtask", buffered: true });
  window.__when = (text) => new Promise((done) => {
    const end = performance.now() + 15000;
    const look = () => document.body?.innerText.includes(text) ? done(performance.now())
      : performance.now() > end ? done(null) : setTimeout(look, 25);
    look();
  });
})()`;

const med = (xs: number[]) => [...xs].sort((a, b) => a - b)[xs.length >> 1] ?? 0;

for (const dir of dirs) {
  const host = site(dir);
  const got: Record<string, number[]> = {};
  const add = (name: string, v: number) => {
    got[name] ??= [];
    got[name].push(Math.round(v));
  };
  for (let k = 0; k < ROUNDS; k++) {
    const profile = `/tmp/lofu-perf-${process.pid}-${k}`;
    const page = await launch({ profile, width: 390, height: 844 });
    try {
      const metrics = { width: 390, height: 844, deviceScaleFactor: 2, mobile: true };
      await page.send("Emulation.setDeviceMetricsOverride", metrics);
      await page.send("Emulation.setCPUThrottlingRate", { rate: 4 });
      await page.send("Network.enable");
      const slow = {
        offline: false,
        latency: 40,
        downloadThroughput: 1.25e6,
        uploadThroughput: 1e6,
      };
      await page.send("Network.emulateNetworkConditions", slow);
      await page.send("Page.addScriptToEvaluateOnNewDocument", { source: observer });
      const when = async (text: string) => {
        const at = await page.eval<number | null>(`__when(${JSON.stringify(text)})`);
        if (at !== null) return at;
        const shows = await page.eval<string>("document.body.innerText.slice(0, 300)");
        throw new Error(`never showed "${text}", but: ${shows}`);
      };
      const now = () => page.eval<number>("performance.now()");
      const nodes = () => page.eval<number>("document.querySelectorAll('*').length");
      const long = () => page.eval<number>("Math.max(0, ...__long.splice(0))");

      await page.send("Page.navigate", { url: `http://127.0.0.1:${host.port}/` });
      await Bun.sleep(300);
      add("first visit: shown", await when("Your Server"));
      const fields = await page.eval<{ x: number; y: number }[]>(
        `[...document.querySelectorAll("input,textarea")].map(e => { const b = e.getBoundingClientRect(); return { x: b.left + 20, y: b.top + b.height / 2 }; })`,
      );
      for (const [i, text] of [`http://127.0.0.1:${api.port}`, "lofu_test"].entries()) {
        await page.click(fields[i]?.x ?? 0, fields[i]?.y ?? 0);
        await page.send("Input.insertText", { text });
      }
      // As long as anyone takes to type them.
      await Bun.sleep(1500);
      await long();
      let t = await now();
      await page.clickText("Connect");
      add("first sync: library shown", (await when("Collection latency 0")) - t);
      await Bun.sleep(2500);
      add("first sync: longest task", await long());
      add("first sync: DOM elements", await nodes());

      await page.send("Page.reload");
      await Bun.sleep(300);
      add("later launch: library shown", await when("Collection latency 0"));
      await Bun.sleep(1500);
      add("later launch: longest task", await long());

      t = await now();
      await page.clickText("All bookmarks");
      add("list opened", (await when(", part ")) - t);
      await Bun.sleep(500);
      t = await now();
      await page.clickText(", part ");
      add("article opened", (await when("Paragraph 1 with")) - t);
    } catch (e) {
      console.log(page.console.slice(-5).join("\n"));
      throw e;
    } finally {
      await page.close();
      rmSync(profile, { recursive: true, force: true });
    }
  }
  console.log(dir);
  for (const [name, xs] of Object.entries(got))
    console.log(`  ${name.padEnd(30)} ${String(med(xs)).padStart(6)}   (${xs})`);
  host.stop(true);
}
api.stop(true);
process.exit(0);
