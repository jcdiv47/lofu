/**
 * The architecture's invariants, as checks. Each test's failure message says
 * what the rule is and how to comply, so the rule needs no prose elsewhere.
 */
import { describe, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { migrations } from "../src/db/migrations.ts";
import { setupServer } from "./harness.ts";

const SRC = resolve(import.meta.dir, "../src");

function sourceFiles(dir = SRC): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const p = join(dir, e.name);
    if (e.isDirectory()) return sourceFiles(p);
    return p.endsWith(".ts") ? [p] : [];
  });
}
const rel = (p: string) => relative(SRC, p);
const read = (p: string) => readFileSync(p, "utf8");

/** Relative, value (not `import type`) imports of a file, resolved. */
function valueImports(file: string): string[] {
  const out: string[] = [];
  const re =
    /^\s*(import|export)\s+(?!type\s)[^;]*?from\s+["'](\.[^"']+)["']|import\(\s*["'](\.[^"']+)["']\s*\)/gm;
  for (const m of read(file).matchAll(re)) out.push(resolve(dirname(file), (m[2] ?? m[3])!));
  return out;
}
const importsSqlite = (file: string) =>
  /^\s*import\s+(?!type\s)[^;]*from\s+["']bun:sqlite["']/m.test(read(file));

describe("single writer: worker threads only compute", () => {
  const workerEntries = sourceFiles().flatMap((f) =>
    [...read(f).matchAll(/new Worker\(\s*new URL\(\s*["'](\.[^"']+)["']/g)].map((m) =>
      resolve(dirname(f), m[1]!),
    ),
  );

  test("there is a worker entry to check", () => {
    expect(workerEntries.length).toBeGreaterThan(0);
  });

  test("no module a worker loads can reach the database", () => {
    const seen = new Set<string>();
    const stack = [...workerEntries];
    while (stack.length) {
      const f = stack.pop()!;
      if (seen.has(f)) continue;
      seen.add(f);
      stack.push(...valueImports(f));
    }
    const offenders = [...seen].filter(
      (f) =>
        importsSqlite(f) ||
        rel(f).startsWith("db/") ||
        rel(f).startsWith("store/") ||
        rel(f) === "wire.ts",
    );
    expect(
      offenders.map(rel),
      "worker threads must never open or write the DB (seq order depends on one main-thread writer); " +
        "compute in the worker and write from the main thread",
    ).toEqual([]);
  });

  test("only db/ opens a Database", () => {
    const opens = sourceFiles().filter((f) => /new Database\(/.test(read(f)));
    expect(opens.map(rel).sort()).toEqual(["db/backup.ts", "db/index.ts"]);
  });

  test("admin scripts write only api_tokens and meta", () => {
    const admin = read(join(SRC, "admin.ts"));
    const writes = [
      ...admin.matchAll(/\b(INSERT\s+(?:OR\s+\w+\s+)?INTO|UPDATE|DELETE\s+FROM)\s+(\w+)/gi),
    ];
    expect(writes.map((m) => m[2]!).filter((t) => !["meta", "api_tokens"].includes(t))).toEqual([]);
    const stores = valueImports(join(SRC, "admin.ts"))
      .map(rel)
      .filter((f) => f.startsWith("store/"));
    expect(stores, "admin.ts may only use stores that write api_tokens").toEqual([
      "store/tokens.ts",
    ]);
  });
});

describe("prepared statements keep a bounded number of SQL shapes", () => {
  test("no SQL builds a placeholder list from data", () => {
    const bad: string[] = [];
    for (const f of sourceFiles()) {
      read(f)
        .split("\n")
        .forEach((line, i) => {
          if (/\bIN\s*\(\s*\$\{/i.test(line) || /\.map\(\s*\(\)\s*=>\s*["']\?["']\s*\)/.test(line))
            bad.push(`${rel(f)}:${i + 1}: ${line.trim()}`);
        });
    }
    expect(bad, "pass a list as one JSON parameter: `IN (SELECT value FROM json_each(?))`").toEqual(
      [],
    );
  });
});

describe("schema changes are append-only", () => {
  const LOCK = resolve(import.meta.dir, "../src/db/migrations.lock");
  const locked = read(LOCK).trim().split("\n");
  const hashes = migrations.map((m) => createHash("sha256").update(m).digest("hex").slice(0, 16));

  test("shipped migrations are unchanged", () => {
    const changed = locked.flatMap((h, i) => (hashes[i] === h ? [] : [`migration ${i + 1}`]));
    expect(
      changed,
      "a shipped migration was edited or removed; leave it as it is and append a new one",
    ).toEqual([]);
  });

  test("every migration is in the lock", () => {
    expect(
      hashes.slice(locked.length),
      `append these lines to src/db/migrations.lock:\n${hashes.slice(locked.length).join("\n")}`,
    ).toEqual([]);
  });
});

const { sys, api, base } = setupServer();
const doc = `<html><head><title>Seq</title></head><body><article><p>${"Words to read. ".repeat(40)}</p></article></body></html>`;

describe("every user-visible change bumps seq", () => {
  async function bookmark(path: string) {
    const r = await api("POST", "/v1/bookmarks?wait=true", {
      url: `${base}/seq/${path}`,
      html: doc,
    });
    return r.data as { id: string };
  }
  async function serverSeq() {
    return (await api("GET", "/v1/sync?since=0&limit=1")).data.serverSeq as number;
  }

  type Case = {
    /**
     * Sets up, calls `mark()` just before the write under test, makes it,
     * and names the bookmark whose seq it has to move.
     */
    run: (mark: () => Promise<void>) => Promise<{ status: number; bookmarkId?: string }>;
  };
  /**
   * Every non-GET operation in the OpenAPI document is listed: `Case` when
   * it changes what clients see, or a reason it doesn't. A new operation
   * fails "every write is classified" until it is added here.
   */
  const ops: Record<string, Case | string> = {
    "POST /v1/bookmarks": {
      run: async (mark) => {
        await mark();
        const r = await api("POST", "/v1/bookmarks", { url: `${base}/seq/new`, html: doc });
        return { status: r.status, bookmarkId: r.data.id };
      },
    },
    "POST /v1/bookmarks/lookup": "a read",
    "POST /v1/bookmarks/batch": {
      run: async (mark) => {
        const b = await bookmark("batch");
        await mark();
        const r = await api("POST", "/v1/bookmarks/batch", {
          ids: [b.id],
          patch: { favorite: true },
        });
        return { status: r.status, bookmarkId: b.id };
      },
    },
    "PATCH /v1/bookmarks/{id}": {
      run: async (mark) => {
        const b = await bookmark("patch");
        await mark();
        const r = await api("PATCH", `/v1/bookmarks/${b.id}`, { note: "n" });
        return { status: r.status, bookmarkId: b.id };
      },
    },
    "DELETE /v1/bookmarks/{id}": {
      run: async (mark) => {
        const b = await bookmark("delete");
        await mark();
        const r = await api("DELETE", `/v1/bookmarks/${b.id}`);
        return { status: r.status, bookmarkId: b.id };
      },
    },
    "POST /v1/bookmarks/{id}/refetch": {
      run: async (mark) => {
        const b = await bookmark("refetch");
        await mark();
        const r = await api("POST", `/v1/bookmarks/${b.id}/refetch?wait=true`, { html: doc });
        return { status: r.status, bookmarkId: b.id };
      },
    },
    "POST /v1/bookmarks/{id}/highlights": {
      run: async (mark) => {
        const b = await bookmark("hl-create");
        await mark();
        const r = await api("POST", `/v1/bookmarks/${b.id}/highlights`, {
          quote: "Words to read.",
        });
        return { status: r.status, bookmarkId: b.id };
      },
    },
    "PATCH /v1/highlights/{id}": {
      run: async (mark) => {
        const b = await bookmark("hl-patch");
        const h = await api("POST", `/v1/bookmarks/${b.id}/highlights`, {
          quote: "Words to read.",
        });
        await mark();
        const r = await api("PATCH", `/v1/highlights/${h.data.id}`, { note: "why" });
        return { status: r.status, bookmarkId: b.id };
      },
    },
    "DELETE /v1/highlights/{id}": {
      run: async (mark) => {
        const b = await bookmark("hl-delete");
        const h = await api("POST", `/v1/bookmarks/${b.id}/highlights`, {
          quote: "Words to read.",
        });
        await mark();
        const r = await api("DELETE", `/v1/highlights/${h.data.id}`);
        return { status: r.status, bookmarkId: b.id };
      },
    },
    "POST /v1/tags/rename": {
      run: async (mark) => {
        const r0 = await api("POST", "/v1/bookmarks", {
          url: `${base}/seq/tag`,
          html: doc,
          tags: ["old"],
        });
        await mark();
        const r = await api("POST", "/v1/tags/rename", { from: "old", to: "new" });
        return { status: r.status, bookmarkId: r0.data.id };
      },
    },
    "DELETE /v1/tags/{name}": {
      run: async (mark) => {
        const r0 = await api("POST", "/v1/bookmarks", {
          url: `${base}/seq/untag`,
          html: doc,
          tags: ["gone"],
        });
        await mark();
        const r = await api("DELETE", "/v1/tags/gone");
        return { status: r.status, bookmarkId: r0.data.id };
      },
    },
    "POST /v1/collections": {
      run: async (mark) => {
        await mark();
        return { status: (await api("POST", "/v1/collections", { name: "C" })).status };
      },
    },
    "PATCH /v1/collections/{id}": {
      run: async (mark) => {
        const c = await api("POST", "/v1/collections", { name: "P" });
        await mark();
        return {
          status: (await api("PATCH", `/v1/collections/${c.data.id}`, { name: "Q" })).status,
        };
      },
    },
    "DELETE /v1/collections/{id}": {
      run: async (mark) => {
        const c = await api("POST", "/v1/collections", { name: "D" });
        await mark();
        return { status: (await api("DELETE", `/v1/collections/${c.data.id}`)).status };
      },
    },
    "PATCH /v1/settings": "settings are fetched whole from /v1/settings, not synced",
    "POST /v1/import/raindrop": "each imported row is a POST /v1/bookmarks (covered above)",
  };

  test("every write is classified", async () => {
    const spec = (await api("GET", "/openapi.json")).data;
    const writes = Object.entries(spec.paths as Record<string, Record<string, unknown>>).flatMap(
      ([path, item]) =>
        Object.keys(item)
          .filter((m) => ["post", "put", "patch", "delete"].includes(m))
          .map((m) => `${m.toUpperCase()} ${path}`),
    );
    const missing = writes.filter((w) => !(w in ops));
    expect(
      missing,
      "classify each new write in invariants.test.ts: a case showing it bumps seq (and, for highlights, " +
        "the bookmark's seq via bookmarks.touch()), or why clients never see it",
    ).toEqual([]);
    expect(Object.keys(ops).filter((o) => !writes.includes(o))).toEqual([]);
  });

  for (const [op, c] of Object.entries(ops)) {
    if (typeof c === "string") continue;
    test(`${op} shows up in /v1/sync`, async () => {
      let before = -1;
      const { status, bookmarkId } = await c.run(async () => {
        before = await serverSeq();
      });
      expect(before, "the case must call mark()").toBeGreaterThanOrEqual(0);
      expect(status).toBeLessThan(300);
      const delta = (await api("GET", `/v1/sync?since=${before}`)).data;
      expect(delta.serverSeq).toBeGreaterThan(before);
      if (bookmarkId)
        expect(
          delta.bookmarks.map((b: { id: string }) => b.id),
          "the bookmark's seq must move too (highlights are in its search document: bookmarks.touch())",
        ).toContain(bookmarkId);
    });
  }
});

describe("SQL shapes don't grow with a list's length", () => {
  function recordSql() {
    const db = sys.ctx.db;
    const seen = new Set<string>();
    const q = db.query.bind(db);
    const p = db.prepare.bind(db);
    db.query = ((sql: string) => {
      seen.add(sql);
      return q(sql);
    }) as typeof db.query;
    db.prepare = ((sql: string, ...rest: []) => {
      seen.add(sql);
      return p(sql, ...rest);
    }) as typeof db.prepare;
    return {
      seen,
      stop: () => {
        db.query = q;
        db.prepare = p;
      },
    };
  }

  test("lists of 1 and of 20 run the same statements", async () => {
    const ids: string[] = [];
    for (let i = 0; i < 20; i++)
      ids.push(
        (await api("POST", "/v1/bookmarks", { url: `${base}/shape/${i}`, html: doc })).data.id,
      );
    const calls = async (n: number) => {
      const some = ids.slice(0, n);
      await api("GET", `/v1/bookmarks?ids=${some.join(",")}`);
      await api("GET", `/v1/bookmarks?tags=${some.map((_, i) => `t${i}`).join(",")}`);
      await api("POST", "/v1/bookmarks/lookup", {
        urls: some.map((_, i) => `${base}/shape/${i}`),
      });
      await api("POST", "/v1/bookmarks/batch", { ids: some, patch: { favorite: n > 1 } });
      await api("GET", `/v1/search?q=words&limit=${n}`);
      await api("PATCH", "/v1/settings", {
        skipDomains: some.map((_, i) => `skip${i}.example`),
      });
      await api("PATCH", "/v1/settings", { skipDomains: [] });
    };
    // Only the calls' own statements. The bookmarks' extraction jobs finish
    // outside the recording, and the search indexer (with Meilisearch, as in
    // CI) catches up and stops: it indexes whatever moved since its cursor,
    // so it would run inside one recording and not the other. Nothing later
    // in this file indexes.
    await sys.runner.idle();
    await sys.indexer?.flush();
    await sys.indexer?.stop();
    await calls(1); // statements prepared lazily on first use
    await sys.runner.idle();
    const one = recordSql();
    await calls(1);
    one.stop();
    await sys.runner.idle();
    const many = recordSql();
    await calls(20);
    many.stop();
    expect(
      [...many.seen].filter((s) => !one.seen.has(s)),
      "pass a list as one JSON parameter: `IN (SELECT value FROM json_each(?))`",
    ).toEqual([]);
  });
});

describe("extraction never stores junk as ok", () => {
  /**
   * A real page for each block-page signature in extract/blocked.ts. A new
   * signature fails "every signature has a real example" until its page is here.
   */
  const examples: [title: string, text: string][] = [
    ["验证", "环境异常 当前环境异常，完成验证后即可继续访问。"],
    ["Just a moment...", "Checking"],
    ["Attention Required! | Cloudflare", "Sorry, you have been blocked"],
    ["example.com", "Checking if the site connection is secure"],
    ["", "Enable JavaScript and cookies to continue"],
    ["", "请完成安全验证"],
    ["Sina Visitor System", ""],
    [
      "知乎",
      '{"error":{"message":"您当前请求存在异常，暂时限制本次访问。如有疑问，您可以通过手机摇一摇或登录后私信知乎小管家反馈。","code":40362}}',
    ],
    ["", "Our systems have detected unusual traffic from your computer network."],
  ];

  test("every signature has a real example", async () => {
    const { SIGNATURES } = await import("../src/extract/blocked.ts");
    const hit = (re: RegExp) => examples.some(([t, x]) => re.test(`${t}\n${x}`));
    expect(
      SIGNATURES.filter(([re]) => !hit(re)).map(([re, label]) => `${label}: ${re}`),
      "add the page that made you write the signature to `examples`",
    ).toEqual([]);
  });

  test("each example is detected, and the same text in a long article is not", async () => {
    const { detectBlockPage } = await import("../src/extract/blocked.ts");
    for (const [t, x] of examples) expect(detectBlockPage(t, x), `${t} ${x}`).not.toBeNull();
    for (const [t, x] of examples)
      expect(detectBlockPage(t, `${x} ${"An article about it. ".repeat(40)}`)).toBeNull();
  });
});

describe("API shapes live in packages/shared/src/schemas.ts", () => {
  test("every JSON request and 2xx response is a named schema", async () => {
    const spec = (await api("GET", "/openapi.json")).data;
    const inline: string[] = [];
    for (const [path, item] of Object.entries<Record<string, any>>(spec.paths))
      for (const [method, op] of Object.entries<any>(item)) {
        const req = op.requestBody?.content?.["application/json"]?.schema;
        if (req && !req.$ref) inline.push(`${method.toUpperCase()} ${path} request`);
        for (const [code, r] of Object.entries<any>(op.responses ?? {})) {
          const s = r.content?.["application/json"]?.schema;
          if (code.startsWith("2") && s && !s.$ref)
            inline.push(`${method.toUpperCase()} ${path} ${code}`);
        }
      }
    expect(
      inline,
      "define the body in packages/shared/src/schemas.ts with .meta({ id }); the OpenAPI document and clients use it from there",
    ).toEqual([]);
  });

  test("the server names no schemas of its own", () => {
    const named = sourceFiles().filter((f) => /\.meta\(\{\s*id:/.test(read(f)));
    expect(named.map(rel), "named API schemas belong in packages/shared/src/schemas.ts").toEqual(
      [],
    );
  });
});
