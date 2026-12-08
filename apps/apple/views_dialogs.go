package main

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/mobile"
)

// promptState asks for a name: a new collection, a rename.
type promptState struct {
	title, message, action, initial, placeholder string
	// submit returns, through done, the server's error, which the prompt
	// shows and asks again with; nil closes it.
	submit func(name string, done func(error))
}

type confirmState struct {
	title, message, action string
	danger                 bool
	do                     func()
}

var (
	dialogPanel = s.Of(s.Width(460), s.Padding(22, 24), s.Gap(14), s.Radius(16), s.Background(card))
	label       = s.Of(s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(inkSoft))
	sheetTitle  = s.Of(s.Font(serif), s.FontSize(22), s.FontWeight(s.Semibold), s.TextColor(ink))
)

// modal shows content in a dialog on desktops and a sheet on phones, with
// its title and the buttons that end it.
func (a *app) modal(open *ui.Signal[bool], title func() string, content func(), buttons func()) {
	if a.phone {
		mobile.Sheet(open, mobile.SheetOptions{Detents: []float32{0.92}, Background: paper, Label: ui.Untrack(title)}, func() {
			ui.Column().Style(fill).Children(func() {
				ui.Row().Style(rowCenter, s.Padding(6, 16, 10, 16), s.Gap(8)).Children(func() {
					ui.Text(title).Style(sheetTitle, grow)
					buttons()
				})
				ui.ScrollView().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
					ui.Column().Style(s.Padding(4, 18, 40, 18), s.Gap(14)).Children(content)
				})
			})
		})
		return
	}
	size := ui.Current().Size()
	ui.Dialog(open, func(panel ui.Element) {
		panel.Style(dialogPanel, s.Padding(0), s.Gap(0), s.Dynamic(func() s.Attr { return s.MaxHeight(size.Get().Height - 60) })).
			Label(ui.Untrack(title)).Children(func() {
			ui.Text(title).Style(sheetTitle, s.Padding(22, 24, 6, 24), s.NoShrink(true))
			// What doesn't fit scrolls, between the title and the buttons.
			ui.ScrollView().Style(s.Width(s.Fill), s.Shrink(1), s.MinHeight(0)).Children(func() {
				ui.Column().Style(s.Gap(14), s.Padding(8, 24, 8, 24)).Children(content)
			})
			ui.Row().Style(rowCenter, s.Gap(8), s.Justify(s.End), s.Padding(12, 24, 20, 24), s.NoShrink(true)).Children(buttons)
		})
	})
}

// overlays are the dialogs and sheets over the window.
func (a *app) overlays() {
	a.addDialog()
	a.editDialog()
	a.settingsDialog()
	a.promptDialog()
	a.confirmDialog()
	if a.phone {
		a.phoneSheets()
	}
}

// ---------------------------------------------------------------------------
// Connect

