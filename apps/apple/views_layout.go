package main

import (
	"strings"
	"time"

	"github.com/egoist/mygo/plugins/glass"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

// showSource shows a source: on wide windows the sidebar's choice and the
// library under it, on phones its list pushed over the Library page.
func (a *app) showSource(src Source) {
	if a.phone {
		a.router.Push("/list/" + src.Key())
		return
	}
	a.source.Set(src.Key())
	a.query.Set("")
	if a.router.Path() != "/" {
		a.router.Push("/")
	}
}

// ---------------------------------------------------------------------------
// Wide windows: the sidebar beside the library.

func (a *app) wideView() {
	a.router.Transition = ui.PageAuto
	ui.Row().Style(fill, s.Align(s.Stretch)).Children(func() {
		ui.Show(a.sidebarShow, a.sidebar)
		ui.Column().Style(grow, s.Height(s.Fill), s.Background(paper)).Children(func() {
			a.router.View(func(r *ui.Route) {
				switch {
				case r.Match("/read/{id}"):
					r.Title("Reader")
					a.readerPage(r.Param("id"))
				case r.Match("/web/{id}"):
					r.Title("Original")
					a.browserPage(r.Param("id"))
				default:
					r.Title(func() string { return a.store.Title(parseSource(a.source.Get())) })
					a.libraryPage()
				}
			})
		})
	})
}

var sideRow = s.Of(rowCenter, s.Gap(9), s.Height(30), s.Padding(0, 10), s.Radius(7), s.Cursor(s.CursorPointer),
	s.Hover(s.Background(s.RGBA(127, 110, 90, 0.10))))

// sideItem is a source of the sidebar, with its count.
func (a *app) sideItem(src Source, iconName string, name func() string) ui.Element {
	key := src.Key()
	chosen := func() bool { return a.source.Get() == key && a.router.Path() == "/" }
	return ui.Row().Role(ui.RoleButton).Focusable().Label(ui.Untrack(name)).OnClick(func() { a.showSource(src) }).
		Style(sideRow, s.Dynamic(func() s.Attr {
			if chosen() {
				return s.Of(s.Background(selected), s.TextColor(ink))
			}
			return s.TextColor(ink)
		})).Children(func() {
		ui.Icon(icon(iconName)).Style(s.Width(16), s.Height(16), s.Dynamic(func() s.Attr {
			if chosen() {
				return s.TextColor(stamp)
			}
			return s.TextColor(inkSoft)
		}))
		ui.Text(name).Style(s.FontSize(13.5), grow, oneLine)
		ui.Text(func() string {
			if n := a.store.Count(src); n > 0 {
				return itoa(n)
			}
			return ""
		}).Style(s.FontSize(12), faint, s.NoShrink(true))
	})
}

// sideHeading is a section's heading, which folds it, with an action.
func sideHeading(title string, open *ui.Signal[bool], action func()) {
	ui.Row().Style(rowCenter, s.Gap(4), s.Padding(14, 10, 4, 10)).Children(func() {
		ui.Row().Role(ui.RoleButton).Label(title).OnClick(func() { open.Set(!open.Peek()) }).
			Style(rowCenter, s.Gap(4), grow, s.Cursor(s.CursorPointer)).Children(func() {
			ui.Text(title).Style(s.FontSize(11.5), s.FontWeight(s.Semibold), s.TextColor(inkFaint))
			ui.Icon(icon("chevron")).Style(s.Width(11), s.Height(11), s.TextColor(inkFaint), s.Dynamic(func() s.Attr {
				if open.Get() {
					return s.Rotate(90)
				}
				return s.Attr{}
			}))
		})
		if action != nil {
			ui.Box().Role(ui.RoleButton).Label("New").Tooltip("New Collection").OnClick(action).
				Style(s.Width(20), s.Height(20), s.Radius(5), s.Align(s.Center), s.Justify(s.Center), s.Cursor(s.CursorPointer),
					s.TextColor(inkFaint), s.Hover(s.Background(s.RGBA(127, 110, 90, 0.14)), s.TextColor(ink))).
				Children(func() { ui.Icon(icon("plus")).Style(s.Width(13), s.Height(13)) })
		}
	})
}

func (a *app) sidebar() {
	c := ui.Current()
	bar := c.TitleBar()
	ui.Column().Style(s.Width(244), s.Height(s.Fill), s.NoShrink(true), s.Background(sidebarBg),
		s.BorderColor(rule), s.BorderWidth(0, 1, 0, 0)).Children(func() {
		ui.Row().DragWindow().Style(s.Dynamic(func() s.Attr {
			return s.Of(rowCenter, s.Height(max(bar.Get().Height, 52)), s.Padding(0, 10, 0, bar.Get().Left+8), s.NoShrink(true))
		})).Children(func() {
			ui.Spacer()
			iconButton("sidebar", "Hide Sidebar (⌘B)", a.toggleSidebar)
		})
		ui.ScrollView().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
			ui.Column().Style(s.Padding(2, 10, 16, 10), s.Gap(1)).Children(func() {
				a.sideItem(Source{Kind: "all"}, "all", func() string { return "All Bookmarks" })
				a.sideItem(Source{Kind: "unsorted"}, "inbox", func() string { return "Unsorted" })
				a.sideItem(Source{Kind: "favorites"}, "star", func() string { return "Favorites" })
				a.sideItem(Source{Kind: "highlights"}, "highlighter", func() string { return "Highlights" })
				sideHeading("Collections", a.showCollections, a.newCollection)
				ui.Show(a.showCollections, func() {
					ui.For(a.store.Collections, func(col Collection) string { return col.ID }, func(col Collection) {
						a.sideItem(Source{Kind: "collection", ID: col.ID}, "folder", func() string {
							return a.store.Title(Source{Kind: "collection", ID: col.ID})
						}).ContextMenu(func(m *ui.Menu) { a.collectionMenu(m, col) })
					})
				})
				sideHeading("Kinds", a.showKinds, nil)
				ui.Show(a.showKinds, func() {
					for _, t := range typeOrder {
						src := Source{Kind: "type", ID: t}
						a.sideItem(src, typeIcon(t), func() string { return typeTitles[t] }).
							Hidden(func() bool { return a.store.Count(src) == 0 })
					}
				})
				sideHeading("Tags", a.showTags, nil)
				ui.Show(a.showTags, func() {
					tags := ui.NewMemoFunc(func() []string {
						var out []string
						for _, t := range a.store.Tags() {
							out = append(out, t.Name)
						}
						return out
					}, func(x, y []string) bool { return strings.Join(x, "\x00") == strings.Join(y, "\x00") })
					ui.For(tags, func(t string) string { return t }, func(t string) {
						a.sideItem(Source{Kind: "tag", ID: t}, "hash", func() string { return t }).
							ContextMenu(func(m *ui.Menu) { a.tagMenu(m, t) })
					})
				})
				ui.Box().Style(s.Height(12))
				a.sideItem(Source{Kind: "trash"}, "trash", func() string { return "Trash" })
			})
		})
		a.syncLine(s.Padding(8, 18, 12, 18))
	})
}

