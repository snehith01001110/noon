//! FV1: read-only browsing of a task's workspace or a project's checkout
//! (`files.list`, `files.read`). Never writes, never follows a link, never
//! opens anything but a regular file, never reads inside `.git`. Writing is
//! `file_write` (ED0); `files.read` gives it the digest and stamp it checks.
use crate::{
    database::Session,
    review::{self, GitReader},
};
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Serialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::{CStr, OsStr, OsString},
    fs::{File, Metadata, OpenOptions},
    io::{self, Read},
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
        io::FromRawFd,
    },
    path::{Component, Path, PathBuf},
    time::{Duration, Instant},
};

/// What a file was when read (ED0): its identity, size, times and mode, as
/// `files.read` and `files.write` report them. A write compares content by
/// digest; the stamp is for the app to notice a change cheaply.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
pub(crate) struct FileStamp {
    pub dev: u64,
    pub ino: u64,
    pub size: u64,
    pub mtime: (i64, i64),
    pub ctime: (i64, i64),
    pub mode: u32,
}
impl FileStamp {
    pub(crate) fn of(m: &Metadata) -> Self {
        Self {
            dev: m.dev(),
            ino: m.ino(),
            size: m.len(),
            mtime: (m.mtime(), m.mtime_nsec()),
            ctime: (m.ctime(), m.ctime_nsec()),
            mode: m.mode(),
        }
    }
    pub(crate) fn of_stat(st: &libc::stat) -> Self {
        Self {
            dev: st.st_dev as u64,
            ino: st.st_ino,
            size: st.st_size as u64,
            mtime: (st.st_mtime, st.st_mtime_nsec),
            ctime: (st.st_ctime, st.st_ctime_nsec),
            mode: u32::from(st.st_mode),
        }
    }
}

/// Lowercase hex SHA-256 of `bytes`: the digest `files.read` reports and
/// `files.write` compares.
pub(crate) fn digest(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// Opens folder `name` inside `at` (or the absolute path `name` when `at` is
/// None) with `O_DIRECTORY | O_NOFOLLOW`, so a link is never followed even if
/// a folder is swapped for one meanwhile. The error names why: `missing`,
/// `parent_link`, `parent_not_folder` or `unreadable`.
pub(crate) fn open_folder_at(at: Option<&File>, name: &CStr) -> Result<File, &'static str> {
    use std::os::unix::io::AsRawFd;
    let flags = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    let fd = unsafe {
        match at {
            Some(dir) => libc::openat(dir.as_raw_fd(), name.as_ptr(), flags),
            None => libc::open(name.as_ptr(), flags),
        }
    };
    if fd >= 0 {
        return Ok(unsafe { File::from_raw_fd(fd) });
    }
    Err(match io::Error::last_os_error().raw_os_error() {
        Some(libc::ENOENT) => "missing",
        // macOS reports a link opened with O_DIRECTORY as ENOTDIR: look.
        Some(libc::ELOOP | libc::ENOTDIR) => {
            let mut stat: libc::stat = unsafe { std::mem::zeroed() };
            let at = at.map_or(libc::AT_FDCWD, |dir| dir.as_raw_fd());
            let linked =
                unsafe { libc::fstatat(at, name.as_ptr(), &mut stat, libc::AT_SYMLINK_NOFOLLOW) }
                    == 0
                    && stat.st_mode & libc::S_IFMT == libc::S_IFLNK;
            if linked {
                "parent_link"
            } else {
                "parent_not_folder"
            }
        }
        _ => "unreadable",
    })
}

/// The most entries one `files.list` reply holds, and its default.
pub const LIST_LIMIT: usize = 2000;
/// Children of one folder collected before the listing stops (truncated).
const CHILDREN_LIMIT: usize = 100_000;
/// Text returned by `files.read`, and the image size returned as base64.
const TEXT_LIMIT: usize = 2 * 1024 * 1024;
const IMAGE_LIMIT: usize = 4 * 1024 * 1024;
/// The app refuses a reply line over 8 MiB (`LineFramer`) and disconnects,
/// so a reply's variable part, as JSON, stays under this budget: escaping
/// can make a control byte six bytes (`\u0001`) and invalid UTF-8 three.
const REPLY_BUDGET: usize = 6 * 1024 * 1024;
/// Fixed fields of one listing entry beyond its id, name and path, as JSON.
const ENTRY_OVERHEAD: usize = 160;
// An image's base64 (4/3 of its bytes) fits the budget.
const _: () = assert!(IMAGE_LIMIT.div_ceil(3) * 4 < REPLY_BUDGET);
// A highlighted reply: its text (at most six bytes of JSON a byte) and its
// packed spans as base64 (4/3 of 9 bytes a span) stay under the app's 8 MiB
// line.
const _: () = assert!(
    crate::highlight::TEXT_LIMIT * 6
        + (crate::highlight::SPAN_LIMIT * crate::highlight::SPAN_BYTES).div_ceil(3) * 4
        + 64 * 1024
        < 8 * 1024 * 1024
);
const LIST_SECONDS: u64 = 10;
const STATUS_SECONDS: u64 = 8;
const IMAGE_EXTENSIONS: [&str; 9] = [
    "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico",
];
const NOT_FOUND: &str = "File not found; refresh the list";