func (a *app) connectView() {
	server := ui.NewSignal("")
	token := ui.NewSignal("")
	errMsg := ui.NewSignal("")
	busy := ui.NewSignal(false)
	connect := func() {
		l := Login{Server: normalizeServer(server.Peek()), Token: strings.TrimSpace(token.Peek())}
		if l.Server == "" || l.Token == "" {
			errMsg.Set("Enter the server's address and a token.")
			return
		}
		if !strings.HasPrefix(l.Server, "http://") && !strings.HasPrefix(l.Server, "https://") {
			l.Server = "https://" + l.Server
		}
		busy.Set(true)
		errMsg.Set("")
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
			defer cancel()
			err := newClient(l).Check(ctx)
			a.store.post(func() {
				busy.Set(false)
				if err != nil {
					errMsg.Set(err.Error())
					return
				}
				a.signIn(l)
			})
		}()
	}
	ui.Column().DragWindow().Style(fill, s.Align(s.Center), s.Justify(s.Center), s.Padding(24), s.Background(paper)).Children(func() {
		ui.Column().Style(s.Width(s.Fill), s.MaxWidth(400), s.Gap(16)).Children(func() {
			ui.Column().Style(s.Gap(6), s.Align(s.Center), s.MarginBottom(10)).Children(func() {
				ui.Text("lofu").Style(s.Font(serif), s.FontSize(52), s.FontWeight(s.Bold), s.TextColor(stamp), s.LetterSpacing(-0.02))
				ui.Text("Your reading list, on your own server.").Style(s.Font(serif), s.FontSize(16), muted, s.TextAlign(s.Center))
			})
			ui.Column().Style(s.Gap(6)).Children(func() {
				ui.Text("Server").Style(label)
				ui.TextInput(server).Placeholder("https://lofu.example.com").Keyboard(ui.KeyboardURL).
					Autocorrect(false).Capitalize(ui.CapitalizeNone).ReturnKey(ui.ReturnNext).Label("Server").
					Style(s.Height(40), s.FontSize(15))
			})
			ui.Column().Style(s.Gap(6)).Children(func() {
				ui.Text("Token").Style(label)
				ui.TextInput(token).Password(true).Placeholder("lofu_…").Autocorrect(false).Capitalize(ui.CapitalizeNone).
					ReturnKey(ui.ReturnGo).OnSubmit(connect).Label("Token").Style(s.Height(40), s.FontSize(15))
				ui.Text("Make one on the server with `bun run stack:token`.").Style(faint, s.FontSize(12))
			})
			ui.Show(func() bool { return errMsg.Get() != "" }, func() {
				ui.Text(errMsg).Style(s.TextColor(stamp), s.FontSize(13))
			})
			ui.PrimaryButton(func() string {
				if busy.Get() {
					return "Connecting…"
				}
				return "Connect"
			}).Disabled(busy).OnClick(connect).Label("Connect").Style(s.Height(42), s.FontSize(15), s.Width(s.Fill))
		})
	})
}

// ---------------------------------------------------------------------------
// New bookmark

func (a *app) openAdd() {
	a.addInto = parseSource(a.source.Peek())
	if a.phone {
		if p := a.router.Path(); strings.HasPrefix(p, "/list/") {
			a.addInto = parseSource(strings.TrimPrefix(p, "/list/"))
		} else {
			a.addInto = Source{Kind: "all"}
		}
	}
	a.adding.Set(true)
}

func (a *app) addDialog() {
	c := ui.Current()
	text := ui.NewSignal("")
	errMsg := ui.NewSignal("")
	busy := ui.NewSignal(false)
	found := ui.NewMemo(func() string { return extractURL(text.Get()) })
	ui.Watch(a.adding.Get, func(open, _ bool) {
		if !open {
			return
		}
		errMsg.Set("")
		busy.Set(false)
		text.Set("")
		// The form starts from a link on the clipboard: on the Mac, as iOS
		// would ask to Allow Paste first (Paste reads it there).
		if !a.phone {
			if t := c.Clipboard().Text(); extractURL(t) != "" {
				text.Set(extractURL(t))
			}
		}
	})
	save := func() {
		u := found.Peek()
		if u == "" || busy.Peek() {
			return
		}
		busy.Set(true)
		a.store.Add(u, a.addInto, func(b Bookmark, existing bool, err error) {
			busy.Set(false)
			if err != nil {
				errMsg.Set(err.Error())
				return
			}
			a.adding.Set(false)
			if existing {
				c.Toast("Already saved")
			} else {
				c.Toast("Saved")
			}
		})
	}
	a.modal(a.adding, func() string {
		if k := a.addInto.Kind; k == "collection" || k == "tag" || k == "favorites" {
			return "New Bookmark in " + a.store.Title(a.addInto)
		}
		return "New Bookmark"
	}, func() {
		ui.Column().Style(s.Gap(6)).Children(func() {
			ui.Text("Web address").Style(label)
			ui.Row().Style(rowCenter, s.Gap(8)).Children(func() {
				ui.TextInput(text).Placeholder("https://… or text with a link in it").Keyboard(ui.KeyboardURL).
					Autocorrect(false).Capitalize(ui.CapitalizeNone).ReturnKey(ui.ReturnDone).OnSubmit(save).
					Label("Web address").AutoFocus().Style(grow, s.Height(38), s.FontSize(14.5))
				ui.Button("Paste").OnClick(func() {
					if t := c.Clipboard().Text(); t != "" {
						text.Set(t)
					}
				})
			})
			ui.Text(func() string {
				u := found.Get()
				switch {
				case u == "" && strings.TrimSpace(text.Get()) != "":
					return "No web address in this text."
				case u != "" && u != strings.TrimSpace(text.Get()):
					return "Saves " + u
				}
				return ""
			}).Style(faint, s.FontSize(12), s.MaxLines(2))
		})
		ui.Show(func() bool { return errMsg.Get() != "" }, func() {
			ui.Text(errMsg).Style(s.TextColor(stamp), s.FontSize(13))
		})
	}, func() {
		ui.Button("Cancel").OnClick(func() { a.adding.Set(false) })
		ui.PrimaryButton(func() string {
			if busy.Get() {
				return "Saving…"
			}
			return "Save"
		}).Disabled(func() bool { return found.Get() == "" || busy.Get() }).OnClick(save)
	})
}

