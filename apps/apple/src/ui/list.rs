//! The bookmarks of a source, or a search's results: rows or cards, built only as they scroll
//! into view.

use std::rc::Rc;

use rune::{Cursor, El, GrowthSpec, PointerPress, ScrollSpec, Tx, col, el, icon, memo, row, text};

use crate::actions;
use crate::app::{State, ViewMode};
use crate::look::{Look, icons, ty};
use crate::ui::widgets::{catalog_card, cover, meta_line, plain_snippet, tags};

/// Cards are at least this wide; as many fit across as will.
const CARD_MIN: f32 = 250.0;
const CARD_GAP: f32 = 18.0;
const CARD_COVER: f32 = 140.0;
const CARD_H: f32 = 268.0;

fn snippet_of(s: &State, id: &str) -> Option<String> {
    let r = s.search.results.as_ref()?;
    r.hits.iter().find(|h| h.id == id)?.snippet.as_deref().map(plain_snippet)
}

/// What a row shows changes with these; a row rebuilds only when they do.
fn version(s: &State, id: &str) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    if let Some(b) = s.bookmark(id) {
        (b.updated_at.as_str(), b.favorite, b.trashed, &b.collection_id, b.content_status as u8, b.tags.len()).hash(&mut h);
    }
    s.highlights(id).len().hash(&mut h);
    s.lib.version.hash(&mut h);
    s.images.epoch.hash(&mut h);
    h.finish()
}

fn open(id: String) -> impl Fn(&mut State, &mut Tx) + 'static {
    move |s: &mut State, tx: &mut Tx| actions::open_bookmark(s, &id, tx)
}

fn context(id: String) -> impl Fn(&mut State, PointerPress, &mut Tx) + 'static {
    move |s: &mut State, at: PointerPress, tx: &mut Tx| actions::bookmark_menu(s, &id, at.into(), tx)
}

/// A bookmark as a row: meta line, title, excerpt (or search snippet), tags; the cover beside.
pub fn bookmark_row(s: &State, id: &str, phone: bool, l: &Look) -> El {
    let Some(b) = s.bookmark(id) else { return el().h(1.0) };
    let mut text_col = col().grow(1.0).shrink().min_w(0.0).gap(5.0);
    text_col = text_col.child(meta_line(s, b, !phone, l));
    text_col = text_col.child(text(b.title_or_url()).font(ty::ROW_TITLE).color(l.ink).wrap().max_lines(2));
    let excerpt = snippet_of(s, id).or_else(|| b.excerpt.clone()).filter(|x| !x.trim().is_empty());
    if let Some(x) = excerpt {
        text_col = text_col.child(text(crate::ui::widgets::one_line(&x)).font(ty::EXCERPT).color(l.ink_soft).wrap().max_lines(2));
    }
    if let Some(t) = tags(b, l) {
        text_col = text_col.child(t);
    }
    let (cw, ch) = if phone { (72.0, 72.0) } else { (112.0, 76.0) };
    let mut r = row().w_full().gap(14.0).items_start().child(text_col);
    if let Some(c) = cover(s, b, Some(cw), ch, 6.0, l) {
        r = r.child(c.mt(2.0));
    }
    let key = format!("row-{id}");
    col()
        .key(key.clone())
        .w_full()
        .px(if phone { 16.0 } else { 14.0 })
        .py(14.0)
        .radius(if phone { 0.0 } else { 10.0 })
        .hover_fill(l.card_hover.alpha(0.7))
        .press_fill(l.selected.alpha(0.6))
        .role("button")
        .label(b.title_or_url().to_owned())
        .focusable(true)
        .cursor(Cursor::Pointer)
        .on_press_tx(open(id.to_owned()))
        .on_secondary_press(context(id.to_owned()))
        .child(r)
}