/// The path of raw `relative` under `root`, each parent a real folder (never a
/// link), so a symlink never leads out of `root`. Every component must be a
/// plain name: no `..`, no root, no `.` prefix. The last component may be
/// anything, including a link; it is not followed.
pub fn resolve(root: &Path, raw: &[u8]) -> Result<PathBuf> {
    let relative = Path::new(OsStr::from_bytes(raw));
    let mut path = root.to_path_buf();
    let components: Vec<_> = relative.components().collect();
    for (i, part) in components.iter().enumerate() {
        let Component::Normal(part) = part else {
            bail!("Invalid relative path");
        };
        path.push(part);
        let metadata = path.symlink_metadata()?;
        if i + 1 < components.len() && !metadata.is_dir() {
            bail!("File's parent changed; refresh the review");
        }
    }
    Ok(path)
}

/// Opens `path` for reading without following a link or blocking on a FIFO or
/// device.
pub fn open_nofollow(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
}

/// A regular file under `root` (see `resolve`), opened without following a
/// link or blocking on a FIFO or device.
pub fn open_regular(root: &Path, raw: &[u8]) -> Result<File> {
    let file = open_nofollow(&resolve(root, raw)?)?;
    if !file.metadata()?.is_file() {
        bail!("Not a regular file");
    }
    Ok(file)
}

/// Whether one path component is Git's own folder. macOS folders ignore case,
/// so `.GIT` is the same folder.
pub(crate) fn is_dot_git(name: &[u8]) -> bool {
    name.eq_ignore_ascii_case(b".git")
}

/// The raw relative path an `id` names (standard base64 of its bytes, like
/// `ChangedFile.id`), checked byte by byte: not empty, no NUL, not absolute,
/// no empty, `.` or `..` component, and nothing named `.git`.
pub fn decode_id(id: &str) -> Result<Vec<u8>> {
    let raw = STANDARD
        .decode(id)
        .ok()
        .context("Invalid file identifier")?;
    validate_relative(&raw)?;
    Ok(raw)
}

fn validate_relative(raw: &[u8]) -> Result<()> {
    if raw.is_empty() || raw.contains(&0) || raw.len() > 4096 {
        bail!("Invalid file identifier");
    }
    for part in raw.split(|b| *b == b'/') {
        if part.is_empty() || part == b"." || part == b".." {
            bail!("Invalid file identifier");
        }
        if is_dot_git(part) {
            bail!("Files inside .git are not shown");
        }
    }
    Ok(())
}

fn is_not_found(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<io::Error>()
        .is_some_and(|e| e.kind() == io::ErrorKind::NotFound)
}

/// What a `files.list` or `files.read` reads: a task's workspace (with the
/// review's statuses) or a project's checkout.
pub enum Root {
    Session {
        session: Box<Session>,
        common: PathBuf,
        project_root: PathBuf,
    },
    Project {
        path: PathBuf,
        common: PathBuf,
    },
}

impl Root {
    /// A reader for the root's repository, verified to be its own top level and
    /// to share the registered common directory.
    pub(crate) fn reader(&self, deadline: Instant) -> Result<GitReader> {
        let (path, common) = match self {
            Root::Session {
                session, common, ..
            } => {
                let workspace = Path::new(&session.workspace);
                if !workspace.is_dir() {
                    bail!("The task's workspace no longer exists");
                }
                (workspace, common)
            }
            Root::Project { path, common } => {
                if !path.is_dir() {
                    bail!("The project folder no longer exists");
                }
                (path.as_path(), common)
            }
        };
        let git = GitReader::until(path, deadline)?;
        review::verify_identity(&git, common)
            .context("The folder's repository changed; refresh the project")?;
        Ok(git)
    }
}

/// One `ls-files` query and what it marks on each child it lists.
type Query = (Vec<OsString>, fn(&mut Child));

#[derive(Default)]
struct Child {
    tracked: bool,
    untracked: bool,
    ignored: bool,
    /// Git listed a deeper path under it.
    folder: bool,
}

#[derive(Serialize)]
struct Entry {
    id: String,
    name: String,
    path: String,
    kind: &'static str,
    size: Option<u64>,
    tracked: bool,
    ignored: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    status: Option<String>,
    #[serde(skip)]
    raw: Vec<u8>,
}

fn kind_of(metadata: &Metadata) -> &'static str {
    let kind = metadata.file_type();
    if kind.is_symlink() {
        "symlink"
    } else if kind.is_dir() {
        "dir"
    } else if kind.is_file() {
        "file"
    } else {
        "other"
    }
}

/// Collects the children of `prefix` (`dir/`, or empty for the root) from Git's
/// listing records.
struct Collector<'a> {
    prefix: &'a [u8],
    children: BTreeMap<Vec<u8>, Child>,
    overflow: bool,
    /// Set while reading the ignored listing: a record naming the listed folder
    /// itself, or one of its parents, means the whole folder is ignored.
    detect_whole: bool,
    whole: bool,
}

