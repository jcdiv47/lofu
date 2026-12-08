package main

import (
	"context"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/netimage"
)

// search is what a list's search box found: the server's hits, best match
// first, or, offline or after 15 s without an answer, what the device
// matched itself.
type search struct {
	hits      *ui.Signal[[]Bookmark]
	snippets  map[string]string
	total     *ui.Signal[int]
	searching *ui.Signal[bool]
	local     *ui.Signal[bool]
}

// watchSearch searches the server for query within src as it's typed, 180
// ms after the last key.
func (a *app) watchSearch(src func() Source, query func() string) *search {
	c := ui.Current()
	sr := &search{
		hits:      ui.NewSignalFunc[[]Bookmark](nil, func(x, y []Bookmark) bool { return false }),
		snippets:  map[string]string{},
		total:     ui.NewSignal(0),
		searching: ui.NewSignal(false),
		local:     ui.NewSignal(false),
	}
	var cancelTimer func()
	var cancelReq context.CancelFunc
	gen := 0
	ui.Effect(func() {
		q := strings.TrimSpace(query())
		from := src()
		if cancelTimer != nil {
			cancelTimer()
		}
		if cancelReq != nil {
			cancelReq()
			cancelReq = nil
		}
		gen++
		my := gen
		if q == "" {
			sr.searching.Set(false)
			sr.hits.Set(nil)
			return
		}
		sr.searching.Set(true)
		cancelTimer = c.After(180*time.Millisecond, func() {
			client := a.store.client
			if client == nil {
				return
			}
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			cancelReq = cancel
			f := SearchFilter{}
			switch from.Kind {
			case "collection":
				f.CollectionID = from.ID
			case "tag":
				f.Tag = from.ID
			case "favorites":
				f.Favorite = true
			case "type":
				f.Type = from.ID
			case "trash":
				f.Trashed = ptr(true)
			default:
				f.Trashed = ptr(false)
			}
			go func() {
				hits, total, err := client.Search(ctx, q, f, 0)
				cancel()
				a.store.post(func() {
					if my != gen {
						return
					}
					sr.searching.Set(false)
					if err != nil && (errors.Is(err, ErrOffline) || errors.Is(err, context.DeadlineExceeded)) || err != nil {
						// Matched on the device instead.
						sr.local.Set(true)
						list := a.localSearch(from, q)
						sr.total.Set(len(list))
						sr.hits.Set(list)
						return
					}
					sr.local.Set(false)
					clear(sr.snippets)
					list := make([]Bookmark, 0, len(hits))
					for _, h := range hits {
						b := h.Bookmark
						if local, ok := a.store.Get(b.ID); ok {
							b = local
						} else if !a.store.matches(from, &b) {
							continue
						}
						if h.Snippet != nil {
							sr.snippets[b.ID] = *h.Snippet
						}
						list = append(list, b)
					}
					sr.total.Set(max(total, len(list)))
					sr.hits.Set(list)
				})
			}()
		})
	})
	return sr
}

// localSearch matches every word of q in titles, addresses, excerpts,
// notes and tags.
func (a *app) localSearch(src Source, q string) []Bookmark {
	words := strings.Fields(strings.ToLower(q))
	var out []Bookmark
	for _, b := range ui.Untrack(func() []Bookmark { return a.store.In(src) }) {
		hay := strings.ToLower(b.Title + " " + b.URL + " " + plainExcerpt(b.Excerpt) + " " + strings.Join(b.Tags, " "))
		if b.Note != nil {
			hay += " " + strings.ToLower(*b.Note)
		}
		ok := true
		for _, w := range words {
			if !strings.Contains(hay, strings.TrimPrefix(w, "#")) {
				ok = false
				break
			}
		}
		if ok {
			out = append(out, b)
		}
	}
	return out
}

