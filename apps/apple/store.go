package main

import (
	"cmp"
	"context"
	"crypto/rand"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/egoist/mygo/ui"
)

// Store is a local mirror of the library, kept current with /v1/sync
// (every write on the server bumps seq, deletions arrive as tombstones), as
// lib/store.ts keeps it: lists, counts and filters are computed here, so
// switching sources is instant and works offline. Its fields belong to the
// main thread; network calls run on goroutines that post back to it.
type Store struct {
	// post runs a function on the main thread and draws what it changed:
	// Window.Update, as Context.Post changes signals without waking the
	// window for a frame (mygo v1.0.0-beta.6).
	post func(func())
	dir  string

	client *Client

	byID    map[string]Bookmark
	cols    map[string]Collection
	hlOwner map[string]string
	hlCount map[string]int
	cursor  int64
	gen     string
	outbox  []Op
	// sentHighlights maps a highlight made offline to the server's id.
	sentHighlights map[string]string
	refused        map[string]bool

	rev        *ui.Signal[int]
	Syncing    *ui.Signal[bool]
	Offline    *ui.Signal[bool]
	SyncError  *ui.Signal[string]
	LastSynced *ui.Signal[time.Time]
	Loaded     *ui.Signal[bool]
	Pending    *ui.Signal[int]
	Skip       *ui.Signal[string] // the sites opened as web pages, one per line

	syncMu    sync.Mutex
	syncing   bool
	flushing  bool
	persistAt *time.Timer

	cache struct {
		rev       int
		bookmarks []Bookmark
		counts    Counts
		tags      []TagCount
		cols      []Collection
	}
}

// Op is a change waiting for the server.
type Op struct {
	Kind       string      `json:"kind"` // create, patch, delete, addHighlight, removeHighlight
	ID         string      `json:"id,omitempty"`
	Create     *createBody `json:"create,omitempty"`
	Patch      *Patch      `json:"patch,omitempty"`
	BookmarkID string      `json:"bookmarkId,omitempty"`
	LocalID    string      `json:"localId,omitempty"`
	Quote      *TextQuote  `json:"quote,omitempty"`
}

func newStore(post func(func()), dir string) *Store {
	s := &Store{
		post: post, dir: dir,
		byID: map[string]Bookmark{}, cols: map[string]Collection{},
		hlOwner: map[string]string{}, hlCount: map[string]int{},
		sentHighlights: map[string]string{}, refused: map[string]bool{},
		rev: ui.NewSignal(0), Syncing: ui.NewSignal(false), Offline: ui.NewSignal(false),
		SyncError: ui.NewSignal(""), LastSynced: ui.NewSignal(time.Time{}), Loaded: ui.NewSignal(false),
		Pending: ui.NewSignal(0), Skip: ui.NewSignal(""),
	}
	s.cache.rev = -1
	return s
}

func (s *Store) changed() {
	s.rev.Update(func(v int) int { return v + 1 })
	s.persist()
}

// onMain runs fn on the main thread and waits for it: only from goroutines.
func (s *Store) onMain(fn func()) {
	done := make(chan struct{})
	s.post(func() { fn(); close(done) })
	<-done
}

// ---------------------------------------------------------------------------
// Sources

// Source is what the library shows: Kind is all, unsorted, favorites,
// highlights, trash, collection (ID), tag (ID, its name) or type (ID).
type Source struct {
	Kind, ID string
}

func (s Source) Key() string {
	if s.ID != "" {
		return s.Kind + ":" + s.ID
	}
	return s.Kind
}

func parseSource(k string) Source {
	kind, id, _ := strings.Cut(k, ":")
	if kind == "" {
		kind = "all"
	}
	return Source{kind, id}
}

func (s *Store) matches(src Source, b *Bookmark) bool {
	switch src.Kind {
	case "trash":
		return b.Trashed
	case "unsorted":
		return !b.Trashed && b.CollectionID == nil
	case "favorites":
		return !b.Trashed && b.Favorite
	case "highlights":
		return !b.Trashed && s.hlCount[b.ID] > 0
	case "collection":
		return !b.Trashed && b.CollectionID != nil && *b.CollectionID == src.ID
	case "tag":
		return !b.Trashed && slices.Contains(b.Tags, src.ID)
	case "type":
		return !b.Trashed && b.Type == src.ID
	}
	return !b.Trashed
}

func (s *Store) Title(src Source) string {
	switch src.Kind {
	case "unsorted":
		return "Unsorted"
	case "favorites":
		return "Favorites"
	case "highlights":
		return "Highlights"
	case "trash":
		return "Trash"
	case "collection":
		s.rev.Get()
		if c, ok := s.cols[src.ID]; ok {
			return c.Name
		}
		return "Collection"
	case "tag":
		return "#" + src.ID
	case "type":
		return typeTitles[src.ID]
	}
	return "All Bookmarks"
}

