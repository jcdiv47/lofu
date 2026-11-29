import LofuCore
import SwiftUI

/// A bookmark's cover, or a catalog card with its excerpt in serif when it has none.
struct Cover: View {
  let bookmark: Bookmark
  var aspect: CGFloat? = 16 / 10
  @Environment(AppModel.self) private var model

  var body: some View {
    let url = model.library.coverURL(bookmark)
    if let aspect {
      // A fixed shape: the picture fills it, cropped, never wider than its column.
      Color.clear
        .aspectRatio(aspect, contentMode: .fit)
        .overlay { picture(url, fill: true) }
        .clipped()
        .accessibilityHidden(true)
    } else {
      // The moodboard: the picture at its own shape.
      picture(url, fill: false)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
  }

  @ViewBuilder private func picture(_ url: URL?, fill: Bool) -> some View {
    if let url {
      AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.15))) { phase in
        switch phase {
        case .success(let image):
          if fill { image.resizable().scaledToFill() } else { image.resizable().scaledToFit() }
        case .failure: catalogCard.aspectRatio(fill ? nil : 4 / 3, contentMode: .fit)
        default: Look.paperDeep.aspectRatio(fill ? nil : 4 / 3, contentMode: .fit)
        }
      }
    } else {
      catalogCard.aspectRatio(fill ? nil : 4 / 3, contentMode: .fit)
    }
  }

  /// No cover: the excerpt on a ruled card, as the catalog-card look has it.
  @ViewBuilder private var catalogCard: some View {
    if aspect == 1 {
      // A thumbnail: the site's initial in serif on the card.
      Text(String(bookmark.site.first ?? "·").uppercased())
        .font(.serif(.title, weight: .semibold))
        .foregroundStyle(Look.stamp)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.card)
    } else {
      wideCard
    }
  }

  private var wideCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(bookmark.site.uppercased())
        .font(.caption2.weight(.semibold))
        .tracking(1)
        .foregroundStyle(Look.stamp)
      Rectangle().fill(Look.rule).frame(height: 1)
      Text(Format.plainExcerpt(bookmark.excerpt) ?? bookmark.displayTitle)
        .font(.serif(.footnote))
        .foregroundStyle(Look.inkSoft)
        .lineLimit(5)
      Spacer(minLength: 0)
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Look.card)
  }
}

/// A site's initial on a data color, standing in for its favicon.
struct SiteMark: View {
  let bookmark: Bookmark

  var body: some View {
    let site = bookmark.site
    let color = Look.monograms[site.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Look.monograms.count]
    Text(String(site.first ?? "·").uppercased())
      .font(.caption2.weight(.bold))
      .foregroundStyle(.white)
      .frame(width: 16, height: 16)
      .background(color, in: .rect(cornerRadius: 4))
      .accessibilityHidden(true)
  }
}

/// The line of a bookmark's details: site, date, reading time, progress, highlights.
struct BookmarkInfo: View {
  let bookmark: Bookmark
  var highlights = true
  @Environment(AppModel.self) private var model

  var body: some View {
    let b = bookmark
    let hl = model.library.highlightCount(b.id)
    HStack(spacing: 5) {
      SiteMark(bookmark: b)
      Text(b.site).lineLimit(1)
      Text("·")
      Text(Format.shortDate(b.createdAt, clock: model.prefs.timeFormat))
      if let rt = Optional(Format.readingTime(b.wordCount)), !rt.isEmpty {
        Text("·")
        Text(rt)
      }
      if b.readProgress >= 0.98 {
        Text("· Read")
      } else if b.readProgress > 0.01 {
        Text("· \(Int(b.readProgress * 100))%")
      }
      if highlights, hl > 0 {
        Label("\(hl)", systemImage: "highlighter").labelStyle(.titleAndIcon)
          .foregroundStyle(Look.Glyph.highlights)
      }
      if b.favorite {
        Image(systemName: "star.fill").foregroundStyle(Look.favorite)
          .accessibilityLabel("Favorite")
      }
      if b.contentStatus == .failed {
        Text("Unreadable").foregroundStyle(Look.stamp)
      } else if model.library.offline, b.contentStatus == .ok, !model.offline.isKept(b.id),
        !model.library.opensAsPage(b)
      {
        Text("Online only").foregroundStyle(Look.inkFaint)
      }
    }
    .font(.caption)
    .foregroundStyle(Look.inkFaint)
    .lineLimit(1)
  }
}

