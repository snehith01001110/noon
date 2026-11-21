//! FF1: Find in Files (`files.search`). The text of a task's workspace or a
//! project's checkout, searched one line at a time: the files `files.list`
//! lists (tracked, and untracked that aren't ignored), each read without
//! following a link, on a few threads, within a time budget and a result
//! limit, and stopped by a newer search or the runtime's shutdown. Read-only.

use crate::files::{self, Root};
use anyhow::{anyhow, bail, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use regex::bytes::{Regex, RegexBuilder};
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    io::Read,
    path::Path,
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc, Mutex,
    },
    time::{Duration, Instant},
};

/// `hello`'s capability for `files.search`.
pub const CAPABILITY: &str = "files_search_v1";
/// Matching lines returned by default, and at most.
pub const DEFAULT_LIMIT: usize = 2_000;
pub const MAX_LIMIT: usize = 10_000;
const QUERY_BYTES: usize = 1_024;
const GLOB_BYTES: usize = 4_096;
/// Paths listed before a search stops (`stopped: "files"`), and its time.
const PATHS: usize = 250_000;
const SECONDS: u64 = 15;
/// Larger files aren't read (`skipped.too_large`).
const FILE_BYTES: u64 = 8 * 1024 * 1024;
const WORKERS: usize = 4;
/// A line's preview: at most this many bytes, starting this many before the
/// first match when the line is longer.
const PREVIEW_BYTES: usize = 240;
const PREVIEW_BEFORE: usize = 40;
/// Match ranges kept on one line (a minified line can hold thousands).
const RANGES_PER_LINE: usize = 50;
/// The reply's variable part as JSON stays under the app's 8 MiB line.
const REPLY_BUDGET: usize = 6 * 1024 * 1024;
/// A compiled pattern's memory.
const REGEX_BYTES: usize = 8 * 1024 * 1024;

/// What to search for, as the request says it.
pub struct Query {
    pub text: String,
    pub regex: bool,
    pub case_sensitive: bool,
    pub whole_word: bool,
    pub include: String,
    pub exclude: String,
    pub limit: usize,
}

/// The query compiled: the pattern and the path filters.
pub struct Matcher {
    regex: Regex,
    whole_word: bool,
    include: Option<Regex>,
    exclude: Option<Regex>,
}

impl Matcher {
    pub fn new(query: &Query) -> Result<Self> {
        if query.text.is_empty() || query.text.len() > QUERY_BYTES || query.text.contains('\0') {
            bail!("query must be 1-{QUERY_BYTES} bytes");
        }
        if query.include.len() > GLOB_BYTES || query.exclude.len() > GLOB_BYTES {
            bail!("include and exclude must be at most {GLOB_BYTES} bytes");
        }
        let source = if query.regex {
            query.text.clone()
        } else {
            regex::escape(&query.text)
        };
        let regex = RegexBuilder::new(&source)
            .case_insensitive(!query.case_sensitive)
            .multi_line(true)
            // The whole-file check sees `\r\n`: `$` holds before it too.
            .crlf(true)
            .size_limit(REGEX_BYTES)
            .dfa_size_limit(REGEX_BYTES)
            .build()
            .map_err(|error| anyhow!("Invalid regular expression: {}", regex_reason(&error)))?;
        Ok(Self {
            regex,
            whole_word: query.whole_word,
            include: globs(&query.include)?,
            exclude: globs(&query.exclude)?,
        })
    }

    /// Whether a listed path is searched: it matches `include` (when given)
    /// and not `exclude`.
    pub fn wants(&self, path: &[u8]) -> bool {
        self.include.as_ref().is_none_or(|g| g.is_match(path))
            && !self.exclude.as_ref().is_some_and(|g| g.is_match(path))
    }

    /// The matches on one line (without its line end), empty ones skipped and,
    /// for a whole word, those touching a letter, digit or `_`. Returns how
    /// many there are; at most `keep` of them are pushed to `ranges`.
    fn line(&self, line: &[u8], keep: usize, ranges: &mut Vec<[usize; 2]>) -> usize {
        let mut count = 0;
        let mut at = 0;
        while at <= line.len() {
            let Some(found) = self.regex.find_at(line, at) else {
                break;
            };
            let (start, end) = (found.start(), found.end());
            if start == end {
                at = next_char(line, end);
                continue;
            }
            if self.whole_word && !whole_word(line, start, end) {
                at = next_char(line, start);
                continue;
            }
            count += 1;
            if ranges.len() < keep {
                ranges.push([start, end]);
            }
            at = end;
        }
        count
    }
}

