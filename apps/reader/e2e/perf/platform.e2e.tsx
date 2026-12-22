import { open, test } from "nsh/test";
import { fresh, network, saved } from "./library";

/** Times the app on a real platform (`--target ios` or `web`), views and all. */
const ROUNDS = 3;
const med = (xs: number[]) => [...xs].sort((a, b) => a - b)[xs.length >> 1];

for (const [name, storage] of [
  ["launch", saved],
  ["first-sync", fresh],
] as const) {
  test(name, async () => {
    const shown: number[] = [];
    const opened: number[] = [];
    for (let k = 0; k < ROUNDS; k++) {
      let t = Date.now();
      const app = await open("../../App.tsx", { storage, network });
      await app.waitFor("text:Collection latency 0", { timeout: 60_000 });
      shown.push(Date.now() - t);
      await app.wait(800);
      t = Date.now();
      await app.press("id:source-all");
      await app.waitFor("id:library-list");
      opened.push(Date.now() - t);
    }
    console.log(
      `PERF ${name}: shown ${med(shown)} ms (${shown}), list ${med(opened)} ms (${opened})`,
    );
  }, 240_000);
}
