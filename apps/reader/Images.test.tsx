import { createRichEditor } from "nsh/base";
import { expect, test } from "nsh/test";
import type { ArticleImage } from "./lib/api";
import { articleKit } from "./lib/articleKit";
import { placeImages } from "./screens/Reader";

const doc = (markdown: string) =>
  createRichEditor({ content: markdown, format: "markdown", extensions: [articleKit] }).getJSON();

const imageAttrs = (d: ReturnType<typeof doc>) => {
  const out: Record<string, unknown>[] = [];
  const walk = (n: typeof d) => {
    if (n.type === "image") out.push(n.attrs ?? {});
    n.content?.forEach(walk);
  };
  walk(d);
  return out.map(({ src, width, height }) => ({ src, width, height }));
};

const img = (src: string, width: number | null, height: number | null, proxy: string | null) =>
  ({ src, width, height, proxy }) satisfies ArticleImage;

test("images get their size, scaled down to the text, and load through the proxy", () => {
  const d = doc(
    "Text.\n\n![big](https://x.test/big.jpg)\n\n![small](https://x.test/icon.png)\n\n![unknown](https://x.test/gone.png)",
  );
  const placed = placeImages(
    d,
    [
      img("https://x.test/big.jpg", 1728, 1080, "https://lofu.test/img/a?u=big"),
      img("https://x.test/icon.png", 24, 24, "https://lofu.test/img/b?u=icon"),
      img("https://x.test/gone.png", null, null, "https://lofu.test/img/c?u=gone"),
    ],
    600,
  );
  expect(imageAttrs(placed)).toEqual([
    { src: "https://lofu.test/img/a?u=big", width: 600, height: 375 },
    { src: "https://lofu.test/img/b?u=icon", width: 24, height: 24 },
    { src: "https://lofu.test/img/c?u=gone", width: null, height: null },
  ]);
  // The parsed document is kept as it was, for sizing again at another width.
  expect(imageAttrs(d)[0]).toEqual({ src: "https://x.test/big.jpg", width: null, height: null });
});

test("an image whose URL the parser changed is matched by position", () => {
  const d = doc("![a](https://x.test/a%20b.png)");
  const src = String(imageAttrs(d)[0]!.src);
  const placed = placeImages(d, [img(`${src}#other`, 100, 50, null)], 600);
  expect(imageAttrs(placed)).toEqual([{ src, width: 100, height: 50 }]);
});

test("a figure the server took out of the page loads from its path", () => {
  const d = doc("![Success by method](lofu:figure/0123456789abcdef0123456789abcdef)");
  const placed = placeImages(
    d,
    [
      img(
        "lofu:figure/0123456789abcdef0123456789abcdef",
        640,
        300,
        "https://lofu.test/figures/0123456789abcdef0123456789abcdef",
      ),
    ],
    600,
  );
  expect(imageAttrs(placed)).toEqual([
    {
      src: "https://lofu.test/figures/0123456789abcdef0123456789abcdef",
      width: 600,
      height: 281,
    },
  ]);
});

test("a paragraph of pictures only is marked, so its line takes the picture's height", () => {
  const d = doc("![a](https://x.test/a.png)\n\nText with ![b](https://x.test/b.png) inside.");
  const placed = placeImages(
    d,
    [img("https://x.test/a.png", 800, 400, null), img("https://x.test/b.png", 20, 20, null)],
    600,
  );
  const aligns = (placed.content ?? []).map((n) => n.attrs?.textAlign ?? null);
  expect(aligns).toEqual(["right", null]);
  // The parsed document is kept as it was.
  expect((d.content ?? []).map((n) => n.attrs?.textAlign ?? null)).toEqual([null, null]);
});

test("a picture inside a sentence doesn't split it, and a linked one keeps its link", () => {
  const d = doc(
    "Before ![a](https://x.test/a.png) after.\n\n[![b](https://x.test/b.png)](https://x.test/)",
  );
  const [sentence, linked] = d.content ?? [];
  expect(sentence?.content?.map((n) => n.type)).toEqual(["text", "image", "text"]);
  expect(linked?.type).toBe("paragraph");
  expect(linked?.content?.[0]?.marks?.[0]?.attrs?.href).toBe("https://x.test/");
  // Nor when the reader gives an editor the document it made (formulas are placed in it).
  const ed = createRichEditor({ content: "", format: "markdown", extensions: [articleKit] });
  ed.setContent(d, "json");
  expect(ed.getJSON().content?.[0]).toEqual(sentence);
});
