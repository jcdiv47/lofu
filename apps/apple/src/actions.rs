//! What the person does: connect, open, search, save, favorite, delete. Changes apply on the
//! device at once and are sent to the server; a change it refuses is put back.

use rune::{PopupItem, PopupMenu, Tx};
use serde_json::json;

use crate::api::{ApiError, Login, SearchFilter};
use crate::app::{ArticleState, Dialog, Page, Reader, Results, State};
use crate::library::Source;
use crate::model::Bookmark;
use crate::net::{Done, read_file, write_file};

pub fn connect(s: &mut State) {
    let server = s.connect.server.text.trim().to_owned();
    let token = s.connect.token.text.trim().to_owned();
    if server.is_empty() || token.is_empty() {
        s.connect.error = Some("Enter your server's address and an API token.".into());
        return;
    }
    let login = Login::new(&server, &token);
    s.connect.busy = true;
    s.connect.error = None;
    s.net.run("lofu connect", move || {
        let result = login.check().map(|_| ());
        Done::Checked { login, result }
    });
}

pub fn open_source(s: &mut State, source: Source, tx: &mut Tx) {
    if s.source != source {
        s.source = source;
        s.search.results = None;
        if s.searching() {
            s.search.due = Some(s.now);
            tx.wake_at(s.now);
        }
    }
    s.reader = None;
    if s.phone.get() {
        s.nav.push_at(Page::List, tx.clock());
    }
}

pub fn search_changed(s: &mut State, tx: &mut Tx) {
    s.search.seq += 1;
    if s.searching() {
        let due = s.now.max(tx.clock()) + crate::app::SEARCH_DEBOUNCE;
        s.search.due = Some(due);
        if let Some(r) = s.search.results.as_mut() {
            r.loading = true;
        }
        tx.wake_at(due);
    } else {
        s.search.due = None;
        s.search.results = None;
    }
}

pub fn clear_search(s: &mut State) {
    s.search.edit = rune::TextEdit::new("");
    s.search.seq += 1;
    s.search.due = None;
    s.search.results = None;
}

fn filter_for(source: &Source) -> SearchFilter {
    let mut f = SearchFilter { trashed: Some(*source == Source::Trash), ..SearchFilter::default() };
    match source {
        Source::Collection(id) => f.collection_id = Some(id.clone()),
        Source::Tag(t) => f.tag = Some(t.clone()),
        Source::Favorites => f.favorite = true,
        Source::Kind(k) => {
            f.kind = Some(match k {
                crate::model::Kind::Article => "article",
                crate::model::Kind::Video => "video",
                crate::model::Kind::Image => "image",
                crate::model::Kind::Audio => "audio",
                crate::model::Kind::Document => "document",
                crate::model::Kind::Link => "link",
            })
        }
        _ => {}
    }
    f
}

pub fn run_search(s: &mut State) {
    let query = s.search.edit.text.trim().to_owned();
    if query.is_empty() {
        return;
    }
    let Some(login) = s.login.clone() else { return };
    s.search.seq += 1;
    let loading = Results { query: query.clone(), hits: Vec::new(), total: None, here: false, loading: true };
    match s.search.results.as_mut() {
        Some(r) => r.loading = true,
        None => s.search.results = Some(loading),
    }
    s.net.search(login, s.search.seq, query, filter_for(&s.source));
}

const ARTICLES: &str = "articles";

/// Opens a bookmark's saved text: from the device's copy when the server can't be reached.
pub fn open_bookmark(s: &mut State, id: &str, tx: &mut Tx) {
    let Some(b) = s.bookmark(id).cloned() else { return };
    s.reader = Some(Reader { id: id.to_owned(), article: ArticleState::Loading, selection: None, cleared_at: None, busy: false });
    if s.phone.get() {
        s.nav.push_at(Page::Reader(id.to_owned()), tx.clock());
    }
    let Some(login) = s.login.clone() else { return };
    let id = id.to_owned();
    let readable = b.readable();
    s.net.run("lofu article", move || {
        let file = format!("{ARTICLES}-{id}.json");
        let result = if readable {
            match login.article(&id) {
                Ok((md, images)) => {
                    if let Some(md) = &md {
                        let pairs: Vec<(String, String)> =
                            images.iter().map(|i| (i.src.clone(), i.proxy.clone().unwrap_or_else(|| i.src.clone()))).collect();
                        if let Ok(bytes) = serde_json::to_vec(&json!({ "markdown": md, "images": pairs })) {
                            write_file(&file, bytes);
                        }
                    }
                    Ok((md, images))
                }
                Err(ApiError::Offline(server)) => match read_file(&file).and_then(|b| serde_json::from_slice::<serde_json::Value>(&b).ok())
                {
                    Some(v) => {
                        let md = v["markdown"].as_str().map(str::to_owned);
                        let images = v["images"]
                            .as_array()
                            .into_iter()
                            .flatten()
                            .filter_map(|p| {
                                Some(crate::model::ArticleImage {
                                    src: p[0].as_str()?.to_owned(),
                                    proxy: p[1].as_str().map(str::to_owned),
                                    ..Default::default()
                                })
                            })
                            .collect();
                        Ok((md, images))
                    }
                    None => Err(ApiError::Offline(server)),
                },
                Err(e) => Err(e),
            }
        } else {
            Ok((None, Vec::new()))
        };
        Done::Article { id, result }
    });
}

