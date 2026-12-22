//! SK1: the skills an agent offers a new task of a project, so the task box can
//! suggest them: each one's name, description, argument hint and where it comes
//! from, read from its file's front matter only (the first 8 KiB), on the computer
//! where the task runs. Nothing is stored or logged.
//!
//! The project's skills are read from Git at HEAD, which is what a new task's
//! workspace holds (a worktree of HEAD's tracked files): an uncommitted or ignored
//! skill isn't there, and nothing outside the repository is followed. The user's
//! own come from the folders the agent reads, with the agent's login environment
//! (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `HOME`). SK0 measured that both agents run a
//! skill named in their first message (`agent_skill_probe.py`).
//!
//! Bounded: 300 skills, a 256 KiB reply, 2 s; `truncated` says when one bound cut
//! the list. Codex's plugin skills and Claude Code's project-scoped plugins aren't
//! listed (their active versions live in the agents' own state).
use crate::architecture::yaml;
use anyhow::Result;
use serde_json::{json, Value};
use std::{
    collections::BTreeSet,
    fs,
    io::Read,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

const LIMIT: usize = 300;
const HEAD: usize = 8 * 1024;
const REPLY_BYTES: usize = 256 * 1024;
const BUDGET: Duration = Duration::from_secs(2);
const DESCRIPTION: usize = 300;
/// The project's skill files read from Git, at most (sizes checked first).
const BLOB_BYTES: usize = 64 * 1024;
const BLOBS: usize = 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Agent {
    Claude,
    Codex,
}

impl Agent {
    pub fn named(provider: &str) -> Option<Agent> {
        match provider {
            "Claude Code" => Some(Agent::Claude),
            "Codex" => Some(Agent::Codex),
            _ => None,
        }
    }
}

#[derive(Debug, PartialEq)]
pub struct Skill {
    pub name: String,
    pub description: String,
    pub source: &'static str,
    pub argument_hint: Option<String>,
}

/// Where a skill file sits, and how its name is made when its front matter
/// names none.
#[derive(Clone, Copy, PartialEq)]
enum Shape {
    /// `<root>/<name>/SKILL.md`: the folder names it.
    Folder,
    /// `<root>/<name>.md` (Claude Code's commands): the file names it, and a file
    /// without front matter is described by its first line.
    Command,
}

struct Found {
    skills: Vec<Skill>,
    names: BTreeSet<String>,
    bytes: usize,
    truncated: bool,
    deadline: Instant,
}

impl Found {
    /// False once a bound is reached, which marks the list truncated. (A part left
    /// out for its own reason, a Git read, marks it too but doesn't stop the rest.)
    fn room(&mut self) -> bool {
        let full = self.skills.len() >= LIMIT
            || self.bytes >= REPLY_BYTES
            || Instant::now() >= self.deadline;
        self.truncated |= full;
        !full
    }
    fn add(&mut self, skill: Skill) {
        // The first of a name wins (the agents' own precedence, by the order read).
        if !self.room() || !self.names.insert(skill.name.clone()) {
            return;
        }
        self.bytes += skill.name.len()
            + skill.description.len()
            + skill.argument_hint.as_ref().map_or(0, String::len)
            + 64;
        self.skills.push(skill);
    }
}

/// The login environment's value of `name`, else the runtime's own (as agents
/// start: `login_env::apply` sets the login shell's over the runtime's).
fn variable(name: &str) -> Option<String> {
    crate::login_env::environment()
        .and_then(|vars| vars.into_iter().find(|(k, _)| k == name).map(|(_, v)| v))
        .or_else(|| std::env::var(name).ok())
        .filter(|value| !value.is_empty())
}

pub fn list(agent: Agent, project: &Path) -> Result<Value> {
    let home = variable("HOME").map(PathBuf::from);
    let deadline = Instant::now() + BUDGET;
    let found = match agent {
        Agent::Claude => {
            let config = variable("CLAUDE_CONFIG_DIR")
                .map(PathBuf::from)
                .or_else(|| home.as_ref().map(|h| h.join(".claude")));
            claude(project, config.as_deref(), deadline)?
        }
        Agent::Codex => {
            let codex_home = variable("CODEX_HOME")
                .map(PathBuf::from)
                .or_else(|| home.as_ref().map(|h| h.join(".codex")));
            codex(project, codex_home.as_deref(), home.as_deref(), deadline)?
        }
    };
    Ok(reply(found))
}

fn reply(found: Found) -> Value {
    let skills: Vec<Value> = found
        .skills
        .into_iter()
        .map(|s| {
            let mut value =
                json!({"name": s.name, "description": s.description, "source": s.source});
            if let Some(hint) = s.argument_hint {
                value["argument_hint"] = Value::String(hint);
            }
            value
        })
        .collect();
    json!({"skills": skills, "truncated": found.truncated})
}

fn found(deadline: Instant) -> Found {
    Found {
        skills: Vec::new(),
        names: BTreeSet::new(),
        bytes: 64,
        truncated: false,
        deadline,
    }
}

/// Claude Code: the user's (they win over the project's of the same name), the
/// project's, then enabled user-scope plugins' (named `plugin:skill`).
fn claude(project: &Path, config: Option<&Path>, deadline: Instant) -> Result<Found> {
    let mut found = found(deadline);
    if let Some(config) = config {
        folder(
            &mut found,
            &config.join("skills"),
            Shape::Folder,
            "personal",
            "",
        )?;
        folder(
            &mut found,
            &config.join("commands"),
            Shape::Command,
            "personal",
            "",
        )?;
    }
    committed(&mut found, project, Agent::Claude)?;
    if let Some(config) = config {
        for (plugin, path) in plugins(config, deadline) {
            let prefix = format!("{plugin}:");
            folder(
                &mut found,
                &path.join("skills"),
                Shape::Folder,
                "plugin",
                &prefix,
            )?;
            folder(
                &mut found,
                &path.join("commands"),
                Shape::Command,
                "plugin",
                &prefix,
            )?;
        }
    }
    Ok(found)
}

/// Codex: the project's, the user's (`CODEX_HOME/skills`, `~/.agents/skills`),
/// the administrator's (`/etc/codex/skills`), then Codex's own (`.system`).
fn codex(
    project: &Path,
    codex_home: Option<&Path>,
    home: Option<&Path>,
    deadline: Instant,
) -> Result<Found> {
    let mut found = found(deadline);
    committed(&mut found, project, Agent::Codex)?;
    if let Some(codex_home) = codex_home {
        folder(
            &mut found,
            &codex_home.join("skills"),
            Shape::Folder,
            "personal",
            "",
        )?;
    }
    if let Some(home) = home {
        folder(
            &mut found,
            &home.join(".agents/skills"),
            Shape::Folder,
            "personal",
            "",
        )?;
    }
    folder(
        &mut found,
        Path::new("/etc/codex/skills"),
        Shape::Folder,
        "system",
        "",
    )?;
    if let Some(codex_home) = codex_home {
        folder(
            &mut found,
            &codex_home.join("skills/.system"),
            Shape::Folder,
            "system",
            "",
        )?;
    }
    Ok(found)
}

/// Claude Code's enabled plugins installed for the user: `(name, folder)`.
fn plugins(config: &Path, deadline: Instant) -> Vec<(String, PathBuf)> {
    let read = |path: PathBuf| -> Option<Value> {
        let mut text = String::new();
        // Past the deadline the list is cut (`room`), not read on.
        if Instant::now() >= deadline {
            return None;
        }
        open_regular(&path)?
            .take(1024 * 1024)
            .read_to_string(&mut text)
            .ok()?;
        serde_json::from_str(&text).ok()
    };
    let (Some(installed), Some(settings)) = (
        read(config.join("plugins/installed_plugins.json")),
        read(config.join("settings.json")),
    ) else {
        return Vec::new();
    };
    let enabled = settings.get("enabledPlugins").and_then(Value::as_object);
    let mut out = Vec::new();
    for (key, installs) in installed
        .get("plugins")
        .and_then(Value::as_object)
        .into_iter()
        .flatten()
    {
        if enabled.and_then(|e| e.get(key)).and_then(Value::as_bool) != Some(true) {
            continue;
        }
        let Some(name) = key.split('@').next().filter(|n| valid_name(n)) else {
            continue;
        };
        let user = installs
            .as_array()
            .into_iter()
            .flatten()
            .find(|i| i.get("scope").and_then(Value::as_str) == Some("user"));
        if let Some(path) = user
            .and_then(|i| i.get("installPath"))
            .and_then(Value::as_str)
        {
            out.push((name.to_owned(), PathBuf::from(path)));
        }
    }
    out.sort();
    out
}

/// The skill files in one folder on disk (links followed, as the agents do).
fn folder(
    found: &mut Found,
    root: &Path,
    shape: Shape,
    source: &'static str,
    prefix: &str,
) -> Result<()> {
    let Ok(entries) = fs::read_dir(root) else {
        return Ok(());
    };
    let mut paths: Vec<PathBuf> = entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
    paths.sort();
    for path in paths {
        crate::inspection::check_cancelled()?;
        if !found.room() {
            break;
        }
        let Some(stem) = path.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        let (file, fallback) = match shape {
            Shape::Folder if !stem.starts_with('.') => (path.join("SKILL.md"), stem),
            Shape::Command => match stem.strip_suffix(".md") {
                Some(name) => (path.clone(), name),
                None => continue,
            },
            _ => continue,
        };
        let mut head = Vec::new();
        let Some(handle) = open_regular(&file) else {
            continue;
        };
        if handle.take(HEAD as u64).read_to_end(&mut head).is_err() {
            continue;
        }
        if let Some(skill) = skill(&head, fallback, shape, source, prefix) {
            found.add(skill);
        }
    }
    Ok(())
}

/// `path` opened when it's a regular file (links followed). Looked at before
/// opening, as opening a device can act on it; and opened without waiting, as a
/// FIFO put in its place meanwhile would hold the lane past every deadline.
pub(crate) fn open_regular(path: &Path) -> Option<fs::File> {
    use std::os::unix::fs::OpenOptionsExt;
    if !fs::metadata(path).is_ok_and(|m| m.is_file()) {
        return None;
    }
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK)
        .open(path)
        .ok()?;
    file.metadata().is_ok_and(|m| m.is_file()).then_some(file)
}

