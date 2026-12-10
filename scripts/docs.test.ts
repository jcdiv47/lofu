/**
 * The checkable claims in the repo's Markdown, checked: every file or folder a
 * doc names exists, every `bun run` script it shows is defined, every
 * UPPER_SNAKE name it quotes (env vars, error codes, CI secrets) is used by
 * code or config, and the nsh version it states is the one CI builds with.
 * A doc that drifts fails here instead of misleading its next reader.
 */
import { describe, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";

const ROOT = resolve(import.meta.dir, "..");
const tracked = Bun.spawnSync(["git", "ls-files"], { cwd: ROOT })
  .stdout.toString()
  .split("\n")
  .filter(Boolean);
const docs = tracked.filter(
  (f) => f.endsWith(".md") && !/LICENSE|NOTICES/.test(f) && !f.includes("node_modules"),
);
const read = (f: string) => readFileSync(join(ROOT, f), "utf8");

/** Backticked spans and relative link targets, with the doc they're in. */
function mentions(doc: string): string[] {
  const text = read(doc).replace(/```[\s\S]*?```/g, (block) =>
    // Code blocks: keep only `bun …`/`nsh …` lines' file arguments, not output or comments.
    block
      .split("\n")
      .map((l) => l.split(" #")[0])
      .join("\n"),
  );
  const spans = [...text.matchAll(/`([^`\n]+)`/g)].map((m) => m[1]!);
  const links = [...text.matchAll(/\]\(([^)\s#]+)(?:#[^)]*)?\)/g)].map((m) => m[1]!);
  return [...spans, ...links];
}

/** Build output and per-machine places a doc may name that git never has. */
const UNTRACKED =
  /(^|\/)(\.nsh|[\w-]+\.app|target|data|\.output|\.wxt|screens|backups|node_modules)(\/|$)/;

const looksLikePath = (s: string) =>
  /^[\w.@\-/]+$/.test(s) &&
  !/^[/-]/.test(s) &&
  (s.includes("/") ||
    /\.(ts|tsx|rs|md|json|ya?ml|sh|toml|swift|java|html|css|png|service|timer|lock)$/.test(s));

/** Spans shaped like paths that name something else: an image, a module, a MIME type. */
const NOT_PATHS = new Set(["chromedp/headless-shell", "lofu/native", "text/plain"]);

const gitIgnored = (p: string) =>
  Bun.spawnSync(["git", "check-ignore", "-q", "--no-index", p], { cwd: ROOT }).success;

/** Whether code or config (not another doc) names it: an optional local file a script picks up. */
const usedByCode = (s: string) =>
  Bun.spawnSync(["git", "grep", "-q", "-F", s, "--", ":!*.md"], { cwd: ROOT }).success;

/** Variables other tools read (the Android NDK's), which no file here needs to. */
const OTHER_TOOLS_ENV = new Set(["ANDROID_NDK_HOME"]);

function exists(doc: string, p: string): boolean {
  const clean = p.replace(/\/$/, "");
  if (UNTRACKED.test(clean) || NOT_PATHS.has(clean) || gitIgnored(clean)) return true;
  if (existsSync(join(ROOT, dirname(doc), clean)) || existsSync(join(ROOT, clean))) return true;
  // Docs name files by their path within an app (`lib/store.ts`, `extract/figures.ts`).
  if (tracked.some((f) => f.endsWith(`/${clean}`) || f.includes(`/${clean}/`))) return true;
  return usedByCode(clean.split("/").pop()!);
}

describe.each(docs)("%s", (doc) => {
  test("every file and folder it names exists", () => {
    const missing = mentions(doc)
      .filter(looksLikePath)
      .filter((m) => !/^[\w-]+\.(com|cn|tv|io|dev|ink|net|org|sh|ts\.net)$/.test(m)) // hosts
      .filter((m) => !/^\d|^v\d|\.\.\.|^[\w-]+\.[\w-]+\.[\w-]+$/.test(m)) // versions, bundle ids
      .filter((m) => !exists(doc, m));
    expect(missing, `${doc} names paths that don't exist`).toEqual([]);
  });

  test("every `bun run` script it shows is defined", () => {
    const missing: string[] = [];
    for (const m of read(doc).matchAll(/bun run (?:--cwd ([\w/.-]+) )?([\w:-]+)/g)) {
      const dir = m[1] ?? ".";
      const pkg = join(ROOT, dir, "package.json");
      const scripts = existsSync(pkg) ? (JSON.parse(readFileSync(pkg, "utf8")).scripts ?? {}) : {};
      // `bun run check`, `bun run reader:web`, … but not `bun run src/x.ts`.
      if (!(m[2]! in scripts) && !m[2]!.includes(".")) missing.push(m[0]);
    }
    expect(missing, `${doc} runs scripts no package.json defines`).toEqual([]);
  });

  test("every UPPER_SNAKE name it quotes is used outside the docs", () => {
    const names = new Set(
      mentions(doc).flatMap((m) =>
        [...m.matchAll(/\b[A-Z][A-Z0-9]*_[A-Z0-9_]+\b/g)].map((x) => x[0]),
      ),
    );
    const unused = [...names].filter(
      (n) =>
        !OTHER_TOOLS_ENV.has(n) &&
        !tracked.some((f) => f.startsWith(n)) && // a file's name (THIRD_PARTY_NOTICES)
        !Bun.spawnSync(["git", "grep", "-q", "-w", n, "--", ":!*.md"], { cwd: ROOT }).success,
    );
    expect(unused, `${doc} quotes names no code or config uses`).toEqual([]);
  });
});

test("the docs state the nsh version CI builds with", () => {
  const ci = read(".github/workflows/ci.yml").match(/NSH_VERSION: v([\d.]+)/)![1]!;
  const claims = docs.flatMap((d) =>
    [...read(d).matchAll(/\((?:nsh|Native Shell) ([\d.]+)\)|Native Shell \*\*([\d.]+)\*\*/g)].map(
      (m) => ({ doc: d, version: (m[1] ?? m[2])! }),
    ),
  );
  for (const c of claims) expect(c.version, `${c.doc} says nsh ${c.version}`).toBe(ci);
});
