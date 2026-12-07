//! The login between launches. iOS keeps the token in the Keychain; macOS in a file in the
//! app's data folder, as the nsh app did, since an unsigned build would ask for the Keychain's
//! password after every rebuild. Blocking: call from a task, never the UI thread.

use serde::{Deserialize, Serialize};

use crate::api::Login;
use crate::net::{read_file, remove_file, write_file};

const LOGIN: &str = "login.json";
#[cfg(target_os = "ios")]
const SERVICE: &str = "app.lofu.reader.token";

#[derive(Serialize, Deserialize)]
struct Saved {
    server: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    token: String,
}

/// A login handed over in the environment (`LOFU_SERVER`, `LOFU_TOKEN`) wins: for tests and
/// scripted runs.
fn from_env() -> Option<Login> {
    let server = std::env::var("LOFU_SERVER").ok().filter(|s| !s.is_empty())?;
    let token = std::env::var("LOFU_TOKEN").ok().filter(|s| !s.is_empty())?;
    Some(Login::new(&server, &token))
}

pub fn read_login() -> Option<Login> {
    if let Some(l) = from_env() {
        return Some(l);
    }
    let saved: Saved = serde_json::from_slice(&read_file(LOGIN)?).ok()?;
    #[cfg(target_os = "ios")]
    let token = rune::credentials::Credentials::system()
        .read(SERVICE)
        .ok()
        .flatten()
        .map(|c| String::from_utf8_lossy(c.secret()).into_owned())
        .unwrap_or(saved.token);
    #[cfg(not(target_os = "ios"))]
    let token = saved.token;
    (!saved.server.is_empty() && !token.is_empty()).then(|| Login::new(&saved.server, &token))
}

pub fn write_login(login: &Login) {
    let login = login.clone();
    let _ = rune::task::spawn("lofu login", move || {
        #[cfg(target_os = "ios")]
        let token = match rune::credentials::Credentials::system().write(SERVICE, &login.server, login.token.as_bytes()) {
            Ok(()) => String::new(),
            Err(_) => login.token.clone(),
        };
        #[cfg(not(target_os = "ios"))]
        let token = login.token.clone();
        if let Ok(bytes) = serde_json::to_vec(&Saved { server: login.server.clone(), token }) {
            write_file(LOGIN, bytes);
        }
    });
}

pub fn forget_login() {
    let _ = rune::task::spawn("lofu sign out", || {
        #[cfg(target_os = "ios")]
        let _ = rune::credentials::Credentials::system().delete(SERVICE);
        remove_file(LOGIN);
    });
}
