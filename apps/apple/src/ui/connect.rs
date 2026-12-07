//! The first screen: the server's address and an API token, checked before they're kept.

use rune::{El, Tx, col, text};

use crate::actions;
use crate::app::State;
use crate::look::{Look, ty};
use crate::ui::widgets::{button, field};

pub fn view(s: &State, safe: [f32; 4], l: &Look) -> El {
    let c = &s.connect;
    let mut form = col()
        .key("connect-card")
        .w_full()
        .max_w(400.0)
        .gap(12.0)
        .child(text("lofu").font(rune::TextStyle::new(56.0, 600.0).family(crate::look::SERIF).tracking(-1.0)).color(l.stamp))
        .child(text("Your bookmarks, read later, on your own server.").font(ty::EXCERPT).color(l.ink_soft).wrap().pb(14.0))
        .child(text("Server").font(ty::SMALL_MEDIUM).color(l.ink_faint))
        .child(
            field(&c.server, "lofu.example.ts.net", l)
                .key("connect-server")
                .w_full()
                .on_edit(|s: &mut State| &mut s.connect.server)
                .on_submit(|_: &mut State, tx: &mut Tx| tx.focus("connect-token", false))
                .autofill(rune::Autofill::Url),
        )
        .child(text("API token").font(ty::SMALL_MEDIUM).color(l.ink_faint).pt(4.0))
        .child(
            field(&c.token, "lofu_…", l)
                .key("connect-token")
                .w_full()
                .secure()
                .on_edit(|s: &mut State| &mut s.connect.token)
                .on_submit(|s: &mut State, _| actions::connect(s)),
        );
    if let Some(e) = &c.error {
        form = form.child(text(e.clone()).key("connect-error").font(ty::SMALL).color(l.stamp).wrap());
    }
    form = form.child(
        button(if c.busy { "Connecting…" } else { "Connect" }, true, l)
            .key("connect-button")
            .w_full()
            .h(38.0)
            .mt(8.0)
            .on_press(actions::connect),
    );
    form = form.child(
        text("Make a token on the server with `token create`, or in the web app's settings.")
            .font(ty::SMALL)
            .color(l.ink_faint)
            .wrap()
            .pt(6.0),
    );
    col().key("connect").w_full().h_full().fill(l.paper).pt(safe[0]).pb(safe[2]).px(28.0).center().window_drag().child(form)
}
