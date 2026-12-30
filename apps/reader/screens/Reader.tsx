import { Keyboard } from "lofu/native";
import {
  batch,
  Clipboard,
  cleanup,
  createAnimatedValue,
  effect,
  Image,
  type JSX,
  platform,
  reduceMotion,
  Scroll,
  safeArea,
  signal,
  Text,
  untracked,
  View,
  type ViewRef,
} from "nsh";
import {
  createRichEditor,
  Dialog,
  defineExtension,
  insertContentAt,
  link,
  RichEditor,
  RichEditorPlugin,
  type RichEditorRef,
  type RichEditorSelection,
  type RichEditorSession,
  type RichNodeJSON,
  TableKit,
} from "nsh/base";
import { isAvailable, Menu } from "nsh/desktop";
import { findQuote, quoteAt } from "../../../packages/shared/src/anchor";
import unreadableIcon from "../assets/icons/unreadable.svg";
import { BookmarkDropdown } from "../components/BookmarkMenu";
import {
  nativeControls,
  nativeScrollEdges,
  ScrollEdge,
  SystemGlassButton,
} from "../components/native";
import {
  footBottom,
  GlassButton,
  GlassGroup,
  GlassTint,
  Icon,
  IconButton,
  RoundGlassButton,
  TopEdge,
} from "../components/ui";
import {
  type BookmarkMenuOptions,
  canShare,
  deleteBookmark,
  editBookmark,
  hasBrowser,
  nativeMenus,
  notice,
  openInBrowser,
  openOriginal,
  shareBookmark,
  showBookmarkMenu,
  toggleFavorite,
  toolbarActions,
} from "../lib/actions";
import { keepAndroidKeyboardAway } from "../lib/android";
import {
  type ArticleImage,
  api,
  type Bookmark,
  formulaUrl,
  type Highlight,
  OfflineError,
} from "../lib/api";
import { articleKit } from "../lib/articleKit";
import {
  fetchArticle,
  type Kept,
  keepArticle,
  keepPictures,
  keptArticle,
  withKeptPictures,
} from "../lib/articles";
import {
  type DocIndex,
  indexDoc,
  nodeSize,
  toDocRange,
  toTextRange,
  withoutRange,
} from "../lib/docIndex";
import { nativeEditMenu, useEditMenuItem } from "../lib/editMenu";
import { isFootnoteNumber, numberFootnotes, raiseFootnotes } from "../lib/footnotes";
import { readingTime, shortDate } from "../lib/format";
import { feel } from "../lib/haptics";
import "../lib/italics";
import { fonts, glass, glyphColors, highlightClass, look } from "../lib/look";
import {
  depthTitle,
  type FormulaPicture,
  MAX_DEPTH,
  mathMarks,
  pictureKey,
  protectMath,
  typesetMath,
} from "../lib/math";
import { curve } from "../lib/motion";
import { displayTitle, timeFormat } from "../lib/prefs";
import {
  collectionName,
  bookmark as current,
  removeHighlight as dropHighlight,
  inTrash,
  pendingHighlights,
  addHighlight as saveHighlight,
  setHighlightCount,
  sync,
} from "../lib/store";
import { contentLeft, nativeToolbar, useToolbar } from "../lib/toolbar";

/**
 * Raw HTML embeds (iframes, scripts) can't be shown by the editor and would
 * appear as literal tags. Anchoring is unaffected: quotes are matched in the
 * editor's own text.
 */
const readable = (markdown: string) =>
  markdown
    .replace(/<(iframe|script|style|video|audio|object|embed)\b[\s\S]*?(<\/\1>|\/>)/gi, "")
    .replace(/^<(iframe|embed)\b[^\n]*$/gim, "");

