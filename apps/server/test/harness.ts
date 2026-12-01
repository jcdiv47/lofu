import { afterAll, beforeAll } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createApp } from "../src/app.ts";
import { type Config, config } from "../src/config.ts";
import { wire } from "../src/wire.ts";
import { startFixtureServer } from "./fixtures.ts";

/**
 * Boots a full in-memory server (real workers, real Meilisearch when
 * MEILI_URL is set, local fixture site) and tears it down after the file.
 */
export function setupServer(overrides: Partial<Config> = {}) {
  const site = startFixtureServer();
  const base = `http://localhost:${site.port}`;
  const withSearch = Boolean(process.env.MEILI_URL);
  const imageCacheDir = mkdtempSync(join(tmpdir(), "lofu-images-"));
  const sys = wire({
    ...config,
    dbPath: ":memory:",
    imageCacheDir,
    authDisabled: false,
    extractWorkers: 2,
    fetchHostIntervalMs: 0, // every fixture URL is on one host
    browser: "off",
    fetchPrivate: true, // the fixture site is on localhost
    meiliUrl: withSearch ? (process.env.MEILI_URL as string) : "",
    meiliIndex: `test_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`,
    ...overrides,
  });
  const app = createApp(sys.ctx);
  const { token } = sys.ctx.tokens.create("test");

  async function api(
    method: string,
    path: string,
    body?: unknown,
    headers: Record<string, string> = {},
  ) {
    const raw = typeof body === "string";
    const res = await app.request(path, {
      method,
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": raw ? "text/csv" : "application/json",
        ...headers,
      },
      body: body === undefined ? undefined : raw ? body : JSON.stringify(body),
    });
    const text = await res.text();
    let data: any = text;
    try {
      data = text ? JSON.parse(text) : null;
    } catch {}
    return { status: res.status, data, res };
  }

  // Tests stay off the internet: a background job probing a real image host
  // (sinaimg.cn in the Weibo fixtures) kept `runner.idle()` waiting in CI
  // until the probe timed out, failing the tests that came after it.
  const realFetch = globalThis.fetch;
  const offline = Object.assign((input: string | URL | Request, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : input);
    if (url.hostname === "localhost" || url.hostname === "127.0.0.1") return realFetch(input, init);
    return Promise.reject(new Error(`tests don't fetch from the internet: ${url.href}`));
  }, realFetch) as typeof fetch;

  beforeAll(() => {
    globalThis.fetch = offline;
    return sys.start();
  });
  afterAll(async () => {
    if (withSearch && sys.indexer) {
      await fetch(`${process.env.MEILI_URL}/indexes/${sys.indexer.index}`, {
        method: "DELETE",
        headers: { authorization: `Bearer ${process.env.MEILI_MASTER_KEY}` },
      });
    }
    await sys.stop();
    globalThis.fetch = realFetch;
    site.stop(true);
    rmSync(imageCacheDir, { recursive: true, force: true });
  });

  return { sys: Object.assign(sys, { app, token }), app, api, base, withSearch };
}
