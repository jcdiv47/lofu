//! How lofu looks: paper and ink (the palette of the nsh app's `nsh.json`), Source Serif 4 for
//! reading and titles, the system font for the interface, and the icons.

use rune::color::hex;
use rune::tok::{Family, TextStyle};
use rune::{Color, Icon};

/// The serif, registered at startup (`fonts()`).
pub const SERIF: Family = Family::Named("Source Serif 4");

pub fn fonts() -> Vec<&'static [u8]> {
    vec![
        include_bytes!("../../reader/assets/fonts/SourceSerif4-Regular.ttf"),
        include_bytes!("../../reader/assets/fonts/SourceSerif4-It.ttf"),
        include_bytes!("../../reader/assets/fonts/SourceSerif4-Semibold.ttf"),
        include_bytes!("../../reader/assets/fonts/SourceSerif4-Bold.ttf"),
        #[cfg(target_os = "ios")]
        include_bytes!("../assets/fonts/NotoSansSC-Subset.otf"),
    ]
}

/// The interface's family: the system's, then (on iOS, whose only Simplified Chinese font,
/// PingFang, Rune can't draw) the bundled Noto Sans SC for Chinese.
pub const SANS: &str = if cfg!(target_os = "ios") { "system-ui, Noto Sans SC" } else { "system-ui" };

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Look {
    pub dark: bool,
    pub paper: Color,
    pub paper_deep: Color,
    pub sidebar: Color,
    pub card: Color,
    pub card_hover: Color,
    pub field: Color,
    pub selected: Color,
    pub ink: Color,
    pub ink_soft: Color,
    pub ink_faint: Color,
    pub rule: Color,
    pub rule_soft: Color,
    pub rule_strong: Color,
    /// The accent: a red stamp.
    pub stamp: Color,
    pub stamp_soft: Color,
    pub tag: Color,
    pub favorite: Color,
    pub highlight: Color,
    pub ok: Color,
    pub danger: Color,
    pub scrim: Color,
}

fn c(s: &str) -> Color {
    hex(s).unwrap_or(Color::BLACK)
}

impl Look {
    pub fn new(dark: bool) -> Look {
        if dark {
            Look {
                dark,
                paper: c("#1b1915"),
                paper_deep: c("#24211c"),
                sidebar: c("#161411"),
                card: c("#24211c"),
                card_hover: c("#2a2620"),
                field: c("#2a2620"),
                selected: c("#332e27"),
                ink: c("#ece4d6"),
                ink_soft: c("#b3a998"),
                ink_faint: c("#7d7567"),
                rule: c("#39332b"),
                rule_soft: c("#2e2a24"),
                rule_strong: c("#5a5145"),
                stamp: c("#f0694f"),
                stamp_soft: c("#f0694f24"),
                tag: c("#82b8a6"),
                favorite: c("#e8b04a"),
                highlight: c("#6e5a24"),
                ok: c("#6f9b6a"),
                danger: c("#ff453a"),
                scrim: c("#00000080"),
            }
        } else {
            Look {
                dark,
                paper: c("#f3ece0"),
                paper_deep: c("#e9e0d0"),
                sidebar: c("#ebe3d5"),
                card: c("#fbf8f2"),
                card_hover: c("#fffdf9"),
                field: c("#e4dbca"),
                selected: c("#ddd2bf"),
                ink: c("#1f1b16"),
                ink_soft: c("#5d554a"),
                ink_faint: c("#968c7d"),
                rule: c("#d8cdbb"),
                rule_soft: c("#e3dacb"),
                rule_strong: c("#b8ab95"),
                stamp: c("#c2412d"),
                stamp_soft: c("#c2412d1f"),
                tag: c("#3d7262"),
                favorite: c("#d4952a"),
                highlight: c("#f2d37a"),
                ok: c("#6f9b6a"),
                danger: c("#ff3b30"),
                scrim: c("#1f1b1640"),
            }
        }
    }
}

/// Type: the interface in the system's font, reading and titles in the serif.
pub mod ty {
    use super::*;

