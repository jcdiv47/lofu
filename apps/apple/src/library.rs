//! The local mirror of the library, kept current with `/v1/sync`, so counts and sources are
//! instant and the last snapshot shows at launch, offline too.

use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap};
use std::rc::Rc;

use serde::{Deserialize, Serialize};

use crate::model::{Bookmark, Collection, Highlight, Kind, SyncPage};

/// Where the list's bookmarks come from.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Source {
    All,
    Unsorted,
    Favorites,
    Highlights,
    Kind(Kind),
    Collection(String),
    Tag(String),
    Trash,
}

impl Source {
    pub fn key(&self) -> String {
        match self {
            Source::All => "all".into(),
            Source::Unsorted => "unsorted".into(),
            Source::Favorites => "favorites".into(),
            Source::Highlights => "highlights".into(),
            Source::Kind(k) => format!("kind-{k:?}"),
            Source::Collection(id) => format!("collection-{id}"),
            Source::Tag(t) => format!("tag-{t}"),
            Source::Trash => "trash".into(),
        }
    }
}

/// What's written to the device between launches.
#[derive(Default, Serialize, Deserialize)]
pub struct Snapshot {
    pub server: String,
    pub cursor: u64,
    pub generation: Option<String>,
    pub bookmarks: Vec<Bookmark>,
    pub collections: Vec<Collection>,
    pub highlights: Vec<Highlight>,
}

/// A source's ids at a library version.
type IdsCache = (Source, u64, Rc<Vec<String>>);
/// The tags with their counts at a library version.
type TagsCache = (u64, Rc<Vec<(String, usize)>>);

#[derive(Default)]
pub struct Library {
    pub bookmarks: HashMap<String, Bookmark>,
    pub collections: Vec<Collection>,
    /// Highlights by bookmark id.
    pub highlights: HashMap<String, Vec<Highlight>>,
    pub cursor: u64,
    pub generation: Option<String>,
    /// Bumped on every change: a cache key for what's derived from the library.
    pub version: u64,
    /// Whether anything has arrived yet (the snapshot or a sync).
    pub loaded: bool,
    ids: RefCell<Option<IdsCache>>,
    tags: RefCell<Option<TagsCache>>,
}

fn matches(b: &Bookmark, source: &Source, highlighted: &HashMap<String, Vec<Highlight>>) -> bool {
    if b.deleted_at.is_some() {
        return false;
    }
    match source {
        Source::Trash => b.trashed,
        _ if b.trashed => false,
        Source::All => true,
        Source::Unsorted => b.collection_id.is_none(),
        Source::Favorites => b.favorite,
        Source::Highlights => highlighted.get(&b.id).is_some_and(|h| !h.is_empty()),
        Source::Kind(k) => b.kind == *k,
        Source::Collection(id) => b.collection_id.as_deref() == Some(id.as_str()),
        Source::Tag(t) => b.tags.iter().any(|x| x == t),
    }
}

impl Library {
    pub fn from_snapshot(s: Snapshot) -> Library {
        let mut lib = Library { cursor: s.cursor, generation: s.generation, loaded: true, ..Library::default() };
        lib.bookmarks = s.bookmarks.into_iter().map(|b| (b.id.clone(), b)).collect();
        lib.collections = s.collections;
        for h in s.highlights {
            lib.highlights.entry(h.bookmark_id.clone()).or_default().push(h);
        }
        lib.sort_collections();
        lib
    }

    pub fn snapshot(&self, server: &str) -> Snapshot {
        Snapshot {
            server: server.to_owned(),
            cursor: self.cursor,
            generation: self.generation.clone(),
            bookmarks: self.bookmarks.values().cloned().collect(),
            collections: self.collections.clone(),
            highlights: self.highlights.values().flatten().cloned().collect(),
        }
    }

    fn sort_collections(&mut self) {
        self.collections.sort_by(|a, b| a.sort.total_cmp(&b.sort).then_with(|| a.name.cmp(&b.name)));
    }

    /// Whether a sync page comes from another database than the one mirrored (a backup restored):
    /// then the mirror is dropped and synced again from 0.
    pub fn replaced_by(&self, page: &SyncPage) -> bool {
        matches!((&self.generation, &page.generation), (Some(a), Some(b)) if a != b)
    }