impl Collector<'_> {
    /// Adds one record; false once the children limit is reached.
    fn add(&mut self, record: &[u8], set: fn(&mut Child)) -> bool {
        let Some(rest) = record.strip_prefix(self.prefix) else {
            // `--directory` names an ignored parent folder of the listed one.
            if self.detect_whole && record.ends_with(b"/") && self.prefix.starts_with(record) {
                self.whole = true;
            }
            return true;
        };
        if rest.is_empty() {
            self.whole |= self.detect_whole;
            return true;
        }
        let (name, deeper) = match rest.iter().position(|b| *b == b'/') {
            Some(end) => (&rest[..end], true),
            None => (rest, false),
        };
        if name.is_empty() || is_dot_git(name) {
            return true;
        }
        if !self.children.contains_key(name) {
            if self.children.len() >= CHILDREN_LIMIT {
                self.overflow = true;
                return false;
            }
            self.children.insert(name.to_vec(), Child::default());
        }
        let child = self.children.get_mut(name).unwrap();
        child.folder |= deeper;
        set(child);
        true
    }
}

/// The two letters `git status --short` prints for a reviewed file, the way
/// the app's `ChangedFile.shortStatus` does; None when only committed.
fn short_status(file: &review::ChangedFile) -> Option<String> {
    let letters = match file.status.as_str() {
        "U" => "UU".to_owned(),
        "?" => "??".to_owned(),
        _ => format!(
            "{}{}",
            file.index_status.as_deref().unwrap_or(" "),
            file.worktree_status.as_deref().unwrap_or(" ")
        ),
    };
    (letters.trim() != "").then_some(letters)
}

/// The review's statuses by raw path, for a task's workspace; None when the
/// review fails or runs out of time.
fn statuses(root: &Root) -> Option<BTreeMap<Vec<u8>, String>> {
    let Root::Session {
        session,
        common,
        project_root,
    } = root
    else {
        return None;
    };
    let deadline = Instant::now() + Duration::from_secs(STATUS_SECONDS);
    let review = review::Review::until((**session).clone(), common, project_root, deadline).ok()?;
    let mut statuses = BTreeMap::new();
    for file in review.files().ok()? {
        let Some(letters) = short_status(&file) else {
            continue;
        };
        let untracked = file.id.starts_with("untracked:");
        let Ok(raw) = STANDARD.decode(file.id.strip_prefix("untracked:").unwrap_or(&file.id))
        else {
            continue;
        };
        // A staged deletion and an untracked replacement share a path: the
        // tracked change wins.
        if untracked {
            statuses.entry(raw).or_insert(letters);
        } else {
            statuses.insert(raw, letters);
        }
    }
    Some(statuses)
}

/// `files.list`: the entries one level under `dir_id` ("" for the root).
/// With `with_status` false the task's review isn't run, so no entry carries
/// `status` (the app takes the letters from the Changes it already polls).
pub fn list(
    root: Root,
    dir_id: &str,
    limit: usize,
    include_ignored: bool,
    with_status: bool,
) -> Result<Value> {
    if limit == 0 || limit > LIST_LIMIT {
        bail!("limit must be between 1 and {LIST_LIMIT}");
    }
    let deadline = Instant::now() + Duration::from_secs(LIST_SECONDS);
    let git = root.reader(deadline)?;
    let dir: Vec<u8> = if dir_id.is_empty() {
        Vec::new()
    } else {
        decode_id(dir_id)?
    };
    let folder = if dir.is_empty() {
        git.root.clone()
    } else {
        let path = resolve(&git.root, &dir).map_err(|error| {
            if is_not_found(&error) {
                anyhow::anyhow!("Folder not found; refresh the list")
            } else {
                error
            }
        })?;
        if !path.symlink_metadata()?.is_dir() {
            bail!("Not a folder; refresh the list");
        }
        path
    };
    let mut prefix = dir.clone();
    if !prefix.is_empty() {
        prefix.push(b'/');
    }
    let mut collector = Collector {
        prefix: &prefix,
        children: BTreeMap::new(),
        overflow: false,
        detect_whole: false,
        whole: false,
    };
    let listing = |extra: &[&str]| -> Vec<OsString> {
        let mut args: Vec<OsString> = vec!["ls-files".into(), "-z".into()];
        args.extend(extra.iter().map(OsString::from));
        args.push("--".into());
        if !dir.is_empty() {
            args.push(OsStr::from_bytes(&dir).to_owned());
        }
        args
    };
    let mut queries: Vec<Query> = vec![
        (listing(&["--cached"]), |c| c.tracked = true),
        (listing(&["--others", "--exclude-standard"]), |c| {
            c.untracked = true
        }),
    ];
    if include_ignored {
        // Ignored folders collapse to one record each.
        queries.push((
            listing(&["--others", "--ignored", "--exclude-standard", "--directory"]),
            |c| c.ignored = true,
        ));
    }
    for (args, set) in queries {
        crate::inspection::check_cancelled()?;
        collector.detect_whole = args.iter().any(|a| a == "--ignored");
        let complete = git.records(&args, None, 64 * 1024, LIST_SECONDS, &mut |record| {
            collector.add(record, set)
        })?;
        if !complete {
            break;
        }
    }
    // Inside an ignored folder everything untracked is ignored; Git lists it
    // only as that folder, so read the folder itself (never following links).
    if include_ignored && collector.whole && !collector.overflow {
        for item in std::fs::read_dir(&folder)? {
            crate::inspection::check_cancelled()?;
            let name = item?.file_name();
            let mut record = prefix.clone();
            record.extend_from_slice(name.as_bytes());
            if !collector.add(&record, |c| {
                if !c.tracked {
                    c.ignored = true
                }
            }) {
                break;
            }
        }
    }
    let overflow = collector.overflow;
    let mut entries: Vec<Entry> = collector
        .children
        .into_iter()
        .map(|(name, child)| {
            let mut raw = prefix.clone();
            raw.extend_from_slice(&name);
            let metadata = folder.join(OsStr::from_bytes(&name)).symlink_metadata();
            let (kind, size) = match &metadata {
                Ok(metadata) => (
                    kind_of(metadata),
                    (!metadata.is_dir()).then_some(metadata.len()),
                ),
                // Tracked and deleted from the working tree.
                Err(_) => (if child.folder { "dir" } else { "file" }, None),
            };
            Entry {
                id: STANDARD.encode(&raw),
                name: String::from_utf8_lossy(&name).into_owned(),
                path: String::from_utf8_lossy(&raw).into_owned(),
                kind,
                size,
                tracked: child.tracked,
                ignored: child.ignored && !child.tracked && !child.untracked,
                status: None,
                raw,
            }
        })
        .collect();
    entries.sort_by(|a, b| {
        (a.kind != "dir")
            .cmp(&(b.kind != "dir"))
            .then_with(|| a.raw.cmp(&b.raw))
    });
    let mut truncated = overflow || entries.len() > limit;
    entries.truncate(limit);
    // Names with control characters grow sixfold as JSON: stop at the budget.
    let mut total = 0usize;
    if let Some(fits) = entries.iter().position(|entry| {
        total +=
            json_len(&entry.id) + json_len(&entry.name) + json_len(&entry.path) + ENTRY_OVERHEAD;
        total > REPLY_BUDGET
    }) {
        entries.truncate(fits);
        truncated = true;
    }
    if with_status && !entries.is_empty() {
        if let Some(statuses) = statuses(&root) {
            let changed_folders: BTreeSet<&[u8]> = statuses
                .keys()
                .filter_map(|path| {
                    let rest = path.strip_prefix(prefix.as_slice())?;
                    let end = rest.iter().position(|b| *b == b'/')?;
                    Some(&path[..prefix.len() + end])
                })
                .collect();
            for entry in &mut entries {
                entry.status = statuses.get(&entry.raw).cloned().or_else(|| {
                    changed_folders
                        .contains(entry.raw.as_slice())
                        .then(|| "M".to_owned())
                });
            }
        }
    }
    Ok(json!({
        "root_path": git.root.to_string_lossy(),
        "dir": dir_id,
        "entries": entries,
        "truncated": truncated,
        "observed_at": crate::protocol::now(),
    }))
}

