package main

import (
	"embed"
	"log"
	"strings"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/plugins/glass"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

// The app's look: paper and ink, with a red stamp for the accent, as
// nsh.json's theme had it.

//go:embed assets/icons/*.svg assets/fonts/*.ttf
var assets embed.FS

const serif = "Source Serif 4"

var (
	paper     = s.LightDark(s.Hex("#f3ece0"), s.Hex("#1b1915"))
	paperDeep = s.LightDark(s.Hex("#e9e0d0"), s.Hex("#24211c"))
	sidebarBg = s.LightDark(s.Hex("#ebe3d5"), s.Hex("#161411"))
	card      = s.LightDark(s.Hex("#fbf8f2"), s.Hex("#24211c"))
	cardHover = s.LightDark(s.Hex("#fffdf9"), s.Hex("#2a2620"))
	field     = s.LightDark(s.Hex("#e4dbca"), s.Hex("#2a2620"))
	selected  = s.LightDark(s.Hex("#ddd2bf"), s.Hex("#332e27"))
	ink       = s.LightDark(s.Hex("#1f1b16"), s.Hex("#ece4d6"))
	inkSoft   = s.LightDark(s.Hex("#5d554a"), s.Hex("#b3a998"))
	inkFaint  = s.LightDark(s.Hex("#968c7d"), s.Hex("#7d7567"))
	rule      = s.LightDark(s.Hex("#d8cdbb"), s.Hex("#39332b"))
	ruleSoft  = s.LightDark(s.Hex("#e3dacb"), s.Hex("#2e2a24"))
	stamp     = s.LightDark(s.Hex("#c2412d"), s.Hex("#f0694f"))
	stampSoft = s.LightDark(s.RGBA(0xc2, 0x41, 0x2d, 0.12), s.RGBA(0xf0, 0x69, 0x4f, 0.14))
	tagGreen  = s.LightDark(s.Hex("#3d7262"), s.Hex("#82b8a6"))
	tagSoft   = s.LightDark(s.RGBA(0x3d, 0x72, 0x62, 0.12), s.RGBA(0x82, 0xb8, 0xa6, 0.14))
	favorite  = s.LightDark(s.Hex("#d4952a"), s.Hex("#e8b04a"))
	highlight = s.LightDark(s.Hex("#f2d37a"), s.Hex("#6e5a24"))
	okGreen   = s.Hex("#6f9b6a")
	groupFill = s.LightDark(s.RGBA(255, 255, 255, 0.65), s.RGBA(255, 255, 255, 0.07))
)

func lofuTheme(dark bool) *ui.Theme {
	var t *ui.Theme
	pick := func(light, darkHex string) s.Color {
		if dark {
			return s.Hex(darkHex)
		}
		return s.Hex(light)
	}
	if dark {
		t = ui.DarkTheme()
	} else {
		t = ui.LightTheme()
	}
	t.Background = pick("#f3ece0", "#1b1915")
	t.Surface = pick("#fbf8f2", "#2a2620")
	t.SurfaceHover = pick("#fffdf9", "#332e27")
	t.SurfacePressed = pick("#ddd2bf", "#39332b")
	t.Border = pick("#d8cdbb", "#39332b")
	t.Text = pick("#1f1b16", "#ece4d6")
	t.TextMuted = pick("#5d554a", "#b3a998")
	t.Accent = pick("#c2412d", "#f0694f")
	t.AccentHover = pick("#b23a27", "#f37c64")
	t.AccentPressed = pick("#a03322", "#e35b42")
	t.AccentText = s.Hex("#ffffff")
	t.Selection = pick("#f2d37a99", "#6e5a2499")
	t.Focus = pick("#c2412d80", "#f0694f80")
	t.InactiveAccent = pick("#968c7d", "#7d7567")
	return t
}

func registerFonts() {
	for _, f := range []string{"Regular", "It", "Semibold", "Bold"} {
		data, err := assets.ReadFile("assets/fonts/SourceSerif4-" + f + ".ttf")
		if err != nil {
			log.Print(err)
			continue
		}
		if err := ui.RegisterFont(data, serif); err != nil {
			log.Print(err)
		}
	}
}

var iconCache = map[string]*ui.SVG{}

// icon is one of the app's icons (assets/icons, from the nsh app).
func icon(name string) *ui.SVG {
	if i, ok := iconCache[name]; ok {
		return i
	}
	data, err := assets.ReadFile("assets/icons/" + name + ".svg")
	if err != nil {
		log.Printf("icon %s: %v", name, err)
		data = []byte(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"></svg>`)
	}
	i := ui.MustParseSVG(data)
	iconCache[name] = i
	return i
}

func typeIcon(t string) string {
	switch t {
	case "article":
		return "article"
	case "video":
		return "video"
	case "image":
		return "image"
	case "audio":
		return "audio"
	case "document":
		return "document"
	}
	return "link"
}

// Styles shared by the views.
var (
	fill      = s.Of(s.Width(s.Fill), s.Height(s.Fill))
	grow      = s.Of(s.Grow(1), s.Shrink(1), s.MinWidth(0))
	rowCenter = s.Of(s.Direction(s.Horizontal), s.Align(s.Center))
	muted     = s.Of(s.TextColor(inkSoft))
	faint     = s.Of(s.TextColor(inkFaint))
	small     = s.Of(s.FontSize(12))
	serifBody = s.Of(s.Font(serif))
	oneLine   = s.Of(s.NoWrap(true), s.Ellipsis("…"))
)

// iconButton is a round button showing an icon, named for assistive
// technology and its tooltip.
func iconButton(name, label string, onClick func()) ui.Element {
	return ui.Box().Role(ui.RoleButton).Focusable().Label(label).Tooltip(label).OnClick(onClick).
		Style(s.Width(34), s.Height(34), s.Radius(17), s.Align(s.Center), s.Justify(s.Center),
			s.TextColor(ink), s.Cursor(s.CursorPointer), s.NoShrink(true),
			s.Hover(s.Background(s.RGBA(127, 110, 90, 0.12))), s.Pressed(s.Background(s.RGBA(127, 110, 90, 0.22)))).
		Children(func() {
			ui.Icon(icon(name)).Style(s.Width(19), s.Height(19))
		})
}

// glassButton is a round button on Liquid Glass, as the phone's bars have
// them.
func glassButton(name, label string, onClick func()) ui.Element {
	return ui.Box().Role(ui.RoleButton).Focusable().Label(label).OnClick(onClick).
		Material(glass.Glass{Interactive: true}).
		Style(s.Width(44), s.Height(44), s.Radius(22), s.Align(s.Center), s.Justify(s.Center),
			s.TextColor(ink), s.NoShrink(true)).
		Children(func() {
			ui.Icon(icon(name)).Style(s.Width(21), s.Height(21))
		})
}

// glassCapsule is a row of buttons on one pane of glass.
func glassCapsule(fn func()) ui.Element {
	return ui.Row().Material(glass.Glass{Interactive: true}).
		Style(s.Height(44), s.Radius(22), s.Padding(0, 4), s.Gap(0), s.Align(s.Center), s.NoShrink(true), s.TextColor(ink)).
		Children(fn)
}

// capsuleIcon is a button inside a glassCapsule.
func capsuleIcon(name, label string, onClick func()) ui.Element {
	return ui.Box().Role(ui.RoleButton).Focusable().Label(label).OnClick(onClick).
		Style(s.Width(40), s.Height(44), s.Align(s.Center), s.Justify(s.Center), s.Radius(20)).
		Children(func() {
			ui.Icon(icon(name)).Style(s.Width(21), s.Height(21))
		})
}

// chip is a small pill, as a tag.
func chip(text string, fg, bg s.Color) ui.Element {
	return ui.Text(text).Style(s.FontSize(11.5), s.FontWeight(s.Medium), s.TextColor(fg), s.Background(bg),
		s.Padding(2, 7), s.Radius(6), s.NoWrap(true), s.NoShrink(true))
}

func pluralize(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return itoa(n) + " " + many
}

func itoa(n int) string {
	neg := n < 0
	if neg {
		n = -n
	}
	var b [20]byte
	i := len(b)
	for {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
		if n == 0 {
			break
		}
	}
	if neg {
		i--
		b[i] = '-'
	}
	out := string(b[i:])
	// Thousands, as the library's counts read: 1,204.
	if len(out) > 3 && !neg {
		var sb strings.Builder
		pre := len(out) % 3
		if pre > 0 {
			sb.WriteString(out[:pre])
		}
		for j := pre; j < len(out); j += 3 {
			if sb.Len() > 0 {
				sb.WriteByte(',')
			}
			sb.WriteString(out[j : j+3])
		}
		return sb.String()
	}
	return out
}

var menuIcons = map[string]ui.MenuIcon{}

// menuIcon is one of the app's icons for a menu item, drawn as a template
// in the menu's text color.
func menuIcon(name string) ui.MenuIcon {
	if i, ok := menuIcons[name]; ok {
		return i
	}
	i, err := mygo.NewMenuIconSVG(icon(name), true)
	if err != nil {
		menuIcons[name] = nil
		return nil
	}
	menuIcons[name] = i
	return i
}