// syncLine says how the sync is when that's worth saying: offline, failed,
// changes waiting, or a slow sync. A click tries again.
func (a *app) syncLine(st s.Attr) {
	c := ui.Current()
	msg := func() string {
		switch {
		case a.store.Offline.Get():
			if n := a.store.Pending.Get(); n > 0 {
				return "Offline · " + pluralize(n, "change", "changes") + " waiting"
			}
			return "Offline"
		case a.store.SyncError.Get() != "":
			return "Sync failed: " + a.store.SyncError.Get()
		case a.store.Pending.Get() > 0:
			return pluralize(a.store.Pending.Get(), "change", "changes") + " waiting"
		case a.store.Syncing.Get() && !a.store.Loaded.Get():
			return "Syncing…"
		}
		if t := a.store.LastSynced.Get(); !t.IsZero() && a.phone {
			c.Now()
			return "Synced " + timeAgo(t, time.Now())
		}
		return ""
	}
	ui.Show(func() bool { return msg() != "" }, func() {
		ui.Row().Role(ui.RoleButton).Label("Sync").OnClick(a.store.Sync).Style(rowCenter, s.Gap(6), s.Cursor(s.CursorPointer), st).Children(func() {
			ui.Box().Style(s.Width(7), s.Height(7), s.Radius(4), s.NoShrink(true), s.Dynamic(func() s.Attr {
				if a.store.Offline.Get() || a.store.SyncError.Get() != "" {
					return s.Background(stamp)
				}
				return s.Background(okGreen)
			}))
			ui.Text(msg).Style(s.FontSize(12), faint, s.MaxLines(2))
		})
	})
}