/// The project's skill files at HEAD (none when HEAD is unborn). A Git read that
/// fails or runs out of time leaves them out and marks the list truncated.
fn committed(found: &mut Found, project: &Path, agent: Agent) -> Result<()> {
    let roots: &[(&str, Shape)] = match agent {
        Agent::Claude => &[
            (".claude/skills", Shape::Folder),
            (".claude/commands", Shape::Command),
        ],
        Agent::Codex => &[(".agents/skills", Shape::Folder)],
    };
    if Instant::now() >= found.deadline {
        found.truncated = true;
        return Ok(());
    }
    let Ok(reader) = crate::review::GitReader::until(project, found.deadline) else {
        // A project folder Git couldn't read in time (a missing one has no skills).
        found.truncated |= project.exists();
        return Ok(());
    };
    let mut args = vec!["ls-tree", "-r", "-z", "--full-tree", "-l", "HEAD", "--"];
    args.extend(roots.iter().map(|(root, _)| *root));
    let Ok(listing) = reader.bytes(&args) else {
        // An unborn HEAD (no commit yet: Git's quiet exit 1) and a folder with
        // no repository hold no skills; anything else cut the list.
        let unborn = reader
            .status_bytes(&["rev-parse", "-q", "--verify", "HEAD"], 256)
            .is_ok_and(|(unborn, _, _)| unborn);
        let none = fs::symlink_metadata(project.join(".git"))
            .is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound);
        found.truncated |= !(unborn || none);
        return Ok(());
    };
    // `<mode> blob <oid> <size>\t<path>`; links and submodules are skipped.
    let mut wanted: Vec<(String, String, Shape, usize)> = Vec::new();
    for record in listing.split(|b| *b == 0) {
        let Ok(record) = std::str::from_utf8(record) else {
            continue;
        };
        let Some((meta, path)) = record.split_once('\t') else {
            continue;
        };
        let fields: Vec<&str> = meta.split_whitespace().collect();
        let [mode, "blob", oid, size] = fields[..] else {
            continue;
        };
        let Some(size) = size.parse::<usize>().ok().filter(|s| *s <= BLOB_BYTES) else {
            continue;
        };
        if mode == "120000" {
            continue;
        }
        for (root, shape) in roots {
            let Some(rest) = path.strip_prefix(root).and_then(|r| r.strip_prefix('/')) else {
                continue;
            };
            let name = match shape {
                Shape::Folder => rest.strip_suffix("/SKILL.md").filter(|n| !n.contains('/')),
                Shape::Command => rest.strip_suffix(".md").filter(|n| !n.contains('/')),
            };
            if let Some(name) = name.filter(|n| !n.starts_with('.')) {
                wanted.push((oid.to_owned(), name.to_owned(), *shape, size));
            }
        }
    }
    // By name; a skill before a command of the same name (Claude Code prefers it).
    wanted.sort_by(|a, b| (&a.1, a.2 == Shape::Command).cmp(&(&b.1, b.2 == Shape::Command)));
    // As many as fit the output bound whole (each with its header: `<oid> blob <size>\n`
    // and a newline, at most 77 bytes with a SHA-256 object name), in that order.
    let mut total = 0;
    let fits = wanted
        .iter()
        .take_while(|(_, _, _, size)| {
            total += size + 88;
            total <= BLOBS
        })
        .count();
    if fits < wanted.len() {
        found.truncated = true;
        wanted.truncate(fits);
    }
    if wanted.is_empty() {
        return Ok(());
    }
    crate::inspection::check_cancelled()?;
    let oids: Vec<&str> = wanted.iter().map(|(oid, _, _, _)| oid.as_str()).collect();
    let Ok(output) = reader.cat_file_batch("--batch", &oids, BLOBS) else {
        found.truncated = true;
        return Ok(());
    };
    // `<oid> blob <size>\n<content>\n`, in the order asked.
    let mut rest = &output[..];
    for (_, name, shape, _) in &wanted {
        let Some(end) = rest.iter().position(|b| *b == b'\n') else {
            break;
        };
        let header = String::from_utf8_lossy(&rest[..end]).into_owned();
        rest = &rest[end + 1..];
        let Some(size) = header
            .rsplit(' ')
            .next()
            .and_then(|s| s.parse::<usize>().ok())
        else {
            break;
        };
        if rest.len() < size {
            break;
        }
        let content = &rest[..size];
        rest = rest.get(size + 1..).unwrap_or(&[]);
        if let Some(skill) = skill(
            &content[..content.len().min(HEAD)],
            name,
            *shape,
            "project",
            "",
        ) {
            found.add(skill);
        }
    }
    Ok(())
}