// ---------------------------------------------------------------------------
// Edit

func (a *app) editDialog() {
	open := ui.NewSignal(false)
	title := ui.NewSignal("")
	note := ui.NewSignal("")
	tags := ui.NewSignalFunc[[]string](nil, slices.Equal)
	col := ui.NewSignal("")
	fav := ui.NewSignal(false)
	ui.Watch(a.editing.Get, func(id, _ string) {
		b, ok := a.store.Get(id)
		if !ok {
			open.Set(false)
			return
		}
		title.Set(b.Title)
		n := ""
		if b.Note != nil {
			n = *b.Note
		}
		note.Set(n)
		tags.Set(slices.Clone(b.Tags))
		c := ""
		if b.CollectionID != nil {
			c = *b.CollectionID
		}
		col.Set(c)
		fav.Set(b.Favorite)
		open.Set(true)
	})
	ui.Watch(open.Get, func(o, _ bool) {
		if !o {
			a.editing.Set("")
		}
	})
	colNames := ui.NewMemoFunc(func() []string {
		out := []string{"Unsorted"}
		for _, c := range a.store.Collections() {
			out = append(out, c.Name)
		}
		return out
	}, slices.Equal)
	colName := ui.NewSignal("Unsorted")
	ui.Watch(col.Get, func(id, _ string) {
		if id == "" {
			colName.Set("Unsorted")
			return
		}
		colName.Set(a.store.CollectionName(&id))
	})
	tagNames := ui.NewMemoFunc(func() []string {
		var out []string
		for _, t := range a.store.Tags() {
			out = append(out, t.Name)
		}
		return out
	}, slices.Equal)
	save := func() {
		id := a.editing.Peek()
		b, ok := a.store.Get(id)
		if !ok {
			open.Set(false)
			return
		}
		var p Patch
		if t := strings.TrimSpace(title.Peek()); t != b.Title {
			p.Title = &t
		}
		n := strings.TrimSpace(note.Peek())
		if old := ""; b.Note != nil {
			old = *b.Note
			if n != old {
				p.Note = &n
			}
		} else if n != "" {
			p.Note = &n
		}
		var ts []string
		for _, t := range tags.Peek() {
			t = strings.ToLower(strings.TrimSpace(strings.TrimPrefix(t, "#")))
			if t != "" && !slices.Contains(ts, t) {
				ts = append(ts, t)
			}
		}
		if !slices.Equal(ts, b.Tags) {
			if ts == nil {
				ts = []string{}
			}
			p.Tags = &ts
		}
		var cid *string
		for _, c := range a.store.Collections() {
			if c.Name == colName.Peek() {
				cid = ptr(c.ID)
			}
		}
		if !ptrEq(cid, b.CollectionID) {
			p.CollectionID = &cid
			p.Trashed = ptr(false)
		}
		if fav.Peek() != b.Favorite {
			p.Favorite = ptr(fav.Peek())
		}
		a.store.Update(id, p, func(err error) { ui.Current().Toast(err.Error()) })
		open.Set(false)
	}
	a.modal(open, func() string { return "Edit Bookmark" }, func() {
		ui.Column().Style(s.Gap(6)).Children(func() {
			ui.Text("Title").Style(label)
			ui.TextInput(title).Label("Title").Style(s.Height(36))
		})
		ui.Column().Style(s.Gap(6)).Children(func() {
			ui.Text("Tags").Style(label)
			ui.TokenField(tags, tagNames).Label("Tags")
		})
		ui.Row().Style(rowCenter, s.Gap(16)).Children(func() {
			ui.Column().Style(s.Gap(6), grow).Children(func() {
				ui.Text("Collection").Style(label)
				ui.Select(colName, colNames).Label("Collection").Style(s.Width(s.Fill))
			})
			ui.Checkbox(fav, "Favorite").Style(s.MarginTop(18))
		})
		ui.Column().Style(s.Gap(6)).Children(func() {
			ui.Text("Note").Style(label)
			ui.TextArea(note).Capitalize(ui.CapitalizeSentences).Label("Note").Style(s.Height(96))
		})
	}, func() {
		ui.Button("Cancel").OnClick(func() { open.Set(false) })
		ui.PrimaryButton("Save").OnClick(save)
	})
}

