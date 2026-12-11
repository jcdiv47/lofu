//! `lofu` — command-line client for the lofu bookmark server.
//!
//! Agent contract:
//! - stdout is JSON whenever it is not a terminal (or with `--json`); the
//!   shapes are the server's API objects (see `/openapi.json`).
//! - errors go to stderr (JSON in JSON mode) with stable exit codes:
//!   1 other, 2 usage, 3 not found, 4 unauthorized, 5 server unreachable,
//!   6 invalid request.
//! - `add` is idempotent: saving a known URL returns the existing bookmark.

mod client;
mod config;
mod output;

use std::io::{IsTerminal, Read};
use std::process::ExitCode;

use clap::{Args, Parser, Subcommand, ValueEnum};
use serde_json::{Map, Value, json};

use client::{Client, Error};
use output::Out;

#[derive(Parser)]
#[command(
    name = "lofu",
    version,
    about = "Bookmarks & read-later from the command line"
)]
struct Cli {
    /// Server URL (overrides LOFU_URL and the config file)
    #[arg(long, global = true, env = "LOFU_URL", hide_env_values = true)]
    server: Option<String>,
    /// API token (overrides LOFU_TOKEN and the config file)
    #[arg(long, global = true, env = "LOFU_TOKEN", hide_env_values = true)]
    token: Option<String>,
    /// Force JSON output (the default when stdout is not a terminal)
    #[arg(long, global = true)]
    json: bool,
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Save server URL and token to the config file
    Login {
        #[arg(long)]
        url: String,
        #[arg(long)]
        token: String,
    },
    /// Check connectivity and search status
    Health,
    /// Save a URL (idempotent; re-saving merges tags)
    Add(AddArgs),
    /// Show a bookmark, optionally with its extracted content
    Get {
        id: String,
        /// Include the extracted content in this format
        #[arg(long, value_enum, default_value_t = Format::None)]
        content: Format,
    },
    /// Print only the extracted content (markdown by default), for piping
    Content {
        id: String,
        #[arg(long, value_enum, default_value_t = RawFormat::Markdown)]
        format: RawFormat,
    },
    /// Update fields of a bookmark
    Update(UpdateArgs),
    /// Delete bookmarks for good (to move them to the Trash: `update --trashed true`)
    Rm {
        #[arg(required = true)]
        ids: Vec<String>,
    },
    /// List bookmarks, newest first
    Ls(ListArgs),
    /// Full-text search over titles, notes, highlights and page content
    Search(SearchArgs),
    /// List tags with counts
    Tags,
    /// Manage collections
    #[command(subcommand)]
    Collections(CollectionCmd),
    /// List highlights of a bookmark
    Highlights { id: String },
    /// Re-fetch and re-extract a page
    Refetch { id: String },
    /// Import bookmarks from another service
    #[command(subcommand)]
    Import(ImportCmd),
}

#[derive(Subcommand)]
enum ImportCmd {
    /// Import a Raindrop.io CSV export ("-" reads stdin). Safe to re-run.
    ///
    /// e.g. `raindrop bookmark export --format csv | lofu import raindrop -`
    Raindrop { file: String },
}

#[derive(Args)]
struct AddArgs {
    url: String,
    /// Tag (repeatable or comma-separated)
    #[arg(short, long = "tag", value_delimiter = ',')]
    tags: Vec<String>,
    #[arg(long)]
    title: Option<String>,
    #[arg(long)]
    note: Option<String>,
    /// Collection id
    #[arg(short, long)]
    collection: Option<String>,
    #[arg(long)]
    favorite: bool,
    /// Save it straight into the Trash
    #[arg(long, alias = "archived")]
    trashed: bool,
    /// Use this HTML instead of fetching the page ("-" reads stdin)
    #[arg(long, value_name = "PATH")]
    html: Option<String>,
}

#[derive(Args)]
struct UpdateArgs {
    id: String,
    #[arg(long)]
    title: Option<String>,
    /// New note ("" clears it)
    #[arg(long)]
    note: Option<String>,
    /// Replace all tags (comma-separated; "" clears)
    #[arg(long, value_delimiter = ',', num_args = 0..)]
    tags: Option<Vec<String>>,
    /// Add a tag (repeatable)
    #[arg(long = "add-tag", value_delimiter = ',')]
    add_tags: Vec<String>,
    /// Remove a tag (repeatable)
    #[arg(long = "remove-tag", value_delimiter = ',')]
    remove_tags: Vec<String>,
    /// Collection id, or "none" for unsorted
    #[arg(short, long)]
    collection: Option<String>,
    #[arg(long)]
    favorite: Option<bool>,
    /// Move to the Trash (true) or restore from it (false)
    #[arg(long, alias = "archived", value_name = "BOOL")]
    trashed: Option<bool>,
}