/// The regex crate's reason, without its picture of the pattern.
fn regex_reason(error: &regex::Error) -> String {
    let text = error.to_string();
    let last = text
        .lines()
        .rev()
        .find(|l| !l.trim().is_empty())
        .unwrap_or("");
    last.trim().trim_start_matches("error: ").to_owned()
}

/// Comma-separated globs as one path pattern, or None when there are none.
/// `*` is any run of bytes but `/`, `**` any run including `/`, `?` one byte
/// but `/`; anything else is literal (no braces or classes). A glob matches
/// a path, or a folder holding it. It may start at any folder unless it
/// starts with `./` or `/`, which anchor it at the root. ASCII case ignored.
fn globs(list: &str) -> Result<Option<Regex>> {
    let mut parts = Vec::new();
    for glob in list.split(',').map(str::trim).filter(|g| !g.is_empty()) {
        let (anchored, body) = match glob.strip_prefix("./").or_else(|| glob.strip_prefix('/')) {
            Some(rest) => (true, rest),
            None => (false, glob),
        };
        let body = body.trim_end_matches('/');
        let mut pattern = String::from(if anchored { "" } else { "(?:.*/)?" });
        let mut chars = body.chars().peekable();
        while let Some(c) = chars.next() {
            match c {
                '*' if chars.peek() == Some(&'*') => {
                    chars.next();
                    if chars.peek() == Some(&'/') {
                        chars.next();
                        pattern.push_str("(?:.*/)?");
                    } else {
                        pattern.push_str(".*");
                    }
                }
                '*' => pattern.push_str("[^/]*"),
                '?' => pattern.push_str("[^/]"),
                c => pattern.push_str(&regex::escape(c.encode_utf8(&mut [0; 4]))),
            }
        }
        if body.is_empty() {
            pattern = String::from(".*");
        } else {
            pattern.push_str("(?:/.*)?");
        }
        parts.push(pattern);
    }
    if parts.is_empty() {
        return Ok(None);
    }
    let source = format!("^(?:{})$", parts.join("|"));
    RegexBuilder::new(&source)
        .case_insensitive(true)
        .unicode(false)
        .dot_matches_new_line(true)
        .size_limit(REGEX_BYTES)
        .build()
        .map(Some)
        .map_err(|error| anyhow!("Invalid file pattern: {}", regex_reason(&error)))
}

fn is_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// Whether the match `start..end` is a whole word, as VS Code decides it: at
/// each edge, the character outside or the match's own character there isn't
/// part of a word (a letter, digit or `_`). Bytes that aren't UTF-8 aren't.
fn whole_word(line: &[u8], start: usize, end: usize) -> bool {
    let not_word = |c: Option<char>| !c.is_some_and(is_word);
    (not_word(char_before(line, start)) || not_word(char_at(line, start)))
        && (not_word(char_at(line, end)) || not_word(char_before(line, end)))
}

/// The character that ends just before `at`, if it is UTF-8.
fn char_before(line: &[u8], at: usize) -> Option<char> {
    let mut start = at;
    while start > 0 && at - start < 4 {
        start -= 1;
        if line[start] & 0xC0 != 0x80 {
            break;
        }
    }
    std::str::from_utf8(&line[start..at])
        .ok()?
        .chars()
        .next_back()
}

/// The character that starts at `at`, if it is UTF-8.
fn char_at(line: &[u8], at: usize) -> Option<char> {
    let length = match *line.get(at)? {
        0x00..=0x7F => 1,
        0xC0..=0xDF => 2,
        0xE0..=0xEF => 3,
        _ => 4,
    };
    std::str::from_utf8(line.get(at..at + length)?)
        .ok()?
        .chars()
        .next()
}

/// The offset after the character at `at` (one byte past the end at the end).
fn next_char(line: &[u8], at: usize) -> usize {
    let mut next = at + 1;
    while next < line.len() && line[next] & 0xC0 == 0x80 {
        next += 1;
    }
    next
}

/// One matching line: its 1-based number, a preview (lossy UTF-8 of the
/// line's bytes from `preview_start`, at most [`PREVIEW_BYTES`]) and the
/// matches' byte ranges in the line.
#[derive(Debug, PartialEq)]
pub struct Hit {
    pub line: usize,
    pub preview_start: usize,
    pub preview: String,
    pub ranges: Vec<[usize; 2]>,
}