    /// Applies one page of `/v1/sync`: changes since the cursor, tombstones included.
    pub fn apply(&mut self, page: SyncPage) {
        for b in page.bookmarks {
            if b.deleted_at.is_some() {
                self.bookmarks.remove(&b.id);
                self.highlights.remove(&b.id);
            } else {
                self.bookmarks.insert(b.id.clone(), b);
            }
        }
        for c in page.collections {
            self.collections.retain(|x| x.id != c.id);
            if c.deleted_at.is_none() {
                self.collections.push(c);
            }
        }
        for h in page.highlights {
            let list = self.highlights.entry(h.bookmark_id.clone()).or_default();
            list.retain(|x| x.id != h.id);
            if h.deleted_at.is_none() {
                list.push(h);
            }
        }
        self.highlights.retain(|_, v| !v.is_empty());
        self.sort_collections();
        self.cursor = self.cursor.max(page.cursor);
        if page.generation.is_some() {
            self.generation = page.generation;
        }
        self.loaded = true;
        self.touch();
    }

    pub fn touch(&mut self) {
        self.version += 1;
    }

    /// Changes one bookmark on the device, as a change the server will be told of does.
    pub fn edit(&mut self, id: &str, f: impl FnOnce(&mut Bookmark)) {
        if let Some(b) = self.bookmarks.get_mut(id) {
            f(b);
            self.touch();
        }
    }

    pub fn upsert(&mut self, b: Bookmark) {
        self.bookmarks.insert(b.id.clone(), b);
        self.touch();
    }

    pub fn forget(&mut self, id: &str) {
        self.bookmarks.remove(id);
        self.highlights.remove(id);
        self.touch();
    }

    pub fn get(&self, id: &str) -> Option<&Bookmark> {
        self.bookmarks.get(id)
    }

    pub fn highlights_of(&self, id: &str) -> &[Highlight] {
        self.highlights.get(id).map_or(&[], Vec::as_slice)
    }

    /// A source's bookmarks, newest first (a collection in its manual order).
    pub fn ids(&self, source: &Source) -> Rc<Vec<String>> {
        if let Some((s, v, ids)) = &*self.ids.borrow()
            && s == source
            && *v == self.version
        {
            return ids.clone();
        }
        let mut list: Vec<&Bookmark> = self.bookmarks.values().filter(|b| matches(b, source, &self.highlights)).collect();
        match source {
            Source::Collection(_) | Source::Unsorted => list.sort_by(|a, b| {
                let key = |x: &Bookmark| x.sort.unwrap_or(-millis(&x.created_at));
                key(a).total_cmp(&key(b)).then_with(|| a.id.cmp(&b.id))
            }),
            _ => list.sort_by(|a, b| b.created_at.cmp(&a.created_at).then_with(|| b.id.cmp(&a.id))),
        }
        let ids = Rc::new(list.into_iter().map(|b| b.id.clone()).collect::<Vec<_>>());
        *self.ids.borrow_mut() = Some((source.clone(), self.version, ids.clone()));
        ids
    }

    pub fn count(&self, source: &Source) -> usize {
        self.bookmarks.values().filter(|b| matches(b, source, &self.highlights)).count()
    }

    /// Every tag in use outside the Trash, with how many bookmarks have it, by name.
    pub fn tags(&self) -> Rc<Vec<(String, usize)>> {
        if let Some((v, tags)) = &*self.tags.borrow()
            && *v == self.version
        {
            return tags.clone();
        }
        let mut counts: BTreeMap<String, usize> = BTreeMap::new();
        for b in self.bookmarks.values().filter(|b| !b.trashed && b.deleted_at.is_none()) {
            for t in &b.tags {
                *counts.entry(t.clone()).or_default() += 1;
            }
        }
        let mut tags: Vec<(String, usize)> = counts.into_iter().collect();
        tags.sort_by_key(|t| t.0.to_lowercase());
        let tags = Rc::new(tags);
        *self.tags.borrow_mut() = Some((self.version, tags.clone()));
        tags
    }

    pub fn collection_name(&self, id: &str) -> Option<&str> {
        self.collections.iter().find(|c| c.id == id).map(|c| c.name.as_str())
    }

