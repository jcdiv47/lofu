package main

import (
	"context"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/richtext"
)

// reader holds an article open: its text in a read-only editor, the head
// the app adds over it (left out of the text highlights are anchored in),
// and the highlights placed in it.
type reader struct {
	a       *app
	id      string
	doc     *richtext.Document
	headLen int
	body    []rune

	hls     []Highlight
	ranges  map[string][2]int // a placed highlight's range in the editor's text
	missing *ui.Signal[int]
	hlRev   *ui.Signal[int]

	state    *ui.Signal[string] // loading, ok, empty, failed
	errMsg   *ui.Signal[string]
	markdown string
	ctx      context.Context
	cancel   context.CancelFunc
}

var (
	embedRe    = regexp.MustCompile(`(?is)<(iframe|video|audio|script|style)[^>]*>.*?</(iframe|video|audio|script|style)>`)
	mdPunctRe  = regexp.MustCompile("([\\\\`*_{}\\[\\]<>#|])")
	blankRunRe = regexp.MustCompile(`\n{3,}`)
)

func (a *app) readerPage(id string) {
	c := ui.Current()
	r := &reader{a: a, id: id, doc: richtext.NewDocument(richtext.NewText("")), ranges: map[string][2]int{},
		missing: ui.NewSignal(0), hlRev: ui.NewSignal(0), state: ui.NewSignal("loading"), errMsg: ui.NewSignal("")}
	r.ctx, r.cancel = context.WithCancel(context.Background())
	ui.OnCleanup(r.cancel)
	bm := ui.NewMemoFunc(func() Bookmark { b, _ := a.store.Get(id); return b }, func(x, y Bookmark) bool { return sameBookmark(&x, &y) })

	load := func() {
		a.store.LoadArticle(id, func(k keptArticle) {
			r.show(k, bm.Peek())
		}, func(k keptArticle, err error) {
			if err != nil {
				if r.markdown == "" {
					r.state.Set("failed")
					r.errMsg.Set(err.Error())
				}
				return
			}
			if k.Markdown != r.markdown || r.state.Peek() != "ok" {
				r.show(k, bm.Peek())
			} else {
				r.placeHighlights(a.store.pendingHighlights(id, k.Highlights))
			}
		})
	}
	load()

	sel := ui.NewMemo(func() [2]int {
		x, y := r.doc.Selection()
		if x > y {
			x, y = y, x
		}
		return [2]int{x, y}
	})
	canHighlight := ui.NewMemo(func() bool {
		v := sel.Get()
		return v[1] > v[0] && v[0] >= r.headLen && strings.TrimSpace(string(r.slice(v[0], v[1]))) != ""
	})
	under := ui.NewMemo(func() string {
		r.hlRev.Get()
		v := sel.Get()
		for id, rg := range r.ranges {
			if v[0] < rg[1] && v[1] > rg[0] || v[0] == v[1] && v[0] > rg[0] && v[0] < rg[1] {
				return id
			}
		}
		return ""
	})

	page := ui.Column().Style(fill, s.Background(paper))
	page.Children(func() {
		a.readerBar(r, bm, canHighlight, under)
		ui.Box().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
			ui.Show(func() bool { return r.state.Get() == "ok" }, func() {
				r.editor(c, canHighlight, under)
			}, func() {
				r.placeholder(bm, load)
			})
			// The highlighter over the text while words are selected, and
			// Remove Highlight while the caret is in one.
			ui.Show(func() bool { return canHighlight.Get() || under.Get() != "" }, func() {
				ui.Row().Style(s.Position(s.Absolute), s.Bottom(28), s.Left(0), s.Right(0), s.Justify(s.Center)).Children(func() {
					ui.Show(func() bool { return under.Get() != "" }, func() {
						floatingAction("highlighter", "Remove Highlight", func() { r.removeHighlight(under.Peek()) })
					}, func() {
						floatingAction("highlighter", "Highlight", r.highlightSelection)
					})
				})
			})
		})
	})
	page.OnKey(func(e ui.KeyEvent) bool {
		if e.Key == ui.KeyH && e.Mods == 0 && canHighlight.Peek() && !a.phone {
			r.highlightSelection()
			return true
		}
		return false
	})
}

