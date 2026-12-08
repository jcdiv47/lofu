package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// The subset of the lofu API the app uses (shapes from
// packages/shared/src/schemas.ts).

type Bookmark struct {
	ID            string   `json:"id"`
	URL           string   `json:"url"`
	Title         string   `json:"title"`
	Excerpt       *string  `json:"excerpt"`
	Note          *string  `json:"note"`
	CoverURL      *string  `json:"coverUrl"`
	CoverProxy    *string  `json:"coverProxy,omitempty"`
	FaviconURL    *string  `json:"faviconUrl"`
	Domain        string   `json:"domain"`
	Type          string   `json:"type"`
	Tags          []string `json:"tags"`
	CollectionID  *string  `json:"collectionId"`
	Favorite      bool     `json:"favorite"`
	Trashed       bool     `json:"trashed"`
	WordCount     *int     `json:"wordCount"`
	ContentStatus string   `json:"contentStatus"`
	ContentError  *string  `json:"contentError"`
	Sort          *float64 `json:"sort,omitempty"`
	CreatedAt     string   `json:"createdAt"`
	UpdatedAt     string   `json:"updatedAt"`
	DeletedAt     *string  `json:"deletedAt"`
	Seq           int64    `json:"seq"`
}

type Collection struct {
	ID        string  `json:"id"`
	Name      string  `json:"name"`
	ParentID  *string `json:"parentId"`
	Sort      float64 `json:"sort"`
	Color     *string `json:"color"`
	DeletedAt *string `json:"deletedAt"`
	Seq       int64   `json:"seq"`
}

type Highlight struct {
	ID         string  `json:"id"`
	BookmarkID string  `json:"bookmarkId"`
	Quote      string  `json:"quote"`
	Prefix     string  `json:"prefix"`
	Suffix     string  `json:"suffix"`
	Note       *string `json:"note"`
	Color      *string `json:"color"`
	DeletedAt  *string `json:"deletedAt,omitempty"`
}

type SyncPage struct {
	Cursor      int64        `json:"cursor"`
	HasMore     bool         `json:"hasMore"`
	Bookmarks   []Bookmark   `json:"bookmarks"`
	Collections []Collection `json:"collections"`
	Highlights  []Highlight  `json:"highlights"`
	Generation  string       `json:"generation,omitempty"`
}

type ArticleImage struct {
	Src    string   `json:"src"`
	Width  *float64 `json:"width"`
	Height *float64 `json:"height"`
	Proxy  *string  `json:"proxy"`
}

type Article struct {
	Markdown string         `json:"markdown"`
	Images   []ArticleImage `json:"images"`
}

type SearchHit struct {
	Bookmark Bookmark `json:"bookmark"`
	Snippet  *string  `json:"snippet"`
}

type SharedSettings struct {
	SkipDomains []string `json:"skipDomains"`
}

// Patch is a change to a bookmark; nil fields are left as they are.
type Patch struct {
	Title        *string   `json:"title,omitempty"`
	Note         *string   `json:"note,omitempty"`
	Tags         *[]string `json:"tags,omitempty"`
	CollectionID **string  `json:"collectionId,omitempty"`
	Favorite     *bool     `json:"favorite,omitempty"`
	Trashed      *bool     `json:"trashed,omitempty"`
}

// apply returns b with the patch's fields.
func (p Patch) apply(b Bookmark) Bookmark {
	if p.Title != nil {
		b.Title = *p.Title
	}
	if p.Note != nil {
		n := *p.Note
		b.Note = &n
	}
	if p.Tags != nil {
		b.Tags = append([]string(nil), (*p.Tags)...)
	}
	if p.CollectionID != nil {
		b.CollectionID = *p.CollectionID
	}
	if p.Favorite != nil {
		b.Favorite = *p.Favorite
	}
	if p.Trashed != nil {
		b.Trashed = *p.Trashed
	}
	return b
}

// merge returns p with q's fields over it.
func (p Patch) merge(q Patch) Patch {
	if q.Title != nil {
		p.Title = q.Title
	}
	if q.Note != nil {
		p.Note = q.Note
	}
	if q.Tags != nil {
		p.Tags = q.Tags
	}
	if q.CollectionID != nil {
		p.CollectionID = q.CollectionID
	}
	if q.Favorite != nil {
		p.Favorite = q.Favorite
	}
	if q.Trashed != nil {
		p.Trashed = q.Trashed
	}
	return p
}

