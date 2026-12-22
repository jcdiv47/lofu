/**
 * Times the app over a large library (`library.ts`): headless, or on the
 * booted simulator.
 *
 *   bun e2e/perf/run.ts [ios]
 */
import { copyFileSync, rmSync } from "node:fs";
import { join } from "node:path";

const ios = process.argv[2] === "ios";
// Named *.e2e.tsx so a plain `nsh test` leaves it alone: it runs from a copy.
const copy = join(import.meta.dir, "perf.test.tsx");
copyFileSync(join(import.meta.dir, ios ? "platform.e2e.tsx" : "headless.e2e.tsx"), copy);
const run = Bun.spawnSync(
  ["nsh", "test", "--release", "e2e/perf/perf.test.tsx", ...(ios ? ["--target", "ios"] : [])],
  { cwd: join(import.meta.dir, "../.."), stdio: ["inherit", "inherit", "inherit"] },
);
rmSync(copy, { force: true });
process.exit(run.exitCode ?? 1);