func floatingAction(iconName, text string, fn func()) ui.Element {
	return ui.Row().Role(ui.RoleButton).Label(text).OnClick(fn).
		Style(rowCenter, s.Gap(8), s.Padding(10, 18), s.Radius(22), s.Background(ink), s.TextColor(paper),
			s.Cursor(s.CursorPointer), s.Shadow(s.BoxShadow{Y: 4, Blur: 16, Color: s.RGBA(0, 0, 0, 0.22)})).
		Children(func() {
			ui.Icon(icon(iconName)).Style(s.Width(17), s.Height(17))
			ui.Text(text).Style(s.FontSize(14), s.FontWeight(s.Semibold))
		})
}

func (r *reader) slice(x, y int) []rune {
	x, y = x-r.headLen, y-r.headLen
	if x < 0 || y > len(r.body) || x > y {
		return nil
	}
	return r.body[x:y]
}

// placeholder is what shows until the text does: loading, or why there's
// none, with what to do instead.
func (r *reader) placeholder(bm *ui.Memo[Bookmark], reload func()) {
	ui.Column().Style(fill, s.Align(s.Center), s.Justify(s.Center), s.Gap(12), s.Padding(32)).Children(func() {
		ui.Show(func() bool { return r.state.Get() == "loading" }, func() {
			ui.Spinner()
		}, func() {
			ui.Text(func() string {
				b := bm.Get()
				switch {
				case r.state.Get() == "failed":
					return "This article isn't on this device yet."
				case b.ContentStatus == "pending":
					return "lofu is still reading this page."
				case b.ContentStatus == "failed":
					return "lofu couldn't read this page."
				}
				return "This page has no text to read."
			}).Style(s.Font(serif), s.FontSize(20), s.TextAlign(s.Center), s.TextColor(ink))
			ui.Text(func() string {
				b := bm.Get()
				if r.state.Get() == "failed" {
					return r.errMsg.Get()
				}
				if b.ContentError != nil {
					return *b.ContentError
				}
				return "Open the original page to see it as its site shows it."
			}).Style(muted, s.FontSize(13), s.TextAlign(s.Center), s.MaxWidth(420))
			ui.Row().Style(s.Gap(8), s.MarginTop(6)).Children(func() {
				ui.Show(func() bool { return r.state.Get() == "failed" }, func() {
					ui.PrimaryButton("Try Again").OnClick(func() { r.state.Set("loading"); reload() })
				}, func() {
					ui.PrimaryButton("Try Reading It Again").OnClick(func() {
						r.a.store.Refetch(r.id)
						r.state.Set("loading")
						time.AfterFunc(6*time.Second, func() { r.a.store.post(reload) })
					})
				})
				ui.Button("Open Original").OnClick(func() { r.a.open(bm.Peek(), "original") })
			})
		})
	})
}

