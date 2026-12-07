//! A bookmark's saved text: a head the app sets (site, title, meta, tags, note), then the
//! article's Markdown in the serif with its pictures and highlights, then its highlights listed.

use rune::{Cursor, El, ScrollSpec, Tx, col, el, icon, row, text};
use rune_kit::{Highlight, Markdown, MarkdownStyle, MissingImage};

use crate::actions;
use crate::anchor;
use crate::app::{ArticleState, State};
use crate::look::{Look, icons, ty};
use crate::model::Bookmark;
use crate::ui::widgets::{button, favicon, icon_button, icon_button_tinted, when};

/// The text column's width.
const MEASURE: f32 = 680.0;

fn markdown_style(l: &Look, phone: bool) -> MarkdownStyle {
    let body = if phone { ty::ARTICLE_PHONE } else { ty::ARTICLE };
    let serif = crate::look::SERIF;
    MarkdownStyle::neutral(l.dark)
        .text(l.ink)
        .muted(l.ink_soft)
        .link(l.stamp)
        .link_underline(l.stamp.alpha(0.4))
        .link_hover(l.stamp)
        .body_font(body)
        .heading_font(1, rune::TextStyle::new(body.size * 1.45, 600.0).family(serif).lh(body.size * 1.8))
        .heading_font(2, rune::TextStyle::new(body.size * 1.25, 600.0).family(serif).lh(body.size * 1.6))
        .heading_font(3, rune::TextStyle::new(body.size * 1.08, 600.0).family(serif).lh(body.size * 1.45))
        .heading_font(4, rune::TextStyle::new(body.size, 600.0).family(serif).lh(body.size * 1.4))
        .heading_color(l.ink)
        .paragraph_margin(0.0, body.size * 0.9)
        .inline_code_bg(l.paper_deep)
        .code_block(l.paper_deep, l.rule_soft)
        .code_block_font(rune::TextStyle::new(13.5, 400.0).mono().lh(20.0))
        .quote(l.stamp.alpha(0.6), 3.0, 16.0, l.ink_soft)
        .rule(l.rule)
        .selection(l.highlight.alpha(0.55))
        .highlight_bg(l.highlight.alpha(if l.dark { 0.75 } else { 0.85 }))
        .highlight_fg(None)
}

/// The head: the site in the stamp, the title, the meta line, tags and the note.
fn head(s: &State, b: &Bookmark, phone: bool, l: &Look) -> El {
    let site = b.domain.trim_start_matches("www.").to_uppercase();
    let mut meta = vec![b.domain.trim_start_matches("www.").to_owned()];
    if let Some(c) = b.collection_id.as_deref().and_then(|c| s.lib.collection_name(c)) {
        meta.push(c.to_owned());
    }
    if let Some(m) = b.minutes() {
        meta.push(format!("{m} min read"));
    }
    meta.push(when(&b.created_at, s.unix));
    let n = s.highlights(&b.id).len();
    if n > 0 {
        meta.push(format!("{n} highlight{}", if n == 1 { "" } else { "s" }));
    }
    let mut h = col()
        .w_full()
        .gap(12.0)
        .pb(22.0)
        .child(row().gap(8.0).center_y().child(favicon(s, b, 16.0, l)).child(text(site).font(ty::STAMP).color(l.stamp).truncate()))
        .child(
            text(b.title_or_url())
                .key("article-title")
                .font(if phone { ty::ARTICLE_TITLE_PHONE } else { ty::ARTICLE_TITLE })
                .color(l.ink)
                .wrap()
                .selectable(true),
        )
        .child(text(meta.join("  ·  ")).font(ty::SMALL_MEDIUM).color(l.ink_faint).wrap());
    if !b.tags.is_empty() {
        let mut t = row().gap(6.0).flex_wrap();
        for tag in &b.tags {
            t = t.child(
                row()
                    .h(22.0)
                    .px(8.0)
                    .center()
                    .radius(11.0)
                    .fill(l.tag.alpha(0.12))
                    .child(text(format!("#{tag}")).font(ty::SMALL_MEDIUM).color(l.tag)),
            );
        }
        h = h.child(t);
    }
    if let Some(note) = b.note.as_deref().filter(|n| !n.trim().is_empty()) {
        h = h.child(
            el().w_full()
                .pl(14.0)
                .py(4.0)
                .border_sides([0.0, 0.0, 0.0, 3.0], l.stamp)
                .child(text(note.trim()).font(ty::EXCERPT).color(l.ink_soft).wrap()),
        );
    }
    h.child(el().w(48.0).h(2.0).mt(6.0).fill(l.stamp))
}