// Counts are the sidebar's, computed in one pass.
type Counts struct {
	All, Unsorted, Favorites, Highlights, Trash int
	Collections, Tags, Types                    map[string]int
}

type TagCount struct {
	Name  string
	Count int
}

func (s *Store) refresh() {
	r := s.rev.Get()
	if s.cache.rev == r {
		return
	}
	s.cache.rev = r
	list := make([]Bookmark, 0, len(s.byID))
	for _, b := range s.byID {
		if b.DeletedAt == nil {
			list = append(list, b)
		}
	}
	slices.SortFunc(list, func(a, b Bookmark) int {
		if c := cmp.Compare(b.CreatedAt, a.CreatedAt); c != 0 {
			return c
		}
		return cmp.Compare(a.ID, b.ID)
	})
	s.cache.bookmarks = list
	c := Counts{Collections: map[string]int{}, Tags: map[string]int{}, Types: map[string]int{}}
	for i := range list {
		b := &list[i]
		if b.Trashed {
			c.Trash++
			continue
		}
		c.All++
		if b.Favorite {
			c.Favorites++
		}
		if s.hlCount[b.ID] > 0 {
			c.Highlights++
		}
		if b.CollectionID == nil {
			c.Unsorted++
		} else {
			c.Collections[*b.CollectionID]++
		}
		for _, t := range b.Tags {
			c.Tags[t]++
		}
		c.Types[b.Type]++
	}
	s.cache.counts = c
	tags := make([]TagCount, 0, len(c.Tags))
	for n, k := range c.Tags {
		tags = append(tags, TagCount{n, k})
	}
	slices.SortFunc(tags, func(a, b TagCount) int {
		if a.Count != b.Count {
			return b.Count - a.Count
		}
		return cmp.Compare(a.Name, b.Name)
	})
	s.cache.tags = tags
	cols := make([]Collection, 0, len(s.cols))
	for _, col := range s.cols {
		if col.DeletedAt == nil {
			cols = append(cols, col)
		}
	}
	slices.SortFunc(cols, func(a, b Collection) int {
		if a.Sort != b.Sort {
			return cmp.Compare(a.Sort, b.Sort)
		}
		return cmp.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name))
	})
	s.cache.cols = cols
}

// Bookmarks are the live bookmarks, newest first (reactive).
func (s *Store) Bookmarks() []Bookmark { s.refresh(); return s.cache.bookmarks }

func (s *Store) Counts() Counts { s.refresh(); return s.cache.counts }

func (s *Store) Tags() []TagCount { s.refresh(); return s.cache.tags }

func (s *Store) Collections() []Collection { s.refresh(); return s.cache.cols }

func (s *Store) Count(src Source) int {
	c := s.Counts()
	switch src.Kind {
	case "unsorted":
		return c.Unsorted
	case "favorites":
		return c.Favorites
	case "highlights":
		return c.Highlights
	case "trash":
		return c.Trash
	case "collection":
		return c.Collections[src.ID]
	case "tag":
		return c.Tags[src.ID]
	case "type":
		return c.Types[src.ID]
	}
	return c.All
}

func (s *Store) In(src Source) []Bookmark {
	all := s.Bookmarks()
	out := make([]Bookmark, 0, len(all))
	for i := range all {
		if s.matches(src, &all[i]) {
			out = append(out, all[i])
		}
	}
	return out
}

func (s *Store) Get(id string) (Bookmark, bool) {
	s.rev.Get()
	b, ok := s.byID[id]
	return b, ok && b.DeletedAt == nil
}

func (s *Store) HighlightCount(id string) int { s.rev.Get(); return s.hlCount[id] }

func (s *Store) CollectionName(id *string) string {
	if id == nil {
		return ""
	}
	s.rev.Get()
	return s.cols[*id].Name
}

// Skipped reports whether a bookmark's site opens as a web page: lofu
// doesn't read it.
func (s *Store) Skipped(b *Bookmark) bool {
	h := strings.ToLower(site(b))
	for _, d := range strings.Split(s.Skip.Get(), "\n") {
		d = strings.ToLower(strings.TrimSpace(d))
		if d != "" && (h == d || strings.HasSuffix(h, "."+d)) {
			return true
		}
	}
	return false
}

// coverURL is where a bookmark's cover loads from: the server's proxy when
// it offers one (WeChat and CSDN refuse hotlinks), or the page's own.
func (s *Store) coverURL(b *Bookmark) string {
	if b.CoverProxy != nil && *b.CoverProxy != "" && s.client != nil {
		return normalizeServer(s.client.Login.Server) + *b.CoverProxy
	}
	if b.CoverURL != nil {
		return absolute(*b.CoverURL, b.URL)
	}
	return ""
}

