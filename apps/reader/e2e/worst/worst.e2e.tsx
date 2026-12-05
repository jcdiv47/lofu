/**
 * The library with worst-case data: every state of `fixtures.ts` (demo,
 * worst, empty, one, huge) at a phone's width, the narrowest phone's, and a
 * wide window's, in light and dark. Look at the pictures: layout breaks don't
 * fail assertions.
 *
 *   cd apps/reader && PATH="$(brew --prefix llvm)/bin:$PATH" \
 *     nsh test --target web --browser "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" e2e/worst/worst.e2e.tsx
 *
 * Screenshots land in e2e/screens/worst/<state>-<layout>-<what>.png.
 */
import { type App, expect, open, test } from "nsh/test";
import { LONG_COLLECTION, LONG_TAG, S, type State, states } from "./fixtures";

const saved = { storage: { server: S, token: "lofu_test" } };
const shot = (app: App, name: string) => app.screenshot(`e2e/screens/worst/${name}.png`);
const settle = (app: App) => app.wait(400);

const launch = (state: State, width: number, height: number, dark = false) =>
  open("../../App.tsx", {
    ...saved,
    width,
    height,
    colorScheme: dark ? "dark" : "light",
    network: { [`GET ${S}/v1/sync*`]: { body: states[state] } },
  });

const phone = async (state: State, width: number, tag: string, dark = false) => {
  const app = await launch(state, width, 844, dark);
  await app.waitFor("id:source-all");
  await settle(app);
  await shot(app, `${state}-${tag}-home`);
  await app.press("id:source-all");
  await app.waitFor("id:view-button");
  await settle(app);
  await shot(app, `${state}-${tag}-list`);
  if (state === "worst") {
    // Escape is Back on a phone: the menus close themselves on a choice.
    const view = async (v: string) => {
      await app.press("id:view-button");
      await app.press(`id:view-${v}`);
      await settle(app);
      await shot(app, `${state}-${tag}-${v}`);
    };
    await view("cards");
    await view("headlines");
    // Every filter at once: the chips over the list.
    for (const f of ["favorite", "highlights", "note"]) {
      await app.press("id:filter-button");
      await app.press(`id:filter-${f}`);
      if (app.shows(`id:filter-${f}`)) await app.press("id:filter-button");
    }
    await settle(app);
    await shot(app, `${state}-${tag}-filtered`);
    // The long collection's own page: its name in the header.
    await app.back();
    await app.waitFor("id:source-all");
    await app.press(`text:${LONG_COLLECTION}`);
    await app.waitFor("id:view-button");
    await settle(app);
    await shot(app, `${state}-${tag}-collection`);
  }
};

const desktop = async (state: State, dark = false, width = 1200) => {
  const tag = `desktop${dark ? "-dark" : ""}${width === 1200 ? "" : `-${width}`}`;
  const app = await launch(state, width, 800, dark);
  await app.waitFor("id:source-all");
  await settle(app);
  await shot(app, `${state}-${tag}-cards`);
  if (state !== "worst") return;
  for (const view of ["list", "headlines", "moodboard"]) {
    await app.press("id:view-button");
    await app.press(`id:view-${view}`);
    await app.keyboard.press("escape");
    await settle(app);
    await shot(app, `${state}-${tag}-${view}`);
  }
  await app.press("id:view-button");
  await app.press("id:view-cards");
  await app.keyboard.press("escape");
  // The long collection, then a filter of every toggle.
  await app.press("id:collection-c-long");
  await settle(app);
  await shot(app, `${state}-${tag}-collection`);
  await app.press("id:search-filters");
  await settle(app);
  await shot(app, `${state}-${tag}-search-panel`);
  // Every toggle and the longest tag: the chips under the toolbar.
  for (const t of ["Favorites", "With highlights", "With a note", `#${LONG_TAG}`]) {
    if (!app.shows(`text:${t}`)) await app.press("id:search-filters");
    await app.press(`id:search-suggestions >> text:${t}`);
  }
  await app.keyboard.press("escape");
  await settle(app);
  await shot(app, `${state}-${tag}-filtered`);
};

for (const state of Object.keys(states) as State[]) {
  test(`${state}: phone`, () => phone(state, 390, "phone"));
  test(`${state}: wide window`, () => desktop(state));
}
test("worst: the narrowest phone", () => phone("worst", 320, "phone320"));
test("worst: phone, dark", () => phone("worst", 390, "phone-dark", true));
test("worst: a narrow wide window", () => desktop("worst", false, 820));
test("worst: wide window, dark", () => desktop("worst", true));

test("worst: counts are grouped", async () => {
  const app = await launch("huge", 1200, 800);
  await app.waitFor("id:source-all");
  expect(app.texts().join(" ")).toContain("1,284");
});
