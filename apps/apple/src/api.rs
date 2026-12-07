//! The lofu HTTP API, blocking: every call runs on a worker thread (`net.rs`), never the UI's.

use std::sync::OnceLock;
use std::time::Duration;

use serde::de::DeserializeOwned;
use serde_json::Value;
use ureq::Agent;

use crate::model::{ArticleImage, ArticleResponse, Bookmark, Collection, Highlight, HighlightList, SearchPage, SyncPage};

/// A server and the token it accepts.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Login {
    pub server: String,
    pub token: String,
}

impl Login {
    pub fn new(server: &str, token: &str) -> Login {
        Login { server: normalize_server(server), token: token.trim().to_owned() }
    }

    /// An absolute URL for a path the server handed out (its image proxy).
    pub fn url(&self, path: &str) -> String {
        if path.starts_with("http://") || path.starts_with("https://") { path.to_owned() } else { format!("{}{path}", self.server) }
    }
}

/// `lofu.example.ts.net` → `https://lofu.example.ts.net`, without a trailing slash.
pub fn normalize_server(s: &str) -> String {
    let s = s.trim().trim_end_matches('/');
    if s.is_empty() || s.contains("://") { s.to_owned() } else { format!("https://{s}") }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ApiError {
    /// The server couldn't be reached (no network, or it's down).
    Offline(String),
    /// It answered 401.
    Unauthorized,
    /// It answered and refused, with its reason.
    Refused(String),
}

impl std::fmt::Display for ApiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ApiError::Offline(server) => write!(f, "Can't reach {server}."),
            ApiError::Unauthorized => f.write_str("The server didn't accept this token."),
            ApiError::Refused(why) => f.write_str(why),
        }
    }
}

pub type ApiResult<T> = Result<T, ApiError>;

fn agent() -> &'static Agent {
    static AGENT: OnceLock<Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        Agent::config_builder()
            .timeout_connect(Some(Duration::from_secs(10)))
            .timeout_global(Some(Duration::from_secs(45)))
            .http_status_as_error(false)
            .user_agent("lofu-apple/1")
            .build()
            .into()
    })
}

/// Search results come in pages of this many.
pub const SEARCH_PAGE: usize = 60;

const fn q(s: &str) -> Encoded<'_> {
    Encoded(s)
}

/// Percent-encodes a query parameter's value.
struct Encoded<'a>(&'a str);

impl std::fmt::Display for Encoded<'_> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        for b in self.0.bytes() {
            match b {
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => write!(f, "{}", b as char)?,
                _ => write!(f, "%{b:02X}")?,
            }
        }
        Ok(())
    }
}

/// What a search narrows to besides its words.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SearchFilter {
    pub collection_id: Option<String>,
    pub tag: Option<String>,
    pub favorite: bool,
    pub kind: Option<&'static str>,
    pub trashed: Option<bool>,
}

impl Login {
    fn request<T: DeserializeOwned>(&self, method: &str, path: &str, body: Option<Value>) -> ApiResult<T> {
        if self.server.is_empty() || self.token.is_empty() {
            return Err(ApiError::Refused("Set your lofu server in Settings.".into()));
        }
        let url = format!("{}{path}", self.server);
        let auth = format!("Bearer {}", self.token);
        let a = agent();
        let sent = match (method, body) {
            ("GET", _) => a.get(&url).header("authorization", &auth).call(),
            ("DELETE", _) => a.delete(&url).header("authorization", &auth).call(),
            ("POST", Some(b)) => a.post(&url).header("authorization", &auth).send_json(b),
            ("POST", None) => a.post(&url).header("authorization", &auth).send_empty(),
            ("PATCH", b) => a.patch(&url).header("authorization", &auth).send_json(b.unwrap_or(Value::Null)),
            (m, _) => return Err(ApiError::Refused(format!("Unsupported method {m}"))),
        };
        let mut res = sent.map_err(|_| ApiError::Offline(self.server.clone()))?;
        let status = res.status().as_u16();
        let text = res.body_mut().with_config().limit(64 << 20).read_to_string().map_err(|_| ApiError::Offline(self.server.clone()))?;
        if status == 401 {
            return Err(ApiError::Unauthorized);
        }
        if !(200..300).contains(&status) {
            let why = serde_json::from_str::<Value>(&text)
                .ok()
                .and_then(|v| v.get("error").and_then(|e| e.as_str()).map(str::to_owned))
                .unwrap_or_else(|| format!("HTTP {status}"));
            return Err(ApiError::Refused(why));
        }
        let text = if text.trim().is_empty() { "null" } else { &text };
        serde_json::from_str(text).map_err(|e| ApiError::Refused(format!("Unexpected answer: {e}")))
    }