// bookmarkList shows the bookmarks of src, or what query found in it, as
// the view mode says.
func (a *app) bookmarkList(src func() Source, query func() string, top float32) {
	sr := a.watchSearch(src, query)
	// What the search found, for the title's subtitle: "24 found", or
	// "24 on this device" when the server couldn't be asked.
	a.found = func() string {
		if strings.TrimSpace(query()) == "" {
			return ""
		}
		if sr.searching.Get() {
			return "Searching…"
		}
		if sr.local.Get() {
			return itoa(sr.total.Get()) + " on this device"
		}
		return itoa(sr.total.Get()) + " found"
	}
	items := ui.NewMemoFunc(func() []Bookmark {
		if strings.TrimSpace(query()) != "" {
			return sr.hits.Get()
		}
		return a.store.In(src())
	}, func(x, y []Bookmark) bool {
		return slices.EqualFunc(x, y, func(p, q Bookmark) bool { return sameBookmark(&p, &q) })
	})
	refreshing := ui.NewSignal(false)
	ui.Effect(func() {
		if !a.store.Syncing.Get() {
			refreshing.Set(false)
		}
	})
	empty := func() {
		ui.Column().Style(s.Width(s.Fill), s.Padding(top+60, 24, 24, 24), s.Gap(8), s.Align(s.Center)).Children(func() {
			ui.Text(func() string {
				switch {
				case strings.TrimSpace(query()) != "" && sr.searching.Get():
					return "Searching…"
				case strings.TrimSpace(query()) != "":
					return "Nothing found"
				case !a.store.Loaded.Get():
					return "Loading your library…"
				case src().Kind == "trash":
					return "The Trash is empty"
				}
				return "No bookmarks here yet"
			}).Style(s.Font(serif), s.FontSize(20), s.TextColor(inkSoft))
			ui.Text(func() string {
				if strings.TrimSpace(query()) != "" || !a.store.Loaded.Get() {
					return ""
				}
				return "Save a page with + and it shows here."
			}).Style(faint, s.FontSize(13))
		})
	}
	ui.Show(func() bool { return len(items.Get()) == 0 }, empty, func() {
		ui.DynamicOn(a.viewMode.Get, func(mode string) {
			if mode == "cards" && !a.phone {
				a.cardGrid(items, sr, top)
				return
			}
			l := ui.List(items, func(b Bookmark) string { return b.ID }, func(b Bookmark, r ui.ListRow) {
				if a.phone {
					a.phoneRow(b, sr)
				} else {
					a.wideRow(b, sr)
				}
				r.Element().ContextMenu(func(m *ui.Menu) { a.bookmarkMenu(m, b, false) })
			}).EstimatedRowHeight(120).Label("Bookmarks").Style(fill)
			if a.phone {
				l.Style(s.Padding(top, 0, 96, 0))
			} else {
				l.Style(s.Padding(top, 0, 24, 0))
			}
			_ = refreshing
		})
	})
}

func sameBookmark(p, q *Bookmark) bool {
	return p.ID == q.ID && p.UpdatedAt == q.UpdatedAt && p.Title == q.Title && p.Favorite == q.Favorite &&
		p.Trashed == q.Trashed && p.ContentStatus == q.ContentStatus && slices.Equal(p.Tags, q.Tags) &&
		ptrEq(p.CollectionID, q.CollectionID) && ptrEq(p.Note, q.Note) && ptrEq(p.CoverURL, q.CoverURL)
}

func ptrEq[T comparable](a, b *T) bool {
	if a == nil || b == nil {
		return a == b
	}
	return *a == *b
}

// metaLine is a bookmark's site, collection, reading time and date.
func (a *app) metaLine(b Bookmark, withCollection bool) string {
	parts := []string{site(&b)}
	if withCollection {
		if n := a.store.CollectionName(b.CollectionID); n != "" {
			parts = append(parts, n)
		}
	}
	if b.WordCount != nil {
		if t := readingTime(*b.WordCount); t != "" {
			parts = append(parts, t)
		}
	}
	if d := shortDate(parseTime(b.CreatedAt), time.Now()); d != "" {
		parts = append(parts, d)
	}
	return strings.Join(parts, " · ")
}

func favicon(b Bookmark, size float32) {
	if b.FaviconURL != nil && *b.FaviconURL != "" {
		netimage.Image(absolute(*b.FaviconURL, b.URL), netimage.Options{MaxSide: 64, Placeholder: s.Transparent, Fit: ui.Contain}).
			Style(s.Width(size), s.Height(size), s.Radius(3), s.NoShrink(true))
		return
	}
	initial := strings.ToUpper(string([]rune(site(&b) + "?")[:1]))
	ui.Text(initial).Style(s.Width(size), s.Height(size), s.Radius(3), s.FontSize(size*0.62), s.FontWeight(s.Bold),
		s.TextColor(s.Hex("#ffffff")), s.Background(stamp), s.TextAlign(s.Center), s.NoShrink(true), s.LineHeight(1.5))
}