// libraryPage is the list of the sidebar's source, under its title, the
// search field and the view's buttons.
func (a *app) libraryPage() {
	c := ui.Current()
	bar := c.TitleBar()
	src := func() Source { return parseSource(a.source.Get()) }
	var searchEl ui.Element
	a.searchFocus = func() { searchEl.Focus() }
	ui.Column().Style(fill).Children(func() {
		ui.Row().DragWindow().Style(s.Dynamic(func() s.Attr {
			left := float32(28)
			if !a.sidebarShow.Get() {
				left = bar.Get().Left + 12
			}
			return s.Of(rowCenter, s.Gap(10), s.Padding(max(bar.Get().Height, 52)-40, 20, 10, left), s.NoShrink(true))
		})).Children(func() {
			ui.Show(func() bool { return !a.sidebarShow.Get() }, func() {
				iconButton("sidebar", "Show Sidebar (⌘B)", a.toggleSidebar)
			})
			ui.Column().Style(grow, s.Gap(0)).Children(func() {
				ui.Text(func() string { return a.store.Title(src()) }).Style(s.Font(serif), s.FontSize(26), s.FontWeight(s.Semibold),
					s.TextColor(ink), oneLine)
				ui.Text(func() string {
					if a.found != nil {
						if f := a.found(); f != "" {
							return f
						}
					}
					return pluralize(a.store.Count(src()), "bookmark", "bookmarks")
				}).Style(s.FontSize(12.5), faint)
			})
			searchEl = ui.SearchField(a.query).Placeholder("Search").Label("Search").Style(s.Width(230), s.Height(32))
			viewToggle := func(mode, iconName, label string) {
				ui.Box().Role(ui.RoleButton).Label(label).Tooltip(label).OnClick(func() { a.setView(mode) }).
					Style(s.Width(32), s.Height(28), s.Radius(6), s.Align(s.Center), s.Justify(s.Center), s.Cursor(s.CursorPointer),
						s.Dynamic(func() s.Attr {
							if a.viewMode.Get() == mode {
								return s.Of(s.Background(card), s.TextColor(ink), s.Shadow(s.BoxShadow{Y: 1, Blur: 2, Color: s.RGBA(60, 45, 25, 0.12)}))
							}
							return s.TextColor(inkSoft)
						})).
					Children(func() { ui.Icon(icon(iconName)).Style(s.Width(16), s.Height(16)) })
			}
			ui.Row().Style(rowCenter, s.Padding(2), s.Radius(8), s.Background(field), s.NoShrink(true)).Children(func() {
				viewToggle("list", "list", "As List (⌘1)")
				viewToggle("cards", "grid", "As Cards (⌘2)")
			})
			ui.Box().Role(ui.RoleButton).Label("New Bookmark").Tooltip("New Bookmark (⌘N)").OnClick(a.openAdd).
				Style(s.Width(32), s.Height(32), s.Radius(16), s.Align(s.Center), s.Justify(s.Center), s.Cursor(s.CursorPointer),
					s.Background(stamp), s.TextColor(s.Hex("#ffffff")), s.NoShrink(true), s.Hover(s.Opacity(0.9))).
				Children(func() { ui.Icon(icon("plus")).Style(s.Width(18), s.Height(18)) })
		})
		ui.Box().Style(s.Height(1), s.Width(s.Fill), s.Background(ruleSoft), s.NoShrink(true))
		ui.Box().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
			a.bookmarkList(src, a.query.Get, 0)
		})
	})
}