/// A skill from the start of its file; None when it can't be invoked by name
/// (`user-invocable: false`, or a name the agents wouldn't take).
fn skill(
    head: &[u8],
    fallback: &str,
    shape: Shape,
    source: &'static str,
    prefix: &str,
) -> Option<Skill> {
    let text = String::from_utf8_lossy(head);
    let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
    let (front, body) = front_matter(text);
    let field =
        |key: &str| -> Option<String> { front.as_ref()?.get(key)?.str().map(str::to_owned) };
    if front
        .as_ref()
        .and_then(|f| f.get("user-invocable"))
        .and_then(|n| n.str())
        == Some("false")
    {
        return None;
    }
    let base = match shape {
        // A command's name is its file's (Claude Code reads no `name` there).
        Shape::Command => fallback.to_owned(),
        Shape::Folder => field("name")
            .filter(|n| !n.trim().is_empty())
            .unwrap_or_else(|| fallback.to_owned()),
    };
    let name = format!("{prefix}{}", base.trim());
    if !valid_name(&name) {
        return None;
    }
    let description = field("description").or_else(|| {
        (shape == Shape::Command)
            .then(|| {
                body.lines()
                    .map(str::trim)
                    .find(|l| !l.is_empty())
                    .map(str::to_owned)
            })
            .flatten()
    });
    Some(Skill {
        name,
        description: clean(description.as_deref().unwrap_or(""), DESCRIPTION),
        source,
        argument_hint: field("argument-hint")
            .map(|h| clean(&h, 80))
            .filter(|h| !h.is_empty()),
    })
}

