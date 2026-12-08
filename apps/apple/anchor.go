package main

import (
	"strings"
	"unicode"
)

// Highlight anchoring with W3C TextQuoteSelectors (the quote plus a little
// context on each side) instead of offsets, ported from
// packages/shared/src/anchor.ts. Offsets here count runes, as richtext's do.

// TextQuote selects a passage by its text.
type TextQuote struct {
	Quote  string `json:"quote"`
	Prefix string `json:"prefix"`
	Suffix string `json:"suffix"`
}

// contextChars is the context kept on each side of a quote.
const contextChars = 32

// normalize collapses every run of whitespace to one space (and trims),
// mapping each rune of the result to its index in s.
func normalize(s []rune) ([]rune, []int) {
	out := make([]rune, 0, len(s))
	m := make([]int, 0, len(s))
	pending := -1
	for i, c := range s {
		if unicode.IsSpace(c) {
			if pending < 0 && len(out) > 0 {
				pending = i
			}
			continue
		}
		if pending >= 0 {
			out = append(out, ' ')
			m = append(m, pending)
			pending = -1
		}
		out = append(out, c)
		m = append(m, i)
	}
	return out, m
}

func collapse(s []rune) string {
	n, _ := normalize(s)
	return string(n)
}

// quoteAt is the selector for text[start:end].
func quoteAt(text []rune, start, end int) TextQuote {
	pre := collapse(text[max(0, start-contextChars*2):start])
	suf := collapse(text[end:min(len(text), end+contextChars*2)])
	pr := []rune(pre)
	if len(pr) > contextChars {
		pr = pr[len(pr)-contextChars:]
	}
	sr := []rune(suf)
	if len(sr) > contextChars {
		sr = sr[:contextChars]
	}
	return TextQuote{Quote: collapse(text[start:end]), Prefix: string(pr), Suffix: string(sr)}
}

func commonSuffix(a, b []rune) int {
	n := 0
	for n < len(a) && n < len(b) && a[len(a)-1-n] == b[len(b)-1-n] {
		n++
	}
	return n
}

func commonPrefix(a, b []rune) int {
	n := 0
	for n < len(a) && n < len(b) && a[n] == b[n] {
		n++
	}
	return n
}

func indexRunes(s, sub []rune, from int) int {
	for i := from; i+len(sub) <= len(s); i++ {
		ok := true
		for j := range sub {
			if s[i+j] != sub[j] {
				ok = false
				break
			}
		}
		if ok {
			return i
		}
	}
	return -1
}

// findQuote finds q in text: the [start, end) rune range, or ok false when
// the quoted words are no longer there. Among several, the one whose
// surroundings best match the context wins; without context, the first.
func findQuote(text []rune, q TextQuote) (start, end int, ok bool) {
	quote := []rune(collapse([]rune(q.Quote)))
	if len(quote) == 0 {
		return 0, 0, false
	}
	norm, m := normalize(text)
	prefix := []rune(strings.TrimRight(collapse([]rune(q.Prefix)), " "))
	suffix := []rune(strings.TrimLeft(collapse([]rune(q.Suffix)), " "))
	best, bestScore := -1, -1
	for at := indexRunes(norm, quote, 0); at >= 0; at = indexRunes(norm, quote, at+1) {
		before := []rune(strings.TrimRight(string(norm[max(0, at-len(prefix)-1):at]), " "))
		after := []rune(strings.TrimLeft(string(norm[at+len(quote):min(len(norm), at+len(quote)+len(suffix)+1)]), " "))
		score := commonSuffix(before, prefix) + commonPrefix(after, suffix)
		if score > bestScore {
			best, bestScore = at, score
			if score == len(prefix)+len(suffix) {
				break
			}
		}
	}
	if best < 0 {
		return 0, 0, false
	}
	return m[best], m[best+len(quote)-1] + 1, true
}
