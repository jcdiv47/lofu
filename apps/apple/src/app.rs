//! The app's state, and how background answers land in it (`poll`).

use std::collections::HashMap;
use std::time::{SystemTime, UNIX_EPOCH};

use rune::{TextEdit, Tx, Waker};
use rune_kit::shell::NavigationStackState;

use crate::api::{ApiError, Login};
use crate::library::{Library, Snapshot, Source};
use crate::model::{Bookmark, Highlight};
use crate::net::{Done, Images, Net, read_file, remove_file, write_file};
use crate::store;

/// How long a search waits after the last key before asking the server.
pub const SEARCH_DEBOUNCE: f64 = 0.18;
/// How long a cleared selection's text is kept for the Highlight button.
pub const SELECTION_GRACE: f64 = 0.5;
/// How often the library syncs while the app is open.
pub const SYNC_EVERY: f64 = 300.0;

#[derive(Clone, Debug, PartialEq)]
pub enum Page {
    /// Phones: the sources (Library).
    Home,
    /// The bookmarks of the current source.
    List,
    /// A bookmark's saved text.
    Reader(String),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ViewMode {
    #[default]
    List,
    Cards,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Dialog {
    Add,
    Settings,
    /// Delete for good (from the Trash).
    ConfirmDelete(String),
    /// A phone's actions for a bookmark.
    Actions(String),
    NewCollection,
}

#[derive(Default)]
pub struct Connect {
    pub server: TextEdit,
    pub token: TextEdit,
    pub error: Option<String>,
    pub busy: bool,
}

#[derive(Default)]
pub struct SyncState {
    pub running: bool,
    pub error: Option<String>,
    pub offline: bool,
    /// Unix seconds of the last sync that finished.
    pub last: Option<f64>,
    /// Clock time the next sync is due.
    pub next: f64,
}

pub struct Hit {
    pub id: String,
    pub snippet: Option<String>,
}

#[derive(Default)]
pub struct Search {
    pub edit: TextEdit,
    pub seq: u64,
    /// When to ask the server for the current text.
    pub due: Option<f64>,
    pub results: Option<Results>,
    pub open: bool,
}

pub struct Results {
    pub query: String,
    pub hits: Vec<Hit>,
    pub total: Option<u64>,
    /// Matched on the device: the server couldn't be asked.
    pub here: bool,
    pub loading: bool,
}

pub enum ArticleState {
    Loading,
    Ready {
        markdown: String,
        images: HashMap<String, String>,
    },
    /// The server couldn't read the page, or has no text for it.
    Unreadable(String),
    Failed(String),
}

pub struct Reader {
    pub id: String,
    pub article: ArticleState,
    /// What's selected in the text, to highlight.
    pub selection: Option<String>,
    /// When the selection cleared: its text is kept a moment, since pressing Highlight clears
    /// it before the press lands.
    pub cleared_at: Option<f64>,
    pub busy: bool,
}

pub struct Toast {
    pub text: String,
    pub until: f64,
}

pub struct State {
    pub net: Net,
    pub images: Images,
    pub login: Option<Login>,
    /// The device's files have been read (the login and snapshot).
    pub started: bool,
    pub lib: Library,
    pub source: Source,
    pub sync: SyncState,
    pub connect: Connect,
    pub search: Search,
    pub reader: Option<Reader>,
    pub view: ViewMode,
    pub dialog: Option<Dialog>,
    pub add: TextEdit,
    pub add_error: Option<String>,
    pub add_busy: bool,
    pub name: TextEdit,
    pub toast: Option<Toast>,
    pub nav: NavigationStackState<Page>,
    pub sidebar_open: bool,
    pub collections_folded: bool,
    pub tags_folded: bool,
    pub kinds_folded: bool,
    /// The poll clock, seconds.
    pub now: f64,
    /// Seconds since the Unix epoch, refreshed by `poll`.
    pub unix: f64,
    /// Whether the window is a phone's: set by `view`.
    pub phone: std::cell::Cell<bool>,
    /// Saving the snapshot is due (after a sync).
    pub dirty: bool,
}

impl Default for State {
    fn default() -> Self {
        State {
            net: Net::default(),
            images: Images::default(),
            login: None,
            started: false,
            lib: Library::default(),
            source: Source::All,
            sync: SyncState::default(),
            connect: Connect { server: TextEdit::new(""), token: TextEdit::new(""), ..Connect::default() },
            search: Search { edit: TextEdit::new(""), ..Search::default() },
            reader: None,
            view: ViewMode::List,
            dialog: None,
            add: TextEdit::new(""),
            add_error: None,
            add_busy: false,
            name: TextEdit::new(""),
            toast: None,
            nav: NavigationStackState::new(Page::Home),
            sidebar_open: true,
            collections_folded: false,
            tags_folded: true,
            kinds_folded: true,
            now: 0.0,
            unix: unix_now(),
            phone: std::cell::Cell::new(false),
            dirty: false,
        }
    }
}

pub fn unix_now() -> f64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64())
}