/// A bookmark as a card: its cover (or a catalog card), title, meta line.
pub fn bookmark_card(s: &State, id: &str, w: f32, l: &Look) -> El {
    let Some(b) = s.bookmark(id) else { return el().w(w).h(CARD_H) };
    let top = cover(s, b, None, CARD_COVER, 8.0, l).unwrap_or_else(|| catalog_card(b, CARD_COVER, l));
    let mut body = col().w_full().px(12.0).pt(10.0).pb(12.0).gap(6.0).grow(1.0);
    body = body.child(text(b.title_or_url()).font(ty::CARD_TITLE).color(l.ink).wrap().max_lines(2));
    let excerpt = snippet_of(s, id).or_else(|| b.excerpt.clone()).filter(|x| !x.trim().is_empty());
    if let Some(x) = excerpt.filter(|_| cover_url_present(s, b)) {
        body = body.child(text(crate::ui::widgets::one_line(&x)).font(ty::SMALL).color(l.ink_soft).wrap().max_lines(2));
    }
    body = body.child(el().grow(1.0)).child(meta_line(s, b, false, l));
    col()
        .key(format!("card-{id}"))
        .w(w)
        .h(CARD_H)
        .radius(12.0)
        .fill(l.card)
        .border(1.0, l.rule_soft)
        .clip_rounded(12.0)
        .hover_fill(l.card_hover)
        .press_scale(0.985)
        .shadow(1.0, 3.0, rune::Color::BLACK.alpha(if l.dark { 0.25 } else { 0.05 }))
        .role("button")
        .label(b.title_or_url().to_owned())
        .focusable(true)
        .cursor(Cursor::Pointer)
        .on_press_tx(open(id.to_owned()))
        .on_secondary_press(context(id.to_owned()))
        .child(el().w_full().padding(6.0).pb(0.0).child(top))
        .child(body)
}

fn cover_url_present(s: &State, b: &crate::model::Bookmark) -> bool {
    crate::ui::widgets::cover_url(s, b).is_some_and(|u| !s.images.failed(&u))
}

/// Shown when the list has nothing.
fn empty(s: &State, l: &Look) -> El {
    let (title, why) = if s.searching() {
        match &s.search.results {
            Some(r) if r.loading => ("Searching…", String::new()),
            _ => ("Nothing found", "Try other words, or search everything from All Bookmarks.".to_owned()),
        }
    } else if !s.lib.loaded {
        ("Loading your library…", String::new())
    } else {
        ("Nothing here yet", "Bookmarks you save here show up in this list.".to_owned())
    };
    col()
        .key("empty")
        .w_full()
        .pt(120.0)
        .gap(8.0)
        .items_center()
        .child(text(title).font(ty::TITLE).color(l.ink_soft))
        .child(text(why).font(ty::UI).color(l.ink_faint))
}

/// The list itself, in a scroll view of its own: `width` is the room it has.
pub fn list(s: &State, width: f32, phone: bool, l: &Look) -> El {
    let ids: Rc<Vec<String>> = s.list_ids();
    let scroll_key = format!("list-{}-{}", s.source.key(), if s.searching() { "search" } else { "all" });
    if ids.is_empty() {
        return col().key(scroll_key).w_full().grow(1.0).min_h(0.0).child(empty(s, l));
    }
    let look = *l;
    let rows = match s.view {
        ViewMode::Cards if !phone => {
            let inner = (width - 2.0 * 28.0).max(CARD_MIN);
            let cols = (((inner + CARD_GAP) / (CARD_MIN + CARD_GAP)).floor() as usize).max(1);
            let w = (inner - CARD_GAP * (cols - 1) as f32) / cols as f32;
            let lines = ids.len().div_ceil(cols);
            let (ids_k, ids_b) = (ids.clone(), ids.clone());
            col().key("cards").w_full().px(28.0).pt(8.0).pb(40.0).growth(GrowthSpec::default()).virtual_rows(
                lines,
                CARD_H + CARD_GAP,
                move |_: &State, i| format!("line-{}-{}", cols, ids_k.get(i * cols).map_or("", String::as_str)).into(),
                move |s: &State, i| {
                    let mut r = row().w_full().gap(CARD_GAP).pb(CARD_GAP);
                    for id in ids_b.iter().skip(i * cols).take(cols) {
                        let v = version(s, id);
                        let id2 = id.clone();
                        r = r.child(memo(format!("c-{id}-{}", w as u32), (v, look.dark, w as u32), move || {
                            bookmark_card(s, &id2, w, &look)
                        }));
                    }
                    r
                },
            )
        }
        _ => {
            let (ids_k, ids_b) = (ids.clone(), ids.clone());
            let pad = if phone { 0.0 } else { 14.0 };
            col().key("rows").w_full().px(pad).pt(4.0).pb(40.0).growth(GrowthSpec::default()).virtual_rows(
                ids.len(),
                118.0,
                move |_: &State, i| ids_k[i].clone().into(),
                move |s: &State, i| {
                    let id = &ids_b[i];
                    let v = version(s, id);
                    let line = el()
                        .w_full()
                        .pl(if phone { 16.0 } else { 14.0 })
                        .pr(if phone { 0.0 } else { 14.0 })
                        .child(crate::ui::widgets::rule(&look));
                    memo(format!("r-{id}"), (v, look.dark, phone), || col().w_full().child(bookmark_row(s, id, phone, &look)).child(line))
                },
            )
        }
    };
    col().key(scroll_key).w_full().grow(1.0).min_h(0.0).scroll(ScrollSpec::default()).child(rows)
}

