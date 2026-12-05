/**
 * Worst-case libraries for the reader, shaped as `/v1/sync` sends them, so
 * they enter where the demo data does (the network), not through the
 * components. `bun e2e/worst/run.ts` renders each state and writes
 * screenshots; see the comment there.
 *
 * Every value is something a real library holds, or the server's own limit
 * (packages/shared/src/schemas.ts: titles 1000, collection names 200, tags
 * 64 and 100 of them on a bookmark).
 */

export const S = "https://lofu.test";

type Over = Record<string, unknown>;
let seq = 1;
export const bookmark = (id: string, over: Over = {}) => ({
  id,
  url: `https://example.com/${id}`,
  title: `Article ${id}`,
  excerpt: `About ${id}.`,
  note: null,
  coverUrl: null,
  faviconUrl: "/favicon.ico",
  domain: "example.com",
  type: "article",
  tags: [] as string[],
  collectionId: null,
  favorite: false,
  trashed: false,
  wordCount: 1200,
  contentStatus: "ok",
  contentError: null,
  createdAt: "2026-11-05T10:00:00.000Z",
  updatedAt: "2026-11-05T10:00:00.000Z",
  deletedAt: null,
  seq: seq++,
  ...over,
});

const collection = (id: string, name: string, sort: number) => ({
  id,
  name,
  parentId: null,
  sort,
  color: null,
  deletedAt: null,
  seq: seq++,
});

const highlight = (id: string, bookmarkId: string) => ({
  id,
  bookmarkId,
  quote: "x",
  prefix: "",
  suffix: "",
  note: null,
  color: null,
});

/** The kind data the app was designed against: short names, everything filled in. */
export const demo = {
  cursor: 9,
  hasMore: false,
  collections: [collection("c1", "Homelab", 1), collection("c2", "Reading", 2)],
  bookmarks: [
    bookmark("a", {
      title: "Running a homelab on three Raspberry Pis",
      excerpt: "What I learned keeping a cluster alive for a year.",
      collectionId: "c1",
      tags: ["homelab", "rust"],
      createdAt: "2026-11-04T10:00:00.000Z",
    }),
    bookmark("b", {
      title: "Notes on writing well",
      excerpt: "Short sentences, concrete nouns.",
      favorite: true,
      collectionId: "c2",
      createdAt: "2026-11-03T10:00:00.000Z",
    }),
    bookmark("c", {
      title: "A tour of the Rust borrow checker",
      excerpt: "Lifetimes without the tears.",
      tags: ["rust"],
      createdAt: "2026-11-02T10:00:00.000Z",
    }),
  ],
  highlights: [highlight("h1", "a")],
};

export const LONG_COLLECTION =
  "Machine Learning Papers — To Read Before the NeurIPS 2026 Deadline (and Rebuttals)";
/** The longest a tag can be (64), as people name them: words joined by dashes. */
export const LONG_TAG = "distributed-training-infrastructure-and-large-scale-model-serving";
const MANY_TAGS = [
  "machine-learning",
  "scaling-laws",
  "llm",
  "papers",
  "to-read",
  "neurips-2026",
  "long-context",
  "retrieval",
  "benchmarks",
  "compute-optimal",
  "data",
  "evaluation",
  "transformers",
  "论文",
];