    pub fn source_title(&self, source: &Source) -> String {
        match source {
            Source::All => "All Bookmarks".into(),
            Source::Unsorted => "Unsorted".into(),
            Source::Favorites => "Favorites".into(),
            Source::Highlights => "Highlights".into(),
            Source::Kind(k) => k.plural().into(),
            Source::Collection(id) => self.collection_name(id).unwrap_or("Collection").to_owned(),
            Source::Tag(t) => format!("#{t}"),
            Source::Trash => "Trash".into(),
        }
    }

    /// Matches on the device: titles, addresses, descriptions, notes and tags, for when the
    /// server can't be asked.
    pub fn search_here(&self, source: &Source, query: &str) -> Vec<String> {
        let words: Vec<String> = query.split_whitespace().map(str::to_lowercase).collect();
        if words.is_empty() {
            return Vec::new();
        }
        self.ids(source)
            .iter()
            .filter(|id| {
                let Some(b) = self.bookmarks.get(*id) else { return false };
                let hay = format!(
                    "{} {} {} {} {}",
                    b.title,
                    b.url,
                    b.excerpt.as_deref().unwrap_or(""),
                    b.note.as_deref().unwrap_or(""),
                    b.tags.join(" ")
                )
                .to_lowercase();
                words.iter().all(|w| hay.contains(w.trim_start_matches('#')))
            })
            .cloned()
            .collect()
    }
}

/// Milliseconds since the epoch of an ISO 8601 UTC time (`2026-06-28T10:05:43.173Z`), 0 when it
/// doesn't parse.
pub fn millis(iso: &str) -> f64 {
    parse_iso(iso).map_or(0.0, |(days, secs)| days as f64 * 86_400_000.0 + secs * 1000.0)
}

/// Days since the epoch and seconds into the day.
pub fn parse_iso(iso: &str) -> Option<(i64, f64)> {
    let (date, time) = iso.split_once('T')?;
    let mut d = date.split('-').map(|p| p.parse::<i64>().ok());
    let (y, m, dd) = (d.next()??, d.next()??, d.next()??);
    let time = time.trim_end_matches('Z');
    let mut t = time.split(':');
    let (h, mi, s) =
        (t.next()?.parse::<f64>().ok()?, t.next()?.parse::<f64>().ok()?, t.next().unwrap_or("0").parse::<f64>().unwrap_or(0.0));
    Some((days_from_civil(y, m, dd), h * 3600.0 + mi * 60.0 + s))
}

/// Howard Hinnant's days-from-civil.
pub fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bm(id: &str, created: &str) -> Bookmark {
        Bookmark { id: id.into(), title: id.into(), created_at: created.into(), ..Bookmark::default() }
    }

    #[test]
    fn sync_pages_apply_changes_and_tombstones() {
        let mut lib = Library::default();
        lib.apply(SyncPage {
            cursor: 3,
            bookmarks: vec![bm("a", "2026-01-01T00:00:00Z"), bm("b", "2026-02-01T00:00:00Z")],
            ..SyncPage::default()
        });
        assert_eq!(*lib.ids(&Source::All), ["b", "a"]);
        let mut gone = bm("a", "2026-01-01T00:00:00Z");
        gone.deleted_at = Some("2026-03-01T00:00:00Z".into());
        let mut trashed = bm("b", "2026-02-01T00:00:00Z");
        trashed.trashed = true;
        lib.apply(SyncPage { cursor: 5, bookmarks: vec![gone, trashed], ..SyncPage::default() });
        assert!(lib.ids(&Source::All).is_empty());
        assert_eq!(*lib.ids(&Source::Trash), ["b"]);
        assert_eq!(lib.cursor, 5);
    }

    #[test]
    fn dates_parse() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(millis("1970-01-02T00:00:01.5Z"), 86_401_500.0);
    }

    #[test]
    fn local_search_matches_every_word() {
        let mut lib = Library::default();
        let mut a = bm("a", "2026-01-01T00:00:00Z");
        a.title = "Rust in production".into();
        a.tags = vec!["homelab".into()];
        lib.apply(SyncPage { bookmarks: vec![a, bm("b", "2026-01-02T00:00:00Z")], ..SyncPage::default() });
        assert_eq!(lib.search_here(&Source::All, "rust #homelab"), ["a"]);
        assert!(lib.search_here(&Source::All, "go").is_empty());
    }
}
