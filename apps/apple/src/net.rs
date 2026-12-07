//! Work off the UI thread: API calls and file reads and writes run on task threads and land as
//! [`Done`] in `poll`; pictures load on a small pool of their own, newest asks first.

use std::cell::{Cell, RefCell};
use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Condvar, Mutex};

use rune::{Image, ImageCache, Waker};

use crate::api::{ApiResult, Login, SearchFilter, fetch_bytes};
use crate::library::Snapshot;
use crate::model::{ArticleImage, Bookmark, Collection, Highlight, SearchPage, SyncPage};

/// A finished piece of background work. Sent once through a channel, so its size doesn't matter.
#[allow(clippy::large_enum_variant)]
pub enum Done {
    /// At launch: the login and the snapshot kept on the device.
    Loaded {
        login: Option<Login>,
        snapshot: Option<Snapshot>,
    },
    Checked {
        login: Login,
        result: ApiResult<()>,
    },
    /// Every page since `since`; `reset` when the server's database was replaced and the pages
    /// start from 0.
    Synced {
        result: ApiResult<Vec<SyncPage>>,
        reset: bool,
    },
    Searched {
        seq: u64,
        result: ApiResult<SearchPage>,
    },
    Article {
        id: String,
        result: ApiResult<(Option<String>, Vec<ArticleImage>)>,
    },
    Highlights {
        id: String,
        result: ApiResult<Vec<Highlight>>,
    },
    HighlightAdded {
        result: ApiResult<Highlight>,
    },
    HighlightRemoved {
        result: ApiResult<()>,
    },
    Saved {
        result: ApiResult<Bookmark>,
    },
    /// A change sent to the server, with the bookmark as it was before, to put back if refused.
    Updated {
        before: Bookmark,
        result: ApiResult<Bookmark>,
    },
    Removed {
        before: Bookmark,
        result: ApiResult<()>,
    },
    CollectionMade {
        result: ApiResult<Collection>,
    },
    Image {
        url: String,
        bytes: Option<Vec<u8>>,
    },
    /// A picture asked for and then dropped from the queue (scrolled past): ask again if needed.
    ImageDropped {
        url: String,
    },
}

pub struct Net {
    tx: Sender<Done>,
    rx: Receiver<Done>,
    waker: Option<Waker>,
    pictures: Arc<Pictures>,
}

impl Default for Net {
    fn default() -> Self {
        let (tx, rx) = channel();
        Net { tx, rx, waker: None, pictures: Arc::new(Pictures::default()) }
    }
}

impl Net {
    pub fn set_waker(&mut self, waker: Waker) {
        self.waker = Some(waker.clone());
        Pictures::start(&self.pictures, self.tx.clone(), waker);
    }

    pub fn set_login(&self, login: Option<Login>) {
        *self.pictures.login.lock().unwrap() = login;
    }

    /// Runs `work` on a task thread; its answer lands in `poll`.
    pub fn run(&self, name: &str, work: impl FnOnce() -> Done + Send + 'static) {
        let (tx, waker) = (self.tx.clone(), self.waker.clone());
        let job = move || {
            let _ = tx.send(work());
            if let Some(w) = waker {
                w();
            }
        };
        if rune::task::spawn(name.to_owned(), job).is_err() {
            eprintln!("lofu: no thread for {name}");
        }
    }

    pub fn take(&self) -> Vec<Done> {
        self.rx.try_iter().collect()
    }

    pub fn sync(&self, login: Login, since: u64, generation: Option<String>) {
        self.run("lofu sync", move || {
            let fetch = |mut since: u64| -> ApiResult<Vec<SyncPage>> {
                let mut pages = Vec::new();
                loop {
                    let page = login.sync(since)?;
                    let more = page.has_more && page.cursor > since;
                    since = page.cursor;
                    pages.push(page);
                    if !more {
                        return Ok(pages);
                    }
                }
            };
            match fetch(since) {
                Ok(pages)
                    if since > 0
                        && matches!((&generation, pages.first().and_then(|p| p.generation.as_ref())), (Some(a), Some(b)) if a != b) =>
                {
                    Done::Synced { result: fetch(0), reset: true }
                }
                result => Done::Synced { result, reset: false },
            }
        });
    }

    pub fn search(&self, login: Login, seq: u64, query: String, filter: SearchFilter) {
        self.run("lofu search", move || Done::Searched { seq, result: login.search(&query, &filter, 0) });
    }

    /// Asks for a picture; the newest asks load first.
    pub fn picture(&self, url: &str) {
        self.pictures.push(url.to_owned());
    }
}

/// The picture queue and its loaders.
#[derive(Default)]
struct Pictures {
    queue: Mutex<VecDeque<String>>,
    ready: Condvar,
    login: Mutex<Option<Login>>,
    /// Where a dropped ask is reported.
    dropped: Mutex<Option<(Sender<Done>, Waker)>>,
}

const LOADERS: usize = 6;
const QUEUE_MAX: usize = 120;