// ---------------------------------------------------------------------------
// Prompt and confirm

func (a *app) promptDialog() {
	open := ui.NewSignal(false)
	name := ui.NewSignal("")
	errMsg := ui.NewSignal("")
	busy := ui.NewSignal(false)
	ui.Watch(a.prompt.Get, func(p, _ *promptState) {
		if p == nil {
			open.Set(false)
			return
		}
		name.Set(p.initial)
		errMsg.Set("")
		busy.Set(false)
		open.Set(true)
	})
	ui.Watch(open.Get, func(o, _ bool) {
		if !o {
			a.prompt.Set(nil)
		}
	})
	submit := func() {
		p := a.prompt.Peek()
		if p == nil || strings.TrimSpace(name.Peek()) == "" || busy.Peek() {
			return
		}
		busy.Set(true)
		p.submit(strings.TrimSpace(name.Peek()), func(err error) {
			busy.Set(false)
			if err != nil {
				errMsg.Set(err.Error())
				return
			}
			open.Set(false)
		})
	}
	ui.Dialog(open, func(panel ui.Element) {
		panel.Style(dialogPanel, s.Width(380)).Children(func() {
			ui.Text(func() string {
				if p := a.prompt.Get(); p != nil {
					return p.title
				}
				return ""
			}).Style(s.FontSize(16), s.FontWeight(s.Semibold))
			ui.Text(func() string {
				if p := a.prompt.Get(); p != nil {
					return p.message
				}
				return ""
			}).Style(muted, s.FontSize(13))
			ui.TextInput(name).OnSubmit(submit).ReturnKey(ui.ReturnDone).Placeholder(func() string {
				if p := a.prompt.Get(); p != nil {
					return p.placeholder
				}
				return ""
			}).Label("Name").Style(s.Height(36)).AutoFocus()
			ui.Show(func() bool { return errMsg.Get() != "" }, func() {
				ui.Text(errMsg).Style(s.TextColor(stamp), s.FontSize(13))
			})
			ui.Row().Style(rowCenter, s.Gap(8), s.Justify(s.End)).Children(func() {
				ui.Button("Cancel").OnClick(func() { open.Set(false) })
				ui.PrimaryButton(func() string {
					if p := a.prompt.Get(); p != nil {
						return p.action
					}
					return "OK"
				}).Disabled(func() bool { return strings.TrimSpace(name.Get()) == "" || busy.Get() }).OnClick(submit)
			})
		})
	})
}

