// The reader page's script: maps the article's text to the DOM, anchors
// highlights with W3C text-quote selectors (a port of
// packages/shared/src/anchor.ts, offsets in UTF-16 as the server's), turns a
// selection into a highlight, reports taps on highlights and how far the
// reader got. Talks to the app through `webkit.messageHandlers.lofu`.
(() => {
  const post = (m) => window.webkit?.messageHandlers?.lofu?.postMessage(m);
  const content = () => document.getElementById("content");
  const BLOCK =
    "p,h1,h2,h3,h4,h5,h6,li,blockquote,pre,td,th,div,section,figure,figcaption,tr,dt,dd";
  const SKIP = "sup.fnref, a.fn-back";

  // ---- anchor.ts -----------------------------------------------------------
  const CONTEXT = 32;
  const isSpace = (c) => /\s/u.test(c);
  function normalize(s) {
    let text = "";
    const map = [];
    let pending = -1;
    for (let i = 0; i < s.length; i++) {
      const c = s[i];
      if (isSpace(c)) {
        if (pending < 0 && text.length > 0) pending = i;
        continue;
      }
      if (pending >= 0) {
        text += " ";
        map.push(pending);
        pending = -1;
      }
      text += c;
      map.push(i);
    }
    return { text, map };
  }
  const collapse = (s) => normalize(s).text;
  function quoteAt(text, start, end) {
    return {
      quote: collapse(text.slice(start, end)),
      prefix: collapse(text.slice(Math.max(0, start - CONTEXT * 2), start)).slice(-CONTEXT),
      suffix: collapse(text.slice(end, end + CONTEXT * 2)).slice(0, CONTEXT),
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

  // ---- The text index ------------------------------------------------------
  /** The article's text, blocks joined by newlines, and where each text node starts in it. */
  function index() {
    const nodes = [];
    let text = "";
    let lastBlock = null;
    const walker = document.createTreeWalker(content(), NodeFilter.SHOW_TEXT, {
      acceptNode: (n) =>
        n.parentElement && !n.parentElement.closest(SKIP)
          ? NodeFilter.FILTER_ACCEPT
          : NodeFilter.FILTER_REJECT,
    });
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      const block = n.parentElement.closest(BLOCK);
      if (block !== lastBlock && text.length > 0) text += "\n";
      lastBlock = block;
      nodes.push({ node: n, start: text.length });
      text += n.data;
    }
    return { text, nodes };
  }

  /** The global offset of a DOM boundary point. */
  function offsetOf(idx, container, offset) {
    if (container.nodeType === Node.TEXT_NODE) {
      const e = idx.nodes.find((x) => x.node === container);
      if (e) return e.start + offset;
    }
    // An element boundary: the first indexed text at or after it.
    const r = document.createRange();
    r.setStart(container, offset);
    for (const e of idx.nodes) {
      const p = document.createRange();
      p.selectNode(e.node);
      if (r.compareBoundaryPoints(Range.START_TO_START, p) <= 0) return e.start;
    }
    return idx.text.length;
  }

  /** Wraps the text between two global offsets in marks for highlight `id`. */
  function wrap(idx, start, end, id) {
    let first = null;
    for (const e of idx.nodes) {
      const len = e.node.data.length;
      const s = Math.max(start, e.start);
      const t = Math.min(end, e.start + len);
      if (s >= t) continue;
      let node = e.node;
      if (t - e.start < len) node.splitText(t - e.start);
      if (s - e.start > 0) node = node.splitText(s - e.start);
      const mark = document.createElement("mark");
      mark.className = "lofu-hl";
      mark.dataset.id = id;
      node.parentNode.insertBefore(mark, node);
      mark.appendChild(node);
      first = first || mark;
    }
    return first;
  }

  function unwrap(id) {
    for (const m of document.querySelectorAll(`mark.lofu-hl[data-id="${CSS.escape(id)}"]`)) {
      const parent = m.parentNode;
      while (m.firstChild) parent.insertBefore(m.firstChild, m);
      parent.removeChild(m);
      parent.normalize();
    }
  }

  /** Draws highlights; reports the ids whose words the text no longer has. */
  function setHighlights(list) {
    for (const m of [...document.querySelectorAll("mark.lofu-hl")]) unwrap(m.dataset.id);
    const missing = [];
    for (const h of list) {
      const idx = index();
      const hit = findQuote(idx.text, h);
      if (hit) wrap(idx, hit.start, hit.end, h.id);
      else missing.push(h.id);
    }
    post({ type: "orphans", ids: missing });
  }

  // ---- Selection, taps, links --------------------------------------------
  function highlightSelection() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || !sel.rangeCount) return false;
    const range = sel.getRangeAt(0);
    if (!content().contains(range.commonAncestorContainer)) return false;
    const idx = index();
    const start = offsetOf(idx, range.startContainer, range.startOffset);
    const end = offsetOf(idx, range.endContainer, range.endOffset);
    if (end <= start) return false;
    const q = quoteAt(idx.text, start, end);
    if (!q.quote) return false;
    sel.removeAllRanges();
    post({ type: "highlight", ...q });
    return true;
  }

  function addHighlight(h) {
    const idx = index();
    const hit = findQuote(idx.text, h);
    if (hit) wrap(idx, hit.start, hit.end, h.id);
    return !!hit;
  }

  document.addEventListener("click", (e) => {
    const mark = e.target.closest?.("mark.lofu-hl");
    if (mark && window.getSelection()?.isCollapsed !== false) {
      const r = mark.getBoundingClientRect();
      post({ type: "tap", id: mark.dataset.id, x: r.left + r.width / 2, y: r.top });
      e.preventDefault();
      return;
    }
    const a = e.target.closest?.("a[href]");
    if (a) {
      const href = a.getAttribute("href");
      e.preventDefault();
      if (href.startsWith("#")) {
        document
          .getElementById(href.slice(1))
          ?.scrollIntoView({ behavior: "smooth", block: "center" });
        return;
      }
      post({ type: "link", href: a.href });
    }
  });

  // ---- Reading progress ------------------------------------------------------
  function progress() {
    const max = document.documentElement.scrollHeight - window.innerHeight;
    if (max <= 4) return 1;
    const p = window.scrollY / max;
    return p >= 0.995 ? 1 : Math.max(0, Math.min(1, p));
  }
  let pendingProgress = null;
  window.addEventListener(
    "scroll",
    () => {
      if (pendingProgress) return;
      pendingProgress = setTimeout(() => {
        pendingProgress = null;
        post({ type: "progress", value: progress() });
      }, 800);
    },
    { passive: true },
  );

  /** Places the highlights, goes back to where the reader was, then shows the text. */
  function start(opts) {
    setHighlights(opts.highlights || []);
    const go = () => {
      const p = opts.progress || 0;
      if (p > 0.01 && p < 0.995) {
        const max = document.documentElement.scrollHeight - window.innerHeight;
        window.scrollTo(0, p * max);
      }
      document.body.classList.add("ready");
      post({ type: "ready" });
    };
    requestAnimationFrame(() => requestAnimationFrame(go));
  }

  window.lofu = {
    start,
    setHighlights,
    addHighlight,
    removeHighlight: unwrap,
    highlightSelection,
    progress,
  };
})();
