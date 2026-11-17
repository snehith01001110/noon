//! LM1: the code graph's database, `architecture-v1/<project>/codegraph.sqlite3`.
//!
//! Two layers:
//! - the **base** follows the project checkout's HEAD and is a function of its
//!   bytes: `meta` (one row), `folders`, `files` and `file_edges`;
//! - an **overlay** per task holds what its worktree changed:
//!   `overlay_sessions`, `overlays` and `overlay_edges`.
//!
//! A session's view is the base without the files its overlay deleted, with
//! the files it added or changed (`view`). Edge targets are repository paths
//! (or the specifier that didn't resolve), so base and overlay edges share one
//! shape and survive a target's removal and return.
//!
//! The database is derived data: one that isn't a database, is damaged, or has
//! another schema is deleted and made again (`Opened::rebuilt` says why), never
//! repaired. It opens only inside a real directory, never through a link: the
//! folder is opened `O_NOFOLLOW`, the database with SQLite's no-follow flag,
//! its sidecars must be regular files, and the opened entry must be the one in
//! that folder. The project folder's removal (`Jobs::forget`, Remove All Data)
//! removes it.

use super::ids;
use anyhow::{bail, Context, Result};
use rusqlite::{
    params, Connection, ErrorCode, OpenFlags, OptionalExtension, Transaction, TransactionBehavior,
};
use std::collections::{BTreeMap, HashMap};
use std::ffi::CString;
use std::fs::File;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::os::unix::io::AsRawFd;
use std::path::{Path, PathBuf};

pub const FILE_NAME: &str = "codegraph.sqlite3";
/// `PRAGMA user_version` of this schema. 2: a build's resume point (LM2).
/// 3: the parse cache (LM3b). 4: the base's revision (LM6). 5: symbols (LM10).
/// 6: a definition's container (CO6 review). 7: each task's changed files
/// whose edges weren't resolved (TR1b).
pub const SCHEMA: i64 = 7;
/// TR1b: the column schema 7 adds to a task's row, by language, and `cut` for
/// those past a delta's sources.
const UNRESOLVED_SQL: &str =
    "ALTER TABLE overlay_sessions ADD COLUMN edges_unresolved TEXT NOT NULL DEFAULT '{}';";
const SIDECARS: [&str; 2] = ["-wal", "-shm"];
/// PL26: the index an update builds beside the one served, then swapped in.
pub const NEXT_NAME: &str = "codegraph-next.sqlite3";

const SCHEMA_SQL: &str = "
CREATE TABLE meta(
    id INTEGER PRIMARY KEY CHECK (id = 1),
    extractor TEXT NOT NULL,
    generation INTEGER NOT NULL,
    head TEXT NOT NULL,
    index_sha256 TEXT NOT NULL,
    publication_id TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('building', 'complete', 'partial', 'stale')),
    files INTEGER NOT NULL,
    edges INTEGER NOT NULL,
    notes TEXT NOT NULL,
    listing_sha256 TEXT NOT NULL,
    resume INTEGER NOT NULL,
    revision INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE folders(
    id INTEGER PRIMARY KEY,
    path BLOB NOT NULL UNIQUE,
    parent INTEGER REFERENCES folders(id)
);
CREATE INDEX folders_parent ON folders(parent);
CREATE TABLE files(
    id INTEGER PRIMARY KEY,
    file_id TEXT NOT NULL UNIQUE,
    path BLOB NOT NULL UNIQUE,
    folder INTEGER NOT NULL REFERENCES folders(id),
    owner TEXT,
    language TEXT,
    size INTEGER NOT NULL,
    lines INTEGER,
    digest TEXT NOT NULL,
    flags INTEGER NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('extracted', 'pending', 'skipped', 'failed')),
    stamp TEXT
);
CREATE INDEX files_folder ON files(folder);
CREATE INDEX files_owner ON files(owner);
CREATE TABLE file_edges(
    source INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
    target BLOB,
    specifier TEXT,
    kind TEXT NOT NULL CHECK (kind IN ('imports', 'calls')),
    count INTEGER NOT NULL CHECK (count > 0),
    confidence TEXT NOT NULL CHECK (confidence IN ('exact', 'likely')),
    resolver TEXT NOT NULL,
    reason TEXT,
    line INTEGER,
    CHECK ((target IS NULL) != (specifier IS NULL))
);
CREATE UNIQUE INDEX file_edges_key
    ON file_edges(source, kind, coalesce(target, x''), coalesce(specifier, ''));
CREATE INDEX file_edges_target ON file_edges(target) WHERE target IS NOT NULL;
CREATE TABLE overlay_sessions(
    session TEXT PRIMARY KEY,
    worktree BLOB NOT NULL,
    head TEXT,
    merge_base TEXT,
    live INTEGER NOT NULL CHECK (live IN (0, 1)),
    listed_at INTEGER,
    tracking_limited INTEGER NOT NULL CHECK (tracking_limited IN (0, 1)),
    overlay_digest TEXT NOT NULL,
    revision INTEGER NOT NULL,
    edges_unresolved TEXT NOT NULL DEFAULT '{}'
);
CREATE TABLE overlays(
    session TEXT NOT NULL REFERENCES overlay_sessions(session) ON DELETE CASCADE,
    path BLOB NOT NULL,
    base_digest TEXT,
    digest TEXT,
    status TEXT NOT NULL CHECK (status IN ('added', 'modified', 'deleted')),
    size INTEGER,
    language TEXT,
    observed_at INTEGER NOT NULL,
    extracted_at INTEGER,
    stale INTEGER NOT NULL CHECK (stale IN (0, 1)),
    PRIMARY KEY (session, path),
    CHECK ((status = 'deleted') = (digest IS NULL))
) WITHOUT ROWID;
CREATE INDEX overlays_path ON overlays(path);
CREATE TABLE parsed(
    path BLOB NOT NULL,
    analyzer TEXT NOT NULL,
    digest TEXT NOT NULL,
    data BLOB NOT NULL,
    PRIMARY KEY (path, analyzer)
) WITHOUT ROWID;
CREATE TABLE overlay_edges(
    session TEXT NOT NULL,
    source BLOB NOT NULL,
    target BLOB,
    specifier TEXT,
    kind TEXT NOT NULL CHECK (kind IN ('imports', 'calls')),
    count INTEGER NOT NULL CHECK (count > 0),
    confidence TEXT NOT NULL CHECK (confidence IN ('exact', 'likely')),
    resolver TEXT NOT NULL,
    reason TEXT,
    line INTEGER,
    CHECK ((target IS NULL) != (specifier IS NULL)),
    FOREIGN KEY (session, source) REFERENCES overlays(session, path) ON DELETE CASCADE
);
CREATE UNIQUE INDEX overlay_edges_key
    ON overlay_edges(session, source, kind, coalesce(target, x''), coalesce(specifier, ''));
CREATE INDEX overlay_edges_target ON overlay_edges(target) WHERE target IS NOT NULL;
";

/// LM10: the symbol tables, added to a schema 4 database as they are (LM10a
/// review: no rebuild). Each side records what its symbols came from (the
/// file's digest, the extraction's version, what limited it), so a reader
/// tells "not made for this content yet" from "none".
const SYMBOLS_SQL: &str = "
CREATE TABLE symbol_files(
    file INTEGER PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
    digest TEXT NOT NULL,
    version TEXT NOT NULL,
    limited TEXT
);
CREATE TABLE symbols(
    file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    container TEXT,
    kind TEXT NOT NULL,
    line INTEGER NOT NULL,
    end_line INTEGER NOT NULL,
    digest TEXT NOT NULL
);
CREATE INDEX symbols_file ON symbols(file);
CREATE INDEX symbols_name ON symbols(name);
CREATE TABLE overlay_symbols(
    session TEXT NOT NULL,
    path BLOB NOT NULL,
    name TEXT NOT NULL,
    container TEXT,
    kind TEXT NOT NULL,
    line INTEGER NOT NULL,
    end_line INTEGER NOT NULL,
    digest TEXT NOT NULL,
    FOREIGN KEY (session, path) REFERENCES overlays(session, path) ON DELETE CASCADE
);
CREATE INDEX overlay_symbols_key ON overlay_symbols(session, path);
CREATE TABLE overlay_symbol_files(
    session TEXT NOT NULL,
    path BLOB NOT NULL,
    digest TEXT,
    version TEXT NOT NULL,
    limited TEXT,
    PRIMARY KEY (session, path),
    FOREIGN KEY (session, path) REFERENCES overlays(session, path) ON DELETE CASCADE
) WITHOUT ROWID;
";

/// LM10: where a file's stored symbols came from: the digest of the content
/// they were made from (None: a deleted file's), the extraction's version and
/// what limited them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SymbolSource {
    pub digest: Option<String>,
    pub version: String,
    pub limited: Option<String>,
}