/// An article the server couldn't read: why, and what to do instead.
fn unreadable(b: &Bookmark, why: &str, l: &Look) -> El {
    let id = b.id.clone();
    let id2 = b.id.clone();
    col()
        .key("unreadable")
        .w_full()
        .pt(48.0)
        .gap(14.0)
        .items_center()
        .child(icon(&icons::DOCUMENT, 36.0).color(l.ink_faint))
        .child(text("No saved text").font(ty::TITLE).color(l.ink_soft))
        .child(text(why.to_owned()).font(ty::UI).color(l.ink_faint).wrap().max_w(420.0).align(rune::Align::Center))
        .child(
            row()
                .gap(10.0)
                .pt(6.0)
                .child(
                    button("Try Reading It Again", true, l)
                        .key("refetch")
                        .on_press_tx(move |s: &mut State, tx: &mut Tx| actions::refetch(s, &id, tx)),
                )
                .child(
                    button("Open in Browser", false, l)
                        .key("open-original")
                        .on_press_tx(move |s: &mut State, tx: &mut Tx| actions::open_original(s, &id2, tx)),
                ),
        )
}

/// The highlights listed under the text, each with a button to remove it.
fn highlight_list(s: &State, b: &Bookmark, l: &Look) -> Option<El> {
    let list = s.highlights(&b.id);
    if list.is_empty() {
        return None;
    }
    let mut c = col()
        .w_full()
        .gap(10.0)
        .pt(36.0)
        .child(crate::ui::widgets::rule(l))
        .child(text("Highlights").font(ty::HEADING).color(l.ink_faint).mt(14.0));
    let md = match s.reader.as_ref().map(|r| &r.article) {
        Some(ArticleState::Ready { markdown, .. }) => Some(markdown.as_str()),
        _ => None,
    };
    for h in list {
        let placed = md.is_none_or(|m| anchor::locate(m, &h.quote, &h.prefix).is_some());
        let (bid, hid) = (b.id.clone(), h.id.clone());
        c = c.child(
            row()
                .key(format!("hl-{}", h.id))
                .w_full()
                .gap(10.0)
                .items_start()
                .child(el().w(3.0).h_full().min_h(20.0).radius(1.5).fill(l.highlight))
                .child(
                    col()
                        .grow(1.0)
                        .shrink()
                        .min_w(0.0)
                        .gap(2.0)
                        .child(text(h.quote.trim().to_owned()).font(ty::EXCERPT).color(l.ink_soft).wrap())
                        .child(text(if placed { "" } else { "Not in the saved text" }).font(ty::SMALL).color(l.ink_faint)),
                )
                .child(
                    icon_button(&icons::CLOSE, "Remove Highlight", l)
                        .key(format!("hl-remove-{}", h.id))
                        .size(24.0, 24.0)
                        .on_press(move |s: &mut State| actions::remove_highlight(s, &bid, &hid)),
                ),
        );
    }
    Some(c)
}

/// The article's text, highlights painted where their quotes are.
fn article(s: &State, b: &Bookmark, phone: bool, width: f32, l: &Look) -> El {
    let Some(r) = s.reader.as_ref() else { return el() };
    match &r.article {
        ArticleState::Loading => {
            col().key("loading").w_full().gap(14.0).pt(8.0).children(
                (0..6).map(|i| el().w_full().max_w(if i % 3 == 2 { 420.0 } else { 9999.0 }).h(14.0).radius(4.0).fill(l.paper_deep)),
            )
        }
        ArticleState::Unreadable(why) => unreadable(b, why, l),
        ArticleState::Failed(e) => unreadable(b, e, l),
        ArticleState::Ready { markdown, images } => {
            let hl: Vec<(std::ops::Range<usize>, Highlight)> = s
                .highlights(&b.id)
                .iter()
                .filter_map(|h| anchor::locate(markdown, &h.quote, &h.prefix))
                .map(|r| (r, Highlight::new()))
                .collect();
            let urls = images.clone();
            let net_images = std::rc::Rc::new(std::cell::RefCell::new(Vec::<(String, rune::Image)>::new()));
            // Pictures land through the app's cache; the Markdown asks by the source as written.
            let picks: Vec<(String, Option<rune::Image>)> =
                urls.iter().map(|(src, url)| (src.clone(), s.images.get(&s.net, url))).collect();
            drop(net_images);
            let found = std::rc::Rc::new(picks);
            let md = Markdown::new(markdown.clone())
                .style(markdown_style(l, phone).text_width(width))
                .highlights(hl)
                .selectable(true)
                .wrap_anywhere(true)
                .missing_image(MissingImage::AltText)
                .images(move |src| found.iter().find(|(s, _)| s == src).and_then(|(_, i)| i.clone()))
                .on_link_tx(|_s: &mut State, href: &str, tx: &mut Tx| {
                    let _ = tx.open_url(href);
                })
                .render(&markdown_style(l, phone).text_width(width));
            el().key("article-body").w_full().child(md).on_selection_change(|s: &mut State, change, tx| {
                let Some(r) = s.reader.as_mut() else { return };
                match change.selection().map(|t| t.text().to_owned()).filter(|t| !t.trim().is_empty()) {
                    Some(t) => {
                        r.selection = Some(t);
                        r.cleared_at = None;
                    }
                    None if r.selection.is_some() => {
                        let now = tx.clock();
                        r.cleared_at = Some(now);
                        tx.wake_at(now + crate::app::SELECTION_GRACE);
                    }
                    None => {}
                }
            })
        }
    }
}