// show lays the article out: its head, its Markdown, its pictures and
// highlights.
func (r *reader) show(k keptArticle, b Bookmark) {
	r.markdown = k.Markdown
	md := strings.TrimSpace(embedRe.ReplaceAllString(k.Markdown, ""))
	if md == "" {
		r.state.Set("empty")
		return
	}
	// The head: the title, then the site, reading time, date and tags,
	// then the note.
	title := mdPunctRe.ReplaceAllString(displayTitle(&b), `\$1`)
	meta := []string{site(&b)}
	if col := r.a.store.CollectionName(b.CollectionID); col != "" && !r.a.phone {
		meta = append(meta, col)
	}
	if b.WordCount != nil {
		if t := readingTime(*b.WordCount); t != "" {
			meta = append(meta, t)
		}
	}
	if d := shortDate(parseTime(b.CreatedAt), time.Now()); d != "" {
		meta = append(meta, d)
	}
	for _, t := range b.Tags {
		meta = append(meta, "#"+t)
	}
	head := "# " + title + "\n\n" + mdPunctRe.ReplaceAllString(strings.Join(meta, "  ·  "), `\$1`) + "\n\n"
	headParas := 2
	if b.Note != nil && strings.TrimSpace(*b.Note) != "" {
		head += "> " + strings.ReplaceAll(mdPunctRe.ReplaceAllString(strings.TrimSpace(*b.Note), `\$1`), "\n", " ") + "\n\n"
		headParas = 3
	}
	md = blankRunRe.ReplaceAllString(md, "\n\n")
	// An article that opens with its own title doesn't need the head's.
	text := richtext.ParseMarkdown(head + md)
	starts := paragraphStarts(text)
	if len(starts) > headParas {
		r.headLen = starts[headParas]
	} else {
		r.headLen = text.Len()
	}
	if len(starts) > 1 {
		_, me := text.ParagraphRange(starts[1])
		text = text.Format(starts[1], me, func(at *richtext.Attributes) {
			at.Color = inkFaint
			at.Size = 13
		})
	}
	plain := textRunes(text)
	r.body = plain[r.headLen:]
	// Pictures: sized from what the server measured, loaded from the
	// device's copy or the network.
	sizes := map[string]ArticleImage{}
	for _, im := range k.Images {
		sizes[im.Src] = im
	}
	type pic struct {
		at  int
		att *richtext.Attachment
		url string
	}
	var pics []pic
	for i, run := range text.Runs(0, text.Len()) {
		att := run.Attributes.Attachment
		if att == nil || att.URL == "" {
			continue
		}
		u := att.URL
		if im, ok := sizes[att.URL]; ok {
			if im.Proxy != nil && *im.Proxy != "" {
				u = *im.Proxy
			}
			if im.Width != nil && im.Height != nil && *im.Width > 0 && *im.Height > 0 {
				w, h := float32(*im.Width), float32(*im.Height)
				if w > 720 {
					h, w = h*720/w, 720
				}
				att.Width, att.Height = w, h
			}
		}
		pics = append(pics, pic{i, att, u})
	}
	r.doc.SetText(text)
	r.state.Set("ok")
	r.placeHighlights(r.a.store.pendingHighlights(r.id, k.Highlights))
	for _, p := range pics {
		p := p
		go func() {
			data, err := r.a.store.Picture(r.ctx, p.url)
			if err != nil {
				return
			}
			img, err := ui.DecodeBitmapScaled(data, 1600)
			if err != nil {
				src, err2 := ui.DecodeImage(data)
				if err2 != nil {
					return
				}
				r.a.store.post(func() { r.setPicture(p.at, p.att, src) })
				return
			}
			r.a.store.post(func() { r.setPicture(p.at, p.att, img) })
		}()
	}
}

func (r *reader) setPicture(at int, att *richtext.Attachment, img ui.ImageSource) {
	if r.ctx.Err() != nil {
		return
	}
	t := r.doc.Text()
	if at >= t.Len() || t.AttributesAt(at).Attachment != att {
		return
	}
	next := *att
	next.Image = img
	if next.Width == 0 || next.Height == 0 {
		w, h := ui.ImageSize(img)
		if w > 720 {
			h, w = h*720/w, 720
		}
		next.Width, next.Height = w, h
	}
	setAttachment(r.doc, at, &next)
}

// placeHighlights draws the highlights found in the text, and counts those
// whose words it no longer has.
func (r *reader) placeHighlights(hs []Highlight) {
	r.hls = hs
	clear(r.ranges)
	missing := 0
	r.doc.Edit(func(e *richtext.Edit) {
		e.Format(r.headLen, r.doc.Text().Len(), func(a *richtext.Attributes) { a.Background = s.Color{} })
		for _, h := range hs {
			st, en, ok := findQuote(r.body, TextQuote{h.Quote, h.Prefix, h.Suffix})
			if !ok {
				missing++
				continue
			}
			st, en = st+r.headLen, en+r.headLen
			r.ranges[h.ID] = [2]int{st, en}
			e.Format(st, en, func(a *richtext.Attributes) { a.Background = highlight })
		}
	})
	r.missing.Set(missing)
	r.hlRev.Update(func(v int) int { return v + 1 })
	ids := make([]string, len(hs))
	for i, h := range hs {
		ids[i] = h.ID
	}
	if ui.Untrack(func() int { return r.a.store.HighlightCount(r.id) }) != len(ids) {
		r.a.store.SetHighlights(r.id, ids)
	}
}

func (r *reader) highlightSelection() {
	x, y := r.doc.Selection()
	if x > y {
		x, y = y, x
	}
	if y <= x || x < r.headLen {
		return
	}
	q := quoteAt(r.body, x-r.headLen, y-r.headLen)
	r.doc.SetSelection(y, y)
	r.a.store.AddHighlight(r.id, q, func(h Highlight) {
		r.placeHighlights(append(slices.Clone(r.hls), h))
		mygo.Haptics.Selection()
	})
}

