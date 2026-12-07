//! Phones: a navigation stack opening on the Library (its sources in inset groups, a large
//! serif title, search and + at the foot), then a source's bookmarks, then the reader.

use rune::{Cursor, Cx, El, Icon, ScrollSpec, Tx, col, el, icon, row, text};
use rune_kit::shell::{NavigationPage, NavigationStack};
use rune_kit::{Kit, PaletteSeed};

use crate::actions;
use crate::app::{Dialog, Page, State};
use crate::library::Source;
use crate::look::{Look, icons, ty};
use crate::model::Kind;
use crate::ui::{list, reader, widgets};

fn group(rows: Vec<El>, l: &Look) -> El {
    let n = rows.len();
    let mut g = col().w_full().radius(12.0).fill(l.card).clip_rounded(12.0);
    for (i, r) in rows.into_iter().enumerate() {
        g = g.child(r);
        if i + 1 < n {
            g = g.child(el().w_full().pl(50.0).child(el().w_full().h(1.0).fill(l.rule_soft)));
        }
    }
    g
}

fn source_row(s: &State, source: Source, i: &'static Icon, label: String, l: &Look) -> El {
    let count = s.lib.count(&source);
    let src = source.clone();
    row()
        .key(format!("home-{}", source.key()))
        .w_full()
        .h(46.0)
        .pl(14.0)
        .pr(12.0)
        .gap(14.0)
        .center_y()
        .role("button")
        .label(label.clone())
        .cursor(Cursor::Pointer)
        .press_fill(l.selected)
        .on_press_tx(move |s: &mut State, tx: &mut Tx| {
            actions::clear_search(s);
            actions::open_source(s, src.clone(), tx);
        })
        .child(icon(i, 20.0).color(l.stamp))
        .child(text(label).font(ty::BODY).color(l.ink).truncate().grow(1.0))
        .child(text(count.to_string()).font(ty::UI.features("'tnum' 1")).color(l.ink_faint))
        .child(icon(&icons::FORWARD, 14.0).color(l.ink_faint))
}

fn section(title: &str, l: &Look) -> El {
    text(title.to_owned()).font(ty::HEADING).color(l.ink_faint).pl(16.0).pt(22.0).pb(8.0)
}

fn home(s: &State, l: &Look) -> El {
    let mut c = col().w_full().px(16.0).pb(120.0);
    c = c.child(text("Library").font(ty::LARGE_TITLE).color(l.ink).pt(4.0).pb(14.0));
    c = c.child(group(
        vec![
            source_row(s, Source::All, &icons::LIBRARY, "All Bookmarks".into(), l),
            source_row(s, Source::Unsorted, &icons::INBOX, "Unsorted".into(), l),
            source_row(s, Source::Favorites, &icons::STAR, "Favorites".into(), l),
            source_row(s, Source::Highlights, &icons::HIGHLIGHTER, "Highlights".into(), l),
        ],
        l,
    ));
    if !s.lib.collections.is_empty() {
        c = c.child(section("Collections", l));
        c = c.child(group(
            s.lib
                .collections
                .iter()
                .map(|col| source_row(s, Source::Collection(col.id.clone()), &icons::FOLDER, col.name.clone(), l))
                .collect(),
            l,
        ));
    }
    let kinds: Vec<El> = Kind::ALL
        .into_iter()
        .filter(|k| s.lib.count(&Source::Kind(*k)) > 0)
        .map(|k| source_row(s, Source::Kind(k), icons::kind(k), k.plural().into(), l))
        .collect();
    if !kinds.is_empty() {
        c = c.child(section("Kinds", l)).child(group(kinds, l));
    }
    let tags = s.lib.tags();
    if !tags.is_empty() {
        c = c.child(section("Tags", l));
        c = c.child(group(
            tags.iter().take(30).map(|(t, _)| source_row(s, Source::Tag(t.clone()), &icons::HASH, t.clone(), l)).collect(),
            l,
        ));
    }
    c = c.child(el().h(22.0)).child(group(vec![source_row(s, Source::Trash, &icons::TRASH, "Trash".into(), l)], l));
    let line = if s.sync.offline {
        "Offline: showing what's on this device".to_owned()
    } else if s.sync.running {
        "Syncing…".to_owned()
    } else {
        s.sync.last.map(|t| format!("Synced {}", widgets::when(&crate::ui::sidebar::iso_of(t), s.unix).to_lowercase())).unwrap_or_default()
    };
    c = c.child(text(line).font(ty::SMALL).color(l.ink_faint).pt(10.0).pl(16.0));
    col().key("home-scroll").w_full().grow(1.0).min_h(0.0).scroll(ScrollSpec::default()).child(c)
}

