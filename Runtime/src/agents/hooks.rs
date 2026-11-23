//! AC2: what both agents' hook commands print to their model, at four
//! moments and otherwise nothing: a brief at session start (and resume,
//! compaction), a delta at a prompt when something changed, a note when the
//! agent reads or is about to edit a file another live task changed, last
//! touched or is predicted to conflict on.
//!
//! The hook commands (`provider::forward_hook`, `codex::forward_hook`) send
//! their packets first, then call `reply`, which runs under `catch_unwind`
//! and a 500 ms self-deadline: any error, panic or overrun prints nothing,
//! and the hook still exits 0. What was told is kept in `told.json` beside
//! the task's events socket.

use super::facts::{Facts, Known};
use super::text::{self, Touch};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::{Component, Path, PathBuf};
use std::time::{Duration, Instant};

/// The runtime's data folder, set by the supervisor for the agent.
pub const DATA_ENV: &str = "ATLAS_DATA_DIR";
/// The task's project.
pub const PROJECT_ENV: &str = "ATLAS_PROJECT_ID";
/// "1" for a task the supervisor observes (it always sets it then); unset or any
/// other value (an older runtime's task, a test's "0") makes the hooks say nothing.
pub const NOTES_ENV: &str = "ATLAS_AGENT_NOTES";
/// "1" when Noon's MCP server is declared to the agent (AC4).
pub const TOOLS_ENV: &str = "ATLAS_AGENT_TOOLS";
/// A reply not ready by then prints nothing (hooks have a 2 s timeout).
pub const DEADLINE: Duration = Duration::from_millis(500);
pub const TOLD: &str = "told.json";
/// An advice packet's text is cut to this many bytes, so the packet stays
/// under the 2,048-byte datagram limit.
pub const ADVICE_PACKET_BYTES: usize = 1_400;
const TOLD_BYTES: u64 = 256 * 1024;
/// A note on one path repeats only after this, unless its fact changed.
pub const REPEAT_MS: i64 = 10 * 60 * 1000;
/// Notes older than this are forgotten when `told.json` is written.
pub const FORGET_MS: i64 = 60 * 60 * 1000;
/// A touch counts while it is this recent (the map's live window).
pub const LIVE_MS: i64 = 5_000;
/// Notes a call gives at most, and paths it looks at.
pub const MAX_NOTES: usize = 2;
const MAX_PATHS: usize = 8;

/// When a hook speaks.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Moment {
    Start,
    Prompt,
    /// Repository-relative paths the agent read or searched.
    Read(Vec<String>),
    /// Repository-relative paths the agent is about to edit.
    Edit(Vec<String>),
    /// XP10: paths in one of the task's copies (relative to its workspace),
    /// read or about to be edited: told from that copy's project's facts.
    InCopy {
        copy: crate::place::CopySpec,
        paths: Vec<String>,
    },
    /// XP10: the agent edited a file in a project's own folder (XP4's place).
    OriginalEdit {
        project: String,
        name: String,
        /// The file, relative to that folder (the note's record names it).
        path: String,
        /// The task's own workspace: its copy when the folder is its own
        /// project's (XP10 review).
        workspace: String,
    },
}

/// One thing told, for the activity journal (`advice`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Advice {
    /// `brief`, `delta` or `note`.
    pub kind: &'static str,
    pub path: Option<String>,
    pub text: String,
}

/// What a hook prints (one JSON line) and records.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Reply {
    pub output: String,
    pub advice: Vec<Advice>,
    /// What the agent will know once `output` is printed: the caller keeps
    /// it with `remember` only then (AC2 review: a reply dropped after
    /// `told.json` was written was never said).
    pub told: Told,
    pub now: i64,
}

/// Keeps what a printed reply told (`told.json`).
pub fn remember(context: &Context, reply: &Reply) {
    write_told(&context.folder, &mut reply.told.clone(), reply.now);
}

