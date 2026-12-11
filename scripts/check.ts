#!/usr/bin/env bun
/**
 * Runs every check the change needs, picked from the files it touches
 * (against the merge base with origin/main, plus uncommitted and untracked
 * files; see plan.ts).
 *
 *   bun run check [--all] [--plan]   (--all: every check; --plan: list them, run none)
 */
import { readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import { $ } from "bun";
import { plan } from "./plan.ts";

const base = (await $`git merge-base HEAD origin/main`.nothrow().quiet().text()).trim() || "HEAD";
const changed = [
  ...(await $`git diff --name-only ${base}`.quiet().text()).split("\n"),
  ...(await $`git ls-files --others --exclude-standard`.quiet().text()).split("\n"),
].filter(Boolean);
const steps = plan(changed, process.argv.includes("--all"));

if (process.argv.includes("--plan")) {
  for (const s of steps) console.log(`${s.name}: ${s.run.join(" ")}`);
  process.exit(0);
}

const started = Date.now();
/** Screenshots this run wrote (older ones are some other run's). */
const fresh = (dir: string): string[] => {
  try {
    return readdirSync(dir, { recursive: true, encoding: "utf8" })
      .map((f) => join(dir, f))
      .filter((f) => f.endsWith(".png") && statSync(f).mtimeMs >= started);
  } catch {
    return [];
  }
};

const failed: string[] = [];
for (const s of steps) {
  console.error(`\n── ${s.name}: ${s.run.join(" ")}`);
  const p = Bun.spawnSync(s.run, { stdio: ["inherit", "inherit", "inherit"] });
  if (p.exitCode !== 0) failed.push(s.name);
}

const summary = failed.length
  ? `FAILED: ${failed.join(", ")}`
  : `ok: ${steps.map((s) => s.name).join(", ")}`;
console.error(`\n${summary}`);
const shots = steps.flatMap((s) => (s.screens ? fresh(s.screens) : []));
if (shots.length)
  console.error(
    `UI regressions don't fail assertions; look at these screenshots:\n  ${shots.join("\n  ")}`,
  );
process.exit(failed.length ? 1 : 0);