/// Cuts `bytes` (over the limit) back to the last line end, or, with no line
/// end, to the last whole UTF-8 character.
fn cut_text(bytes: &mut Vec<u8>, limit: usize) {
    bytes.truncate(limit);
    if let Some(end) = bytes.iter().rposition(|b| *b == b'\n') {
        bytes.truncate(end + 1);
        return;
    }
    // Back up over at most three continuation bytes to the start of the
    // character they belong to, and drop it if it is incomplete.
    let mut start = bytes.len();
    while start > 0 && bytes.len() - start < 4 && bytes[start - 1] & 0xC0 == 0x80 {
        start -= 1;
    }
    if start > 0 {
        let lead = bytes[start - 1];
        let width = match lead {
            0x00..=0x7F => 1,
            0xC0..=0xDF => 2,
            0xE0..=0xEF => 3,
            0xF0..=0xF7 => 4,
            _ => 1,
        };
        if bytes.len() - (start - 1) < width {
            bytes.truncate(start - 1);
        }
    }
}

/// The length of `c` inside a JSON string as serde_json writes it.
fn json_char_len(c: char) -> usize {
    match c {
        '"' | '\\' | '\n' | '\r' | '\t' | '\u{8}' | '\u{c}' => 2,
        c if (c as u32) < 0x20 => 6,
        c => c.len_utf8(),
    }
}

/// The length of `text` as a JSON string, quotes included.
pub(crate) fn json_len(text: &str) -> usize {
    2 + text.chars().map(json_char_len).sum::<usize>()
}

/// Cuts `text` so it is at most `budget` bytes as a JSON string, back to the
/// last line end within it (or a whole character); true when it was cut.
fn fit_json(text: &mut String, budget: usize) -> bool {
    let mut total = 2;
    let Some((end, _)) = text.char_indices().find(|(_, c)| {
        total += json_char_len(*c);
        total > budget
    }) else {
        return false;
    };
    let cut = text[..end].rfind('\n').map_or(end, |line| line + 1);
    text.truncate(cut);
    true
}

fn line_count(text: &str) -> usize {
    text.bytes().filter(|b| *b == b'\n').count()
        + usize::from(!text.is_empty() && !text.ends_with('\n'))
}

fn is_image(raw: &[u8]) -> bool {
    let name = raw.rsplit(|b| *b == b'/').next().unwrap_or(raw);
    let Some(dot) = name.iter().rposition(|b| *b == b'.') else {
        return false;
    };
    let extension = &name[dot + 1..];
    IMAGE_EXTENSIONS
        .iter()
        .any(|known| extension.eq_ignore_ascii_case(known.as_bytes()))
}