/// An advice packet's text: at most `ADVICE_PACKET_BYTES` bytes, cut at a
/// character (macOS refuses a local datagram over 2,048 bytes).
pub fn packet_text(text: &str) -> String {
    let mut end = text.len().min(ADVICE_PACKET_BYTES);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_owned()
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Noted {
    pub at: i64,
    pub fact: String,
}

/// `told.json`: when the brief was given, what the agent knows, and the
/// notes given per path.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Told {
    #[serde(default)]
    pub brief_at: Option<i64>,
    #[serde(default)]
    pub known: Known,
    /// When `known` was taken (a brief or delta), so a slower hook's older
    /// `known` doesn't replace a newer one (AF1).
    #[serde(default)]
    pub known_at: i64,
    #[serde(default)]
    pub notes: BTreeMap<String, Noted>,
    /// PA1: the merges told about at a prompt (their request ids) and each
    /// file noted for one (`request:path`); kept, unlike `notes`, so a merge
    /// is told once.
    #[serde(default)]
    pub merge_told: std::collections::BTreeSet<String>,
    /// PA2: when urgent news was last told at a tool call (at most one a
    /// minute), and when a tool call last looked at the forecasts (the
    /// costlier look, at most once a minute).
    #[serde(default)]
    pub urgent_at: i64,
    #[serde(default)]
    pub forecasts_at: i64,
}

impl Told {
    /// What both say: the newer `known` and brief, each path's newer note.
    fn merge(&mut self, other: Told) {
        if other.known_at > self.known_at {
            self.known = other.known;
            self.known_at = other.known_at;
        }
        self.brief_at = self.brief_at.max(other.brief_at);
        self.merge_told.extend(other.merge_told);
        self.urgent_at = self.urgent_at.max(other.urgent_at);
        self.forecasts_at = self.forecasts_at.max(other.forecasts_at);
        for (path, noted) in other.notes {
            match self.notes.get(&path) {
                Some(mine) if mine.at >= noted.at => {}
                _ => {
                    self.notes.insert(path, noted);
                }
            }
        }
    }
}

/// Where a task's hook reads its facts and keeps what it told.
#[derive(Clone, Debug)]
pub struct Context {
    pub data: PathBuf,
    pub project: String,
    pub session: String,
    /// The folder of the task's events socket.
    pub folder: PathBuf,
    pub tools: bool,
}

impl Context {
    /// From the agent's environment; `None` when notes are off or the
    /// runtime didn't set it (an older runtime's task).
    pub fn from_env(session: &str, folder: &Path) -> Option<Context> {
        Self::from_vars(session, folder, |name| std::env::var(name).ok())
    }

    /// `from_env` with the variables read through `var`.
    pub fn from_vars(
        session: &str,
        folder: &Path,
        var: impl Fn(&str) -> Option<String>,
    ) -> Option<Context> {
        let read = |name| var(name).filter(|v: &String| !v.is_empty());
        if read(NOTES_ENV).as_deref() != Some("1") {
            return None;
        }
        Some(Context {
            data: PathBuf::from(read(DATA_ENV)?),
            project: read(PROJECT_ENV)?,
            session: session.to_owned(),
            folder: folder.to_path_buf(),
            tools: read(TOOLS_ENV).as_deref() == Some("1"),
        })
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as i64)
}

/// The hook's answer for `event` at `moment`, or `None`: never an error,
/// never past the deadline.
pub fn reply(event: &str, moment: Moment, context: &Context) -> Option<Reply> {
    let started = Instant::now();
    let answered = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        answer(event, moment, context, started, now_ms())
    }));
    match answered {
        Ok(Ok(Some(reply))) if started.elapsed() < DEADLINE => Some(reply),
        _ => None,
    }
}

fn late(started: Instant) -> anyhow::Result<()> {
    if started.elapsed() >= DEADLINE {
        anyhow::bail!("past the hook's deadline");
    }
    Ok(())
}