    pub const UI: TextStyle = TextStyle::new(13.0, 400.0);
    pub const UI_MEDIUM: TextStyle = TextStyle::new(13.0, 500.0);
    pub const UI_SEMIBOLD: TextStyle = TextStyle::new(13.0, 600.0);
    pub const SMALL: TextStyle = TextStyle::new(11.5, 400.0);
    pub const SMALL_MEDIUM: TextStyle = TextStyle::new(11.5, 500.0);
    pub const HEADING: TextStyle = TextStyle::new(11.0, 600.0);
    pub const BODY: TextStyle = TextStyle::new(15.0, 400.0).lh(21.0);
    pub const BUTTON: TextStyle = TextStyle::new(13.0, 500.0);

    pub const WORDMARK: TextStyle = TextStyle::new(24.0, 600.0).family(SERIF).tracking(-0.3);
    pub const LARGE_TITLE: TextStyle = TextStyle::new(30.0, 600.0).family(SERIF).lh(36.0).tracking(-0.4);
    pub const TITLE: TextStyle = TextStyle::new(24.0, 600.0).family(SERIF).lh(30.0).tracking(-0.2);
    pub const CARD_TITLE: TextStyle = TextStyle::new(16.0, 600.0).family(SERIF).lh(21.0);
    pub const ROW_TITLE: TextStyle = TextStyle::new(15.5, 600.0).family(SERIF).lh(20.0);
    pub const EXCERPT: TextStyle = TextStyle::new(13.5, 400.0).family(SERIF).lh(19.0);
    pub const STAMP: TextStyle = TextStyle::new(10.5, 700.0).tracking(0.9);

    pub const ARTICLE: TextStyle = TextStyle::new(19.0, 400.0).family(SERIF).lh(30.0);
    pub const ARTICLE_TITLE: TextStyle = TextStyle::new(34.0, 600.0).family(SERIF).lh(41.0).tracking(-0.5);
    pub const ARTICLE_PHONE: TextStyle = TextStyle::new(18.0, 400.0).family(SERIF).lh(28.0);
    pub const ARTICLE_TITLE_PHONE: TextStyle = TextStyle::new(28.0, 600.0).family(SERIF).lh(34.0).tracking(-0.4);
}

macro_rules! icon {
    ($id:ident, $name:literal, $body:literal) => {
        pub static $id: Icon = Icon {
            name: concat!("lofu-", $name),
            view: 24.0,
            body: concat!(
                r#"<g fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">"#,
                $body,
                "</g>"
            ),
        };
    };
}

/// Line icons on a 24-point grid, after Lucide (ISC).
pub mod icons {
    use super::*;