/** The article starts with its title, unless the extracted text already does. */
const withTitle = (markdown: string, title: string) => {
  const t = title.trim();
  if (!t) return markdown;
  const first =
    markdown
      .trimStart()
      .split("\n", 1)[0]
      ?.replace(/^#+\s*/, "")
      .trim() ?? "";
  if (first && (first === t || t.startsWith(first) || first.startsWith(t))) return markdown;
  return `# ${t.replace(/\n/g, " ")}\n\n${markdown}`;
};

/**
 * Gives each image its size and the server's proxy as its source. The editor
 * lays an image out at its explicit width and height; a Markdown image has
 * neither, so it is 0 high until it loads, then at its own pixel size, not
 * kept within the text (nsh 0.4 left it at 0×0). So images get their
 * measured size, scaled down to `textWidth`, and the text doesn't move as
 * they load. Hotlink
 * protection (WeChat, CSDN) refuses the original URL from another site's
 * page, hence the proxy. Images are matched by URL, or by position when the
 * parser changed a URL and the counts agree; `formulas` (pictures of
 * formulas, typesetMath) by URL only. Returns a new document.
 */
export function placeImages(
  doc: RichNodeJSON,
  images: ArticleImage[],
  textWidth: number,
  formulas: ArticleImage[] = [],
): RichNodeJSON {
  const formulaSrc = new Map(formulas.map((f) => [f.src, f]));
  const bySrc = new Map(images.map((i) => [i.src, i]));
  // A copy of the nodes (their attrs, marks and text are shared: what
  // changes gets new attrs), collecting the images on the way.
  const nodes: RichNodeJSON[] = [];
  const copy = (n: RichNodeJSON): RichNodeJSON => {
    const c = { ...n };
    if (n.type === "image") nodes.push(c);
    if (n.content) c.content = n.content.map(copy);
    return c;
  };
  const out = copy(doc);
  const srcOf = (n: RichNodeJSON) => String(n.attrs?.src ?? "");
  // Formula pictures (typesetMath) are matched by URL only: the article's images by position too.
  const articleCount = nodes.reduce((k, n) => (formulaSrc.has(srcOf(n)) ? k : k + 1), 0);
  /** The article image's place among the article's images. */
  let k = -1;
  for (const n of nodes) {
    const src = srcOf(n);
    const formula = formulaSrc.get(src);
    if (!formula) k++;
    const img =
      formula ?? bySrc.get(src) ?? (articleCount === images.length ? images[k] : undefined);
    if (!img) continue;
    n.attrs = { ...n.attrs, src: img.proxy ?? src };
    if (img.width && img.height) {
      const width = Math.max(1, Math.min(img.width, Math.floor(textWidth)));
      n.attrs.width = width;
      n.attrs.height = Math.max(1, Math.round((img.height * width) / img.width));
    }
  }
  markPictureParagraphs(out);
  return out;
}

/**
 * Marks the paragraphs that hold only pictures (`textAlign: "right"`, which
 * their class centres; classes select a node by its attributes only). A
 * paragraph's fixed line height would double such a line: on macOS a line
 * of fixed height keeps its baseline centred, so a picture standing above
 * the baseline grows it as much again below (nsh's CoreText engine,
 * `attachment_metrics`), a blank as tall as the picture under it. Their
 * class sets no line height. Paragraphs already aligned (cells, formulas,
 * the note) keep theirs.
 */
function markPictureParagraphs(n: RichNodeJSON) {
  if (n.type === "paragraph" && !n.attrs?.textAlign) {
    const kids = n.content ?? [];
    const pictures = kids.filter((k) => k.type === "image").length;
    const rest = kids.every(
      (k) => k.type === "image" || k.type === "hardBreak" || (k.type === "text" && !k.text?.trim()),
    );
    if (pictures > 0 && rest) n.attrs = { ...n.attrs, textAlign: "right" };
    return;
  }
  n.content?.forEach(markPictureParagraphs);
}

/** Classes lowering formula pictures in text by their depth (lib/math.ts `depthTitle`). */
const depthClasses = Object.fromEntries(
  Array.from({ length: MAX_DEPTH + 1 }, (_, k) => [
    `image[title=${depthTitle(k)}]`,
    `translate-y-[${k}px]`,
  ]),
);

/** A long document's first page, in nodes (each a native view): a few screens. */
const FIRST_PAGE = 300;
/** The pages after it, in nodes. */
const PAGE = 150;
/** A page is added when the text shown ends less than this many screens below the view. */
const AHEAD_SCREENS = 2;
/** How often a page is added when where the reader is can't be told. */
const SLOW_PAGE_MS = 1500;

const nodeCount = (n: RichNodeJSON): number =>
  1 + (n.content ?? []).reduce((sum, c) => sum + nodeCount(c), 0);
/** The size of blocks in document positions. */
const sizeOf = (blocks: RichNodeJSON[]) => blocks.reduce((sum, b) => sum + nodeSize(b), 0);

/**
 * Top-level blocks in pages of about `first` nodes, then `size` (a block is
 * never split; each page has one at least). The first page also reaches
 * `through`, a document position. One page when it all fits.
 */
export function paginate(
  blocks: RichNodeJSON[],
  first: number,
  size: number,
  through = 0,
): RichNodeJSON[][] {
  const pages: RichNodeJSON[][] = [];
  let page: RichNodeJSON[] = [];
  let nodes = 0;
  let pos = 0;
  for (const b of blocks) {
    const n = nodeCount(b);
    const full = pages.length ? nodes + n > size : nodes + n > first && pos >= through;
    pos += nodeSize(b);
    if (page.length && full) {
      pages.push(page);
      page = [];
      nodes = 0;
    }
    page.push(b);
    nodes += n;
  }
  if (page.length || !pages.length) pages.push(page);
  return pages;
}

/**
 * Marks the paragraphs in table cells (`textAlign: "left"`, which is how they
 * look anyway) so they can be styled apart from the article's: the editor's
 * classes select a node by type and attributes, not by where it is.
 */
export function compactCells(doc: RichNodeJSON): RichNodeJSON {
  const walk = (n: RichNodeJSON, inCell: boolean): RichNodeJSON => {
    const cell = inCell || n.type === "tableCell" || n.type === "tableHeader";
    const out = n.content ? { ...n, content: n.content.map((c) => walk(c, cell)) } : n;
    return inCell && n.type === "paragraph" && !n.attrs?.textAlign
      ? { ...out, attrs: { ...n.attrs, textAlign: "left" } }
      : out;
  };
  return walk(doc, false);
}

/**
 * Marks the blocks the reader adds around the article's title (`lofu`:
 * `"kicker"`, `"meta"`, `"note"`, `"noteEnd"`), which its classes style apart, and the
 * bookmark's tags in the meta line (`tagInk`).
 */
const headExtensions = [
  defineExtension({
    name: "lofuHead",
    addGlobalAttributes: () => [{ types: ["paragraph"], attributes: { lofu: { default: null } } }],
  }),
  defineExtension({ name: "tagInk", mark: {} }),
];

/** What the reader shows around the article's title. */
export interface ArticleHead {
  /** Over the title (phones): the site, in the accent. */
  kicker?: string;
  /** Under the title: the site, collection, reading time and date. */
  meta?: string;
  /** After the meta, in the tags' ink. */
  tags?: string[];
  /** The bookmark's note, under the meta. */
  note?: string | null;
}

type MarkJSON = { type: string };
const textRuns = (line: string, marks?: MarkJSON[]): RichNodeJSON[] =>
  line ? [{ type: "text", text: line, ...(marks ? { marks } : {}) } as RichNodeJSON] : [];

/**
 * The article's head: a kicker over its title, a meta line and the bookmark's
 * note under it, each marked `lofu` (styled apart, as table cells are).
 * Returns the document and the ranges added, which the text index leaves
 * out: quotes are matched in the article's own text.
 */
export function withHead(
  doc: RichNodeJSON,
  head: ArticleHead,
): { doc: RichNodeJSON; added: { from: number; to: number }[] } {
  const content = doc.content ?? [];
  const titled = content[0]?.type === "heading";
  const before: RichNodeJSON[] = [];
  const after: RichNodeJSON[] = [];
  if (head.kicker && titled) {
    before.push({
      type: "paragraph",
      attrs: { lofu: "kicker" },
      content: textRuns(head.kicker),
    } as RichNodeJSON);
  }
  const tags = (head.tags ?? []).filter(Boolean);
  if (head.meta || tags.length) {
    const tagText = tags.map((t) => `#${t}`).join(" ");
    after.push({
      type: "paragraph",
      attrs: { lofu: "meta" },
      content: [
        ...textRuns(head.meta && tagText ? `${head.meta} · ` : (head.meta ?? "")),
        ...textRuns(tagText, [{ type: "tagInk" }]),
      ],
    } as RichNodeJSON);
  }
  const note = head.note?.trim();
  if (note) {
    // Its paragraphs, the last closing the head with a rule.
    const paragraphs = note.split(/\n\s*\n/);
    after.push(
      ...paragraphs.map(
        (para, i) =>
          ({
            type: "paragraph",
            attrs: { lofu: i === paragraphs.length - 1 ? "noteEnd" : "note" },
            content: para
              .split("\n")
              .flatMap((line, k) => [...(k ? [{ type: "hardBreak" }] : []), ...textRuns(line)]),
          }) as RichNodeJSON,
      ),
    );
  }
  if (!before.length && !after.length) return { doc, added: [] };
  const at = titled ? 1 : 0;
  const out = [...before, ...content.slice(0, at), ...after, ...content.slice(at)];
  const added: { from: number; to: number }[] = [];
  const range = (blocks: RichNodeJSON[], from: number) => {
    const to = from + blocks.reduce((n, c) => n + nodeSize(c), 0);
    if (to > from) added.push({ from, to });
    return to;
  };
  const titleEnd = range(before, 0) + content.slice(0, at).reduce((n, c) => n + nodeSize(c), 0);
  range(after, titleEnd);
  return { doc: { ...doc, content: out }, added };
}

/** The widest the text gets, for a comfortable line length. */
const MEASURE = 680;
/** The desktop's toolbar, floating over the article. */
const TOOLBAR = 52;
/**
 * The room before the page's meta that the window toolbar's Back takes
 * (macOS), from the content's left edge, until the toolbar says where Back
 * ends (its `mark`): AppKit gives the space before it a slot of at least 36
 * points, so Back sits further in than the space asks (measured on macOS 26).
 */
const BACK_ROOM = 74;
/** The window toolbar's actions at the trailing end (macOS): seven, then ••• apart. */
const ACTIONS_ROOM = 340;

interface Placed {
  highlight: Highlight;
  from: number;
  to: number;
}

/** The article editor's label, which `Keyboard.keepAway` finds it by. */
const ARTICLE = "Article";

/**
 * The article in a read-only RichEditor (it still selects and copies), not
 * a TextView: TextView selects each block on its own (no passage across
 * paragraphs) and has no decorations or document positions to put
 * highlights at. Highlights are inline decorations placed by their text
 * quote; selecting
 * text offers "Highlight", and a caret inside a highlight offers "Remove".
 */
export function Reader(props: {
  bookmark: Bookmark;
  onBack: () => void;
  /** Desktops: the page draws its own toolbar. */
  wide: boolean;
  /** Leading room for the window's controls when the sidebar is hidden. */
  toolbarInset?: number;
  /** Phones: another page is pushed over the reader (its overlays hide). */
  covered?: () => boolean;
}) {
  /** The bookmark as it is now (favorite and Trash change while it's open). */
  const b = () => current(props.bookmark.id) ?? props.bookmark;
  const width = signal(0);
  const editor = signal<RichEditorSession | null>(null);
  /**
   * The page's scroll view for the scroll edges (`TopEdge`, `ScrollEdge`,
   * `src/edges.rs`): there is none until the article is shown (the status
   * has no scroll view), and the edges, mounted first, look for it again
   * (and inset it again, turned on its side) only when told, a frame after
   * the editor's view is made or the page's width changes.
   */
  const edgeLayout = signal("");
  effect(() => {
    const layout = editor() ? `article:${width()}` : "status";
    const frame = requestAnimationFrame(() => edgeLayout.set(layout));
    cleanup(() => cancelAnimationFrame(frame));
  });
  const status = signal("Loading…");
  /** Why there's no text to show. */
  const noText = (bm: Bookmark) =>
    bm.contentStatus === "pending"
      ? "lofu is still fetching this page."
      : bm.contentStatus === "failed"
        ? `lofu couldn't read this page${bm.contentError ? `: ${bm.contentError}` : "."}`
        : "This page has no saved text.";
  const retrying = signal(false);
  /** Asks the server to read the page again, and shows it once it has. */
  const retry = async () => {
    batch(() => {
      retrying.set(true);
      status.set("Reading the page again…");
    });
    try {
      await api.refetch(props.bookmark.id);
      for (let i = 0; i < 15; i++) {
        await new Promise((r) => setTimeout(r, 3000));
        await sync();
        if (b().contentStatus !== "pending") break;
      }
      if (b().contentStatus === "ok") await load();
      else status.set(noText(b()));
    } catch (e) {
      status.set((e as Error).message);
    } finally {
      retrying.set(false);
    }
  };
  const selection = signal<RichEditorSelection | null>(null);
  const placed = signal<Placed[]>([]);
  /** Highlights whose text isn't in the article as saved now. */
  const orphans = signal<Highlight[]>([]);
  /** Every highlight of the bookmark, placed or not. */
  const all = () => [...placed().map((p) => p.highlight), ...orphans()];
  const plugin = new RichEditorPlugin("highlights");
  let view: RichEditorRef | null = null;
  let index: DocIndex = { text: "", pos: [] };
  let hasFootnotes = false;
  /** The document as parsed and the text width its images are sized for. */
  let sized: {
    doc: RichNodeJSON;
    images: ArticleImage[];
    formulas: ArticleImage[];
    width: number;
  } | null = null;
  /** The ink formula pictures were shown in (they're drawn again in another). */
  let shownInk: string | null = null;
  /** Room above the article: the desktop's floating toolbar, or iOS's
   * transparent header (the editor doesn't inset itself under it). On iOS
   * 26 the scroll edge insets the editor's scroll view under the bar
   * (`TopEdge`'s `inset`), which UIKit draws its edge effect in. */
  const topPad = () =>
    props.wide
      ? TOOLBAR + 36
      : platform.os === "ios"
        ? nativeScrollEdges
          ? 20
          : safeArea().top + 54 + 20
        : 24;
  /** The least room beside the text. */
  const minPad = props.wide ? 40 : 20;
  /** The bookmark's note: between the meta line and the article's text. */
  const noteType = props.wide ? "text-[15px] leading-[23px]" : "text-[15px] leading-[22px]";
  /** The room left of the text, from the view's edge (the content box is
   * centred by its margins, `classes.content`). */
  const sidePad = () => Math.max(minPad, Math.round((width() - MEASURE) / 2));
  /** The text's width (before the first layout, the widest it gets). */
  const textWidth = () => (width() > 0 ? Math.min(MEASURE, width() - 2 * sidePad()) : MEASURE);

  const decorate = () => {
    const ed = editor();
    if (!ed) return;
    ed.setDecorations(
      "highlights",
      placed()
        .filter((p) => isShown(p.to))
        .map((p) => ({
          from: p.from,
          to: p.to,
          kind: "inline" as const,
          attrs: { class: highlightClass },
        })),
    );
  };

  const place = (highlights: Highlight[]) => {
    const out: Placed[] = [];
    const missing: Highlight[] = [];
    for (const h of highlights) {
      const hit = findQuote(index.text, h);
      if (!hit) {
        missing.push(h);
        continue;
      }
      const range = toDocRange(index, hit.start, hit.end);
      // Dev check that the text index and the editor agree on positions.
      // (Skipped with footnotes: their numbers are shown but not quoted.)
      // (And for text not shown yet: a long article comes a page at a time.)
      const drawn =
        hasFootnotes || !isShown(range.to)
          ? undefined
          : editor()?.textBetween(range.from, range.to, " ");
      const norm = (t: string) => t.replace(/\s+/g, " ").trim();
      if (drawn !== undefined && norm(drawn) !== norm(h.quote)) {
        console.warn(
          `highlight misplaced: wanted "${h.quote}", got "${drawn}" at ${range.from}..${range.to}`,
        );
      }
      out.push({ highlight: h, ...range });
    }
    batch(() => {
      placed.set(out);
      orphans.set(missing);
    });
    // All of them: one the text has lost is still the bookmark's.
    setHighlightCount(
      props.bookmark.id,
      highlights.map((h) => h.id),
    );
    decorate();
  };

  // ---- Pages ------------------------------------------------------------
  // nsh's editor makes a native view of every node of its document at once,
  // and lays them all out again on every change, so a long article (a README
  // of 6,600 nodes and 471 pictures) held the window still for seconds before
  // its first line showed. A long document is shown a page at a time
  // instead: the first at once, the next added at the end as the reader nears
  // it (the editor reports no scrolling: where the shown text ends on the
  // page is asked a few times a second). Until the pointer or a finger has
  // been over the text that can't be told, and pages are added slowly.
  // Adding at the end moves nothing before it, so the text index and the
  // highlights are those of the whole document throughout.

  /** Where the text shown ends (a document position); infinite once it all is. */
  let shownTo = Number.POSITIVE_INFINITY;
  /** The pages still to add, and the editor they go into. */
  let pending: { ed: RichEditorSession; pages: RichNodeJSON[][] } | null = null;
  let pageTimer: ReturnType<typeof setTimeout> | null = null;
  let lastPage = 0;
  cleanup(() => {
    pending = null;
    if (pageTimer != null) clearTimeout(pageTimer);
  });
  /** Whether the text up to `pos` is shown yet. */
  const isShown = (pos: number) => pos <= shownTo;

  const addPage = () => {
    const page = pending?.pages.shift();
    if (!pending || !page) return;
    // At the end of the text shown: before the empty paragraph the editor
    // may keep after a list (StarterKit's trailing node).
    pending.ed.run(insertContentAt(shownTo, page, { updateSelection: false }));
    shownTo += sizeOf(page);
    lastPage = Date.now();
    if (!pending.pages.length) {
      pending = null;
      shownTo = Number.POSITIVE_INFINITY;
    }
    decorate();
  };

  /** Whether the end of the text shown is within a few screens of the view's bottom (null: can't tell). */
  const nearEnd = async (ed: RichEditorSession): Promise<boolean | null> => {
    const m = await host?.measure().catch(() => null);
    let end: { y: number } | null = null;
    try {
      end = ed.pageCoordsAtPos(shownTo - 1) as { y: number } | null;
    } catch {}
    if (!m || !end) return null;
    const height = m.bounds.size.height;
    return end.y < m.pagePosition.y + height * (1 + AHEAD_SCREENS);
  };

  /** Adds pages as the reader nears the end, until there are none. */
  const fill = async () => {
    pageTimer = null;
    const p = pending;
    if (!p) return;
    const want = (await nearEnd(p.ed)) ?? Date.now() - lastPage > SLOW_PAGE_MS;
    if (p !== pending) return;
    if (want) addPage();
    // Right after a page, look again once it's drawn.
    if (pending) pageTimer = setTimeout(() => void fill(), want ? 16 : 200);
  };

  /**
   * Puts `doc` in the editor: whole when it is short, else its first page,
   * the rest as the reader nears it. The first page reaches `through` (a
   * position), so text already shown stays. `changed`: whether `doc` differs
   * from what the editor holds.
   */
  const present = (ed: RichEditorSession, doc: RichNodeJSON, changed: boolean, through = 0) => {
    if (pageTimer != null) clearTimeout(pageTimer);
    pending = null;
    const [first = [], ...rest] = paginate(doc.content ?? [], FIRST_PAGE, PAGE, through);
    if (!rest.length) {
      shownTo = Number.POSITIVE_INFINITY;
      if (changed) ed.setContent(doc, "json");
      return;
    }
    ed.setContent({ ...doc, content: first }, "json");
    shownTo = sizeOf(first);
    pending = { ed, pages: rest };
    lastPage = Date.now();
    pageTimer = setTimeout(() => void fill(), 200);
  };

  /** The article as shown: compared with the server's when that comes. */
  let shown: string | null = null;
  /** What `show` last laid out, and the head it put around the title (`headKey`). */
  let last: Kept | null = null;
  let shownHead: string | null = null;

  /** The site, without `www.`. */
  const site = () => b().domain.replace(/^www\./, "");
  /**
   * What goes around the title (reactive): on phones the site over it and
   * "site · min · #tags" under it; on the desktops "site · collection · min
   * · date · #tags". Then the note.
   */
  const head = (): ArticleHead => {
    const bm = b();
    const time = readingTime(bm.wordCount);
    const parts = props.wide
      ? [
          site(),
          collectionName(bm.collectionId),
          time,
          shortDate(bm.createdAt, undefined, timeFormat()),
        ]
      : [site(), time];
    return {
      kicker: props.wide ? undefined : site().toUpperCase(),
      meta: parts.filter(Boolean).join(" · "),
      tags: bm.tags,
      note: bm.note,
    };
  };
  const headKey = (h: ArticleHead) => JSON.stringify(h);

  /**
   * Shows an article (laid out from its Markdown), its highlights placed.
   * `inPlace`: in the editor already shown, at the place the reader is (the
   * view takes its session once: a new one wouldn't be seen).
   */
  const show = (a: Kept, inPlace = false) => {
    const markdown = a.markdown ?? "";
    const math = protectMath(withTitle(readable(markdown), props.bookmark.title));
    const content = numberFootnotes(math.markdown);
    const parser = createRichEditor({
      content,
      format: "markdown",
      editable: false,
      extensions: [
        articleKit,
        TableKit.configure({ table: { resizable: false } }),
        ...mathMarks,
        ...headExtensions,
      ],
      // StarterKit's link is the mark alone: opening a pressed link (the
      // editor being read-only, any press) is this plugin's. It opens in
      // the system's browser.
      plugins: [plugin, link({ openOnClick: true, autolink: false, linkOnPaste: false })],
    });
    const ed = (inPlace && untracked(editor)) || parser;
    hasFootnotes = content.includes("\uE000");
    last = a;
    const h = head();
    shownHead = headKey(h);
    const parsed = parser.getJSON();
    const noted = withHead(parsed, h);
    let doc = parsed;
    // Formulas as the server drew them, in this appearance's ink.
    shownInk = untracked(look).ink;
    const pictures = new Map<string, FormulaPicture>();
    const formulaImages: ArticleImage[] = [];
    for (const f of a.formulas ?? []) {
      const url = formulaUrl(f, shownInk);
      // Servers that drew only formulas on lines of their own sent no `display`.
      pictures.set(pictureKey(f.tex, f.display ?? true), {
        src: url,
        width: f.width,
        height: f.height,
        depth: f.depth,
      });
      formulaImages.push({
        src: url,
        width: f.width,
        height: f.height,
        proxy: f.kept?.[url] ?? url,
      });
    }
    const formulas = math.formulas.length > 0;
    if (
      a.images.length > 0 ||
      hasFootnotes ||
      formulas ||
      content.includes("|") ||
      noted.added.length
    ) {
      doc = compactCells(raiseFootnotes(typesetMath(noted.doc, math.formulas, pictures)));
      if (a.images.length > 0 || formulaImages.length > 0) {
        sized = { doc, images: a.images, formulas: formulaImages, width: textWidth() };
        doc = placeImages(doc, a.images, sized.width, formulaImages);
      }
    }
    // The whole text, though a long article is shown a page at a time.
    index = indexDoc(doc, isFootnoteNumber);
    for (const r of noted.added) index = withoutRange(index, r.from, r.to);
    present(ed, doc, doc !== parsed || ed !== parser, ed !== parser ? shownTo : 0);
    shown = markdown;
    batch(() => {
      editor.set(ed);
      status.set("");
      place(pendingHighlights(props.bookmark.id, a.highlights));
    });
  };

  /** The device's copy at once, then the server's (offline, the copy stays). */
  const load = async () => {
    const id = props.bookmark.id;
    const kept = await keptArticle(id);
    if (kept?.markdown) show(await withKeptPictures(id, kept));
    try {
      const fresh = await fetchArticle(props.bookmark.id);
      if (!fresh.markdown) {
        if (!kept?.markdown) status.set(noText(b()));
        return;
      }
      if (fresh.markdown === shown) place(pendingHighlights(id, fresh.highlights));
      else show(await withKeptPictures(id, fresh));
      // Its pictures too, for reading it offline (and from the disk next time).
      // The copy still on screen keeps its files until it next opens.
      void keepPictures(id, fresh, fresh.markdown === shown && kept ? kept : undefined);
    } catch (e) {
      if (kept?.markdown) return;
      status.set(
        e instanceof OfflineError
          ? "You're offline, and this article isn't on this device yet."
          : (e as Error).message,
      );
    }
  };
  void load();

  // The appearance changed: formula pictures are drawn in the other ink.
  effect(() => {
    const ink = look().ink;
    if (ink === shownInk || !last?.formulas?.length) return;
    untracked(() => last && show({ ...last, highlights: all() }, true));
  });

  // The note, tags or collection were edited: lay the article out again with them.
  effect(() => {
    const key = headKey(head());
    if (key === shownHead || !last) return;
    // With the highlights as they are now, not as the article came; in the
    // editor shown (the view keeps the session it first had).
    untracked(() => last && show({ ...last, highlights: all() }, true));
  });

  /** Keeps the device's copy in step with the highlights shown. */
  const keepHighlights = () => {
    if (shown === null) return;
    void keptArticle(props.bookmark.id).then((k) => {
      if (k) void keepArticle(props.bookmark.id, { ...k, highlights: all() });
    });
  };

  let host: ViewRef | null = null;
  let attachTimer: ReturnType<typeof setTimeout> | undefined;
  cleanup(() => clearTimeout(attachTimer));

  const underCaret = () => {
    const s = selection();
    if (!s?.empty) return null;
    // Strictly inside: right after highlighting, the caret sits on its edge.
    return placed().find((p) => s.from > p.from && s.from < p.to) ?? null;
  };

  const addHighlight = async () => {
    const s = selection();
    if (!s || s.empty) return;
    const { start, end } = toTextRange(index, s.from, s.to);
    const quote = quoteAt(index.text, start, end);
    if (!quote.quote) return;
    view?.setSelection(s.to, s.to); // collapse it: the bubble menu closes
    try {
      const h = await saveHighlight(props.bookmark.id, quote);
      feel.toggle();
      place([...all(), h]);
      keepHighlights();
    } catch (e) {
      void notice("Couldn't highlight", (e as Error).message);
    }
  };

  const removeHighlights = async (gone: Highlight[]) => {
    try {
      for (const h of gone) await dropHighlight(h);
      feel.toggle();
      place(all().filter((h) => !gone.includes(h)));
      keepHighlights();
    } catch (e) {
      void notice("Couldn't remove it", (e as Error).message);
    }
  };
  const removeHighlight = (p: Placed) => removeHighlights([p.highlight]);
  // iOS: Highlight sits in the system's menu, beside Copy (src/editmenu.rs).
  const editMenu = useEditMenuItem(ARTICLE, "Highlight", () => void addHighlight());

  /**
   * Highlights the text has lost (the page changed, or the extraction did):
   * their quotes, to keep or remove. The desktops show them in a popover
   * under the toolbar's "N not found" (`at`: where it was pressed, from the
   * window's left), phones in a sheet.
   */
  const lostAt = signal<{ right: number; top: number } | null>(null);
  const lostSheet = signal(false);
  const showOrphans = (at?: { x: number; y: number }) => {
    if (!orphans().length) return;
    if (!props.wide) {
      lostSheet.set(true);
      return;
    }
    // Its right edge a little past the pill's, kept in the page. The page
    // starts at `contentLeft`, less `toolbarInset` (the window's edge, the sidebar hidden).
    const x = at && at.x >= 0 ? at.x - contentLeft() + (props.toolbarInset ?? 0) : width() - 160;
    const right = Math.max(12, Math.min(width() - 352, width() - x - 150));
    lostAt.set({ right, top: TOOLBAR + 4 });
  };
  const removeLost = async (gone: Highlight[]) => {
    lostAt.set(null);
    await removeHighlights(gone);
    if (!orphans().length) lostSheet.set(false);
  };

  /** The text selected, as a copy would give it. */
  const selectedText = () => {
    const s = selection();
    const ed = editor();
    if (!s || s.empty || !ed) return "";
    try {
      return ed.textBetween(s.from, s.to, "\n");
    } catch {
      return "";
    }
  };
  const copy = (text: string) => void Clipboard.writeText(text).catch(() => {});

  /**
   * The desktops: a secondary click on the text offers Highlight (over a
   * selection) or Remove Highlight (in one), with Copy, as the system's
   * text menus do.
   */
  const contextMenu = (at: { x: number; y: number }) => {
    if (!isAvailable) return;
    const s = selection();
    const hit = underCaret();
    if (s && !s.empty) {
      const text = selectedText();
      void Menu.popup(
        [
          { label: "Copy", onSelect: () => copy(text) },
          { label: "Highlight", onSelect: () => void addHighlight() },
        ],
        at,
      );
    } else if (hit) {
      void Menu.popup(
        [
          { label: "Remove Highlight", onSelect: () => void removeHighlight(hit) },
          { label: "Copy", onSelect: () => copy(hit.highlight.quote) },
        ],
        at,
      );
    }
  };

  const menuButton = (label: string, onPress: () => void) => (
    <View onPress={onPress} role="button" class="px-3.5 py-2.5 active:opacity-60">
      <Text class="text-ink" style={{ fontSize: 14, fontWeight: "600" }}>
        {label}
      </Text>
    </View>
  );

  /** iOS: the system's glass for the selection's Highlight, where its edit menu has none. */
  const iosGlass = nativeControls && platform.os === "ios";
  const bubble = () => {
    // Another page is over the reader: nothing of its own shows through.
    if (props.covered?.()) return undefined;
    const s = selection();
    if (s && !s.empty) {
      // iOS: Highlight is in the system's menu over the selection; the
      // desktops have the toolbar's highlighter and the text's menu.
      if (nativeEditMenu || props.wide) return undefined;
      if (iosGlass) return <GlassButton label="Highlight" onPress={addHighlight} />;
      return (
        <View class="flex-row rounded-full px-1" style={{ ...glass(), borderCurve: "continuous" }}>
          <GlassTint />
          {menuButton("Highlight", addHighlight)}
        </View>
      );
    }
    const hit = underCaret();
    if (!hit) return undefined;
    if (!props.wide) {
      // Phones: the quote, with Copy and Remove Highlight.
      return (
        <HighlightCard
          quote={hit.highlight.quote}
          onCopy={() => {
            copy(hit.highlight.quote);
            view?.setSelection(hit.to, hit.to);
          }}
          onRemove={() => void removeHighlight(hit)}
        />
      );
    }
    return (
      <View class="flex-row rounded-full px-1" style={{ ...glass(), borderCurve: "continuous" }}>
        <GlassTint />
        {menuButton("Remove Highlight", () => removeHighlight(hit))}
      </View>
    );
  };

  /** "2 highlights · 1 not found": the phone's capsule. */
  const highlights = () =>
    (placed().length ? `${placed().length} highlight${placed().length === 1 ? "" : "s"}` : "") +
    (orphans().length ? `${placed().length ? " · " : ""}${orphans().length} not found` : "");
  /** "3 · 1 not found": shorter, while a highlight's card is up. */
  const shortHighlights = () =>
    orphans().length ? `${placed().length} · ${orphans().length} not found` : highlights();
  /** The window toolbar's actions at the trailing end (macOS), which the title keeps clear of. */
  const actionsRoom = () => ACTIONS_ROOM + (orphans().length ? 112 : 0) + (canHighlight() ? 36 : 0);

  // A narrower window or a rotated phone resizes the images (the text keeps its
  // positions, so highlights only need drawing again). Settles first: a window
  // being dragged narrower changes width on every frame.
  effect(() => {
    const w = textWidth();
    const t = setTimeout(() => {
      const ed = untracked(editor);
      if (!ed || !sized || sized.width === w) return;
      sized.width = w;
      // Pages still to come are added sized anew; what's shown stays shown.
      present(ed, placeImages(sized.doc, sized.images, w, sized.formulas), true, shownTo);
      decorate();
    }, 150);
    return () => clearTimeout(t);
  });

  /**
   * The toolbar's •••: the ways to open the page and what the toolbar has
   * no button for. Deleting from it goes back, as the toolbar's trash does.
   */
  const menuOptions = {
    inReader: true,
    // The desktops' toolbar opens the original and the browser too.
    omit: props.wide ? [...toolbarActions, "open-app", "open-browser"] : toolbarActions,
    onGone: () => props.onBack(),
  } satisfies BookmarkMenuOptions;

  /** Something is selected: the toolbar offers to highlight it. */
  const canHighlight = () => {
    const s = selection();
    return !!s && !s.empty;
  };
  const favorite = () => toggleFavorite(b());
  const remove = () =>
    void deleteBookmark(b()).then((gone) => {
      if (gone) props.onBack();
    });

  /** The Mac's window toolbar has Back and the bookmark's actions (`lib/toolbar.ts`). */
  const native = props.wide && nativeToolbar;
  /** Where the window toolbar's Back ends, from the window's left edge, once it says. */
  const backEnd = signal<number | null>(null);
  /** The page's meta starts after Back, from the content's left edge. */
  const backRoom = () => {
    const end = backEnd();
    return end == null ? 16 + BACK_ROOM : Math.max(16, end - contentLeft() + 10);
  };
  if (native) {
    useToolbar(() => {
      const bm = b();
      return [
        // Back starts where the article's column does, beside the sidebar.
        { kind: "space", id: "lead", x: contentLeft() + 16 },
        {
          kind: "button",
          id: "back",
          symbol: "chevron.left",
          label: "Back to the library",
          onPress: () => props.onBack(),
        },
        { kind: "mark", id: "back-end", onPlace: (_right, left) => backEnd.set(left) },
        { kind: "flex" },
        ...(orphans().length
          ? [
              {
                kind: "button" as const,
                id: "not-found",
                symbol: "text.bubble",
                title: `${orphans().length} not found`,
                label: "Highlights not found",
                onPress: (at: { x: number; y: number }) => showOrphans(at),
              },
            ]
          : []),
        ...(canHighlight()
          ? [
              {
                kind: "button" as const,
                id: "highlight",
                symbol: "highlighter",
                label: "Highlight",
                tint: glyphColors.highlights,
                onPress: () => void addHighlight(),
              },
            ]
          : []),
        {
          kind: "button",
          id: "favorite",
          symbol: bm.favorite ? "star.fill" : "star",
          label: bm.favorite ? "Remove from favorites" : "Add to favorites",
          tint: bm.favorite ? look().favorite : undefined,
          onPress: favorite,
        },
        ...(canShare()
          ? [
              {
                kind: "button" as const,
                id: "share",
                symbol: "square.and.arrow.up",
                label: "Share",
                onPress: () => shareBookmark(b()),
              },
            ]
          : []),
        {
          kind: "button",
          id: "edit",
          symbol: "pencil",
          label: "Edit title, tags and note",
          onPress: () => editBookmark(b()),
        },
        {
          kind: "button",
          id: "original",
          // The page in the app; the compass is the system's browser.
          symbol: "globe",
          label: "Open original",
          onPress: () => openOriginal(b()),
        },
        {
          kind: "button",
          id: "browser",
          symbol: "safari",
          label: "Open in browser",
          onPress: () => openInBrowser(b().url),
        },
        {
          kind: "button",
          id: "delete",
          symbol: "trash",
          label: inTrash(bm) ? "Delete permanently" : "Delete",
          onPress: remove,
        },
        // ••• on a glass of its own, as the design parts it.
        { kind: "gap" },
        {
          kind: "button",
          id: "more",
          symbol: "ellipsis",
          label: "More",
          onPress: (at) => void showBookmarkMenu(b(), { ...menuOptions, at }),
        },
      ];
    });
  }

  return (
    <View
      ref={(r) => {
        host = r;
      }}
      class="flex-1 bg-paper"
      onLayout={(e) => width.set(e.bounds.size.width)}
      onContextMenu={props.wide ? (e) => contextMenu(e.pagePosition) : undefined}
    >
      <If
        when={editor()}
        else={
          <Unavailable
            wide={props.wide}
            status={status()}
            failed={b().contentStatus === "failed" && !retrying()}
            reason={b().contentError}
            onRetry={() => void retry()}
            onOriginal={() => openOriginal(b())}
          />
        }
      >
        {(ed) => (
          <RichEditor
            editor={ed()}
            ref={(r) => {
              view = r;
              // Once its views are up: a press focuses its text view, which
              // would raise iOS's keyboard (Keyboard in src/lib.rs).
              clearTimeout(attachTimer);
              attachTimer = setTimeout(() => {
                Keyboard.keepAway(ARTICLE);
                editMenu.attach();
              }, 0);
              keepAndroidKeyboardAway(ARTICLE);
            }}
            editable={false}
            testID="article"
            accessibilityLabel={ARTICLE}
            onFocus={() => {
              Keyboard.keepAway(ARTICLE);
              editMenu.attach();
            }}
            class="flex-1"
            onSelectionChange={({ selection: s }) => {
              selection.set(s);
            }}
            bubbleMenu={bubble()}
            // Android's own selection bar (Copy, Select all) floats over the
            // selection: the app's bubble goes under it, in sight.
            bubbleMenuPlacement={platform.os === "android" ? "bottom" : undefined}
            classes={{
              // Centred by its margins, not by padding worked out from the
              // width: every block and run of text reads these classes, so a
              // change restyled the whole article on every frame of a resize.
              content: `mx-auto w-full max-w-[${MEASURE + 2 * minPad}px] px-[${minPad}px] pt-[${topPad()}px] pb-32`,
              nodes: {
                paragraph: "text-[18px] leading-[30px] mb-5",
                heading: "font-semibold mt-8 mb-3",
                "heading[level=1]": props.wide
                  ? "text-[34px] leading-[40px] font-bold mt-0 mb-3"
                  : "text-[28px] leading-[34px] font-bold mt-0 mb-2",
                "heading[level=2]": "text-[24px] leading-[31px]",
                "heading[level=3]": "text-[20px] leading-[27px]",
                blockquote: `pl-4 border-l-2 border-rule`,
                // A panel of its own, as code is set apart on the page it came from.
                codeBlock: `mt-1 mb-6 rounded-lg px-4 py-3 font-mono text-[13px] leading-[20px] bg-paper-deep border border-rule`,
                table: "my-6",
                tableCell: `px-3 py-2 border-b border-rule`,
                tableHeader: `px-3 py-2 border-b-2 border-rule font-semibold`,
                horizontalRule: `my-8 border-t border-rule`,
                // Paragraphs in cells (compactCells).
                "paragraph[textAlign=left]": "text-[15px] leading-[22px] mb-0",
                // A paragraph of pictures only (markPictureParagraphs): no line height.
                "paragraph[textAlign=right]": "text-center leading-[0px] mb-5",
                // A formula of its own (typesetMath).
                "paragraph[textAlign=center]": "text-center text-[18px] leading-[30px] mb-5",
                // Formulas in text lowered to the baseline (depthTitle).
                ...depthClasses,
                // The article's head (withHead): the site over the title,
                // what it is under it, then the bookmark's note in the
                // head's own face (it's about the page, not of it), a
                // hairline closing the head off from the article.
                "paragraph[lofu=kicker]":
                  "font-[system-ui] text-[12px] leading-[16px] tracking-wide font-medium text-stamp mb-1.5",
                "paragraph[lofu=meta]": `font-[system-ui] text-[13px] leading-[18px] text-ink-faint ${
                  props.wide ? "mb-5" : "mb-6"
                }`,
                "paragraph[lofu=note]": `font-[system-ui] text-ink-soft mb-3 ${noteType}`,
                "paragraph[lofu=noteEnd]": `font-[system-ui] text-ink-soft pb-6 mb-7 border-b border-rule ${noteType}`,
              },
              marks: {
                code: `font-mono text-[15px] rounded-sm bg-selected`,
                bold: "font-bold",
                italic: "italic",
                link: `text-stamp underline`,
                // Footnote numbers: the editor can't raise text, so small and in the accent.
                superscript: `text-[12px] font-semibold text-stamp`,
                // Scripts of formulas Unicode has no raised or lowered letters for.
                mathSub: "text-[13px]",
                mathSup: "text-[13px]",
                // The bookmark's tags in the head's meta line.
                tagInk: "text-tag",
              },
            }}
            styles={{
              root: { color: look().ink, fontFamily: fonts.serif },
              // A pale stamp, so a selection never reads as a saved highlight.
              selection: { backgroundColor: `${look().stamp}38` },
            }}
          />
        )}
      </If>
      <If when={!props.wide}>
        {/* Phones: Share, the highlights and the original, on glass over the
            article's foot. */}
        <View
          class="absolute right-0 left-0 flex-row items-center justify-between px-6"
          // Level with the search bar on the pages before it.
          style={{ bottom: footBottom(safeArea().bottom), pointerEvents: "box-none" }}
        >
          {/* iOS 26: the text fades out under the buttons, as under any bar. */}
          {nativeScrollEdges && <ScrollEdge edge="bottom" layout={edgeLayout()} />}
          <View style={{ width: 48 }}>
            <If when={canShare()}>
              <RoundGlassButton
                name="share"
                label="Share"
                testID="reader-share"
                diameter={48}
                color={look().stamp}
                onPress={() => shareBookmark(b())}
              />
            </If>
          </View>
          <If when={placed().length || orphans().length}>
            <If
              when={iosGlass}
              else={
                <View
                  role={orphans().length ? "button" : undefined}
                  accessibilityLabel={
                    orphans().length ? `${highlights()}: show those not found` : undefined
                  }
                  onPress={orphans().length ? () => showOrphans() : undefined}
                  class="h-12 flex-row items-center gap-2 rounded-full px-5"
                  style={{ ...glass(), borderCurve: "continuous" }}
                >
                  <GlassTint />
                  <Icon name="pencil" size={16} class="tint-stamp" />
                  <Text testID="highlight-count" class="text-stamp" style={{ fontSize: 15 }}>
                    {underCaret() ? shortHighlights() : highlights()}
                  </Text>
                </View>
              }
            >
              <SystemGlassButton
                icon="pencil"
                title={underCaret() ? shortHighlights() : highlights()}
                label={orphans().length ? `${highlights()}: show those not found` : highlights()}
                tint={look().stamp}
                testID="highlight-count"
                style={{ height: 48 }}
                onPress={() => {
                  if (orphans().length) showOrphans();
                }}
              />
            </If>
          </If>
          <RoundGlassButton
            name="globe"
            label="Open original"
            testID="reader-original"
            diameter={48}
            color={look().stamp}
            onPress={() => openOriginal(b())}
          />
        </View>
        <LostSheet
          open={lostSheet()}
          lost={orphans()}
          onDone={() => lostSheet.set(false)}
          onRemove={(h) => void removeLost([h])}
        />
      </If>
      <If when={!props.wide && platform.os === "ios"}>
        <TopEdge layout={edgeLayout()} inset hard />
      </If>
      <If when={props.wide}>
        {/* Floats over the article: the text scrolls under the glass and fades
            out beneath it (the scroll edge). */}
        <View
          class="absolute top-0 right-0 left-0"
          style={{ height: TOOLBAR + 30, backgroundImage: look().edgeFade, pointerEvents: "none" }}
        />
        <View
          desktop={{ windowDrag: true }}
          class="absolute top-0 right-0 left-0 flex-row items-center gap-2.5"
          style={{
            // With the window's toolbar, Back and the actions are its items:
            // the row keeps the article's title, beside Back and clear of the
            // items at the trailing end.
            height: native ? TOOLBAR : TOOLBAR + 8,
            paddingTop: native ? 0 : 8,
            paddingLeft: (props.toolbarInset ?? 0) + (native ? backRoom() : 16),
            paddingRight: native ? actionsRoom() : 16,
          }}
        >
          <If when={!native}>
            <RoundGlassButton
              name="back"
              label="Back to the library"
              testID="back"
              onPress={props.onBack}
            />
          </If>
          {/* The article's title over its site. */}
          <View class="flex-1 px-1" style={{ flexShrink: 1 }}>
            <Text
              testID="reader-title"
              class="truncate text-ink"
              style={{ fontSize: 13, lineHeight: 16, fontWeight: "600" }}
            >
              {displayTitle(b())}
            </Text>
            <Text
              testID="reader-site"
              class="truncate text-ink-faint"
              style={{ fontSize: 11, lineHeight: 13 }}
            >
              {/* With how many highlights it has (those not found have their pill). */}
              {placed().length
                ? `${site()} · ${placed().length} highlight${placed().length === 1 ? "" : "s"}`
                : site()}
            </Text>
          </View>
          <If when={!native}>
            <GlassGroup>
              <If when={orphans().length}>
                <View
                  role="button"
                  accessibilityLabel="Highlights not found"
                  testID="highlight-count"
                  onPress={(e) => showOrphans(e?.pagePosition)}
                  class="h-[26px] flex-row items-center gap-1.5 rounded-full bg-selected px-2.5 active:opacity-60"
                >
                  <Icon name="note" size={14} />
                  <Text class="text-ink-soft" style={{ fontSize: 13 }}>
                    {`${orphans().length} not found`}
                  </Text>
                </View>
              </If>
              <If when={canHighlight()}>
                <IconButton
                  name="highlighter"
                  label="Highlight"
                  testID="highlight"
                  color={glyphColors.highlights}
                  onPress={() => void addHighlight()}
                />
              </If>
              <IconButton
                name={b().favorite ? "starFill" : "star"}
                label={b().favorite ? "Remove from favorites" : "Add to favorites"}
                iconClass={b().favorite ? "tint-favorite" : undefined}
                onPress={favorite}
              />
              <If when={canShare()}>
                <IconButton name="share" label="Share" onPress={() => shareBookmark(b())} />
              </If>
              <IconButton
                name="pencil"
                label="Edit title, tags and note"
                onPress={() => editBookmark(b())}
              />
              <IconButton
                // In the app (the globe), or where there's none, the system's browser.
                name={hasBrowser ? "globe" : "compass"}
                label="Open original"
                onPress={() => openOriginal(b())}
              />
              <If when={hasBrowser}>
                <IconButton
                  name="compass"
                  label="Open in browser"
                  onPress={() => openInBrowser(b().url)}
                />
              </If>
              <IconButton
                name="trash"
                label={inTrash(b()) ? "Delete permanently" : "Delete"}
                onPress={remove}
              />
            </GlassGroup>
            <GlassGroup round>
              <If
                when={nativeMenus}
                else={
                  <BookmarkDropdown
                    b={b()}
                    options={menuOptions}
                    trigger={<IconButton name="more" label="More" />}
                  />
                }
              >
                <IconButton
                  name="more"
                  label="More"
                  onPress={(e) =>
                    void showBookmarkMenu(b(), { ...menuOptions, at: e?.pagePosition })
                  }
                />
              </If>
            </GlassGroup>
          </If>
        </View>
        <If when={lostAt()}>
          {(at) => (
            <LostPopover
              lost={orphans()}
              right={at().right}
              top={at().top}
              onKeep={() => lostAt.set(null)}
              onRemove={() => void removeLost(orphans())}
            />
          )}
        </If>
      </If>
    </View>
  );
}

const quoted = (h: Highlight) => `“${h.quote.trim()}”`;

/**
 * The desktops: the highlights the text has lost, in a popover under the
 * toolbar's "N not found", to keep or remove together. `x`: where the
 * popover's right edge goes, from the page's left.
 */
function LostPopover(props: {
  lost: Highlight[];
  right: number;
  top: number;
  onKeep: () => void;
  onRemove: () => void;
}) {
  const n = () => props.lost.length;
  return (
    <>
      {/* A press anywhere else closes it, as a popover does. */}
      <View class="absolute inset-0" onPress={props.onKeep} />
      <View
        testID="lost-highlights"
        role="dialog"
        accessibilityLabel={`${n()} highlight${n() === 1 ? " isn't" : "s aren't"} in the text`}
        class="absolute gap-2.5 rounded-[14px] border border-rule bg-card-hover p-4"
        style={{ top: props.top, right: props.right, width: 340, boxShadow: look().popupShadow }}
      >
        <Text class="text-ink" style={{ fontSize: 13, lineHeight: 16, fontWeight: "600" }}>
          {n() === 1 ? "A highlight isn't in the text" : `${n()} highlights aren't in the text`}
        </Text>
        <Text class="-mt-1 text-ink-faint" style={{ fontSize: 12, lineHeight: 16 }}>
          The page changed since {n() === 1 ? "it was" : "they were"} made.
        </Text>
        <Scroll style={{ maxHeight: 320 }} contentClass="gap-2.5">
          {props.lost.map((h) => (
            <View class="rounded-md p-2" style={{ backgroundColor: `${look().highlight}59` }}>
              <Text
                class="text-ink"
                style={{ fontFamily: fonts.serif, fontSize: 14, lineHeight: 20 }}
              >
                {quoted(h)}
              </Text>
            </View>
          ))}
        </Scroll>
        <View class="flex-row justify-end gap-2 pt-0.5">
          <Pill label="Keep" size="small" quiet onPress={props.onKeep} />
          <Pill
            label={n() === 1 ? "Remove it" : "Remove them"}
            size="small"
            destructive
            testID="remove-lost"
            onPress={props.onRemove}
          />
        </View>
      </View>
    </>
  );
}

/** A card that a swipe to the left takes away (`onRemove` once it's gone). */
function SwipeAway(props: { children: JSX.Element; onRemove: () => void; label: string }) {
  const x = createAnimatedValue(0);
  const width = signal(360);
  return (
    <View
      onLayout={(e) => width.set(e.bounds.size.width)}
      pan={{ x }}
      accessibilityActions={[{ name: "delete", label: props.label }]}
      onAccessibilityAction={(e) => {
        if (e.actionName === "delete") props.onRemove();
      }}
      onPanEnd={(e) => {
        const at = e.value?.x ?? 0;
        const heading = at + e.velocity.x * 0.2;
        if (!e.cancelled && heading < -width() / 3) {
          void x
            .timing(-width() - 40, { duration: reduceMotion() ? 0 : 180, easing: [...curve.out] })
            .then(() => props.onRemove());
        } else void x.spring(0, { velocity: e.velocity.x, stiffness: 420, damping: 38 });
      }}
      style={{ transform: [{ translateX: x }] }}
    >
      {props.children}
    </View>
  );
}

/**
 * Phones: the highlights the text has lost, in a sheet: each quote a card
 * that a swipe removes; Done keeps the rest.
 */
function LostSheet(props: {
  open: boolean;
  lost: Highlight[];
  onDone: () => void;
  onRemove: (h: Highlight) => void;
}) {
  const n = () => props.lost.length;
  return (
    <Dialog
      open={props.open && n() > 0}
      presentation="pageSheet"
      detents={["medium", "large"]}
      grabber
      onOpenChange={(e) => {
        if (!e.open) props.onDone();
      }}
      backdropClass={platform.os === "ios" ? undefined : "bg-black/30"}
      class={
        platform.os === "ios"
          ? "flex-1 bg-paper"
          : "mt-auto w-full overflow-hidden rounded-t-[28px] bg-paper"
      }
      style={platform.os === "ios" ? undefined : { height: "55%" }}
    >
      <View testID="lost-highlights" class="flex-row items-center px-4 pt-5 pb-3">
        <View style={{ width: 76 }} />
        <Text
          class="flex-1 text-center text-ink"
          style={{ fontFamily: fonts.serif, fontSize: 17, fontWeight: "600" }}
        >
          {`${n()} Not Found`}
        </Text>
        <View style={{ width: 76 }} class="items-end">
          <View
            role="button"
            accessibilityLabel="Done"
            testID="lost-done"
            onPress={props.onDone}
            class="h-10 justify-center rounded-full bg-card px-4 active:opacity-70"
            style={{ boxShadow: look().glassShadow }}
          >
            <Text class="text-stamp" style={{ fontSize: 17, fontWeight: "600" }}>
              Done
            </Text>
          </View>
        </View>
      </View>
      <Scroll class="flex-1" contentClass="gap-3 px-4 pb-10">
        {props.lost.map((h) => (
          <SwipeAway label="Remove" onRemove={() => props.onRemove(h)}>
            <View class="rounded-[20px] bg-card px-5 py-4">
              <Text
                class="text-ink"
                style={{ fontFamily: fonts.serif, fontSize: 18, lineHeight: 26 }}
              >
                {quoted(h)}
              </Text>
            </View>
          </SwipeAway>
        ))}
        <Text class="px-5 text-ink-faint" style={{ fontSize: 13, lineHeight: 18 }}>
          The article changed since these were made, so they can't be placed in it. Swipe to remove
          one.
        </Text>
      </Scroll>
    </Dialog>
  );
}

/** Phones: a highlight's card over it, with its quote, Copy and Remove Highlight. */
function HighlightCard(props: { quote: string; onCopy: () => void; onRemove: () => void }) {
  const button = (label: string, onPress: () => void, testID: string) => (
    <View
      role="button"
      accessibilityLabel={label}
      testID={testID}
      onPress={onPress}
      class="h-11 items-center justify-center rounded-full bg-paper-deep active:opacity-60"
    >
      <Text class="text-stamp" style={{ fontFamily: "system-ui", fontSize: 15 }}>
        {label}
      </Text>
    </View>
  );
  return (
    <View
      testID="highlight-card"
      class="gap-3 rounded-[24px] bg-card p-4"
      style={{ width: 262, boxShadow: look().menuShadow, borderCurve: "continuous" }}
    >
      <Text
        class="px-1 text-ink"
        // Over the article, which would lend it the reading serif.
        style={{ fontFamily: "system-ui", fontSize: 16, lineHeight: 21, numberOfLines: 4 }}
      >
        {`“${props.quote.trim()}”`}
      </Text>
      {button("Copy", props.onCopy, "copy-highlight")}
      {button("Remove Highlight", props.onRemove, "remove-highlight")}
    </View>
  );
}

/** A capsule of the app's: the accent filled (`primary`), else on the card. */
function Pill(props: {
  label: string;
  onPress: () => void;
  primary?: boolean;
  testID?: string;
  size?: "small" | "regular";
  /** On a quiet fill (Keep). */
  quiet?: boolean;
  /** The label in the accent (Remove), on a quiet fill. */
  destructive?: boolean;
}) {
  const small = props.size === "small";
  return (
    <View
      role="button"
      accessibilityLabel={props.label}
      testID={props.testID}
      onPress={props.onPress}
      class={`items-center justify-center rounded-full active:opacity-70 ${
        props.primary
          ? "bg-stamp"
          : props.destructive || props.quiet
            ? "bg-selected"
            : "border border-rule bg-card"
      }`}
      style={{ height: small ? 28 : 36, paddingHorizontal: small ? 14 : 16 }}
    >
      <Text
        class={props.primary ? "text-on-fill" : props.destructive ? "text-stamp" : "text-ink"}
        style={{ fontSize: small ? 13 : 15, fontWeight: "500" }}
      >
        {props.label}
      </Text>
    </View>
  );
}

/**
 * The reader without text: loading, still being fetched, offline, or a page
 * lofu couldn't read, which says why and offers to read it again (the
 * primary action) or to open the original. Centred in the pane.
 */
function Unavailable(props: {
  wide: boolean;
  status: string;
  /** The page couldn't be read: it can be tried again. */
  failed: boolean;
  reason: string | null;
  onRetry: () => void;
  onOriginal: () => void;
}) {
  const loading = () => props.status === "Loading…";
  return (
    <View
      class="flex-1 items-center justify-center px-10"
      style={{ paddingBottom: props.wide ? 40 : 140 }}
    >
      <If
        when={props.failed && !props.wide}
        else={
          <View class="items-center gap-4" style={{ maxWidth: 420 }}>
            <Text
              class="text-center text-ink-soft"
              style={
                props.wide && !loading()
                  ? { fontFamily: fonts.serif, fontSize: 19, lineHeight: 25, fontWeight: "600" }
                  : { fontSize: 15, lineHeight: 21 }
              }
            >
              {props.status}
            </Text>
            <If when={!loading()}>
              <View class="flex-row items-center gap-2">
                <If when={props.failed}>
                  <Pill
                    label="Try reading it again"
                    primary
                    size="small"
                    testID="retry"
                    onPress={props.onRetry}
                  />
                </If>
                <Pill
                  label="Open original"
                  size="small"
                  testID="open-original"
                  onPress={props.onOriginal}
                />
              </View>
            </If>
          </View>
        }
      >
        {/* Phones: as the system's "content unavailable" view. */}
        <View class="items-center">
          <Image
            src={unreadableIcon}
            class="tint-ink-faint"
            style={{ width: 52, height: 60 }}
            accessibilityElementsHidden
          />
          <Text
            class="pt-[18px] text-center text-ink"
            style={{ fontSize: 22, lineHeight: 28, fontWeight: "700" }}
          >
            lofu Couldn't Read This Page
          </Text>
          <Text class="pt-2 text-center text-ink-soft" style={{ fontSize: 15, lineHeight: 21 }}>
            {`${props.reason ? `${props.reason}\n\n` : ""}Pages behind a login save in full from the browser extension.`}
          </Text>
          <View class="pt-[22px]">
            <Pill label="Try Reading It Again" primary testID="retry" onPress={props.onRetry} />
          </View>
          <View
            role="button"
            accessibilityLabel="Open Original"
            testID="open-original"
            onPress={props.onOriginal}
            class="pt-4 active:opacity-60"
          >
            <Text class="text-stamp" style={{ fontSize: 15, lineHeight: 20 }}>
              Open Original
            </Text>
          </View>
        </View>
      </If>
    </View>
  );
}