/// `reply`'s work, at `now` (tests pass their own).
pub fn answer(
    event: &str,
    moment: Moment,
    context: &Context,
    started: Instant,
    now: i64,
) -> anyhow::Result<Option<Reply>> {
    // The stores wait no longer than the time left.
    let left = DEADLINE
        .saturating_sub(started.elapsed())
        .max(Duration::from_millis(10));
    let facts = Facts::open_waiting(&context.data, &context.project, &context.session, left)?;
    late(started)?;
    let mut told = read_told(&context.folder);
    let mut advice = Vec::new();
    match moment {
        Moment::Start => {
            let others = facts.others()?;
            late(started)?;
            let (mut known, shared) = facts.known()?;
            // PA3 review: the brief doesn't name dependencies, so those
            // known before (and still true) stay known, and new ones wait
            // for the prompt.
            known.depends = known
                .depends
                .intersection(&told.known.depends)
                .cloned()
                .collect();
            told.known = known;
            told.known_at = now;
            told.brief_at = Some(now);
            if let Some(text) = text::brief(&others, &shared, context.tools, now) {
                advice.push(Advice {
                    kind: "brief",
                    path: None,
                    text,
                });
            }
            // XP10: where its copies are (or that one was removed).
            if let Some(text) = text::copies(&crate::place::all_copies_from_env()) {
                advice.push(Advice {
                    kind: "brief",
                    path: None,
                    text,
                });
            }
        }
        Moment::Prompt => {
            let mut delta = facts.since(&told.known)?;
            let before = std::mem::take(&mut told.known.depends);
            told.known = delta.known.clone();
            // PA3 review: a dependency is known once told (printed below),
            // or if it was known before and is still true.
            told.known.depends = told.known.depends.intersection(&before).cloned().collect();
            told.known_at = now;
            // PA1: the merges this copy predates, told once: marked told only
            // when their sentence is in the text, and never crowding out the
            // prompt's other news (a merge left out comes at the next tool
            // call or prompt).
            late(started)?;
            delta.merged = facts.merges(&told.merge_told)?;
            delta.arrived = facts.arrived(&told.merge_told)?;
            // The prompt's other news, as it reads beside the merges (a
            // merged task isn't also said to have ended).
            let mut rest = delta.clone();
            rest.ended
                .retain(|t| !delta.merged.iter().any(|m| m.task.session == t.session));
            rest.merged.clear();
            rest.arrived = None;
            let others = text::delta(&rest);
            let with = text::delta(&delta);
            let fits = match (&others, &with) {
                (None, _) => true,
                (Some(others), Some(with)) => with.ends_with(others.as_str()),
                (Some(_), None) => false,
            };
            if !fits {
                delta.merged.clear();
                delta.arrived = None;
            }
            let printed = text::delta(&delta);
            mark_told(&mut told, &delta, printed.as_deref());
            if let Some(text) = text::delta(&delta) {
                advice.push(Advice {
                    kind: "delta",
                    path: None,
                    text,
                });
            }
        }
        Moment::Read(paths) | Moment::Edit(paths) => {
            // PA2: urgent news first, then the files' notes.
            let before = told.merge_told.clone();
            if let Some(text) = urgent(&facts, &mut told, now)? {
                advice.push(Advice {
                    kind: "delta",
                    path: None,
                    text,
                });
            }
            late(started)?;
            // A merge just told isn't noted again for these files.
            let just: Vec<String> = told.merge_told.difference(&before).cloned().collect();
            for request in &just {
                for path in &paths {
                    told.merge_told.insert(format!("{request}:{path}"));
                }
            }
            notes(
                &facts,
                &paths,
                "",
                context,
                &mut told,
                &mut advice,
                started,
                now,
            )?;
        }
        // XP10: a copy's files are told from its project's facts, under its id.
        Moment::InCopy { copy, paths } => {
            let left = DEADLINE
                .saturating_sub(started.elapsed())
                .max(Duration::from_millis(10));
            let theirs =
                Facts::open_waiting(&context.data, &copy.project_id, &copy.session_id, left)?;
            let prefix = format!("{}:", copy.session_id);
            notes(
                &theirs,
                &paths,
                &prefix,
                context,
                &mut told,
                &mut advice,
                started,
                now,
            )?;
        }
        // XP10: once per project per ten minutes, on an edit of its own folder.
        Moment::OriginalEdit {
            project,
            name,
            path,
            workspace,
        } => {
            let key = format!("original:{project}");
            if told.notes.get(&key).is_none_or(|n| now - n.at >= REPEAT_MS) {
                let copies = crate::place::copies_from_env();
                let own = project == context.project;
                let copy = if own {
                    Some(workspace.as_str())
                } else {
                    copies
                        .iter()
                        .find(|c| c.project_id == project)
                        .map(|c| c.workspace.as_str())
                };
                told.notes.insert(
                    key,
                    Noted {
                        at: now,
                        fact: String::new(),
                    },
                );
                advice.push(Advice {
                    kind: "note",
                    path: Some(path),
                    text: text::original_folder(&name, copy, own),
                });
            }
        }
    }
    late(started)?;
    if advice.is_empty() {
        // Nothing to print: what is known now is kept at once.
        write_told(&context.folder, &mut told, now);
        return Ok(None);
    }
    // PA8: each text is one line, whatever a path or a name in it held.
    for a in &mut advice {
        a.text = text::one(&a.text);
    }
    let context_text = advice
        .iter()
        .map(|a| a.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let output =
        json!({"hookSpecificOutput": {"hookEventName": event, "additionalContext": context_text}});
    Ok(Some(Reply {
        output: serde_json::to_string(&output)?,
        advice,
        told,
        now,
    }))
}

/// `told.json`, or nothing told yet (missing, too large or corrupt).
pub fn read_told(folder: &Path) -> Told {
    let path = folder.join(TOLD);
    let readable =
        std::fs::symlink_metadata(&path).is_ok_and(|m| m.is_file() && m.len() <= TOLD_BYTES);
    readable
        .then(|| std::fs::read(&path).ok())
        .flatten()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

/// Writes `told.json` (a temporary file renamed over it), forgetting notes
/// older than an hour. A failure is silent: the next hook tells again.
/// Parallel tool hooks each read, answer and write: under `told.json.lock`
/// what is on disk is merged in first (AF1), so neither loses the other's.
pub fn write_told(folder: &Path, told: &mut Told, now: i64) {
    use std::io::Write as _;
    use std::os::unix::fs::OpenOptionsExt as _;
    let lock = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(folder.join(format!("{TOLD}.lock")));
    let Ok(lock) = lock else {
        return;
    };
    // Held only to read and write a small file; released when `lock` drops.
    if !flock_within(&lock, Duration::from_millis(200)) {
        return;
    }
    told.merge(read_told(folder));
    told.notes.retain(|_, n| now - n.at < FORGET_MS);
    let Ok(bytes) = serde_json::to_vec(told) else {
        return;
    };
    let temporary = folder.join(format!("{TOLD}.{}.tmp", std::process::id()));
    let written = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(&temporary)
        .and_then(|mut file| file.write_all(&bytes));
    if written.is_err() || std::fs::rename(&temporary, folder.join(TOLD)).is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
}

/// An exclusive `flock` on `file`, tried until `wait` passes.
fn flock_within(file: &std::fs::File, wait: Duration) -> bool {
    use std::os::fd::AsRawFd as _;
    let until = Instant::now() + wait;
    loop {
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
            return true;
        }
        if Instant::now() >= until {
            return false;
        }
        std::thread::sleep(Duration::from_millis(2));
    }
}

/// A payload's path as a repository-relative path inside `workspace`, or
/// `None` (outside it, or not a plain path). A relative path is taken
/// against `cwd`. The file itself need not exist (a file about to be written).
pub fn relative(workspace: &Path, cwd: Option<&Path>, path: &str) -> Option<String> {
    if path.is_empty() || path.contains('\0') {
        return None;
    }
    let path = Path::new(path);
    let path = if path.is_absolute() {
        path.to_path_buf()
    } else {
        cwd?.join(path)
    };
    let mut clean = PathBuf::new();
    for component in path.components() {
        match component {
            Component::RootDir => clean.push("/"),
            Component::Normal(part) => clean.push(part),
            Component::CurDir => {}
            Component::ParentDir => {
                if !clean.pop() {
                    return None;
                }
            }
            Component::Prefix(_) => return None,
        }
    }
    let root = workspace.canonicalize().ok()?;
    // The deepest existing folder is resolved (macOS's /var and /tmp are links).
    let mut existing = clean.clone();
    let mut rest = Vec::new();
    let resolved = loop {
        if let Ok(found) = existing.canonicalize() {
            break found;
        }
        rest.push(existing.file_name()?.to_owned());
        if !existing.pop() {
            return None;
        }
    };
    let mut full = resolved;
    for part in rest.into_iter().rev() {
        full.push(part);
    }
    let inside = full.strip_prefix(&root).ok()?;
    let text = inside.to_str()?;
    (!text.is_empty()).then(|| text.to_owned())
}

/// The files a patch (Codex's `apply_patch` format) touches, from any string
/// of a tool's input: `*** Update File:`, `*** Add File:`, `*** Delete File:`
/// and `*** Move to:` lines, in order, each once.
pub fn patch_paths(tool_input: &Value) -> Vec<String> {
    const MARKS: [&str; 4] = [
        "*** Update File: ",
        "*** Add File: ",
        "*** Delete File: ",
        "*** Move to: ",
    ];
    fn strings<'a>(value: &'a Value, out: &mut Vec<&'a str>) {
        match value {
            Value::String(s) => out.push(s),
            Value::Array(items) => items.iter().for_each(|v| strings(v, out)),
            Value::Object(map) => map.values().for_each(|v| strings(v, out)),
            _ => {}
        }
    }
    let mut texts = Vec::new();
    strings(tool_input, &mut texts);
    let mut paths: Vec<String> = Vec::new();
    for text in texts.into_iter().filter(|t| t.contains("*** Begin Patch")) {
        for line in text.lines() {
            if let Some(path) = MARKS.iter().find_map(|m| line.strip_prefix(m)) {
                let path = path.trim().to_owned();
                if !path.is_empty() && !paths.contains(&path) {
                    paths.push(path);
                }
            }
        }
    }
    paths
}

