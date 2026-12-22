//! TL1: `files.locate`, which file a reference printed in a terminal names, and
//! the read of a file outside every project (`files.read`'s `computer` root).
//!
//! The app sends guesses (it can't stat a path of another computer, resolve a
//! link or `~`, or know a shell's folder); the first that exists here wins. It
//! is then named by the root the app browses it under: the innermost task
//! workspace or project folder that holds it, else the computer itself, whose
//! ids are relative to `/`. Locating opens and reads nothing.

use crate::files;
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::{
    ffi::{OsStr, OsString},
    os::unix::ffi::{OsStrExt, OsStringExt},
    path::{Path, PathBuf},
};

/// `hello`'s capability for `files.locate` and the `computer` root.
pub const CAPABILITY: &str = "files_locate_v1";
/// The most guesses one request holds, and one guess's bytes.
pub const CANDIDATES_LIMIT: usize = 16;
const PATH_LIMIT: usize = 4096;

/// A folder files are browsed under, and its `root` as requests name it.
pub struct Place {
    pub root: Value,
    pub folder: PathBuf,
}

/// What a `files.locate` request asks, resolved from the database by the server.
pub struct Query {
    /// Raw paths: absolute, under `~/`, or relative to one of `bases`.
    pub candidates: Vec<Vec<u8>>,
    /// Programs whose working folders a relative guess is tried in first. One
    /// that ended meanwhile gives none (or, its id reused, one wrong guess).
    pub programs: Vec<u32>,
    /// Then the folders it is tried in, in order.
    pub bases: Vec<PathBuf>,
    /// Every task workspace and project; of two with one folder the first wins.
    pub places: Vec<Place>,
    pub home: Option<PathBuf>,
}

/// The runtime account's home folder, which `~/` stands for.
pub fn home() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .filter(|home| !home.is_empty())
        .map(PathBuf::from)
}

/// The request's `candidates`: 1 to 16 paths in standard base64.
pub fn decode(candidates: &[String]) -> Result<Vec<Vec<u8>>> {
    if candidates.is_empty() || candidates.len() > CANDIDATES_LIMIT {
        bail!("candidates must hold 1 to {CANDIDATES_LIMIT} paths");
    }
    candidates
        .iter()
        .map(|text| {
            let raw = STANDARD
                .decode(text)
                .ok()
                .context("A candidate must be standard base64")?;
            if raw.is_empty() || raw.len() > PATH_LIMIT || raw.contains(&0) {
                bail!("A candidate must be a path of 1 to {PATH_LIMIT} bytes");
            }
            Ok(raw)
        })
        .collect()
}

/// The paths a guess may name, in the order they are tried.
fn spellings(raw: &[u8], bases: &[PathBuf], home: Option<&Path>) -> Vec<PathBuf> {
    if let Some(rest) = raw.strip_prefix(b"~/") {
        // Leading slashes would make `join` start over from the root.
        let start = rest.iter().take_while(|b| **b == b'/').count();
        let rest = OsStr::from_bytes(&rest[start..]);
        return home.map(|home| home.join(rest)).into_iter().collect();
    }
    let path = Path::new(OsStr::from_bytes(raw));
    if path.is_absolute() {
        return vec![path.to_path_buf()];
    }
    bases.iter().map(|base| base.join(path)).collect()
}