/// `files.find`'s default and largest number of matches.
pub const FIND_LIMIT: usize = 20;
const FIND_MAX: usize = 50;
/// Paths scored before a search stops (`truncated`), and its time.
const FIND_PATHS: usize = 250_000;
const FIND_SECONDS: u64 = 10;
const FIND_QUERY_BYTES: usize = 256;
/// Above this many query × path bytes a path is scored on its first match
/// only, so one long path never costs a full alignment.
const FIND_ALIGN_CELLS: usize = 1 << 16;

/// The scan limit; a debug runtime takes `ATLAS_FILES_FIND_SCAN_LIMIT` so a
/// test can reach it without 250,000 files.
fn find_scan_limit() -> usize {
    #[cfg(debug_assertions)]
    if let Some(limit) = std::env::var("ATLAS_FILES_FIND_SCAN_LIMIT")
        .ok()
        .and_then(|v| v.parse::<usize>().ok())
    {
        return limit.clamp(1, FIND_PATHS);
    }
    FIND_PATHS
}

/// Points for matching query byte at `j` of `path`, beyond the base 16: 48 at
/// the start of the file name, 24 at the start of a word (the path's start,
/// after `/`, `_`, `-`, `.` or a space, or a lowercase-to-uppercase step).
fn find_bonus(path: &[u8], name_start: usize, j: usize) -> i64 {
    if j == name_start {
        48
    } else if j == 0
        || matches!(path[j - 1], b'/' | b'_' | b'-' | b'.' | b' ')
        || (path[j - 1].is_ascii_lowercase() && path[j].is_ascii_uppercase())
    {
        24
    } else {
        0
    }
}

/// The best score of `query` (ASCII-lowercased, no spaces) as a subsequence of
/// `path`, ASCII case ignored; None when it isn't one. Each matched byte scores
/// 16, plus [`find_bonus`], plus 24 when it directly follows the previous
/// match; the path's length in bytes is subtracted.
pub(crate) fn find_score(query: &[u8], path: &[u8]) -> Option<i64> {
    let (n, m) = (query.len(), path.len());
    // Reject quickly: the greedy first match.
    let mut first = Vec::with_capacity(n);
    let mut q = 0;
    for (j, b) in path.iter().enumerate() {
        if q < n && b.to_ascii_lowercase() == query[q] {
            first.push(j);
            q += 1;
        }
    }
    if q < n {
        return None;
    }
    let name_start = path
        .iter()
        .rposition(|b| *b == b'/')
        .map_or(0, |slash| slash + 1);
    let length = m as i64;
    if n.saturating_mul(m) > FIND_ALIGN_CELLS {
        let mut score = 0;
        for (i, &j) in first.iter().enumerate() {
            score += 16 + find_bonus(path, name_start, j);
            if i > 0 && first[i - 1] + 1 == j {
                score += 24;
            }
        }
        return Some(score - length);
    }
    // best[j]: the best score of query[..=i] with query[i] matched at j.
    const NONE: i64 = i64::MIN / 2;
    let mut previous = vec![NONE; m];
    let mut current = vec![NONE; m];
    for (i, &wanted) in query.iter().enumerate() {
        let mut before = NONE;
        for j in 0..m {
            current[j] = NONE;
            if i > 0 && j >= 2 {
                before = before.max(previous[j - 2]);
            }
            if path[j].to_ascii_lowercase() != wanted {
                continue;
            }
            let points = 16 + find_bonus(path, name_start, j);
            current[j] = if i == 0 {
                points
            } else {
                let consecutive = if j >= 1 && previous[j - 1] > NONE {
                    previous[j - 1] + 24
                } else {
                    NONE
                };
                let base = consecutive.max(before);
                if base > NONE {
                    base + points
                } else {
                    NONE
                }
            };
        }
        std::mem::swap(&mut previous, &mut current);
    }
    previous
        .into_iter()
        .max()
        .filter(|best| *best > NONE)
        .map(|best| best - length)
}

/// Best first: score, then the shorter path, then raw bytes.
fn find_order(a: &(i64, Vec<u8>), b: &(i64, Vec<u8>)) -> std::cmp::Ordering {
    b.0.cmp(&a.0)
        .then_with(|| a.1.len().cmp(&b.1.len()))
        .then_with(|| a.1.cmp(&b.1))
}