/// The search capsule and + floating at the foot.
fn foot(s: &State, safe_bottom: f32, l: &Look) -> El {
    let search = widgets::field(&s.search.edit, "Search", l)
        .key("phone-search")
        .grow(1.0)
        .shrink()
        .min_w(0.0)
        .fill(rune::Color::TRANSPARENT)
        .on_edit(|s: &mut State| &mut s.search.edit)
        .on_input_change(|s: &mut State, tx: &mut Tx| {
            actions::search_changed(s, tx);
            if !matches!(s.nav.top(), Page::List) && s.searching() {
                if matches!(s.nav.top(), Page::Home) {
                    s.source = Source::All;
                }
                s.nav.push_at(Page::List, tx.clock());
            }
        })
        .on_submit(|s: &mut State, tx: &mut Tx| {
            s.search.due = None;
            actions::run_search(s);
            tx.blur();
        });
    let capsule = row()
        .grow(1.0)
        .h(46.0)
        .pl(14.0)
        .pr(6.0)
        .center_y()
        .radius(23.0)
        .fill(l.card)
        .border(1.0, l.rule_soft)
        .shadow(4.0, 16.0, rune::Color::BLACK.alpha(if l.dark { 0.4 } else { 0.1 }))
        .child(icon(&icons::SEARCH, 17.0).color(l.ink_faint))
        .child(search);
    let searching = s.searching();
    let plus = row()
        .key("phone-add")
        .size(46.0, 46.0)
        .center()
        .radius(23.0)
        .fill(if searching { l.card } else { l.stamp })
        .border(if searching { 1.0 } else { 0.0 }, l.rule_soft)
        .shadow(4.0, 16.0, rune::Color::BLACK.alpha(if l.dark { 0.4 } else { 0.12 }))
        .role("button")
        .label(if searching { "End Search" } else { "New Bookmark" })
        .press_scale(0.92)
        .on_press_tx(|s: &mut State, tx: &mut Tx| {
            if s.searching() {
                actions::clear_search(s);
                tx.blur();
            } else {
                crate::ui::dialogs::open_add(s);
            }
        })
        .child(icon(if searching { &icons::CLOSE } else { &icons::PLUS }, 22.0).color(if searching { l.ink } else { rune::Color::WHITE }));
    row()
        .key("phone-foot")
        .pin(Some(16.0), None, Some(16.0), Some(safe_bottom.max(12.0) + 4.0))
        .gap(10.0)
        .center_y()
        .child(capsule)
        .child(plus)
}

fn kit(l: &Look) -> Kit {
    let mut k = Kit::from_palette(PaletteSeed { bg: l.paper, fg: l.ink, accent: l.stamp });
    k.c.text_base = l.ink;
    k
}

fn bar_button(i: &'static Icon, label: &str, ink: rune::Color, l: &Look) -> El {
    row().size(40.0, 40.0).center().radius(20.0).role("button").label(label).press_fill(l.selected).child(icon(i, 20.0).color(ink))
}

pub fn view(s: &State, cx: &mut Cx<State>, l: &Look) -> El {
    let [top, right, bottom, left] = cx.safe_area();
    let (w, _) = cx.window_size();
    let k = kit(l);
    let look = *l;
    let width = w - left - right;
    let stack = NavigationStack::new("pages", &s.nav)
        .with_cx(cx)
        .safe_area([top, right, bottom, left])
        .default_back_label("Back")
        .bind(|s: &mut State| &mut s.nav)
        .on_pop(|s: &mut State, page: &Page, _tx: &mut Tx| {
            if matches!(page, Page::Reader(_)) {
                s.reader = None;
            }
        })
        .page(move |page: &Page| match page {
            Page::Home => {
                NavigationPage::new("home", "", home(s, &look)).hide_back_button(true).background(look.paper).bar_fill(look.paper).trailing(
                    bar_button(&icons::GEAR, "Settings", look.stamp, &look)
                        .key("phone-settings")
                        .on_press(|s: &mut State| s.dialog = Some(Dialog::Settings)),
                )
            }
            Page::List => {
                let title = crate::ui::list::title(s);
                let body = col().w_full().h_full().child(list::list(s, width, true, &look));
                NavigationPage::new("list", title, body).back_label("Library").background(look.paper).bar_fill(look.paper)
            }
            Page::Reader(id) => match s.bookmark(id) {
                Some(b) => {
                    let id2 = id.clone();
                    let fav = b.favorite;
                    let i1 = id.clone();
                    NavigationPage::new(format!("reader-{id}"), "", reader::page(s, b, width, true, &look))
                        .back_label(crate::ui::list::title(s))
                        .background(look.paper)
                        .bar_fill(look.paper)
                        .trailing(
                            bar_button(
                                if fav { &icons::STAR_FILLED } else { &icons::STAR },
                                if fav { "Unfavorite" } else { "Favorite" },
                                if fav { look.favorite } else { look.stamp },
                                &look,
                            )
                            .key("phone-favorite")
                            .on_press(move |s: &mut State| actions::toggle_favorite(s, &i1)),
                        )
                        .trailing(
                            bar_button(&icons::MORE, "More", look.stamp, &look)
                                .key("phone-more")
                                .on_press(move |s: &mut State| s.dialog = Some(Dialog::Actions(id2.clone()))),
                        )
                }
                None => NavigationPage::new("gone", "", el()),
            },
        })
        .build(&k);
    let mut root = col().key("phone").w_full().h_full().fill(l.paper).child(stack);
    let reading = matches!(s.nav.top(), Page::Reader(_));
    if !reading {
        root = root.child(foot(s, bottom, l));
    } else if s.reader.as_ref().is_some_and(|r| r.selection.is_some()) {
        root = root.child(
            row().key("phone-highlight-host").pin(Some(0.0), None, Some(0.0), Some(bottom.max(12.0) + 8.0)).justify_center().child(
                row()
                    .key("phone-highlight")
                    .h(44.0)
                    .px(18.0)
                    .gap(8.0)
                    .center()
                    .radius(22.0)
                    .fill(l.highlight)
                    .shadow(4.0, 16.0, rune::Color::BLACK.alpha(0.15))
                    .role("button")
                    .label("Highlight")
                    .press_scale(0.95)
                    .on_press(actions::highlight_selection)
                    .child(icon(&icons::HIGHLIGHTER, 18.0).color(l.ink))
                    .child(text("Highlight").font(ty::BUTTON).color(l.ink)),
            ),
        );
    }
    root
}