/// `files.locate`: `{found: {candidate, root, id, kind, path}}` for the first
/// guess that exists, or `{found: null}`. `path` is absolute with no link left
/// in it, for display; `id` is `""` for a root's own folder.
///
/// Runs in a job, never on the control loop: any path may be on a dead mount.
pub fn locate(query: Query) -> Result<Value> {
    let relative = |raw: &Vec<u8>| !raw.starts_with(b"/") && !raw.starts_with(b"~/");
    let mut bases = query.bases;
    if query.candidates.iter().any(relative) {
        let running = query.programs.into_iter();
        let folders: Vec<_> = running.filter_map(crate::workspace_holders::cwd).collect();
        bases.splice(0..0, folders);
    }
    let found = query
        .candidates
        .iter()
        .enumerate()
        .find_map(|(index, raw)| {
            spellings(raw, &bases, query.home.as_deref())
                .into_iter()
                .find_map(|path| path.canonicalize().ok())
                .map(|path| (index, path))
        });
    let Some((index, path)) = found else {
        return Ok(json!({ "found": null, "observed_at": crate::protocol::now() }));
    };
    let mut holder: Option<(Value, PathBuf)> = None;
    for place in query.places {
        // A workspace that was freed, or a project folder that is gone, holds nothing.
        let Ok(folder) = place.folder.canonicalize() else {
            continue;
        };
        let deeper = holder
            .as_ref()
            .is_none_or(|(_, best)| folder.components().count() > best.components().count());
        if deeper && path.starts_with(&folder) {
            holder = Some((place.root, folder));
        }
    }
    let (root, folder) = holder.unwrap_or_else(|| (json!("computer"), PathBuf::from("/")));
    let relative = path.strip_prefix(&folder)?.as_os_str().as_bytes();
    let id = STANDARD.encode(relative);
    if !relative.is_empty() {
        // The same rules a read applies: nothing named `.git`, in any root.
        files::decode_id(&id)?;
    }
    let kind = path.metadata().map(|m| {
        if m.is_file() {
            "file"
        } else if m.is_dir() {
            "dir"
        } else {
            "other"
        }
    })?;
    Ok(json!({
        "found": {
            "candidate": index,
            "root": root,
            "id": id,
            "kind": kind,
            "path": path.to_string_lossy(),
        },
        "observed_at": crate::protocol::now(),
    }))
}