#[derive(Args)]
struct Filters {
    /// Collection id ("unsorted" for none)
    #[arg(short, long)]
    collection: Option<String>,
    /// Require tag (repeatable or comma-separated; all must match)
    #[arg(short, long = "tag", value_delimiter = ',')]
    tags: Vec<String>,
    /// The Trash: left out (false, the default), only it (true), or both (all)
    #[arg(long, alias = "archived", value_enum, value_name = "false|true|all")]
    trashed: Option<Trashed>,
    /// Bookmarks in the Trash too (the same as --trashed all)
    #[arg(long, conflicts_with = "trashed")]
    include_trashed: bool,
    #[arg(long)]
    favorite: Option<bool>,
    #[arg(long = "type", value_enum)]
    kind: Option<Kind>,
}

#[derive(Args)]
struct ListArgs {
    #[command(flatten)]
    filters: Filters,
    #[arg(short = 'n', long, default_value_t = 50)]
    limit: u32,
    /// Cursor from a previous page
    #[arg(long)]
    cursor: Option<String>,
    /// Follow cursors and return every match
    #[arg(long)]
    all: bool,
}

#[derive(Args)]
struct SearchArgs {
    /// Query words
    #[arg(required = true)]
    query: Vec<String>,
    #[command(flatten)]
    filters: Filters,
    #[arg(long)]
    domain: Option<String>,
    #[arg(long, value_enum, default_value_t = Sort::Relevance)]
    sort: Sort,
    #[arg(short = 'n', long, default_value_t = 20)]
    limit: u32,
    #[arg(long, default_value_t = 0)]
    offset: u32,
}

#[derive(Subcommand)]
enum CollectionCmd {
    /// List collections
    Ls,
    /// Create a collection
    Add {
        name: String,
        #[arg(long)]
        parent: Option<String>,
    },
    /// Delete a collection (its bookmarks become unsorted)
    Rm { id: String },
}

#[derive(Clone, Copy, ValueEnum)]
enum Format {
    None,
    Markdown,
    Html,
    Text,
}

#[derive(Clone, Copy, ValueEnum)]
enum RawFormat {
    Markdown,
    Html,
    Text,
}

#[derive(Clone, Copy, ValueEnum)]
enum Kind {
    Article,
    Video,
    Image,
    Audio,
    Document,
    Link,
}

#[derive(Clone, Copy, Debug, PartialEq, ValueEnum)]
enum Trashed {
    #[value(name = "false", alias = "0")]
    No,
    #[value(name = "true", alias = "1")]
    Yes,
    All,
}

#[derive(Clone, Copy, ValueEnum)]
enum Sort {
    Relevance,
    Newest,
    Oldest,
}

fn name<T: ValueEnum>(v: T) -> String {
    v.to_possible_value()
        .expect("no skipped variants")
        .get_name()
        .to_owned()
}

fn filter_query(f: &Filters) -> Vec<(&'static str, String)> {
    let mut q = Vec::new();
    if let Some(c) = &f.collection {
        q.push(("collectionId", c.clone()));
    }
    if !f.tags.is_empty() {
        q.push(("tags", f.tags.join(",")));
    }
    // The API leaves the Trash out unless told.
    let trashed = if f.include_trashed {
        Some(Trashed::All)
    } else {
        f.trashed
    };
    if let Some(t) = trashed {
        q.push(("trashed", name(t)));
    }
    if let Some(v) = f.favorite {
        q.push(("favorite", v.to_string()));
    }
    if let Some(k) = f.kind {
        q.push(("type", name(k)));
    }
    q
}

/// Reads a file path, or stdin for "-".
fn read_input(path: &str) -> Result<Vec<u8>, Error> {
    if path == "-" {
        let mut buf = Vec::new();
        std::io::stdin()
            .read_to_end(&mut buf)
            .map_err(|e| Error::Other(format!("stdin: {e}")))?;
        Ok(buf)
    } else {
        std::fs::read(path).map_err(|e| Error::Other(format!("{path}: {e}")))
    }
}

