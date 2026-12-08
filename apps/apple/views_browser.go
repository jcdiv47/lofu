package main

import (
	"strings"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

// pageBar is the bar over a page the library opened (the reader, the
// original page): back, then title, then actions. On a Mac it is the
// window's title bar; on a phone it sits under the status bar.
func (a *app) pageBar(title func(), actions func()) {
	c := ui.Current()
	if a.phone {
		ui.Row().Style(rowCenter, s.Gap(6), s.Padding(4, 10, 6, 10), s.Background(paper), s.BorderColor(ruleSoft),
			s.BorderWidth(0, 0, 1, 0), s.NoShrink(true)).Children(func() {
			iconButton("back", "Back", a.router.Back).Style(s.Width(38), s.Height(38))
			ui.Box().Style(grow).Children(title)
			ui.Row().Style(rowCenter, s.Gap(0), s.NoShrink(true)).Children(actions)
		})
		return
	}
	bar := c.TitleBar()
	ui.Row().DragWindow().Style(s.Dynamic(func() s.Attr {
		left := float32(12)
		if !a.sidebarShow.Get() {
			left = bar.Get().Left + 10
		}
		return s.Of(rowCenter, s.Gap(8), s.Height(max(bar.Get().Height, 52)), s.Padding(0, 14, 0, left),
			s.Background(paper), s.BorderColor(ruleSoft), s.BorderWidth(0, 0, 1, 0), s.NoShrink(true))
	})).Children(func() {
		iconButton("back", "Back", a.router.Back)
		ui.Box().Style(grow, s.MarginLeft(4)).Children(title)
		ui.Row().Style(rowCenter, s.Gap(2), s.NoShrink(true)).Children(actions)
	})
}

// browserPage shows a bookmark's page itself in a web view, with back,
// forward, reload and the browser.
func (a *app) browserPage(id string) {
	b, ok := a.store.Get(id)
	if !ok {
		ui.Text("This bookmark is gone.").Style(muted, s.Padding(40))
		return
	}
	title := ui.NewSignal(displayTitle(&b))
	addr := ui.NewSignal(b.URL)
	loading := ui.NewSignal(true)
	canBack := ui.NewSignal(false)
	canForward := ui.NewSignal(false)
	view, err := a.win.NewWebView(mygo.WebViewOptions{URL: b.URL, BackgroundColor: "light-dark(#ffffff, #1b1915)"})
	var page *mygo.Page
	if err == nil {
		ui.OnCleanup(view.Destroy)
		page = view.Page()
		state := func() {
			back, fwd := page.CanGoBack(), page.CanGoForward()
			u := page.URL()
			a.store.post(func() {
				canBack.Set(back)
				canForward.Set(fwd)
				if u != "" {
					addr.Set(u)
				}
			})
		}
		page.OnWillNavigate(func(e *mygo.NavigateEvent) {
			// A page handing itself to its app (zhihu://…) stays where it is.
			if !strings.HasPrefix(e.URL, "http://") && !strings.HasPrefix(e.URL, "https://") && !strings.HasPrefix(e.URL, "about:") {
				e.PreventDefault()
				return
			}
			a.store.post(func() { loading.Set(true) })
		})
		page.OnDidFinishLoad(func() {
			a.store.post(func() { loading.Set(false) })
			state()
		})
		page.OnDidFailLoad(func(*mygo.LoadError) {
			a.store.post(func() { loading.Set(false) })
			state()
		})
		page.OnDidNavigate(func(string) { state() })
		page.OnPageTitleUpdated(func(e *mygo.TitleEvent) {
			t := e.Title
			a.store.post(func() {
				if strings.TrimSpace(t) != "" {
					title.Set(t)
				}
			})
		})
	}
	ui.Column().Style(fill, s.Background(paper)).Children(func() {
		a.pageBar(func() {
			ui.Column().Style(grow, s.Gap(1)).Children(func() {
				ui.Text(title).Style(s.FontSize(13.5), s.FontWeight(s.Semibold), oneLine)
				ui.Row().Style(rowCenter, s.Gap(4)).Children(func() {
					ui.Show(func() bool { return strings.HasPrefix(addr.Get(), "https://") }, func() {
						ui.Icon(icon("lock")).Style(s.Width(11), s.Height(11), faint)
					})
					ui.Text(func() string { return hostOf(addr.Get()) }).Style(faint, s.FontSize(11.5), oneLine)
				})
			})
		}, func() {
			if page == nil {
				return
			}
			iconButton("back", "Back in the Page", func() { page.GoBack() }).Disabled(func() bool { return !canBack.Get() })
			iconButton("forward", "Forward", func() { page.GoForward() }).Disabled(func() bool { return !canForward.Get() })
			iconButton("refresh", "Reload", func() { page.Reload() })
			iconButton("compass", "Open in Browser", func() { _ = mygo.Shell.OpenExternal(addr.Peek()) })
			iconButton("more", "More", nil).Menu(func(m *ui.Menu) {
				if b, ok := a.store.Get(id); ok {
					if !a.store.Skipped(&b) {
						m.Item("Open in Reader").Icon(menuIcon("book")).OnClick(func() { a.router.Replace("/read/" + id) })
					}
					a.bookmarkMenu(m, b, true)
				}
			})
		})
		ui.Box().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
			if err != nil {
				ui.Text("Pages can't be shown here: "+err.Error()).Style(muted, s.Padding(40))
				return
			}
			ui.WebView(view).Style(fill)
			// A line in the accent under the bar while the page loads.
			ui.Show(loading, func() {
				ui.Box().Style(s.Position(s.Absolute), s.Top(0), s.Left(0), s.Right(0), s.Height(2), s.Background(stamp))
			})
		})
	})
}