func (a *app) confirmDialog() {
	open := ui.NewSignal(false)
	ui.Watch(a.confirm.Get, func(c, _ *confirmState) { open.Set(c != nil) })
	ui.Watch(open.Get, func(o, _ bool) {
		if !o {
			a.confirm.Set(nil)
		}
	})
	ui.Dialog(open, func(panel ui.Element) {
		panel.Style(dialogPanel, s.Width(380)).Children(func() {
			ui.Text(func() string {
				if c := a.confirm.Get(); c != nil {
					return c.title
				}
				return ""
			}).Style(s.FontSize(16), s.FontWeight(s.Semibold))
			ui.Text(func() string {
				if c := a.confirm.Get(); c != nil {
					return c.message
				}
				return ""
			}).Style(muted, s.FontSize(13))
			ui.Row().Style(rowCenter, s.Gap(8), s.Justify(s.End)).Children(func() {
				ui.Button("Cancel").OnClick(func() { open.Set(false) })
				ui.PrimaryButton(func() string {
					if c := a.confirm.Get(); c != nil {
						return c.action
					}
					return "OK"
				}).OnClick(func() {
					if c := a.confirm.Peek(); c != nil {
						open.Set(false)
						c.do()
					}
				})
			})
		})
	})
}

func (a *app) newCollection() {
	a.prompt.Set(&promptState{
		title: "New Collection", message: "Bookmarks saved from it go in it.", action: "Create", placeholder: "Name",
		submit: func(name string, done func(error)) {
			a.store.CreateCollection(name, func(col Collection, err error) {
				done(err)
				if err == nil {
					a.showSource(Source{Kind: "collection", ID: col.ID})
				}
			})
		},
	})
}

func (a *app) collectionMenu(m *ui.Menu, col Collection) {
	list := a.store.Collections()
	i := slices.IndexFunc(list, func(c Collection) bool { return c.ID == col.ID })
	m.Item("Rename…").Icon(menuIcon("pencil")).OnClick(func() {
		a.prompt.Set(&promptState{
			title: "Rename Collection", action: "Rename", initial: col.Name, placeholder: "Name",
			submit: func(name string, done func(error)) { a.store.RenameCollection(col.ID, name, done) },
		})
	})
	m.Item("Move Up").Disabled(i <= 0).OnClick(func() { a.store.MoveCollection(col.ID, -1) })
	m.Item("Move Down").Disabled(i < 0 || i >= len(list)-1).OnClick(func() { a.store.MoveCollection(col.ID, 1) })
	m.Separator()
	m.Item("Delete Collection…").Icon(menuIcon("trash")).Danger().OnClick(func() {
		a.confirm.Set(&confirmState{
			title:   fmt.Sprintf("Delete “%s”?", col.Name),
			message: "Its bookmarks go to Unsorted.", action: "Delete", danger: true,
			do: func() {
				a.store.DeleteCollection(col.ID, nil)
				if a.source.Peek() == "collection:"+col.ID {
					a.showSource(Source{Kind: "all"})
				}
			},
		})
	})
}

func (a *app) tagMenu(m *ui.Menu, tag string) {
	m.Item("Rename or Merge…").Icon(menuIcon("pencil")).OnClick(func() {
		a.prompt.Set(&promptState{
			title: "Rename Tag", message: "Renaming it to a tag in use merges the two.", action: "Rename",
			initial: tag, placeholder: "Tag",
			submit: func(name string, done func(error)) {
				a.store.RenameTag(tag, name, func(err error) {
					done(err)
					if err == nil && a.source.Peek() == "tag:"+tag {
						a.showSource(Source{Kind: "tag", ID: strings.ToLower(strings.TrimSpace(name))})
					}
				})
			},
		})
	})
	m.Item("Delete Tag…").Icon(menuIcon("trash")).Danger().OnClick(func() {
		a.confirm.Set(&confirmState{
			title: fmt.Sprintf("Delete #%s?", tag), message: "It's taken off every bookmark that has it.",
			action: "Delete", danger: true,
			do: func() {
				a.store.DeleteTag(tag, nil)
				if a.source.Peek() == "tag:"+tag {
					a.showSource(Source{Kind: "all"})
				}
			},
		})
	})
}