// statusChip says what the server made of the page, when it isn't read.
func (a *app) statusChip(b Bookmark) {
	switch {
	case b.Trashed:
	case b.ContentStatus == "pending":
		chip("Reading…", inkSoft, paperDeep)
	case b.ContentStatus == "failed":
		chip("Unreadable", stamp, stampSoft)
	}
}

func (a *app) snippetText(id string, sr *search) {
	sn, ok := sr.snippets[id]
	if !ok || sn == "" {
		return
	}
	runs, marked := snippetRuns(sn)
	ui.RichText(func() {
		for i, r := range runs {
			if marked[i] {
				ui.Text(r).Style(s.TextBackground(highlight), s.TextColor(ink))
			} else {
				ui.Text(r)
			}
		}
	}).Style(s.FontSize(13), s.TextColor(inkSoft), s.MaxLines(3), s.LineHeight(1.4))
}

// wideRow is a bookmark in the wide list, set as a reading list.
func (a *app) wideRow(b Bookmark, sr *search) {
	ui.Row().Role(ui.RoleButton).Label(displayTitle(&b)).OnClick(func() { a.open(b, a.openIn.Peek()) }).
		Style(s.Padding(14, 28), s.Gap(18), s.Align(s.Start), s.Cursor(s.CursorPointer), s.BorderColor(ruleSoft),
			s.BorderWidth(0, 0, 1, 0), s.Hover(s.Background(cardHover))).
		Children(func() {
			ui.Column().Style(grow, s.Gap(5)).Children(func() {
				ui.Row().Style(rowCenter, s.Gap(6)).Children(func() {
					favicon(b, 14)
					ui.Text(a.metaLine(b, true)).Style(oneLine, s.FontSize(12), faint, grow)
					if b.Favorite {
						ui.Icon(icon("star-fill")).Style(s.Width(13), s.Height(13), s.TextColor(favorite))
					}
					if n := a.store.HighlightCount(b.ID); n > 0 {
						ui.Row().Style(rowCenter, s.Gap(2), s.NoShrink(true)).Children(func() {
							ui.Icon(icon("highlighter")).Style(s.Width(12), s.Height(12), faint)
							ui.Text(itoa(n)).Style(s.FontSize(12), faint)
						})
					}
				})
				ui.Text(displayTitle(&b)).Style(s.Font(serif), s.FontSize(18), s.FontWeight(s.Semibold), s.TextColor(ink),
					s.MaxLines(2), s.LineHeight(1.28))
				if _, ok := sr.snippets[b.ID]; ok {
					a.snippetText(b.ID, sr)
				} else if ex := plainExcerpt(b.Excerpt); ex != "" {
					ui.Text(ex).Style(s.FontSize(13.5), muted, s.MaxLines(2), s.LineHeight(1.42))
				}
				if b.Note != nil && strings.TrimSpace(*b.Note) != "" {
					ui.Text(strings.TrimSpace(*b.Note)).Style(s.FontSize(13), s.TextColor(ink), s.MaxLines(2), s.Italic(true),
						s.BorderColor(stamp), s.BorderWidth(0, 0, 0, 2), s.PaddingLeft(8))
				}
				if len(b.Tags) > 0 || b.ContentStatus != "ok" {
					ui.Row().Style(rowCenter, s.Gap(5), s.Wrap(true), s.MarginTop(2)).Children(func() {
						a.statusChip(b)
						for _, t := range b.Tags {
							chip("#"+t, tagGreen, tagSoft)
						}
					})
				}
			})
			if u := a.store.coverURL(&b); u != "" {
				netimage.Image(u, netimage.Options{MaxSide: 400, Placeholder: paperDeep}).
					Style(s.Width(132), s.Height(88), s.Radius(8), s.NoShrink(true), s.MarginTop(4))
			}
		})
}

