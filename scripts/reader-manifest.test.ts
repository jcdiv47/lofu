/**
 * Settings of the reader's release that live in two places and break the
 * build or the upload when they disagree. (Bun runs this; apps/reader's own
 * tests are nsh's.)
 */
import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join, resolve } from "node:path";

const READER = resolve(import.meta.dir, "../apps/reader");
const manifest = JSON.parse(readFileSync(join(READER, "nsh.json"), "utf8"));

test("the share extension's build targets the iOS the app's Info.plist states", () => {
  // nsh's Info.plist would say 15.0; App Store Connect rejects a mismatch with
  // the binaries (ITMS-90208), and without the target they link for iOS 10.
  const pkg = readFileSync(join(READER, "share/package.ts"), "utf8");
  const built = pkg.match(/const minimumOS = "([\d.]+)"/)?.[1];
  expect(built).toBeDefined();
  expect(manifest.ios.infoPlist.MinimumOSVersion).toBe(built);
});

test("iOS and macOS are one App Store record (universal purchase)", () => {
  expect(manifest.store.ios.appId).toBe(manifest.store.macos.appId);
});

test("the share sheet is allowed and built in wherever the app uses it", () => {
  const uses = Bun.spawnSync(["git", "grep", "-l", "-w", "Share", "--", "*.tsx", "*.ts"], {
    cwd: READER,
  }).stdout.toString();
  if (!uses.trim()) return;
  expect(manifest.capabilities.share).toBe(true);
  expect(manifest.dependencies["nsh-extra"].features).toContain("share");
});