/// A closed set of values stored as text.
macro_rules! text_enum {
    ($(#[$doc:meta])* $name:ident { $($variant:ident => $text:literal),+ $(,)? }) => {
        $(#[$doc])*
        #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
        pub enum $name { $($variant),+ }
        impl $name {
            pub fn as_str(self) -> &'static str {
                match self { $(Self::$variant => $text),+ }
            }
            pub fn parse(text: &str) -> Result<Self> {
                match text {
                    $($text => Ok(Self::$variant),)+
                    _ => bail!("unknown {} {text:?} in the code graph", stringify!($name)),
                }
            }
        }
    };
}

text_enum!(
    /// The base's state: being built, complete, partial (some files weren't
    /// extracted, said in its notes) or stale (HEAD moved since).
    Status { Building => "building", Complete => "complete", Partial => "partial", Stale => "stale" }
);
text_enum!(
    /// A base file's extraction state.
    FileStatus { Extracted => "extracted", Pending => "pending", Skipped => "skipped", Failed => "failed" }
);
text_enum!(EdgeKind { Imports => "imports", Calls => "calls" });
text_enum!(Confidence { Exact => "exact", Likely => "likely" });
text_enum!(
    /// What a task's worktree did to a file, against the base.
    OverlayStatus { Added => "added", Modified => "modified", Deleted => "deleted" }
);

/// What the base follows: the publication it was built from and its input.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BaseMeta {
    pub extractor: String,
    pub generation: i64,
    pub head: String,
    pub index_sha256: String,
    pub publication_id: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Note {
    pub code: String,
    pub message: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Meta {
    pub base: BaseMeta,
    pub status: Status,
    pub files: i64,
    pub edges: i64,
    pub notes: Vec<Note>,
}

/// One base file. Its folder is its path's parent.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FileRow {
    pub path: Vec<u8>,
    pub owner: Option<String>,
    pub language: Option<String>,
    pub size: i64,
    pub lines: Option<i64>,
    pub digest: String,
    pub flags: u32,
    pub status: FileStatus,
    /// The file's `lstat` facts when it was read (LM2): a build keeps a row
    /// whose stamp is unchanged without reading it again. None: read again.
    /// Machine-specific, so never in the dump.
    pub stamp: Option<String>,
}

/// An edge's other end: a repository path, or what the source named that
/// didn't resolve.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Target {
    Path(Vec<u8>),
    Unresolved(String),
}

/// One outgoing edge of a file; a file's edges are replaced whole.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Edge {
    pub target: Target,
    pub kind: EdgeKind,
    pub count: u32,
    pub confidence: Confidence,
    pub resolver: String,
    pub reason: Option<String>,
    pub line: Option<u32>,
}

/// A task whose worktree is overlaid on the base.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SessionRow {
    pub session: String,
    pub worktree: Vec<u8>,
    pub head: Option<String>,
    pub merge_base: Option<String>,
    pub live: bool,
    pub listed_at: Option<i64>,
    pub tracking_limited: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Session {
    pub row: SessionRow,
    pub overlay_digest: String,
    pub revision: i64,
    /// TR1b: its changed files whose edges weren't resolved, as of each
    /// language's last resolution (past a delta's sources, deferred, or its
    /// analyzer failed): their imports aren't followed.
    pub edges_unresolved: usize,
}

/// TR1b: the changed files one resolution left without edges, by language:
/// exactly so many, or at least so many (a language the delta didn't
/// evaluate keeps what it had, if more). `all`: the task has no changed code
/// files (none are kept).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Unresolved {
    pub languages: BTreeMap<String, Count>,
    pub all: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Count {
    Exactly(usize),
    /// At least `past`, keeping what it had, but never more than the
    /// language's changed files now (`total`).
    AtLeast {
        past: usize,
        total: usize,
    },
}

fn unresolved_total(value: &str) -> usize {
    serde_json::from_str::<BTreeMap<String, usize>>(value)
        .map(|map| map.values().sum())
        .unwrap_or(0)
}

/// One file a task's worktree changed. A deleted file has no digest.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OverlayRow {
    pub path: Vec<u8>,
    pub base_digest: Option<String>,
    pub digest: Option<String>,
    pub status: OverlayStatus,
    pub size: Option<i64>,
    pub language: Option<String>,
    pub observed_at: i64,
    pub extracted_at: Option<i64>,
    pub stale: bool,
}

/// Where a file of a session's view comes from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Origin {
    Base,
    Overlay(OverlayStatus),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ViewFile {
    pub path: Vec<u8>,
    pub digest: String,
    pub origin: Origin,
}

pub struct Store {
    pub(super) conn: Connection,
}

/// LM5a: an overlay row as stored: status, digest, base digest, and (LM5b)
/// whether it is stale.
pub type Existing = (OverlayStatus, Option<String>, Option<String>, bool);
/// Stored files' stamps and owners by path.
pub type Stamps = HashMap<Vec<u8>, (String, Option<String>)>;
/// A stored file's path, status, digest and size (LM3b).
pub type StoredFile = (Vec<u8>, FileStatus, String, i64);

fn symbol_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<atlas_syntax::symbols::Symbol> {
    Ok(atlas_syntax::symbols::Symbol {
        name: r.get(0)?,
        kind: r.get(1)?,
        line: r.get(2)?,
        end_line: r.get(3)?,
        digest: r.get(4)?,
        container: r.get(5)?,
    })
}
/// One analyzer's parse cache: path → (digest, data) (LM3b).
pub type ParseCache = HashMap<Vec<u8>, (String, Vec<u8>)>;

pub struct Opened {
    pub store: Store,
    /// Why an existing database was deleted and made again, if it was.
    pub rebuilt: Option<String>,
}

/// A database the store doesn't trust: deleted and made again.
#[derive(Debug)]
struct Untrusted(String);

impl std::fmt::Display for Untrusted {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Untrusted {}

fn untrusted(error: &rusqlite::Error) -> bool {
    matches!(
        error.sqlite_error_code(),
        Some(ErrorCode::NotADatabase | ErrorCode::DatabaseCorrupt)
    )
}

/// SQLite's error, as `Untrusted` when it says the database is damaged.
fn classify(error: rusqlite::Error, what: &str) -> anyhow::Error {
    if untrusted(&error) {
        Untrusted(format!("{what}: {error}")).into()
    } else {
        anyhow::Error::new(error).context(what.to_owned())
    }
}

/// Whether `error` comes from a damaged database: the caller then deletes it
/// (`Store::remove`) and opens it again, as `Store::open` does itself.
pub fn damaged(error: &anyhow::Error) -> bool {
    error.chain().any(|cause| {
        cause.downcast_ref::<Untrusted>().is_some()
            || cause
                .downcast_ref::<rusqlite::Error>()
                .is_some_and(untrusted)
    })
}

/// An exclusive `flock` on the held project folder, released with it: writable
/// opens and removals of one project wait for each other from their checks to
/// any rebuild, so one never deletes a database another is making.
fn lock(dir: &File) -> Result<()> {
    if unsafe { libc::flock(dir.as_raw_fd(), libc::LOCK_EX) } != 0 {
        return Err(std::io::Error::last_os_error()).context("lock the code graph folder");
    }
    Ok(())
}

fn c_name(name: &str) -> CString {
    CString::new(name).expect("code graph file names have no NUL")
}

/// `fstatat(dir, name, AT_SYMLINK_NOFOLLOW)`: None when absent.
fn stat_at(dir: &File, name: &str) -> Result<Option<libc::stat>> {
    let name = c_name(name);
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    let result = unsafe {
        libc::fstatat(
            dir.as_raw_fd(),
            name.as_ptr(),
            &mut stat,
            libc::AT_SYMLINK_NOFOLLOW,
        )
    };
    if result == 0 {
        return Ok(Some(stat));
    }
    let error = std::io::Error::last_os_error();
    if error.raw_os_error() == Some(libc::ENOENT) {
        Ok(None)
    } else {
        Err(error).context("inspect the code graph database")
    }
}

fn is_regular(stat: &libc::stat) -> bool {
    stat.st_mode & libc::S_IFMT == libc::S_IFREG
}

/// The project folder, never through a link.
fn open_folder(path: &Path) -> Result<File> {
    std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)
        .with_context(|| format!("open the code graph folder {}", path.display()))
}

/// The database and its sidecars must be absent or regular files.
fn check_family(dir: &File) -> Result<()> {
    check_family_named(dir, FILE_NAME)
}
fn check_family_named(dir: &File, file: &str) -> Result<()> {
    for suffix in std::iter::once("").chain(SIDECARS) {
        let name = format!("{file}{suffix}");
        if stat_at(dir, &name)?.is_some_and(|stat| !is_regular(&stat)) {
            bail!("the code graph's {name} is not a regular file; it was left alone");
        }
    }
    Ok(())
}

/// Removes the database and its sidecars (`unlinkat`, which never follows).
fn remove_family(dir: &File) -> Result<()> {
    remove_named(dir, FILE_NAME, true)
}
/// Removes `file`'s sidecars, and `file` itself with `whole`.
fn remove_named(dir: &File, file: &str, whole: bool) -> Result<()> {
    let main = whole.then_some("");
    for suffix in main.into_iter().chain(SIDECARS) {
        let name = c_name(&format!("{file}{suffix}"));
        if unsafe { libc::unlinkat(dir.as_raw_fd(), name.as_ptr(), 0) } != 0 {
            let error = std::io::Error::last_os_error();
            if error.raw_os_error() != Some(libc::ENOENT) {
                return Err(error).context("remove the code graph database");
            }
        }
    }
    Ok(())
}