    /// Checks the address and token before they're saved.
    pub fn check(&self) -> ApiResult<SyncPage> {
        self.request("GET", "/v1/sync?since=0&limit=1", None)
    }

    pub fn sync(&self, since: u64) -> ApiResult<SyncPage> {
        self.request("GET", &format!("/v1/sync?since={since}&limit=1000"), None)
    }

    pub fn search(&self, query: &str, filter: &SearchFilter, offset: usize) -> ApiResult<SearchPage> {
        let mut path = format!("/v1/search?q={}&limit={SEARCH_PAGE}&offset={offset}", q(query));
        if let Some(t) = filter.trashed {
            path.push_str(&format!("&trashed={t}"));
        }
        if let Some(k) = filter.kind {
            path.push_str(&format!("&type={k}"));
        }
        if let Some(c) = &filter.collection_id {
            path.push_str(&format!("&collectionId={}", q(c)));
        }
        if let Some(t) = &filter.tag {
            path.push_str(&format!("&tags={}", q(t)));
        }
        if filter.favorite {
            path.push_str("&favorite=true");
        }
        self.request("GET", &path, None)
    }

    /// The saved text as Markdown, and its images (with absolute proxy URLs).
    pub fn article(&self, id: &str) -> ApiResult<(Option<String>, Vec<ArticleImage>)> {
        let r: ArticleResponse = self.request("GET", &format!("/v1/bookmarks/{id}?content=markdown"), None)?;
        let images = r.images.unwrap_or_default().into_iter().map(|mut i| {
            i.proxy = i.proxy.map(|p| self.url(&p));
            i
        });
        Ok((r.content, images.collect()))
    }

    pub fn highlights(&self, id: &str) -> ApiResult<Vec<Highlight>> {
        Ok(self.request::<HighlightList>("GET", &format!("/v1/bookmarks/{id}/highlights"), None)?.items)
    }

    pub fn add_highlight(&self, id: &str, quote: &str, prefix: &str, suffix: &str) -> ApiResult<Highlight> {
        let body = serde_json::json!({ "quote": quote, "prefix": prefix, "suffix": suffix });
        self.request("POST", &format!("/v1/bookmarks/{id}/highlights"), Some(body))
    }

    pub fn remove_highlight(&self, id: &str) -> ApiResult<Value> {
        self.request("DELETE", &format!("/v1/highlights/{id}"), None)
    }

    /// Saves a URL; the server fetches and reads the page afterwards.
    pub fn create(&self, url: &str, collection_id: Option<&str>) -> ApiResult<Bookmark> {
        let mut body = serde_json::json!({ "url": url });
        if let Some(c) = collection_id {
            body["collectionId"] = Value::String(c.to_owned());
        }
        self.request("POST", "/v1/bookmarks", Some(body))
    }

    pub fn update(&self, id: &str, patch: Value) -> ApiResult<Bookmark> {
        self.request("PATCH", &format!("/v1/bookmarks/{id}"), Some(patch))
    }

    /// Deletes a bookmark for good (the server keeps a tombstone for sync).
    pub fn remove(&self, id: &str) -> ApiResult<Value> {
        self.request("DELETE", &format!("/v1/bookmarks/{id}"), None)
    }

    pub fn refetch(&self, id: &str) -> ApiResult<Bookmark> {
        self.request("POST", &format!("/v1/bookmarks/{id}/refetch"), None)
    }

    pub fn create_collection(&self, name: &str) -> ApiResult<Collection> {
        self.request("POST", "/v1/collections", Some(serde_json::json!({ "name": name })))
    }
}

/// Downloads an image's bytes. The token goes only to the lofu server itself.
pub fn fetch_bytes(url: &str, login: Option<&Login>) -> Option<Vec<u8>> {
    let mut req = agent().get(url);
    if let Some(l) = login.filter(|l| !l.server.is_empty() && url.starts_with(&l.server)) {
        req = req.header("authorization", &format!("Bearer {}", l.token));
    }
    let mut res = req.call().ok()?;
    if !res.status().is_success() {
        return None;
    }
    res.body_mut().with_config().limit(24 << 20).read_to_vec().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn servers_are_normalized() {
        assert_eq!(normalize_server(" lofu.example.ts.net/ "), "https://lofu.example.ts.net");
        assert_eq!(normalize_server("http://127.0.0.1:8787//"), "http://127.0.0.1:8787");
        assert_eq!(Login::new("x.ts.net", " t ").url("/img/a?u=b"), "https://x.ts.net/img/a?u=b");
    }

    #[test]
    fn query_values_are_encoded() {
        assert_eq!(q("a b/#é").to_string(), "a%20b%2F%23%C3%A9");
    }
}