func (r *reader) removeHighlight(id string) {
	i := slices.IndexFunc(r.hls, func(h Highlight) bool { return h.ID == id })
	if i < 0 {
		return
	}
	h := r.hls[i]
	r.a.store.RemoveHighlight(h)
	rg := r.ranges[id]
	r.doc.SetSelection(rg[1], rg[1])
	r.placeHighlights(slices.Delete(slices.Clone(r.hls), i, i+1))
}

// editor shows the text, read-only: selectable, with links that open in
// the browser, laid out in a column of reading width.
func (r *reader) editor(c *ui.Context, canHighlight *ui.Memo[bool], under *ui.Memo[string]) {
	size := c.Size()
	pad := func() float32 {
		w := size.Get().Width
		if r.a.phone || w < 600 {
			return 20
		}
		// The column is at most ~700 DIPs, in steps so a resize lays it out
		// again rarely.
		return float32(int(max(40, (w-700)/2)/40) * 40)
	}
	ui.DynamicOn(pad, func(p float32) {
		// The paragraph at the top, kept across the editor made anew.
		top := -1
		if vis := ui.Untrack(r.doc.VisibleParagraphs); len(vis) > 0 {
			top = vis[0].Index
		}
		fontSize := float32(19)
		if r.a.phone {
			fontSize = 18
		}
		topPad := float32(24)
		richtext.Editor(r.doc, richtext.EditorOptions{
			Label:      "Article",
			ReadOnly:   true,
			Font:       serif,
			FontSize:   fontSize,
			LineHeight: 1.62,
			OnLink: func(u string) {
				if ui.SafeToOpen(u) {
					_ = mygo.Shell.OpenExternal(u)
				}
			},
			Theme: &richtext.Theme{
				Text: ink, Muted: inkFaint, Link: stamp, Selection: s.LightDark(s.RGBA(242, 211, 122, 0.55), s.RGBA(110, 90, 36, 0.7)),
				Caret: stamp, QuoteBar: stamp, QuoteText: inkSoft, Marker: inkSoft,
				CodeBackground: paperDeep, CodeBlockBackground: paperDeep, ParagraphSpacing: 0.8,
				Headings: [6]richtext.HeadingStyle{
					{Size: 1.65, Weight: 700, LineHeight: 1.2},
					{Size: 1.35, Weight: 650},
					{Size: 1.18, Weight: 650},
				},
				Padding: [2]float32{p, topPad},
			},
			Menu: func(m *ui.Menu) {
				if under.Peek() != "" {
					m.Item("Remove Highlight").Icon(menuIcon("highlighter")).OnClick(func() { r.removeHighlight(under.Peek()) })
				} else {
					m.Item("Highlight").Icon(menuIcon("highlighter")).Disabled(!canHighlight.Peek()).Shortcut(0, ui.KeyH).OnClick(r.highlightSelection)
				}
				m.Separator()
				m.EditItems()
			},
		}).Style(fill, s.Background(paper), s.BorderWidth(0), s.Radius(0))
		if top > 0 {
			c.After(0, func() { r.doc.ScrollToParagraph(top, s.Start) })
		}
	})
}

