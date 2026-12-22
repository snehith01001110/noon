//! AC2: what both agents' hook commands print to their model, at four
//! moments and otherwise nothing: a brief at session start (and resume,
//! compaction), a delta at a prompt when something changed, a note when the
//! agent reads or is about to edit a file another live task changed, last
//! touched or is predicted to conflict on.
//!
//! The hook commands (`provider::forward_hook`, `codex::forward_hook`) send
//! their packets first, then call `reply`, which runs under `catch_unwind`
//! and a 500 ms self-deadline: any error, panic or overrun prints nothing,
//! and the hook still exits 0. A read that doesn't return can't notice its
//! own deadline: `hook_limit` ends that one from outside. What was told is
//! kept in `told.json` beside the task's events socket.

use super::facts::{Facts, Known};
use super::text::{self, Touch};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

mod moments;
pub use moments::*;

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
/// MG1: at most this many notes given to subagents are remembered, the newest.
pub const SUBAGENT_NOTES: usize = 128;
/// Notes a call gives at most, and paths it looks at.
pub const MAX_NOTES: usize = 2;
const MAX_PATHS: usize = 8;

/// MG1: the start of a subagent's keys in `Told::notes`.
const SUBAGENT: &str = "agent:";

/// When a hook speaks.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Moment {
    Start,
    Prompt,
    /// Repository-relative paths the agent read or searched.
    Read(Vec<String>),
    /// Repository-relative paths the agent is about to edit.
    Edit(Vec<String>),
    /// A shell command about to run: the files it writes (AF1), and every path its
    /// text names (MG6), of which those another task changed get a note.
    Command {
        writes: Vec<String>,
        names: Vec<String>,
    },
    /// MG2: a finished tool call that named no file Noon follows: it carries
    /// urgent news, nothing else.
    Tool,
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
    /// it with `write_told` only then (AC2 review: a reply dropped after
    /// `told.json` was written was never said).
    pub told: Told,
    pub now: i64,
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
    /// MG5: the name each task was last told by, so a renamed one is said to be the
    /// same task, once.
    #[serde(default)]
    pub names: BTreeMap<String, Noted>,
}

/// Each key's newer entry kept in `mine`.
fn newer(mine: &mut BTreeMap<String, Noted>, other: BTreeMap<String, Noted>) {
    for (key, noted) in other {
        match mine.get(&key) {
            Some(own) if own.at >= noted.at => {}
            _ => {
                mine.insert(key, noted);
            }
        }
    }
}