/// The PATCH body of `lofu update`. Tags added or removed go as `addTags` and
/// `removeTags`, which the server applies atomically: no read before the write.
fn update_body(u: &UpdateArgs) -> Result<Map<String, Value>, Error> {
    let mut body = Map::new();
    if let Some(t) = &u.title {
        body.insert("title".into(), json!(t));
    }
    if let Some(n) = &u.note {
        body.insert(
            "note".into(),
            if n.is_empty() { Value::Null } else { json!(n) },
        );
    }
    if let Some(c) = &u.collection {
        body.insert(
            "collectionId".into(),
            if c == "none" { Value::Null } else { json!(c) },
        );
    }
    if let Some(f) = u.favorite {
        body.insert("favorite".into(), json!(f));
    }
    if let Some(t) = u.trashed {
        body.insert("trashed".into(), json!(t));
    }
    let norm = |t: &String| t.trim().to_lowercase();
    let add: Vec<String> = u
        .add_tags
        .iter()
        .map(norm)
        .filter(|t| !t.is_empty())
        .collect();
    let remove: Vec<String> = u
        .remove_tags
        .iter()
        .map(norm)
        .filter(|t| !t.is_empty())
        .collect();
    match &u.tags {
        // Every tag given: worked out here (the server takes `tags` alone).
        Some(t) => {
            let mut tags: Vec<String> = t.iter().map(norm).filter(|t| !t.is_empty()).collect();
            tags.extend(add);
            tags.retain(|t| !remove.contains(t));
            let mut seen = std::collections::HashSet::new();
            tags.retain(|t| seen.insert(t.clone()));
            body.insert("tags".into(), json!(tags));
        }
        None => {
            if !add.is_empty() {
                body.insert("addTags".into(), json!(add));
            }
            if !remove.is_empty() {
                body.insert("removeTags".into(), json!(remove));
            }
        }
    }
    if body.is_empty() {
        return Err(Error::Usage("nothing to update".into()));
    }
    Ok(body)
}