/// Claude Code's moment for a hook payload, the paths made relative to the
/// task's `workspace`.
pub fn claude_moment(value: &Value, workspace: &Path) -> Option<Moment> {
    let cwd = value["cwd"].as_str().map(Path::new);
    let tool = value["tool_name"].as_str().unwrap_or("");
    let input = &value["tool_input"];
    let paths = |keys: &[&str]| -> Vec<String> {
        keys.iter()
            .filter_map(|k| input[*k].as_str())
            .filter_map(|p| relative(workspace, cwd, p))
            .collect()
    };
    match value["hook_event_name"].as_str()? {
        "SessionStart" => Some(Moment::Start),
        "UserPromptSubmit" => Some(Moment::Prompt),
        "PostToolUse" if matches!(tool, "Read" | "Grep" | "Glob") => {
            Some(Moment::Read(paths(&["file_path", "path"])))
        }
        "PreToolUse" if matches!(tool, "Edit" | "Write" | "MultiEdit") => {
            Some(Moment::Edit(paths(&["file_path"])))
        }
        "PreToolUse" if tool == "Bash" => shell_edit(input, workspace, cwd),
        _ => None,
    }
}

/// XP10: a moment with nothing of the task's own project is no moment.
pub fn own(moment: Option<Moment>) -> Option<Moment> {
    match moment {
        Some(Moment::Read(paths) | Moment::Edit(paths)) if paths.is_empty() => None,
        moment => moment,
    }
}