// ---------------------------------------------------------------------------
// Settings

func (a *app) settingsDialog() {
	c := ui.Current()
	skip := ui.NewSignal("")
	openInLabel := ui.NewSignal("Reader")
	labels := map[string]string{"reader": "Reader", "original": "Original page", "browser": "Browser"}
	ui.Watch(a.settingsOpen.Get, func(o, _ bool) {
		if o {
			skip.Set(a.store.Skip.Peek())
			openInLabel.Set(labels[a.openIn.Peek()])
		}
	})
	ui.Watch(openInLabel.Get, func(l, _ string) {
		for k, v := range labels {
			if v == l && a.openIn.Peek() != k {
				a.openIn.Set(k)
				a.setPref("openIn", k)
			}
		}
	})
	kept := ui.NewSignal("")
	countKept := func() {
		n, size := a.store.KeptStats()
		kept.Set(fmt.Sprintf("%s kept on this device, %s.", pluralize(n, "article", "articles"), humanBytes(size)))
	}
	ui.Watch(a.settingsOpen.Get, func(o, _ bool) {
		if o {
			countKept()
		}
	})
	section := func(title string, fn func()) {
		ui.Column().Style(s.Gap(10)).Children(func() {
			ui.Text(title).Style(s.FontSize(12), s.FontWeight(s.Semibold), s.TextColor(inkFaint), s.LetterSpacing(0.04))
			ui.Column().Style(s.Gap(10), s.Padding(14, 16), s.Radius(12), s.Background(groupFill), s.BorderWidth(1), s.BorderColor(ruleSoft)).Children(fn)
		})
	}
	line := func(k string, v func() string) {
		ui.Row().Style(rowCenter, s.Gap(12)).Children(func() {
			ui.Text(k).Style(s.FontSize(13.5), grow)
			ui.Text(v).Style(s.FontSize(13.5), muted, oneLine, s.MaxWidth(260))
		})
	}
	a.modal(a.settingsOpen, func() string { return "Settings" }, func() {
		section("CONNECTION", func() {
			line("Server", func() string { return a.login.Get().Server })
			line("Library", func() string { return pluralize(a.store.Counts().All, "bookmark", "bookmarks") })
			line("Last sync", func() string {
				t := a.store.LastSynced.Get()
				switch {
				case a.store.Syncing.Get():
					return "Syncing…"
				case a.store.SyncError.Get() != "":
					return a.store.SyncError.Get()
				case t.IsZero():
					return "Never"
				}
				return timeAgo(t, c.Now())
			})
			line("Waiting to send", func() string { return pluralize(a.store.Pending.Get(), "change", "changes") })
			ui.Row().Style(rowCenter, s.Gap(8)).Children(func() {
				ui.Button("Sync Now").OnClick(a.store.Sync).Disabled(a.store.Syncing)
				ui.Spacer()
				ui.Button("Sign Out…").OnClick(func() {
					n := a.store.Pending.Peek()
					msg := "lofu forgets the server, the token and everything kept for them on this device."
					if n > 0 {
						msg = fmt.Sprintf("%s haven't reached the server and will be lost. %s", pluralize(n, "change", "changes"), msg)
					}
					a.settingsOpen.Set(false)
					a.confirm.Set(&confirmState{title: "Sign out?", message: msg, action: "Sign Out", danger: true, do: a.signOut})
				})
			})
		})
		section("READING", func() {
			ui.Row().Style(rowCenter, s.Gap(12)).Children(func() {
				ui.Text("Open bookmarks in").Style(s.FontSize(13.5), grow)
				ui.Select(openInLabel, []string{"Reader", "Original page", "Browser"}).Label("Open bookmarks in")
			})
			ui.Column().Style(s.Gap(6)).Children(func() {
				ui.Text("Open as web pages").Style(s.FontSize(13.5))
				ui.Text("Sites lofu shows as the page itself, without reading them. One a line; every device shares the list.").Style(faint, s.FontSize(12))
				ui.TextArea(skip).Autocorrect(false).Capitalize(ui.CapitalizeNone).Label("Open as web pages").Style(s.Height(72), s.FontSize(13))
				ui.Row().Style(s.Justify(s.End)).Children(func() {
					ui.Button("Save List").Disabled(func() bool { return skip.Get() == a.store.Skip.Get() }).OnClick(func() {
						var ds []string
						for _, d := range strings.Fields(strings.ReplaceAll(skip.Peek(), ",", " ")) {
							ds = append(ds, strings.ToLower(strings.TrimPrefix(d, "www.")))
						}
						a.store.SetSkip(ds, func(err error) {
							if err != nil {
								c.Toast(err.Error())
							} else {
								c.Toast("Saved")
							}
						})
					})
				})
			})
		})
		section("OFFLINE READING", func() {
			ui.Text(kept).Style(s.FontSize(13.5))
			ui.Row().Style(rowCenter, s.Gap(8)).Children(func() {
				ui.Text("Every article opened is kept, with its pictures, to read without a connection.").Style(faint, s.FontSize(12), grow)
				ui.Button("Remove").OnClick(func() {
					a.store.RemoveKept()
					countKept()
				})
			})
		})
		ui.Text("lofu "+appVersion()+" · MyGo "+mygoVersion).Style(faint, s.FontSize(12), s.AlignSelf(s.Center))
	}, func() {
		ui.PrimaryButton("Done").OnClick(func() { a.settingsOpen.Set(false) })
	})
}