const SNAPSHOT: &str = "library.json";

impl State {
    pub fn setup(&mut self, waker: Waker) {
        self.images.cache = Some(rune::ImageCache::new(waker.clone()));
        self.net.set_waker(waker);
    }

    /// Reads the login and the snapshot kept on the device (a task, after the first frame).
    pub fn start(&mut self) {
        self.net.run("lofu load", || {
            let login = store::read_login();
            let snapshot = read_file(SNAPSHOT)
                .and_then(|b| serde_json::from_slice::<Snapshot>(&b).ok())
                .filter(|s| login.as_ref().is_some_and(|l| l.server == s.server));
            Done::Loaded { login, snapshot }
        });
    }

    pub fn toast(&mut self, text: impl Into<String>, tx: &mut Tx) {
        let until = self.now + 3.0;
        self.toast = Some(Toast { text: text.into(), until });
        tx.wake_at(until);
    }

    pub fn sync_now(&mut self) {
        let Some(login) = self.login.clone() else { return };
        if self.sync.running {
            return;
        }
        self.sync.running = true;
        self.net.sync(login, self.lib.cursor, self.lib.generation.clone());
    }

    fn save_snapshot(&mut self) {
        if let Some(login) = &self.login
            && let Ok(bytes) = serde_json::to_vec(&self.lib.snapshot(&login.server))
        {
            write_file(SNAPSHOT, bytes);
        }
        self.dirty = false;
    }

    /// Forgets the login and everything kept for it.
    pub fn sign_out(&mut self) {
        store::forget_login();
        remove_file(SNAPSHOT);
        let net = std::mem::take(&mut self.net);
        let images = std::mem::take(&mut self.images);
        *self = State { net, images, started: true, ..State::default() };
        self.net.set_login(None);
    }

    pub fn signed_in(&mut self, login: Login) {
        self.net.set_login(Some(login.clone()));
        self.login = Some(login);
        self.sync.next = self.now + SYNC_EVERY;
        self.sync_now();
    }

    /// Lands what background work finished. True when anything changed.
    pub fn poll(&mut self, now: f64, tx: &mut Tx) -> bool {
        self.now = now;
        let mut changed = false;
        for done in self.net.take() {
            changed = true;
            self.land(done, tx);
        }
        if let Some(due) = self.search.due
            && now >= due
        {
            self.search.due = None;
            crate::actions::run_search(self);
            changed = true;
        }
        if self.toast.as_ref().is_some_and(|t| now >= t.until) {
            self.toast = None;
            changed = true;
        }
        if self.login.is_some() && self.started && now >= self.sync.next {
            self.sync.next = now + SYNC_EVERY;
            self.sync_now();
            tx.wake_at(self.sync.next);
        }
        if let Some(r) = self.reader.as_mut()
            && r.cleared_at.is_some_and(|t| now >= t + SELECTION_GRACE)
        {
            r.cleared_at = None;
            r.selection = None;
            changed = true;
        }
        if self.images.settle() {
            changed = true;
        }
        if self.nav.poll(now) {
            changed = true;
        }
        changed
    }