func absolute(raw, page string) string {
	if raw == "" {
		return ""
	}
	if strings.HasPrefix(raw, "http://") || strings.HasPrefix(raw, "https://") {
		return raw
	}
	if strings.HasPrefix(raw, "//") {
		return "https:" + raw
	}
	if strings.HasPrefix(raw, "/") {
		if i := strings.Index(page, "://"); i >= 0 {
			if j := strings.Index(page[i+3:], "/"); j >= 0 {
				return page[:i+3+j] + raw
			}
			return page + raw
		}
	}
	return ""
}

// ---------------------------------------------------------------------------
// Persistence: a snapshot of the mirror and the outbox, in the app's data
// directory, so the library shows at once and offline.

type snapshot struct {
	Server      string            `json:"server"`
	Cursor      int64             `json:"cursor"`
	Generation  string            `json:"generation"`
	Bookmarks   []Bookmark        `json:"bookmarks"`
	Collections []Collection      `json:"collections"`
	Highlights  map[string]string `json:"highlights"`
	LastSynced  time.Time         `json:"lastSynced"`
	Outbox      []Op              `json:"outbox"`
	Skip        string            `json:"skip"`
}

func (s *Store) snapshotPath() string { return filepath.Join(s.dir, "library.v1.json") }

func (s *Store) persist() {
	if s.persistAt != nil {
		s.persistAt.Stop()
	}
	s.persistAt = time.AfterFunc(800*time.Millisecond, func() {
		s.post(func() {
			if s.client == nil {
				return
			}
			snap := snapshot{
				Server: normalizeServer(s.client.Login.Server), Cursor: s.cursor, Generation: s.gen,
				Highlights: maps(s.hlOwner), LastSynced: s.LastSynced.Peek(), Outbox: slices.Clone(s.outbox),
				Skip: s.Skip.Peek(),
			}
			for _, b := range s.byID {
				if b.DeletedAt == nil {
					snap.Bookmarks = append(snap.Bookmarks, b)
				}
			}
			for _, c := range s.cols {
				if c.DeletedAt == nil {
					snap.Collections = append(snap.Collections, c)
				}
			}
			go func() {
				data, err := json.Marshal(snap)
				if err != nil {
					return
				}
				tmp := s.snapshotPath() + ".tmp"
				if os.WriteFile(tmp, data, 0o600) == nil {
					_ = os.Rename(tmp, s.snapshotPath())
				}
			}()
		})
	})
}

func maps(m map[string]string) map[string]string {
	out := make(map[string]string, len(m))
	for k, v := range m {
		out[k] = v
	}
	return out
}

// Open starts the store for a login: the last snapshot at once (when it is
// this server's), then a sync.
func (s *Store) Open(l Login) {
	s.client = newClient(l)
	data, err := os.ReadFile(s.snapshotPath())
	var snap snapshot
	if err == nil && json.Unmarshal(data, &snap) == nil && snap.Server == normalizeServer(l.Server) {
		for _, b := range snap.Bookmarks {
			s.byID[b.ID] = b
		}
		for _, c := range snap.Collections {
			s.cols[c.ID] = c
		}
		for id, owner := range snap.Highlights {
			s.hlOwner[id] = owner
			s.hlCount[owner]++
		}
		s.cursor, s.gen, s.outbox = snap.Cursor, snap.Generation, snap.Outbox
		s.LastSynced.Set(snap.LastSynced)
		s.Skip.Set(snap.Skip)
		s.Pending.Set(len(s.outbox))
		if len(s.byID) > 0 {
			s.Loaded.Set(true)
		}
		s.rev.Update(func(v int) int { return v + 1 })
	}
	s.Sync()
}

// Reset forgets the mirror and everything kept for it (Sign Out).
func (s *Store) Reset() {
	s.client = nil
	s.byID, s.cols = map[string]Bookmark{}, map[string]Collection{}
	s.hlOwner, s.hlCount = map[string]string{}, map[string]int{}
	s.cursor, s.gen, s.outbox = 0, "", nil
	s.Pending.Set(0)
	s.Loaded.Set(false)
	s.LastSynced.Set(time.Time{})
	s.Skip.Set("")
	s.rev.Update(func(v int) int { return v + 1 })
	_ = os.Remove(s.snapshotPath())
	_ = os.RemoveAll(filepath.Join(s.dir, "articles"))
	_ = os.RemoveAll(filepath.Join(s.dir, "pictures"))
}

// ---------------------------------------------------------------------------
// Sync