/// `path` with its parent folder's links resolved (SQLite's no-follow flag
/// refuses a link anywhere in a path, and macOS's `/var` is one); its last
/// component is kept, so it is still never followed.
fn resolved(path: &Path) -> Result<PathBuf> {
    let name = path.file_name().context("a code graph path needs a name")?;
    let parent = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    };
    Ok(std::fs::canonicalize(parent)
        .with_context(|| format!("open the code graph folder {}", parent.display()))?
        .join(name))
}

/// The opened path names the entry in `dir` (the folder wasn't swapped).
fn same_entry(dir: &File, path: &Path) -> Result<()> {
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or(FILE_NAME);
    let opened = std::fs::symlink_metadata(path).context("inspect the code graph database")?;
    let held = stat_at(dir, name)?.context("the code graph database vanished")?;
    if opened.dev() != held.st_dev as u64 || opened.ino() != held.st_ino {
        bail!("the code graph folder changed while opening its database");
    }
    Ok(())
}

impl Store {
    /// Opens (or makes) the project's code graph in `project_dir`, which must
    /// exist. A database it doesn't trust is deleted and made again.
    pub fn open(project_dir: &Path) -> Result<Opened> {
        let dir = open_folder(project_dir)?;
        lock(&dir)?;
        check_family(&dir)?;
        let path = resolved(project_dir)?.join(FILE_NAME);
        match Self::open_writable(&dir, &path) {
            Ok(store) => Ok(Opened {
                store,
                rebuilt: None,
            }),
            Err(error) if error.downcast_ref::<Untrusted>().is_some() => {
                remove_family(&dir)?;
                let store = Self::open_writable(&dir, &path)?;
                Ok(Opened {
                    store,
                    rebuilt: Some(error.to_string()),
                })
            }
            Err(error) => Err(error),
        }
    }

