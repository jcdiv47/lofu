// lofu for iOS and macOS, on MyGo: the reader for a lofu server, with a
// library mirrored on the device, a reader that keeps highlights, and the
// original page in a web view. On a Mac (or any window wider than a phone)
// a sidebar sits beside the list; on an iPhone it's a stack of pages that
// opens on the Library.
package main

import (
	"log"
	"os"
	"runtime"
	"strings"
	"time"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/plugins/preferences"
	"github.com/egoist/mygo/ui"
)

type app struct {
	win   *mygo.Window
	store *Store
	phone bool

	// login is where the library lives; an empty server shows Connect.
	login *ui.Signal[Login]

	router *ui.Router
	// source is the sidebar's choice on wide windows (Source.Key).
	source *ui.Signal[string]
	// query is the search typed on wide windows; each phone list keeps
	// its own.
	query *ui.Signal[string]
	// viewMode is how lists show bookmarks: list or cards.
	viewMode *ui.Signal[string]
	// openIn is what a tap opens: reader, original or browser.
	openIn      *ui.Signal[string]
	sidebarShow *ui.Signal[bool]
	// Sections of the sidebar and the Library page that fold.
	showCollections, showKinds, showTags *ui.Signal[bool]

	// What is open over the window.
	adding       *ui.Signal[bool]
	addInto      Source
	editing      *ui.Signal[string] // a bookmark's id
	settingsOpen *ui.Signal[bool]
	prompt       *ui.Signal[*promptState]
	confirm      *ui.Signal[*confirmState]
	moving       *ui.Signal[string] // a bookmark's id, on phones
	actionsFor   *ui.Signal[string] // a bookmark's id, on phones
	searchFocus  func()
	// found says what the shown list's search found.
	found func() string
}

func newApp() *app {
	a := &app{
		phone:           runtime.GOOS == "ios" || os.Getenv("LOFU_PHONE") == "1",
		login:           ui.NewSignal(Login{}),
		router:          ui.NewRouter("/"),
		source:          ui.NewSignal("all"),
		query:           ui.NewSignal(""),
		viewMode:        ui.NewSignal("list"),
		openIn:          ui.NewSignal("reader"),
		sidebarShow:     ui.NewSignal(true),
		showCollections: ui.NewSignal(true),
		showKinds:       ui.NewSignal(true),
		showTags:        ui.NewSignal(true),
		adding:          ui.NewSignal(false),
		editing:         ui.NewSignal(""),
		settingsOpen:    ui.NewSignal(false),
		prompt:          ui.NewSignal[*promptState](nil),
		confirm:         ui.NewSignal[*confirmState](nil),
		moving:          ui.NewSignal(""),
		actionsFor:      ui.NewSignal(""),
	}
	var v string
	if preferences.Get("view", &v) && (v == "list" || v == "cards") {
		a.viewMode.Set(v)
	}
	if preferences.Get("openIn", &v) && v != "" {
		a.openIn.Set(v)
	}
	var b bool
	if preferences.Get("sidebar", &b) {
		a.sidebarShow.Set(b)
	}
	return a
}

// The token goes to the Keychain on iOS. The Mac keeps it with the other
// preferences, in the app's sandboxed container, since an unsigned build
// would ask for the login keychain's password after every rebuild.
func loadLogin() Login {
	var l Login
	preferences.Get("server", &l.Server)
	if runtime.GOOS == "ios" {
		if t, err := mygo.Secrets.Get("token"); err == nil {
			l.Token = string(t)
		}
	} else {
		preferences.Get("token", &l.Token)
	}
	if l.Server == "" && os.Getenv("LOFU_URL") != "" {
		// For tests that start signed in.
		l = Login{Server: os.Getenv("LOFU_URL"), Token: os.Getenv("LOFU_TOKEN")}
	}
	return l
}

func saveLogin(l Login) {
	_ = preferences.Set("server", normalizeServer(l.Server))
	if runtime.GOOS == "ios" {
		if l.Token == "" {
			_ = mygo.Secrets.Delete("token")
		} else if err := mygo.Secrets.Set("token", []byte(strings.TrimSpace(l.Token))); err != nil {
			log.Print(err)
		}
	} else {
		_ = preferences.Set("token", strings.TrimSpace(l.Token))
	}
}

func (a *app) signIn(l Login) {
	l.Server, l.Token = normalizeServer(l.Server), strings.TrimSpace(l.Token)
	saveLogin(l)
	a.login.Set(l)
	a.store.Open(l)
}

func (a *app) signOut() {
	saveLogin(Login{})
	a.store.Reset()
	a.router.Replace("/")
	a.source.Set("all")
	a.login.Set(Login{})
}

func (a *app) setPref(key string, v any) { _ = preferences.Set(key, v) }