impl Told {
    /// What both say: the newer `known` and brief, each path's newer note.
    fn merge(&mut self, other: Told) {
        // MG1: a subagent's told list holds only its own notes.
        let nothing = other.known_at == self.known_at && self.known == Known::default();
        if other.known_at > self.known_at || nothing {
            self.known = other.known;
            self.known_at = other.known_at;
        }
        self.brief_at = self.brief_at.max(other.brief_at);
        self.merge_told.extend(other.merge_told);
        self.urgent_at = self.urgent_at.max(other.urgent_at);
        self.forecasts_at = self.forecasts_at.max(other.forecasts_at);
        newer(&mut self.notes, other.notes);
        newer(&mut self.names, other.names);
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
    /// MG1: the subagent whose hook this is; empty for the task's main agent.
    pub caller: String,
}

impl Context {
    /// MG1: what the keys of a subagent's notes in `told.json` start with, so they
    /// don't silence the main agent's; empty for the main agent.
    fn caller_prefix(&self) -> String {
        if self.caller.is_empty() {
            return String::new();
        }
        let id: String = self.caller.chars().take(128).collect();
        format!("{SUBAGENT}{id}:")
    }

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
            caller: String::new(),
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
    // MG1: a subagent's hook. News told to it wouldn't reach the task's main agent,
    // and told once is told for good: it gets only the notes on its own files.
    let subagent = !context.caller.is_empty();
    if subagent && matches!(moment, Moment::Start | Moment::Prompt | Moment::Tool) {
        return Ok(None);
    }
    let mut told = read_told(&context.folder);
    // MG2: most calls end here, with one small file read and no database opened.
    if moment == Moment::Tool && now - told.urgent_at < URGENT_EVERY_MS {
        return Ok(None);
    }
    let before = told.clone();
    // The stores wait no longer than the time left.
    let left = DEADLINE
        .saturating_sub(started.elapsed())
        .max(Duration::from_millis(10));
    let facts = Facts::open_waiting(&context.data, &context.project, &context.session, left)?;
    late(started)?;
    // The tasks of a copy's project, when one of its files is noted.
    let mut theirs = None;
    let mut advice = Vec::new();
    // PA2, MG2: at any tool call urgent news comes first.
    if !subagent && !matches!(moment, Moment::Start | Moment::Prompt) {
        if let Some(text) = urgent(&facts, &mut told, now)? {
            advice.push(Advice {
                kind: "delta",
                path: None,
                text,
            });
        }
        late(started)?;
    }
    match moment {
        Moment::Tool => {}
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
            let known = std::mem::take(&mut told.known.depends);
            told.known = delta.known.clone();
            // PA3 review: a dependency is known once told (printed below),
            // or if it was known before and is still true.
            told.known.depends = told.known.depends.intersection(&known).cloned().collect();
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
                .retain(|t| !delta.merged.iter().any(|m| m.is(&t.session)));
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
            // MG5 review: a forecast cut by the text's bound isn't known yet.
            for task in &delta.conflicts {
                let said = printed
                    .as_ref()
                    .is_some_and(|p| p.contains(&text::turned(task)));
                if !said {
                    match before.known.forecast.get(&task.session) {
                        Some(old) => told
                            .known
                            .forecast
                            .insert(task.session.clone(), old.clone()),
                        None => told.known.forecast.remove(&task.session),
                    };
                }
            }
            if let Some(text) = printed {
                advice.push(Advice {
                    kind: "delta",
                    path: None,
                    text,
                });
            }
        }
        Moment::Read(_) | Moment::Edit(_) | Moment::Command { .. } => {
            let (paths, names) = match moment {
                Moment::Read(paths) | Moment::Edit(paths) => (paths, Vec::new()),
                Moment::Command { writes, names } => (writes, names),
                _ => unreachable!(),
            };
            let named = facts.contested(&names, &paths)?;
            // A merge just told isn't noted again for these files.
            let just: Vec<String> = told
                .merge_told
                .difference(&before.merge_told)
                .cloned()
                .collect();
            for request in &just {
                for path in paths.iter().chain(&named) {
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
            // MG6: the files not told of yet come first (`notes` looks at a few).
            let caller = context.caller_prefix();
            let known = |path: &String| told.notes.contains_key(&format!("{caller}{path}"));
            let (later, first): (Vec<_>, Vec<_>) = named.into_iter().partition(known);
            let named: Vec<String> = first.into_iter().chain(later).collect();
            notes(
                &facts,
                &named,
                NAMED,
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
            let theirs = theirs.insert(Facts::open_waiting(
                &context.data,
                &copy.project_id,
                &copy.session_id,
                left,
            )?);
            let prefix = format!("{}:", copy.session_id);
            notes(
                theirs,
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
            let key = format!("{}original:{project}", context.caller_prefix());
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
                    text: text::original_folder(&path, &name, copy, own),
                    path: Some(path),
                });
            }
        }
    }
    late(started)?;
    if subagent {
        // Its own notes and nothing else: no mark of the main agent's is written.
        let own = context.caller_prefix();
        told.notes.retain(|key, _| key.starts_with(&own));
        told = Told {
            notes: told.notes,
            ..Told::default()
        };
    }
    if advice.is_empty() {
        // Nothing to print: what is known now is kept at once, when it changed (MG2:
        // a file isn't rewritten at every tool call).
        if subagent || told != before {
            write_told(&context.folder, &mut told, now);
        }
        return Ok(None);
    }
    // PA8: each text is one line, whatever a path or a name in it held.
    let heard: BTreeMap<String, String> = before
        .names
        .into_iter()
        .map(|(task, n)| (task, n.fact))
        .collect();
    let mut now_heard = BTreeMap::new();
    for a in &mut advice {
        a.text = text::one(&a.text);
        // MG5: a subagent is told the names as they are; what it hears isn't kept.
        if subagent {
            continue;
        }
        let limit = match a.kind {
            "brief" => text::BRIEF_CHARS,
            "delta" => text::DELTA_CHARS,
            _ => text::NOTE_CHARS,
        };
        for facts in std::iter::once(&facts).chain(&theirs) {
            let text = std::mem::take(&mut a.text);
            a.text = facts.with_earlier(text, limit, &heard, &mut now_heard);
        }
    }
    for (task, fact) in now_heard {
        told.names.insert(task, Noted { at: now, fact });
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
    let mut theirs: Vec<(i64, String)> = told
        .notes
        .iter()
        .filter(|(key, _)| key.starts_with(SUBAGENT))
        .map(|(key, n)| (n.at, key.clone()))
        .collect();
    if theirs.len() > SUBAGENT_NOTES {
        theirs.sort();
        theirs.truncate(theirs.len() - SUBAGENT_NOTES);
        for (_, key) in theirs {
            told.notes.remove(&key);
        }
    }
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

/// PA2: urgent news is told at a tool call at most this often, and the
/// forecasts are looked at at most this often.
pub const URGENT_EVERY_MS: i64 = 60_000;

/// PA2, MG2: what can't wait for the user's next prompt, told at a working
/// agent's next tool call, whatever the tool: a merge its copy predates (PA1; one indexed read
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
            told.merge_told.extend(m.requests().cloned());
        }
    }
}

/// MG6: the `prefix` of files a command names but isn't known to write: the notes say
/// so, and are remembered as the same files' ordinary ones.
const NAMED: &str = "named";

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
    let named = prefix == NAMED;
    let prefix = if named { "" } else { prefix };
    let merges_here = prefix.is_empty();
    // MG1: a subagent's notes are remembered under its own keys, a merge's too.
    let caller = context.caller_prefix();
    for path in paths.iter().take(MAX_PATHS) {
        if advice.iter().filter(|a| a.kind == "note").count() >= MAX_NOTES {
            break;
        }
        late(started)?;
        let merged = if merges_here {
            facts.merges_of(path)?.into_iter().rev().find(|m| {
                let key = format!("{}:{path}", m.request);
                if caller.is_empty() {
                    !told.merge_told.contains(&key)
                } else {
                    !told.notes.contains_key(&format!("{caller}{key}"))
                }
            })
        } else {
            None
        };
        if let Some(merged) = merged {
            for request in merged.requests() {
                let key = format!("{request}:{path}");
                if caller.is_empty() {
                    told.merge_told.insert(key);
                } else {
                    let fact = String::new();
                    told.notes
                        .insert(format!("{caller}{key}"), Noted { at: now, fact });
                }
            }
            advice.push(Advice {
                kind: "note",
                path: Some(path.clone()),
                text: text::merge_note(&merged, path, now),
            });
            continue;
        }
        let key = format!("{caller}{prefix}{path}");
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
            path,
            named,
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