/// `files.read` of the `computer` root: `id` is relative to `/`. The rules are
/// a project file's: no link followed in any component, only a regular file
/// opened, the same size limits, nothing named `.git`.
pub fn read(id: &str, highlight: bool) -> Result<Value> {
    let raw = files::decode_id(id)?;
    let mut reply = files::read_at(Path::new("/"), id, &raw)?;
    if highlight {
        files::add_highlights(&mut reply, &raw);
    }
    // Shown as what it is, not as a path relative to a project.
    let mut path = OsString::from("/");
    path.push(OsString::from_vec(raw));
    reply["path"] = json!(path.to_string_lossy());
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn scratch() -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        (dir, root)
    }
    fn put(path: &Path) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, "x\n").unwrap();
    }
    fn ask(root: &Path, candidates: &[&str], bases: &[&str]) -> Result<Value> {
        let place = |kind: &str, folder: &str| Place {
            root: json!({ kind: folder }),
            folder: root.join(folder),
        };
        locate(Query {
            candidates: candidates.iter().map(|c| c.as_bytes().to_vec()).collect(),
            programs: Vec::new(),
            bases: bases.iter().map(|b| root.join(b)).collect(),
            places: vec![
                place("session", "repo/nested/work"),
                place("project", "repo"),
                place("session", "gone"),
            ],
            home: Some(root.join("home")),
        })
        .map(|mut reply| reply["found"].take())
    }
    fn id(path: &str) -> String {
        STANDARD.encode(path)
    }

    #[test]
    fn the_first_guess_that_exists_is_named_by_its_innermost_root() {
        let (_keep, root) = scratch();
        put(&root.join("repo/src/a.rs"));
        put(&root.join("repo/nested/work/src/b.rs"));
        let absolute = root.join("repo/nested/work/src/b.rs");
        let found = ask(&root, &["/no/such", absolute.to_str().unwrap()], &[]).unwrap();
        assert_eq!(found["candidate"], 1);
        assert_eq!(found["root"], json!({ "session": "repo/nested/work" }));
        assert_eq!(found["id"], id("src/b.rs"));
        assert_eq!(found["kind"], "file");
        assert_eq!(found["path"], absolute.to_str().unwrap());
        // Relative guesses try each base in turn, dots resolved.
        let found = ask(&root, &["./src/../src/a.rs"], &["repo/nested/work", "repo"]).unwrap();
        assert_eq!(found["root"], json!({ "project": "repo" }));
        assert_eq!(found["id"], id("src/a.rs"));
        // A guess that exists anywhere comes before a later guess.
        let found = ask(
            &root,
            &["src/a.rs", "src/b.rs"],
            &["repo/nested/work", "repo"],
        )
        .unwrap();
        assert_eq!(found["candidate"], 0);
        assert!(ask(&root, &["src/none.rs"], &["repo"]).unwrap().is_null());
    }

    #[test]
    fn home_links_folders_and_the_computer_root() {
        let (_keep, root) = scratch();
        put(&root.join("home/.claude/plans/p.md"));
        put(&root.join("repo/src/a.rs"));
        std::os::unix::fs::symlink(root.join("repo"), root.join("home/link")).unwrap();
        let from_root = |path: &str| {
            let whole = root.join(path);
            id(whole.strip_prefix("/").unwrap().to_str().unwrap())
        };
        for spelled in ["~/.claude/plans/p.md", "~//.claude/plans/p.md"] {
            let found = ask(&root, &[spelled], &[]).unwrap();
            assert_eq!(found["root"], "computer");
            assert_eq!(found["id"], from_root("home/.claude/plans/p.md"));
        }
        // A link is resolved: the file is the project's, by its own path.
        let found = ask(&root, &["~/link/src/a.rs"], &[]).unwrap();
        assert_eq!(found["root"], json!({ "project": "repo" }));
        assert_eq!(found["id"], id("src/a.rs"));
        let found = ask(&root, &["~/link"], &[]).unwrap();
        assert_eq!((&found["id"], &found["kind"]), (&json!(""), &json!("dir")));
        let found = ask(&root, &["src"], &["repo"]).unwrap();
        assert_eq!(found["kind"], "dir");
    }

    #[test]
    fn gits_own_files_are_refused_in_every_root() {
        let (_keep, root) = scratch();
        put(&root.join("repo/.git/config"));
        put(&root.join("home/other/.git/config"));
        for spelled in [".git/config", "~/other/.git/config"] {
            let error = ask(&root, &[spelled], &["repo"]).unwrap_err();
            assert_eq!(error.to_string(), "Files inside .git are not shown");
        }
    }

    #[test]
    fn a_folder_whose_name_only_begins_alike_is_another() {
        let (_keep, root) = scratch();
        fs::create_dir_all(root.join("repo")).unwrap();
        put(&root.join("repo-old/a.rs"));
        let path = root.join("repo-old/a.rs");
        let found = ask(&root, &[path.to_str().unwrap()], &[]).unwrap();
        assert_eq!(found["root"], "computer");
    }

    #[test]
    fn candidates_are_bounded() {
        assert!(decode(&[]).is_err());
        assert!(decode(&vec![id("a"); CANDIDATES_LIMIT + 1]).is_err());
        assert!(decode(&["not base64!".into()]).is_err());
        assert!(decode(&[id("")]).is_err());
        assert!(decode(&[id("a\0b")]).is_err());
        assert!(decode(&[id(&"a".repeat(PATH_LIMIT + 1))]).is_err());
        assert_eq!(decode(&[id("a b")]).unwrap(), vec![b"a b".to_vec()]);
    }

    #[test]
    fn a_computer_read_follows_no_link_and_opens_only_files() {
        let (_keep, root) = scratch();
        put(&root.join("notes.md"));
        std::os::unix::fs::symlink(root.join("notes.md"), root.join("link.md")).unwrap();
        fs::create_dir(root.join("real")).unwrap();
        put(&root.join("real/in.md"));
        std::os::unix::fs::symlink(root.join("real"), root.join("way")).unwrap();
        let at = |name: &str| {
            let whole = root.join(name);
            read(
                &id(whole.strip_prefix("/").unwrap().to_str().unwrap()),
                true,
            )
        };
        let reply = at("notes.md").unwrap();
        assert_eq!(reply["kind"], "text");
        assert_eq!(reply["content"], "x\n");
        assert_eq!(reply["path"], root.join("notes.md").to_str().unwrap());
        assert_eq!(at("link.md").unwrap()["kind"], "symlink");
        assert_eq!(at("real").unwrap()["kind"], "dir");
        assert!(at("way/in.md").is_err());
        let gone = at("none.md").unwrap_err();
        assert_eq!(gone.to_string(), "File not found; refresh the list");
        assert_eq!(read(&id("dev/null"), false).unwrap()["kind"], "other");
    }
}