// phoneRow is a bookmark in a phone's list.
func (a *app) phoneRow(b Bookmark, sr *search) {
	row := ui.Row().Role(ui.RoleButton).Label(displayTitle(&b)).OnClick(func() { a.open(b, a.openIn.Peek()) }).
		Style(s.Padding(12, 18), s.Gap(12), s.Align(s.Start), s.BorderColor(ruleSoft), s.BorderWidth(0, 0, 1, 0),
			s.Pressed(s.Background(selected)))
	row.Children(func() {
		ui.Column().Style(grow, s.Gap(4)).Children(func() {
			ui.Text(displayTitle(&b)).Style(s.Font(serif), s.FontSize(17), s.FontWeight(s.Semibold), s.TextColor(ink),
				s.MaxLines(3), s.LineHeight(1.25))
			if _, ok := sr.snippets[b.ID]; ok {
				a.snippetText(b.ID, sr)
			} else if ex := plainExcerpt(b.Excerpt); ex != "" {
				ui.Text(ex).Style(s.FontSize(14), muted, s.MaxLines(2), s.LineHeight(1.35))
			}
			ui.Row().Style(rowCenter, s.Gap(5), s.MarginTop(2)).Children(func() {
				favicon(b, 13)
				ui.Text(a.metaLine(b, false)).Style(oneLine, s.FontSize(12), faint, grow)
				if b.Favorite {
					ui.Icon(icon("star-fill")).Style(s.Width(12), s.Height(12), s.TextColor(favorite))
				}
			})
			if len(b.Tags) > 0 || b.ContentStatus != "ok" {
				ui.Row().Style(rowCenter, s.Gap(5), s.Wrap(true)).Children(func() {
					a.statusChip(b)
					for _, t := range b.Tags {
						chip("#"+t, tagGreen, tagSoft)
					}
				})
			}
		})
		if u := a.store.coverURL(&b); u != "" {
			netimage.Image(u, netimage.Options{MaxSide: 240, Placeholder: paperDeep}).
				Style(s.Width(72), s.Height(72), s.Radius(10), s.NoShrink(true), s.MarginTop(2))
		} else {
			ui.Text(strings.ToUpper(string([]rune(site(&b) + "?")[:1]))).Style(s.Width(72), s.Height(72), s.Radius(10),
				s.NoShrink(true), s.MarginTop(2), s.Background(paperDeep), s.TextColor(stamp), s.Font(serif),
				s.FontSize(30), s.FontWeight(s.Semibold), s.TextAlign(s.Center), s.LineHeight(2.4))
		}
	})
	row.OnLongPress(func() { a.actionsFor.Set(b.ID) })
}

// cardGrid shows bookmarks as cards: the page's cover, or a catalog card
// when it has none.
func (a *app) cardGrid(items *ui.Memo[[]Bookmark], sr *search, top float32) {
	ui.GridView(items, func(b Bookmark) string { return b.ID }, func(b Bookmark, r ui.ListRow) {
		r.Element().ContextMenu(func(m *ui.Menu) { a.bookmarkMenu(m, b, false) })
		ui.Column().Role(ui.RoleButton).Label(displayTitle(&b)).OnClick(func() { a.open(b, a.openIn.Peek()) }).
			Style(s.Width(s.Fill), s.Height(s.Fill), s.Background(card), s.Radius(12), s.BorderWidth(1), s.BorderColor(ruleSoft),
				s.Overflow(s.Clip), s.Cursor(s.CursorPointer), s.Hover(s.Background(cardHover), s.BorderColor(rule)),
				s.Shadow(s.BoxShadow{Y: 1, Blur: 3, Color: s.RGBA(60, 45, 25, 0.06)})).
			Children(func() {
				if u := a.store.coverURL(&b); u != "" {
					netimage.Image(u, netimage.Options{MaxSide: 640, Placeholder: paperDeep}).
						Style(s.Width(s.Fill), s.Height(140), s.NoShrink(true))
				} else {
					ui.Column().Style(s.Width(s.Fill), s.Height(140), s.NoShrink(true), s.Padding(14, 16), s.Gap(8), s.Background(paperDeep)).Children(func() {
						ui.Text(strings.ToUpper(site(&b))).Style(s.FontSize(11), s.FontWeight(s.Bold), s.LetterSpacing(0.08),
							s.TextColor(stamp), oneLine, s.BorderColor(stamp), s.BorderWidth(0, 0, 1, 0), s.PaddingBottom(6))
						ui.Text(plainExcerpt(b.Excerpt)).Style(s.Font(serif), s.FontSize(13), muted, s.MaxLines(5), s.LineHeight(1.35))
					})
				}
				ui.Column().Style(s.Padding(12, 14), s.Gap(6), grow).Children(func() {
					ui.Text(displayTitle(&b)).Style(s.Font(serif), s.FontSize(16), s.FontWeight(s.Semibold), s.TextColor(ink),
						s.MaxLines(3), s.LineHeight(1.25))
					if _, ok := sr.snippets[b.ID]; ok {
						a.snippetText(b.ID, sr)
					} else if ex := plainExcerpt(b.Excerpt); ex != "" && a.store.coverURL(&b) != "" {
						ui.Text(ex).Style(s.FontSize(12.5), muted, s.MaxLines(2), s.LineHeight(1.35))
					}
					ui.Box().Style(s.Grow(1))
					ui.Row().Style(rowCenter, s.Gap(5)).Children(func() {
						favicon(b, 13)
						ui.Text(a.metaLine(b, false)).Style(oneLine, s.FontSize(11.5), faint, grow)
						if b.Favorite {
							ui.Icon(icon("star-fill")).Style(s.Width(12), s.Height(12), s.TextColor(favorite))
						}
					})
				})
			})
	}).CellSize(250, 318).Label("Bookmarks").Style(fill, s.Padding(top+4, 24, 24, 24), s.Gap(18))
}