// ---------------------------------------------------------------------------
// Phones: a stack of pages that opens on the Library.

func (a *app) phoneView() {
	a.router.Transition = ui.PageAuto
	ui.Column().Style(fill, s.Background(paper)).Children(func() {
		a.router.View(func(r *ui.Route) {
			switch {
			case r.Match("/list/{src}"):
				src := parseSource(r.Param("src"))
				r.Title(func() string { return a.store.Title(src) })
				a.phoneListPage(src)
			case r.Match("/read/{id}"):
				r.Title("Reader")
				a.readerPage(r.Param("id"))
			case r.Match("/web/{id}"):
				r.Title("Original")
				a.browserPage(r.Param("id"))
			default:
				r.Title("Library")
				a.homePage()
			}
		})
	})
}

var (
	groupStyle = s.Of(s.Radius(14), s.Background(groupFill), s.BorderWidth(1), s.BorderColor(ruleSoft), s.Overflow(s.Clip))
	phoneRowSt = s.Of(rowCenter, s.Gap(12), s.Padding(0, 16), s.Height(48), s.Pressed(s.Background(selected)))
)

// homeRow is a source on the Library page.
func (a *app) homeRow(src Source, iconName string, name func() string, last bool) ui.Element {
	return ui.Row().Role(ui.RoleButton).Label(ui.Untrack(name)).OnClick(func() { a.showSource(src) }).Style(phoneRowSt).Children(func() {
		ui.Icon(icon(iconName)).Style(s.Width(20), s.Height(20), s.TextColor(stamp))
		ui.Row().Style(rowCenter, grow, s.Height(s.Fill), s.Gap(8), s.BorderColor(ruleSoft), s.BorderWidth(0, 0, map[bool]float32{true: 0, false: 1}[last], 0)).Children(func() {
			ui.Text(name).Style(s.FontSize(16.5), grow, oneLine, s.TextColor(ink))
			ui.Text(func() string {
				if n := a.store.Count(src); n > 0 {
					return itoa(n)
				}
				return ""
			}).Style(s.FontSize(15), faint)
			ui.Icon(icon("chevron")).Style(s.Width(14), s.Height(14), faint)
		})
	})
}

func phoneHeading(title string, open *ui.Signal[bool], action func()) {
	ui.Row().Style(rowCenter, s.Padding(18, 6, 6, 6)).Children(func() {
		ui.Row().Role(ui.RoleButton).Label(title).OnClick(func() {
			if open != nil {
				open.Set(!open.Peek())
			}
		}).Style(rowCenter, s.Gap(6), grow).Children(func() {
			ui.Text(title).Style(s.FontSize(20), s.FontWeight(s.Bold), s.TextColor(ink))
			if open != nil {
				ui.Icon(icon("chevron")).Style(s.Width(14), s.Height(14), s.TextColor(stamp), s.Dynamic(func() s.Attr {
					if open.Get() {
						return s.Rotate(90)
					}
					return s.Attr{}
				}))
			}
		})
		if action != nil {
			ui.Box().Role(ui.RoleButton).Label("New Collection").OnClick(action).
				Style(s.Width(32), s.Height(32), s.Align(s.Center), s.Justify(s.Center), s.TextColor(stamp)).
				Children(func() { ui.Icon(icon("plus")).Style(s.Width(20), s.Height(20)) })
		}
	})
}