/// One file's matching lines (at most the limit) and how many there are.
#[derive(Debug, Default, PartialEq)]
pub struct FileHits {
    pub hits: Vec<Hit>,
    pub line_count: usize,
}

/// Why a listed path wasn't searched, or what it held.
#[derive(Debug, PartialEq)]
enum Outcome {
    Hits(FileHits),
    NoMatch,
    Binary,
    TooLarge,
    Unreadable,
    /// Not a regular file (a link, a folder), or gone: not counted.
    Skipped,
}

fn preview(line: &[u8], first: usize) -> (usize, String) {
    let mut start = if line.len() <= PREVIEW_BYTES || first < PREVIEW_BYTES - PREVIEW_BEFORE {
        0
    } else {
        first - PREVIEW_BEFORE
    };
    while start > 0 && line[start] & 0xC0 == 0x80 {
        start -= 1;
    }
    // Leading indentation isn't worth the room.
    while start < first && matches!(line[start], b' ' | b'\t') {
        start += 1;
    }
    let mut end = (start + PREVIEW_BYTES).min(line.len());
    while end > start && end < line.len() && line[end] & 0xC0 == 0x80 {
        end -= 1;
    }
    (
        start,
        String::from_utf8_lossy(&line[start..end]).into_owned(),
    )
}

/// The matching lines of one file's bytes; `keep` bounds the lines returned.
fn search_bytes(bytes: &[u8], matcher: &Matcher, keep: usize) -> FileHits {
    let mut found = FileHits::default();
    let mut ranges = Vec::new();
    let (mut start, mut number) = (0, 1);
    while start < bytes.len() {
        let end = memchr::memchr(b'\n', &bytes[start..]).map_or(bytes.len(), |n| start + n);
        let mut line = &bytes[start..end];
        if line.last() == Some(&b'\r') {
            line = &line[..line.len() - 1];
        }
        ranges.clear();
        if matcher.line(line, RANGES_PER_LINE, &mut ranges) > 0 {
            found.line_count += 1;
            if found.hits.len() < keep {
                let (preview_start, preview) = preview(line, ranges[0][0]);
                found.hits.push(Hit {
                    line: number,
                    preview_start,
                    preview,
                    ranges: ranges.clone(),
                });
            }
        }
        start = end + 1;
        number += 1;
    }
    found
}

/// One listed path, read without following a link (its folders checked as
/// `files.read` checks them) and searched.
fn search_file(root: &Path, raw: &[u8], matcher: &Matcher, keep: usize) -> Outcome {
    let Ok(path) = files::resolve(root, raw) else {
        return Outcome::Skipped;
    };
    match path.symlink_metadata() {
        Ok(metadata) if metadata.is_file() => {
            if metadata.len() > FILE_BYTES {
                return Outcome::TooLarge;
            }
        }
        Ok(_) => return Outcome::Skipped,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Outcome::Skipped,
        Err(_) => return Outcome::Unreadable,
    }
    let mut bytes = Vec::new();
    let read = files::open_nofollow(&path).and_then(|file| {
        if !file.metadata()?.is_file() {
            return Err(std::io::Error::other("not a regular file"));
        }
        file.take(FILE_BYTES + 1).read_to_end(&mut bytes)
    });
    match read {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Outcome::Skipped,
        Err(_) => return Outcome::Unreadable,
        Ok(_) if bytes.len() as u64 > FILE_BYTES => return Outcome::TooLarge,
        Ok(_) => {}
    }
    if memchr::memchr(0, &bytes).is_some() {
        return Outcome::Binary;
    }
    // Most files hold no match at all: one pass over the whole file says so.
    if !matcher.regex.is_match(&bytes) {
        return Outcome::NoMatch;
    }
    let found = search_bytes(&bytes, matcher, keep);
    if found.line_count == 0 {
        Outcome::NoMatch
    } else {
        Outcome::Hits(found)
    }
}

/// Why a search ended before searching everything.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Stop {
    Limit,
    Time,
    Files,
    Size,
}

impl Stop {
    fn name(self) -> &'static str {
        match self {
            Stop::Limit => "limit",
            Stop::Time => "time",
            Stop::Files => "files",
            Stop::Size => "size",
        }
    }
}