// open opens a bookmark as how says: reader, original or browser. Sites
// opened as web pages have no reader.
func (a *app) open(b Bookmark, how string) {
	if how == "reader" && (a.store.Skipped(&b) || b.Type == "video" && b.ContentStatus != "ok") {
		how = "original"
	}
	switch how {
	case "browser":
		_ = mygo.Shell.OpenExternal(b.URL)
	case "original":
		a.router.Push("/web/" + b.ID)
	default:
		a.router.Push("/read/" + b.ID)
	}
}

// bookmarkMenu is a bookmark's menu: the ways to open it, then what to do
// with it.
func (a *app) bookmarkMenu(m *ui.Menu, b Bookmark, inPage bool) {
	c := ui.Current()
	if !inPage {
		if !a.store.Skipped(&b) {
			m.Item("Open in Reader").Icon(menuIcon("book")).OnClick(func() { a.open(b, "reader") })
		}
		m.Item("Open Original").Icon(menuIcon("globe")).OnClick(func() { a.open(b, "original") })
	}
	m.Item("Open in Browser").Icon(menuIcon("compass")).OnClick(func() { a.open(b, "browser") })
	m.Separator()
	m.Item("Copy Link").Icon(menuIcon("link")).OnClick(func() {
		c.WriteClipboard(b.URL)
		c.Toast("Link copied")
	})
	if a.phone {
		m.Item("Share…").Icon(menuIcon("share")).OnClick(func() { a.share(b) })
	}
	m.Separator()
	if b.Trashed {
		m.Item("Put Back").Icon(menuIcon("restore")).OnClick(func() { a.store.Restore(b.ID) })
		m.Item("Delete Forever…").Icon(menuIcon("trash")).Danger().OnClick(func() { a.deleteForever(b) })
		return
	}
	fav := "Favorite"
	if b.Favorite {
		fav = "Unfavorite"
	}
	m.Item(fav).Icon(menuIcon("star")).OnClick(func() { a.store.SetFavorite(b.ID, !b.Favorite) })
	m.Item("Edit…").Icon(menuIcon("pencil")).OnClick(func() { a.editing.Set(b.ID) })
	m.Submenu("Move to", func(sub *ui.Menu) {
		sub.Item("Unsorted").Checked(b.CollectionID == nil).OnClick(func() { a.store.Move(b.ID, nil) })
		sub.Separator()
		for _, col := range a.store.Collections() {
			sub.Item(col.Name).Checked(b.CollectionID != nil && *b.CollectionID == col.ID).OnClick(func() { a.store.Move(b.ID, ptr(col.ID)) })
		}
	})
	if b.ContentStatus != "ok" && !a.store.Skipped(&b) {
		m.Item("Try Reading It Again").Icon(menuIcon("refresh")).OnClick(func() { a.store.Refetch(b.ID) })
	}
	m.Separator()
	m.Item("Move to Trash").Icon(menuIcon("trash")).Danger().OnClick(func() {
		a.store.Trash(b.ID)
		if inPage {
			a.router.Back()
		}
		c.ToastAction("Moved to the Trash", "Undo", func() { a.store.Restore(b.ID) })
	})
}

func (a *app) share(b Bookmark) {
	go func() { _ = mygo.Share(mygo.ShareOptions{Text: displayTitle(&b), URL: b.URL}) }()
}

func (a *app) deleteForever(b Bookmark) {
	a.confirm.Set(&confirmState{
		title:   "Delete “" + truncate(displayTitle(&b), 60) + "” for good?",
		message: "It goes from every device, with its highlights. This can't be undone.",
		action:  "Delete",
		danger:  true,
		do: func() {
			a.store.DeleteForever(b.ID)
			if strings.HasSuffix(a.router.Path(), "/"+b.ID) {
				a.router.Back()
			}
		},
	})
}
