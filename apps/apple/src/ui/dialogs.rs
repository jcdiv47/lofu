//! Dialogs over the page: New Bookmark, New Collection, Settings, Delete Forever, and a
//! phone's actions for a bookmark. A card in the middle on wide windows, a sheet from the
//! bottom on phones.

use rune::{Cursor, El, Icon, ScrollSpec, TextEdit, Transition, Tx, col, el, icon, row, text};

use crate::actions;
use crate::app::{Dialog, State};
use crate::look::{Look, icons, ty};
use crate::ui::widgets::{button, field, when};

pub fn open_add(s: &mut State) {
    s.add = TextEdit::new("");
    s.add_error = None;
    s.add_busy = false;
    s.dialog = Some(Dialog::Add);
}

fn close(s: &mut State) {
    s.dialog = None;
}

/// A dialog's frame: a title, its body, and buttons at the foot.
fn frame(title: &str, body: El, buttons: El, phone: bool, safe_bottom: f32, l: &Look) -> El {
    let card = col()
        .key("dialog-card")
        .w_full()
        .max_w(if phone { 9999.0 } else { 440.0 })
        .padding(22.0)
        .pb(if phone { 22.0 + safe_bottom } else { 22.0 })
        .gap(16.0)
        .fill(l.card)
        .radius(if phone { 0.0 } else { 14.0 })
        .shadow(12.0, 40.0, rune::Color::BLACK.alpha(if l.dark { 0.5 } else { 0.18 }))
        .role("dialog")
        .label(title)
        .child(text(title).font(ty::TITLE).color(l.ink))
        .child(body)
        .child(buttons);
    let card = if phone { card.radius(18.0).pb(22.0 + safe_bottom) } else { card };
    let host = col()
        .key("dialog")
        .pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0))
        .fill(l.scrim)
        .modal(true, close)
        .on_escape(|s: &mut State, _| close(s))
        .transition(Transition::opacity());
    if phone { host.justify_end().child(card) } else { host.center().padding(24.0).child(card) }
}

fn buttons(cancel: &str, ok: Option<(&str, El)>, l: &Look) -> El {
    let mut r = row().w_full().gap(10.0).justify_end().child(button(cancel, false, l).key("dialog-cancel").on_press(close));
    if let Some((_, b)) = ok {
        r = r.child(b);
    }
    r
}

fn add(s: &State, phone: bool, safe: f32, l: &Look) -> El {
    let mut body = col().w_full().gap(8.0).child(
        field(&s.add, "https://…", l)
            .key("add-url")
            .w_full()
            .on_edit(|s: &mut State| &mut s.add)
            .on_submit(|s: &mut State, _| actions::save_bookmark(s))
            .on_mount(|_: &mut State, tx: &mut Tx| tx.focus("add-url", false)),
    );
    let hint = match &s.add_error {
        Some(e) => text(e.clone()).font(ty::SMALL).color(l.stamp).wrap(),
        None => match actions::extract_url(&s.add.text) {
            Some(u) if u != s.add.text.trim() => text(format!("Saves {u}")).font(ty::SMALL).color(l.ink_faint).truncate(),
            _ => text("Paste a link, or text with a link in it.").font(ty::SMALL).color(l.ink_faint),
        },
    };
    body = body.child(hint);
    let save_label = if s.add_busy { "Saving…" } else { "Save" };
    let save = button(save_label, true, l).key("dialog-ok").on_press(actions::save_bookmark);
    frame("New Bookmark", body, buttons("Cancel", Some((save_label, save)), l), phone, safe, l)
}

fn new_collection(s: &State, phone: bool, safe: f32, l: &Look) -> El {
    let body = field(&s.name, "Name", l)
        .key("collection-name")
        .w_full()
        .on_edit(|s: &mut State| &mut s.name)
        .on_submit(|s: &mut State, _| actions::make_collection(s))
        .on_mount(|_: &mut State, tx: &mut Tx| tx.focus("collection-name", false));
    let ok = button("Create", true, l).key("dialog-ok").on_press(actions::make_collection);
    frame("New Collection", body, buttons("Cancel", Some(("Create", ok)), l), phone, safe, l)
}

