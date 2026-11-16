//! PL4: after one yes for a project, Claude Code and Codex start in Noon's own
//! workspaces of that project without asking whether to trust the folder. The
//! choice is kept per project in this runtime's data (`agent_trust:<project>`,
//! `trusted` or `ask`); none is the question not answered yet.
//!
//! - Codex: one launch option, `-c projects={"<workspace>"={trust_level="trusted"}}`
//!   (checked on Codex 0.169.0: the dotted form is ignored; this one is honoured and
//!   nothing is written to the user's `config.toml`).
//! - Claude Code: no option exists (2.1.325's own messages say to "set
//!   projects[<folder>].hasTrustDialogAccepted to true" in its `.claude.json`), so
//!   that one key is set for the workspace before the agent starts: a text edit of
//!   the file that changes nothing else, written whole in one step, read back; never
//!   a new file, never on a parse error or when the file changed underneath, and
//!   only for a folder Noon created. The entry is removed when the workspace is
//!   cleaned up. Any failure leaves the agent's own question on screen.
//!
//! Neither covers Codex's one-time "Hooks need review" or any permission prompt.
use anyhow::{bail, Context, Result};
use rusqlite::{params, OptionalExtension};
use serde_json::Value;
use std::io::Write;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

pub const CAPABILITY: &str = "agent_trust_v1";

fn key(project: &str) -> String {
    format!("agent_trust:{project}")
}

/// The project's choice: `Some(true)` trusted, `Some(false)` keep asking, `None`
/// not asked yet.
pub fn load(db: &rusqlite::Connection, project: &str) -> Result<Option<bool>> {
    let value: Option<String> = db
        .query_row(
            "SELECT value FROM metadata WHERE key=?1",
            [key(project)],
            |r| r.get(0),
        )
        .optional()?;
    Ok(value.map(|v| v == "trusted"))
}

pub fn save(db: &rusqlite::Connection, project: &str, trusted: bool) -> Result<()> {
    db.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![key(project), if trusted { "trusted" } else { "ask" }],
    )?;
    Ok(())
}

/// Codex's launch option trusting `workspace` for this run.
pub fn codex_args(workspace: &Path) -> Vec<String> {
    let path = toml::Value::String(workspace.to_string_lossy().into_owned()).to_string();
    vec![
        "-c".into(),
        format!("projects={{{path}={{trust_level=\"trusted\"}}}}"),
    ]
}

/// Claude Code's settings file, as the agent will read it: `$CLAUDE_CONFIG_DIR/.claude.json`
/// or `~/.claude.json`, from the environment the agent gets.
pub fn claude_config(environment: &[(String, String)]) -> Option<PathBuf> {
    // The login shell's value, else the runtime's own (which the agent inherits).
    let get = |name: &str| {
        environment
            .iter()
            .rev()
            .find(|(k, _)| k == name)
            .map(|(_, v)| v.clone())
            .or_else(|| std::env::var(name).ok())
    };
    match get("CLAUDE_CONFIG_DIR").filter(|d| d.starts_with('/')) {
        Some(dir) => Some(Path::new(&dir).join(".claude.json")),
        None => get("HOME")
            .filter(|h| h.starts_with('/'))
            .map(|h| Path::new(&h).join(".claude.json")),
    }
}

/// The names Claude Code may look the folder up by: as given and resolved.
fn names(workspace: &Path) -> Vec<String> {
    let mut names = vec![workspace.to_string_lossy().into_owned()];
    if let Ok(resolved) = workspace.canonicalize() {
        let resolved = resolved.to_string_lossy().into_owned();
        if !names.contains(&resolved) {
            names.push(resolved);
        }
    }
    names
}

// MARK: A minimal JSON span reader, so an edit changes only the bytes it means to.

struct Member {
    key: String,
    /// From the key's opening quote to the value's end.
    start: usize,
    value_start: usize,
    value_end: usize,
}