// readerBar is the reader's toolbar: back, the site, and what to do with
// the bookmark.
func (a *app) readerBar(r *reader, bm *ui.Memo[Bookmark], canHighlight *ui.Memo[bool], under *ui.Memo[string]) {
	c := ui.Current()
	notFound := ui.NewSignal(false)
	a.pageBar(func() {
		ui.Column().Style(grow, s.Gap(1)).Children(func() {
			ui.Text(func() string { b := bm.Get(); return site(&b) }).Style(s.Font(serif), s.FontSize(15), s.FontWeight(s.Semibold), oneLine)
			ui.Text(func() string {
				n := a.store.HighlightCount(r.id)
				if n == 0 {
					return ""
				}
				return pluralize(n, "highlight", "highlights")
			}).Style(faint, s.FontSize(11.5), oneLine)
		})
	}, func() {
		ui.Show(func() bool { return r.missing.Get() > 0 }, func() {
			btn := ui.Button(func() string { return itoa(r.missing.Get()) + " not found" }).OnClick(func() { notFound.Set(true) }).
				Style(s.FontSize(12))
			ui.Popover(btn, notFound, func(panel ui.Element) {
				panel.Style(s.Width(320), s.Padding(12), s.Gap(10)).Children(func() {
					ui.Text("Highlights whose words this text no longer has").Style(s.FontSize(12.5), s.FontWeight(s.Semibold))
					for _, h := range r.hls {
						if _, placed := r.ranges[h.ID]; placed {
							continue
						}
						ui.Row().Style(s.Gap(8), s.Align(s.Start)).Children(func() {
							ui.Text("“"+truncate(h.Quote, 160)+"”").Style(s.Font(serif), s.FontSize(13), grow)
							ui.Button("Remove").Style(s.FontSize(12)).OnClick(func() {
								r.removeHighlight(h.ID)
								notFound.Set(false)
							})
						})
					}
				})
			})
		})
		if !a.phone {
			ui.Show(canHighlight, func() {
				iconButton("highlighter", "Highlight (H)", r.highlightSelection)
			})
		}
		iconButtonDyn(func() string {
			if bm.Get().Favorite {
				return "star-fill"
			}
			return "star"
		}, "Favorite", func() { b := bm.Peek(); a.store.SetFavorite(b.ID, !b.Favorite) }).Style(s.Dynamic(func() s.Attr {
			if bm.Get().Favorite {
				return s.TextColor(favorite)
			}
			return s.Attr{}
		}))
		iconButton("pencil", "Edit", func() { a.editing.Set(r.id) })
		if !a.phone {
			iconButton("globe", "Open Original", func() { a.open(bm.Peek(), "original") })
			iconButton("compass", "Open in Browser", func() { a.open(bm.Peek(), "browser") })
		} else {
			iconButton("share", "Share", func() { a.share(bm.Peek()) })
		}
		iconButton("more", "More", nil).Menu(func(m *ui.Menu) {
			b := bm.Peek()
			if a.phone {
				m.Item("Open Original").Icon(menuIcon("globe")).OnClick(func() { a.open(b, "original") })
			}
			a.bookmarkMenu(m, b, true)
		})
		_ = c
	})
}

// iconButtonDyn is an icon button whose icon follows a signal.
func iconButtonDyn(name func() string, label string, onClick func()) ui.Element {
	return ui.Box().Role(ui.RoleButton).Focusable().Label(label).Tooltip(label).OnClick(onClick).
		Style(s.Width(34), s.Height(34), s.Radius(17), s.Align(s.Center), s.Justify(s.Center),
			s.TextColor(ink), s.Cursor(s.CursorPointer), s.NoShrink(true),
			s.Hover(s.Background(s.RGBA(127, 110, 90, 0.12))), s.Pressed(s.Background(s.RGBA(127, 110, 90, 0.22)))).
		Children(func() {
			ui.DynamicOn(name, func(n string) { ui.Icon(icon(n)).Style(s.Width(19), s.Height(19)) })
		})
}

// paragraphStarts is the rune each paragraph of t starts at.
func paragraphStarts(t richtext.Text) []int {
	var out []int
	at := 0
	for _, p := range t.Paragraphs() {
		out = append(out, at)
		for _, run := range p.Runs {
			at += len([]rune(run.Text))
		}
		at++ // its newline
	}
	return out
}

// textRunes is t's text a rune for each of its offsets, attachments as
// spaces, so that offsets found in it are the editor's.
func textRunes(t richtext.Text) []rune {
	out := make([]rune, t.Len())
	for i := range out {
		out[i] = '\n'
	}
	for at, run := range t.Runs(0, t.Len()) {
		for j, c := range []rune(run.Text) {
			if at+j >= len(out) {
				break
			}
			if c == richtext.ObjectReplacement {
				c = ' '
			}
			out[at+j] = c
		}
	}
	return out
}

// setAttachment puts att in place of the attachment at rune at, keeping its
// other attributes (a highlight over it): Format doesn't change what an
// attachment holds, so the character is replaced.
func setAttachment(doc *richtext.Document, at int, att *richtext.Attachment) {
	attrs := doc.Text().AttributesAt(at)
	attrs.Attachment = att
	anchor, caret := doc.Selection()
	doc.Edit(func(e *richtext.Edit) {
		e.ReplaceString(at, at+1, string(richtext.ObjectReplacement), attrs)
		e.Select(anchor, caret)
	})
}
