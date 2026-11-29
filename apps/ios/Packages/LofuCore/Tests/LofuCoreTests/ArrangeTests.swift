import Foundation
import Testing

@testable import LofuCore

@Suite struct ManualOrderTests {
  @Test func midpointBetweenNeighbours() {
    let order = [bm("a", sort: 0), bm("b", sort: 10), bm("c", sort: 20)]
    let x = bm("x", sort: 100)
    let p = Arrange.placesFor(x, in: order, at: 1)
    #expect(p.count == 1 && p[0].id == "x" && p[0].sort == 5)
    #expect(Arrange.placesFor(x, in: order, at: 0).first?.sort == -1024)
    #expect(Arrange.placesFor(x, in: order, at: 3).first?.sort == 1044)
  }

  @Test func droppingInPlaceChangesNothing() {
    let order = [bm("a", sort: 0), bm("b", sort: 10)]
    #expect(Arrange.placesFor(bm("x", sort: 5), in: order, at: 1).isEmpty)
  }

  @Test func tiesAreSpacedOut() {
    // Imported in the same millisecond: no number between them.
    let order = [bm("a", sort: -5), bm("b", sort: -5), bm("c", sort: -5), bm("d", sort: 100)]
    let p = Arrange.placesFor(bm("x", sort: 50), in: order, at: 1)
    #expect(p.count > 1)
    var keys = Dictionary(uniqueKeysWithValues: order.map { ($0.id, Arrange.manualKey($0)) })
    keys["x"] = 50
    for (id, s) in p { keys[id] = s }
    // x lands between a and b; b and c keep their tie (ordered by id), as the JS does.
    #expect(keys["a"]! < keys["x"]! && keys["x"]! < keys["b"]!)
    #expect(keys["c"]! < keys["d"]!)
  }

  @Test func slotBetween() {
    #expect(Arrange.slotBetween(nil, nil) == nil)
    #expect(Arrange.slotBetween(bm("a", sort: 1), bm("b", sort: 1)) == nil)
    #expect(Arrange.slotBetween(bm("a", sort: 1), bm("b", sort: 3)) == 2)
  }

  @Test func manualKeyWithoutSort() {
    let b = bm("a", created: "2026-01-01T00:00:00.000Z")
    #expect(Arrange.manualKey(b) == -1_767_225_600_000)
  }
}

@Suite struct SortingTests {
  let list = [
    bm("1", created: "2026-01-03T00:00:00.000Z", title: "banana", domain: "b.com"),
    bm("2", created: "2026-01-01T00:00:00.000Z", title: "Apple", domain: "www.c.com"),
    bm("3", created: "2026-01-02T00:00:00.000Z", title: "cherry", domain: "a.com"),
  ]

  @Test func sorts() {
    #expect(Arrange.sorted(list, by: .dateDesc).map(\.id) == ["1", "3", "2"])
    #expect(Arrange.sorted(list, by: .dateAsc).map(\.id) == ["2", "3", "1"])
    #expect(Arrange.sorted(list, by: .nameAsc).map(\.id) == ["2", "1", "3"])
    #expect(Arrange.sorted(list, by: .nameDesc).map(\.id) == ["3", "1", "2"])
    #expect(Arrange.sorted(list, by: .siteAsc).map(\.id) == ["3", "1", "2"])
    #expect(Arrange.sorted(list, by: .siteDesc).map(\.id) == ["2", "1", "3"])
  }

  @Test func manualTiesByNewestThenId() {
    let l = [bm("b", sort: 1), bm("a", sort: 1), bm("c", sort: 0)]
    #expect(Arrange.sorted(l, by: .manual).map(\.id) == ["c", "a", "b"])
  }

  @Test func displayTitleFallsBackToAddress() {
    #expect(bm("x", url: "https://www.example.com/a").displayTitle == "example.com/a")
  }
}

@Suite struct PrefsTests {
  @Test func defaults() {
    let phone = Prefs(isPhone: true)
    #expect(phone.view(for: .all) == .list)
    #expect(Prefs(isPhone: false).view(for: .all) == .cards)
    #expect(phone.sort(for: .collection("c")) == .manual)
    #expect(phone.sort(for: .unsorted) == .manual)
    #expect(phone.sort(for: .all) == .dateDesc)
    #expect(phone.shown(in: .list) == [.cover, .title, .description, .highlights, .info])
    #expect(phone.coverSize(.cards) == 2)
  }

  @Test func perSourceChoicesAndApplyToAll() {
    var p = Prefs(isPhone: true)
    p.setView(.cards, for: .tag("x"))
    p.setSort(.manual, for: .all)  // No manual order there: ignored.
    #expect(p.view(for: .tag("x")) == .cards)
    #expect(p.sort(for: .all) == .dateDesc)
    p.applyToAll(.headlines)
    #expect(p.view(for: .tag("x")) == .headlines)
    p.toggleShow(.list, .note)
    #expect(p.shows(.list, .note))
    p.setCoverSize(.cards, 9)
    #expect(p.coverSize(.cards) == 5)
    p.toggle(.tags)
    #expect(p.isCollapsed(.tags))
  }

