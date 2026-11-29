import Foundation
import Testing

@testable import LofuCore

func mb(_ id: String, _ sort: Double?, created: String = "2026-11-05T10:00:00.000Z", title: String? = nil,
        domain: String = "example.com") -> Bookmark {
  Bookmark(
    id: id, url: "https://\(domain)/\(id)", title: title ?? id, domain: domain, type: .article,
    collectionId: "c1", wordCount: 1000, contentStatus: .ok, sort: sort, createdAt: created)
}

/// The order after a drop: `list` with `moved` at `index` of the rest (apps/reader/Manual.test.tsx).
func drop(_ list: [Bookmark], _ moved: String, _ index: Int) -> (changes: [Manual.Place], order: [String]) {
  let it = list.first { $0.id == moved }!
  let rest = list.filter { $0.id != moved }
  let changes = Manual.placesFor(it, order: rest, index: index)
  let after = list.map { x -> Bookmark in
    var x = x
    if let c = changes.first(where: { $0.id == x.id }) { x.sort = c.sort }
    return x
  }
  return (changes, Sorting.sorted(after, by: .manual).map(\.id))
}

@Suite struct ManualTests {
  @Test func dropBetweenTwoWithRoomTakesTheirMidpoint() {
    let r = drop([mb("a", 0), mb("b", 10), mb("c", 20)], "a", 1)
    #expect(r.changes == [Manual.Place(id: "a", sort: 15)])
    #expect(r.order == ["b", "a", "c"])
  }

  @Test func dropAtEitherEndGoesAStepPast() {
    let list = [mb("a", 0), mb("b", 10), mb("c", 20)]
    let first = drop(list, "c", 0)
    #expect(first.changes == [Manual.Place(id: "c", sort: -1024)])
    #expect(first.order == ["c", "a", "b"])
    let last = drop(list, "a", 2)
    #expect(last.changes == [Manual.Place(id: "a", sort: 1044)])
    #expect(last.order == ["b", "c", "a"])
  }

  @Test func dropAmongTiesSpacesOutOnlyTheTiedStretch() {
    let list = [mb("top", 0)] + ["t1", "t2", "t3", "t4", "t5"].map { mb($0, 100) } + [mb("end", 200)]
    let r = drop(list, "end", 3)
    #expect(r.order == ["top", "t1", "t2", "end", "t3", "t4", "t5"])
    #expect(!r.changes.contains { $0.id == "top" })
    let sorts = r.order.map { id in r.changes.first { $0.id == id }?.sort ?? Manual.key(list.first { $0.id == id }!) }
    for k in 1..<sorts.count { #expect(sorts[k] >= sorts[k - 1]) }
    let i = r.order.firstIndex(of: "end")!
    #expect(sorts[i] > sorts[i - 1] && sorts[i + 1] > sorts[i])
  }

  @Test func tiesAtTheStartAreSpacedOut() {
    let r = drop([mb("t1", 5), mb("t2", 5), mb("t3", 5), mb("z", 50)], "z", 1)
    #expect(r.order == ["t1", "z", "t2", "t3"])
  }

  @Test func noDropNoChange() {
    #expect(Manual.slotBetween(nil, nil) == nil)
    let a = mb("a", 0)
    #expect(Manual.placesFor(mb("x", 1024), order: [a], index: 1).isEmpty)
  }

  @Test func olderServersOrderBySaveTime() {
    let old = mb("o", nil, created: "2026-01-01T00:00:00.000Z")
    #expect(Manual.key(old) == -1_767_225_600_000)
  }
}

@Suite struct SortingTests {
  let list = [
    mb("1", 0, created: "2026-11-01T00:00:00Z", title: "banana", domain: "b.com"),
    mb("2", 0, created: "2026-11-03T00:00:00Z", title: "Apple", domain: "www.c.com"),
    mb("3", 0, created: "2026-11-02T00:00:00Z", title: "cherry", domain: "a.com"),
  ]