/// The list's title: the source, or what a search covers.
pub fn title(s: &State) -> String {
    match (&s.source, s.searching()) {
        (_, false) => s.lib.source_title(&s.source),
        (crate::library::Source::All, true) => "Search".to_owned(),
        (src, true) => format!("Search in {}", s.lib.source_title(src)),
    }
}

/// The list's header on wide windows: the source's title and count, search, the view and +.
pub fn header(s: &State, titlebar: f32, lights: bool, l: &Look) -> El {
    let title = title(s);
    let count = if s.searching() {
        match &s.search.results {
            Some(r) if r.loading && r.hits.is_empty() => "Searching…".to_owned(),
            Some(r) if r.here => format!("{} on this device", r.hits.len()),
            Some(r) => format!("{} found", r.total.map_or(r.hits.len() as u64, |t| t.max(r.hits.len() as u64))),
            None => "Searching…".to_owned(),
        }
    } else {
        let n = s.lib.count(&s.source);
        format!("{n} bookmark{}", if n == 1 { "" } else { "s" })
    };
    let search = crate::ui::widgets::field(&s.search.edit, "Search", l)
        .key("search")
        .w(240.0)
        .on_edit(|s: &mut State| &mut s.search.edit)
        .on_input_change(actions::search_changed)
        .on_submit(|s: &mut State, _| {
            s.search.due = None;
            actions::run_search(s);
        })
        .on_escape(|s: &mut State, tx: &mut Tx| {
            actions::clear_search(s);
            tx.blur();
        });
    let search = row()
        .gap(0.0)
        .center_y()
        .child(row().pl(10.0).h(34.0).center_y().radius(8.0).child(icon(&icons::SEARCH, 15.0).color(l.ink_faint)))
        .child(search.pl(4.0))
        .fill(l.field)
        .radius(8.0);
    let view_toggle = {
        let cards = s.view == ViewMode::Cards;
        crate::ui::widgets::icon_button(
            if cards { &icons::LIST } else { &icons::GRID },
            if cards { "Show as List" } else { "Show as Cards" },
            l,
        )
        .key("view-toggle")
        .on_press(|s: &mut State| s.view = if s.view == ViewMode::Cards { ViewMode::List } else { ViewMode::Cards })
    };
    let add = row()
        .key("add-button")
        .size(32.0, 32.0)
        .center()
        .radius(16.0)
        .fill(l.stamp)
        .role("button")
        .label("New Bookmark")
        .help("New Bookmark (⌘N)")
        .cursor(Cursor::Pointer)
        .press_scale(0.94)
        .on_press(|s: &mut State| crate::ui::dialogs::open_add(s))
        .child(icon(&icons::PLUS, 18.0).color(rune::Color::WHITE));
    row()
        .key("list-header")
        .w_full()
        .pt(titlebar + 30.0)
        .pb(14.0)
        .pl(if lights { 88.0 } else { 28.0 })
        .pr(28.0)
        .gap(14.0)
        .center_y()
        .window_drag()
        .child(
            col()
                .grow(1.0)
                .shrink()
                .min_w(0.0)
                .gap(2.0)
                .child(text(title).font(ty::LARGE_TITLE).color(l.ink).truncate())
                .child(text(count).font(ty::SMALL_MEDIUM).color(l.ink_faint)),
        )
        .child(search)
        .child(view_toggle)
        .child(add)
}