func (s *Store) apply(p SyncPage) {
	for _, b := range p.Bookmarks {
		if b.DeletedAt != nil {
			delete(s.byID, b.ID)
			continue
		}
		if local, ok := s.overlay(b); ok {
			s.byID[b.ID] = local
		} else {
			delete(s.byID, b.ID)
		}
	}
	for _, c := range p.Collections {
		if c.DeletedAt != nil {
			delete(s.cols, c.ID)
		} else {
			s.cols[c.ID] = c
		}
	}
	for _, h := range p.Highlights {
		_, had := s.hlOwner[h.ID]
		if h.DeletedAt != nil {
			if had {
				delete(s.hlOwner, h.ID)
				s.hlCount[h.BookmarkID] = max(0, s.hlCount[h.BookmarkID]-1)
			}
		} else if !had {
			s.hlOwner[h.ID] = h.BookmarkID
			s.hlCount[h.BookmarkID]++
		}
	}
}

// overlay is a bookmark as the changes waiting for the server leave it, or
// ok false: deleted.
func (s *Store) overlay(b Bookmark) (Bookmark, bool) {
	for _, op := range s.outbox {
		if op.ID != b.ID {
			continue
		}
		switch op.Kind {
		case "patch":
			b = op.Patch.apply(b)
		case "delete":
			return b, false
		}
	}
	return b, true
}

// Sync sends what's waiting, then pulls everything changed since the last
// sync. One runs at a time.
func (s *Store) Sync() {
	if s.client == nil {
		return
	}
	s.syncMu.Lock()
	if s.syncing {
		s.syncMu.Unlock()
		return
	}
	s.syncing = true
	s.syncMu.Unlock()
	s.Syncing.Set(true)
	client := s.client
	go func() {
		err := s.sync(client)
		s.post(func() {
			s.syncMu.Lock()
			s.syncing = false
			s.syncMu.Unlock()
			s.Syncing.Set(false)
			s.Loaded.Set(true)
			if err != nil {
				s.SyncError.Set(err.Error())
				s.Offline.Set(errors.Is(err, ErrOffline))
				return
			}
			s.SyncError.Set("")
			s.Offline.Set(false)
			s.LastSynced.Set(time.Now())
			s.changed()
		})
	}()
}

func (s *Store) sync(c *Client) error {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	if err := s.flush(c); err != nil {
		return err
	}
	for {
		var since int64
		var gen string
		s.onMain(func() { since, gen = s.cursor, s.gen })
		p, err := c.Sync(ctx, since)
		if err != nil {
			return err
		}
		restart := false
		s.onMain(func() {
			if s.client != c {
				return
			}
			if p.Generation != "" && p.Generation != gen {
				replaced := gen != ""
				s.gen = p.Generation
				if replaced {
					// Another database (a backup restored): start over.
					s.byID, s.cols = map[string]Bookmark{}, map[string]Collection{}
					s.hlOwner, s.hlCount = map[string]string{}, map[string]int{}
					s.cursor = 0
					if since != 0 {
						restart = true
						return
					}
				}
			}
			s.apply(p)
			s.cursor = p.Cursor
			s.rev.Update(func(v int) int { return v + 1 })
		})
		if restart {
			continue
		}
		if !p.HasMore {
			break
		}
	}
	// Changes the server refused: read back what it has.
	var refused []string
	s.onMain(func() {
		for id := range s.refused {
			refused = append(refused, id)
		}
		s.refused = map[string]bool{}
	})
	for _, id := range refused {
		b, err := c.Bookmark(ctx, id)
		s.onMain(func() {
			if err != nil || b.DeletedAt != nil {
				delete(s.byID, id)
			} else {
				s.byID[id] = b
			}
		})
	}
	if st, err := c.Settings(ctx); err == nil {
		s.onMain(func() { s.Skip.Set(strings.Join(st.SkipDomains, "\n")) })
	}
	return nil
}

// flush sends the waiting changes, in order, until one can't reach the
// server. A change the server refuses is dropped and the bookmark read back.
func (s *Store) flush(c *Client) error {
	s.syncMu.Lock()
	if s.flushing {
		s.syncMu.Unlock()
		return nil
	}
	s.flushing = true
	s.syncMu.Unlock()
	defer func() {
		s.syncMu.Lock()
		s.flushing = false
		s.syncMu.Unlock()
	}()
	ctx := context.Background()
	for {
		var op Op
		var ok bool
		s.onMain(func() {
			if len(s.outbox) > 0 && s.client == c {
				op, ok = s.outbox[0], true
			}
		})
		if !ok {
			return nil
		}
		err := s.send(ctx, c, op)
		if errors.Is(err, ErrOffline) {
			return err
		}
		if err != nil {
			log.Printf("lofu: the server refused a change (%s): %v", op.Kind, err)
		}
		s.onMain(func() {
			if err != nil && op.ID != "" && op.Kind != "removeHighlight" {
				s.refused[op.ID] = true
			}
			if len(s.outbox) > 0 {
				s.outbox = s.outbox[1:]
			}
			s.Pending.Set(len(s.outbox))
			s.persist()
		})
	}
}