/// XP10: Claude Code's moment for files in one of the task's copies: a file
/// tool's read or search, or an edit about to happen (the first copy named),
/// a shell command's included.
pub fn claude_copy_moment(value: &Value, copies: &[crate::place::CopySpec]) -> Option<Moment> {
    let cwd = value["cwd"].as_str().map(Path::new);
    let tool = value["tool_name"].as_str().unwrap_or("");
    let keys: &[&str] = match (value["hook_event_name"].as_str()?, tool) {
        ("PostToolUse", "Read" | "Grep" | "Glob") => &["file_path", "path"],
        ("PreToolUse", "Edit" | "Write" | "MultiEdit") => &["file_path"],
        ("PreToolUse", "Bash") => return shell_copy_moment(&value["tool_input"], cwd, copies),
        _ => return None,
    };
    let paths: Vec<&str> = keys
        .iter()
        .filter_map(|k| value["tool_input"][*k].as_str())
        .collect();
    in_copies(copies, cwd, &paths)
}

/// A shell command about to write files (AF1's forms) in one of the task's
/// copies (XP11: Claude Code edited its copy with `sed -i`).
pub fn shell_copy_moment(
    input: &Value,
    cwd: Option<&Path>,
    copies: &[crate::place::CopySpec],
) -> Option<Moment> {
    let targets = crate::shell_writes::targets(input["command"].as_str()?, cwd);
    let paths: Vec<&str> = targets.iter().filter_map(|p| p.to_str()).collect();
    in_copies(copies, None, &paths)
}

/// The first copy any of `paths` is in, with those paths relative to it.
pub fn in_copies(
    copies: &[crate::place::CopySpec],
    cwd: Option<&Path>,
    paths: &[&str],
) -> Option<Moment> {
    copies.iter().find_map(|copy| {
        let found: Vec<String> = paths
            .iter()
            .filter_map(|p| relative(Path::new(&copy.workspace), cwd, p))
            .collect();
        (!found.is_empty()).then(|| Moment::InCopy {
            copy: copy.clone(),
            paths: found,
        })
    })
}

