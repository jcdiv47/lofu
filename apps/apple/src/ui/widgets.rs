//! Small pieces every screen uses: buttons, fields, a bookmark's icon, cover and meta line.

use rune::{Cursor, El, Icon, SurfaceFit, TextEdit, TextStyle, col, el, icon, row, text, text_input};

use crate::app::State;
use crate::library::parse_iso;
use crate::look::{Look, icons, ty};
use crate::model::Bookmark;

/// A square button with an icon, named for screen readers.
pub fn icon_button(i: &'static Icon, label: &str, l: &Look) -> El {
    icon_button_tinted(i, label, l.ink_soft, l)
}

pub fn icon_button_tinted(i: &'static Icon, label: &str, ink: rune::Color, l: &Look) -> El {
    row()
        .size(30.0, 30.0)
        .center()
        .radius(8.0)
        .role("button")
        .label(label)
        .help(label)
        .focusable(true)
        .cursor(Cursor::Pointer)
        .hover_fill(l.selected.alpha(0.7))
        .press_fill(l.selected)
        .child(icon(i, 17.0).color(ink))
}

/// A labelled button: `primary` in the stamp's red, otherwise quiet.
pub fn button(label: &str, primary: bool, l: &Look) -> El {
    let (fill, ink) = if primary { (l.stamp, rune::Color::WHITE) } else { (l.field, l.ink) };
    row()
        .h(32.0)
        .px(14.0)
        .center()
        .radius(8.0)
        .fill(fill)
        .role("button")
        .label(label)
        .focusable(true)
        .cursor(Cursor::Pointer)
        .hover_fill(if primary { l.stamp.mix(rune::Color::BLACK, 0.08) } else { l.selected })
        .press_scale(0.97)
        .child(text(label).font(ty::BUTTON).color(ink))
}

/// A one-line text field on the field colour.
pub fn field(edit: &TextEdit, placeholder: &str, l: &Look) -> El {
    field_styled(edit, placeholder, ty::UI, l)
}

pub fn field_styled(edit: &TextEdit, placeholder: &str, style: TextStyle, l: &Look) -> El {
    text_input(edit, style)
        .label(placeholder)
        .color(l.ink)
        .placeholder(placeholder, l.ink_faint)
        .caret(l.stamp, l.stamp.alpha(0.25))
        .min_h(34.0)
        .px(10.0)
        .py(8.0)
        .radius(8.0)
        .clip_rounded(8.0)
        .fill(l.field)
}

/// A bookmark's site icon, or its initial on the stamp when there's none.
pub fn favicon(s: &State, b: &Bookmark, size: f32, l: &Look) -> El {
    let url = b.favicon_url.as_deref().unwrap_or("");
    match s.images.get(&s.net, url) {
        Some(img) => el().size(size, size).radius(3.0).clip_rounded(3.0).pixels_fit(img.pixels(), SurfaceFit::Fit),
        None => {
            let initial = b.domain.trim_start_matches("www.").chars().next().unwrap_or('•').to_uppercase().to_string();
            row()
                .size(size, size)
                .radius(size * 0.25)
                .center()
                .fill(l.stamp_soft)
                .child(text(initial).font(TextStyle::new(size * 0.62, 700.0)).color(l.stamp))
        }
    }
}

/// The cover's URL: through the server's proxy when it gave one.
pub fn cover_url(s: &State, b: &Bookmark) -> Option<String> {
    let login = s.login.as_ref()?;
    match (&b.cover_proxy, &b.cover_url) {
        (Some(p), _) if !p.is_empty() => Some(login.url(p)),
        (_, Some(u)) if !u.is_empty() => Some(u.clone()),
        _ => None,
    }
}

/// A bookmark's cover at `w`×`h`, or `None` when it has none (or it failed to load).
pub fn cover(s: &State, b: &Bookmark, w: Option<f32>, h: f32, radius: f32, l: &Look) -> Option<El> {
    let url = cover_url(s, b)?;
    if s.images.failed(&url) {
        return None;
    }
    let mut e = el().h(h).radius(radius).clip_rounded(radius).fill(l.paper_deep);
    e = match w {
        Some(w) => e.w(w),
        None => e.w_full(),
    };
    Some(match s.images.get(&s.net, &url) {
        Some(img) => e.pixels_fit(img.pixels(), SurfaceFit::Fill),
        None => e,
    })
}