fn skip_space(text: &[u8], mut i: usize) -> usize {
    while i < text.len() && matches!(text[i], b' ' | b'\t' | b'\n' | b'\r') {
        i += 1;
    }
    i
}

fn string_end(text: &[u8], start: usize) -> Result<usize> {
    let mut i = start + 1;
    while i < text.len() {
        match text[i] {
            b'\\' => i += 2,
            b'"' => return Ok(i + 1),
            _ => i += 1,
        }
    }
    bail!("unterminated string")
}

fn value_end(text: &[u8], start: usize) -> Result<usize> {
    match text.get(start) {
        Some(b'"') => string_end(text, start),
        Some(b'{') | Some(b'[') => {
            let mut depth = 0usize;
            let mut i = start;
            while i < text.len() {
                match text[i] {
                    b'"' => {
                        i = string_end(text, i)?;
                        continue;
                    }
                    b'{' | b'[' => depth += 1,
                    b'}' | b']' => {
                        depth -= 1;
                        if depth == 0 {
                            return Ok(i + 1);
                        }
                    }
                    _ => {}
                }
                i += 1;
            }
            bail!("unterminated value")
        }
        Some(_) => {
            let mut i = start;
            while i < text.len()
                && !matches!(text[i], b',' | b'}' | b']' | b' ' | b'\t' | b'\n' | b'\r')
            {
                i += 1;
            }
            Ok(i)
        }
        None => bail!("missing value"),
    }
}

/// The members of the object whose `{` is at `open`, and the index of its `}`.
fn members(text: &[u8], open: usize) -> Result<(Vec<Member>, usize)> {
    let mut list = Vec::new();
    let mut i = skip_space(text, open + 1);
    if text.get(i) == Some(&b'}') {
        return Ok((list, i));
    }
    loop {
        if text.get(i) != Some(&b'"') {
            bail!("expected a key");
        }
        let key_end = string_end(text, i)?;
        let key: String = serde_json::from_slice(&text[i..key_end])?;
        let colon = skip_space(text, key_end);
        if text.get(colon) != Some(&b':') {
            bail!("expected ':'");
        }
        let value_start = skip_space(text, colon + 1);
        let end = value_end(text, value_start)?;
        list.push(Member {
            key,
            start: i,
            value_start,
            value_end: end,
        });
        i = skip_space(text, end);
        match text.get(i) {
            Some(b',') => i = skip_space(text, i + 1),
            Some(b'}') => return Ok((list, i)),
            _ => bail!("expected ',' or '}}'"),
        }
    }
}

/// Inserts `member` (`"key":value`) first in the object opening at `open`.
fn insert_first(
    text: &[u8],
    open: usize,
    member: &str,
    edits: &mut Vec<(usize, usize, String)>,
) -> Result<()> {
    let (list, _) = members(text, open)?;
    let comma = if list.is_empty() { "" } else { "," };
    edits.push((open + 1, open + 1, format!("{member}{comma}")));
    Ok(())
}

