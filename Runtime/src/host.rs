//! SH5: one bounded directory listing on the computer owning the path.
//! No Git subprocess or recursive walk; the browser never enters Git metadata.
use anyhow::{bail, Context, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    ffi::OsStr,
    fs,
    os::unix::ffi::OsStrExt,
    path::{Component, PathBuf},
    time::{Duration, Instant},
};

const LIMIT: usize = 2_000;
const BUDGET: Duration = Duration::from_secs(5);
const REPLY_BYTES: usize = 1_048_576;

pub fn folders(params: &Value) -> Result<Value> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Params {
        path: Option<String>,
        #[serde(default)]
        hidden: bool,
    }
    let params: Params = serde_json::from_value(params.clone())?;
    let path = PathBuf::from(
        params
            .path
            .or_else(|| std::env::var("HOME").ok())
            .context("This computer has no home folder")?,
    );
    if !path.is_absolute() || path.as_os_str().as_bytes().contains(&0) {
        bail!("Choose an absolute folder path on this computer");
    }
    let started = Instant::now();
    crate::inspection::check_cancelled()?;
    let canonical = fs::canonicalize(&path).context("This folder cannot be opened")?;
    if canonical
        .components()
        .any(|part| matches!(part, Component::Normal(name) if name == OsStr::new(".git")))
    {
        bail!("Choose a project folder outside .git");
    }
    let mut folders: Vec<(Vec<u8>, Value)> = Vec::new();
    let mut truncated = false;
    let mut bytes = path.as_os_str().len() + 1024;
    for entry in fs::read_dir(&path).context("This folder cannot be listed")? {
        crate::inspection::check_cancelled()?;
        if started.elapsed() >= BUDGET {
            truncated = true;
            break;
        }
        let entry = entry.context("A folder entry could not be read")?;
        let name = entry.file_name();
        let raw = name.as_bytes();
        if raw == b".git" || (!params.hidden && raw.starts_with(b".")) {
            continue;
        }
        let file_type = entry.file_type()?;
        if !file_type.is_dir() && !file_type.is_symlink() {
            continue;
        }
        let child = entry.path();
        if !child.is_dir() {
            continue;
        }
        let Some(name) = name.to_str() else {
            bail!("A folder name is not valid UTF-8; open this location in Terminal");
        };
        let Some(child_text) = child.to_str() else {
            bail!("This folder path is not valid UTF-8; open this location in Terminal");
        };
        // The wire budget also bounds escaped JSON and extremely long paths.
        let value = json!({"name":name,"path":child_text,
            "git_repository":child.join(".git").is_file() || child.join(".git").is_dir(),
            "symlink":file_type.is_symlink(), "readable":fs::read_dir(&child).is_ok()});
        bytes += serde_json::to_vec(&value)?.len();
        if folders.len() == LIMIT || bytes > REPLY_BYTES {
            truncated = true;
            break;
        }
        folders.push((raw.to_vec(), value));
    }
    folders.sort_by(|a, b| a.0.cmp(&b.0));
    Ok(
        json!({"path":path,"git_repository":path.join(".git").is_file() || path.join(".git").is_dir(),"folders":folders.into_iter().map(|(_,value)|value).collect::<Vec<_>>(),"truncated":truncated}),
    )
}