/// `files.find` (WB0): Go to File. The listed paths (tracked, and untracked
/// that aren't ignored, as `files.list` lists them) whose bytes hold the
/// query as a subsequence, ASCII case ignored and spaces in the query
/// skipped, best first.
pub fn find(root: Root, query: &str, limit: usize) -> Result<Value> {
    if limit == 0 || limit > FIND_MAX {
        bail!("limit must be between 1 and {FIND_MAX}");
    }
    if query.is_empty() || query.len() > FIND_QUERY_BYTES || query.contains('\0') {
        bail!("query must be 1-{FIND_QUERY_BYTES} bytes");
    }
    let wanted: Vec<u8> = query
        .bytes()
        .filter(|b| !b.is_ascii_whitespace())
        .map(|b| b.to_ascii_lowercase())
        .collect();
    if wanted.is_empty() {
        bail!("query must name at least one character");
    }
    let started = Instant::now();
    let stop = started + Duration::from_secs(FIND_SECONDS);
    // Git's own deadline is later, so the search's stops it first.
    let git = root.reader(stop + Duration::from_secs(2))?;
    let scan_limit = find_scan_limit();
    let (mut scanned, mut matched, mut truncated) = (0usize, 0usize, false);
    let mut best: Vec<(i64, Vec<u8>)> = Vec::new();
    let mut previous: Vec<u8> = Vec::new();
    let args = [
        "ls-files",
        "-z",
        "--cached",
        "--others",
        "--exclude-standard",
    ];
    git.records(&args, None, 64 * 1024, FIND_SECONDS + 2, &mut |path| {
        // Unmerged paths are listed once per stage; nested repositories end in `/`.
        if path.is_empty() || path == previous.as_slice() || path.ends_with(b"/") {
            return true;
        }
        previous.clear();
        previous.extend_from_slice(path);
        if path.split(|b| *b == b'/').any(is_dot_git) {
            return true;
        }
        if scanned >= scan_limit || Instant::now() >= stop {
            truncated = true;
            return false;
        }
        scanned += 1;
        if let Some(score) = find_score(&wanted, path) {
            matched += 1;
            best.push((score, path.to_vec()));
            if best.len() >= 4 * limit {
                best.sort_by(find_order);
                best.truncate(limit);
            }
        }
        true
    })?;
    best.sort_by(find_order);
    best.truncate(limit);
    let matches: Vec<Value> = best
        .into_iter()
        .map(|(score, raw)| {
            let kind = resolve(&git.root, &raw)
                .and_then(|path| Ok(path.symlink_metadata()?))
                .map_or("file", |metadata| kind_of(&metadata));
            json!({
                "id": STANDARD.encode(&raw),
                "path": String::from_utf8_lossy(&raw),
                "kind": kind,
                "score": score,
            })
        })
        .collect();
    Ok(json!({
        "root_path": git.root.to_string_lossy(),
        "matches": matches,
        "scanned": scanned,
        "matched": matched,
        "truncated": truncated,
        "observed_at": crate::protocol::now(),
    }))
}

/// `files.read`: one file's content, read without following a link; with
/// `highlight` (HL0), a text file of a known language also gets its spans.
pub fn read(root: Root, id: &str, highlight: bool) -> Result<Value> {
    let raw = decode_id(id)?;
    let git = root.reader(Instant::now() + Duration::from_secs(LIST_SECONDS))?;
    let mut reply = read_at(&git.root, id, &raw)?;
    if highlight {
        add_highlights(&mut reply, &raw);
    }
    Ok(reply)
}

/// HL0: `language`, `highlights` and `highlights_truncated` on a text reply
/// whose extension names a known language. Spans need the exact file (not
/// cut, not lossy) of at most 512 KiB; otherwise there are none and
/// `highlights_truncated` is true. Offsets are into the file's bytes, which
/// are `content`'s UTF-8 (a byte-order mark included).
pub(crate) fn add_highlights(reply: &mut Value, raw: &[u8]) {
    use crate::highlight::{self, Highlights, Language};
    let Some(language) = Language::of_path(raw) else {
        return;
    };
    if reply["kind"] != "text" {
        return;
    }
    let exact = reply["truncated"] == false && reply["lossy"] == false;
    // A query that failed to compile (never in tests) colours nothing.
    let found = match reply["content"].as_str() {
        Some(text) if exact => highlight::highlight(language, text.as_bytes())
            .unwrap_or_else(|_| Highlights::incomplete()),
        _ => Highlights::incomplete(),
    };
    reply["language"] = json!(language.name());
    reply["highlights"] = json!(found.spans_base64());
    reply["highlights_truncated"] = json!(found.truncated);
}

/// HL0: `files.highlight`: spans for text the app holds (an edited buffer).
pub fn highlight(language: &str, content: &str) -> Result<Value> {
    use crate::highlight::{self, Language};
    let Some(language) = Language::from_name(language) else {
        bail!("Unknown highlight language");
    };
    let found = highlight::highlight(language, content.as_bytes()).map_err(anyhow::Error::msg)?;
    Ok(json!({
        "language": language.name(),
        "highlights": found.spans_base64(),
        "highlights_truncated": found.truncated,
        "observed_at": crate::protocol::now(),
    }))
}