/// The file's text with the workspace trusted (None: already so).
fn trusted_text(text: &str, workspace_names: &[String]) -> Result<Option<String>> {
    let bytes = text.as_bytes();
    let open = skip_space(bytes, 0);
    if bytes.get(open) != Some(&b'{') {
        bail!("not an object");
    }
    let (top, _) = members(bytes, open)?;
    let mut edits: Vec<(usize, usize, String)> = Vec::new();
    let entry = |name: &str| {
        format!(
            "{}:{{\"hasTrustDialogAccepted\":true}}",
            serde_json::to_string(name).unwrap()
        )
    };
    match top.iter().find(|m| m.key == "projects") {
        None => {
            let entries: Vec<String> = workspace_names.iter().map(|n| entry(n)).collect();
            insert_first(
                bytes,
                open,
                &format!("\"projects\":{{{}}}", entries.join(",")),
                &mut edits,
            )?;
        }
        Some(projects) => {
            if bytes.get(projects.value_start) != Some(&b'{') {
                bail!("projects isn't an object");
            }
            let (folders, _) = members(bytes, projects.value_start)?;
            // The names not there yet, inserted together (one edit at one place).
            let missing: Vec<String> = workspace_names
                .iter()
                .filter(|name| !folders.iter().any(|m| &m.key == *name))
                .map(|name| entry(name))
                .collect();
            if !missing.is_empty() {
                insert_first(bytes, projects.value_start, &missing.join(","), &mut edits)?;
            }
            for name in workspace_names {
                match folders.iter().find(|m| &m.key == name) {
                    None => {}
                    Some(folder) if bytes.get(folder.value_start) == Some(&b'{') => {
                        let (fields, _) = members(bytes, folder.value_start)?;
                        match fields.iter().find(|f| f.key == "hasTrustDialogAccepted") {
                            Some(f) if &bytes[f.value_start..f.value_end] == b"true" => {}
                            Some(f) => edits.push((f.value_start, f.value_end, "true".into())),
                            None => insert_first(
                                bytes,
                                folder.value_start,
                                "\"hasTrustDialogAccepted\":true",
                                &mut edits,
                            )?,
                        }
                    }
                    Some(_) => bail!("a folder's entry isn't an object"),
                }
            }
        }
    }
    if edits.is_empty() {
        return Ok(None);
    }
    Ok(Some(apply(text, edits)))
}

/// The file's text without the workspace's entries (None: none there).
fn forgotten_text(text: &str, workspace_names: &[String]) -> Result<Option<String>> {
    let bytes = text.as_bytes();
    let open = skip_space(bytes, 0);
    if bytes.get(open) != Some(&b'{') {
        bail!("not an object");
    }
    let (top, _) = members(bytes, open)?;
    let Some(projects) = top.iter().find(|m| m.key == "projects") else {
        return Ok(None);
    };
    if bytes.get(projects.value_start) != Some(&b'{') {
        return Ok(None);
    }
    let (folders, _) = members(bytes, projects.value_start)?;
    let mut edits = Vec::new();
    for (index, folder) in folders.iter().enumerate() {
        if !workspace_names.contains(&folder.key) {
            continue;
        }
        // The member and the comma after it, or (the last) the comma before it.
        let (start, end) = if folders.get(index + 1).is_some() {
            // Up to and with the comma after it, so what followed keeps its spacing.
            (folder.start, skip_space(bytes, folder.value_end) + 1)
        } else if index > 0 {
            (folders[index - 1].value_end, folder.value_end)
        } else {
            (folder.start, folder.value_end)
        };
        edits.push((start, end, String::new()));
    }
    // Two adjacent removals can't overlap only when not both "the last": remove
    // one at a time when several are named (rare: the path and its resolved form).
    if edits.is_empty() {
        return Ok(None);
    }
    if edits.len() > 1 {
        let first = apply(text, vec![edits.pop().unwrap()]);
        return Ok(Some(
            forgotten_text(&first, workspace_names)?.unwrap_or(first),
        ));
    }
    Ok(Some(apply(text, edits)))
}

fn apply(text: &str, mut edits: Vec<(usize, usize, String)>) -> String {
    edits.sort_by(|a, b| b.0.cmp(&a.0));
    let mut out = text.to_owned();
    for (start, end, replacement) in edits {
        out.replace_range(start..end, &replacement);
    }
    out
}

/// What the file holds as JSON, with the workspace's entries set or removed: the
/// edited text must parse to exactly this (nothing else changed).
fn expected(original: &Value, workspace_names: &[String], trust: bool) -> Value {
    let mut value = original.clone();
    let object = value.as_object_mut().unwrap();
    if trust {
        let projects = object
            .entry("projects")
            .or_insert_with(|| Value::Object(Default::default()));
        if let Some(projects) = projects.as_object_mut() {
            for name in workspace_names {
                let folder = projects
                    .entry(name.clone())
                    .or_insert_with(|| Value::Object(Default::default()));
                if let Some(folder) = folder.as_object_mut() {
                    folder.insert("hasTrustDialogAccepted".into(), Value::Bool(true));
                }
            }
        }
    } else if let Some(projects) = object.get_mut("projects").and_then(Value::as_object_mut) {
        for name in workspace_names {
            projects.remove(name);
        }
    }
    value
}