/// AF1: a shell command that writes files (`sed -i`, a redirection, a
/// here-document into a file) is an edit of those inside the workspace;
/// `None` for one that writes none Atlas can name.
fn shell_edit(input: &Value, workspace: &Path, cwd: Option<&Path>) -> Option<Moment> {
    let command = input["command"].as_str()?;
    let paths: Vec<String> = crate::shell_writes::targets(command, cwd)
        .iter()
        .filter_map(|p| relative(workspace, None, p.to_str()?))
        .collect();
    (!paths.is_empty()).then_some(Moment::Edit(paths))
}

/// Codex's moment for a raw hook payload (read before its command's 16 KiB
/// rule): a patch, through its `apply_patch` tool or a shell command running
/// `apply_patch`, is an edit of the files it names, as is a shell command
/// that writes files (AF1).
pub fn codex_moment(value: &Value, workspace: &Path) -> Option<Moment> {
    let cwd = value["cwd"].as_str().map(Path::new);
    match value["hook_event_name"].as_str()? {
        "SessionStart" => Some(Moment::Start),
        "UserPromptSubmit" => Some(Moment::Prompt),
        "PreToolUse" => {
            let paths: Vec<String> = patch_paths(&value["tool_input"])
                .iter()
                .filter_map(|p| relative(workspace, cwd, p))
                .collect();
            if paths.is_empty() {
                shell_edit(&value["tool_input"], workspace, cwd)
            } else {
                Some(Moment::Edit(paths))
            }
        }
        _ => None,
    }
}

/// PA2: urgent news is told at a tool call at most this often, and the
/// forecasts are looked at at most this often.
pub const URGENT_EVERY_MS: i64 = 60_000;

/// PA2: what can't wait for the user's next prompt, told at a working
/// agent's next tool call: a merge its copy predates (PA1; one indexed read
/// each call, the code graph only when one is untold) and a forecast that
/// turned to conflicts (looked at once a minute). At most one such telling a
/// minute; news held back waits for a later call or the prompt. What is told
/// here is marked told, so the prompt doesn't repeat it; other news (a task
/// started or ended, a newly shared path) waits for the prompt.
fn urgent(facts: &Facts, told: &mut Told, now: i64) -> anyhow::Result<Option<String>> {
    if now - told.urgent_at < URGENT_EVERY_MS {
        return Ok(None);
    }
    let mut merged = Vec::new();
    if facts.untold_merge(&told.merge_told)? {
        merged = facts.merges(&told.merge_told)?;
    }
    let arrived = facts.arrived(&told.merge_told)?;
    let mut conflicts = Vec::new();
    if now - told.forecasts_at >= URGENT_EVERY_MS {
        told.forecasts_at = now;
        conflicts = facts.since(&told.known)?.conflicts;
    }
    if merged.is_empty() && conflicts.is_empty() && arrived.is_none() {
        return Ok(None);
    }
    told.urgent_at = now;
    let delta = super::facts::Delta {
        started: Vec::new(),
        ended: Vec::new(),
        shared: Vec::new(),
        conflicts,
        depends: vec![],
        merged,
        arrived,
        known: Default::default(),
        as_of: now,
        behind: None,
    };
    let text = text::delta(&delta);
    mark_told(told, &delta, text.as_deref());
    Ok(text)
}

/// PA2 review: what a tool call printed is told: each merge and each
/// forecast turned to conflicts whose sentence is in `printed` (a forecast
/// is then known as told; the rest of `known` stays for the prompt). One cut
/// by the text's bound stays untold, for a later call or the prompt.
pub(super) fn mark_told(told: &mut Told, delta: &super::facts::Delta, printed: Option<&str>) {
    mark_merges(told, &delta.merged, printed);
    let Some(printed) = printed else {
        return;
    };
    // PA3: a dependency told.
    for depends in &delta.depends {
        if printed.contains(&text::depends(depends)) {
            told.known.depends.insert(depends.key.clone());
        }
    }
    // PA7: an update's news.
    if let Some(arrived) = &delta.arrived {
        if printed.contains(&text::arrived(arrived)) {
            told.merge_told.insert(format!("update:{}", arrived.id));
        }
    }
    for task in &delta.conflicts {
        if printed.contains(&text::turned(task)) {
            told.known
                .forecast
                .insert(task.session.clone(), "conflicts".into());
        }
    }
}