/// The YAML between a leading `---` line and the next, and the text after it.
fn front_matter(text: &str) -> (Option<yaml::Node>, &str) {
    let Some(rest) = text
        .strip_prefix("---\n")
        .or_else(|| text.strip_prefix("---\r\n"))
    else {
        return (None, text);
    };
    let mut offset = 0;
    for line in rest.split_inclusive('\n') {
        if line.trim_end() == "---" {
            let node = yaml::parse(&rest.as_bytes()[..offset])
                .ok()
                .and_then(|d| d.root);
            return (node, &rest[offset + line.len()..]);
        }
        offset += line.len();
    }
    (None, text)
}

/// Names a task's text can carry as typed: letters, digits, `-`, `_`, `.`, `:`.
fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 96
        && !name.starts_with(['-', '.', ':'])
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.' | ':'))
}

/// One line: control and bidirectional-override characters dropped, white
/// space collapsed, at most `limit` characters.
fn clean(text: &str, limit: usize) -> String {
    let mut out = String::new();
    let mut count = 0;
    for word in text
        .split(|c: char| c.is_whitespace() || c.is_control())
        .filter(|w| !w.is_empty())
    {
        let word: String = word
            .chars()
            .filter(|c| !matches!(*c, '\u{061c}' | '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{feff}'))
            .collect();
        if word.is_empty() {
            continue;
        }
        let needed = word.chars().count() + usize::from(!out.is_empty());
        if count + needed > limit {
            let room = limit.saturating_sub(count + usize::from(!out.is_empty()) + 1);
            if room > 0 {
                if !out.is_empty() {
                    out.push(' ');
                }
                out.extend(word.chars().take(room));
            }
            out.push('…');
            return out;
        }
        if !out.is_empty() {
            out.push(' ');
        }
        out.push_str(&word);
        count += needed;
    }
    out
}

#[cfg(test)]
mod tests;
