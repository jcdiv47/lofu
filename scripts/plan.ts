/** Which checks a change needs, from the files it touches (used by check.ts). */
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";

const ROOT = resolve(import.meta.dir, "..");

/** `screens`: where the step writes screenshots, which check.ts lists if this run wrote any. */
export type Step = { name: string; run: string[]; screens?: string };

/**
 * The files under packages/shared an app loads at run time (value imports,
 * followed through shared). Type-only imports are typecheck's business, so a
 * change to the API's schemas doesn't rebuild the reader (a cold nsh build
 * takes about 30 minutes).
 */
export function sharedFilesUsedBy(app: string): string[] {
  const shared = join(ROOT, "packages/shared/src");
  const sources = (dir: string): string[] =>
    readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
      const p = join(dir, e.name);
      if (e.isDirectory()) return /^(node_modules|\.|e2e$)/.test(e.name) ? [] : sources(p);
      return /\.tsx?$/.test(e.name) ? [p] : [];
    });
  const re = /^\s*(?:import|export)\s+(?!type\s)[^;]*?from\s+["']([^"']+)["']/gm;
  const resolveSpec = (from: string, spec: string) => {
    let p: string;
    if (spec.startsWith("@lofu/shared")) {
      const sub = spec.slice("@lofu/shared".length);
      p = join(shared, sub === "/url" ? "url" : sub === "/types" ? "schemas" : "index");
    } else if (spec.startsWith(".")) p = resolve(dirname(from), spec);
    else return null;
    p = p.replace(/\.tsx?$/, "");
    return p.startsWith(shared) ? `${p}.ts` : null;
  };
  const seen = new Set<string>();
  const stack: string[] = [];
  const visit = (file: string) => {
    for (const m of readFileSync(file, "utf8").matchAll(re)) {
      const f = resolveSpec(file, m[1]!);
      if (f && !seen.has(f)) {
        seen.add(f);
        stack.push(f);
      }
    }
  };
  for (const f of sources(join(ROOT, app))) visit(f);
  while (stack.length) visit(stack.pop()!);
  return [...seen].map((f) => relative(ROOT, f));
}

export function plan(changed: string[], all = false): Step[] {
  const touches = (...prefixes: string[]) =>
    all || changed.some((f) => prefixes.some((p) => f.startsWith(p)));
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
  if (touches("apps/extension/", ...sharedFilesUsedBy("apps/extension")))
    steps.push(
      { name: "extension build", run: ["bun", "run", "ext:build"] },
      {
        name: "extension e2e",
        run: ["bun", "run", "ext:e2e"],
        screens: "apps/extension/e2e/screens/",
      },
    );
  if (touches("apps/reader/", ...sharedFilesUsedBy("apps/reader")))
    steps.push({ name: "reader", run: ["bun", "run", "reader:test"] });
  return steps;
}

/** The CI jobs (.github/workflows/ci.yml) a pull request may skip. */
export type CiJobs = { cli: boolean; extension: boolean; reader: boolean; webImage: boolean };

/**
 * Which of them a change needs. Wider than `plan`: what every part depends on
 * (dependencies, CI itself, these scripts) runs them all, and so does an empty
 * list, which means the diff couldn't be read. Pushes to main skip nothing.
 */
export function ciJobs(changed: string[]): CiJobs {
  const touches = (...prefixes: string[]) =>
    changed.some((f) => prefixes.some((p) => f.startsWith(p)));
  const all =
    changed.length === 0 || touches(".github/", "scripts/", "package.json", "bun.lock", "tsconfig");
  const names = new Set(plan(changed, all).map((s) => s.name));
  const reader = names.has("reader");
  return {
    cli: names.has("cargo test"),
    // Its e2e drives the extension against the real server.
    extension: names.has("extension e2e") || touches("apps/server/", "packages/shared/"),
    reader,
    webImage: reader || touches("docker/", ".dockerignore", "design/logo/"),
  };
}
