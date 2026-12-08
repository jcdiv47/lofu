package main

import (
	"testing"

	"github.com/egoist/mygo/ui/richtext"
)

// Highlights are found in textRunes and drawn at the same offsets in the
// editor's text: pictures, tables and lists must not shift them.
func TestTextRunesMatchEditorOffsets(t *testing.T) {
	text := richtext.ParseMarkdown("# Title\n\nmeta\n\n![a cat](https://x/cat.png)\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n- one\n- two passage here\n")
	runes := textRunes(text)
	if len(runes) != text.Len() {
		t.Fatalf("textRunes has %d runes, the text %d", len(runes), text.Len())
	}
	starts := paragraphStarts(text)
	if len(starts) < 3 || string(runes[starts[1]:starts[1]+4]) != "meta" {
		t.Fatalf("paragraph starts %v: %q", starts, string(runes))
	}
	s, e, ok := findQuote(runes, TextQuote{Quote: "passage"})
	if !ok {
		t.Fatal("passage not found")
	}
	got := ""
	for _, run := range text.Slice(s, e).Runs(0, e-s) {
		got += run.Text
	}
	if got != "passage" {
		t.Fatalf("the editor's text at the quote's offsets is %q", got)
	}
}