func (s *Store) send(ctx context.Context, c *Client, op Op) error {
	switch op.Kind {
	case "create":
		b, err := c.Create(ctx, *op.Create)
		if err != nil {
			return err
		}
		s.onMain(func() {
			if b.ID != op.ID {
				// Already saved: the server's bookmark takes the place of
				// the one made here, and the changes waiting go to it.
				delete(s.byID, op.ID)
				for i := range s.outbox {
					if s.outbox[i].ID == op.ID {
						s.outbox[i].ID = b.ID
					}
					if s.outbox[i].BookmarkID == op.ID {
						s.outbox[i].BookmarkID = b.ID
					}
				}
			}
			if local, ok := s.overlay(b); ok {
				s.byID[b.ID] = local
			}
			s.rev.Update(func(v int) int { return v + 1 })
		})
		return nil
	case "patch":
		_, err := c.Update(ctx, op.ID, *op.Patch)
		return err
	case "delete":
		return c.Remove(ctx, op.ID)
	case "addHighlight":
		h, err := c.AddHighlight(ctx, op.BookmarkID, *op.Quote)
		if err == nil {
			s.onMain(func() { s.sentHighlights[op.LocalID] = h.ID })
		}
		return err
	case "removeHighlight":
		id := op.ID
		s.onMain(func() {
			if sent, ok := s.sentHighlights[op.ID]; ok {
				id = sent
			}
		})
		return c.RemoveHighlight(ctx, id)
	}
	return nil
}

func (s *Store) enqueue(op Op) {
	if n := len(s.outbox); n > 0 && op.Kind == "patch" {
		last := &s.outbox[n-1]
		// Consecutive edits of one bookmark are one, unless the first is
		// on its way.
		s.syncMu.Lock()
		sending := s.flushing && n == 1
		s.syncMu.Unlock()
		if last.Kind == "patch" && last.ID == op.ID && !sending {
			m := last.Patch.merge(*op.Patch)
			last.Patch = &m
			s.Pending.Set(len(s.outbox))
			s.persist()
			return
		}
	}
	if op.Kind == "removeHighlight" && strings.HasPrefix(op.ID, "local-") {
		if i := slices.IndexFunc(s.outbox, func(o Op) bool { return o.Kind == "addHighlight" && o.LocalID == op.ID }); i >= 0 {
			s.outbox = slices.Delete(s.outbox, i, i+1)
			s.Pending.Set(len(s.outbox))
			s.persist()
			return
		}
	}
	s.outbox = append(s.outbox, op)
	s.Pending.Set(len(s.outbox))
	s.persist()
}

// ---------------------------------------------------------------------------
// Changes. Each applies here at once, then on the server; offline it waits
// in the outbox, and one the server refuses is undone.

// Update changes a bookmark. done, when not nil, runs on the main thread
// with the error of a change the server refused.
func (s *Store) Update(id string, p Patch, done func(error)) {
	before, ok := s.byID[id]
	if !ok || s.client == nil {
		return
	}
	s.byID[id] = p.apply(before)
	s.changed()
	if len(s.outbox) > 0 {
		s.enqueue(Op{Kind: "patch", ID: id, Patch: &p})
		go s.flush(s.client)
		return
	}
	c := s.client
	go func() {
		after, err := c.Update(context.Background(), id, p)
		s.post(func() {
			switch {
			case errors.Is(err, ErrOffline):
				s.enqueue(Op{Kind: "patch", ID: id, Patch: &p})
				s.Offline.Set(true)
			case err != nil:
				s.byID[id] = before
				s.changed()
				if done != nil {
					done(err)
				}
			default:
				if !slices.ContainsFunc(s.outbox, func(o Op) bool { return o.ID == id }) {
					s.byID[id] = p.apply(after)
					s.changed()
				}
			}
		})
	}()
}

func (s *Store) SetFavorite(id string, on bool) { s.Update(id, Patch{Favorite: &on}, nil) }

// Move puts a bookmark in a collection (nil: Unsorted), out of the Trash too.
func (s *Store) Move(id string, col *string) {
	s.Update(id, Patch{CollectionID: &col, Trashed: ptr(false)}, nil)
}

func (s *Store) Trash(id string)   { s.Update(id, Patch{Trashed: ptr(true)}, nil) }
func (s *Store) Restore(id string) { s.Update(id, Patch{Trashed: ptr(false)}, nil) }

