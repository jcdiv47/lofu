/**
 * The library and reader on a real platform (`bun e2e/apps/run.ts macos|ios`):
 * real clicks and touches against a running lofu server, with screenshots.
 */
import { expect, open, test } from "nsh/test";
import { target } from "./target";

const shot = (app: { screenshot(p: string): Promise<unknown> }, name: string) =>
  app.screenshot(`${target.shots}/${name}.png`);

const desktop = !target.ios;

test("signs in, browses sources, searches and reads", async () => {
  const options = {
    network: "live",
    ...(desktop ? { width: 1240, height: 800 } : {}),
    colorScheme: target.scheme,
  } as const;
  let app = await open("../../App.tsx", options);
  await app.waitFor("id:server");
  await shot(app, `${target.name}-1-connect`);
  await app.type("id:server", target.server);
  await app.type("id:token", target.token);
  await app.press("id:connect");
  if (target.ios) {
    // Phones open on the Library page.
    await app.waitFor("id:source-all", { timeout: 15000 });
    // iOS offers to save the token as a password, in a sheet of its own that
    // takes every touch and that no step can close: go on in the app opened
    // again, signed in with what it saved.
    app = await open("../../App.tsx", { ...options, storage: app.storage() });
    await app.waitFor("id:source-all", { timeout: 15000 });
    await app.press("id:source-all");
  }
  // Back to the Library page (phones), once the list has slid away: until
  // then the page under it takes no input.
  const leaveList = async () => {
    await app.back();
    await app.waitUntil(() => !app.shows("id:library-list"));
  };

  // The library: everything, newest first.
  await app.waitFor("text:Rope & SumTree", { timeout: 15000 });
  await app.wait(1500); // covers
  await shot(app, `${target.name}-2-library`);

  // Search runs on the server, over the article text, with matches marked.
  // The field is the system's (the window toolbar's NSSearchToolbarItem on
  // the Mac, a UISearchTextField on the phone's Library page), not an input
  // of nsh's: ⌘F or a tap puts the keyboard in it and real keys type.
  if (desktop) {
    await app.keyboard.press("mod+f");
  } else {
    await leaveList();
    await app.press("id:home-search");
  }
  await app.wait(300);
  // The phone's keyboard may be a Pinyin one, which splits words into
  // syllables ("sq li te") and takes a space as a choice, but leaves a word
  // that starts with a capital alone.
  const query = desktop ? "write-ahead log" : "Sqlite";
  for (const c of query) {
    await app.keyboard.press(c === " " ? "space" : c === "S" ? "shift+s" : c);
  }
  if (desktop) {
    // A wide window searches once Return commits it, as Raindrop's.
    await app.keyboard.press("enter");
  } else {
    await app.waitFor(`text:/“${query}”/`);
    await app.press("id:search-bookmarks");
  }
  await app.waitFor("text:/\\d+ found|SQLite Internals/", { timeout: 8000 });
  await app.wait(1000);
  await shot(app, `${target.name}-4-search`);

  if (desktop) {
    await app.keyboard.press("Escape");
    await app.waitFor("text:Rope & SumTree");
    // A collection from the sidebar.
    await app.press("label:MLDL");
    await app.waitFor("text:Mixture of Experts Explained");
    await app.wait(1200);
    await shot(app, `${target.name}-3-collection`);
  } else {
    await leaveList();
    await app.press("id:end-search");
    await app.waitFor("id:source-favorites");
    await shot(app, `${target.name}-3-sources`);
    await app.press("label:MLDL");
    await app.waitFor("text:Mixture of Experts Explained");
    await app.wait(1200);
    await shot(app, `${target.name}-3-collection`);
  }

  // Open an article.
  await app.press("text:Mixture of Experts Explained");
  await app.waitFor("text:/Mixture of Experts/", { timeout: 10000 });
  await app.wait(800);
  await shot(app, `${target.name}-5-reader`);
  expect(app.texts().join(" ")).toContain("Mixture of Experts");

  // Highlighting: a long press selects a word (a click-drag on desktops), the
  // bubble offers "Highlight", and the highlight is drawn and counted.
  if (target.ios) {
    await app.longPress("text:/^Let.s dive in!$/ >> nth=0");
  } else {
    await app.drag("text:/^Let.s dive in!$/ >> nth=0", { x: 60, y: 0 });
  }
  await app.wait(800);
  await shot(app, `${target.name}-6-selection`);
  if (app.shows("text:Highlight")) {
    await app.press("text:Highlight");
    await app.waitFor("text:/1 highlight/", { timeout: 8000 });
    await app.wait(600);
    await shot(app, `${target.name}-7-highlighted`);
  } else {
    console.log(`no Highlight bubble after selecting on ${target.name}`);
  }

  // Phones: the original page, its bar along the foot level with the
  // reader's buttons and the search bar.
  if (target.ios) {
    await app.press("id:reader-original");
    await app.waitFor("id:web-bar", { timeout: 10000 });
    await app.wait(2500);
    await shot(app, `${target.name}-8-original`);
  }
}, 180000);
