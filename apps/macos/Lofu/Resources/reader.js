// The reader's page: highlights anchored with W3C TextQuoteSelectors (a port
// of packages/shared/src/anchor.ts, kept in step with it and with
// LofuCore/Anchor.swift) and making one from the selection.

window.lofu = (() => {
  const post = (msg) => window.webkit?.messageHandlers?.lofu?.postMessage(msg);

  // ---- anchor.ts ----------------------------------------------------------
  const CONTEXT_CHARS = 32;
  const isSpace = (c) => /\s/u.test(c);
  function normalize(s) {
    let text = "";
    const map = [];
    let pendingSpace = -1;
    for (let i = 0; i < s.length; i++) {
      const c = s[i];
      if (isSpace(c)) {
        if (pendingSpace < 0 && text.length > 0) pendingSpace = i;
        continue;
      }
      if (pendingSpace >= 0) {
        text += " ";
        map.push(pendingSpace);
        pendingSpace = -1;
      }
      text += c;
      map.push(i);
    }
    return { text, map };
  }
  const collapse = (s) => normalize(s).text;
  function quoteAt(text, start, end, context = CONTEXT_CHARS) {
    return {
      quote: collapse(text.slice(start, end)),
      prefix: collapse(text.slice(Math.max(0, start - context * 2), start)).slice(-context),
      suffix: collapse(text.slice(end, end + context * 2)).slice(0, context),
    };
  }
  function commonSuffix(a, b) {
    let n = 0;
    while (n < a.length && n < b.length && a[a.length - 1 - n] === b[b.length - 1 - n]) n++;
    return n;
  }
  function commonPrefix(a, b) {
    let n = 0;
    while (n < a.length && n < b.length && a[n] === b[n]) n++;
    return n;
  }
  function findQuote(text, q) {
    const quote = collapse(q.quote);
    if (!quote) return null;
    const norm = normalize(text);
    const prefix = collapse(q.prefix || "");
    const suffix = collapse(q.suffix || "");
    let best = -1;
    let bestScore = -1;
    for (let at = norm.text.indexOf(quote); at !== -1; at = norm.text.indexOf(quote, at + 1)) {
      const before = norm.text.slice(Math.max(0, at - prefix.length - 1), at).trimEnd();
      const after = norm.text
        .slice(at + quote.length, at + quote.length + suffix.length + 1)
        .trimStart();
      const score =
        commonSuffix(before, prefix.trimEnd()) + commonPrefix(after, suffix.trimStart());
      if (score > bestScore) {
        best = at;
        bestScore = score;
        if (score === prefix.trim().length + suffix.trim().length) break;
      }
    }
    if (best < 0) return null;
    return { start: norm.map[best], end: norm.map[best + quote.length - 1] + 1 };
  }

  // ---- The article's text ------------------------------------------------
  const root = () => document.getElementById("article");
  const BLOCKS = new Set([
    "P",
    "LI",
    "H1",
    "H2",
    "H3",
    "H4",
    "H5",
    "H6",
    "PRE",
    "BLOCKQUOTE",
    "TD",
    "TH",
    "FIGCAPTION",
    "DIV",
    "DD",
    "DT",
    "SECTION",
    "TABLE",
    "TR",
    "UL",
    "OL",
    "FIGURE",
    "ARTICLE",
  ]);
  const blockOf = (n) => {
    for (let e = n.parentElement; e; e = e.parentElement) if (BLOCKS.has(e.tagName)) return e;
    return null;
  };
  /** The text of the article, blocks apart, and where each text node starts in it. */
  function index() {
    const r = root();
    const entries = [];
    let text = "";
    let last = null;
    if (!r) return { text, entries };
    const walker = document.createTreeWalker(r, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) =>
        n.parentElement?.closest("script,style,.math.tex[aria-hidden]")
          ? NodeFilter.FILTER_REJECT
          : NodeFilter.FILTER_ACCEPT,
    });
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      const block = blockOf(n);
      if (last && block !== last) text += "\n";
      last = block;
      entries.push({ node: n, start: text.length });
      text += n.data;
    }
    return { text, entries };
  }
  /** The place in `idx.text` of a DOM boundary point. */
  function offsetOf(idx, container, offset) {
    const pre = document.createRange();
    pre.setStart(root(), 0);
    try {
      pre.setEnd(container, offset);
    } catch {
      return 0;
    }
    let at = 0;
    for (const e of idx.entries) {
      if (e.node === container) return e.start + Math.min(offset, e.node.length);
      if (
        pre.isPointInRange(e.node, e.node.length) &&
        pre.comparePoint(e.node, e.node.length) === 0
      ) {
        at = e.start + e.node.length;
      } else {
        return Math.max(at, e.start);
      }
    }
    return at;
  }

  // ---- Highlights --------------------------------------------------------
  let highlights = [];
  function unwrapAll() {
    for (const m of document.querySelectorAll("mark.lofu-hl")) {
      const p = m.parentNode;
      while (m.firstChild) p.insertBefore(m.firstChild, m);
      p.removeChild(m);
      p.normalize();
    }
  }
  function wrap(idx, start, end, id) {
    const parts = [];
    for (const e of idx.entries) {
      const s = Math.max(start, e.start);
      const t = Math.min(end, e.start + e.node.length);
      if (s < t) parts.push({ node: e.node, from: s - e.start, to: t - e.start });
    }
    for (const p of parts) {
      let node = p.node;
      if (!node.data.slice(p.from, p.to).trim() && parts.length > 1) continue;
      if (p.to < node.length) node.splitText(p.to);
      if (p.from > 0) node = node.splitText(p.from);
      const mark = document.createElement("mark");
      mark.className = "lofu-hl";
      mark.dataset.id = id;
      node.parentNode.insertBefore(mark, node);
      mark.appendChild(node);
    }
  }
  /** Draws every highlight it can place; tells the app which it couldn't. */
  function apply(list) {
    highlights = list || [];
    unwrapAll();
    const lost = [];
    for (const h of highlights) {
      const idx = index();
      const r = findQuote(idx.text, h);
      if (!r) lost.push(h.id);
      else wrap(idx, r.start, r.end, h.id);
    }
    post({ type: "orphans", ids: lost });
    return lost;
  }
  function selectionQuote() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || !sel.rangeCount) return null;
    const range = sel.getRangeAt(0);
    const r = root();
    if (!r?.contains(range.commonAncestorContainer)) return null;
    const idx = index();
    const start = offsetOf(idx, range.startContainer, range.startOffset);
    const end = offsetOf(idx, range.endContainer, range.endOffset);
    if (end <= start) return null;
    const q = quoteAt(idx.text, start, end);
    return q.quote ? q : null;
  }
  document.addEventListener("selectionchange", () => {
    const sel = window.getSelection();
    const on = !!sel && !sel.isCollapsed && !!root()?.contains(sel.anchorNode);
    post({ type: "selection", on });
  });
  document.addEventListener("click", (ev) => {
    const mark = ev.target.closest?.("mark.lofu-hl");
    if (mark && window.getSelection()?.isCollapsed) {
      ev.preventDefault();
      post({ type: "highlight", id: mark.dataset.id, x: ev.clientX, y: ev.clientY });
    }
  });

  function init(opts) {
    apply(opts.highlights || []);
    document.body.classList.add("shown");
  }

  return {
    init,
    apply,
    selectionQuote,
    clearSelection: () => window.getSelection()?.removeAllRanges(),
    _anchor: { quoteAt, findQuote },
  };
})();
