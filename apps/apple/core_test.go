package main

import (
	"testing"
	"time"
)

func TestFindQuote(t *testing.T) {
	text := []rune("The cat sat.  The cat\nran away. 猫が走った。")
	s, e, ok := findQuote(text, TextQuote{Quote: "The cat", Prefix: "sat. ", Suffix: "ran"})
	if !ok || string(text[s:e]) != "The cat" || s != 14 {
		t.Fatalf("second occurrence: %d %d %v", s, e, ok)
	}
	s, e, ok = findQuote(text, TextQuote{Quote: "cat ran"})
	if !ok || string(text[s:e]) != "cat\nran" {
		t.Fatalf("whitespace: %q", string(text[s:e]))
	}
	if _, _, ok := findQuote(text, TextQuote{Quote: "dog"}); ok {
		t.Fatal("found a missing quote")
	}
	s, e, ok = findQuote(text, TextQuote{Quote: "走った"})
	if !ok || string(text[s:e]) != "走った" {
		t.Fatal("CJK")
	}
	q := quoteAt(text, 14, 21)
	if q.Quote != "The cat" || q.Prefix != "The cat sat." || q.Suffix != "ran away. 猫が走った。" {
		t.Fatalf("quoteAt: %+v", q)
	}
}

func TestExtractURL(t *testing.T) {
	cases := map[string]string{
		"https://example.com/a": "https://example.com/a",
		"【标题】 http://xhslink.com/a/xyz 复制本条信息": "http://xhslink.com/a/xyz",
		"see www.example.com.":                      "https://www.example.com",
		"Node.js is nice":                           "",
		"example.com/path, ok":                      "https://example.com/path",
		"(https://en.wikipedia.org/wiki/Go_(lang))": "https://en.wikipedia.org/wiki/Go_(lang)",
		"": "",
	}
	for in, want := range cases {
		if got := extractURL(in); got != want {
			t.Errorf("extractURL(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestReadingTime(t *testing.T) {
	for words, want := range map[int]string{0: "", 100: "1 min", 2300: "10 min", 230 * 80: "1 hr 20 min", 230 * 600: "10 hr"} {
		if got := readingTime(words); got != want {
			t.Errorf("readingTime(%d) = %q, want %q", words, got, want)
		}
	}
	now := time.Date(2026, 12, 8, 15, 0, 0, 0, time.Local)
	if got := shortDate(time.Date(2026, 11, 4, 9, 0, 0, 0, time.Local), now); got != "Nov 4" {
		t.Errorf("shortDate this year: %q", got)
	}
	if got := shortDate(time.Date(2024, 11, 4, 9, 0, 0, 0, time.Local), now); got != "Nov 4, 2024" {
		t.Errorf("shortDate other year: %q", got)
	}
}
