#!/usr/bin/env bun
/**
 * Runs every check the change needs, picked from the files it touches
 * (against the merge base with origin/main, plus uncommitted and untracked
 * files). `--all` runs everything.
 *
 *   bun run check [--all]
 */
import { $ } from "bun";

const all = process.argv.includes("--all");
const base = (await $`git merge-base HEAD origin/main`.nothrow().quiet().text()).trim() || "HEAD";
const changed = [
  ...(await $`git diff --name-only ${base}`.quiet().text()).split("\n"),
  ...(await $`git ls-files --others --exclude-standard`.quiet().text()).split("\n"),
].filter(Boolean);
const touches = (...prefixes: string[]) =>
  all || changed.some((f) => prefixes.some((p) => f.startsWith(p)));

type Step = { name: string; run: string[]; screens?: string };
const steps: Step[] = [
  { name: "lint", run: ["bun", "run", "lint"] },
  { name: "typecheck", run: ["bun", "run", "typecheck"] },
  { name: "bun test", run: ["bun", "test"] },
];
if (touches("crates/", "skills/", "Cargo"))
  steps.push(
    { name: "cargo fmt", run: ["cargo", "fmt", "--check", "-p", "lofu-cli"] },
    {
      name: "clippy",
      run: ["cargo", "clippy", "-p", "lofu-cli", "--all-targets", "--", "-D", "warnings"],
    },
    { name: "cargo test", run: ["cargo", "test", "-p", "lofu-cli"] },
  );
if (touches("apps/extension/", "packages/shared/"))
  steps.push(
    { name: "extension build", run: ["bun", "run", "ext:build"] },
    {
      name: "extension e2e",
      run: ["bun", "run", "ext:e2e"],
      screens: "apps/extension/e2e/screens/",
    },
  );
if (touches("apps/reader/", "packages/shared/"))
  steps.push({ name: "reader", run: ["bun", "run", "reader:test"] });

const failed: string[] = [];
for (const s of steps) {
  console.error(`\n── ${s.name}: ${s.run.join(" ")}`);
  const p = Bun.spawnSync(s.run, { stdio: ["inherit", "inherit", "inherit"] });
  if (p.exitCode !== 0) failed.push(s.name);
}

const screens = steps.flatMap((s) => (s.screens && !failed.includes(s.name) ? [s.screens] : []));
if (touches("apps/reader/"))
  screens.push(
    "apps/reader/e2e/screens/ (after `bun apps/reader/e2e/web.ts`; see apps/reader/README.md)",
  );
const summary = failed.length
  ? `FAILED: ${failed.join(", ")}`
  : `ok: ${steps.map((s) => s.name).join(", ")}`;
console.error(`\n${summary}`);
if (screens.length)
  console.error(
    `UI regressions don't fail assertions; look at the screenshots in:\n  ${screens.join("\n  ")}`,
  );
process.exit(failed.length ? 1 : 0);