const mygoVersion = "v1.0.0-beta.6"

func appVersion() string {
	if v := mygo.App.Version(); v != "" {
		return v
	}
	return "dev"
}

// ---------------------------------------------------------------------------
// Phones: a bookmark's actions, and where to move it.

func (a *app) phoneSheets() {
	actionsOpen := ui.NewSignal(false)
	moveOpen := ui.NewSignal(false)
	ui.Watch(a.actionsFor.Get, func(id, _ string) { actionsOpen.Set(id != "") })
	ui.Watch(actionsOpen.Get, func(o, _ bool) {
		if !o {
			a.actionsFor.Set("")
		}
	})
	ui.Watch(a.moving.Get, func(id, _ string) { moveOpen.Set(id != "") })
	ui.Watch(moveOpen.Get, func(o, _ bool) {
		if !o {
			a.moving.Set("")
		}
	})
	rowStyle := s.Of(rowCenter, s.Gap(14), s.Padding(13, 18), s.Pressed(s.Background(selected)))
	actionRow := func(iconName, text string, danger bool, fn func()) {
		ui.Row().Role(ui.RoleButton).Label(text).OnClick(func() {
			actionsOpen.Set(false)
			fn()
		}).Style(rowStyle).Children(func() {
			col := ink
			if danger {
				col = stamp
			}
			ui.Icon(icon(iconName)).Style(s.Width(20), s.Height(20), s.TextColor(col))
			ui.Text(text).Style(s.FontSize(16), s.TextColor(col))
		})
	}
	mobile.Sheet(actionsOpen, mobile.SheetOptions{Detents: []float32{0.62, 0.92}, Background: paper, Label: "Bookmark"}, func() {
		ui.DynamicOn(a.actionsFor.Get, func(id string) {
			b, ok := a.store.Get(id)
			if !ok {
				return
			}
			ui.ScrollView().Style(fill).Children(func() {
				ui.Column().Style(s.Padding(4, 0, 40, 0)).Children(func() {
					ui.Text(displayTitle(&b)).Style(s.Font(serif), s.FontSize(18), s.FontWeight(s.Semibold), s.MaxLines(2), s.Padding(4, 18, 2, 18))
					ui.Text(site(&b)).Style(faint, s.FontSize(13), s.Padding(0, 18, 10, 18))
					ui.Divider()
					if !a.store.Skipped(&b) {
						actionRow("book", "Open in Reader", false, func() { a.open(b, "reader") })
					}
					actionRow("globe", "Open Original", false, func() { a.open(b, "original") })
					actionRow("compass", "Open in Browser", false, func() { a.open(b, "browser") })
					actionRow("share", "Share…", false, func() { a.share(b) })
					actionRow("link", "Copy Link", false, func() {
						ui.Current().WriteClipboard(b.URL)
						ui.Current().Toast("Link copied")
					})
					ui.Divider()
					if b.Trashed {
						actionRow("restore", "Put Back", false, func() { a.store.Restore(b.ID) })
						actionRow("trash", "Delete Forever…", true, func() { a.deleteForever(b) })
						return
					}
					fav := "Favorite"
					if b.Favorite {
						fav = "Unfavorite"
					}
					actionRow("star", fav, false, func() { a.store.SetFavorite(b.ID, !b.Favorite) })
					actionRow("pencil", "Edit…", false, func() { a.editing.Set(b.ID) })
					actionRow("folder", "Move to…", false, func() { a.moving.Set(b.ID) })
					if b.ContentStatus != "ok" && !a.store.Skipped(&b) {
						actionRow("refresh", "Try Reading It Again", false, func() { a.store.Refetch(b.ID) })
					}
					actionRow("trash", "Move to Trash", true, func() {
						a.store.Trash(b.ID)
						ui.Current().ToastAction("Moved to the Trash", "Undo", func() { a.store.Restore(b.ID) })
					})
				})
			})
		})
	})
	mobile.Sheet(moveOpen, mobile.SheetOptions{Detents: []float32{0.6, 0.92}, Background: paper, Label: "Move to"}, func() {
		ui.DynamicOn(a.moving.Get, func(id string) {
			b, ok := a.store.Get(id)
			if !ok {
				return
			}
			pick := func(col *string) {
				moveOpen.Set(false)
				a.store.Move(id, col)
			}
			ui.Column().Style(fill).Children(func() {
				ui.Text("Move to").Style(sheetTitle, s.Padding(4, 18, 10, 18))
				ui.ScrollView().Style(s.Width(s.Fill), s.Grow(1)).Children(func() {
					ui.Column().Style(s.PaddingBottom(40)).Children(func() {
						opt := func(name string, col *string) {
							ui.Row().Role(ui.RoleButton).Label(name).OnClick(func() { pick(col) }).Style(rowStyle).Children(func() {
								ui.Icon(icon(map[bool]string{true: "inbox", false: "folder"}[col == nil])).Style(s.Width(20), s.Height(20), muted)
								ui.Text(name).Style(s.FontSize(16), grow)
								if ptrEq(col, b.CollectionID) {
									ui.Icon(icon("check")).Style(s.Width(18), s.Height(18), s.TextColor(stamp))
								}
							})
						}
						opt("Unsorted", nil)
						for _, c := range a.store.Collections() {
							opt(c.Name, ptr(c.ID))
						}
						ui.Row().Role(ui.RoleButton).Label("New Collection…").OnClick(func() {
							moveOpen.Set(false)
							a.prompt.Set(&promptState{title: "New Collection", action: "Create", placeholder: "Name",
								submit: func(name string, done func(error)) {
									a.store.CreateCollection(name, func(col Collection, err error) {
										done(err)
										if err == nil {
											a.store.Move(id, ptr(col.ID))
										}
									})
								}})
						}).Style(rowStyle).Children(func() {
							ui.Icon(icon("plus")).Style(s.Width(20), s.Height(20), s.TextColor(stamp))
							ui.Text("New Collection…").Style(s.FontSize(16), s.TextColor(stamp))
						})
					})
				})
			})
		})
	})
}