  @Test func byDateNameAndSite() {
    #expect(Sorting.sorted(list, by: .dateDesc).map(\.id) == ["2", "3", "1"])
    #expect(Sorting.sorted(list, by: .dateAsc).map(\.id) == ["1", "3", "2"])
    #expect(Sorting.sorted(list, by: .nameAsc).map(\.id) == ["2", "1", "3"])
    #expect(Sorting.sorted(list, by: .nameDesc).map(\.id) == ["3", "1", "2"])
    #expect(Sorting.sorted(list, by: .siteAsc).map(\.id) == ["3", "1", "2"])
    #expect(Sorting.sorted(list, by: .siteDesc).map(\.id) == ["2", "1", "3"])
    // Manual ties: newest first.
    #expect(Sorting.sorted(list, by: .manual).map(\.id) == ["2", "3", "1"])
  }
}

@Suite struct PrefsTests {
  @Test func sortsAndViewsPerSource() throws {
    var p = Prefs()
    #expect(p.sort(for: .collection("c")) == .manual)
    #expect(p.sort(for: .all) == .dateDesc)
    p.setSort(.manual, for: .all)
    #expect(p.sort(for: .all) == .dateDesc, "no manual order outside collections and Unsorted")
    p.setSort(.nameAsc, for: .unsorted)
    #expect(p.sort(for: .unsorted) == .nameAsc)
    p.setView(.list, for: .tag("x"))
    #expect(p.view(for: .tag("x")) == .list && p.view(for: .all) == .cards)
    p.applyToAll(.moodboard)
    #expect(p.view(for: .tag("x")) == .moodboard)
    #expect(p.shown(in: .cards) == [.cover, .title, .highlights, .info])
    p.toggleShow(.cards, .tags)
    p.toggleShow(.cards, .cover)
    #expect(p.shown(in: .cards) == [.title, .highlights, .info, .tags])
    p.setCoverSize(.cards, 9)
    #expect(p.coverSize(.cards) == 5 && p.coverSize(.moodboard) == 2)
    let back = try JSONDecoder().decode(Prefs.self, from: JSONEncoder().encode(p))
    #expect(back == p)
    let partial = try JSONDecoder().decode(Prefs.self, from: Data(#"{"view":"list","bogus":1}"#.utf8))
    #expect(partial.view == .list && partial.openIn == .reader)
  }
}

@Suite struct FilterTests {
  let list = [
    Bookmark(id: "a", url: "https://a/", note: "n", type: .article, tags: [], favorite: true, readProgress: 1, createdAt: "2026-11-01T00:00:00Z"),
    Bookmark(id: "b", url: "https://b/", type: .video, tags: ["x"], createdAt: "2026-11-01T00:00:00Z"),
    Bookmark(id: "c", url: "https://c/", type: .article, tags: [], createdAt: "2026-11-01T00:00:00Z"),
  ]
  let hl: (String) -> Int = { $0 == "c" ? 2 : 0 }

  @Test func narrowsAndCounts() {
    var f = ListFilter.none
    #expect(!f.isFiltered)
    f = f.toggled(.unread)
    #expect(f.apply(list, highlightCount: hl).map(\.id) == ["b", "c"])
    f.type = .article
    #expect(f.apply(list, highlightCount: hl).map(\.id) == ["c"])
    #expect(f.searchTerms == "type:article")
    f = f.toggled(.highlights).toggled(.notag)
    #expect(f.searchTerms == "type:article highlights:true notag:true")
    #expect(f.parts.map(\.label) == ["Articles", "Unread", "With highlights", "Without tags"])
    #expect(f.without("type").type == nil)
    #expect(f.without("unread").toggles == [.highlights, .notag])
    let counts = ListFilter(toggles: [.unread]).counts(list, highlightCount: hl)
    #expect(counts.toggles[.favorite] == 0 && counts.toggles[.note] == 0 && counts.toggles[.notag] == 1)
    #expect(counts.types == [.video: 1, .article: 1])
    #expect(ListFilter.toggles(for: .favorites).contains(.favorite) == false)
    #expect(!ListFilter.offersType(.type(.video)))
  }

  @Test func toKeepFollowsTheMode() {
    var many = (0..<100).map { i in
      Bookmark(id: "\(i)", url: "https://e/\(i)", domain: i == 0 ? "x.com" : "e.com", contentStatus: .ok,
               createdAt: "2026-11-01T00:00:00Z")
    }
    many[1].readProgress = 1
    many[2].trashed = true
    many[3].contentStatus = .failed
    let page: (Bookmark) -> Bool = { URLNormalize.onSite($0.domain, ["x.com"]) }
    #expect(toKeep(many, mode: .opened, opensAsPage: page).isEmpty)
    #expect(toKeep(many, mode: .all, opensAsPage: page).count == 97)
    #expect(toKeep(many, mode: .unread, opensAsPage: page).count == 96)
    #expect(toKeep(many, mode: .recent, opensAsPage: page).count == 80)
  }
}

@Suite struct FormatTests {
  @Test func readingTimeAndRuns() {
    #expect(Format.readingTime(nil) == "")
    #expect(Format.readingTime(100) == "1 min")
    #expect(Format.readingTime(2300) == "10 min")
    let runs = Format.markRuns("a <mark>b &amp; c</mark> d")
    #expect(runs.map(\.text) == ["a ", "b & c", " d"])
    #expect(runs.map(\.hit) == [false, true, false])
    #expect(Format.plainExcerpt("See [\\[x\\]](https://a) and ![i](b.png) now") == "See [x] and now")
  }

  @Test func clocks() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let now = ISODate.parse("2026-11-05T18:00:00Z")!
    let en = Locale(identifier: "en_US")
    #expect(Format.shortDate("2026-11-05T15:43:00Z", now: now, clock: .h24, calendar: cal, locale: en) == "15:43")
    #expect(Format.shortDate("2026-11-04T15:43:00Z", now: now, calendar: cal, locale: en) == "Nov 4")
    #expect(Format.shortDate("2024-11-04T15:43:00Z", now: now, calendar: cal, locale: en) == "Nov 4, 2024")
  }
}
