//! The shapes the app reads from the lofu API (`packages/shared/src/schemas.ts`), the subset it
//! uses. Unknown fields are ignored, missing optional ones default, so older and newer servers
//! both parse.

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Article,
    Video,
    Image,
    Audio,
    Document,
    #[default]
    Link,
}

impl Kind {
    pub const ALL: [Kind; 6] = [Kind::Article, Kind::Video, Kind::Document, Kind::Image, Kind::Audio, Kind::Link];

    pub fn plural(self) -> &'static str {
        match self {
            Kind::Article => "Articles",
            Kind::Video => "Videos",
            Kind::Image => "Images",
            Kind::Audio => "Audio",
            Kind::Document => "Documents",
            Kind::Link => "Links",
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ContentStatus {
    #[default]
    Pending,
    Ok,
    Failed,
    Skipped,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Bookmark {
    pub id: String,
    pub url: String,
    pub title: String,
    pub excerpt: Option<String>,
    pub note: Option<String>,
    pub cover_url: Option<String>,
    /// The cover through the server's image proxy (a path), for sites that refuse hotlinks.
    pub cover_proxy: Option<String>,
    pub favicon_url: Option<String>,
    pub domain: String,
    #[serde(rename = "type")]
    pub kind: Kind,
    pub tags: Vec<String>,
    pub collection_id: Option<String>,
    pub favorite: bool,
    pub trashed: bool,
    pub word_count: Option<u32>,
    pub content_status: ContentStatus,
    pub content_error: Option<String>,
    /// Its place in its collection's manual order, ascending.
    pub sort: Option<f64>,
    pub created_at: String,
    pub updated_at: String,
    pub deleted_at: Option<String>,
    pub seq: u64,
}

impl Bookmark {
    pub fn title_or_url(&self) -> &str {
        if self.title.trim().is_empty() { &self.url } else { self.title.trim() }
    }

    /// Minutes to read at 230 words a minute.
    pub fn minutes(&self) -> Option<u32> {
        self.word_count.filter(|w| *w > 0).map(|w| (w as f32 / 230.0).ceil().max(1.0) as u32)
    }

    pub fn readable(&self) -> bool {
        self.content_status == ContentStatus::Ok
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Collection {
    pub id: String,
    pub name: String,
    pub parent_id: Option<String>,
    pub sort: f64,
    pub color: Option<String>,
    pub deleted_at: Option<String>,
    pub seq: u64,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Highlight {
    pub id: String,
    pub bookmark_id: String,
    pub quote: String,
    pub prefix: String,
    pub suffix: String,
    pub note: Option<String>,
    pub color: Option<String>,
    pub created_at: String,
    pub deleted_at: Option<String>,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SyncPage {
    pub cursor: u64,
    pub has_more: bool,
    pub bookmarks: Vec<Bookmark>,
    pub collections: Vec<Collection>,
    pub highlights: Vec<Highlight>,
    /// The server database's identity: another one than before means it was replaced and the
    /// client must sync from 0.
    pub generation: Option<String>,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct SearchHit {
    pub bookmark: Bookmark,
    /// Matched content with `<mark>` around hits.
    pub snippet: Option<String>,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SearchPage {
    pub hits: Vec<SearchHit>,
    pub estimated_total: Option<u64>,
}

/// An image of an article: where its Markdown points, and the server's proxy for it.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct ArticleImage {
    pub src: String,
    pub width: Option<f32>,
    pub height: Option<f32>,
    pub proxy: Option<String>,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct ArticleResponse {
    pub content: Option<String>,
    pub images: Option<Vec<ArticleImage>>,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct HighlightList {
    pub items: Vec<Highlight>,
}