/// A catalog card for a bookmark without a cover: the site stamped over a rule, the excerpt
/// in serif under it.
pub fn catalog_card(b: &Bookmark, h: f32, l: &Look) -> El {
    let site = b.domain.trim_start_matches("www.").to_uppercase();
    let mut c = col()
        .w_full()
        .h(h)
        .padding(14.0)
        .gap(8.0)
        .radius(8.0)
        .fill(l.paper_deep)
        .clip_rounded(8.0)
        .child(text(site).font(ty::STAMP).color(l.stamp).truncate())
        .child(el().w_full().h(1.0).fill(l.stamp.alpha(0.5)));
    if let Some(x) = b.excerpt.as_deref().filter(|x| !x.trim().is_empty()) {
        c = c.child(text(one_line(x)).font(ty::EXCERPT).color(l.ink_soft).wrap().max_lines(((h - 50.0) / 19.0).max(1.0) as usize));
    }
    c
}

/// "5 Mar", "Yesterday", "3 h ago": when it was saved, from `unix` (now).
pub fn when(iso: &str, unix: f64) -> String {
    let Some((days, secs)) = parse_iso(iso) else { return String::new() };
    let then = days as f64 * 86_400.0 + secs;
    let ago = (unix - then).max(0.0);
    if ago < 60.0 {
        return "Just now".into();
    }
    if ago < 3600.0 {
        return format!("{} min ago", (ago / 60.0) as u32);
    }
    if ago < 86_400.0 {
        return format!("{} h ago", (ago / 3600.0) as u32);
    }
    let today = (unix / 86_400.0).floor() as i64;
    if today - days == 1 {
        return "Yesterday".into();
    }
    let (y, m, d) = civil(days);
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let (ny, _, _) = civil(today);
    if y == ny { format!("{d} {}", MONTHS[(m - 1) as usize]) } else { format!("{d} {} {y}", MONTHS[(m - 1) as usize]) }
}

/// Days since the epoch to (year, month, day).
fn civil(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (if m <= 2 { y + 1 } else { y }, m, d)
}

/// The meta line: site icon, site, collection, reading time, when it was saved.
pub fn meta_line(s: &State, b: &Bookmark, collection: bool, l: &Look) -> El {
    let mut parts = vec![b.domain.trim_start_matches("www.").to_owned()];
    if collection && let Some(name) = b.collection_id.as_deref().and_then(|c| s.lib.collection_name(c)) {
        parts.push(name.to_owned());
    }
    if let Some(m) = b.minutes().filter(|_| b.readable()) {
        parts.push(format!("{m} min"));
    }
    parts.push(when(&b.created_at, s.unix));
    let mut r = row().gap(6.0).center_y().min_w(0.0).child(favicon(s, b, 14.0, l));
    r = r.child(text(parts.join("  ·  ")).font(ty::SMALL).color(l.ink_faint).truncate());
    if b.favorite {
        r = r.child(icon(&icons::STAR_FILLED, 12.0).color(l.favorite));
    }
    let n = s.highlights(&b.id).len();
    if n > 0 {
        r = r.child(
            row()
                .gap(2.0)
                .center_y()
                .child(icon(&icons::HIGHLIGHTER, 12.0).color(l.ink_faint))
                .child(text(n.to_string()).font(ty::SMALL).color(l.ink_faint)),
        );
    }
    if b.content_status == crate::model::ContentStatus::Failed {
        r = r.child(text("Unreadable").font(ty::SMALL_MEDIUM).color(l.stamp));
    }
    r
}

/// Tags as small green words.
pub fn tags(b: &Bookmark, l: &Look) -> Option<El> {
    if b.tags.is_empty() {
        return None;
    }
    let shown: Vec<String> = b.tags.iter().take(6).map(|t| format!("#{t}")).collect();
    Some(text(shown.join("  ")).font(ty::SMALL_MEDIUM).color(l.tag).truncate())
}

/// A snippet from search, without its `<mark>` tags and with entities decoded.
pub fn plain_snippet(s: &str) -> String {
    let s = s.replace("<mark>", "").replace("</mark>", "");
    s.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&#39;", "'")
}

/// Text with its runs of whitespace (newlines too) as single spaces.
pub fn one_line(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// A thin rule.
pub fn rule(l: &Look) -> El {
    el().w_full().h(1.0).fill(l.rule_soft)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_read_as_people_say_them() {
        let now = 20_000.0 * 86_400.0 + 12.0 * 3600.0;
        assert_eq!(when("2024-10-04T11:30:00Z", now), "30 min ago");
        assert_eq!(when("2024-10-03T11:00:00Z", now), "Yesterday");
        assert_eq!(when("2024-03-05T11:00:00Z", now), "5 Mar");
        assert_eq!(when("2023-03-05T11:00:00Z", now), "5 Mar 2023");
    }

    #[test]
    fn snippets_lose_their_marks() {
        assert_eq!(plain_snippet("<mark>Rust</mark> &amp; Go"), "Rust & Go");
    }
}