pub fn close_reader(s: &mut State, tx: &mut Tx) {
    if s.phone.get() && s.nav.can_pop() {
        s.nav.pop_at(tx.clock());
    }
    s.reader = None;
}

/// Sends `patch` for a bookmark after changing it on the device with `local`.
fn update(s: &mut State, id: &str, patch: serde_json::Value, local: impl FnOnce(&mut Bookmark)) {
    let Some(before) = s.bookmark(id).cloned() else { return };
    s.lib.edit(id, local);
    let Some(login) = s.login.clone() else { return };
    let id = id.to_owned();
    s.net.run("lofu update", move || Done::Updated { result: login.update(&id, patch), before });
}

pub fn toggle_favorite(s: &mut State, id: &str) {
    let Some(on) = s.bookmark(id).map(|b| !b.favorite) else { return };
    update(s, id, json!({ "favorite": on }), |b| b.favorite = on);
}

/// Moves a bookmark to the Trash, or puts it back.
pub fn set_trashed(s: &mut State, id: &str, trashed: bool, tx: &mut Tx) {
    update(s, id, json!({ "trashed": trashed }), |b| b.trashed = trashed);
    if trashed && s.reader.as_ref().is_some_and(|r| r.id == id) {
        close_reader(s, tx);
    }
    s.toast(if trashed { "Moved to the Trash" } else { "Put back" }, tx);
}

pub fn move_to(s: &mut State, id: &str, collection: Option<String>) {
    let c = collection.clone();
    update(s, id, json!({ "collectionId": collection, "trashed": false }), move |b| {
        b.collection_id = c;
        b.trashed = false;
    });
}

/// Deletes a bookmark for good (from the Trash).
pub fn delete_forever(s: &mut State, id: &str, tx: &mut Tx) {
    let Some(before) = s.bookmark(id).cloned() else { return };
    s.lib.forget(id);
    if s.reader.as_ref().is_some_and(|r| r.id == id) {
        close_reader(s, tx);
    }
    s.dialog = None;
    let Some(login) = s.login.clone() else { return };
    let id = id.to_owned();
    s.net.run("lofu delete", move || Done::Removed { result: login.remove(&id).map(|_| ()), before });
}

pub fn refetch(s: &mut State, id: &str, tx: &mut Tx) {
    let Some(before) = s.bookmark(id).cloned() else { return };
    let Some(login) = s.login.clone() else { return };
    s.lib.edit(id, |b| b.content_status = crate::model::ContentStatus::Pending);
    let id = id.to_owned();
    s.net.run("lofu refetch", move || Done::Updated { result: login.refetch(&id), before });
    s.toast("lofu will read it again.", tx);
    s.sync.next = s.now + 10.0;
    tx.wake_at(s.sync.next);
}

pub fn open_original(s: &mut State, id: &str, tx: &mut Tx) {
    if let Some(url) = s.bookmark(id).map(|b| b.url.clone())
        && tx.open_url(&url).is_err()
    {
        s.toast("Couldn't open the page.", tx);
    }
}

pub fn copy_link(s: &mut State, id: &str, tx: &mut Tx) {
    if let Some(url) = s.bookmark(id).map(|b| b.url.clone()) {
        tx.copy(url);
        s.toast("Link copied", tx);
    }
}

/// Finds the link in a shared text ("【Title】 http://xhslink.com/a/… 复制本条信息") or takes it as
/// typed, with `https://` when it has no scheme.
pub fn extract_url(text: &str) -> Option<String> {
    let t = text.trim();
    if let Some(i) = t.find("https://").or_else(|| t.find("http://")) {
        let rest = &t[i..];
        let end =
            rest.find(|c: char| c.is_whitespace() || matches!(c, '<' | '>' | '"' | '】' | '，' | '。' | '）' | '」')).unwrap_or(rest.len());
        let url = rest[..end].trim_end_matches(['.', ',', ')', ']', '!', '?', ';', ':']);
        return (url.len() > "https://".len()).then(|| url.to_owned());
    }
    (!t.is_empty() && !t.contains(char::is_whitespace) && t.contains('.')).then(|| format!("https://{t}"))
}