  @Test func persists() throws {
    let d = UserDefaults(suiteName: "lofu.test.\(UUID())")!
    let s = PrefsStore(defaults: d)
    var p = Prefs(isPhone: true)
    p.keepMode = .all
    p.openIn = .browser
    s.save(p)
    let back = s.load(isPhone: true)
    #expect(back.keepMode == .all && back.openIn == .browser)
  }
}

@Suite struct FilterTests {
  let list = [
    bm("a", tags: ["x"], favorite: true, progress: 1, type: .article, note: "n"),
    bm("b", type: .video),
    bm("c", tags: ["y"], progress: 0.5, type: .article),
  ]
  let hl: (String) -> Int = { $0 == "c" ? 2 : 0 }

  @Test func narrows() {
    var f = ListFilter.none.toggled(.unread)
    #expect(f.apply(list, highlightCount: hl).map(\.id) == ["b", "c"])
    f.type = .article
    #expect(f.apply(list, highlightCount: hl).map(\.id) == ["c"])
    #expect(ListFilter(toggles: [.highlights]).apply(list, highlightCount: hl).map(\.id) == ["c"])
    #expect(ListFilter(toggles: [.note]).apply(list, highlightCount: hl).map(\.id) == ["a"])
    #expect(ListFilter(toggles: [.notag]).apply(list, highlightCount: hl).map(\.id) == ["b"])
  }

  @Test func searchTermsChipsAndCounts() {
    let f = ListFilter(toggles: [.unread, .favorite], type: .video)
    #expect(f.searchTerms == "type:video favorite:true")
    #expect(f.parts.map(\.label) == ["Videos", "Unread", "Favorites"])
    #expect(f.without("type").type == nil)
    #expect(f.without("unread").toggles == [.favorite])
    let c = ListFilter(toggles: [.unread]).counts(list, highlightCount: hl)
    #expect(c.toggles[.unread] == 2)
    #expect(c.types[.article] == 1 && c.types[.video] == 1)
    #expect(!ListFilter.toggles(for: .favorites).contains(.favorite))
    #expect(!ListFilter.offersType(.type(.video)))
  }
}

@Suite struct FormatTests {
  @Test func formats() {
    #expect(Format.readingTime(460) == "2 min")
    #expect(Format.readingTime(nil) == "")
    let runs = Format.markRuns("a <mark>b</mark> &amp; c")
    #expect(runs.map(\.text) == ["a ", "b", " & c"])
    #expect(runs.map(\.hit) == [false, true, false])
    #expect(Format.plainExcerpt("See [\\[x\\]](https://a) ![i](p)  now") == "See [x] now")
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let now = ISODate.parse("2026-11-29T15:00:00Z")!
    #expect(Format.shortDate("2026-11-29T15:43:00Z", now: now, clock: .h24, calendar: cal) == "15:43")
    #expect(Format.shortDate("2026-11-29T15:43:00Z", now: now, clock: .h12, calendar: cal) == "3:43 PM")
  }
}

@Suite struct DecodingTests {
  @Test func bookmarkFromServer() throws {
    let json = """
      {"id":"b1","url":"https://a.com/x","title":"T","excerpt":null,"note":null,"coverUrl":null,
       "coverProxy":"/img/s?u=x","faviconUrl":null,"domain":"a.com","type":"article","tags":["t"],
       "collectionId":null,"favorite":true,"trashed":false,"readProgress":0.5,"wordCount":100,
       "lang":"en","author":null,"publishedAt":null,"contentStatus":"ok","contentError":null,
       "extractedAt":null,"sort":-1,"createdAt":"2026-01-01T00:00:00.000Z",
       "updatedAt":"2026-01-01T00:00:00.000Z","deletedAt":null,"seq":7}
      """
    let b = try JSONDecoder().decode(Bookmark.self, from: Data(json.utf8))
    #expect(b.favorite && b.readProgress == 0.5 && b.sort == -1 && b.seq == 7)
    #expect(b.coverProxy == "/img/s?u=x")
  }

  @Test func olderServersAndUnknownTypes() throws {
    let json = """
      {"id":"b1","url":"https://a.com","domain":"a.com","type":"podcast","createdAt":"2026-01-01T00:00:00Z"}
      """
    let b = try JSONDecoder().decode(Bookmark.self, from: Data(json.utf8))
    #expect(b.type == .link && b.sort == nil && b.tags.isEmpty && b.contentStatus == .pending)
  }

  @Test func patchWritesNullToClear() throws {
    let p = BookmarkPatch(note: .some(nil), collectionId: .some(nil), favorite: true)
    let s = String(decoding: try APIClient.encoder.encode(p), as: UTF8.self)
    #expect(s == #"{"collectionId":null,"favorite":true,"note":null}"#)
    let back = try JSONDecoder().decode(BookmarkPatch.self, from: Data(s.utf8))
    #expect(back == p)
    #expect(String(decoding: try APIClient.encoder.encode(BookmarkPatch()), as: UTF8.self) == "{}")
  }