/// PA1: a merge is told once its sentence is in what is printed.
fn mark_merges(told: &mut Told, merged: &[super::facts::Merged], printed: Option<&str>) {
    let Some(printed) = printed else {
        return;
    };
    for m in merged {
        if printed.contains(&text::merged(m)) {
            told.merge_told.insert(m.request.clone());
        }
    }
}

/// The notes on `paths` (at most `MAX_NOTES` in all, at most `MAX_PATHS`
/// looked at) from `facts`; `prefix` keeps a copy's paths apart in `told`.
#[allow(clippy::too_many_arguments)]
fn notes(
    facts: &Facts,
    paths: &[String],
    prefix: &str,
    context: &Context,
    told: &mut Told,
    advice: &mut Vec<Advice>,
    started: Instant,
    now: i64,
) -> anyhow::Result<()> {
    // PA1: a file a merge changed after this copy was made, once per file
    // per merge (the task's own project only: a copy's merges are its own).
    let merges_here = prefix.is_empty();
    for path in paths.iter().take(MAX_PATHS) {
        if advice.iter().filter(|a| a.kind == "note").count() >= MAX_NOTES {
            break;
        }
        late(started)?;
        let merged = if merges_here {
            facts
                .merges_of(path)?
                .into_iter()
                .rev()
                .find(|m| !told.merge_told.contains(&format!("{}:{path}", m.request)))
        } else {
            None
        };
        if let Some(merged) = merged {
            told.merge_told.insert(format!("{}:{path}", merged.request));
            advice.push(Advice {
                kind: "note",
                path: Some(path.clone()),
                text: text::merge_note(&merged, path, now),
            });
            continue;
        }
        let key = format!("{prefix}{path}");
        let file = facts.file(path)?;
        let mut touches: Vec<Touch> = file
            .changed_by
            .iter()
            .map(|c| Touch {
                task: c.task.clone(),
                verb: c.status.clone(),
                at: c.observed_at,
            })
            .collect();
        // AF1: a journal edit the change list doesn't show yet.
        for edited in &file.edited_by {
            if !touches
                .iter()
                .any(|t| t.task.session == edited.task.session)
            {
                touches.push(Touch {
                    task: edited.task.clone(),
                    verb: "edited".into(),
                    at: edited.at,
                });
            }
        }
        for touched in file.touched_by.iter().filter(|t| now - t.at <= LIVE_MS) {
            if !touches
                .iter()
                .any(|t| t.task.session == touched.task.session)
            {
                touches.push(Touch {
                    task: touched.task.clone(),
                    verb: "last touched".into(),
                    at: touched.at,
                });
            }
        }
        let conflict = !file.conflicts.is_empty();
        if touches.is_empty() && !conflict {
            continue;
        }
        if touches.is_empty() {
            // Predicted to conflict, though nobody's change is listed now.
            touches = file
                .conflicts
                .iter()
                .map(|c| Touch {
                    task: c.with.clone(),
                    verb: "changed".into(),
                    at: file.as_of,
                })
                .collect();
        }
        let mut sessions: Vec<String> = touches
            .iter()
            // A journal edit the change list then lists is the same
            // fact: not noted again (AF1 review).
            .map(|t| {
                let verb = if t.verb == "edited" {
                    "modified"
                } else {
                    &t.verb
                };
                format!("{}:{verb}", t.task.session)
            })
            .collect();
        sessions.sort();
        let fact = format!(
            "{}|{}",
            sessions.join(","),
            if conflict { "conflict" } else { "" }
        );
        if told
            .notes
            .get(&key)
            .is_some_and(|n| n.fact == fact && now - n.at < REPEAT_MS)
        {
            continue;
        }
        if let Some(text) = text::note(
            &touches,
            conflict,
            context.tools,
            now,
            file.behind.as_deref(),
        ) {
            told.notes.insert(key, Noted { at: now, fact });
            advice.push(Advice {
                kind: "note",
                path: Some(path.clone()),
                text,
            });
        }
    }
    Ok(())
}
