package main

import (
	"fmt"
	"html"
	"net/url"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"
)

// readingTime is the time to read at ~230 words a minute (CJK counts as
// characters, which the server counts as words): "9 min", "1 hr 20 min".
func readingTime(words int) string {
	if words <= 0 {
		return ""
	}
	m := max(1, int(float64(words)/230+0.5))
	if m < 60 {
		return fmt.Sprintf("%d min", m)
	}
	h, r := m/60, m%60
	if h >= 10 {
		return fmt.Sprintf("%d hr", int(float64(m)/60+0.5))
	}
	if r > 0 {
		return fmt.Sprintf("%d hr %d min", h, r)
	}
	return fmt.Sprintf("%d hr", h)
}

func parseTime(iso string) time.Time {
	t, err := time.Parse(time.RFC3339Nano, iso)
	if err != nil {
		return time.Time{}
	}
	return t.Local()
}

// shortDate is "3:43 PM" today, "Nov 4" this year, "Nov 4, 2024" before.
func shortDate(d, now time.Time) string {
	if d.IsZero() {
		return ""
	}
	if d.Year() == now.Year() && d.YearDay() == now.YearDay() {
		return d.Format("3:04 PM")
	}
	if d.Year() == now.Year() {
		return d.Format("Jan 2")
	}
	return d.Format("Jan 2, 2006")
}

// timeAgo is "just now", "12 min ago", "22 h ago" within a day, then the date.
func timeAgo(d, now time.Time) string {
	if d.IsZero() {
		return ""
	}
	m := int(now.Sub(d).Minutes())
	switch {
	case m < 1:
		return "just now"
	case m < 60:
		return fmt.Sprintf("%d min ago", m)
	case m < 24*60:
		return fmt.Sprintf("%d h ago", m/60)
	}
	return shortDate(d, now)
}

var (
	tagRe    = regexp.MustCompile(`<[^>]*>`)
	mdMarkRe = regexp.MustCompile("[*_`#>]+|!?\\[([^\\]]*)\\]\\([^)]*\\)")
	spacesRe = regexp.MustCompile(`\s+`)
)

// plainExcerpt is an excerpt as one line of plain text: no HTML, Markdown
// marks or runs of spaces.
func plainExcerpt(s *string) string {
	if s == nil {
		return ""
	}
	t := tagRe.ReplaceAllString(*s, " ")
	t = mdMarkRe.ReplaceAllStringFunc(t, func(m string) string {
		if sub := mdMarkRe.FindStringSubmatch(m); len(sub) > 1 && sub[1] != "" {
			return sub[1]
		}
		return " "
	})
	t = html.UnescapeString(t)
	return strings.TrimSpace(spacesRe.ReplaceAllString(t, " "))
}

// truncate cuts s to n runes with an ellipsis.
func truncate(s string, n int) string {
	if utf8.RuneCountInString(s) <= n {
		return s
	}
	r := []rune(s)
	return strings.TrimSpace(string(r[:n])) + "…"
}

func hostOf(u string) string {
	p, err := url.Parse(u)
	if err != nil {
		return ""
	}
	return strings.TrimPrefix(p.Hostname(), "www.")
}

// displayTitle is a bookmark's title, or its address while the server
// hasn't read the page.
func displayTitle(b *Bookmark) string {
	if t := strings.TrimSpace(b.Title); t != "" {
		return t
	}
	return strings.TrimPrefix(strings.TrimPrefix(b.URL, "https://"), "http://")
}

func site(b *Bookmark) string {
	if b.Domain != "" {
		return strings.TrimPrefix(b.Domain, "www.")
	}
	return hostOf(b.URL)
}

var typeTitles = map[string]string{
	"article":  "Articles",
	"video":    "Videos",
	"image":    "Images",
	"audio":    "Audio",
	"document": "Documents",
	"link":     "Links",
}

var typeOrder = []string{"article", "video", "image", "audio", "document", "link"}

// snippetRuns splits a search snippet with <mark> around hits into runs.
func snippetRuns(s string) (runs []string, marked []bool) {
	for s != "" {
		i := strings.Index(s, "<mark>")
		if i < 0 {
			runs, marked = append(runs, html.UnescapeString(tagRe.ReplaceAllString(s, ""))), append(marked, false)
			break
		}
		if i > 0 {
			runs, marked = append(runs, html.UnescapeString(tagRe.ReplaceAllString(s[:i], ""))), append(marked, false)
		}
		s = s[i+len("<mark>"):]
		j := strings.Index(s, "</mark>")
		if j < 0 {
			j = len(s)
		}
		runs, marked = append(runs, html.UnescapeString(tagRe.ReplaceAllString(s[:j], ""))), append(marked, true)
		s = strings.TrimPrefix(s[j:], "</mark>")
	}
	return
}