func (a *app) view() {
	c := ui.Current()
	c.SetThemes(lofuTheme(false), lofuTheme(true))
	ui.Show(func() bool { return a.login.Get().Server == "" }, a.connectView, func() {
		if a.phone {
			a.phoneView()
		} else {
			a.wideView()
		}
		a.overlays()
	})
}

func (a *app) menu() {
	cmd := func(fn func()) func(*mygo.MenuItem, *mygo.Window) {
		return func(*mygo.MenuItem, *mygo.Window) {
			if a.win != nil {
				a.win.Update(fn)
			}
		}
	}
	signedIn := func() bool { return a.login.Peek().Server != "" }
	mygo.App.SetMenu(mygo.NewMenu([]*mygo.MenuItem{
		{Role: mygo.RoleAppMenu, Submenu: []*mygo.MenuItem{
			{Role: mygo.RoleAbout},
			mygo.Separator(),
			{Label: "Settings…", Accelerator: "CmdOrCtrl+,", Click: cmd(func() {
				if signedIn() {
					a.settingsOpen.Set(true)
				}
			})},
			mygo.Separator(),
			{Role: mygo.RoleServices},
			mygo.Separator(),
			{Role: mygo.RoleHide},
			{Role: mygo.RoleHideOthers},
			{Role: mygo.RoleUnhide},
			mygo.Separator(),
			{Role: mygo.RoleQuit},
		}},
		{Label: "File", Submenu: []*mygo.MenuItem{
			{Label: "New Bookmark…", Accelerator: "CmdOrCtrl+N", Click: cmd(func() {
				if signedIn() {
					a.openAdd()
				}
			})},
			{Label: "New Collection…", Accelerator: "CmdOrCtrl+Shift+N", Click: cmd(func() {
				if signedIn() {
					a.newCollection()
				}
			})},
			mygo.Separator(),
			{Label: "Sync Now", Accelerator: "CmdOrCtrl+R", Click: cmd(func() { a.store.Sync() })},
			mygo.Separator(),
			{Role: mygo.RoleClose},
		}},
		{Role: mygo.RoleEditMenu},
		{Label: "View", Submenu: []*mygo.MenuItem{
			{Label: "Toggle Sidebar", Accelerator: "CmdOrCtrl+B", Click: cmd(a.toggleSidebar)},
			mygo.Separator(),
			{Label: "As List", Accelerator: "CmdOrCtrl+1", Click: cmd(func() { a.setView("list") })},
			{Label: "As Cards", Accelerator: "CmdOrCtrl+2", Click: cmd(func() { a.setView("cards") })},
			mygo.Separator(),
			{Label: "Find", Accelerator: "CmdOrCtrl+F", Click: cmd(func() {
				if a.searchFocus != nil {
					a.searchFocus()
				}
			})},
			mygo.Separator(),
			{Role: mygo.RoleToggleFullScreen},
		}},
		{Role: mygo.RoleWindowMenu},
	}))
}

func (a *app) toggleSidebar() {
	a.sidebarShow.Set(!a.sidebarShow.Peek())
	a.setPref("sidebar", a.sidebarShow.Peek())
}

func (a *app) setView(v string) {
	a.viewMode.Set(v)
	a.setPref("view", v)
}

func main() {
	registerFonts()
	a := newApp()
	mygo.App.WhenReady(func() {
		dir, err := mygo.App.Path(mygo.PathUserData)
		if err != nil {
			dir = os.TempDir()
		}
		_ = os.MkdirAll(dir, 0o700)
		opts := mygo.WindowOptions{
			Title: "lofu", Width: 1180, Height: 760, MinWidth: 800, MinHeight: 480,
			StateKey: "main", TitleBarStyle: mygo.TitleBarHiddenInset, BackgroundColor: "light-dark(#f3ece0, #1b1915)",
			Content: ui.View(a.view),
		}
		if a.phone && runtime.GOOS != "ios" {
			// A phone's page in a window, for trying it on the Mac.
			opts.Width, opts.Height, opts.MinWidth, opts.MinHeight = 402, 874, 320, 480
		}
		var win *mygo.Window
		a.store = newStore(func(fn func()) {
			if win != nil {
				win.Update(fn)
			} else {
				mygo.App.WhenReady(fn)
			}
		}, dir)
		if l := loadLogin(); l.Server != "" && l.Token != "" {
			a.login.Set(l)
			a.store.Open(l)
		}
		win = mygo.NewWindow(opts)
		a.win = win
		if !a.phone {
			a.menu()
		}
		// Sync when the app comes to the front, and every five minutes
		// while it's open.
		mygo.App.OnActivate(func(bool) { win.Update(a.store.Sync) })
		go func() {
			for range time.Tick(5 * time.Minute) {
				win.Update(a.store.Sync)
			}
		}()
	})
	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
