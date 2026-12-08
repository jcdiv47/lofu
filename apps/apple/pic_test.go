package main

import (
	"bytes"
	"image"
	"image/png"

	"github.com/egoist/mygo/ui"
	"testing"

	"github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui/richtext"
)

func TestAttachmentSurvivesEdits(t *testing.T) {
	text := richtext.ParseMarkdown("hello\n\n![](https://x/a.png)\n\nbye\n")
	at := -1
	var att *richtext.Attachment
	for i, run := range text.Runs(0, text.Len()) {
		if run.Attributes.Attachment != nil {
			at, att = i, run.Attributes.Attachment
		}
	}
	doc := richtext.NewDocument(richtext.NewText(""))
	doc.SetText(text)
	doc.Edit(func(e *richtext.Edit) {
		e.Format(0, doc.Text().Len(), func(a *richtext.Attributes) { a.Background = style.Color{} })
	})
	if doc.Text().AttributesAt(at).Attachment != att {
		t.Fatal("formatting the text lost the picture's attachment")
	}
}

func TestSetPictureEdit(t *testing.T) {
	text := richtext.ParseMarkdown("hello\n\n![](https://x/a.png)\n\nbye\n")
	doc := richtext.NewDocument(text)
	at := 6
	att := doc.Text().AttributesAt(at).Attachment
	var buf bytes.Buffer
	_ = png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 4, 3)))
	img, err := ui.DecodeBitmapScaled(buf.Bytes(), 1600)
	if err != nil {
		t.Fatal(err)
	}
	next := *att
	next.Image = img
	setAttachment(doc, at, &next)
	got := doc.Text().AttributesAt(at).Attachment
	if got == nil || got.Image == nil || doc.Text().Len() != text.Len() {
		t.Fatalf("the picture isn't in the text: %+v", got)
	}
}