    fn land(&mut self, done: Done, tx: &mut Tx) {
        match done {
            Done::Loaded { login, snapshot } => {
                self.started = true;
                tx.instant();
                if let Some(s) = snapshot {
                    self.lib = Library::from_snapshot(s);
                }
                if let Some(l) = login {
                    self.signed_in(l);
                }
            }
            Done::Checked { login, result } => {
                self.connect.busy = false;
                match result {
                    Ok(()) => {
                        store::write_login(&login);
                        self.connect.error = None;
                        self.lib = Library::default();
                        self.signed_in(login);
                    }
                    Err(e) => self.connect.error = Some(e.to_string()),
                }
            }
            Done::Synced { result, reset } => {
                self.sync.running = false;
                match result {
                    Ok(pages) => {
                        if reset {
                            self.lib = Library::default();
                        }
                        let first = !self.lib.loaded;
                        for p in pages {
                            self.lib.apply(p);
                        }
                        if first {
                            tx.instant();
                        }
                        self.sync.error = None;
                        self.sync.offline = false;
                        self.sync.last = Some(unix_now());
                        self.save_snapshot();
                    }
                    Err(ApiError::Offline(_)) => self.sync.offline = true,
                    Err(e) => self.sync.error = Some(e.to_string()),
                }
            }
            Done::Searched { seq, result } => {
                if seq != self.search.seq {
                    return;
                }
                let query = self.search.edit.text.trim().to_owned();
                match result {
                    Ok(page) => {
                        for h in &page.hits {
                            if !self.lib.bookmarks.contains_key(&h.bookmark.id) {
                                self.lib.upsert(h.bookmark.clone());
                            }
                        }
                        let hits = page.hits.into_iter().map(|h| Hit { id: h.bookmark.id, snippet: h.snippet }).collect();
                        self.search.results = Some(Results { query, hits, total: page.estimated_total, here: false, loading: false });
                    }
                    Err(_) => {
                        let ids = self.lib.search_here(&self.source, &query);
                        let hits = ids.into_iter().map(|id| Hit { id, snippet: None }).collect();
                        self.search.results = Some(Results { query, hits, total: None, here: true, loading: false });
                    }
                }
            }
            Done::Article { id, result } => {
                let Some(r) = self.reader.as_mut().filter(|r| r.id == id) else { return };
                r.article = match result {
                    Ok((Some(md), images)) if !md.trim().is_empty() => {
                        let images = images.into_iter().map(|i| (i.src.clone(), i.proxy.unwrap_or(i.src))).collect();
                        ArticleState::Ready { markdown: md, images }
                    }
                    Ok(_) => ArticleState::Unreadable(unreadable_reason(self.lib.get(&id))),
                    Err(e) => ArticleState::Failed(e.to_string()),
                };
            }
            Done::Highlights { id, result } => {
                if let Ok(list) = result {
                    self.lib.highlights.insert(id, list);
                    self.lib.touch();
                }
            }
            Done::HighlightAdded { result } => {
                if let Some(r) = self.reader.as_mut() {
                    r.busy = false;
                }
                match result {
                    Ok(h) => {
                        self.lib.highlights.entry(h.bookmark_id.clone()).or_default().push(h);
                        self.lib.touch();
                        self.dirty = true;
                        if let Some(r) = self.reader.as_mut() {
                            r.selection = None;
                        }
                        tx.clear_text_selection();
                    }
                    Err(e) => self.toast(format!("Couldn't highlight: {e}"), tx),
                }
            }
            Done::HighlightRemoved { result } => {
                if let Err(e) = result {
                    self.toast(format!("Couldn't remove the highlight: {e}"), tx);
                    self.sync_now();
                }
            }
            Done::Saved { result } => {
                self.add_busy = false;
                match result {
                    Ok(b) => {
                        self.lib.upsert(b);
                        self.dirty = true;
                        self.dialog = None;
                        self.add = TextEdit::new("");
                        self.add_error = None;
                        self.toast("Saved. lofu is reading the page.", tx);
                        // The server reads the page in a moment: pick up its title and text.
                        self.sync.next = self.now + 8.0;
                        tx.wake_at(self.sync.next);
                    }
                    Err(e) => self.add_error = Some(e.to_string()),
                }
            }
            Done::Updated { before, result } => match result {
                Ok(b) => {
                    self.lib.upsert(b);
                    self.dirty = true;
                }
                Err(e) => {
                    self.lib.upsert(before);
                    self.toast(format!("Couldn't save the change: {e}"), tx);
                }
            },
            Done::Removed { before, result } => {
                if let Err(e) = result {
                    self.lib.upsert(before);
                    self.toast(format!("Couldn't delete it: {e}"), tx);
                } else {
                    self.dirty = true;
                }
            }
            Done::CollectionMade { result } => match result {
                Ok(c) => {
                    let id = c.id.clone();
                    self.lib.collections.push(c);
                    self.lib.touch();
                    self.source = Source::Collection(id);
                    self.dialog = None;
                }
                Err(e) => self.toast(format!("Couldn't make the collection: {e}"), tx),
            },
            Done::Image { url, bytes } => self.images.landed(url, bytes),
            Done::ImageDropped { url } => self.images.dropped(&url),
        }
        if self.dirty && !self.sync.running {
            self.save_snapshot();
        }
    }

    pub fn bookmark(&self, id: &str) -> Option<&Bookmark> {
        self.lib.get(id)
    }

    pub fn highlights(&self, id: &str) -> &[Highlight] {
        self.lib.highlights_of(id)
    }

    /// The ids the list shows: search results while searching, else the source's.
    pub fn list_ids(&self) -> std::rc::Rc<Vec<String>> {
        match &self.search.results {
            Some(r) if !self.search.edit.text.trim().is_empty() => std::rc::Rc::new(r.hits.iter().map(|h| h.id.clone()).collect()),
            _ => self.lib.ids(&self.source),
        }
    }

    pub fn searching(&self) -> bool {
        !self.search.edit.text.trim().is_empty()
    }
}

fn unreadable_reason(b: Option<&Bookmark>) -> String {
    match b {
        Some(b) if b.content_status == crate::model::ContentStatus::Pending => "lofu is still reading this page.".into(),
        Some(b) if b.content_status == crate::model::ContentStatus::Skipped => "This site opens as a web page.".into(),
        Some(b) => b.content_error.clone().unwrap_or_else(|| "lofu couldn't read this page.".into()),
        None => "lofu couldn't read this page.".into(),
    }
}