// homePage is the Library page: the sources in inset groups that fold,
// and search and + on glass at the bottom.
func (a *app) homePage() {
	query := ui.NewSignal("")
	searching := func() bool { return strings.TrimSpace(query.Get()) != "" }
	ui.Box().Style(fill).Children(func() {
		ui.Show(searching, func() {
			ui.Column().Style(fill).Children(func() {
				ui.Text("Search").Style(s.Font(serif), s.FontSize(30), s.FontWeight(s.Bold), s.Padding(8, 20, 8, 20))
				ui.Box().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
					a.bookmarkList(func() Source { return Source{Kind: "all"} }, query.Get, 0)
				})
			})
		}, func() {
			refreshing := ui.NewSignal(false)
			ui.Effect(func() {
				if !a.store.Syncing.Get() {
					refreshing.Set(false)
				}
			})
			ui.ScrollView().Style(fill).PullToRefresh(refreshing, a.store.Sync).Children(func() {
				ui.Column().Style(s.Padding(0, 16, 120, 16), s.Gap(0)).Children(func() {
					ui.Row().Style(rowCenter, s.Padding(10, 4, 10, 4), s.Gap(8)).Children(func() {
						ui.Text("Library").Style(s.Font(serif), s.FontSize(36), s.FontWeight(s.Bold), s.TextColor(ink), grow)
						glassButton("settings", "Settings", func() { a.settingsOpen.Set(true) })
						glassButton("more", "More", nil).Menu(func(m *ui.Menu) {
							m.Item("New Collection…").Icon(menuIcon("folder")).OnClick(a.newCollection)
							m.Separator()
							m.Item("Fold All Sections").Icon(menuIcon("collapse")).OnClick(func() {
								a.showCollections.Set(false)
								a.showKinds.Set(false)
								a.showTags.Set(false)
							})
							m.Item("Unfold All Sections").Icon(menuIcon("expand")).OnClick(func() {
								a.showCollections.Set(true)
								a.showKinds.Set(true)
								a.showTags.Set(true)
							})
							m.Separator()
							m.Item("Sync Now").Icon(menuIcon("refresh")).OnClick(a.store.Sync)
						})
					})
					ui.Column().Style(groupStyle).Children(func() {
						a.homeRow(Source{Kind: "all"}, "all", func() string { return "All Bookmarks" }, false)
						a.homeRow(Source{Kind: "unsorted"}, "inbox", func() string { return "Unsorted" }, false)
						a.homeRow(Source{Kind: "favorites"}, "star", func() string { return "Favorites" }, false)
						a.homeRow(Source{Kind: "highlights"}, "highlighter", func() string { return "Highlights" }, true)
					})
					phoneHeading("Collections", a.showCollections, a.newCollection)
					ui.Show(a.showCollections, func() {
						// The last row's divider hangs under the group's clipped edge.
						ui.Column().Style(groupStyle).Children(func() {
							ui.Column().Style(s.MarginBottom(-1)).Children(func() {
								cols := a.store.Collections
								ui.For(cols, func(col Collection) string { return col.ID }, func(col Collection) {
									src := Source{Kind: "collection", ID: col.ID}
									a.homeRow(src, "folder", func() string { return a.store.Title(src) }, false).
										ContextMenu(func(m *ui.Menu) { a.collectionMenu(m, col) })
								})
							})
						})
					})
					phoneHeading("Kinds", a.showKinds, nil)
					ui.Show(a.showKinds, func() {
						ui.Column().Style(groupStyle).Children(func() {
							for _, t := range typeOrder {
								src := Source{Kind: "type", ID: t}
								a.homeRow(src, typeIcon(t), func() string { return typeTitles[t] }, t == "link").
									Hidden(func() bool { return a.store.Count(src) == 0 })
							}
						})
					})
					phoneHeading("Tags", a.showTags, nil)
					ui.Show(a.showTags, func() {
						ui.Column().Style(groupStyle).Children(func() {
							ui.Column().Style(s.MarginBottom(-1)).Children(func() {
								tags := ui.NewMemoFunc(func() []string {
									var out []string
									for _, t := range a.store.Tags() {
										out = append(out, t.Name)
									}
									return out
								}, func(x, y []string) bool { return strings.Join(x, "\x00") == strings.Join(y, "\x00") })
								ui.For(tags, func(t string) string { return t }, func(t string) {
									a.homeRow(Source{Kind: "tag", ID: t}, "hash", func() string { return t }, false).
										ContextMenu(func(m *ui.Menu) { a.tagMenu(m, t) })
								})
							})
						})
					})
					ui.Box().Style(s.Height(22))
					ui.Column().Style(groupStyle).Children(func() {
						a.homeRow(Source{Kind: "trash"}, "trash", func() string { return "Trash" }, true)
					})
					a.syncLine(s.Padding(10, 8))
				})
			})
		})
		a.phoneBottomBar(query, func() {
			if searching() {
				query.Set("")
				return
			}
			a.openAdd()
		}, searching)
	})
}

