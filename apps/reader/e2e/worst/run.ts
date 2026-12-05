/**
 * Renders the library with each of `fixtures.ts`'s datasets (demo, worst,
 * empty, one, huge) in Chrome and writes the pictures to
 * e2e/screens/worst/. The dev-only switch between them: name a state to
 * render only it.
 *
 *   bun e2e/worst/run.ts [demo|worst|empty|one|huge]
 *
 * Needs LLVM's clang for the web build (Homebrew's `llvm`) and Chrome.
 */
import { copyFileSync, mkdirSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";

const here = import.meta.dir;
const app = join(here, "../..");
// Named *.e2e.tsx so a plain `nsh test` (headless) leaves it alone; nsh runs
// *.test.tsx files, so it runs from a copy.
const copy = join(here, "worst.test.tsx");
copyFileSync(join(here, "worst.e2e.tsx"), copy);
mkdirSync(join(app, "e2e/screens/worst"), { recursive: true });

const llvm = Bun.spawnSync(["brew", "--prefix", "llvm"]).stdout.toString().trim();
const chrome = process.env.CHROME ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const nsh = Bun.which("nsh") ?? join(process.env.HOME ?? "", ".local/bin/nsh");
const state = process.argv[2];
const run = Bun.spawnSync(
  [
    nsh,
    "test",
    "e2e/worst/worst.test.tsx",
    "--target",
    "web",
    "--browser",
    chrome,
    ...(state ? ["--filter", state.includes(":") ? state : `${state}:`] : []),
  ],
  {
    cwd: app,
    stdio: ["inherit", "inherit", "inherit"],
    env: { ...process.env, PATH: `${llvm}/bin:${process.env.PATH}` },
  },
);
rmSync(copy, { force: true });
console.log(`screenshots: ${join(dirname(copy), "../screens/worst")}`);
process.exit(run.exitCode ?? 1);