    icon!(LIBRARY, "library", r#"<path d="M4 4.5h4v15H4zM10 4.5h4v15h-4z"/><path d="m16 5.2 3.8-1 3 14.6-3.8.9z"/>"#);
    icon!(
        INBOX,
        "inbox",
        r#"<path d="M22 12h-6l-2 3h-4l-2-3H2"/><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/>"#
    );
    icon!(STAR, "star", r#"<path d="m12 2.8 2.85 5.78 6.37.93-4.61 4.49 1.09 6.35L12 17.35l-5.7 3 1.09-6.35-4.61-4.49 6.37-.93z"/>"#);
    icon!(
        HIGHLIGHTER,
        "highlighter",
        r#"<path d="m9 11-6 6v3h9l3-3"/><path d="m22 12-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4"/>"#
    );
    icon!(
        FOLDER,
        "folder",
        r#"<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>"#
    );
    icon!(HASH, "hash", r#"<path d="M4 9h16M4 15h16M10 3 8 21M16 3l-2 18"/>"#);
    icon!(
        TRASH,
        "trash",
        r#"<path d="M3 6h18M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2M10 11v6M14 11v6"/>"#
    );
    icon!(SEARCH, "search", r#"<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>"#);
    icon!(PLUS, "plus", r#"<path d="M12 5v14M5 12h14"/>"#);
    icon!(
        GEAR,
        "gear",
        r#"<path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/>"#
    );
    icon!(BACK, "back", r#"<path d="m15 18-6-6 6-6"/>"#);
    icon!(FORWARD, "forward", r#"<path d="m9 18 6-6-6-6"/>"#);
    icon!(CHEVRON_DOWN, "chevron-down", r#"<path d="m6 9 6 6 6-6"/>"#);
    icon!(
        COMPASS,
        "compass",
        r#"<circle cx="12" cy="12" r="10"/><path d="m16.24 7.76-1.8 5.4a2 2 0 0 1-1.28 1.28l-5.4 1.8 1.8-5.4a2 2 0 0 1 1.28-1.28z"/>"#
    );
    icon!(SHARE, "share", r#"<path d="M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8M16 6l-4-4-4 4M12 2v13"/>"#);
    icon!(CLOSE, "close", r#"<path d="M18 6 6 18M6 6l12 12"/>"#);
    icon!(REFRESH, "refresh", r#"<path d="M21 12a9 9 0 0 1-15.5 6.2L3 16M3 12A9 9 0 0 1 18.5 5.8L21 8"/><path d="M21 3v5h-5M3 21v-5h5"/>"#);
    icon!(LIST, "list", r#"<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>"#);
    icon!(
        GRID,
        "grid",
        r#"<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>"#
    );
    icon!(MORE, "more", r#"<circle cx="5" cy="12" r="1"/><circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/>"#);
    icon!(
        ARTICLE,
        "article",
        r#"<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7z"/><path d="M14 2v5h5M16 13H8M16 17H8M10 9H8"/>"#
    );
    icon!(VIDEO, "video", r#"<rect x="2" y="5" width="14" height="14" rx="2"/><path d="m22 8-6 4 6 4z"/>"#);
    icon!(DOCUMENT, "document", r#"<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7z"/><path d="M14 2v5h5"/>"#);
    icon!(
        IMAGE,
        "image",
        r#"<rect x="3" y="3" width="18" height="18" rx="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-3.1-3.1a2 2 0 0 0-2.8 0L6 21"/>"#
    );
    icon!(AUDIO, "audio", r#"<path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/>"#);
    icon!(
        LINK,
        "link",
        r#"<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>"#
    );
    icon!(SIDEBAR, "sidebar", r#"<rect x="3" y="3" width="18" height="18" rx="2"/><path d="M9 3v18"/>"#);
    icon!(
        CLOUD_OFF,
        "cloud-off",
        r#"<path d="m2 2 20 20M5.78 5.78A7 7 0 0 0 9 19h8.5a4.5 4.5 0 0 0 1.31-.2M21.5 15.3A4.5 4.5 0 0 0 17.5 10h-1.79A7 7 0 0 0 10 5.07"/>"#
    );
    icon!(
        COPY,
        "copy",
        r#"<rect x="8" y="8" width="14" height="14" rx="2"/><path d="M4 16a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2"/>"#
    );
    icon!(CHECK, "check", r#"<path d="M20 6 9 17l-5-5"/>"#);
    icon!(UNDO, "undo", r#"<path d="M9 14 4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 0 11H11"/>"#);

    pub static STAR_FILLED: Icon = Icon {
        name: "lofu-star-filled",
        view: 24.0,
        body: r#"<path fill="currentColor" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" d="m12 2.8 2.85 5.78 6.37.93-4.61 4.49 1.09 6.35L12 17.35l-5.7 3 1.09-6.35-4.61-4.49 6.37-.93z"/>"#,
    };

    pub fn kind(k: crate::model::Kind) -> &'static Icon {
        use crate::model::Kind;
        match k {
            Kind::Article => &ARTICLE,
            Kind::Video => &VIDEO,
            Kind::Image => &IMAGE,
            Kind::Audio => &AUDIO,
            Kind::Document => &DOCUMENT,
            Kind::Link => &LINK,
        }
    }
}