func ptr[T any](v T) *T { return &v }

// ErrOffline is a server that couldn't be reached, as opposed to one that
// answered and refused: changes made meanwhile wait in the outbox.
var ErrOffline = errors.New("offline")

type offlineError struct{ server string }

func (e offlineError) Error() string   { return "Can't reach " + e.server + "." }
func (e offlineError) Is(t error) bool { return t == ErrOffline }

// Login is where the library lives.
type Login struct {
	Server string `json:"server"`
	Token  string `json:"token"`
}

func normalizeServer(s string) string { return strings.TrimRight(strings.TrimSpace(s), "/") }

// Client talks to a lofu server.
type Client struct {
	Login Login
	HTTP  *http.Client
}

func newClient(l Login) *Client {
	return &Client{Login: l, HTTP: &http.Client{Timeout: 30 * time.Second}}
}

func (c *Client) do(ctx context.Context, method, path string, body, out any) error {
	server := normalizeServer(c.Login.Server)
	if server == "" || c.Login.Token == "" {
		return errors.New("Set your lofu server in Settings.")
	}
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		r = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, server+path, r)
	if err != nil {
		return err
	}
	req.Header.Set("authorization", "Bearer "+strings.TrimSpace(c.Login.Token))
	if body != nil {
		req.Header.Set("content-type", "application/json")
	}
	res, err := c.HTTP.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return offlineError{server}
	}
	defer res.Body.Close()
	data, err := io.ReadAll(res.Body)
	if err != nil {
		return offlineError{server}
	}
	if res.StatusCode == http.StatusUnauthorized {
		return errors.New("The server didn't accept this token.")
	}
	if res.StatusCode >= 300 {
		var e struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(data, &e) == nil && e.Error != "" {
			return errors.New(e.Error)
		}
		return fmt.Errorf("HTTP %d", res.StatusCode)
	}
	if out != nil && len(data) > 0 {
		return json.Unmarshal(data, out)
	}
	return nil
}

func (c *Client) Check(ctx context.Context) error {
	return c.do(ctx, "GET", "/v1/sync?since=0&limit=1", nil, &SyncPage{})
}

func (c *Client) Sync(ctx context.Context, since int64) (SyncPage, error) {
	var p SyncPage
	err := c.do(ctx, "GET", fmt.Sprintf("/v1/sync?since=%d&limit=1000", since), nil, &p)
	return p, err
}

const searchPage = 60

type SearchFilter struct {
	CollectionID string
	Tag          string
	Favorite     bool
	Type         string
	Trashed      *bool
}

func (c *Client) Search(ctx context.Context, q string, f SearchFilter, offset int) ([]SearchHit, int, error) {
	v := url.Values{}
	v.Set("q", q)
	v.Set("limit", fmt.Sprint(searchPage))
	v.Set("offset", fmt.Sprint(offset))
	_, tz := time.Now().Zone()
	if tz != 0 {
		v.Set("tz", fmt.Sprint(tz/60))
	}
	if f.Trashed != nil {
		v.Set("trashed", fmt.Sprint(*f.Trashed))
	}
	if f.Type != "" {
		v.Set("type", f.Type)
	}
	if f.CollectionID != "" {
		v.Set("collectionId", f.CollectionID)
	}
	if f.Tag != "" {
		v.Set("tags", f.Tag)
	}
	if f.Favorite {
		v.Set("favorite", "true")
	}
	var out struct {
		Hits           []SearchHit `json:"hits"`
		EstimatedTotal int         `json:"estimatedTotal"`
	}
	err := c.do(ctx, "GET", "/v1/search?"+v.Encode(), nil, &out)
	return out.Hits, out.EstimatedTotal, err
}

type createBody struct {
	URL          string   `json:"url"`
	ID           string   `json:"id,omitempty"`
	Tags         []string `json:"tags,omitempty"`
	CollectionID *string  `json:"collectionId,omitempty"`
	Favorite     bool     `json:"favorite,omitempty"`
}

func (c *Client) Create(ctx context.Context, body createBody) (Bookmark, error) {
	var b Bookmark
	err := c.do(ctx, "POST", "/v1/bookmarks", body, &b)
	return b, err
}

func (c *Client) Bookmark(ctx context.Context, id string) (Bookmark, error) {
	var b Bookmark
	err := c.do(ctx, "GET", "/v1/bookmarks/"+id, nil, &b)
	return b, err
}

