//! The view: a phone's navigation stack, or a sidebar beside the list or reader.

use rune::{Cx, El, col, row, text};

use crate::app::State;
use crate::look::{Look, ty};

pub mod connect;
pub mod dialogs;
pub mod list;
pub mod phone;
pub mod reader;
pub mod sidebar;
pub mod widgets;

/// Narrower than this is a phone's page: a navigation stack, not a sidebar.
pub const PHONE_WIDTH: f32 = 640.0;

pub fn view(s: &State, cx: &mut Cx<State>) -> El {
    let l = Look::new(cx.system_dark());
    let (w, _) = cx.window_size();
    let safe = cx.safe_area();
    let phone = w < PHONE_WIDTH;
    s.phone.set(phone);
    // Room at the top: the traffic lights' row on the Mac, the status bar on an iPad.
    let titlebar = if cfg!(target_os = "ios") { safe[0] } else { 0.0 };
    let body = if !s.started {
        col().key("splash").w_full().h_full().fill(l.paper).center().window_drag().child(text("lofu").font(ty::WORDMARK).color(l.ink_faint))
    } else if s.login.is_none() {
        connect::view(s, safe, &l)
    } else if phone {
        phone::view(s, cx, &l)
    } else {
        wide(s, w, titlebar, &l)
    };
    let mut root = col().key("root").w_full().h_full().fill(l.paper).child(body);
    if let Some(d) = dialogs::view(s, phone, safe[2], &l) {
        root = root.child(d);
    }
    if let Some(t) = dialogs::toast(s, safe[2], &l) {
        root = root.child(t);
    }
    root
}

fn wide(s: &State, w: f32, titlebar: f32, l: &Look) -> El {
    let main_w = w - if s.sidebar_open { sidebar::WIDTH } else { 0.0 };
    let main = match s.reader.as_ref().and_then(|r| s.bookmark(&r.id)) {
        Some(b) => reader::wide(s, b, main_w, titlebar, !s.sidebar_open, l),
        None => col()
            .key("main")
            .w_full()
            .h_full()
            .fill(l.paper)
            .child(list::header(s, titlebar, !s.sidebar_open, l))
            .child(list::list(s, main_w, false, l)),
    };
    let mut r = row().key("wide").w_full().h_full();
    if s.sidebar_open {
        r = r.child(sidebar::view(s, titlebar, l));
    }
    r.child(col().key("main-pane").grow(1.0).min_w(0.0).h_full().child(main))
}