// DeleteForever deletes a bookmark for good (the server keeps a tombstone).
func (s *Store) DeleteForever(id string) {
	before, ok := s.byID[id]
	if !ok || s.client == nil {
		return
	}
	delete(s.byID, id)
	s.changed()
	_ = os.Remove(s.articlePath(id))
	if len(s.outbox) > 0 {
		s.enqueue(Op{Kind: "delete", ID: id})
		go s.flush(s.client)
		return
	}
	c := s.client
	go func() {
		err := c.Remove(context.Background(), id)
		s.post(func() {
			if errors.Is(err, ErrOffline) {
				s.enqueue(Op{Kind: "delete", ID: id})
				s.Offline.Set(true)
			} else if err != nil {
				s.byID[id] = before
				s.changed()
			}
		})
	}()
}

// newID is a UUIDv7, for a bookmark saved offline, which the server keeps.
func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	ms := uint64(time.Now().UnixMilli())
	for i := range 6 {
		b[i] = byte(ms >> (40 - 8*i))
	}
	b[6] = 0x70 | b[6]&0x0f
	b[8] = 0x80 | b[8]&0x3f
	h := hex.EncodeToString(b[:])
	return h[:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:]
}

// urlKey compares URLs roughly as the server does: scheme, www. and the
// trailing slash and fragment aside.
func urlKey(u string) string {
	u = strings.TrimSpace(u)
	u = strings.TrimPrefix(strings.TrimPrefix(u, "https://"), "http://")
	u = strings.TrimPrefix(u, "www.")
	if i := strings.Index(u, "#"); i >= 0 {
		u = u[:i]
	}
	return strings.TrimRight(u, "/")
}

// SavedFor is the bookmark already saved for a URL.
func (s *Store) SavedFor(u string) (Bookmark, bool) {
	k := urlKey(u)
	for _, b := range s.byID {
		if b.DeletedAt == nil && urlKey(b.URL) == k {
			return b, true
		}
	}
	return Bookmark{}, false
}

// Add saves a URL into a source (its collection, tag or favorites). The
// bookmark shows at once; the server reads the page in the background, so
// syncs a little later bring its title, excerpt and cover. done runs on the
// main thread with the bookmark and whether it was there already.
func (s *Store) Add(u string, into Source, done func(b Bookmark, existing bool, err error)) {
	if b, ok := s.SavedFor(u); ok {
		done(b, true, nil)
		return
	}
	body := createBody{URL: u}
	switch into.Kind {
	case "collection":
		body.CollectionID = ptr(into.ID)
	case "tag":
		body.Tags = []string{into.ID}
	case "favorites":
		body.Favorite = true
	}
	c := s.client
	go func() {
		b, err := c.Create(context.Background(), body)
		s.post(func() {
			if errors.Is(err, ErrOffline) {
				now := time.Now().UTC().Format(time.RFC3339Nano)
				body.ID = newID()
				b = Bookmark{ID: body.ID, URL: u, Domain: hostOf(u), Type: "link", Tags: body.Tags,
					CollectionID: body.CollectionID, Favorite: body.Favorite, ContentStatus: "pending",
					CreatedAt: now, UpdatedAt: now}
				s.enqueue(Op{Kind: "create", ID: b.ID, Create: &body})
				s.Offline.Set(true)
			} else if err != nil {
				done(Bookmark{}, false, err)
				return
			}
			_, existing := s.byID[b.ID]
			s.byID[b.ID] = b
			s.changed()
			done(b, existing, nil)
			if b.ContentStatus == "pending" && !s.Offline.Peek() {
				time.AfterFunc(3*time.Second, func() { s.post(s.Sync) })
				time.AfterFunc(12*time.Second, func() { s.post(s.Sync) })
			}
		})
	}()
}

// Refetch has the server read a page again.
func (s *Store) Refetch(id string) {
	c := s.client
	if b, ok := s.byID[id]; ok {
		b.ContentStatus = "pending"
		s.byID[id] = b
		s.changed()
	}
	go func() {
		_, err := c.Refetch(context.Background(), id)
		s.post(func() {
			if err == nil {
				time.AfterFunc(4*time.Second, func() { s.post(s.Sync) })
			}
			s.Sync()
		})
	}()
}

// call runs a request on a goroutine, then done on the main thread with its
// error, and a sync after it worked.
func (s *Store) call(req func(ctx context.Context, c *Client) error, apply func(), done func(error)) {
	c := s.client
	if c == nil {
		return
	}
	go func() {
		err := req(context.Background(), c)
		s.post(func() {
			if err == nil && apply != nil {
				apply()
				s.changed()
			}
			if done != nil {
				done(err)
			}
			if err == nil {
				s.Sync()
			}
		})
	}()
}

func (s *Store) CreateCollection(name string, done func(Collection, error)) {
	var col Collection
	s.call(func(ctx context.Context, c *Client) (err error) {
		col, err = c.CreateCollection(ctx, strings.TrimSpace(name))
		return
	}, func() { s.cols[col.ID] = col }, func(err error) { done(col, err) })
}