struct TagChips: View {
  let tags: [String]

  var body: some View {
    HStack(spacing: 6) {
      ForEach(tags.prefix(4), id: \.self) { t in
        Text("#\(t)")
          .font(.caption.weight(.medium))
          .foregroundStyle(Look.tag)
      }
      if tags.count > 4 { Text("+\(tags.count - 4)").font(.caption).foregroundStyle(Look.inkFaint) }
    }
    .lineLimit(1)
  }
}

/// Search snippets with the matches marked.
struct Snippet: View {
  let text: String

  var body: some View {
    Format.markRuns(text).reduce(Text("")) { t, run in
      t + (run.hit
        ? Text(run.text).bold().foregroundColor(Look.ink)
        : Text(run.text).foregroundColor(Look.inkSoft))
    }
    .font(.footnote)
    .lineLimit(3)
  }
}

/// A row of the list view (and the headlines view, without the cover).
struct BookmarkRow: View {
  let bookmark: Bookmark
  let view: BookmarkView
  var snippet: String?
  @Environment(AppModel.self) private var model

  var body: some View {
    let p = model.prefs
    let b = bookmark
    let cover = p.shows(view, .cover) && view == .list
    HStack(alignment: .top, spacing: 12) {
      if cover, p.coverPosition == .left { thumb }
      VStack(alignment: .leading, spacing: 4) {
        if p.shows(view, .title) {
          Text(b.displayTitle)
            .font(.serif(view == .headlines ? .body : .headline, weight: .semibold))
            .foregroundStyle(Look.ink)
            .lineLimit(view == .headlines ? 1 : 2)
        }
        if let snippet {
          Snippet(text: snippet)
        } else if p.shows(view, .description), let e = Format.plainExcerpt(b.excerpt), !e.isEmpty {
          Text(e).font(.subheadline).foregroundStyle(Look.inkSoft).lineLimit(2)
        }
        if p.shows(view, .note), let n = b.note, !n.isEmpty {
          Text(n).font(.serif(.footnote).italic()).foregroundStyle(Look.inkSoft).lineLimit(2)
        }
        if p.shows(view, .tags), !b.tags.isEmpty { TagChips(tags: b.tags) }
        if p.shows(view, .info) { BookmarkInfo(bookmark: b, highlights: p.shows(view, .highlights)) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if cover, p.coverPosition == .right { thumb }
    }
    .padding(.vertical, view == .headlines ? 2 : 6)
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("bookmark-\(b.id)")
  }

  private var thumb: some View {
    Cover(bookmark: bookmark, aspect: 1)
      .frame(width: 64, height: 64)
      .clipShape(.rect(cornerRadius: 10, style: .continuous))
  }
}

/// A card of the cards view, or a tile of the moodboard (the cover at its own shape).
struct BookmarkCard: View {
  let bookmark: Bookmark
  let view: BookmarkView
  var snippet: String?
  @Environment(AppModel.self) private var model

  var body: some View {
    let p = model.prefs
    let b = bookmark
    VStack(alignment: .leading, spacing: 0) {
      if p.shows(view, .cover) { Cover(bookmark: b, aspect: view == .moodboard ? nil : 16 / 10) }
      VStack(alignment: .leading, spacing: 5) {
        if p.shows(view, .title) {
          Text(b.displayTitle)
            .font(.serif(.subheadline, weight: .semibold))
            .foregroundStyle(Look.ink)
            .lineLimit(3)
        }
        if let snippet {
          Snippet(text: snippet)
        } else if p.shows(view, .description), let e = Format.plainExcerpt(b.excerpt), !e.isEmpty {
          Text(e).font(.footnote).foregroundStyle(Look.inkSoft).lineLimit(3)
        }
        if p.shows(view, .note), let n = b.note, !n.isEmpty {
          Text(n).font(.serif(.caption).italic()).foregroundStyle(Look.inkSoft).lineLimit(3)
        }
        if p.shows(view, .tags), !b.tags.isEmpty { TagChips(tags: b.tags) }
        if p.shows(view, .info) { BookmarkInfo(bookmark: b, highlights: p.shows(view, .highlights)) }
      }
      .padding(10)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.card)
    .clipShape(.rect(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Look.rule.opacity(0.6), lineWidth: 0.5))
    .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    .contentShape(.rect(cornerRadius: 14))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("bookmark-\(b.id)")
  }
}