fn setting_row(label: &str, value: String, l: &Look) -> El {
    row()
        .w_full()
        .gap(12.0)
        .py(6.0)
        .center_y()
        .child(text(label.to_owned()).font(ty::UI).color(l.ink_soft).w(110.0))
        .child(text(value).font(ty::UI_MEDIUM).color(l.ink).grow(1.0).shrink().min_w(0.0).truncate())
}

fn settings(s: &State, phone: bool, safe: f32, l: &Look) -> El {
    let server = s.login.as_ref().map(|l| l.server.clone()).unwrap_or_default();
    let token = s.login.as_ref().map(|l| format!("{}…", l.token.chars().take(8).collect::<String>())).unwrap_or_default();
    let total = s.lib.count(&crate::library::Source::All);
    let last = match (s.sync.running, s.sync.last) {
        (true, _) => "Syncing…".to_owned(),
        (_, Some(t)) => when(&crate::ui::sidebar::iso_of(t), s.unix),
        _ => "Not yet".to_owned(),
    };
    let status = if s.sync.offline {
        "Offline".to_owned()
    } else if let Some(e) = &s.sync.error {
        e.clone()
    } else {
        "Connected".to_owned()
    };
    let body = col()
        .w_full()
        .gap(2.0)
        .child(text("Connection").font(ty::HEADING).color(l.ink_faint).pb(4.0))
        .child(setting_row("Server", server, l))
        .child(setting_row("Token", token, l))
        .child(setting_row("Status", status, l))
        .child(setting_row("Library", format!("{total} bookmarks, {} collections", s.lib.collections.len()), l))
        .child(setting_row("Last sync", last, l))
        .child(text("lofu for macOS and iOS, made with Rune").font(ty::SMALL).color(l.ink_faint).pt(12.0));
    let foot = row()
        .w_full()
        .gap(10.0)
        .child(
            button("Sign Out…", false, l)
                .key("sign-out")
                .on_press(|s: &mut State| s.dialog = Some(Dialog::ConfirmDelete("__sign_out__".into()))),
        )
        .child(el().grow(1.0))
        .child(button("Sync Now", false, l).key("sync-now").on_press(|s: &mut State| s.sync_now()))
        .child(button("Done", true, l).key("dialog-ok").on_press(close));
    frame("Settings", body, foot, phone, safe, l)
}

fn confirm(s: &State, id: &str, phone: bool, safe: f32, l: &Look) -> El {
    if id == "__sign_out__" {
        let body = text("lofu forgets this server, its token and everything kept on this device.").font(ty::UI).color(l.ink_soft).wrap();
        let ok = button("Sign Out", true, l).key("dialog-ok").on_press(|s: &mut State| s.sign_out());
        return frame("Sign out?", body, buttons("Cancel", Some(("Sign Out", ok)), l), phone, safe, l);
    }
    let title = s.bookmark(id).map(|b| b.title_or_url().to_owned()).unwrap_or_default();
    let body = text(format!("“{title}” will be deleted from every device. This can't be undone.")).font(ty::UI).color(l.ink_soft).wrap();
    let id = id.to_owned();
    let ok = button("Delete", true, l).key("dialog-ok").on_press_tx(move |s: &mut State, tx: &mut Tx| actions::delete_forever(s, &id, tx));
    frame("Delete forever?", body, buttons("Cancel", Some(("Delete", ok)), l), phone, safe, l)
}

