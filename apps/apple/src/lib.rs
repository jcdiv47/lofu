//! lofu for macOS and iOS on Rune: the library mirrored from the server with `/v1/sync`, its
//! sources in a sidebar (a navigation stack on phones), search, and a reader for the saved text
//! with highlights.

pub mod actions;
pub mod anchor;
pub mod api;
pub mod app;
pub mod library;
pub mod look;
pub mod model;
pub mod net;
pub mod store;
pub mod ui;

use rune::{App, AppSpec, Chrome, KeyEvent, MenuItem, Shortcut, Tx};

use crate::app::{Dialog, State, ViewMode};

pub const APP_ID: &str = "app.lofu.reader";

fn setup(s: &mut State, waker: rune::Waker) {
    for f in look::fonts() {
        rune::text::add_font(f);
    }
    s.setup(waker);
}

fn poll(s: &mut State, now: f64, tx: &mut Tx) -> bool {
    s.unix = app::unix_now();
    s.poll(now, tx)
}

fn on_key(s: &mut State, ev: &KeyEvent, tx: &mut Tx) -> bool {
    if ev.is_command('f') {
        tx.focus(if s.phone.get() { "phone-search" } else { "search" }, true);
        return true;
    }
    if ev.key == rune::Key::Escape && s.reader.is_some() && s.dialog.is_none() {
        actions::close_reader(s, tx);
        return true;
    }
    false
}

fn shortcut(s: &str) -> Shortcut {
    s.parse().expect("a valid shortcut")
}

fn reading(s: &State) -> Option<String> {
    s.reader.as_ref().map(|r| r.id.clone())
}

fn menu(app: App<State>) -> App<State> {
    app.menu_item(
        MenuItem::new("New Bookmark…", |s: &mut State, _| ui::dialogs::open_add(s))
            .menu("File")
            .id("new-bookmark")
            .key_equivalent(shortcut("cmd+n")),
    )
    .menu_item(
        MenuItem::new("New Collection…", |s: &mut State, _| {
            s.name = rune::TextEdit::new("");
            s.dialog = Some(Dialog::NewCollection);
        })
        .menu("File")
        .id("new-collection")
        .key_equivalent(shortcut("cmd+shift+n")),
    )
    .menu_item(MenuItem::new("Sync Now", |s: &mut State, _| s.sync_now()).menu("File").id("sync").key_equivalent(shortcut("cmd+r")))
    .menu_item(
        MenuItem::new("Settings…", |s: &mut State, _| s.dialog = Some(Dialog::Settings))
            .id("settings")
            .key_equivalent(shortcut("cmd+comma")),
    )
    .menu_item(
        MenuItem::new("as List", |s: &mut State, _| s.view = ViewMode::List).menu("View").id("view-list").key_equivalent(shortcut("cmd+1")),
    )
    .menu_item(
        MenuItem::new("as Cards", |s: &mut State, _| s.view = ViewMode::Cards)
            .menu("View")
            .id("view-cards")
            .key_equivalent(shortcut("cmd+2")),
    )
    .menu_item(
        MenuItem::new("Toggle Sidebar", |s: &mut State, _| s.sidebar_open = !s.sidebar_open)
            .menu("View")
            .id("sidebar")
            .key_equivalent(shortcut("cmd+b")),
    )
    .menu_item(
        MenuItem::new("Favorite", |s: &mut State, _| {
            if let Some(id) = reading(s) {
                actions::toggle_favorite(s, &id);
            }
        })
        .menu("Bookmark")
        .id("favorite")
        .key_equivalent(shortcut("cmd+d")),
    )
    .menu_item(
        MenuItem::new("Open in Browser", |s: &mut State, tx| {
            if let Some(id) = reading(s) {
                actions::open_original(s, &id, tx);
            }
        })
        .menu("Bookmark")
        .id("browser")
        .key_equivalent(shortcut("cmd+shift+o")),
    )
    .menu_item(
        MenuItem::new("Highlight Selection", |s: &mut State, _| actions::highlight_selection(s))
            .menu("Bookmark")
            .id("highlight")
            .key_equivalent(shortcut("cmd+shift+h")),
    )
    .menu_item(
        MenuItem::new("Move to Trash", |s: &mut State, tx| {
            if let Some(id) = reading(s) {
                actions::set_trashed(s, &id, true, tx);
            }
        })
        .menu("Bookmark")
        .id("trash")
        .key_equivalent(shortcut("cmd+backspace")),
    )
}

/// Named states for headless snapshots (`--scene`).
type Scene = (&'static str, fn(&mut State));
static SCENES: &[Scene] = &[("cards", |s| s.view = ViewMode::Cards), ("settings", |s| s.dialog = Some(Dialog::Settings))];

pub fn app() -> App<State> {
    let spec = AppSpec {
        min_size: Some((360.0, 480.0)),
        families: (look::SANS, "ui-monospace"),
        setup: Some(setup),
        poll: Some(poll),
        on_key: Some(on_key),
        scenes: SCENES,
        ..AppSpec::new("lofu", (1180.0, 780.0), State::default, ui::view)
    };
    let app = App::new(spec).chrome(Chrome { full_size_content: true, traffic_lights: Some((18.0, 18.0)), drag_regions: true });
    let handle = app.handle();
    menu(app).on_ready(move |_| {
        handle.update(|s: &mut State, tx: &mut Tx| {
            tx.instant();
            s.start();
        })
    })
}

pub fn start() {
    app().run();
}
