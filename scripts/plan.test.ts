import { expect, test } from "bun:test";
import { ciJobs, plan } from "./plan.ts";

const names = (changed: string[]) => plan(changed).map((s) => s.name);

test("every change gets lint, typecheck and the Bun tests", () => {
  expect(names([])).toEqual(["lint", "typecheck", "bun test"]);
});

// An agent changing the API's schemas ran the reader's cold nsh build
// (~30 min) and timed out before fixing its lint error.
test("the API's schemas are typecheck's business, not the apps'", () => {
  expect(names(["packages/shared/src/schemas.ts"])).toEqual(["lint", "typecheck", "bun test"]);
});

test("a shared module an app loads runs that app's checks", () => {
  expect(names(["packages/shared/src/query.ts"])).toContain("reader");
  expect(names(["packages/shared/src/query.ts"])).not.toContain("extension e2e");
  expect(names(["packages/shared/src/url.ts"])).toEqual(
    expect.arrayContaining(["reader", "extension e2e"]),
  );
});

test("each part's own files run its checks", () => {
  expect(names(["apps/reader/App.tsx"])).toContain("reader");
  expect(names(["apps/extension/lib/api.ts"])).toContain("extension e2e");
  expect(names(["crates/lofu-cli/src/main.rs"])).toContain("cargo test");
  expect(names(["skills/lofu/SKILL.md"])).toContain("cargo test");
});

test("a pull request runs only the CI jobs its files can affect", () => {
  const none = { cli: false, extension: false, reader: false, webImage: false };
  const all = { cli: true, extension: true, reader: true, webImage: true };
  expect(ciJobs(["README.md"])).toEqual(none);
  expect(ciJobs(["apps/server/src/app.ts"])).toEqual({ ...none, extension: true });
  expect(ciJobs(["crates/lofu-cli/src/main.rs"])).toEqual({ ...none, cli: true });
  expect(ciJobs(["apps/reader/App.tsx"])).toEqual({ ...none, reader: true, webImage: true });
  expect(ciJobs(["docker/web.Dockerfile"])).toEqual({ ...none, webImage: true });
  // Shared inputs, CI itself, and an unreadable diff skip nothing.
  for (const f of ["bun.lock", "package.json", ".github/workflows/ci.yml", "scripts/plan.ts"])
    expect(ciJobs([f])).toEqual(all);
  expect(ciJobs([])).toEqual(all);
});