pub fn save_bookmark(s: &mut State) {
    let Some(url) = extract_url(&s.add.text) else {
        s.add_error = Some("That isn't a web address.".into());
        return;
    };
    let Some(login) = s.login.clone() else { return };
    let collection = match &s.source {
        Source::Collection(id) => Some(id.clone()),
        _ => None,
    };
    s.add_busy = true;
    s.add_error = None;
    s.net.run("lofu save", move || Done::Saved { result: login.create(&url, collection.as_deref()) });
}

pub fn make_collection(s: &mut State) {
    let name = s.name.text.trim().to_owned();
    if name.is_empty() {
        return;
    }
    let Some(login) = s.login.clone() else { return };
    s.net.run("lofu collection", move || Done::CollectionMade { result: login.create_collection(&name) });
}

/// Saves the selected text as a highlight, with the words around it as its context.
pub fn highlight_selection(s: &mut State) {
    let Some(r) = s.reader.as_mut() else { return };
    let Some(quote) = r.selection.clone().map(|q| q.trim().to_owned()).filter(|q| !q.is_empty()) else { return };
    let (prefix, suffix) = match &r.article {
        ArticleState::Ready { markdown, .. } => crate::anchor::context(markdown, &quote),
        _ => (String::new(), String::new()),
    };
    let Some(login) = s.login.clone() else { return };
    r.busy = true;
    r.cleared_at = None;
    let id = r.id.clone();
    s.net.run("lofu highlight", move || Done::HighlightAdded { result: login.add_highlight(&id, &quote, &prefix, &suffix) });
}

pub fn remove_highlight(s: &mut State, bookmark: &str, highlight: &str) {
    if let Some(list) = s.lib.highlights.get_mut(bookmark) {
        list.retain(|h| h.id != highlight);
    }
    s.lib.touch();
    let Some(login) = s.login.clone() else { return };
    let id = highlight.to_owned();
    s.net.run("lofu unhighlight", move || Done::HighlightRemoved { result: login.remove_highlight(&id).map(|_| ()) });
}

/// A bookmark's menu: the system's on the Mac, the app's own sheet on a phone.
pub fn bookmark_menu(s: &mut State, id: &str, anchor: rune::PopupAnchor, tx: &mut Tx) {
    if !rune::popup_menu_supported() {
        s.dialog = Some(Dialog::Actions(id.to_owned()));
        return;
    }
    let Some(b) = s.bookmark(id) else { return };
    let mut moves = PopupMenu::new().item(PopupItem::new("move:", "Unsorted").checked(b.collection_id.is_none()));
    for c in &s.lib.collections {
        moves = moves.item(PopupItem::new(format!("move:{}", c.id), c.name.clone()).checked(b.collection_id.as_deref() == Some(&c.id)));
    }
    let mut menu = PopupMenu::new()
        .item(PopupItem::new("read", "Open in Reader").enabled(b.readable()))
        .item(PopupItem::new("browser", "Open in Browser"))
        .item(PopupItem::new("copy", "Copy Link"))
        .separator()
        .item(PopupItem::new("favorite", if b.favorite { "Unfavorite" } else { "Favorite" }))
        .submenu("Move to", moves)
        .item(PopupItem::new("refetch", "Try Reading It Again"))
        .separator();
    menu = if b.trashed {
        menu.item(PopupItem::new("restore", "Put Back")).item(PopupItem::new("delete", "Delete Forever…"))
    } else {
        menu.item(PopupItem::new("trash", "Move to Trash"))
    };
    let id = id.to_owned();
    tx.popup_menu(menu, anchor, move |s: &mut State, picked, tx| {
        if let Some(p) = picked {
            bookmark_action(s, &id, p, tx);
        }
    });
}

/// Runs a bookmark's menu item.
pub fn bookmark_action(s: &mut State, id: &str, action: &str, tx: &mut Tx) {
    if s.dialog == Some(Dialog::Actions(id.to_owned())) {
        s.dialog = None;
    }
    match action {
        "read" => open_bookmark(s, id, tx),
        "browser" => open_original(s, id, tx),
        "copy" => copy_link(s, id, tx),
        "favorite" => toggle_favorite(s, id),
        "refetch" => refetch(s, id, tx),
        "trash" => set_trashed(s, id, true, tx),
        "restore" => set_trashed(s, id, false, tx),
        "delete" => s.dialog = Some(Dialog::ConfirmDelete(id.to_owned())),
        m if m.starts_with("move:") => {
            let c = m.trim_start_matches("move:");
            move_to(s, id, (!c.is_empty()).then(|| c.to_owned()));
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_come_out_of_shared_text() {
        assert_eq!(extract_url("【Title】 http://xhslink.com/a/AbC 复制本条信息").as_deref(), Some("http://xhslink.com/a/AbC"));
        assert_eq!(extract_url("example.com/a").as_deref(), Some("https://example.com/a"));
        assert_eq!(extract_url("see https://a.b/c)."), Some("https://a.b/c".into()));
        assert_eq!(extract_url("not a link"), None);
    }
}
