//! The sidebar of wide windows (the Mac, an iPad): the library's sources with their counts,
//! collections, the kinds of page and tags under headings that fold, the Trash and the sync line.

use rune::{Cursor, El, Icon, ScrollSpec, Tx, col, el, icon, row, text};

use crate::actions;
use crate::app::{Dialog, State};
use crate::library::Source;
use crate::look::{Look, icons, ty};
use crate::model::Kind;
use crate::ui::widgets::{icon_button, when};

pub const WIDTH: f32 = 248.0;

fn source_row(s: &State, source: Source, i: &'static Icon, label: String, l: &Look) -> El {
    let count = s.lib.count(&source);
    let selected = s.source == source && s.reader.is_none() && !s.searching();
    let selected_dim = s.source == source;
    let key = format!("src-{}", source.key());
    let fill = if selected || selected_dim { l.selected } else { rune::Color::TRANSPARENT };
    let ink = if selected_dim { l.ink } else { l.ink_soft };
    let src = source.clone();
    row()
        .key(key)
        .w_full()
        .h(30.0)
        .px(10.0)
        .gap(9.0)
        .center_y()
        .radius(7.0)
        .fill(fill)
        .hover_fill(if selected_dim { l.selected } else { l.selected.alpha(0.55) })
        .role("button")
        .label(label.clone())
        .focusable(true)
        .cursor(Cursor::Pointer)
        .on_press_tx(move |s: &mut State, tx: &mut Tx| {
            actions::clear_search(s);
            actions::open_source(s, src.clone(), tx);
        })
        .child(icon(i, 16.0).color(if selected_dim { l.stamp } else { l.ink_faint }))
        .child(text(label).font(if selected_dim { ty::UI_MEDIUM } else { ty::UI }).color(ink).truncate().grow(1.0))
        .child(text(if count > 0 { count.to_string() } else { String::new() }).font(ty::SMALL.features("'tnum' 1")).color(l.ink_faint))
}

fn heading(title: &str, folded: bool, toggle: fn(&mut State), action: Option<El>, l: &Look) -> El {
    let mut r = row().w_full().h(26.0).pl(10.0).pr(4.0).mt(14.0).center_y().gap(4.0).child(
        row()
            .grow(1.0)
            .h_full()
            .gap(4.0)
            .center_y()
            .role("button")
            .label(format!("{title}, {}", if folded { "folded" } else { "open" }))
            .cursor(Cursor::Pointer)
            .on_press(move |s: &mut State| toggle(s))
            .child(text(title).font(ty::HEADING).color(l.ink_faint))
            .child(icon(if folded { &icons::FORWARD } else { &icons::CHEVRON_DOWN }, 11.0).color(l.ink_faint)),
    );
    if let Some(a) = action {
        r = r.child(a);
    }
    r
}

/// The sync line at the foot: quiet while all's well.
fn sync_line(s: &State, l: &Look) -> El {
    let (msg, ink) = if s.sync.running && !s.lib.loaded {
        ("Loading your library…".to_owned(), l.ink_faint)
    } else if s.sync.running {
        ("Syncing…".to_owned(), l.ink_faint)
    } else if s.sync.offline {
        ("Offline: showing what's on this device".to_owned(), l.stamp)
    } else if let Some(e) = &s.sync.error {
        (format!("Sync failed: {e}"), l.stamp)
    } else if let Some(t) = s.sync.last {
        let iso = iso_of(t);
        (format!("Synced {}", when(&iso, s.unix).to_lowercase()), l.ink_faint)
    } else {
        (String::new(), l.ink_faint)
    };
    row()
        .key("sync-line")
        .w_full()
        .min_h(22.0)
        .px(10.0)
        .gap(6.0)
        .center_y()
        .role("button")
        .label("Sync now")
        .cursor(Cursor::Pointer)
        .on_press(|s: &mut State| s.sync_now())
        .child(text(msg).font(ty::SMALL).color(ink).wrap().grow(1.0))
}