pub(crate) fn read_at(root: &Path, id: &str, raw: &[u8]) -> Result<Value> {
    let not_found = |error: anyhow::Error| {
        if is_not_found(&error) {
            anyhow::anyhow!(NOT_FOUND)
        } else {
            error
        }
    };
    let path = resolve(root, raw).map_err(not_found)?;
    let metadata = path.symlink_metadata().map_err(|e| not_found(e.into()))?;
    let mut reply = json!({
        "id": id,
        "path": String::from_utf8_lossy(raw),
        "size": metadata.len(),
        "truncated": false,
        "lossy": false,
        "observed_at": crate::protocol::now(),
    });
    reply["digest"] = Value::Null;
    reply["stamp"] = json!(FileStamp::of(&metadata));
    let file_type = metadata.file_type();
    if file_type.is_symlink() {
        let target = std::fs::read_link(&path).map_err(|e| not_found(e.into()))?;
        reply["kind"] = json!("symlink");
        reply["target"] = json!(String::from_utf8_lossy(target.as_os_str().as_bytes()));
        return Ok(reply);
    }
    if file_type.is_dir() {
        reply["kind"] = json!("dir");
        reply["size"] = Value::Null;
        return Ok(reply);
    }
    if !file_type.is_file() {
        // A FIFO, socket or device: never opened.
        reply["kind"] = json!("other");
        return Ok(reply);
    }
    let file = open_nofollow(&path).map_err(|e| not_found(e.into()))?;
    let opened = file.metadata()?;
    if !opened.is_file() {
        // Replaced between the check and the open.
        reply["kind"] = json!(kind_of(&opened));
        return Ok(reply);
    }
    let size = opened.len();
    reply["size"] = json!(size);
    reply["stamp"] = json!(FileStamp::of(&opened));
    if is_image(raw) {
        if size > IMAGE_LIMIT as u64 {
            reply["kind"] = json!("too_large");
            return Ok(reply);
        }
        let mut bytes = Vec::new();
        file.take(IMAGE_LIMIT as u64 + 1).read_to_end(&mut bytes)?;
        if bytes.len() > IMAGE_LIMIT {
            reply["kind"] = json!("too_large");
            return Ok(reply);
        }
        reply["kind"] = json!("image");
        reply["digest"] = json!(digest(&bytes));
        reply["base64"] = json!(STANDARD.encode(&bytes));
        return Ok(reply);
    }
    let mut bytes = Vec::new();
    file.take(TEXT_LIMIT as u64 + 1).read_to_end(&mut bytes)?;
    // Any NUL in what was read makes the file binary.
    if bytes.contains(&0) {
        reply["kind"] = json!("binary");
        return Ok(reply);
    }
    let mut truncated = bytes.len() > TEXT_LIMIT;
    // The digest of every byte the file held; only for an exact reply.
    let whole = (!truncated).then(|| digest(&bytes));
    if truncated {
        cut_text(&mut bytes, TEXT_LIMIT);
    }
    let (mut text, lossy) = match String::from_utf8(bytes) {
        Ok(text) => (text, false),
        Err(error) => (String::from_utf8_lossy(error.as_bytes()).into_owned(), true),
    };
    truncated |= fit_json(&mut text, REPLY_BUDGET);
    reply["kind"] = json!("text");
    // Content that isn't exactly the file's bytes (cut, or with invalid UTF-8
    // replaced) has no digest, so it can never be saved back over the file.
    if !truncated && !lossy {
        reply["digest"] = json!(whole);
    }
    reply["truncated"] = json!(truncated);
    reply["lossy"] = json!(lossy);
    reply["line_count"] = json!(line_count(&text));
    reply["content"] = json!(text);
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    fn id(path: &str) -> String {
        STANDARD.encode(path.as_bytes())
    }

    #[test]
    fn find_scores_favour_runs_and_file_name_starts() {
        let score = |q: &str, p: &str| find_score(q.as_bytes(), p.as_bytes());
        assert_eq!(score("sajs", "docs/guide.md"), None);
        assert_eq!(score("sajs", "src/app.js"), score("sajs", "SRC/APP.JS"));
        // s at the path's start (40), a at the file name's (64), j after `.`
        // (40), s right after j (40), less 10 bytes.
        assert_eq!(score("sajs", "src/app.js"), Some(174));
        let mut ranked = [
            "scripts/assets/js/setup.py",
            "src/api/jobs/schema.ts",
            "src/app.js",
            "xsxaxjxs",
        ];
        ranked.sort_by_key(|p| std::cmp::Reverse(score("sajs", p)));
        assert_eq!(ranked[0], "src/app.js");
        // The best alignment, not the first one: `ab` at the name's start.
        assert!(score("ab", "a/x/b/ab.txt") > score("ab", "a/x/b/zz.txt"));
        assert_eq!(score("ab", "a/x/b/ab.txt"), Some(16 + 48 + 16 + 24 - 12));
        // A long path is scored on its first match only, and still matches.
        let long = format!("{}/target.rs", "d".repeat(4000));
        assert!(score("dtarget", &long).is_some());
        assert_eq!(score("zz", &long), None);
    }

    #[test]
    fn identifiers_must_be_plain_relative_paths_outside_git() {
        assert_eq!(decode_id(&id("a/b.txt")).unwrap(), b"a/b.txt");
        assert_eq!(decode_id(&id(".gitignore")).unwrap(), b".gitignore");
        for bad in [
            "",
            "/etc/passwd",
            "../x",
            "a/../b",
            "a//b",
            "./a",
            "a/.",
            "a/",
            ".git",
            ".git/config",
            "sub/.GIT/HEAD",
            "a\0b",
        ] {
            assert!(decode_id(&id(bad)).is_err(), "{bad:?} was accepted");
        }
        assert!(decode_id("not base64!").is_err());
    }

    #[test]
    fn resolve_refuses_linked_parents_and_never_follows_the_last_link() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::write(outside.path().join("secret"), "secret").unwrap();
        std::fs::create_dir(root.join("real")).unwrap();
        std::fs::write(root.join("real/file"), "hello").unwrap();
        symlink(outside.path(), root.join("linked")).unwrap();
        symlink(outside.path().join("secret"), root.join("leaf")).unwrap();
        assert_eq!(
            resolve(&root, b"real/file").unwrap(),
            root.join("real/file")
        );
        assert!(resolve(&root, b"linked/secret").is_err());
        assert!(resolve(&root, b"../x").is_err());
        assert!(resolve(&root, b"/etc").is_err());
        assert!(resolve(&root, b"real/missing").is_err());
        // The link itself resolves; opening it as a regular file does not.
        assert_eq!(resolve(&root, b"leaf").unwrap(), root.join("leaf"));
        assert!(open_regular(&root, b"leaf").is_err());
        assert!(open_regular(&root, b"real").is_err());
        let mut text = String::new();
        open_regular(&root, b"real/file")
            .unwrap()
            .read_to_string(&mut text)
            .unwrap();
        assert_eq!(text, "hello");
    }

    #[test]
    fn reads_report_kinds_without_following_links() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        std::fs::write(root.join("a.txt"), "one\ntwo").unwrap();
        std::fs::write(root.join("b.bin"), b"x\0y").unwrap();
        std::fs::write(root.join("c.txt"), b"ok \xff\n").unwrap();
        std::fs::write(root.join("i.PNG"), b"\x89PNG\0").unwrap();
        symlink("/etc/hosts", root.join("l")).unwrap();
        let read = |path: &str| read_at(&root, &id(path), path.as_bytes()).unwrap();
        let text = read("a.txt");
        assert_eq!(
            (text["kind"].as_str(), text["line_count"].as_u64()),
            (Some("text"), Some(2))
        );
        assert_eq!(text["content"], "one\ntwo");
        assert_eq!(read("b.bin")["kind"], "binary");
        let lossy = read("c.txt");
        assert_eq!(
            (lossy["kind"].as_str(), lossy["lossy"].as_bool()),
            (Some("text"), Some(true))
        );
        let image = read("i.PNG");
        assert_eq!(image["kind"], "image");
        assert_eq!(
            STANDARD.decode(image["base64"].as_str().unwrap()).unwrap(),
            b"\x89PNG\0"
        );
        let link = read("l");
        assert_eq!(
            (link["kind"].as_str(), link["target"].as_str()),
            (Some("symlink"), Some("/etc/hosts"))
        );
        assert!(link.get("content").is_none());
        let missing = read_at(&root, &id("gone"), b"gone").unwrap_err();
        assert_eq!(missing.to_string(), NOT_FOUND);
    }

    #[test]
    fn text_is_cut_to_its_json_size() {
        let mut short = "a\u{1}\"".to_owned();
        assert!(!fit_json(&mut short, 2 + 1 + 6 + 2));
        assert_eq!(
            json_len(&short),
            serde_json::to_string(&short).unwrap().len()
        );
        let mut controls = "\u{1}".repeat(10) + "\n" + &"\u{1}".repeat(10);
        assert_eq!(
            json_len(&controls),
            serde_json::to_string(&controls).unwrap().len()
        );
        assert!(fit_json(&mut controls, 100));
        assert_eq!(controls, "\u{1}".repeat(10) + "\n");
        let mut no_lines = "é\u{1}".repeat(100);
        assert!(fit_json(&mut no_lines, 50));
        assert!(json_len(&no_lines) <= 50);
        assert_eq!(
            json_len(&no_lines),
            serde_json::to_string(&no_lines).unwrap().len()
        );
    }

    #[test]
    fn long_text_is_cut_at_a_line_end_or_a_whole_character() {
        let mut lines = b"ab\ncd\nef".to_vec();
        cut_text(&mut lines, 7);
        assert_eq!(lines, b"ab\ncd\n");
        // "é" is two bytes; a cut inside it drops the whole character.
        let mut accents = "aé".as_bytes().to_vec();
        cut_text(&mut accents, 2);
        assert_eq!(accents, b"a");
        let mut accents = "aéb".as_bytes().to_vec();
        cut_text(&mut accents, 3);
        assert_eq!(accents, "aé".as_bytes());
        let mut emoji = "x😀".as_bytes().to_vec();
        cut_text(&mut emoji, 4);
        assert_eq!(emoji, b"x");
        assert_eq!(line_count(""), 0);
        assert_eq!(line_count("a\n"), 1);
        assert_eq!(line_count("a\nb"), 2);
    }

    #[test]
    fn listing_records_group_to_one_level_and_detect_an_ignored_folder() {
        let prefix = b"src/".to_vec();
        let mut collector = Collector {
            prefix: &prefix,
            children: BTreeMap::new(),
            overflow: false,
            detect_whole: true,
            whole: false,
        };
        assert!(collector.add(b"src/a.rs", |c| c.tracked = true));
        assert!(collector.add(b"src/deep/b.rs", |c| c.tracked = true));
        assert!(collector.add(b"src/deep/c.rs", |c| c.untracked = true));
        assert!(collector.add(b"src/.git/x", |c| c.tracked = true));
        assert!(collector.add(b"srcx/other", |c| c.tracked = true));
        assert!(!collector.whole);
        let names: Vec<_> = collector.children.keys().cloned().collect();
        assert_eq!(names, vec![b"a.rs".to_vec(), b"deep".to_vec()]);
        let deep = &collector.children[b"deep".as_slice()];
        assert!(deep.folder && deep.tracked && deep.untracked);
        assert!(collector.add(b"src/", |c| c.ignored = true));
        assert!(collector.whole);
        let prefix = b"build/out/".to_vec();
        let mut nested = Collector {
            prefix: &prefix,
            children: BTreeMap::new(),
            overflow: false,
            detect_whole: true,
            whole: false,
        };
        assert!(nested.add(b"build/", |c| c.ignored = true));
        assert!(nested.whole && nested.children.is_empty());
    }
}
