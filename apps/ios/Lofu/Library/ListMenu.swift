import LofuCore
import SwiftUI

/// The list's ••• in the bar (`phoneListMenu` in components/ListControls.tsx):
/// the views at the top, the current one checked, then *Sort by*, *Filter*,
/// *Show in …*, the covers' size or position and *Apply to All*; each
/// submenu names its current choice.
struct ListMenu: View {
  let source: Source
  @Binding var filter: ListFilter
  let all: [Bookmark]
  var reorder: () -> Void
  var canReorder: Bool
  @Environment(AppModel.self) private var model

  var body: some View {
    let lib = model.library
    let view = model.prefs.view(for: source)
    let sort = model.prefs.sort(for: source)
    let counts = filter.counts(all, highlightCount: lib.highlightCount)
    Menu {
      Picker("View", selection: viewBinding) {
        ForEach(BookmarkView.allCases, id: \.self) { v in
          Label(v.title, systemImage: v.symbol).tag(v)
        }
      }
      .pickerStyle(.inline)

      Menu {
        Picker("Sort by", selection: sortBinding) {
          ForEach(BookmarkSort.allCases.filter { $0 != .manual || source.hasManualOrder }, id: \.self) { s in
            Text(s.title).tag(s)
          }
        }
        .pickerStyle(.inline)
        if canReorder {
          Button("Reorder…", systemImage: "arrow.up.arrow.down", action: reorder)
        }
      } label: {
        Label("Sort by", systemImage: "arrow.up.arrow.down")
        Text(sort.title)
      }

      Menu {
        ForEach(ListFilter.toggles(for: source), id: \.self) { t in
          Toggle(isOn: Binding(get: { filter.toggles.contains(t) }, set: { _ in filter = filter.toggled(t) })) {
            Label("\(t.title) (\(counts.toggles[t] ?? 0))", systemImage: t.symbol)
          }
        }
        if ListFilter.offersType(source) {
          Picker("Type", selection: $filter.type) {
            Text("Any Type").tag(BookmarkType?.none)
            ForEach(BookmarkType.allCases.filter { (counts.types[$0] ?? 0) > 0 || filter.type == $0 }, id: \.self) { t in
              Label("\(t.title) (\(counts.types[t] ?? 0))", systemImage: t.symbol).tag(BookmarkType?.some(t))
            }
          }
          .pickerStyle(.menu)
        }
        if filter.isFiltered {
          Button("Clear Filter", systemImage: "xmark.circle", role: .destructive) { filter = .none }
        }
      } label: {
        Label("Filter", systemImage: "line.3.horizontal.decrease")
        if filter.isFiltered { Text(filter.parts.map(\.label).joined(separator: ", ")) }
      }

      Menu {
        ForEach(ShowField.allCases, id: \.self) { f in
          Toggle(f.title, isOn: Binding(get: { model.prefs.shows(view, f) }, set: { _ in model.prefs.toggleShow(view, f) }))
        }
      } label: {
        Label("Show in \(view.title)", systemImage: "eye")
      }

      if view.isSized {
        Menu {
          Picker("Cover Size", selection: Binding(get: { model.prefs.coverSize(view) }, set: { model.prefs.setCoverSize(view, $0) })) {
            ForEach(1...Prefs.coverSizeCount, id: \.self) { n in
              Text(["Smallest", "Small", "Medium", "Large", "Largest"][n - 1]).tag(n)
            }
          }
          .pickerStyle(.inline)
        } label: {
          Label("Cover Size", systemImage: "photo")
        }
      } else if view == .list {
        Picker(selection: Binding(get: { model.prefs.coverPosition }, set: { model.prefs.coverPosition = $0 })) {
          Text("Left").tag(CoverPosition.left)
          Text("Right").tag(CoverPosition.right)
        } label: {
          Label("Cover Position", systemImage: "photo")
        }
        .pickerStyle(.menu)
      }

      Button("Apply to All", systemImage: "square.on.square") { model.prefs.applyToAll(view) }
    } label: {
      Image(systemName: filter.isFiltered ? "line.3.horizontal.decrease.circle.fill" : "ellipsis")
    }
    .accessibilityLabel("View and Sort")
    .accessibilityIdentifier("list-menu")
  }

  private var viewBinding: Binding<BookmarkView> {
    Binding(get: { model.prefs.view(for: source) }, set: { model.prefs.setView($0, for: source) })
  }

  private var sortBinding: Binding<BookmarkSort> {
    Binding(get: { model.prefs.sort(for: source) }, set: { model.prefs.setSort($0, for: source) })
  }
}