/// Unix seconds to an ISO time, for `when`.
pub fn iso_of(t: f64) -> String {
    let days = (t / 86_400.0).floor() as i64;
    let secs = t - days as f64 * 86_400.0;
    let (h, m, sec) = ((secs / 3600.0) as u32, ((secs % 3600.0) / 60.0) as u32, (secs % 60.0) as u32);
    let (y, mo, d) = {
        // Inverse of days_from_civil.
        let z = days + 719_468;
        let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
        let doe = z - era * 146_097;
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = if mp < 10 { mp + 3 } else { mp - 9 };
        (yoe + era * 400 + i64::from(m <= 2), m, d)
    };
    format!("{y:04}-{mo:02}-{d:02}T{h:02}:{m:02}:{sec:02}Z")
}

pub fn view(s: &State, titlebar: f32, l: &Look) -> El {
    let mut list = col().w_full().gap(1.0).px(10.0).pb(12.0);
    list = list
        .child(source_row(s, Source::All, &icons::LIBRARY, "All Bookmarks".into(), l))
        .child(source_row(s, Source::Unsorted, &icons::INBOX, "Unsorted".into(), l))
        .child(source_row(s, Source::Favorites, &icons::STAR, "Favorites".into(), l))
        .child(source_row(s, Source::Highlights, &icons::HIGHLIGHTER, "Highlights".into(), l));

    let add = icon_button(&icons::PLUS, "New Collection", l).key("new-collection").size(22.0, 22.0).on_press(|s: &mut State| {
        s.name = rune::TextEdit::new("");
        s.dialog = Some(Dialog::NewCollection);
    });
    list = list.child(heading("Collections", s.collections_folded, |s| s.collections_folded = !s.collections_folded, Some(add), l));
    if !s.collections_folded {
        for c in &s.lib.collections {
            list = list.child(source_row(s, Source::Collection(c.id.clone()), &icons::FOLDER, c.name.clone(), l));
        }
    }
    list = list.child(heading("Kinds", s.kinds_folded, |s| s.kinds_folded = !s.kinds_folded, None, l));
    if !s.kinds_folded {
        for k in Kind::ALL {
            if s.lib.count(&Source::Kind(k)) > 0 {
                list = list.child(source_row(s, Source::Kind(k), icons::kind(k), k.plural().into(), l));
            }
        }
    }
    let tags = s.lib.tags();
    list = list.child(heading("Tags", s.tags_folded, |s| s.tags_folded = !s.tags_folded, None, l));
    if !s.tags_folded {
        for (t, _) in tags.iter() {
            list = list.child(source_row(s, Source::Tag(t.clone()), &icons::HASH, t.clone(), l));
        }
    }

    let top = row()
        .w_full()
        .h(titlebar + 86.0)
        .pt(titlebar + 40.0)
        .px(20.0)
        .center_y()
        .justify_between()
        .window_drag()
        .child(text("lofu").font(ty::WORDMARK).color(l.ink))
        .child(icon_button(&icons::GEAR, "Settings", l).key("settings-button").on_press(|s: &mut State| s.dialog = Some(Dialog::Settings)));
    let foot = col()
        .w_full()
        .px(10.0)
        .pt(6.0)
        .pb(12.0)
        .gap(4.0)
        .border_sides([1.0, 0.0, 0.0, 0.0], l.rule_soft)
        .child(source_row(s, Source::Trash, &icons::TRASH, "Trash".into(), l))
        .child(sync_line(s, l));

    col()
        .key("sidebar")
        .w(WIDTH)
        .h_full()
        .fill(l.sidebar)
        .border_sides([0.0, 1.0, 0.0, 0.0], l.rule_soft)
        .child(top)
        .child(col().key("sidebar-scroll").w_full().grow(1.0).min_h(0.0).scroll(ScrollSpec::default()).child(list))
        .child(foot)
}

#[allow(dead_code)]
fn spacer() -> El {
    el().grow(1.0)
}

#[cfg(test)]
mod tests {
    #[test]
    fn unix_times_become_iso() {
        assert_eq!(super::iso_of(0.0), "1970-01-01T00:00:00Z");
        assert_eq!(super::iso_of(1_782_641_143.0), "2026-06-28T10:05:43Z");
    }
}