    fn open_writable(dir: &File, path: &Path) -> Result<Store> {
        let flags = OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NOFOLLOW
            | OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let mut conn = Connection::open_with_flags(path, flags).context("open the code graph")?;
        same_entry(dir, path)?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        // The schema is read, and made, in one write transaction; counting the
        // schema's entries parses it.
        let tx = conn
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|e| classify(e, "lock the code graph"))?;
        let version: i64 = tx
            .pragma_query_value(None, "user_version", |r| r.get(0))
            .map_err(|e| classify(e, "read the code graph's schema"))?;
        let entries: i64 = tx
            .query_row("SELECT count(*) FROM sqlite_master", [], |r| r.get(0))
            .map_err(|e| classify(e, "read the code graph's schema"))?;
        match (version, entries) {
            (0, 0) => {
                tx.execute_batch(SCHEMA_SQL)
                    .and_then(|()| tx.execute_batch(SYMBOLS_SQL))
                    .map_err(|e| classify(e, "make the code graph's schema"))?;
                tx.pragma_update(None, "user_version", SCHEMA)?;
            }
            (4, _) => {
                // LM10a review: the symbol tables added, the rest kept.
                tx.execute_batch(SYMBOLS_SQL)
                    .and_then(|()| tx.execute_batch(UNRESOLVED_SQL))
                    .map_err(|e| classify(e, "add the code graph's symbols"))?;
                tx.pragma_update(None, "user_version", SCHEMA)?;
            }
            (5, _) => {
                // CO6 review: containers; the extraction's version moved, so
                // every file's symbols are made again.
                tx.execute_batch(
                    "ALTER TABLE symbols ADD COLUMN container TEXT;
                     ALTER TABLE overlay_symbols ADD COLUMN container TEXT;",
                )
                .and_then(|()| tx.execute_batch(UNRESOLVED_SQL))
                .map_err(|e| classify(e, "add the code graph's containers"))?;
                tx.pragma_update(None, "user_version", SCHEMA)?;
            }
            (6, _) => {
                // TR1b: tasks' unresolved edges, none known yet (a relist says).
                tx.execute_batch(UNRESOLVED_SQL)
                    .map_err(|e| classify(e, "add the code graph's unresolved edges"))?;
                tx.pragma_update(None, "user_version", SCHEMA)?;
            }
            (0, _) => return Err(Untrusted("a database without a code graph schema".into()).into()),
            (SCHEMA, _) => {}
            (other, _) => return Err(Untrusted(format!("code graph schema {other}")).into()),
        }
        tx.commit()
            .map_err(|e| classify(e, "make the code graph's schema"))?;
        conn.pragma_update(None, "journal_mode", "WAL")
            .map_err(|e| classify(e, "open the code graph"))?;
        // A damaged page anywhere: made again rather than failing later.
        let check: String = conn
            .query_row("PRAGMA quick_check", [], |r| r.get(0))
            .map_err(|e| classify(e, "check the code graph"))?;
        if check != "ok" {
            return Err(Untrusted(format!("the code graph is damaged: {check}")).into());
        }
        // Derived data: a crash may lose the last batches, never consistency.
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        Ok(Store { conn })
    }

    /// PL26: the next index, built beside the one served while an update reads every
    /// file again (a new extractor); made, or the one an interrupted update left
    /// opened again (its build goes on from its last batch). A next index it doesn't
    /// trust is deleted and made again.
    pub fn open_next(project_dir: &Path) -> Result<Store> {
        let dir = open_folder(project_dir)?;
        lock(&dir)?;
        check_family_named(&dir, NEXT_NAME)?;
        let path = resolved(project_dir)?.join(NEXT_NAME);
        match Self::open_writable(&dir, &path) {
            Ok(store) => Ok(store),
            Err(error) if error.downcast_ref::<Untrusted>().is_some() => {
                remove_named(&dir, NEXT_NAME, true)?;
                Self::open_writable(&dir, &path)
            }
            Err(error) => Err(error),
        }
    }

    /// PL26: the next index takes the served one's place in one step: written whole
    /// into its own file (no write-ahead log left), then renamed over the served
    /// database, whose old sidecars go with it; a reader that had the old one open
    /// keeps reading it until it closes, and its space is returned then. Reopened
    /// as `open` does.
    pub fn promote_next(project_dir: &Path, next: Store) -> Result<Opened> {
        next.conn
            .execute_batch("PRAGMA wal_checkpoint(TRUNCATE); PRAGMA journal_mode=DELETE;")
            .context("finish the updated code graph")?;
        drop(next);
        {
            let dir = open_folder(project_dir)?;
            lock(&dir)?;
            check_family_named(&dir, NEXT_NAME)?;
            check_family(&dir)?;
            let (from, to) = (c_name(NEXT_NAME), c_name(FILE_NAME));
            if unsafe {
                libc::renameat(dir.as_raw_fd(), from.as_ptr(), dir.as_raw_fd(), to.as_ptr())
            } != 0
            {
                return Err(std::io::Error::last_os_error())
                    .context("swap in the updated code graph");
            }
            // The served database's log and index belonged to the one just replaced.
            remove_named(&dir, FILE_NAME, false)?;
            remove_named(&dir, NEXT_NAME, false)?;
        }
        Self::open(project_dir)
    }

    /// PL26: an update's next index, if one was left (by an interrupted update, or
    /// before a full rebuild that makes it moot), deleted.
    pub fn discard_next(project_dir: &Path) -> Result<()> {
        let dir = open_folder(project_dir)?;
        lock(&dir)?;
        check_family_named(&dir, NEXT_NAME)?;
        remove_named(&dir, NEXT_NAME, true)
    }

    /// Deletes the project's code graph (after `damaged`, or to start again),
    /// never following a link; a database or sidecar that isn't a regular file
    /// is refused and left alone.
    pub fn remove(project_dir: &Path) -> Result<()> {
        let dir = open_folder(project_dir)?;
        lock(&dir)?;
        check_family(&dir)?;
        check_family_named(&dir, NEXT_NAME)?;
        remove_named(&dir, NEXT_NAME, true)?;
        remove_family(&dir)
    }

    /// A read-only connection to an existing database (queries, the export).
    pub fn open_read_only(path: &Path) -> Result<Store> {
        let path = &resolved(path)?;
        let metadata = std::fs::symlink_metadata(path)
            .with_context(|| format!("open the code graph {}", path.display()))?;
        if !metadata.is_file() {
            bail!("the code graph {} is not a regular file", path.display());
        }
        let flags = OpenFlags::SQLITE_OPEN_READ_ONLY
            | OpenFlags::SQLITE_OPEN_NOFOLLOW
            | OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let conn = Connection::open_with_flags(path, flags).context("open the code graph")?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        let version: i64 = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
        // A schema 4 one is read until the indexer adds its symbols (LM10a
        // review); its symbol reads say `pending`.
        if !(4..=SCHEMA).contains(&version) {
            bail!("the code graph has schema {version}, not {SCHEMA}");
        }
        Ok(Store { conn })
    }

    /// The base's revision: it moves with every committed base write (LM6).
    pub fn revision(&self) -> Result<i64> {
        Ok(self
            .conn
            .query_row("SELECT revision FROM meta WHERE id = 1", [], |r| r.get(0))
            .optional()?
            .unwrap_or(0))
    }

    pub fn meta(&self) -> Result<Option<Meta>> {
        self.conn
            .query_row(
                "SELECT extractor, generation, head, index_sha256, publication_id, status,
                        files, edges, notes FROM meta WHERE id = 1",
                [],
                |r| {
                    Ok((
                        BaseMeta {
                            extractor: r.get(0)?,
                            generation: r.get(1)?,
                            head: r.get(2)?,
                            index_sha256: r.get(3)?,
                            publication_id: r.get(4)?,
                        },
                        r.get::<_, String>(5)?,
                        r.get::<_, i64>(6)?,
                        r.get::<_, i64>(7)?,
                        r.get::<_, String>(8)?,
                    ))
                },
            )
            .optional()?
            .map(|(base, status, files, edges, notes)| {
                Ok(Meta {
                    base,
                    status: Status::parse(&status)?,
                    files,
                    edges,
                    notes: decode_notes(&notes)?,
                })
            })
            .transpose()
    }

    /// Starts building the base for `base` from a listing whose digest is
    /// `listing`; its status is `building` until `finish_base`. Files already
    /// stored are kept. Returns how many of the listing's files to skip: those
    /// an interrupted build of the same base and listing committed (LM2: only
    /// its batch in flight repeats), else 0.
    pub fn begin_base(&mut self, base: &BaseMeta, listing: &str) -> Result<i64> {
        let tx = self.write()?;
        let resume: Option<i64> = tx
            .query_row(
                "SELECT resume FROM meta WHERE id = 1 AND status = 'building'
                     AND extractor = ?1 AND generation = ?2 AND head = ?3
                     AND index_sha256 = ?4 AND publication_id = ?5 AND listing_sha256 = ?6",
                params![
                    base.extractor,
                    base.generation,
                    base.head,
                    base.index_sha256,
                    base.publication_id,
                    listing
                ],
                |r| r.get(0),
            )
            .optional()?;
        if resume.is_none() {
            // Rows another extractor made are never trusted by their stamps,
            // even if this build is interrupted before it reads them all.
            tx.execute(
                "UPDATE files SET stamp = NULL WHERE stamp IS NOT NULL AND NOT EXISTS
                     (SELECT 1 FROM meta WHERE id = 1 AND extractor = ?1)",
                [&base.extractor],
            )?;
            tx.execute(
                "INSERT INTO meta(id, extractor, generation, head, index_sha256, publication_id,
                                  status, files, edges, notes, listing_sha256, resume, revision)
                 VALUES (1, ?1, ?2, ?3, ?4, ?5, 'building', 0, 0, '[]', ?6, 0, ?7)
                 ON CONFLICT(id) DO UPDATE SET extractor = excluded.extractor,
                     generation = excluded.generation, head = excluded.head,
                     index_sha256 = excluded.index_sha256,
                     publication_id = excluded.publication_id, status = 'building',
                     listing_sha256 = excluded.listing_sha256, resume = 0",
                params![
                    base.extractor,
                    base.generation,
                    base.head,
                    base.index_sha256,
                    base.publication_id,
                    listing,
                    first_revision()
                ],
            )?;
        }
        tx.commit()?;
        Ok(resume.unwrap_or(0))
    }

    /// Each stored file's stamp (where it has one, LM2) and owner (LM3).
    pub fn stamps(&self) -> Result<Stamps> {
        let mut statement = self
            .conn
            .prepare("SELECT path, stamp, owner FROM files WHERE stamp IS NOT NULL")?;
        let rows = statement.query_map([], |r| Ok((r.get(0)?, (r.get(1)?, r.get(2)?))))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Every stored file's path, status, digest and size (LM3b).
    pub fn file_rows(&self) -> Result<Vec<StoredFile>> {
        let mut statement = self
            .conn
            .prepare("SELECT path, status, digest, size FROM files ORDER BY path")?;
        let rows = statement.query_map([], |r| {
            Ok((r.get(0)?, r.get::<_, String>(1)?, r.get(2)?, r.get(3)?))
        })?;
        rows.map(|row| {
            let (path, status, digest, size) = row?;
            Ok((path, FileStatus::parse(&status)?, digest, size))
        })
        .collect()
    }

    /// Every stored file's outgoing edges, by source path (LM3b).
    pub fn edges_by_source(&self) -> Result<std::collections::BTreeMap<Vec<u8>, Vec<Edge>>> {
        let mut statement = self.conn.prepare(
            "SELECT f.path, e.target, e.specifier, e.kind, e.count, e.confidence, e.resolver,
                    e.reason, e.line
             FROM file_edges e JOIN files f ON f.id = e.source
             ORDER BY f.path, e.kind, e.target, e.specifier",
        )?;
        let rows = statement.query_map([], |r| {
            Ok((
                r.get::<_, Vec<u8>>(0)?,
                r.get::<_, Option<Vec<u8>>>(1)?,
                r.get::<_, Option<String>>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, u32>(4)?,
                r.get::<_, String>(5)?,
                r.get::<_, String>(6)?,
                r.get::<_, Option<String>>(7)?,
                r.get::<_, Option<u32>>(8)?,
            ))
        })?;
        let mut out: std::collections::BTreeMap<Vec<u8>, Vec<Edge>> = Default::default();
        for row in rows {
            let (source, target, specifier, kind, count, confidence, resolver, reason, line) = row?;
            out.entry(source).or_default().push(Edge {
                target: match target {
                    Some(path) => Target::Path(path),
                    None => Target::Unresolved(specifier.unwrap_or_default()),
                },
                kind: EdgeKind::parse(&kind)?,
                count,
                confidence: Confidence::parse(&confidence)?,
                resolver,
                reason,
                line,
            });
        }
        Ok(out)
    }

    /// The parse cache of one analyzer: path → (digest, data) (LM3b).
    pub fn parsed(&self, analyzer: &str) -> Result<ParseCache> {
        let mut statement = self
            .conn
            .prepare("SELECT path, digest, data FROM parsed WHERE analyzer = ?1")?;
        let rows = statement.query_map([analyzer], |r| Ok((r.get(0)?, (r.get(1)?, r.get(2)?))))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// One transaction of base writes (a batch commits as a whole).
    pub fn base_batch(&mut self) -> Result<BaseBatch<'_>> {
        Ok(BaseBatch {
            tx: self.write()?,
            folders: HashMap::new(),
            changed: false,
        })
    }

    /// Ends a build: folders no file needs are removed, counts are taken and
    /// the status and notes set.
    pub fn finish_base(&mut self, status: Status, notes: &[Note]) -> Result<Meta> {
        if status == Status::Building {
            bail!("a finished base can't be building");
        }
        let tx = self.write()?;
        tx.execute(
            "WITH RECURSIVE needed(id) AS (
                 SELECT folder FROM files
                 UNION SELECT folders.parent FROM folders JOIN needed ON folders.id = needed.id
                       WHERE folders.parent IS NOT NULL)
             DELETE FROM folders WHERE id NOT IN (SELECT id FROM needed)",
            [],
        )?;
        let updated = tx.execute(
            "UPDATE meta SET status = ?1, notes = ?2, resume = 0,
                 files = (SELECT count(*) FROM files),
                 edges = (SELECT count(*) FROM file_edges)
             WHERE id = 1",
            params![status.as_str(), encode_notes(notes)],
        )?;
        if updated != 1 {
            bail!("finish_base without begin_base");
        }
        tx.commit()?;
        self.meta()?.context("the code graph's meta vanished")
    }

    /// A write transaction that takes the write lock at once (waiting up to the
    /// busy timeout), so another connection's commit can't fail it midway.
    fn write(&mut self) -> Result<Transaction<'_>> {
        Ok(self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?)
    }

    /// Adds a session, or updates its row keeping its overlay.
    pub fn put_session(&mut self, row: &SessionRow) -> Result<()> {
        upsert_session(&self.conn, row)
    }

    /// LM5a review: [`Self::overlay_batch`] with the session's row written in
    /// the same transaction, so a delta that fails leaves its session as it was.
    pub fn overlay_batch_for(&mut self, row: &SessionRow) -> Result<OverlayBatch<'_>> {
        let tx = self.write()?;
        upsert_session(&tx, row)?;
        Ok(OverlayBatch {
            tx,
            session: row.session.clone(),
            changed: false,
        })
    }

    /// LM5b: how many of a session's rows are stale.
    pub fn stale_rows(&self, session: &str) -> Result<i64> {
        Ok(self.conn.query_row(
            "SELECT count(*) FROM overlays WHERE session = ?1 AND stale = 1",
            [session],
            |r| r.get(0),
        )?)
    }

    /// LM5b: every overlay row is stale once the base it was compared with has
    /// changed, until a delta checks it again.
    pub fn mark_overlays_stale(&mut self) -> Result<usize> {
        Ok(self
            .conn
            .execute("UPDATE overlays SET stale = 1 WHERE stale = 0", [])?)
    }

    /// Removes a session and its overlay.
    pub fn drop_session(&mut self, session: &str) -> Result<()> {
        self.conn
            .execute("DELETE FROM overlay_sessions WHERE session = ?1", [session])?;
        Ok(())
    }

    pub fn session(&self, session: &str) -> Result<Option<Session>> {
        Ok(self
            .conn
            .query_row(
                "SELECT session, worktree, head, merge_base, live, listed_at, tracking_limited,
                        overlay_digest, revision, edges_unresolved FROM overlay_sessions WHERE session = ?1",
                [session],
                |r| {
                    Ok(Session {
                        row: SessionRow {
                            session: r.get(0)?,
                            worktree: r.get(1)?,
                            head: r.get(2)?,
                            merge_base: r.get(3)?,
                            live: r.get(4)?,
                            listed_at: r.get(5)?,
                            tracking_limited: r.get(6)?,
                        },
                        overlay_digest: r.get(7)?,
                        revision: r.get(8)?,
                        edges_unresolved: unresolved_total(&r.get::<_, String>(9)?),
                    })
                },
            )
            .optional()?)
    }

    /// One transaction of a session's overlay writes; its commit sets the
    /// session's digest and, when anything changed, its next revision.
    pub fn overlay_batch(&mut self, session: &str) -> Result<OverlayBatch<'_>> {
        let tx = self.write()?;
        let known: bool = tx.query_row(
            "SELECT EXISTS (SELECT 1 FROM overlay_sessions WHERE session = ?1)",
            [session],
            |r| r.get(0),
        )?;
        if !known {
            bail!("no code graph session {session}");
        }
        Ok(OverlayBatch {
            tx,
            session: session.to_owned(),
            changed: false,
        })
    }

    /// LM5a: the paths a session's overlay holds, in path order.
    /// CO3: the bytes of a task's changed files (their sizes, deleted ones none).
    pub fn overlay_bytes(&self, session: &str) -> Result<i64> {
        Ok(self.conn.query_row(
            "SELECT COALESCE(SUM(size), 0) FROM overlays WHERE session = ?1",
            [session],
            |r| r.get(0),
        )?)
    }

    pub fn overlay_paths(&self, session: &str) -> Result<Vec<Vec<u8>>> {
        let mut statement = self
            .conn
            .prepare_cached("SELECT path FROM overlays WHERE session = ?1 ORDER BY path")?;
        let rows = statement.query_map([session], |r| r.get::<_, Vec<u8>>(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// RB3 review: whether the base holds a file under `folder`.
    pub fn holds_under(&self, folder: &[u8]) -> Result<bool> {
        let mut from = folder.to_vec();
        from.push(b'/');
        let mut to = folder.to_vec();
        to.push(b'/' + 1);
        Ok(self
            .conn
            .prepare_cached("SELECT 1 FROM files WHERE path >= ?1 AND path < ?2 LIMIT 1")?
            .exists(params![from, to])?)
    }

    /// LM5a: the base's digests of those of `paths` it holds.
    pub fn base_digests<'p>(
        &self,
        paths: impl Iterator<Item = &'p [u8]>,
    ) -> Result<HashMap<Vec<u8>, String>> {
        let mut statement = self
            .conn
            .prepare_cached("SELECT digest FROM files WHERE path = ?1")?;
        let mut out = HashMap::new();
        for path in paths {
            if let Some(digest) = statement
                .query_row([path], |r| r.get::<_, String>(0))
                .optional()?
            {
                out.insert(path.to_vec(), digest);
            }
        }
        Ok(out)
    }

    /// LM5a: every session's overlay row and file count, for `project.map.live`.
    pub fn sessions(&self) -> Result<Vec<Session>> {
        let mut statement = self.conn.prepare(
            "SELECT session, worktree, head, merge_base, live, listed_at, tracking_limited,
                    overlay_digest, revision, edges_unresolved FROM overlay_sessions ORDER BY session",
        )?;
        let rows = statement.query_map([], |r| {
            Ok(Session {
                row: SessionRow {
                    session: r.get(0)?,
                    worktree: r.get(1)?,
                    head: r.get(2)?,
                    merge_base: r.get(3)?,
                    live: r.get(4)?,
                    listed_at: r.get(5)?,
                    tracking_limited: r.get(6)?,
                },
                overlay_digest: r.get(7)?,
                revision: r.get(8)?,
                edges_unresolved: unresolved_total(&r.get::<_, String>(9)?),
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// LM10: the base's definitions of a file (empty for one it holds none of,
    /// or doesn't hold), in line order.
    pub fn symbols_of(&self, path: &[u8]) -> Result<Vec<atlas_syntax::symbols::Symbol>> {
        let mut statement = self.conn.prepare_cached(
            "SELECT s.name, s.kind, s.line, s.end_line, s.digest, s.container FROM symbols s JOIN files f ON f.id = s.file
             WHERE f.path = ?1 ORDER BY s.line, s.name, s.kind",
        )?;
        let rows = statement.query_map([path], symbol_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// LM10a review: whether the symbol tables are there (a schema 4 code
    /// graph read before the indexer added them has none).
    pub fn has_symbols(&self) -> Result<bool> {
        let version: i64 = self
            .conn
            .pragma_query_value(None, "user_version", |r| r.get(0))?;
        Ok(version >= SCHEMA)
    }

    /// LM10: where the base's symbols of a file came from, if made.
    pub fn symbol_source(&self, path: &[u8]) -> Result<Option<SymbolSource>> {
        Ok(self
            .conn
            .prepare_cached(
                "SELECT s.digest, s.version, s.limited FROM symbol_files s JOIN files f ON f.id = s.file
                 WHERE f.path = ?1",
            )?
            .query_row([path], |r| {
                Ok(SymbolSource {
                    digest: r.get(0)?,
                    version: r.get(1)?,
                    limited: r.get(2)?,
                })
            })
            .optional()?)
    }

    /// LM10: where a task's symbols of a file it changed came from, if made.
    pub fn overlay_symbol_source(
        &self,
        session: &str,
        path: &[u8],
    ) -> Result<Option<SymbolSource>> {
        Ok(self
            .conn
            .prepare_cached(
                "SELECT digest, version, limited FROM overlay_symbol_files WHERE session = ?1 AND path = ?2",
            )?
            .query_row(params![session, path], |r| {
                Ok(SymbolSource {
                    digest: r.get(0)?,
                    version: r.get(1)?,
                    limited: r.get(2)?,
                })
            })
            .optional()?)
    }

    /// LM10: the base's (status, digest) of a file it holds.
    pub fn base_file(&self, path: &[u8]) -> Result<Option<(FileStatus, String)>> {
        let row: Option<(String, String)> = self
            .conn
            .prepare_cached("SELECT status, digest FROM files WHERE path = ?1")?
            .query_row([path], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        row.map(|(status, digest)| Ok((FileStatus::parse(&status)?, digest)))
            .transpose()
    }

    /// LM10: a task's (status, digest) of a file it changed (a primary-key
    /// lookup).
    pub fn overlay_row(
        &self,
        session: &str,
        path: &[u8],
    ) -> Result<Option<(OverlayStatus, Option<String>)>> {
        let row: Option<(String, Option<String>)> = self
            .conn
            .prepare_cached("SELECT status, digest FROM overlays WHERE session = ?1 AND path = ?2")?
            .query_row(params![session, path], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        row.map(|(status, digest)| Ok((OverlayStatus::parse(&status)?, digest)))
            .transpose()
    }

    /// LM10: a task's definitions of a file it changed, in line order.
    pub fn overlay_symbols_of(
        &self,
        session: &str,
        path: &[u8],
    ) -> Result<Vec<atlas_syntax::symbols::Symbol>> {
        let mut statement = self.conn.prepare_cached(
            "SELECT name, kind, line, end_line, digest, container FROM overlay_symbols
             WHERE session = ?1 AND path = ?2 ORDER BY line, name, kind",
        )?;
        let rows = statement.query_map(params![session, path], symbol_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// ND4: the base's owner of a file: None for a file it doesn't hold,
    /// `Some(None)` for one it holds that no system owns (ND4 review: that one
    /// stays no system's, not a neighbour's).
    pub fn owner_of(&self, path: &[u8]) -> Result<Option<Option<String>>> {
        Ok(self
            .conn
            .prepare_cached("SELECT owner FROM files WHERE path = ?1")?
            .query_row([path], |r| r.get::<_, Option<String>>(0))
            .optional()?)
    }

    /// ND4: the system that owns most of the base's files in `folder` (the
    /// root is empty), None when it holds none with an owner.
    pub fn folder_owner(&self, folder: &[u8]) -> Result<Option<String>> {
        Ok(self
            .conn
            .prepare_cached(
                "SELECT f.owner FROM files f JOIN folders d ON d.id = f.folder
                 WHERE d.path = ?1 AND f.owner IS NOT NULL
                 GROUP BY f.owner ORDER BY count(*) DESC, f.owner LIMIT 1",
            )?
            .query_row([folder], |r| r.get::<_, String>(0))
            .optional()?)
    }

    /// LM5a: a session's overlay rows (path, status), in path order, at most `limit`.
    pub fn overlay_files(
        &self,
        session: &str,
        limit: usize,
    ) -> Result<Vec<(Vec<u8>, OverlayStatus)>> {
        let mut statement = self.conn.prepare_cached(
            "SELECT path, status FROM overlays WHERE session = ?1 ORDER BY path LIMIT ?2",
        )?;
        let rows = statement.query_map(params![session, limit as i64], |r| {
            Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, String>(1)?))
        })?;
        rows.map(|row| {
            let (path, status) = row?;
            Ok((path, OverlayStatus::parse(&status)?))
        })
        .collect()
    }

    /// The session's view: base files its overlay didn't delete or change, and
    /// the files it added or changed, in path order.
    pub fn view(&self, session: &str) -> Result<Vec<ViewFile>> {
        let mut statement = self.conn.prepare(
            "SELECT path, digest, NULL FROM files f
                 WHERE NOT EXISTS (SELECT 1 FROM overlays o WHERE o.session = ?1 AND o.path = f.path)
             UNION ALL
             SELECT path, digest, status FROM overlays WHERE session = ?1 AND status != 'deleted'
             ORDER BY 1",
        )?;
        let rows = statement.query_map([session], |r| {
            Ok((
                r.get::<_, Vec<u8>>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, Option<String>>(2)?,
            ))
        })?;
        rows.map(|row| {
            let (path, digest, status) = row?;
            Ok(ViewFile {
                path,
                digest,
                origin: match status {
                    None => Origin::Base,
                    Some(status) => Origin::Overlay(OverlayStatus::parse(&status)?),
                },
            })
        })
        .collect()
    }
}

fn encode_notes(notes: &[Note]) -> String {
    serde_json::Value::Array(
        notes
            .iter()
            .map(|n| serde_json::json!({"code": n.code, "message": n.message}))
            .collect(),
    )
    .to_string()
}

fn decode_notes(text: &str) -> Result<Vec<Note>> {
    let value: serde_json::Value = serde_json::from_str(text)?;
    let notes = value.as_array().context("code graph notes aren't a list")?;
    notes
        .iter()
        .map(|n| {
            Ok(Note {
                code: n["code"].as_str().context("a note's code")?.to_owned(),
                message: n["message"]
                    .as_str()
                    .context("a note's message")?
                    .to_owned(),
            })
        })
        .collect()
}

/// A path's folder: everything before its last `/`, the root for none.
pub(super) fn parent_of(path: &[u8]) -> &[u8] {
    path.iter()
        .rposition(|b| *b == b'/')
        .map_or(&path[..0], |end| &path[..end])
}

/// Adds a session, or updates its row keeping its overlay and revision.
fn upsert_session(conn: &Connection, row: &SessionRow) -> Result<()> {
    conn.execute(
        "INSERT INTO overlay_sessions(session, worktree, head, merge_base, live, listed_at,
                                      tracking_limited, overlay_digest, revision)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 0)
         ON CONFLICT(session) DO UPDATE SET worktree = excluded.worktree,
             head = excluded.head, merge_base = excluded.merge_base, live = excluded.live,
             listed_at = excluded.listed_at, tracking_limited = excluded.tracking_limited",
        params![
            row.session,
            row.worktree,
            row.head,
            row.merge_base,
            row.live,
            row.listed_at,
            row.tracking_limited,
            ids::overlay_digest([])
        ],
    )?;
    Ok(())
}

/// Inserts `edges` with `insert`, whose parameters are `keys` and then the
/// edge's target, specifier, kind, count, confidence, resolver, reason and line.
fn insert_edges(
    tx: &Connection,
    insert: &str,
    keys: &[&dyn rusqlite::ToSql],
    edges: &[Edge],
) -> Result<()> {
    let mut statement = tx.prepare_cached(insert)?;
    for edge in edges {
        let (target, specifier) = match &edge.target {
            Target::Path(path) => (Some(path.as_slice()), None),
            Target::Unresolved(specifier) => (None, Some(specifier.as_str())),
        };
        let (kind, confidence) = (edge.kind.as_str(), edge.confidence.as_str());
        let mut values: Vec<&dyn rusqlite::ToSql> = keys.to_vec();
        values.extend_from_slice(&[
            &target,
            &specifier,
            &kind,
            &edge.count,
            &confidence,
            &edge.resolver,
            &edge.reason,
            &edge.line,
        ]);
        statement
            .execute(values.as_slice())
            .context("store a code graph edge")?;
    }
    Ok(())
}

pub struct BaseBatch<'a> {
    pub(super) tx: Transaction<'a>,
    folders: HashMap<Vec<u8>, i64>,
    /// A file's row or edges changed: the commit moves the revision (LM6).
    changed: bool,
}

/// LM6: a new database's first revision, from the clock in microseconds, so a
/// database made again never reuses a revision (and an old cursor) of the one
/// it replaced; each change adds one.
fn first_revision() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(1, |d| d.as_micros() as i64)
}

impl BaseBatch<'_> {
    fn folder(&mut self, path: &[u8]) -> Result<i64> {
        if let Some(id) = self.folders.get(path) {
            return Ok(*id);
        }
        let parent = if path.is_empty() {
            None
        } else {
            Some(self.folder(parent_of(path))?)
        };
        let id: i64 = self.tx.query_row(
            "INSERT INTO folders(path, parent) VALUES (?1, ?2)
             ON CONFLICT(path) DO UPDATE SET parent = excluded.parent RETURNING id",
            params![path, parent],
            |r| r.get(0),
        )?;
        self.folders.insert(path.to_vec(), id);
        Ok(id)
    }

    /// Stores a file and replaces its outgoing edges.
    pub fn put_file(&mut self, row: &FileRow, edges: &[Edge]) -> Result<()> {
        if row.path.is_empty() {
            bail!("a code graph file needs a path");
        }
        // Folders are made outside the file's savepoint: one a failed write made
        // is harmless (`finish_base` removes unused folders) and stays cached.
        let folder = self.folder(parent_of(&row.path))?;
        // A failed write leaves nothing of the file in the batch.
        let tx = self.tx.savepoint()?;
        let id: i64 = tx.query_row(
            "INSERT INTO files(file_id, path, folder, owner, language, size, lines, digest,
                               flags, status, stamp)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
             ON CONFLICT(path) DO UPDATE SET folder = excluded.folder, owner = excluded.owner,
                 language = excluded.language, size = excluded.size, lines = excluded.lines,
                 digest = excluded.digest, flags = excluded.flags, status = excluded.status,
                 stamp = excluded.stamp
             RETURNING id",
            params![
                ids::file_id(&row.path),
                row.path,
                folder,
                row.owner,
                row.language,
                row.size,
                row.lines,
                row.digest,
                row.flags,
                row.status.as_str(),
                row.stamp
            ],
            |r| r.get(0),
        )?;
        tx.prepare_cached("DELETE FROM file_edges WHERE source = ?1")?
            .execute([id])?;
        insert_edges(
            &tx,
            "INSERT INTO file_edges(source, target, specifier, kind, count, confidence, resolver,
                                    reason, line)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            &[&id],
            edges,
        )?;
        tx.commit()?;
        self.changed = true;
        Ok(())
    }

    /// LM6: stores a file the base build read, keeping its edges while its
    /// digest is the same. A row with the same content only takes its new stamp
    /// and doesn't move the revision; one whose digest changed loses its edges
    /// (they were the old content's) until the extraction sets them.
    pub fn put_row(&mut self, row: &FileRow) -> Result<()> {
        if row.path.is_empty() {
            bail!("a code graph file needs a path");
        }
        let folder = self.folder(parent_of(&row.path))?;
        let tx = self.tx.savepoint()?;
        type Stored = (
            i64,
            i64,
            Option<String>,
            Option<String>,
            i64,
            Option<i64>,
            String,
            u32,
            String,
        );
        let existing: Option<Stored> = tx
            .query_row(
                "SELECT id, folder, owner, language, size, lines, digest, flags, status
                 FROM files WHERE path = ?1",
                [&row.path],
                |r| {
                    Ok((
                        r.get(0)?,
                        r.get(1)?,
                        r.get(2)?,
                        r.get(3)?,
                        r.get(4)?,
                        r.get(5)?,
                        r.get(6)?,
                        r.get(7)?,
                        r.get(8)?,
                    ))
                },
            )
            .optional()?;
        match existing {
            Some((id, f, owner, language, size, lines, digest, flags, status))
                if f == folder
                    && owner == row.owner
                    && language == row.language
                    && size == row.size
                    && lines == row.lines
                    && digest == row.digest
                    && flags == row.flags
                    && status == row.status.as_str() =>
            {
                tx.prepare_cached("UPDATE files SET stamp = ?2 WHERE id = ?1")?
                    .execute(params![id, row.stamp])?;
            }
            existing => {
                let stale = existing
                    .as_ref()
                    .is_some_and(|(_, _, _, _, _, _, digest, _, _)| *digest != row.digest);
                let id: i64 = tx.query_row(
                    "INSERT INTO files(file_id, path, folder, owner, language, size, lines, digest,
                                       flags, status, stamp)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                     ON CONFLICT(path) DO UPDATE SET folder = excluded.folder,
                         owner = excluded.owner, language = excluded.language,
                         size = excluded.size, lines = excluded.lines, digest = excluded.digest,
                         flags = excluded.flags, status = excluded.status, stamp = excluded.stamp
                     RETURNING id",
                    params![
                        ids::file_id(&row.path),
                        row.path,
                        folder,
                        row.owner,
                        row.language,
                        row.size,
                        row.lines,
                        row.digest,
                        row.flags,
                        row.status.as_str(),
                        row.stamp
                    ],
                    |r| r.get(0),
                )?;
                if stale {
                    tx.prepare_cached("DELETE FROM file_edges WHERE source = ?1")?
                        .execute([id])?;
                }
                self.changed = true;
            }
        }
        tx.commit()?;
        Ok(())
    }

    /// Records, with this batch, how many of the listing's files the build has
    /// committed (`begin_base`'s resume point).
    pub fn resume_at(&mut self, done: i64) -> Result<()> {
        self.tx
            .prepare_cached("UPDATE meta SET resume = ?1 WHERE id = 1")?
            .execute([done])?;
        Ok(())
    }

    /// A stored file's new owner (LM3: a new map can move an unchanged file).
    pub fn set_owner(&mut self, path: &[u8], owner: Option<&str>) -> Result<()> {
        self.tx
            .prepare_cached("UPDATE files SET owner = ?2 WHERE path = ?1")?
            .execute(params![path, owner])?;
        self.changed = true;
        Ok(())
    }

    /// Replaces a stored file's outgoing edges (LM3b), in a savepoint.
    pub fn set_edges(&mut self, path: &[u8], edges: &[Edge]) -> Result<()> {
        let tx = self.tx.savepoint()?;
        let id: Option<i64> = tx
            .query_row("SELECT id FROM files WHERE path = ?1", [path], |r| r.get(0))
            .optional()?;
        let Some(id) = id else {
            bail!("no code graph file to give edges");
        };
        tx.prepare_cached("DELETE FROM file_edges WHERE source = ?1")?
            .execute([id])?;
        insert_edges(
            &tx,
            "INSERT INTO file_edges(source, target, specifier, kind, count, confidence, resolver,
                                    reason, line)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            &[&id],
            edges,
        )?;
        tx.commit()?;
        self.changed = true;
        Ok(())
    }

    /// Stores (or replaces) a file's parse result for one analyzer (LM3b).
    pub fn put_parsed(
        &mut self,
        path: &[u8],
        analyzer: &str,
        digest: &str,
        data: &[u8],
    ) -> Result<()> {
        self.tx
            .prepare_cached(
                "INSERT INTO parsed(path, analyzer, digest, data) VALUES (?1, ?2, ?3, ?4)
                 ON CONFLICT(path, analyzer) DO UPDATE SET digest = excluded.digest,
                     data = excluded.data",
            )?
            .execute(params![path, analyzer, digest, data])?;
        Ok(())
    }

    /// Drops parse results of files no longer stored, and those of other
    /// cache keys (another analyzer build) (LM3b).
    pub fn prune_parsed(&mut self, keep: &[String]) -> Result<()> {
        self.tx.execute(
            "DELETE FROM parsed WHERE path NOT IN (SELECT path FROM files)",
            [],
        )?;
        let mut statement = self.tx.prepare("SELECT DISTINCT analyzer FROM parsed")?;
        let keys: Vec<String> = statement
            .query_map([], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        drop(statement);
        for key in keys.iter().filter(|k| !keep.contains(k)) {
            self.tx
                .execute("DELETE FROM parsed WHERE analyzer = ?1", [key])?;
        }
        Ok(())
    }

    /// LM10: each stored file's symbols' source (its digest then, and the
    /// extraction's version), by path.
    pub fn symbol_sources(&self) -> Result<HashMap<Vec<u8>, (String, String)>> {
        let mut statement = self.tx.prepare_cached(
            "SELECT f.path, s.digest, s.version FROM symbol_files s JOIN files f ON f.id = s.file",
        )?;
        let rows = statement.query_map([], |r| {
            Ok((r.get::<_, Vec<u8>>(0)?, (r.get(1)?, r.get(2)?)))
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// LM10: a file's definitions, from the content with `digest`.
    pub fn set_symbols(
        &mut self,
        path: &[u8],
        digest: &str,
        version: &str,
        found: &atlas_syntax::symbols::Definitions,
    ) -> Result<()> {
        let symbols = &found.symbols;
        let tx = self.tx.savepoint()?;
        let id: Option<i64> = tx
            .query_row("SELECT id FROM files WHERE path = ?1", [path], |r| r.get(0))
            .optional()?;
        let Some(id) = id else {
            bail!("no code graph file to give symbols");
        };
        tx.prepare_cached("DELETE FROM symbols WHERE file = ?1")?
            .execute([id])?;
        {
            let mut insert = tx.prepare_cached(
                "INSERT INTO symbols(file, name, kind, line, end_line, digest, container) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            )?;
            for symbol in symbols {
                insert.execute(params![
                    id,
                    symbol.name,
                    symbol.kind,
                    symbol.line,
                    symbol.end_line,
                    symbol.digest,
                    symbol.container
                ])?;
            }
        }
        tx.prepare_cached(
            "INSERT INTO symbol_files(file, digest, version, limited) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(file) DO UPDATE SET digest = excluded.digest, version = excluded.version,
                 limited = excluded.limited",
        )?
        .execute(params![
            id,
            digest,
            version,
            found.limit.map(|l| l.as_str())
        ])?;
        tx.commit()?;
        Ok(())
    }

    /// Removes a file and its outgoing edges.
    pub fn remove_file(&mut self, path: &[u8]) -> Result<()> {
        let removed = self
            .tx
            .prepare_cached("DELETE FROM files WHERE path = ?1")?
            .execute([path])?;
        self.changed |= removed > 0;
        Ok(())
    }

    /// Commits. A batch that changed a file's row or edges moves the base's
    /// revision (LM6: readers' file indexes and cursors are valid for one
    /// revision); parse results, resume points and unchanged files don't.
    pub fn commit(self) -> Result<()> {
        if self.changed {
            self.tx
                .execute("UPDATE meta SET revision = revision + 1 WHERE id = 1", [])?;
        }
        self.tx.commit()?;
        Ok(())
    }
}

pub struct OverlayBatch<'a> {
    tx: Transaction<'a>,
    session: String,
    changed: bool,
}

impl OverlayBatch<'_> {
    /// Stores a changed file of the session and replaces its outgoing edges
    /// (a deleted file has none).
    pub fn put(&mut self, row: &OverlayRow, edges: &[Edge]) -> Result<()> {
        if row.status == OverlayStatus::Deleted && !edges.is_empty() {
            bail!("a deleted file has no edges");
        }
        // A failed write leaves nothing of the file in the batch.
        let tx = self.tx.savepoint()?;
        tx.prepare_cached(
            "INSERT INTO overlays(session, path, base_digest, digest, status, size, language,
                                      observed_at, extracted_at, stale)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                 ON CONFLICT(session, path) DO UPDATE SET base_digest = excluded.base_digest,
                     digest = excluded.digest, status = excluded.status, size = excluded.size,
                     language = excluded.language, observed_at = excluded.observed_at,
                     extracted_at = excluded.extracted_at, stale = excluded.stale",
        )?
        .execute(params![
            self.session,
            row.path,
            row.base_digest,
            row.digest,
            row.status.as_str(),
            row.size,
            row.language,
            row.observed_at,
            row.extracted_at,
            row.stale
        ])
        .context("store a code graph overlay")?;
        tx.prepare_cached("DELETE FROM overlay_edges WHERE session = ?1 AND source = ?2")?
            .execute(params![self.session, row.path])?;
        insert_edges(
            &tx,
            "INSERT INTO overlay_edges(session, source, target, specifier, kind, count, confidence,
                                       resolver, reason, line)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            &[&self.session, &row.path],
            edges,
        )?;
        tx.commit()?;
        self.changed = true;
        Ok(())
    }

    /// LM5a: the base's digest of `path`, if it holds it.
    pub fn base_digest(&self, path: &[u8]) -> Result<Option<String>> {
        Ok(self
            .tx
            .prepare_cached("SELECT digest FROM files WHERE path = ?1")?
            .query_row([path], |r| r.get(0))
            .optional()?)
    }

    /// LM5a: the session's row of `path` (status, digest, base digest, stale),
    /// if any.
    pub fn existing(&self, path: &[u8]) -> Result<Option<Existing>> {
        let row: Option<(String, Option<String>, Option<String>, bool)> = self
            .tx
            .prepare_cached(
                "SELECT status, digest, base_digest, stale FROM overlays
                 WHERE session = ?1 AND path = ?2",
            )?
            .query_row(params![self.session, path], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
            })
            .optional()?;
        row.map(|(status, digest, base, stale)| {
            Ok((OverlayStatus::parse(&status)?, digest, base, stale))
        })
        .transpose()
    }

    /// Whether anything was written or removed.
    pub fn changed(&self) -> bool {
        self.changed
    }

    /// LM5b: the session's view as stored files (path, status, digest, size),
    /// in path order: the base without the session's overlaid paths, plus its
    /// added and modified files, as this batch has written them so far.
    pub fn view_rows(&self) -> Result<Vec<StoredFile>> {
        let mut statement = self.tx.prepare_cached(
            "SELECT path, status, digest, size FROM files f
                 WHERE NOT EXISTS (SELECT 1 FROM overlays o WHERE o.session = ?1 AND o.path = f.path)
             UNION ALL
             SELECT path, NULL, digest, size FROM overlays WHERE session = ?1 AND status != 'deleted'
             ORDER BY 1",
        )?;
        let rows = statement.query_map([&self.session], |r| {
            Ok((
                r.get::<_, Vec<u8>>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, Option<i64>>(3)?,
            ))
        })?;
        rows.map(|row| {
            let (path, status, digest, size) = row?;
            let status = match status {
                Some(status) => FileStatus::parse(&status)?,
                // An overlaid link or special file, as the base stores one.
                None if digest == "link" || digest == "other" => FileStatus::Skipped,
                None => FileStatus::Extracted,
            };
            Ok((path, status, digest, size.unwrap_or(0)))
        })
        .collect()
    }

    /// LM5b: the session's added and modified files (path, digest), in path
    /// order.
    pub fn changed_files(&self) -> Result<Vec<(Vec<u8>, String)>> {
        let mut statement = self.tx.prepare_cached(
            "SELECT path, digest FROM overlays
             WHERE session = ?1 AND status != 'deleted' ORDER BY path",
        )?;
        let rows = statement.query_map([&self.session], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// LM5b: a base file's cached parse result for one analyzer, when it was
    /// parsed from `digest`'s bytes.
    pub fn cached_parse(
        &self,
        path: &[u8],
        analyzer: &str,
        digest: &str,
    ) -> Result<Option<Vec<u8>>> {
        Ok(self
            .tx
            .prepare_cached(
                "SELECT data FROM parsed WHERE path = ?1 AND analyzer = ?2 AND digest = ?3",
            )?
            .query_row(params![path, analyzer, digest], |r| r.get(0))
            .optional()?)
    }

    /// LM5b: an overlaid file's stored edges, in the store's order.
    pub fn edges_of(&self, path: &[u8]) -> Result<Vec<Edge>> {
        let mut statement = self.tx.prepare_cached(
            "SELECT target, specifier, kind, count, confidence, resolver, reason, line
             FROM overlay_edges WHERE session = ?1 AND source = ?2
             ORDER BY kind, target IS NOT NULL, target, specifier",
        )?;
        let rows = statement.query_map(params![self.session, path], |r| {
            Ok((
                r.get::<_, Option<Vec<u8>>>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, u32>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, String>(5)?,
                r.get::<_, Option<String>>(6)?,
                r.get::<_, Option<u32>>(7)?,
            ))
        })?;
        rows.map(|row| {
            let (target, specifier, kind, count, confidence, resolver, reason, line) = row?;
            Ok(Edge {
                target: match (target, specifier) {
                    (Some(path), _) => Target::Path(path),
                    (None, specifier) => Target::Unresolved(specifier.unwrap_or_default()),
                },
                kind: EdgeKind::parse(&kind)?,
                count,
                confidence: Confidence::parse(&confidence)?,
                resolver,
                reason,
                line,
            })
        })
        .collect()
    }

    /// TR1b: records what a resolution left unresolved, kept for the languages
    /// it didn't evaluate. A change moves the revision, so readers read again.
    pub fn set_unresolved(&mut self, unresolved: &Unresolved) -> Result<()> {
        let stored: String = self.tx.query_row(
            "SELECT edges_unresolved FROM overlay_sessions WHERE session = ?1",
            [&self.session],
            |r| r.get(0),
        )?;
        let mut map: BTreeMap<String, usize> = if unresolved.all {
            BTreeMap::new()
        } else {
            serde_json::from_str(&stored).unwrap_or_default()
        };
        // A key an earlier version kept (`cut`) is replaced by the languages'.
        map.remove("cut");
        for (language, count) in &unresolved.languages {
            let kept = map.get(language).copied().unwrap_or(0);
            let n = match *count {
                Count::Exactly(n) => n,
                Count::AtLeast { past, total } => past.max(kept).min(total),
            };
            map.insert(language.clone(), n);
        }
        map.retain(|_, n| *n > 0);
        let value = serde_json::to_string(&map)?;
        if value != stored {
            self.tx.execute(
                "UPDATE overlay_sessions SET edges_unresolved = ?2 WHERE session = ?1",
                params![self.session, value],
            )?;
            self.changed = true;
        }
        Ok(())
    }

    /// LM5b: replaces an overlaid file's edges, when they differ.
    pub fn set_edges(&mut self, path: &[u8], edges: &[Edge]) -> Result<bool> {
        if self.edges_of(path)? == edges {
            return Ok(false);
        }
        let tx = self.tx.savepoint()?;
        tx.prepare_cached("DELETE FROM overlay_edges WHERE session = ?1 AND source = ?2")?
            .execute(params![self.session, path])?;
        insert_edges(
            &tx,
            "INSERT INTO overlay_edges(session, source, target, specifier, kind, count, confidence,
                                       resolver, reason, line)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            &[&self.session, &path],
            edges,
        )?;
        tx.commit()?;
        self.changed = true;
        Ok(true)
    }

    /// LM10: where the session's symbols of a file came from, if made.
    pub fn symbol_source(&self, path: &[u8]) -> Result<Option<SymbolSource>> {
        Ok(self
            .tx
            .prepare_cached(
                "SELECT digest, version, limited FROM overlay_symbol_files WHERE session = ?1 AND path = ?2",
            )?
            .query_row(params![self.session, path], |r| {
                Ok(SymbolSource {
                    digest: r.get(0)?,
                    version: r.get(1)?,
                    limited: r.get(2)?,
                })
            })
            .optional()?)
    }

    /// LM10: a changed file's definitions in the session's worktree, made from
    /// the content with `digest` (None: a deleted file, none).
    pub fn set_symbols(
        &mut self,
        path: &[u8],
        digest: Option<&str>,
        found: &atlas_syntax::symbols::Definitions,
    ) -> Result<()> {
        let symbols = &found.symbols;
        let tx = self.tx.savepoint()?;
        tx.prepare_cached(
            "INSERT INTO overlay_symbol_files(session, path, digest, version, limited)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(session, path) DO UPDATE SET digest = excluded.digest,
                 version = excluded.version, limited = excluded.limited",
        )?
        .execute(params![
            self.session,
            path,
            digest,
            atlas_syntax::symbols::VERSION,
            found.limit.map(|l| l.as_str())
        ])?;
        tx.prepare_cached("DELETE FROM overlay_symbols WHERE session = ?1 AND path = ?2")?
            .execute(params![self.session, path])?;
        {
            let mut insert = tx.prepare_cached(
                "INSERT INTO overlay_symbols(session, path, name, kind, line, end_line, digest, container)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )?;
            for symbol in symbols {
                insert.execute(params![
                    self.session,
                    path,
                    symbol.name,
                    symbol.kind,
                    symbol.line,
                    symbol.end_line,
                    symbol.digest,
                    symbol.container
                ])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    /// Removes a file from the session's overlay (the worktree matches the
    /// base again).
    pub fn remove(&mut self, path: &[u8]) -> Result<()> {
        let removed = self
            .tx
            .prepare_cached("DELETE FROM overlays WHERE session = ?1 AND path = ?2")?
            .execute(params![self.session, path])?;
        self.changed |= removed > 0;
        Ok(())
    }

    /// Commits, and returns the session's revision and overlay digest.
    pub fn commit(self) -> Result<(i64, String)> {
        let rows: Vec<(Vec<u8>, Option<String>)> = {
            let mut statement = self
                .tx
                .prepare("SELECT path, digest FROM overlays WHERE session = ?1")?;
            let rows = statement.query_map([&self.session], |r| Ok((r.get(0)?, r.get(1)?)))?;
            rows.collect::<rusqlite::Result<_>>()?
        };
        let digest = ids::overlay_digest(rows.iter().map(|(p, d)| (p.as_slice(), d.as_deref())));
        let revision: i64 = self.tx.query_row(
            "UPDATE overlay_sessions SET overlay_digest = ?2,
                 revision = revision + ?3 WHERE session = ?1 RETURNING revision",
            params![self.session, digest, self.changed as i64],
            |r| r.get(0),
        )?;
        self.tx.commit()?;
        Ok((revision, digest))
    }
}

/// The database's path in a project folder.
pub fn database_path(project_dir: &Path) -> PathBuf {
    project_dir.join(FILE_NAME)
}