/** One of every way real data goes wrong, spread over the first rows. */
export const worst = {
  cursor: 99,
  hasMore: false,
  collections: [
    collection("c-long", LONG_COLLECTION, 1),
    collection("c-x", "X", 2),
    collection("c-cjk", "机器学习与深度学习论文精读笔记", 3),
    collection("c-emoji", "🎧 Podcasts & Long-form Audio", 4),
    collection("c-ar", "قراءات للعطلة", 5),
  ],
  bookmarks: [
    // An academic title, every tag, a long note, a favorite with many highlights.
    bookmark("w1", {
      title:
        "Scaling Laws for Neural Language Models Revisited: Compute-Optimal Training, Data Repetition, and the Surprising Effectiveness of Small Models on Long-Context Retrieval Benchmarks",
      url: "https://arxiv.org/abs/2611.04821",
      domain: "arxiv.org",
      excerpt:
        "We revisit the empirical scaling laws for transformer language models across six orders of magnitude of compute and find that, contrary to prior work, data repetition up to sixteen epochs incurs negligible loss when the tokenizer is held fixed and the learning-rate schedule is re-tuned per run.",
      note: "Read §4 before the reading group on Thursday — Aleksandra says the ablation in Table 3 contradicts Chinchilla, but I think they changed the tokenizer between runs. Check appendix C.2 and the released configs on GitHub before arguing about it.",
      collectionId: "c-long",
      tags: [...MANY_TAGS, LONG_TAG],
      favorite: true,
      wordCount: 18_400,
      createdAt: "2026-12-05T08:12:00.000Z",
    }),
    // No title: the URL stands in for it, a long one with no spaces.
    bookmark("w2", {
      title: "",
      url: "https://engineering.northwind-industries-holdings.example.com/blog/2026/11/postmortem-the-day-our-kubernetes-control-plane-ran-out-of-etcd-quota?utm_source=newsletter&utm_medium=email&utm_campaign=weekly-digest",
      domain: "engineering.northwind-industries-holdings.example.com",
      excerpt: null,
      contentStatus: "failed",
      contentError: "The page took too long to answer.",
      collectionId: "c-long",
      createdAt: "2026-12-04T22:40:00.000Z",
    }),
    // One letter, no excerpt, no favicon, no word count.
    bookmark("w3", {
      title: "X",
      url: "https://x.com/i/status/1",
      domain: "x.com",
      type: "link",
      excerpt: null,
      faviconUrl: null,
      wordCount: null,
      collectionId: "c-x",
      tags: ["a"],
      createdAt: "2026-12-03T10:00:00.000Z",
    }),
    // CJK: no spaces to wrap at.
    bookmark("w4", {
      title:
        "如何在三个月内从零开始搭建一个支持百万级并发的分布式消息队列系统：架构设计、性能调优与踩坑记录",
      url: "https://zhuanlan.zhihu.com/p/712345678",
      domain: "zhuanlan.zhihu.com",
      excerpt:
        "本文记录了我们团队在过去三个月中从零开始设计和实现一个高吞吐、低延迟的分布式消息队列的全过程，包括存储引擎的选择、副本协议、消费者组再均衡以及线上故障复盘。",
      collectionId: "c-cjk",
      tags: ["论文", "分布式系统"],
      wordCount: 9_800,
      createdAt: "2026-12-02T10:00:00.000Z",
    }),
    // Right to left.
    bookmark("w5", {
      title: "كيف تعمل نماذج اللغة الكبيرة؟ شرح مبسط للمبتدئين مع أمثلة عملية",
      url: "https://www.aljazeera.net/tech/2026/11/30/llm",
      domain: "www.aljazeera.net",
      excerpt: "في هذا المقال نشرح بلغة بسيطة كيف تتنبأ النماذج اللغوية بالكلمة التالية.",
      collectionId: "c-ar",
      createdAt: "2026-12-01T10:00:00.000Z",
    }),
    // Emoji first, a video still being fetched, a site name starting with a digit.
    bookmark("w6", {
      title: "🚀🔥 Ship It Friday: 37 Tiny Tools That Changed How We Work (Thread 🧵)",
      url: "https://37signals.com/videos/ship-it-friday",
      domain: "37signals.com",
      type: "video",
      contentStatus: "pending",
      excerpt: "🎬 A 2-hour tour.",
      collectionId: "c-emoji",
      createdAt: "2026-11-30T10:00:00.000Z",
    }),
    // A book: saved years ago, a thousand minutes long.
    bookmark("w7", {
      title: "War and Peace",
      url: "https://www.gutenberg.org/ebooks/2600",
      domain: "www.gutenberg.org",
      type: "document",
      wordCount: 587_287,
      excerpt: "“Well, Prince, so Genoa and Lucca are now just family estates of the Buonapartes.”",
      createdAt: "2019-03-14T10:00:00.000Z",
    }),
    // One unbreakable word, as a file in a repository is named.
    bookmark("w8", {
      title:
        "docs/architecture/2026-11-distributed_training_infrastructure_large_scale_model_serving_postmortem.md",
      url: "https://github.com/northwind/infra/blob/main/docs/architecture/x.md",
      domain: "github.com",
      excerpt: null,
      createdAt: "2026-11-28T10:00:00.000Z",
    }),
    // Diacritics above and below the line, then Thai.
    bookmark("w9", {
      title: "Hướng dẫn tối ưu hiệu suất ứng dụng Next.js cho người mới bắt đầu: từ A đến Ỹ",
      url: "https://viblo.asia/p/nextjs",
      domain: "viblo.asia",
      excerpt: "Những kỹ thuật giúp giảm thời gian tải trang xuống dưới một giây.",
      tags: ["nextjs"],
      createdAt: "2026-11-27T10:00:00.000Z",
    }),
    bookmark("w10", {
      title: "วิธีเขียนโค้ดให้อ่านง่ายและดูแลรักษาได้ในระยะยาว",
      url: "https://medium.com/@somchai/readable-code",
      domain: "medium.com",
      excerpt: "หลักการง่ายๆ ที่ทีมของเราใช้มาตลอดห้าปี",
      createdAt: "2026-11-26T10:00:00.000Z",
    }),
    // A cover that doesn't load.
    bookmark("w11", {
      title: "A cover that 404s",
      coverUrl: "https://cdn.example.com/missing-cover.jpg",
      createdAt: "2026-11-25T10:00:00.000Z",
    }),
    // In the Trash, with a long collection: the Trash's count.
    bookmark("w12", { trashed: true, createdAt: "2026-11-24T10:00:00.000Z" }),
  ],
  highlights: [
    ...Array.from({ length: 128 }, (_, i) => highlight(`hw1-${i}`, "w1")),
    highlight("hw4", "w4"),
  ],
};

/** Nothing saved yet. */
export const empty = { cursor: 1, hasMore: false, collections: [], bookmarks: [], highlights: [] };

/** One of everything: every count at 1. */
export const one = {
  cursor: 2,
  hasMore: false,
  collections: [collection("c1", "Homelab", 1)],
  bookmarks: [
    bookmark("only", {
      title: "The only bookmark",
      collectionId: "c1",
      tags: ["rust"],
      favorite: true,
      wordCount: 230,
    }),
  ],
  highlights: [highlight("h1", "only")],
};

/** A big, unpaginated library: 1,284 bookmarks, 40 collections, 300 tags. */
export const huge = (() => {
  const collections = Array.from({ length: 40 }, (_, i) =>
    collection(`hc${i}`, `Collection ${i + 1}`, i + 1),
  );
  const start = Date.parse("2026-12-05T10:00:00.000Z");
  const bookmarks = Array.from({ length: 1284 }, (_, i) =>
    bookmark(`h${i}`, {
      title: `Bookmark number ${(i + 1).toLocaleString("en-US")} in a long library`,
      collectionId: `hc${i % 40}`,
      tags: [`tag-${i % 300}`],
      favorite: i % 7 === 0,
      createdAt: new Date(start - i * 3_600_000).toISOString(),
    }),
  );
  return { cursor: 2000, hasMore: false, collections, bookmarks, highlights: [] };
})();

export const states = { demo, worst, empty, one, huge } as const;
export type State = keyof typeof states;