  @Test func syncPageAndSearch() throws {
    let data = try JSONSerialization.data(
      withJSONObject: page(cursor: 3, bookmarks: [bm("a")], highlights: [[
        "id": "h", "bookmarkId": "a", "quote": "q", "prefix": "", "suffix": "", "note": NSNull(),
        "color": NSNull(), "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z",
        "deletedAt": NSNull(), "seq": 3,
      ]]))
    let p = try JSONDecoder().decode(SyncPage.self, from: data)
    #expect(p.cursor == 3 && p.generation == "g1" && p.highlights.first?.quote == "q")
    let search = try JSONDecoder().decode(
      SearchResult.self,
      from: JSONSerialization.data(withJSONObject: [
        "hits": [["bookmark": json(bm("a")), "snippet": "x <mark>y</mark>"]], "estimatedTotal": 1,
      ]))
    #expect(search.hits.first?.snippet == "x <mark>y</mark>")
  }

  @Test func searchPath() {
    let p = APIClient.searchPath(
      "rust #x", filter: .init(collectionId: "c1", favorite: true, type: .video, trashed: false),
      offset: 60)
    #expect(p == "/v1/search?q=rust%20%23x&limit=60&offset=60&trashed=false&type=video&collectionId=c1&favorite=true")
  }

  @Test func newIdsAreV7AndOrdered() {
    let a = newId(now: Date(timeIntervalSince1970: 1))
    let b = newId(now: Date(timeIntervalSince1970: 2))
    #expect(a.count == 36 && a < b)
    #expect(Array(a)[14] == "7")
  }
}

@Suite struct MarkdownTests {
  func html(_ md: String) -> String {
    var r = MarkdownRenderer()
    return r.render(md)
  }

  @Test func blocksAndInlines() {
    let h = html(
      """
      # Title

      Some *em*, **strong**, ***both***, `code`, ~~gone~~ and [a link](https://a.com "t").

      > quoted
      > more

      - one
      - two

      1. first
      2. second

      ```swift
      let x = 1 < 2
      ```

      | a | b |
      |---|--:|
      | 1 | 2 |

      ---
      """)
    #expect(h.contains("<h1>Title</h1>"))
    #expect(h.contains("<em>em</em>") && h.contains("<strong>strong</strong>"))
    #expect(h.contains("<em><strong>both</strong></em>"))
    #expect(h.contains("<code>code</code>") && h.contains("<del>gone</del>"))
    #expect(h.contains("<a href=\"https://a.com\">a link</a>"))
    #expect(h.contains("<blockquote>") && h.contains("<ul><li>one</li><li>two</li></ul>"))
    #expect(h.contains("<ol><li>first</li>"))
    #expect(h.contains("<pre><code class=\"language-swift\">let x = 1 &lt; 2</code></pre>"))
    #expect(h.contains("<th>a</th>") && h.contains("<td style=\"text-align:right\">2</td>"))
    #expect(h.contains("<hr>"))
  }

  @Test func rawHtmlAndScriptLinksAreInert() {
    let h = html("<script>alert(1)</script> [x](javascript:alert(1))")
    #expect(!h.contains("<script>") && h.contains("&lt;script"))
    #expect(!h.contains("javascript:"))
  }

  @Test func footnotesAndMath() {
    var r = MarkdownRenderer(formula: { tex, display in "<f d=\(display)>\(tex)</f>" })
    let h = r.render(
      """
      Energy $E=mc^2$ costs $5 and $6.[^1]

      $$
      \\sum_i x_i
      $$

      [^1]: A note.
      """)
    #expect(h.contains("<f d=false>E=mc^2</f>"))
    #expect(h.contains("costs $5 and $6"))
    #expect(h.contains("<f d=true>\\sum_i x_i</f>"))
    #expect(h.contains("<sup class=\"fnref\"><a id=\"fnref-1\" href=\"#fn-1\">1</a></sup>"))
    #expect(h.contains("<li id=\"fn-1\">A note."))
  }

  @Test func snakeCaseIsNotEmphasis() {
    #expect(html("a snake_case_name here").contains("snake_case_name"))
  }

  @Test func readerDocumentRoutesPicturesThroughTheScheme() {
    let a = Article(
      markdown: "![x](https://a.com/p.png)\n\n$x$",
      images: [ContentImage(src: "https://a.com/p.png", width: 10, height: 5, proxy: "https://s/img/1")],
      formulas: [ContentFormula(tex: "x", display: false, width: 9, height: 18, depth: 4, src: "https://s/m?t=1")])
    let h = ReaderDocument.body(a, bookmarkId: "b1", pageURL: "https://a.com/")
    #expect(h.contains("lofu-asset://picture/b1?u=https://s/img/1"))
    #expect(h.contains("width=\"10\" height=\"5\""))
    #expect(h.contains("ink-light") && h.contains("ink-dark"))
    #expect(h.contains("c%3D1f1b16"))
    #expect(ReaderDocument.remote(of: URL(string: ReaderDocument.assetURL("b", remote: "https://s/m?t=1&c=ece4d6"))!) == "https://s/m?t=1&c=ece4d6")
  }
}