func (c *Client) Update(ctx context.Context, id string, p Patch) (Bookmark, error) {
	var b Bookmark
	err := c.do(ctx, "PATCH", "/v1/bookmarks/"+id, p, &b)
	return b, err
}

func (c *Client) Remove(ctx context.Context, id string) error {
	return c.do(ctx, "DELETE", "/v1/bookmarks/"+id, nil, nil)
}

func (c *Client) Refetch(ctx context.Context, id string) (Bookmark, error) {
	var b Bookmark
	err := c.do(ctx, "POST", "/v1/bookmarks/"+id+"/refetch", nil, &b)
	return b, err
}

func (c *Client) CreateCollection(ctx context.Context, name string) (Collection, error) {
	var col Collection
	err := c.do(ctx, "POST", "/v1/collections", map[string]string{"name": name}, &col)
	return col, err
}

func (c *Client) UpdateCollection(ctx context.Context, id string, patch map[string]any) (Collection, error) {
	var col Collection
	err := c.do(ctx, "PATCH", "/v1/collections/"+id, patch, &col)
	return col, err
}

func (c *Client) RemoveCollection(ctx context.Context, id string) error {
	return c.do(ctx, "DELETE", "/v1/collections/"+id, nil, nil)
}

func (c *Client) RenameTag(ctx context.Context, from, to string) error {
	return c.do(ctx, "POST", "/v1/tags/rename", map[string]string{"from": from, "to": to}, nil)
}

func (c *Client) RemoveTag(ctx context.Context, name string) error {
	return c.do(ctx, "DELETE", "/v1/tags/"+url.PathEscape(name), nil, nil)
}

func (c *Client) Settings(ctx context.Context) (SharedSettings, error) {
	var s SharedSettings
	err := c.do(ctx, "GET", "/v1/settings", nil, &s)
	return s, err
}

func (c *Client) UpdateSettings(ctx context.Context, s SharedSettings) (SharedSettings, error) {
	var out SharedSettings
	err := c.do(ctx, "PATCH", "/v1/settings", s, &out)
	return out, err
}

// Article is the saved text as Markdown, with its images' sizes and where
// to load them from (absolute URLs).
func (c *Client) Article(ctx context.Context, id string) (Article, error) {
	var r struct {
		Content *string        `json:"content"`
		Images  []ArticleImage `json:"images"`
	}
	if err := c.do(ctx, "GET", "/v1/bookmarks/"+id+"?content=markdown", nil, &r); err != nil {
		return Article{}, err
	}
	a := Article{Images: r.Images}
	if r.Content != nil {
		a.Markdown = *r.Content
	}
	server := normalizeServer(c.Login.Server)
	for i := range a.Images {
		if p := a.Images[i].Proxy; p != nil && *p != "" && strings.HasPrefix(*p, "/") {
			a.Images[i].Proxy = ptr(server + *p)
		}
	}
	return a, nil
}

func (c *Client) Highlights(ctx context.Context, id string) ([]Highlight, error) {
	var r struct {
		Items []Highlight `json:"items"`
	}
	err := c.do(ctx, "GET", "/v1/bookmarks/"+id+"/highlights", nil, &r)
	return r.Items, err
}

func (c *Client) AddHighlight(ctx context.Context, id string, q TextQuote) (Highlight, error) {
	var h Highlight
	err := c.do(ctx, "POST", "/v1/bookmarks/"+id+"/highlights", q, &h)
	return h, err
}

func (c *Client) RemoveHighlight(ctx context.Context, id string) error {
	return c.do(ctx, "DELETE", "/v1/highlights/"+id, nil, nil)
}

// Fetch downloads a picture (an article's, through the server's proxy when
// it's one of the server's paths), with the token only for the server.
func (c *Client) Fetch(ctx context.Context, u string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return nil, err
	}
	if server := normalizeServer(c.Login.Server); server != "" && strings.HasPrefix(u, server+"/") {
		req.Header.Set("authorization", "Bearer "+strings.TrimSpace(c.Login.Token))
	}
	req.Header.Set("user-agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15")
	res, err := c.HTTP.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode >= 300 {
		return nil, fmt.Errorf("HTTP %d", res.StatusCode)
	}
	return io.ReadAll(io.LimitReader(res.Body, 30<<20))
}