// phoneBottomBar is the search field and + (× while searching) on glass,
// floating at the foot of the page.
func (a *app) phoneBottomBar(query *ui.Signal[string], action func(), searching func() bool) {
	ui.Row().Style(s.Position(s.Absolute), s.Left(14), s.Right(14), s.Bottom(10), rowCenter, s.Gap(10)).Children(func() {
		ui.Row().Material(glass.Glass{}).Style(grow, s.Height(48), s.Radius(24), s.Padding(0, 16), rowCenter, s.Gap(8)).Children(func() {
			ui.Icon(icon("search")).Style(s.Width(18), s.Height(18), s.TextColor(inkSoft))
			ui.TextInputBase(query).Placeholder("Search").Keyboard(ui.KeyboardSearch).ReturnKey(ui.ReturnSearch).
				Autocorrect(false).Label("Search").Style(grow, s.FontSize(16.5), s.Background(s.Transparent), s.BorderWidth(0))
		})
		ui.Box().Role(ui.RoleButton).Label("New Bookmark").OnClick(action).Material(glass.Glass{Interactive: true, Tint: stamp}).
			Style(s.Width(48), s.Height(48), s.Radius(24), s.Align(s.Center), s.Justify(s.Center), s.TextColor(s.Hex("#ffffff")), s.NoShrink(true)).
			Children(func() {
				ui.DynamicOn(searching, func(on bool) {
					name := "plus"
					if on {
						name = "close"
					}
					ui.Icon(icon(name)).Style(s.Width(22), s.Height(22))
				})
			})
	})
}

// phoneListPage is a source's bookmarks on a phone, under its title, with
// search and + at the foot.
func (a *app) phoneListPage(src Source) {
	query := ui.NewSignal("")
	searching := func() bool { return strings.TrimSpace(query.Get()) != "" }
	ui.Column().Style(fill).Children(func() {
		ui.Row().Style(rowCenter, s.Gap(6), s.Padding(4, 10, 2, 10), s.NoShrink(true)).Children(func() {
			glassButton("back", "Back", a.router.Back)
			ui.Spacer()
			glassButton("more", "More", nil).Menu(func(m *ui.Menu) {
				m.Item("Sync Now").Icon(menuIcon("refresh")).OnClick(a.store.Sync)
				if src.Kind == "collection" {
					m.Separator()
					for _, col := range a.store.Collections() {
						if col.ID == src.ID {
							a.collectionMenu(m, col)
						}
					}
				}
				if src.Kind == "tag" {
					m.Separator()
					a.tagMenu(m, src.ID)
				}
			})
		})
		ui.Column().Style(s.Padding(2, 20, 8, 20), s.NoShrink(true)).Children(func() {
			ui.Text(func() string { return a.store.Title(src) }).Style(s.Font(serif), s.FontSize(30), s.FontWeight(s.Bold), s.TextColor(ink), s.MaxLines(2))
			ui.Text(func() string {
				if searching() {
					return ""
				}
				return pluralize(a.store.Count(src), "bookmark", "bookmarks")
			}).Style(faint, s.FontSize(13))
		})
		ui.Box().Style(s.Height(1), s.Width(s.Fill), s.Background(ruleSoft), s.NoShrink(true))
		ui.Box().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
			a.bookmarkList(func() Source { return src }, query.Get, 0)
			a.phoneBottomBar(query, func() {
				if searching() {
					query.Set("")
					return
				}
				a.openAdd()
			}, searching)
		})
	})
}