/// What the workers found, by path index.
#[derive(Default)]
pub struct Found {
    pub files: BTreeMap<usize, FileHits>,
    pub searched: usize,
    binary: usize,
    too_large: usize,
    unreadable: usize,
    pub stop: Option<Stop>,
}

/// Searches `paths` (sorted) under `root` on up to [`WORKERS`] threads. Files
/// are claimed in order and every claimed file is finished, so what was
/// searched is always the first `searched` paths, and the first `limit`
/// matching lines in path order are exactly the ones returned: no result
/// depends on the threads' timing. `cancelled` is asked between files and
/// at least every 50 ms; a cancelled search fails.
pub fn search_paths(
    root: &Path,
    paths: &[Vec<u8>],
    matcher: &Matcher,
    limit: usize,
    deadline: Instant,
    cancelled: &dyn Fn() -> bool,
) -> Result<Found> {
    let next = AtomicUsize::new(0);
    let lines = AtomicUsize::new(0);
    let stop = AtomicBool::new(false);
    let found = Mutex::new(Found::default());
    let timed_out = AtomicBool::new(false);
    let workers = WORKERS
        .min(std::thread::available_parallelism().map_or(1, |n| n.get()))
        .min(paths.len().max(1));
    let (done, finished) = mpsc::channel::<()>();
    let delay = file_delay();
    std::thread::scope(|scope| {
        for _ in 0..workers {
            let done = done.clone();
            let (next, lines, stop, found, timed_out) = (&next, &lines, &stop, &found, &timed_out);
            scope.spawn(move || {
                while !stop.load(Ordering::SeqCst) {
                    if Instant::now() >= deadline {
                        timed_out.store(true, Ordering::SeqCst);
                        stop.store(true, Ordering::SeqCst);
                        break;
                    }
                    let index = next.fetch_add(1, Ordering::SeqCst);
                    let Some(raw) = paths.get(index) else {
                        break;
                    };
                    if let Some(delay) = delay {
                        std::thread::sleep(delay);
                    }
                    let outcome = search_file(root, raw, matcher, limit);
                    let mut found = found.lock().unwrap_or_else(|p| p.into_inner());
                    found.searched += 1;
                    match outcome {
                        Outcome::Hits(hits) => {
                            let total = lines.fetch_add(hits.line_count, Ordering::SeqCst)
                                + hits.line_count;
                            found.files.insert(index, hits);
                            if total >= limit {
                                stop.store(true, Ordering::SeqCst);
                            }
                        }
                        Outcome::Binary => found.binary += 1,
                        Outcome::TooLarge => found.too_large += 1,
                        Outcome::Unreadable => found.unreadable += 1,
                        Outcome::NoMatch | Outcome::Skipped => {}
                    }
                }
                let _ = done.send(());
            });
        }
        drop(done);
        // The workers ask the deadline and the shared flag; only this thread
        // can ask the job's own cancellation (`inspection`'s is per thread).
        let mut ended = 0;
        while ended < workers {
            match finished.recv_timeout(Duration::from_millis(50)) {
                Ok(()) => ended += 1,
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
            if cancelled() {
                stop.store(true, Ordering::SeqCst);
            }
        }
    });
    if cancelled() {
        bail!("Search stopped: a newer search or the runtime's shutdown replaced it");
    }
    let mut found = found.into_inner().unwrap_or_else(|p| p.into_inner());
    let total: usize = found.files.values().map(|f| f.line_count).sum();
    found.stop = if total >= limit && found.searched < paths.len() || total > limit {
        Some(Stop::Limit)
    } else if timed_out.load(Ordering::SeqCst) && found.searched < paths.len() {
        Some(Stop::Time)
    } else {
        None
    };
    Ok(found)
}

/// The reply: files in path order with their lines, up to `limit` lines and
/// the reply budget in all.
fn reply(
    root: &Path,
    paths: &[Vec<u8>],
    mut found: Found,
    limit: usize,
    listed: Option<Stop>,
) -> Value {
    let mut files = Vec::new();
    let (mut lines, mut budget) = (0usize, 0usize);
    let (file_count, line_count) = (
        found.files.len(),
        found.files.values().map(|f| f.line_count).sum::<usize>(),
    );
    let mut stop = found.stop.or(listed);
    'files: for (index, file) in std::mem::take(&mut found.files) {
        let raw = &paths[index];
        let path = String::from_utf8_lossy(raw);
        budget += 2 * files::json_len(&path) + 96;
        let mut entries = Vec::new();
        for hit in file.hits {
            budget += files::json_len(&hit.preview) + 64 + 24 * hit.ranges.len();
            if lines >= limit || budget > REPLY_BUDGET {
                stop = Some(if lines >= limit {
                    Stop::Limit
                } else {
                    Stop::Size
                });
                if !entries.is_empty() {
                    files.push(file_json(raw, &path, entries, file.line_count));
                }
                break 'files;
            }
            lines += 1;
            entries.push(json!({
                "line": hit.line,
                "preview_start": hit.preview_start,
                "preview": hit.preview,
                "ranges": hit.ranges,
            }));
        }
        files.push(file_json(raw, &path, entries, file.line_count));
    }
    json!({
        "root_path": root.to_string_lossy(),
        "files": files,
        "file_count": file_count,
        "line_count": line_count,
        "searched": found.searched,
        "skipped": {
            "binary": found.binary,
            "too_large": found.too_large,
            "unreadable": found.unreadable,
        },
        "truncated": stop.is_some(),
        "stopped": stop.map(Stop::name),
        "observed_at": crate::protocol::now(),
    })
}