impl Pictures {
    fn start(this: &Arc<Pictures>, tx: Sender<Done>, waker: Waker) {
        for i in 0..LOADERS {
            let (me, tx, waker) = (Arc::clone(this), tx.clone(), waker.clone());
            let _ = std::thread::Builder::new().name(format!("lofu pictures {i}")).spawn(move || {
                loop {
                    let url = {
                        let mut q = me.queue.lock().unwrap();
                        loop {
                            if let Some(u) = q.pop_back() {
                                break u;
                            }
                            q = me.ready.wait(q).unwrap();
                        }
                    };
                    let login = me.login.lock().unwrap().clone();
                    let bytes = fetch_bytes(&url, login.as_ref());
                    if tx.send(Done::Image { url, bytes }).is_err() {
                        return;
                    }
                    waker();
                }
            });
        }
        *this.dropped.lock().unwrap() = Some((tx, waker));
    }

    fn push(&self, url: String) {
        let mut q = self.queue.lock().unwrap();
        q.push_back(url);
        while q.len() > QUEUE_MAX {
            if let Some(old) = q.pop_front()
                && let Some((tx, waker)) = &*self.dropped.lock().unwrap()
            {
                let _ = tx.send(Done::ImageDropped { url: old });
                waker();
            }
        }
        self.ready.notify_one();
    }
}

/// Pictures by URL: loaded, loading, or failed. Bounded: past [`KEEP`] the least recently shown
/// go, and load again when they show.
#[derive(Default)]
pub struct Images {
    pub cache: Option<ImageCache>,
    slots: RefCell<HashMap<String, (Slot, u64)>>,
    tick: Cell<u64>,
    /// Bumped as pictures land: what's drawn with them is out of date.
    pub epoch: u64,
    /// Pictures still decoding: when one finishes, views that test readiness rebuild.
    decoding: Vec<Image>,
}

#[derive(Clone)]
enum Slot {
    Loading,
    Ready(Image),
    Failed,
}

const KEEP: usize = 500;

impl Images {
    /// The picture at `url` if it's here; otherwise asks for it and says `None` until it lands.
    pub fn get(&self, net: &Net, url: &str) -> Option<Image> {
        if url.is_empty() || self.cache.is_none() {
            return None;
        }
        let tick = self.tick.get() + 1;
        self.tick.set(tick);
        let mut slots = self.slots.borrow_mut();
        if let Some((slot, used)) = slots.get_mut(url) {
            *used = tick;
            return match slot {
                Slot::Ready(i) if i.error().is_none() => Some(i.clone()),
                _ => None,
            };
        }
        slots.insert(url.to_owned(), (Slot::Loading, tick));
        net.picture(url);
        None
    }

    /// Whether `url` failed to load (so a placeholder can stop waiting for it).
    pub fn failed(&self, url: &str) -> bool {
        match self.slots.borrow().get(url) {
            Some((Slot::Failed, _)) => true,
            Some((Slot::Ready(i), _)) => i.error().is_some(),
            _ => false,
        }
    }

    pub fn landed(&mut self, url: String, bytes: Option<Vec<u8>>) {
        let slot = match (bytes, &self.cache) {
            (Some(b), Some(cache)) if !b.is_empty() => {
                let img = cache.load(b);
                if !img.is_ready() {
                    self.decoding.push(img.clone());
                }
                Slot::Ready(img)
            }
            _ => Slot::Failed,
        };
        let mut slots = self.slots.borrow_mut();
        self.epoch += 1;
        let used = slots.get(&url).map_or(0, |s| s.1);
        slots.insert(url, (slot, used));
        if slots.len() > KEEP {
            let mut ages: Vec<u64> = slots.values().map(|s| s.1).collect();
            ages.sort_unstable();
            let cut = ages[slots.len() - KEEP * 3 / 4];
            slots.retain(|_, (slot, used)| *used >= cut || matches!(slot, Slot::Loading));
        }
    }

    /// Whether a picture finished decoding since the last call.
    pub fn settle(&mut self) -> bool {
        let before = self.decoding.len();
        self.decoding.retain(|i| !i.is_ready() && i.error().is_none());
        let done = self.decoding.len() != before;
        if done {
            self.epoch += 1;
        }
        done
    }

    pub fn dropped(&self, url: &str) {
        let mut slots = self.slots.borrow_mut();
        if matches!(slots.get(url), Some((Slot::Loading, _))) {
            slots.remove(url);
        }
    }
}

/// Where the app keeps its files: the snapshot, and on macOS the login.
pub fn data_dir() -> Option<PathBuf> {
    rune::dirs::AppDirs::new(crate::APP_ID).map(|d| d.data().to_path_buf())
}

/// Writes `bytes` to `name` in the data folder, through a temporary file (off the UI thread).
pub fn write_file(name: &str, bytes: Vec<u8>) {
    let Some(dir) = data_dir() else { return };
    let name = name.to_owned();
    let _ = rune::task::spawn("lofu write", move || {
        if std::fs::create_dir_all(&dir).is_err() {
            return;
        }
        let tmp = dir.join(format!(".{name}.tmp"));
        if std::fs::write(&tmp, &bytes).is_ok() {
            let _ = std::fs::rename(&tmp, dir.join(&name));
        }
    });
}

pub fn read_file(name: &str) -> Option<Vec<u8>> {
    std::fs::read(data_dir()?.join(name)).ok()
}

pub fn remove_file(name: &str) {
    if let Some(dir) = data_dir() {
        let _ = std::fs::remove_file(dir.join(name));
    }
}