func (s *Store) RenameCollection(id, name string, done func(error)) {
	var col Collection
	s.call(func(ctx context.Context, c *Client) (err error) {
		col, err = c.UpdateCollection(ctx, id, map[string]any{"name": strings.TrimSpace(name)})
		return
	}, func() { s.cols[col.ID] = col }, done)
}

func (s *Store) DeleteCollection(id string, done func(error)) {
	s.call(func(ctx context.Context, c *Client) error { return c.RemoveCollection(ctx, id) }, func() {
		delete(s.cols, id)
		for k, b := range s.byID {
			if b.CollectionID != nil && *b.CollectionID == id {
				b.CollectionID = nil
				s.byID[k] = b
			}
		}
	}, done)
}

// MoveCollection moves a collection up or down the server's order by one.
func (s *Store) MoveCollection(id string, by int) {
	list := slices.Clone(s.Collections())
	i := slices.IndexFunc(list, func(c Collection) bool { return c.ID == id })
	j := i + by
	if i < 0 || j < 0 || j >= len(list) {
		return
	}
	list[i], list[j] = list[j], list[i]
	type change struct {
		id   string
		sort int
	}
	var changes []change
	for k, c := range list {
		if c.Sort != float64(k) {
			c.Sort = float64(k)
			s.cols[c.ID] = c
			changes = append(changes, change{c.ID, k})
		}
	}
	s.changed()
	s.call(func(ctx context.Context, c *Client) error {
		for _, ch := range changes {
			if _, err := c.UpdateCollection(ctx, ch.id, map[string]any{"sort": ch.sort}); err != nil {
				return err
			}
		}
		return nil
	}, nil, nil)
}

func (s *Store) RenameTag(from, to string, done func(error)) {
	name := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(to, "#")))
	if name == "" || name == from {
		done(nil)
		return
	}
	s.call(func(ctx context.Context, c *Client) error { return c.RenameTag(ctx, from, name) }, func() {
		for k, b := range s.byID {
			if i := slices.Index(b.Tags, from); i >= 0 {
				tags := slices.Clone(b.Tags)
				tags[i] = name
				slices.Sort(tags)
				b.Tags = slices.Compact(tags)
				s.byID[k] = b
			}
		}
	}, done)
}

func (s *Store) DeleteTag(name string, done func(error)) {
	s.call(func(ctx context.Context, c *Client) error { return c.RemoveTag(ctx, name) }, func() {
		for k, b := range s.byID {
			if slices.Contains(b.Tags, name) {
				b.Tags = slices.DeleteFunc(slices.Clone(b.Tags), func(t string) bool { return t == name })
				s.byID[k] = b
			}
		}
	}, done)
}

func (s *Store) SetSkip(domains []string, done func(error)) {
	var st SharedSettings
	s.call(func(ctx context.Context, c *Client) (err error) {
		st, err = c.UpdateSettings(ctx, SharedSettings{SkipDomains: domains})
		return
	}, func() { s.Skip.Set(strings.Join(st.SkipDomains, "\n")) }, done)
}

// ---------------------------------------------------------------------------
// Highlights

// SetHighlights keeps the counts current from the reader, without a sync.
func (s *Store) SetHighlights(bookmarkID string, ids []string) {
	for hid, owner := range s.hlOwner {
		if owner == bookmarkID {
			delete(s.hlOwner, hid)
		}
	}
	for _, hid := range ids {
		s.hlOwner[hid] = bookmarkID
	}
	s.hlCount[bookmarkID] = len(ids)
	s.changed()
}

// AddHighlight saves a highlight; offline it waits with a local id.
func (s *Store) AddHighlight(bookmarkID string, q TextQuote, done func(Highlight)) {
	local := func() {
		h := Highlight{ID: "local-" + newID(), BookmarkID: bookmarkID, Quote: q.Quote, Prefix: q.Prefix, Suffix: q.Suffix}
		s.enqueue(Op{Kind: "addHighlight", BookmarkID: bookmarkID, LocalID: h.ID, Quote: &q})
		done(h)
	}
	if len(s.outbox) > 0 || s.client == nil {
		local()
		return
	}
	c := s.client
	go func() {
		h, err := c.AddHighlight(context.Background(), bookmarkID, q)
		s.post(func() {
			if err != nil {
				local()
				return
			}
			done(h)
		})
	}()
}