fn file_json(raw: &[u8], path: &str, lines: Vec<Value>, line_count: usize) -> Value {
    json!({
        "id": STANDARD.encode(raw),
        "path": path,
        "lines": lines,
        "line_count": line_count,
    })
}

/// A pause before each file, so a test can hold a search open: a debug
/// runtime takes `ATLAS_FILES_SEARCH_FILE_DELAY_MS` (at most a second).
fn file_delay() -> Option<Duration> {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_FILES_SEARCH_FILE_DELAY_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return Some(Duration::from_millis(ms.min(1_000)));
    }
    None
}

/// The scan limit; a debug runtime takes `ATLAS_FILES_SEARCH_SCAN_LIMIT` so a
/// test can reach it without 250,000 files.
fn scan_limit() -> usize {
    #[cfg(debug_assertions)]
    if let Some(limit) = std::env::var("ATLAS_FILES_SEARCH_SCAN_LIMIT")
        .ok()
        .and_then(|v| v.parse::<usize>().ok())
    {
        return limit.clamp(1, PATHS);
    }
    PATHS
}

/// `files.search` (FF1): the lines of the root's listed files that match.
/// `cancelled` is the lane's: a newer search, or shutdown.
pub fn search(root: Root, query: Query, cancelled: &dyn Fn() -> bool) -> Result<Value> {
    if query.limit == 0 || query.limit > MAX_LIMIT {
        bail!("limit must be between 1 and {MAX_LIMIT}");
    }
    let matcher = Matcher::new(&query)?;
    let started = Instant::now();
    let deadline = started + Duration::from_secs(SECONDS);
    let git = root.reader(deadline + Duration::from_secs(2))?;
    let limit_paths = scan_limit();
    let mut paths: Vec<Vec<u8>> = Vec::new();
    let mut listed = None;
    let args = [
        "ls-files",
        "-z",
        "--cached",
        "--others",
        "--exclude-standard",
    ];
    git.records(&args, None, 64 * 1024, SECONDS + 2, &mut |path| {
        // Nested repositories end in `/`; nothing inside `.git` is read.
        if path.is_empty()
            || path.ends_with(b"/")
            || path.split(|b| *b == b'/').any(files::is_dot_git)
        {
            return true;
        }
        // Asked of every listed path, kept or not: a stopped or late search
        // ends here even while a filter keeps nothing.
        if Instant::now() >= deadline || cancelled() {
            listed = Some(Stop::Time);
            return false;
        }
        if !matcher.wants(path) {
            return true;
        }
        if paths.len() >= limit_paths {
            listed = Some(Stop::Files);
            return false;
        }
        paths.push(path.to_vec());
        true
    })?;
    // Unmerged paths are listed once per stage; untracked ones come after.
    paths.sort_unstable();
    paths.dedup();
    let found = search_paths(
        &git.root,
        &paths,
        &matcher,
        query.limit,
        deadline,
        cancelled,
    )?;
    Ok(reply(&git.root, &paths, found, query.limit, listed))
}

#[cfg(test)]
#[path = "search_tests.rs"]
mod tests;