fn action_row(i: &'static Icon, label: &str, action: &'static str, id: &str, ink: rune::Color, l: &Look) -> El {
    let id = id.to_owned();
    row()
        .key(format!("action-{action}"))
        .w_full()
        .h(48.0)
        .px(4.0)
        .gap(14.0)
        .center_y()
        .role("button")
        .label(label)
        .cursor(Cursor::Pointer)
        .press_fill(l.selected)
        .radius(10.0)
        .on_press_tx(move |s: &mut State, tx: &mut Tx| actions::bookmark_action(s, &id, action, tx))
        .child(icon(i, 20.0).color(ink))
        .child(text(label.to_owned()).font(ty::BODY).color(ink))
}

fn bookmark_actions(s: &State, id: &str, safe: f32, l: &Look) -> El {
    let Some(b) = s.bookmark(id) else { return el() };
    let mut c = col().w_full().gap(0.0);
    if b.readable() && s.reader.as_ref().is_none_or(|r| r.id != id) {
        c = c.child(action_row(&icons::ARTICLE, "Open in Reader", "read", id, l.ink, l));
    }
    c = c
        .child(action_row(&icons::COMPASS, "Open in Browser", "browser", id, l.ink, l))
        .child(action_row(&icons::COPY, "Copy Link", "copy", id, l.ink, l))
        .child(action_row(
            if b.favorite { &icons::STAR_FILLED } else { &icons::STAR },
            if b.favorite { "Unfavorite" } else { "Favorite" },
            "favorite",
            id,
            l.ink,
            l,
        ))
        .child(action_row(&icons::REFRESH, "Try Reading It Again", "refetch", id, l.ink, l));
    c = if b.trashed {
        c.child(action_row(&icons::UNDO, "Put Back", "restore", id, l.ink, l)).child(action_row(
            &icons::TRASH,
            "Delete Forever…",
            "delete",
            id,
            l.stamp,
            l,
        ))
    } else {
        c.child(action_row(&icons::TRASH, "Move to Trash", "trash", id, l.stamp, l))
    };
    let title = b.title_or_url().to_owned();
    let card = col()
        .key("dialog-card")
        .w_full()
        .px(18.0)
        .pt(18.0)
        .pb(12.0 + safe)
        .gap(6.0)
        .fill(l.card)
        .radius(18.0)
        .role("dialog")
        .label(title.clone())
        .child(text(title).font(ty::CARD_TITLE).color(l.ink).max_lines(2).wrap().pb(6.0))
        .child(col().w_full().max_h(460.0).scroll(ScrollSpec::default()).child(c));
    col()
        .key("dialog")
        .pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0))
        .fill(l.scrim)
        .modal(true, close)
        .justify_end()
        .transition(Transition::opacity())
        .child(card)
}

pub fn view(s: &State, phone: bool, safe_bottom: f32, l: &Look) -> Option<El> {
    Some(match s.dialog.as_ref()? {
        Dialog::Add => add(s, phone, safe_bottom, l),
        Dialog::NewCollection => new_collection(s, phone, safe_bottom, l),
        Dialog::Settings => settings(s, phone, safe_bottom, l),
        Dialog::ConfirmDelete(id) => confirm(s, id, phone, safe_bottom, l),
        Dialog::Actions(id) => bookmark_actions(s, id, safe_bottom, l),
    })
}

/// The toast at the foot of the window.
pub fn toast(s: &State, safe_bottom: f32, l: &Look) -> Option<El> {
    let t = s.toast.as_ref()?;
    Some(
        row().key("toast-host").pin(Some(0.0), None, Some(0.0), Some(24.0 + safe_bottom)).justify_center().child(
            row()
                .key("toast")
                .px(16.0)
                .h(36.0)
                .center()
                .radius(18.0)
                .fill(if l.dark { l.card_hover } else { l.ink })
                .shadow(6.0, 18.0, rune::Color::BLACK.alpha(0.2))
                .role("status")
                .transition(Transition::opacity())
                .child(text(t.text.clone()).font(ty::UI_MEDIUM).color(if l.dark { l.ink } else { l.paper })),
        ),
    )
}