func (s *Store) RemoveHighlight(h Highlight) {
	if len(s.outbox) > 0 || strings.HasPrefix(h.ID, "local-") || s.client == nil {
		s.enqueue(Op{Kind: "removeHighlight", BookmarkID: h.BookmarkID, ID: h.ID})
		return
	}
	c := s.client
	go func() {
		if err := c.RemoveHighlight(context.Background(), h.ID); errors.Is(err, ErrOffline) {
			s.post(func() { s.enqueue(Op{Kind: "removeHighlight", BookmarkID: h.BookmarkID, ID: h.ID}) })
		}
	}()
}

// pendingHighlights are the server's highlights with the waiting changes.
func (s *Store) pendingHighlights(bookmarkID string, server []Highlight) []Highlight {
	removed := map[string]bool{}
	var added []Highlight
	for _, op := range s.outbox {
		if op.BookmarkID != bookmarkID {
			continue
		}
		switch op.Kind {
		case "removeHighlight":
			removed[op.ID] = true
		case "addHighlight":
			added = append(added, Highlight{ID: op.LocalID, BookmarkID: bookmarkID, Quote: op.Quote.Quote, Prefix: op.Quote.Prefix, Suffix: op.Quote.Suffix})
		}
	}
	out := slices.Clone(server)
	for _, h := range added {
		if !slices.ContainsFunc(out, func(x Highlight) bool { return x.ID == h.ID }) {
			out = append(out, h)
		}
	}
	return slices.DeleteFunc(out, func(h Highlight) bool { return removed[h.ID] || removed[s.sentHighlights[h.ID]] })
}

// ---------------------------------------------------------------------------
// Articles kept for reading offline: every article opened, as a file.

type keptArticle struct {
	Article
	Highlights []Highlight `json:"highlights"`
}

func (s *Store) articlePath(id string) string {
	return filepath.Join(s.dir, "articles", id+".json")
}

func (s *Store) keptArticle(id string) (keptArticle, bool) {
	data, err := os.ReadFile(s.articlePath(id))
	if err != nil {
		return keptArticle{}, false
	}
	var a keptArticle
	return a, json.Unmarshal(data, &a) == nil
}

func (s *Store) keepArticle(id string, a keptArticle) {
	if data, err := json.Marshal(a); err == nil {
		_ = os.MkdirAll(filepath.Dir(s.articlePath(id)), 0o700)
		_ = os.WriteFile(s.articlePath(id), data, 0o600)
	}
}

// LoadArticle loads an article and its highlights, from its kept copy when
// there is one (then from the server, calling fresh again), off the main
// thread: cached and fresh run on it.
func (s *Store) LoadArticle(id string, cached func(keptArticle), fresh func(keptArticle, error)) {
	c := s.client
	go func() {
		if a, ok := s.keptArticle(id); ok {
			s.post(func() { cached(a) })
		}
		if c == nil {
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		a, err := c.Article(ctx, id)
		var hs []Highlight
		if err == nil {
			hs, err = c.Highlights(ctx, id)
		}
		k := keptArticle{Article: a, Highlights: hs}
		if err == nil {
			s.keepArticle(id, k)
		}
		s.post(func() { fresh(k, err) })
	}()
}

// KeptStats is how many articles are kept on the device and the room they
// take, pictures included.
func (s *Store) KeptStats() (n int, bytes int64) {
	for _, d := range []string{"articles", "pictures"} {
		entries, _ := os.ReadDir(filepath.Join(s.dir, d))
		for _, e := range entries {
			if info, err := e.Info(); err == nil {
				bytes += info.Size()
			}
			if d == "articles" {
				n++
			}
		}
	}
	return
}

func (s *Store) RemoveKept() {
	_ = os.RemoveAll(filepath.Join(s.dir, "articles"))
	_ = os.RemoveAll(filepath.Join(s.dir, "pictures"))
}

// Picture is an article's picture, from its file on the device or the
// network (then kept), off the main thread.
func (s *Store) Picture(ctx context.Context, u string) ([]byte, error) {
	sum := sha1.Sum([]byte(u))
	path := filepath.Join(s.dir, "pictures", hex.EncodeToString(sum[:]))
	if data, err := os.ReadFile(path); err == nil {
		return data, nil
	}
	c := s.client
	if c == nil {
		return nil, errors.New("signed out")
	}
	data, err := c.Fetch(ctx, u)
	if err != nil {
		return nil, err
	}
	_ = os.MkdirAll(filepath.Dir(path), 0o700)
	_ = os.WriteFile(path, data, 0o600)
	return data, nil
}

func humanBytes(n int64) string {
	switch {
	case n >= 1<<30:
		return fmt.Sprintf("%.1f GB", float64(n)/(1<<30))
	case n >= 1<<20:
		return fmt.Sprintf("%.1f MB", float64(n)/(1<<20))
	case n >= 1<<10:
		return fmt.Sprintf("%.0f KB", float64(n)/(1<<10))
	}
	return fmt.Sprintf("%d bytes", n)
}