/// The reader's toolbar items: highlight (while text is selected), favorite, browser, trash.
pub fn tools(s: &State, b: &Bookmark, l: &Look) -> El {
    let mut r = row().gap(4.0).center_y();
    let selected = s.reader.as_ref().is_some_and(|r| r.selection.is_some());
    if selected {
        r = r.child(
            row()
                .key("highlight-button")
                .h(30.0)
                .px(10.0)
                .gap(6.0)
                .center()
                .radius(15.0)
                .fill(l.highlight)
                .role("button")
                .label("Highlight")
                .cursor(Cursor::Pointer)
                .press_scale(0.96)
                .on_press(actions::highlight_selection)
                .child(icon(&icons::HIGHLIGHTER, 15.0).color(l.ink))
                .child(text("Highlight").font(ty::BUTTON).color(l.ink)),
        );
    }
    let id = b.id.clone();
    let (i1, i2, i3) = (id.clone(), id.clone(), id.clone());
    r = r
        .child(
            icon_button_tinted(
                if b.favorite { &icons::STAR_FILLED } else { &icons::STAR },
                if b.favorite { "Unfavorite" } else { "Favorite" },
                if b.favorite { l.favorite } else { l.ink_soft },
                l,
            )
            .key("favorite-button")
            .on_press(move |s: &mut State| actions::toggle_favorite(s, &i1)),
        )
        .child(
            icon_button(&icons::COMPASS, "Open in Browser", l)
                .key("browser-button")
                .on_press_tx(move |s: &mut State, tx: &mut Tx| actions::open_original(s, &i2, tx)),
        );
    r = if b.trashed {
        r.child(
            icon_button(&icons::UNDO, "Put Back", l)
                .key("restore-button")
                .on_press_tx(move |s: &mut State, tx: &mut Tx| actions::set_trashed(s, &i3, false, tx)),
        )
    } else {
        r.child(
            icon_button(&icons::TRASH, "Move to Trash", l)
                .key("trash-button")
                .on_press_tx(move |s: &mut State, tx: &mut Tx| actions::set_trashed(s, &i3, true, tx)),
        )
    };
    r.child(
        icon_button(&icons::MORE, "More", l)
            .key("more-button")
            .on_press_tx(move |s: &mut State, tx: &mut Tx| actions::bookmark_menu(s, &id, "more-button".into(), tx)),
    )
}

/// The reader's scrolling page; `width` is the room it has.
pub fn page(s: &State, b: &Bookmark, width: f32, phone: bool, l: &Look) -> El {
    let pad = if phone { 20.0 } else { 40.0 };
    let measure = (width - 2.0 * pad).clamp(200.0, MEASURE);
    let mut column = col().w_full().max_w(measure).child(head(s, b, phone, l)).child(article(s, b, phone, measure, l));
    if let Some(h) = highlight_list(s, b, l) {
        column = column.child(h);
    }
    col()
        .key(format!("reader-{}", b.id))
        .w_full()
        .grow(1.0)
        .min_h(0.0)
        .scroll(ScrollSpec::default())
        .child(col().w_full().items_center().px(pad).pt(if phone { 12.0 } else { 20.0 }).pb(80.0).child(column))
}

/// The reader on a wide window: its own bar with Back and the tools over the page.
pub fn wide(s: &State, b: &Bookmark, width: f32, titlebar: f32, lights: bool, l: &Look) -> El {
    let back = row()
        .key("back-button")
        .h(30.0)
        .pl(6.0)
        .pr(10.0)
        .gap(2.0)
        .center_y()
        .radius(8.0)
        .role("button")
        .label("Back")
        .cursor(Cursor::Pointer)
        .hover_fill(l.selected.alpha(0.7))
        .on_press_tx(|s: &mut State, tx: &mut Tx| actions::close_reader(s, tx))
        .child(icon(&icons::BACK, 17.0).color(l.ink_soft))
        .child(text(s.lib.source_title(&s.source)).font(ty::UI_MEDIUM).color(l.ink_soft).truncate().max_w(220.0));
    let bar = row()
        .key("reader-bar")
        .w_full()
        .pt(titlebar + 9.0)
        .pb(9.0)
        .pl(if lights { 84.0 } else { 16.0 })
        .pr(16.0)
        .gap(8.0)
        .center_y()
        .justify_between()
        .window_drag()
        .border_sides([0.0, 0.0, 1.0, 0.0], l.rule_soft)
        .child(back)
        .child(tools(s, b, l));
    col().key("reader").w_full().h_full().fill(l.paper).child(bar).child(page(s, b, width, false, l))
}
