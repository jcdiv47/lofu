import { open, test } from "nsh/test";
import { fresh, network, saved, server } from "./library";

/**
 * Times the app headless over a large library, on a manual clock, so a
 * step's time is the work it took. On macOS every step carries about 100 ms
 * of the harness's own (`mac.noop`).
 */
type App = Awaited<ReturnType<typeof open>>;
const mac = { platform: "macos" as const, width: 1200, height: 800 };
const clock = { time: new Date("2026-12-01T12:00:00Z") };
const ROUNDS = 5;
const med = (xs: number[]) => [...xs].sort((a, b) => a - b)[xs.length >> 1]!;
const results = new Map<
  string,
  { ms: number[]; items: number[]; ops: number[]; layouts: number[] }
>();
const rec = (name: string, ms: number, items = 0, ops = 0, layouts = 0) => {
  const r = results.get(name) ?? { ms: [], items: [], ops: [], layouts: [] };
  r.ms.push(ms);
  r.items.push(items);
  r.ops.push(ops);
  r.layouts.push(layouts);
  results.set(name, r);
};
const m = async (app: App, name: string, f: () => Promise<unknown>) => {
  const c0 = app.workCounts();
  const t = Date.now();
  await f();
  const ms = Date.now() - t;
  const c1 = app.workCounts();
  rec(name, ms, c1.mountItems - c0.mountItems, c1.ops - c0.ops, c1.layouts - c0.layouts);
};
const report = () => {
  for (const [n, r] of results)
    console.log(
      `PERF ${n.padEnd(24)} ms med=${med(r.ms)} min=${Math.min(...r.ms)} max=${Math.max(...r.ms)} items=${med(r.items)} ops=${med(r.ops)} layouts=${med(r.layouts)}`,
    );
  results.clear();
};
test("mac", async () => {
  for (let k = 0; k < ROUNDS; k++) {
    server.change = false;
    const t = Date.now();
    const app = await open("../../App.tsx", { storage: saved, ...mac, clock, network });
    await app.waitFor("id:collection-c3", { timeout: 60_000 });
    const c = app.workCounts();
    rec("mac.launch", Date.now() - t, c.mountItems, c.ops, c.layouts);
    await app.clock!.runFor(2000);
    await m(app, "mac.noop", () => app.clock!.fastForward(1));
    await m(app, "mac.source", () => app.press("id:collection-c3"));
    await m(app, "mac.source-all", () => app.press("id:source-all"));
    await m(app, "mac.sync-idle", () => app.clock!.fastForward(300_000));
    await m(app, "mac.persist-idle", () => app.clock!.fastForward(2_000));
    server.change = true;
    await m(app, "mac.sync-one", () => app.clock!.fastForward(300_000));
    await m(app, "mac.persist-one", () => app.clock!.fastForward(2_000));
    await m(app, "mac.scroll-6000", () => app.scroll("id:library-list", 6000));
    await app.press("id:collection-c3");
    const card = app.texts().find((x) => /, part \d+$/.test(x))!;
    await m(app, "mac.open-article", async () => {
      await app.press(`text:${card}`);
      await app.waitFor("id:article");
    });
    await m(app, "mac.favorite", () =>
      app.press(
        app.shows("label:Add to favorites")
          ? "label:Add to favorites"
          : "label:Remove from favorites",
      ),
    );
  }
  report();
}, 120_000);
test("phone", async () => {
  for (let k = 0; k < ROUNDS; k++) {
    server.change = false;
    const t = Date.now();
    const app = await open("../../App.tsx", { storage: saved, clock, network });
    await app.waitFor("text:Collection latency 0", { timeout: 60_000 });
    const c = app.workCounts();
    rec("phone.launch", Date.now() - t, c.mountItems, c.ops, c.layouts);
    await app.clock!.runFor(2000);
    await m(app, "phone.open-all", () => app.press("id:source-all"));
    await m(app, "phone.scroll-6000", () => app.scroll("id:library-list", 6000));
    server.change = true;
    await m(app, "phone.sync-one", () => app.clock!.fastForward(300_000));
    const row = app.texts().find((x) => /, part \d+$/.test(x))!;
    await m(app, "phone.open-article", async () => {
      await app.press(`text:${row}`);
      await app.waitFor("id:article");
    });
  }
  report();
}, 120_000);
test("first sync", async () => {
  for (let k = 0; k < ROUNDS; k++) {
    server.change = false;
    const t = Date.now();
    const app = await open("../../App.tsx", { storage: fresh, ...mac, clock, network });
    await app.waitFor("text:2,940 bookmarks", { timeout: 60_000 });
    rec("mac.first-sync", Date.now() - t, app.workCounts().mountItems);
  }
  report();
}, 120_000);