/// Edits Claude Code's settings file for `workspace`: trust it (`trust`) or forget
/// it. Never creates the file; leaves it untouched on any doubt. True when it changed.
pub fn claude_edit(config: &Path, workspace: &Path, trust: bool) -> Result<bool> {
    let before = std::fs::symlink_metadata(config).context("no Claude Code settings file")?;
    if !before.file_type().is_file() {
        bail!("Claude Code's settings file isn't a plain file");
    }
    let text = std::fs::read_to_string(config)?;
    let original: Value =
        serde_json::from_str(&text).context("Claude Code's settings file isn't valid JSON")?;
    if !original.is_object() {
        bail!("Claude Code's settings file isn't an object");
    }
    let workspace_names = names(workspace);
    let edited = if trust {
        trusted_text(&text, &workspace_names)?
    } else {
        forgotten_text(&text, &workspace_names)?
    };
    let Some(edited) = edited else {
        return Ok(false);
    };
    let parsed: Value = serde_json::from_str(&edited).context("the edit wouldn't be valid JSON")?;
    if parsed != expected(&original, &workspace_names, trust) {
        bail!("the edit would change more than the workspace's entry");
    }
    // Written whole beside it, then moved over it in one step, unless the file
    // changed meanwhile (Claude Code rewrites it as it runs).
    let directory = config.parent().context("no folder")?;
    let mut temporary = tempfile::NamedTempFile::new_in(directory)?;
    temporary.write_all(edited.as_bytes())?;
    temporary.as_file().sync_all()?;
    std::fs::set_permissions(
        temporary.path(),
        std::fs::Permissions::from_mode(before.permissions().mode() & 0o7777),
    )?;
    let now = std::fs::symlink_metadata(config)?;
    let same = |a: &std::fs::Metadata, b: &std::fs::Metadata| {
        (a.ino(), a.size(), a.mtime(), a.mtime_nsec())
            == (b.ino(), b.size(), b.mtime(), b.mtime_nsec())
    };
    if !same(&before, &now) || std::fs::read_to_string(config)? != text {
        bail!("Claude Code's settings file changed meanwhile; left as it is");
    }
    temporary.persist(config).map_err(|e| e.error)?;
    let read_back: Value = serde_json::from_str(&std::fs::read_to_string(config)?)?;
    if read_back != parsed {
        bail!("Claude Code's settings file changed as it was written");
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NAMES: &[&str] = &["/data/workspaces/t1"];
    fn names() -> Vec<String> {
        NAMES.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn trust_changes_only_its_key_and_keeps_the_rest_byte_for_byte() {
        let original = "{\n  \"numStartups\": 3,\n  \"projects\": {\n    \"/elsewhere\": {\"allowedTools\": [], \"x\": \"}{\\\"\"}\n  },\n  \"z\": [1, {\"a\": \"b\"}]\n}\n";
        let edited = trusted_text(original, &names()).unwrap().unwrap();
        assert_eq!(
            edited,
            original.replacen(
                "\"projects\": {",
                "\"projects\": {\"/data/workspaces/t1\":{\"hasTrustDialogAccepted\":true},",
                1
            )
        );
        // (Inserted right after the brace: every other byte, whitespace included, is kept.)
        let value: Value = serde_json::from_str(&edited).unwrap();
        assert_eq!(
            value,
            expected(&serde_json::from_str(original).unwrap(), &names(), true)
        );
        // Again: nothing to do.
        assert!(trusted_text(&edited, &names()).unwrap().is_none());
        // Forgotten: back to the original bytes.
        assert_eq!(
            forgotten_text(&edited, &names()).unwrap().unwrap(),
            original
        );
    }

    #[test]
    fn an_existing_entry_or_no_projects_at_all() {
        let with = r#"{"projects":{"/data/workspaces/t1":{"hasTrustDialogAccepted":false,"allowedTools":["x"]}}}"#;
        assert_eq!(
            trusted_text(with, &names()).unwrap().unwrap(),
            with.replace("false", "true")
        );
        let without_flag = r#"{"projects":{"/data/workspaces/t1":{}}}"#;
        assert_eq!(
            trusted_text(without_flag, &names()).unwrap().unwrap(),
            r#"{"projects":{"/data/workspaces/t1":{"hasTrustDialogAccepted":true}}}"#
        );
        let empty = "{}";
        assert_eq!(
            trusted_text(empty, &names()).unwrap().unwrap(),
            r#"{"projects":{"/data/workspaces/t1":{"hasTrustDialogAccepted":true}}}"#
        );
        let others = r#"{"a":1}"#;
        assert_eq!(
            trusted_text(others, &names()).unwrap().unwrap(),
            r#"{"projects":{"/data/workspaces/t1":{"hasTrustDialogAccepted":true}},"a":1}"#
        );
        // Forgetting the last member removes the comma before it.
        let last =
            r#"{"projects":{"/a":{},"/data/workspaces/t1":{"hasTrustDialogAccepted":true}}}"#;
        assert_eq!(
            forgotten_text(last, &names()).unwrap().unwrap(),
            r#"{"projects":{"/a":{}}}"#
        );
        assert!(trusted_text("[1]", &names()).is_err());
        assert!(trusted_text(r#"{"projects":[]}"#, &names()).is_err());
    }

    #[test]
    fn the_file_is_never_created_damaged_or_overwritten_after_a_change() {
        let dir = tempfile::tempdir().unwrap();
        let config = dir.path().join(".claude.json");
        let workspace = dir.path().join("workspace");
        std::fs::create_dir(&workspace).unwrap();
        // No file: nothing created.
        assert!(claude_edit(&config, &workspace, true).is_err());
        assert!(!config.exists());
        // Not JSON: left as it is.
        std::fs::write(&config, "{not json").unwrap();
        assert!(claude_edit(&config, &workspace, true).is_err());
        assert_eq!(std::fs::read_to_string(&config).unwrap(), "{not json");
        // Valid: trusted, permissions kept, then forgotten back to the same bytes.
        let original = "{\"theme\":\"dark\",\"projects\":{}}";
        std::fs::write(&config, original).unwrap();
        std::fs::set_permissions(&config, std::fs::Permissions::from_mode(0o600)).unwrap();
        assert!(claude_edit(&config, &workspace, true).unwrap());
        let value: Value =
            serde_json::from_str(&std::fs::read_to_string(&config).unwrap()).unwrap();
        for name in super::names(&workspace) {
            assert_eq!(value["projects"][&name]["hasTrustDialogAccepted"], true);
        }
        assert_eq!(
            std::fs::metadata(&config).unwrap().permissions().mode() & 0o777,
            0o600
        );
        assert!(claude_edit(&config, &workspace, false).unwrap());
        assert_eq!(std::fs::read_to_string(&config).unwrap(), original);
        // A link isn't followed.
        let link = dir.path().join("link.json");
        std::os::unix::fs::symlink(&config, &link).unwrap();
        assert!(claude_edit(&link, &workspace, true).is_err());
    }

    #[test]
    fn codex_gets_one_option_for_the_folder() {
        assert_eq!(
            codex_args(Path::new("/Users/a b/Library/Application Support/dev.noon/workspaces/t1")),
            vec!["-c".to_string(), r#"projects={"/Users/a b/Library/Application Support/dev.noon/workspaces/t1"={trust_level="trusted"}}"#.to_string()]
        );
        // A path with a quote: TOML's literal string.
        assert_eq!(
            codex_args(Path::new("/x\"y"))[1],
            "projects={'/x\"y'={trust_level=\"trusted\"}}"
        );
    }
}
