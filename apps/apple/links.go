package main

import (
	"net/url"
	"regexp"
	"strings"
)

// Finding the page a shared or pasted link means, ported from
// packages/shared/src/links.ts: the link inside share text
// ("【Title】 http://xhslink.com/a/xyz 复制本条信息…"), or a bare
// www.example.com/….

const stop = `\s<>"'` + "`" + `\x{3000}-\x{303f}\x{ff01}-\x{ff0f}\x{ff1a}-\x{ff20}\x{ff3b}-\x{ff40}\x{ff5b}-\x{ff65}\x{2018}-\x{201f}\x{4e00}-\x{9fff}`

var (
	withScheme = regexp.MustCompile(`(?i)https?://[^` + stop + `]+`)
	bareLink   = regexp.MustCompile(`(?i)(?:^|[` + stop + `(])((?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:/[^` + stop + `]*)?)`)
	hasSpace   = regexp.MustCompile(`\s`)
	tldEnd     = regexp.MustCompile(`(?i)\.[a-z]{2,}$`)
)

// trimTail drops the punctuation a sentence puts after a link, keeping
// balanced brackets.
func trimTail(u string) string {
	for u != "" {
		last := u[len(u)-1]
		switch {
		case strings.ContainsRune(`.,;:!?'"*`, rune(last)):
			u = u[:len(u)-1]
		case last == ')' && strings.Count(u, "(") < strings.Count(u, ")"):
			u = u[:len(u)-1]
		case last == ']' && strings.Count(u, "[") < strings.Count(u, "]"):
			u = u[:len(u)-1]
		default:
			return u
		}
	}
	return u
}

func isHTTP(s string) bool {
	u, err := url.Parse(s)
	if err != nil {
		return false
	}
	return (u.Scheme == "http" || u.Scheme == "https") && strings.Contains(u.Hostname(), ".")
}

// extractURL returns the first web link in text, or "". Links without a
// scheme count when they start with www., have a path, or are the whole
// text, so a sentence mentioning "e.g." or "Node.js" doesn't become one.
func extractURL(text string) string {
	t := strings.TrimSpace(text)
	if t == "" {
		return ""
	}
	if !hasSpace.MatchString(t) && (strings.HasPrefix(strings.ToLower(t), "http://") || strings.HasPrefix(strings.ToLower(t), "https://")) && isHTTP(t) {
		return t
	}
	if m := withScheme.FindString(t); m != "" {
		if u := trimTail(m); isHTTP(u) {
			return u
		}
	}
	if m := bareLink.FindStringSubmatch(t); m != nil && m[1] != "" {
		raw := trimTail(m[1])
		host := strings.FieldsFunc(raw, func(r rune) bool { return r == '/' || r == ':' })
		h := ""
		if len(host) > 0 {
			h = host[0]
		}
		plausible := raw == t || strings.Contains(raw, "/") || strings.HasPrefix(strings.ToLower(h), "www.")
		if plausible && tldEnd.MatchString(h) && isHTTP("https://"+raw) {
			return "https://" + raw
		}
	}
	return ""
}