fn run(cli: Cli, out: &Out) -> Result<(), Error> {
    if let Cmd::Login { url, token } = &cli.cmd {
        let path = config::save(url, token).map_err(|e| Error::Other(e.to_string()))?;
        Client::new(url, token).get("/health", &[])?;
        out.message(&format!("saved to {}", path.display()));
        return Ok(());
    }
    let cfg = config::resolve(cli.server, cli.token).map_err(Error::Usage)?;
    let api = Client::new(&cfg.url, &cfg.token);

    match cli.cmd {
        Cmd::Login { .. } => unreachable!(),
        Cmd::Health => out.value(&api.get("/health", &[])?),
        Cmd::Add(a) => {
            let mut body = Map::new();
            body.insert("url".into(), json!(a.url));
            if !a.tags.is_empty() {
                body.insert("tags".into(), json!(a.tags));
            }
            if let Some(t) = a.title {
                body.insert("title".into(), json!(t));
            }
            if let Some(n) = a.note {
                body.insert("note".into(), json!(n));
            }
            if let Some(c) = a.collection {
                body.insert("collectionId".into(), json!(c));
            }
            if a.favorite {
                body.insert("favorite".into(), json!(true));
            }
            if a.trashed {
                body.insert("trashed".into(), json!(true));
            }
            if let Some(path) = a.html {
                let html = if path == "-" {
                    let mut s = String::new();
                    std::io::stdin()
                        .read_to_string(&mut s)
                        .map_err(|e| Error::Other(e.to_string()))?;
                    s
                } else {
                    std::fs::read_to_string(&path)
                        .map_err(|e| Error::Other(format!("{path}: {e}")))?
                };
                body.insert("html".into(), json!(html));
            }
            out.bookmark(&api.post("/v1/bookmarks", &Value::Object(body))?);
        }
        Cmd::Get { id, content } => {
            let b = api.get(
                &format!("/v1/bookmarks/{id}"),
                &[("content", name(content))],
            )?;
            out.bookmark_detail(&b);
        }
        Cmd::Content { id, format } => {
            let text = api.get_text(
                &format!("/v1/bookmarks/{id}/content"),
                &[("format", name(format))],
            )?;
            out.raw(&text);
        }
        Cmd::Update(u) => {
            let body = update_body(&u)?;
            out.bookmark(&api.patch(&format!("/v1/bookmarks/{}", u.id), &Value::Object(body))?);
        }
        Cmd::Rm { ids } => {
            for id in &ids {
                api.delete(&format!("/v1/bookmarks/{id}"))?;
            }
            out.value_or_message(
                &json!({ "deleted": ids }),
                &format!("deleted {}", ids.len()),
            );
        }
        Cmd::Ls(l) => {
            let mut q = filter_query(&l.filters);
            q.push(("limit", l.limit.to_string()));
            let mut cursor = l.cursor;
            let mut items: Vec<Value> = Vec::new();
            let next = loop {
                let mut page_q = q.clone();
                if let Some(c) = &cursor {
                    page_q.push(("cursor", c.clone()));
                }
                let page = api.get("/v1/bookmarks", &page_q)?;
                if let Some(arr) = page["items"].as_array() {
                    items.extend(arr.iter().cloned());
                }
                cursor = page["nextCursor"].as_str().map(str::to_owned);
                if !l.all || cursor.is_none() {
                    break cursor;
                }
            };
            out.bookmark_list(&items, next.as_deref());
        }
        Cmd::Search(s) => {
            let mut q = filter_query(&s.filters);
            q.push(("q", s.query.join(" ")));
            q.push(("sort", name(s.sort)));
            q.push(("limit", s.limit.to_string()));
            q.push(("offset", s.offset.to_string()));
            if let Some(d) = s.domain {
                q.push(("domain", d));
            }
            out.search(&api.get("/v1/search", &q)?);
        }
        Cmd::Tags => out.tags(&api.get("/v1/tags", &[])?),
        Cmd::Collections(c) => match c {
            CollectionCmd::Ls => out.collections(&api.get("/v1/collections", &[])?),
            CollectionCmd::Add { name, parent } => {
                let v = api.post(
                    "/v1/collections",
                    &json!({ "name": name, "parentId": parent }),
                )?;
                out.value_or_message(&v, &format!("{}  {}", v["id"].as_str().unwrap_or(""), name));
            }
            CollectionCmd::Rm { id } => {
                api.delete(&format!("/v1/collections/{id}"))?;
                out.value_or_message(&json!({ "deleted": [id] }), "deleted");
            }
        },
        Cmd::Highlights { id } => {
            out.highlights(&api.get(&format!("/v1/bookmarks/{id}/highlights"), &[])?)
        }
        Cmd::Import(ImportCmd::Raindrop { file }) => {
            let data = read_input(&file)?;
            out.import_report(&api.post_raw("/v1/import/raindrop", "text/csv", &data)?);
        }
        Cmd::Refetch { id } => {
            out.bookmark(&api.post(&format!("/v1/bookmarks/{id}/refetch"), &json!({}))?)
        }
    }
    Ok(())
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let out = Out::new(cli.json || !std::io::stdout().is_terminal());
    match run(cli, &out) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            out.error(&e);
            ExitCode::from(e.exit_code())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(args: &[&str]) -> Cli {
        Cli::try_parse_from(std::iter::once("lofu").chain(args.iter().copied())).unwrap()
    }

    fn update(args: &[&str]) -> Result<Map<String, Value>, Error> {
        let mut all = vec!["update", "b1"];
        all.extend_from_slice(args);
        match parse(&all).cmd {
            Cmd::Update(u) => update_body(&u),
            _ => unreachable!(),
        }
    }

    fn filters(args: &[&str]) -> Vec<(&'static str, String)> {
        let mut all = vec!["ls"];
        all.extend_from_slice(args);
        match parse(&all).cmd {
            Cmd::Ls(l) => filter_query(&l.filters),
            _ => unreachable!(),
        }
    }

    #[test]
    fn added_and_removed_tags_go_to_the_server_as_they_are() {
        let body = update(&["--add-tag", "Rust, perf", "--remove-tag", "old"]).unwrap();
        assert_eq!(
            Value::Object(body),
            json!({ "addTags": ["rust", "perf"], "removeTags": ["old"] })
        );
    }

    #[test]
    fn every_tag_given_is_sent_alone() {
        let body = update(&["--tags", "a,b", "--add-tag", "c", "--remove-tag", "a"]).unwrap();
        assert_eq!(Value::Object(body), json!({ "tags": ["b", "c"] }));
        let cleared = update(&["--tags", ""]).unwrap();
        assert_eq!(Value::Object(cleared), json!({ "tags": [] }));
    }

    #[test]
    fn the_trash_is_trashed() {
        let body = update(&["--trashed", "true"]).unwrap();
        assert_eq!(Value::Object(body), json!({ "trashed": true }));
        let alias = update(&["--archived", "false"]).unwrap();
        assert_eq!(Value::Object(alias), json!({ "trashed": false }));
        assert!(update(&[]).is_err());
    }

    #[test]
    fn list_filters_name_the_trash() {
        assert!(filters(&[]).iter().all(|(k, _)| *k != "trashed"));
        let q = |args: &[&str]| filters(args).into_iter().find(|(k, _)| *k == "trashed");
        assert_eq!(q(&["--trashed", "true"]), Some(("trashed", "true".into())));
        assert_eq!(q(&["--trashed", "0"]), Some(("trashed", "false".into())));
        assert_eq!(q(&["--trashed", "all"]), Some(("trashed", "all".into())));
        assert_eq!(q(&["--include-trashed"]), Some(("trashed", "all".into())));
        assert!(
            Cli::try_parse_from(["lofu", "ls", "--trashed", "true", "--include-trashed"]).is_err()
        );
    }

    /// skills/lofu/SKILL.md is what agents know of the CLI: every command it
    /// shows has to parse, every flag it names has to exist, and its exit
    /// codes have to be the ones `Error::exit_code` returns.
    const SKILL: &str = include_str!("../../../skills/lofu/SKILL.md");

    fn skill_commands() -> Vec<String> {
        let mut cmds = Vec::new();
        let mut in_sh = false;
        for line in SKILL.lines() {
            if line.starts_with("```") {
                in_sh = line == "```sh";
                continue;
            }
            if in_sh {
                let code = line.split(" #").next().unwrap();
                if let Some(i) = code.find("lofu ") {
                    cmds.push(code[i..].trim().to_string());
                }
            }
        }
        for span in SKILL.split('`').skip(1).step_by(2) {
            // A bare `lofu content` in prose names the command, not a call.
            if span.starts_with("lofu ") && span.split(' ').count() > 2 {
                cmds.push(span.to_string());
            }
        }
        cmds
    }

    /// Splits a command line the way a shell would for these simple lines.
    fn words(cmd: &str) -> Vec<String> {
        let cmd = cmd
            .replace("[<id>...]", "b2")
            .replace("[--parent <id>]", "--parent b1")
            .replace("<id>", "b1")
            .replace("<url>", "https://example.com")
            .replace("<server>", "http://127.0.0.1:8787")
            .replace("<token>", "lofu_x");
        let (mut out, mut cur, mut quoted) = (Vec::new(), String::new(), false);
        for c in cmd.chars() {
            match c {
                '"' => quoted = !quoted,
                ' ' if !quoted => {
                    if !cur.is_empty() {
                        out.push(std::mem::take(&mut cur));
                    }
                }
                _ => cur.push(c),
            }
        }
        if !cur.is_empty() {
            out.push(cur);
        }
        out
    }

    #[test]
    fn every_command_in_the_skill_parses() {
        let cmds = skill_commands();
        assert!(cmds.len() > 15, "found only {cmds:?}");
        for cmd in cmds {
            if let Err(e) = Cli::try_parse_from(words(&cmd)) {
                panic!("SKILL.md shows `{cmd}`, which the CLI rejects:\n{e}");
            }
        }
    }

    #[test]
    fn every_flag_the_skill_names_exists() {
        use clap::CommandFactory;
        fn flags(cmd: &clap::Command, out: &mut std::collections::HashSet<String>) {
            for a in cmd.get_arguments() {
                if let Some(l) = a.get_long() {
                    out.insert(l.to_string());
                }
                for l in a.get_all_aliases().unwrap_or_default() {
                    out.insert(l.to_string());
                }
            }
            for s in cmd.get_subcommands() {
                flags(s, out);
            }
        }
        let mut known = std::collections::HashSet::new();
        flags(&Cli::command(), &mut known);
        let named: Vec<&str> = SKILL
            .split(|c: char| c.is_whitespace() || "`(),;".contains(c))
            .filter_map(|w| w.strip_prefix("--"))
            .filter(|w| w.starts_with(|c: char| c.is_ascii_alphabetic()))
            .collect();
        let unknown: Vec<_> = named.iter().filter(|f| !known.contains(**f)).collect();
        assert!(
            unknown.is_empty(),
            "SKILL.md names flags the CLI lacks: {unknown:?}"
        );
    }

    #[test]
    fn the_skill_shows_every_command() {
        use clap::CommandFactory;
        let missing: Vec<String> = Cli::command()
            .get_subcommands()
            .map(|c| format!("lofu {}", c.get_name()))
            .filter(|c| !SKILL.contains(c.as_str()))
            .collect();
        assert!(
            missing.is_empty(),
            "skills/lofu/SKILL.md never shows {missing:?}: agents only know the commands it shows"
        );
    }

    #[test]
    fn the_skill_states_the_exit_codes() {
        let api = |status| Error::Api {
            status,
            message: String::new(),
            body: Value::Null,
        };
        for (e, says) in [
            (Error::Other(String::new()), "other"),
            (Error::Usage(String::new()), "usage"),
            (api(404), "not found"),
            (api(401), "unauthorized"),
            (Error::Network(String::new()), "server unreachable"),
            (api(409), "invalid request or conflict"),
            (api(422), "invalid request or conflict"),
        ] {
            let line = format!("`{}` {says}", e.exit_code());
            assert!(SKILL.contains(&line), "SKILL.md should say {line}");
        }
    }
}
