//! Inventory admission for the analysis worker (SM04). Lists the repository with
//! repository-local ignore rules only, classifies entries without following links,
//! reads admitted files once from the root descriptor, and re-checks the repository
//! afterwards so an edit during capture is reported instead of published.
//!
//! Every result is a function of repository bytes and the profile: paths are sorted
//! by bytes, budgets are applied in a fixed order, and no wall clock, mtime or
//! traversal order reaches the output.

use crate::review::GitReader;
use anyhow::{bail, Context, Result};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::CString;
use std::fs::File;
use std::io::Read;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::os::unix::io::{AsRawFd, FromRawFd};
use std::path::Path;

/// Admission bounds. Part of the analysis profile, so part of the fingerprint.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    pub max_files: usize,
    /// Files larger than this are hashed but never handed to adapters.
    pub max_kept_file_bytes: u64,
    /// Total bytes handed to adapters, declarations first.
    pub max_kept_bytes: u64,
    /// Files larger than this are not read; their digest covers size only.
    pub max_hashed_file_bytes: u64,
}

/// The default profile (v2, SM27): measured to map typical large repositories
/// (cal.com, Kubernetes) completely, under about 10 s and 512 MiB.
pub const DEFAULT_LIMITS: Limits = Limits {
    max_files: 50_000,
    max_kept_file_bytes: 1024 * 1024,
    max_kept_bytes: 256 * 1024 * 1024,
    max_hashed_file_bytes: 16 * 1024 * 1024,
};

/// SM27's "Read everything" profile: the measured ceiling (MAP_SUPPORT_MATRIX).
pub const EVERYTHING_LIMITS: Limits = Limits {
    max_files: 250_000,
    max_kept_file_bytes: 8 * 1024 * 1024,
    max_kept_bytes: 512 * 1024 * 1024,
    max_hashed_file_bytes: 16 * 1024 * 1024,
};

/// What admission found at a path. Nothing here follows a link or enters a gitlink.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Kind {
    /// A regular file with the SHA-256 of its content, or of its size when oversized.
    Regular {
        digest: [u8; 32],
        size: u64,
        executable: bool,
        oversized: bool,
    },
    /// A symbolic link with its target bytes; never followed.
    Symlink { target: Vec<u8> },
    /// A submodule (index mode 160000, with its commit) or an untracked nested repository.
    Gitlink { commit: Option<String> },
    /// A directory, FIFO, socket or device where the index expects a file.
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub path: Vec<u8>,
    pub kind: Kind,
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Stats {
    pub files: usize,
    pub regular: usize,
    pub kept_files: usize,
    pub kept_bytes: u64,
    pub not_kept: usize,
    pub oversized: usize,
    pub symlinks: usize,
    pub gitlinks: usize,
    pub other: usize,
    /// Tracked files outside a sparse checkout (skip-worktree, P0.14): not on
    /// disk, so not read, and never "a listed path vanished".
    pub sparse: usize,
    /// P0.12: how many files the repository lists, and how many of them a
    /// repository over `max_files` leaves off the map.
    pub listed: usize,
    pub unlisted: usize,
}

/// One consistent capture of the repository.
pub struct Inventory {
    pub entries: Vec<Entry>,
    /// Content handed to adapters, by path.
    pub kept: BTreeMap<Vec<u8>, Vec<u8>>,
    /// `HEAD` commit, or empty for an unborn branch.
    pub head: String,
    /// SHA-256 (hex) of `git ls-files --stage -z`.
    pub index_sha256: String,
    /// P0.13: `stamps_digest` of this capture's first pass.
    pub stamps_sha256: String,
    pub stats: Stats,
    /// Regular files whose content isn't the project's own code (SM21): minified,
    /// bundled, vendored or generated, by name or folder (`is_bundled`), by the
    /// repository's `linguist-vendored`/`linguist-generated` attributes, or by
    /// lines averaging over 1,000 bytes. They never make the map partial; those
    /// known before reading (names, folders, attributes) are also read last.
    pub peripheral: BTreeSet<Vec<u8>>,
    /// The repository's attributes couldn't be read (a reply over the limit, for
    /// example): code they mark counts as the project's, with a note.
    pub attributes_unread: bool,
}

/// The repository changed while it was being captured; the caller retries.
#[derive(Debug)]
pub struct Changing(pub String);

impl std::fmt::Display for Changing {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "repository changed during capture: {}", self.0)
    }
}

impl std::error::Error for Changing {}

/// The repository lists more files than the analysis profile admits.
#[derive(Debug)]
pub struct TooManyFiles(pub usize);

impl std::fmt::Display for TooManyFiles {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "Project contains more than {} files; the architecture inventory limit is reached",
            self.0
        )
    }
}

impl std::error::Error for TooManyFiles {}

/// File names whose content adapters read first (SM06/SM10 declarations).
pub fn is_declaration(path: &[u8]) -> bool {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    let lower = name.to_ascii_lowercase();
    let exact: &[&[u8]] = &[
        b"package.json",
        b"cargo.toml",
        b"pyproject.toml",
        b"package.swift",
        b"project.pbxproj",
        b"go.mod",
        b"go.work",
        b"setup.cfg",
        b"setup.py",
        b"kustomization.yaml",
        b"kustomization.yml",
        b"skaffold.yaml",
        b"chart.yaml",
        b".dockerignore",
        b"tsconfig.json",
        b"pnpm-workspace.yaml",
        // SM14.1: a Next.js config decides which files are routes.
        b"next.config.js",
        b"next.config.mjs",
        b"next.config.cjs",
        b"next.config.ts",
        b"next.config.mts",
        // SM24: a Cloudflare Workers configuration.
        b"wrangler.json",
        b"wrangler.jsonc",
        b"wrangler.toml",
    ];
    exact.contains(&lower.as_slice())
        // SM14.4: TypeScript configurations, including `extends` bases such as
        // `tsconfig.base.json`, decide how imports resolve.
        || ((lower.starts_with(b"tsconfig") || lower.starts_with(b"jsconfig"))
            && (lower.ends_with(b".json") || lower.ends_with(b".jsonc")))
        // SM25: a Podman-style Containerfile too; a source file named like a
        // Dockerfile variant (`dockerfile.rs`) isn't one (MR2).
        || super::dockerimage::is_dockerfile(path)
        || ((lower.starts_with(b"compose") || lower.starts_with(b"docker-compose"))
            && (lower.ends_with(b".yml") || lower.ends_with(b".yaml")))
        || supabase_declaration(path)
}

/// SM25: a Supabase project's `config.toml` and its migrations, which declare
/// its name and its tables.
fn supabase_declaration(path: &[u8]) -> bool {
    let parts: Vec<&[u8]> = path.split(|b| *b == b'/').collect();
    match parts.as_slice() {
        [.., b"supabase", b"config.toml"] => true,
        [.., b"supabase", b"migrations", file] => file.ends_with(b".sql"),
        _ => false,
    }
}

/// Source code an adapter parses: web sources and JSON (`js_index`), Python,
/// Swift, Rust and Go. Its own set on purpose (JSON, `.pyi`, by suffix): what
/// the capture reads for the adapters, not `atlas_syntax::filetypes`.
pub fn is_source(path: &[u8]) -> bool {
    crate::js_index::supported(path)
        || [b".py".as_slice(), b".pyi", b".swift", b".rs", b".go"]
            .iter()
            .any(|ext| path.ends_with(ext))
}

/// Minified, bundled or vendored code by its name or folder (SM21):
/// `*.min.js`, `*.min.css`, `*.bundled.js`, `*.bundle.js`, or anything under a
/// `vendor`, `third_party` or `node_modules` folder.
pub fn is_bundled(path: &[u8]) -> bool {
    let lower = path.to_ascii_lowercase();
    let mut parts = lower.rsplit(|b| *b == b'/');
    let name = parts.next().unwrap_or(&lower);
    [
        b".min.js".as_slice(),
        b".min.css",
        b".bundled.js",
        b".bundle.js",
    ]
    .iter()
    .any(|suffix| name.ends_with(suffix))
        || parts.any(|folder| matches!(folder, b"vendor" | b"third_party" | b"node_modules"))
}

/// Lines averaging over this many bytes mark generated or minified code (SM21).
pub const LONG_LINE_BYTES: u64 = 1_000;

/// Whether a file's content can change the map: build and deployment files,
/// source code other than plain JSON, and YAML (raw Kubernetes manifests), but
/// no lockfile. Images, fonts, data and the like cannot.
pub fn content_is_mapped(path: &[u8]) -> bool {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    let lower = name.to_ascii_lowercase();
    const LOCKFILES: &[&[u8]] = &[
        b"package-lock.json",
        b"npm-shrinkwrap.json",
        b"pnpm-lock.yaml",
    ];
    if LOCKFILES.contains(&lower.as_slice()) {
        return false;
    }
    is_declaration(path)
        || (is_source(path) && !lower.ends_with(b".json"))
        || lower.ends_with(b".yaml")
        || lower.ends_with(b".yml")
}

/// Opens `git` for `root` and checks it is the registered repository.
pub fn reader(root: &Path, common: &Path, deadline: std::time::Instant) -> Result<GitReader> {
    let git = GitReader::until(root, deadline)?;
    crate::review::verify_identity(&git, common)?;
    Ok(git)
}

/// The listing commands, with global and system excludes disabled so only
/// repository-local ignore rules apply.
struct Listing {
    head: String,
    /// SHA-256 of the full `ls-files --stage -z` output: the index as listed.
    index_sha256: String,
    paths: BTreeSet<Vec<u8>>,
    /// Paths listed before `max_files` kept the first-ranked (P0.12).
    listed: usize,
    /// Index mode and object for each tracked path (first stage wins), and
    /// whether it is skip-worktree (P0.14): a file outside a sparse checkout
    /// when it isn't on disk, an ordinary file when it is (`update-index
    /// --skip-worktree` on a file kept locally).
    modes: BTreeMap<Vec<u8>, (Vec<u8>, String, bool)>,
    /// Skip-worktree entries of a sparse checkout, counted and never listed.
    sparse: usize,
}

const NO_EXCLUDES: [&str; 2] = ["-c", "core.excludesFile=/dev/null"];

/// P0.7: files the system and editors write beside a repository's own files,
/// never part of a map, tracked or not: Finder's `.DS_Store` and folder
/// `Icon\r`, AppleDouble `._*` files, a volume root's system folders, Xcode's
/// window state, Vim swap files (`.name.swp` … `.name.swa`), Emacs
/// auto-saves (`#name#`), locks (`.#name`) and backups (`name~`), JetBrains'
/// safe-write files and Kate's swap files, and the temporary file of an
/// atomic save of any of these (Foundation's `<name>.sb-<8 hex>-<6>`, how
/// Xcode replaces its window state). They are written while a user
/// works, so a capture that listed them could keep failing as "changing",
/// and the map would read differently on another Mac. A fixed list, not the
/// user's global excludes, so maps stay a function of the repository.
pub fn is_clutter(path: &[u8]) -> bool {
    const FOLDERS: [&[u8]; 6] = [
        b".Spotlight-V100",
        b".Trashes",
        b".fseventsd",
        b".TemporaryItems",
        b".DocumentRevisions-V100",
        b".AppleDouble",
    ];
    let path = path.strip_suffix(b"/").unwrap_or(path);
    let mut components = path.split(|b| *b == b'/').peekable();
    while let Some(component) = components.next() {
        if FOLDERS.contains(&component) {
            return true;
        }
        if components.peek().is_none() {
            return clutter_name(component);
        }
    }
    false
}

fn clutter_name(name: &[u8]) -> bool {
    const NAMES: [&[u8]; 3] = [b".DS_Store", b"Icon\r", b"UserInterfaceState.xcuserstate"];
    // Foundation's atomic save writes `<name>.sb-<8 hex>-<6 alphanumerics>`
    // beside the file, then renames it over the file.
    if let Some(base) = name.len().checked_sub(19).map(|at| name.split_at(at)) {
        let (base, suffix) = base;
        if !base.is_empty()
            && suffix.starts_with(b".sb-")
            && suffix[4..12].iter().all(u8::is_ascii_hexdigit)
            && suffix[12] == b'-'
            && suffix[13..].iter().all(u8::is_ascii_alphanumeric)
        {
            return clutter_name(base);
        }
    }
    let vim_swap = name.len() > 5
        && name.starts_with(b".")
        && name[name.len() - 4..name.len() - 1] == *b".sw"
        && (b'a'..=b'p').contains(&name[name.len() - 1]);
    NAMES.contains(&name)
        || name.starts_with(b"._")
        || vim_swap
        || (name.len() > 2 && name.starts_with(b"#") && name.ends_with(b"#"))
        || name.starts_with(b".#")
        || (name.len() > 1 && name.ends_with(b"~"))
        || name.ends_with(b"___jb_tmp___")
        || name.ends_with(b"___jb_old___")
        || name.ends_with(b".kate-swp")
}

/// The longest listing record accepted: a stage record's fields and a path.
/// The longest listing record accepted: a stage record's fields and a path
/// (the index's paths are refused past 4,096 bytes anyway).
const RECORD_LIMIT: usize = 8 * 1024;
/// Bytes of deleted paths held while listing: deletions alone never make a
/// repository too large to map (SM27 review).
const MAX_DELETED_BYTES: usize = 64 * 1024 * 1024;
/// Time for one listing; the worker's deadline bounds them all.
const LISTING_SECONDS: u64 = 60;

/// P0.12: a repository may list this many times `max_files` (1,000,000 for
/// the app's profile); past `max_files` the listing keeps the files that matter
/// most (see `listing_rank`), past this none. A run lists two or three times
/// (`quick_stamps`, the capture and its re-check) and a card's file list once
/// per page, so the ceiling keeps those within their deadlines.
pub const LISTED_FACTOR: usize = 4;

/// P0.12: which files a repository over `max_files` keeps, lowest first, then by
/// path: build and deployment files, nested repositories and submodules (0),
/// then the project's source code (1), then bundled, vendored or generated code
/// and everything else (2).
fn listing_rank(path: &[u8], gitlink: bool) -> u8 {
    if gitlink || path.ends_with(b"/") {
        0
    } else if is_bundled(path) {
        2
    } else if is_declaration(path) {
        0
    } else if is_source(path) || content_is_mapped(path) {
        1
    } else {
        2
    }
}

/// The listings are streamed (SM27): records are parsed as Git prints them, so
/// no listing is held whole. Past `max_files` the listing keeps the `max_files`
/// files that rank first (`listing_rank`, then path) and counts the rest
/// (P0.12); past `LISTED_FACTOR` times `max_files` it stops: [`TooManyFiles`].
fn list(git: &GitReader, limits: Limits) -> Result<Listing> {
    let ceiling = limits.max_files.saturating_mul(LISTED_FACTOR);
    let (unborn, head, _) =
        git.status_bytes(&["rev-parse", "--verify", "--quiet", "HEAD"], 4096)?;
    let head = if unborn {
        String::new()
    } else {
        String::from_utf8(head)?.trim().to_owned()
    };
    let too_many = || -> anyhow::Error { TooManyFiles(ceiling).into() };
    let mut deleted: BTreeSet<Vec<u8>> = BTreeSet::new();
    let mut deleted_bytes = 0usize;
    let complete = git.records(
        &[
            NO_EXCLUDES[0],
            NO_EXCLUDES[1],
            "ls-files",
            "--deleted",
            "-z",
        ],
        None,
        RECORD_LIMIT,
        LISTING_SECONDS,
        &mut |path| {
            if !path.is_empty() {
                deleted_bytes += path.len();
                deleted.insert(path.to_vec());
            }
            deleted_bytes <= MAX_DELETED_BYTES
        },
    )?;
    if !complete {
        return Err(too_many());
    }
    let mut modes = BTreeMap::new();
    // Kept paths by (rank, path): past `max_files` the last is dropped (P0.12).
    let mut ranked: BTreeSet<(u8, Vec<u8>)> = BTreeSet::new();
    let mut listed = 0usize;
    let mut last_tracked: Vec<u8> = Vec::new();
    // P0.14: with sparse checkout on (and files outside its patterns not
    // expected), Git clears the skip-worktree bit of every file present on disk
    // when it reads the index, so an `S` entry is outside the checkout: counted,
    // never stored, and not counted against `max_files` (a large sparse
    // monorepo maps). Otherwise `S` marks files kept locally (`update-index
    // --skip-worktree`, a handful): listed, and decided by presence on disk.
    let setting = |key: &str| -> Result<bool> {
        let (unset, value, _) = git.status_bytes(&["config", "--bool", "--get", key], 64)?;
        Ok(!unset && value.trim_ascii() == b"true")
    };
    let sparse_checkout =
        setting("core.sparseCheckout")? && !setting("sparse.expectFilesOutsideOfPatterns")?;
    let mut sparse = 0usize;
    let mut digest = Sha256::new();
    let mut problem: Option<anyhow::Error> = None;
    // `-t` tags each record (`H`, or `S` for a skip-worktree entry outside a sparse
    // checkout, P0.14). The digest is of the record without its tag: exactly
    // `ls-files --stage -z`, which the runtime's own check hashes.
    let complete = git.records(
        &[
            NO_EXCLUDES[0],
            NO_EXCLUDES[1],
            "ls-files",
            "--stage",
            "-t",
            "-z",
        ],
        None,
        RECORD_LIMIT,
        LISTING_SECONDS,
        &mut |tagged| {
            if tagged.is_empty() {
                digest.update([0u8]);
                return true;
            }
            let (outside, record) = match tagged {
                [tag, b' ', record @ ..] => (tag.eq_ignore_ascii_case(&b'S'), record),
                _ => {
                    problem = Some(anyhow::anyhow!("malformed ls-files --stage -t record"));
                    return false;
                }
            };
            digest.update(record);
            digest.update([0u8]);
            // "<mode> <object> <stage>\t<path>"
            let parsed = (|| -> Result<()> {
                let tab = record
                    .iter()
                    .position(|b| *b == b'\t')
                    .context("malformed ls-files --stage record")?;
                let (meta, path) = (&record[..tab], &record[tab + 1..]);
                let mut fields = meta.split(|b| *b == b' ');
                let mode = fields.next().context("malformed ls-files mode")?.to_vec();
                let object = String::from_utf8(
                    fields.next().context("malformed ls-files object")?.to_vec(),
                )?;
                // A hand-written index can name any path; never open one outside the root.
                if !super::text::is_safe_relative(path) {
                    bail!("The Git index lists an unsafe path; the repository was not analyzed");
                }
                if outside && sparse_checkout {
                    sparse += 1;
                } else if !deleted.contains(path) && !is_clutter(path) && path != last_tracked {
                    // Stages of one conflicted path come together; it counts once.
                    last_tracked = path.to_vec();
                    listed += 1;
                    let rank = listing_rank(path, mode == b"160000");
                    modes
                        .entry(path.to_vec())
                        .or_insert((mode, object, outside));
                    ranked.insert((rank, path.to_vec()));
                    if ranked.len() > limits.max_files {
                        if let Some((_, dropped)) = ranked.pop_last() {
                            modes.remove(&dropped);
                        }
                    }
                }
                Ok(())
            })();
            if let Err(error) = parsed {
                problem = Some(error);
                return false;
            }
            listed <= ceiling
        },
    )?;
    if let Some(error) = problem {
        return Err(error);
    }
    if !complete {
        return Err(too_many());
    }
    let complete = git.records(
        &[
            NO_EXCLUDES[0],
            NO_EXCLUDES[1],
            "ls-files",
            "--others",
            "--exclude-standard",
            "-z",
        ],
        None,
        RECORD_LIMIT,
        LISTING_SECONDS,
        &mut |path| {
            if path.is_empty() {
                return true;
            }
            // A trailing `/` marks an untracked nested repository.
            if !super::text::is_safe_relative(path.strip_suffix(b"/").unwrap_or(path)) {
                problem = Some(anyhow::anyhow!(
                    "Git listed an unsafe untracked path; the repository was not analyzed"
                ));
                return false;
            }
            if !is_clutter(path) {
                listed += 1;
                ranked.insert((listing_rank(path, false), path.to_vec()));
                if ranked.len() > limits.max_files {
                    ranked.pop_last();
                }
            }
            listed <= ceiling
        },
    )?;
    if let Some(error) = problem {
        return Err(error);
    }
    if !complete || listed > ceiling {
        return Err(too_many());
    }
    let paths: BTreeSet<Vec<u8>> = ranked.into_iter().map(|(_, path)| path).collect();
    Ok(Listing {
        head,
        index_sha256: format!("{:x}", digest.finalize()),
        paths,
        listed,
        modes,
        sparse,
    })
}

/// WB0: the paths admission classifies (tracked and not deleted, plus untracked
/// paths the repository's own ignore rules keep), without submodules and
/// untracked nested repositories, in byte order. Past `max_files`, the files a
/// map of that limit holds (P0.12); past `LISTED_FACTOR` times as many,
/// [`TooManyFiles`].
pub fn listed_paths(git: &GitReader, max_files: usize) -> Result<Vec<Vec<u8>>> {
    Ok(listing(git, max_files)?.paths)
}

/// `listed_paths` with the HEAD and index digest of the same listing (LM2).
pub struct Listed {
    pub head: String,
    pub index_sha256: String,
    pub paths: Vec<Vec<u8>>,
}

pub fn listing(git: &GitReader, max_files: usize) -> Result<Listed> {
    let Listing {
        head,
        index_sha256,
        paths,
        modes,
        ..
    } = list(
        git,
        Limits {
            max_files,
            ..EVERYTHING_LIMITS
        },
    )?;
    Ok(Listed {
        head,
        index_sha256,
        paths: paths
            .into_iter()
            .filter(|p| {
                !p.ends_with(b"/") && modes.get(p).is_none_or(|(mode, ..)| mode != b"160000")
            })
            .collect(),
    })
}

/// WB0: the size of `path` when admission would classify it a regular file
/// (every parent a real folder, the path itself not followed); None otherwise.
pub fn regular_size(root: &File, path: &[u8]) -> Option<u64> {
    let (dir, name) = parent_of(root, path).ok()?;
    let stat = lstat_at(&dir, &name).ok()?;
    is_type(&stat, libc::S_IFREG).then_some(stat.st_size as u64)
}

/// `lstat` facts used only to detect change during capture; never published.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Stamp {
    dev: u64,
    ino: u64,
    mode: u32,
    size: u64,
    mtime: (i64, i64),
    ctime: (i64, i64),
}

fn stamp(stat: &libc::stat) -> Stamp {
    Stamp {
        dev: stat.st_dev as u64,
        ino: stat.st_ino,
        mode: stat.st_mode as u32,
        size: stat.st_size as u64,
        mtime: (stat.st_mtime, stat.st_mtime_nsec),
        ctime: (stat.st_ctime, stat.st_ctime_nsec),
    }
}

/// Opens each parent directory component with `O_NOFOLLOW`, returning the parent
/// directory and the final component. A replaced or symlinked parent fails.
pub(crate) fn parent_of(root: &File, path: &[u8]) -> std::io::Result<(File, CString)> {
    let mut parts: Vec<&[u8]> = path.split(|b| *b == b'/').collect();
    let last = parts.pop().unwrap_or_default();
    let mut dir = root.try_clone()?;
    for part in parts {
        let name = CString::new(part).map_err(std::io::Error::other)?;
        let fd = unsafe {
            libc::openat(
                dir.as_raw_fd(),
                name.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        dir = unsafe { File::from_raw_fd(fd) };
    }
    Ok((dir, CString::new(last).map_err(std::io::Error::other)?))
}

/// Folders a [`Parents`] keeps open, outermost first (MD1). Deeper folders are
/// walked one at a time as [`parent_of`] does, keeping only the deepest, so a
/// pass holds at most this many plus two whatever the repository's depth (an
/// app opened from the Finder has 256 descriptors). Real repositories' paths
/// are shallower (the corpus's deepest has 15 folders).
const KEPT_FOLDERS: usize = 16;

/// [`parent_of`] for a run of paths in byte order (MD1): the folders opened for
/// one path stay open for the next, so neighbours that share folders open only
/// what differs. Each folder is still opened from its own parent with
/// `O_NOFOLLOW`, once per `Parents`; each capture pass makes a new one and
/// drops it before the next, so the re-check opens every folder again and
/// sees one replaced since the read.
pub(crate) struct Parents<'a> {
    root: &'a File,
    /// The previous path's first [`KEPT_FOLDERS`] folders, outermost first,
    /// with their names.
    open: Vec<(Vec<u8>, File)>,
    /// Past those: the previous path's remaining folder names and its parent.
    deep: Option<(Vec<Vec<u8>>, File)>,
}

fn open_folder(parent: &File, part: &[u8]) -> std::io::Result<File> {
    let name = CString::new(part).map_err(std::io::Error::other)?;
    let fd = unsafe {
        libc::openat(
            parent.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(unsafe { File::from_raw_fd(fd) })
}

impl<'a> Parents<'a> {
    pub(crate) fn new(root: &'a File) -> Self {
        Self {
            root,
            open: Vec::new(),
            deep: None,
        }
    }

    /// Descriptors held between calls: at most [`KEPT_FOLDERS`] + 1.
    #[cfg(test)]
    fn held(&self) -> usize {
        self.open.len() + usize::from(self.deep.is_some())
    }

    /// The parent folder of `path` and its final component, failing as
    /// [`parent_of`] does (`ENOTDIR`/`ELOOP` for a parent that is a file or a
    /// link, `ENOENT` for one that is gone).
    pub(crate) fn of(&mut self, path: &[u8]) -> std::io::Result<(&File, CString)> {
        let mut parts: Vec<&[u8]> = path.split(|b| *b == b'/').collect();
        let last = parts.pop().unwrap_or_default();
        let name = CString::new(last).map_err(std::io::Error::other)?;
        let (near, far) = parts.split_at(parts.len().min(KEPT_FOLDERS));
        let shared = self
            .open
            .iter()
            .zip(near)
            .take_while(|((name, _), part)| name.as_slice() == **part)
            .count();
        if shared < self.open.len() || near.len() > shared {
            // The kept folders change, so the deep part does too.
            self.deep = None;
        }
        self.open.truncate(shared);
        for part in &near[shared..] {
            let dir = open_folder(self.open.last().map_or(self.root, |(_, dir)| dir), part)?;
            self.open.push((part.to_vec(), dir));
        }
        let top = self.open.last().map_or(self.root, |(_, dir)| dir);
        if far.is_empty() {
            self.deep = None;
            return Ok((top, name));
        }
        let same = self
            .deep
            .as_ref()
            .is_some_and(|(names, _)| names.iter().map(Vec::as_slice).eq(far.iter().copied()));
        if !same {
            self.deep = None;
            let mut dir = open_folder(top, far[0])?;
            for part in &far[1..] {
                dir = open_folder(&dir, part)?;
            }
            self.deep = Some((far.iter().map(|part| part.to_vec()).collect(), dir));
        }
        let (_, dir) = self.deep.as_ref().expect("set above");
        Ok((dir, name))
    }
}

/// Whether the process ran out of descriptors: an error to report, never a
/// change in the repository (MD1).
fn exhausted(error: &std::io::Error) -> bool {
    matches!(error.raw_os_error(), Some(libc::EMFILE | libc::ENFILE))
}

/// Threads that read and hash files during capture (MD1). Reading is mostly
/// waiting on the file system, one small file at a time; a few threads keep
/// it busy without crowding out agents. The result doesn't depend on it.
fn read_threads() -> usize {
    std::thread::available_parallelism().map_or(1, |n| n.get().clamp(1, 4))
}

fn lstat_at(dir: &File, name: &CString) -> std::io::Result<libc::stat> {
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe {
        libc::fstatat(
            dir.as_raw_fd(),
            name.as_ptr(),
            &mut stat,
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
    {
        return Err(std::io::Error::last_os_error());
    }
    Ok(stat)
}

fn is_type(stat: &libc::stat, kind: libc::mode_t) -> bool {
    stat.st_mode & libc::S_IFMT == kind
}

/// Debug-only pause between reading and re-checking, so process tests can edit
/// mid-capture (`ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS`).
pub fn capture_pause() {
    #[cfg(debug_assertions)]
    if let Ok(ms) = std::env::var("ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS") {
        if let Ok(ms) = ms.parse::<u64>() {
            std::thread::sleep(std::time::Duration::from_millis(ms.min(30_000)));
        }
    }
}

/// Entries per run a read thread takes (MD1).
const READ_RUN: usize = 64;

/// What one read thread found: kept content, files with long lines, and its
/// first error with the entry's index.
#[derive(Default)]
struct ReadOut {
    kept: Vec<(Vec<u8>, Vec<u8>)>,
    long_lines: Vec<Vec<u8>>,
    error: Option<(usize, anyhow::Error)>,
}

/// P0.15: a file larger than this whose content the map never uses (an image,
/// a font, data) isn't read: its digest covers its size only, like an
/// oversized file's. Everything an adapter can read or cite is still hashed.
pub const UNUSED_HASHED_BYTES: u64 = 64 * 1024;

/// Whether a file's content can reach the map (adapters read it, evidence cites
/// it, or its lines decide whether it is the project's own code), so its digest
/// must be of its content.
fn content_matters(path: &[u8]) -> bool {
    content_is_mapped(path)
        || is_source(path)
        || is_declaration(path)
        // Code in a language the map doesn't connect yet: its lines still decide
        // whether it is generated (the census of unmapped languages, P0.4).
        || super::structure::code_language(path).is_some()
}

/// Reads one classified entry in place: a regular file's digest (its content,
/// or its size when oversized or large and unused, P0.15), or a link's target.
/// Returns the content when `keep`, and whether its lines are long (code that
/// isn't the project's own).
fn read_entry(
    parents: &mut Parents,
    buffer: &mut [u8],
    path: &[u8],
    stamp_before: Option<Stamp>,
    kind: &mut Kind,
    keep: bool,
    limits: Limits,
) -> Result<(Option<Vec<u8>>, bool)> {
    let changing = |what: &str| anyhow::Error::new(Changing(what.to_owned()));
    match kind {
        Kind::Regular {
            digest,
            size,
            oversized,
            ..
        } => {
            if *size > limits.max_hashed_file_bytes {
                *oversized = true;
                let mut hasher = Sha256::new();
                hasher.update(b"atlas.architecture.oversized.v1\0");
                hasher.update(size.to_be_bytes());
                digest.copy_from_slice(&hasher.finalize());
                return Ok((None, false));
            }
            if !keep && *size > UNUSED_HASHED_BYTES && !content_matters(path) {
                let mut hasher = Sha256::new();
                hasher.update(b"atlas.architecture.unread.v1\0");
                hasher.update(size.to_be_bytes());
                digest.copy_from_slice(&hasher.finalize());
                return Ok((None, false));
            }
            let (dir, name) = parents.of(path).map_err(|error| {
                if exhausted(&error) {
                    error.into()
                } else {
                    changing("a parent directory changed")
                }
            })?;
            let fd = unsafe {
                libc::openat(
                    dir.as_raw_fd(),
                    name.as_ptr(),
                    libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
                )
            };
            if fd < 0 {
                let error = std::io::Error::last_os_error();
                if exhausted(&error) {
                    return Err(error.into());
                }
                return Err(changing("a file could not be reopened"));
            }
            let file = unsafe { File::from_raw_fd(fd) };
            let metadata = file.metadata()?;
            let expected = stamp_before.expect("regular files carry a stamp");
            if !metadata.is_file()
                || metadata.dev() != expected.dev
                || metadata.ino() != expected.ino
            {
                return Err(changing("a file was replaced"));
            }
            let mut hasher = Sha256::new();
            let mut content = Vec::new();
            let (mut total, mut lines) = (0u64, 1u64);
            let mut reader = file.take(*size + 1);
            loop {
                let n = reader.read(buffer)?;
                if n == 0 {
                    break;
                }
                total += n as u64;
                hasher.update(&buffer[..n]);
                lines += buffer[..n].iter().filter(|b| **b == b'\n').count() as u64;
                if keep {
                    content.extend_from_slice(&buffer[..n]);
                }
            }
            if total != *size {
                return Err(changing("a file changed size while it was read"));
            }
            digest.copy_from_slice(&hasher.finalize());
            Ok((keep.then_some(content), total / lines > LONG_LINE_BYTES))
        }
        Kind::Symlink { target } => {
            let (dir, name) = parents.of(path).map_err(|error| {
                if exhausted(&error) {
                    error.into()
                } else {
                    changing("a parent directory changed")
                }
            })?;
            let mut link = vec![0u8; 4097];
            let n = unsafe {
                libc::readlinkat(
                    dir.as_raw_fd(),
                    name.as_ptr(),
                    link.as_mut_ptr().cast(),
                    link.len(),
                )
            };
            if n < 0 {
                return Err(changing("a symbolic link changed"));
            }
            let n = n as usize;
            if n > 4096 {
                bail!("a symbolic link target is longer than 4,096 bytes");
            }
            link.truncate(n);
            *target = link;
            Ok((None, false))
        }
        Kind::Gitlink { .. } | Kind::Other => Ok((None, false)),
    }
}

/// Captures the repository at `root`. `Err` with a [`Changing`] cause means retry.
/// `after_read` runs between reading and the re-check (a test seam).
pub fn capture(
    git: &GitReader,
    root: &Path,
    limits: Limits,
    after_read: &mut dyn FnMut(),
) -> Result<Inventory> {
    capture_threads(git, root, limits, after_read, read_threads())
}

/// [`capture`], reading files on `threads` threads.
/// Pass 1 of a capture, shared with `quick_stamps` (P0.13): every listed path
/// classified by `lstat` without reading content, the entries under a parent
/// that is a link or a file, and the count of files outside a sparse checkout.
#[allow(clippy::type_complexity)]
fn first_pass(
    before: &Listing,
    root_dir: &File,
) -> Result<(Vec<(Vec<u8>, Option<Stamp>, Kind)>, Vec<Vec<u8>>, usize)> {
    let changing = |what: &str| anyhow::Error::new(Changing(what.to_owned()));
    // Pass 1: classify every path without reading content.
    let mut classified: Vec<(Vec<u8>, Option<Stamp>, Kind)> =
        Vec::with_capacity(before.paths.len());
    // Entries under a parent that is a symlink or file, re-checked after reading.
    let mut blocked: Vec<Vec<u8>> = Vec::new();
    let mut sparse = before.sparse;
    let mut parents = Parents::new(root_dir);
    for listed in &before.paths {
        if let Some(path) = listed.strip_suffix(b"/") {
            // `ls-files --others` lists an untracked nested repository as `dir/`.
            classified.push((path.to_vec(), None, Kind::Gitlink { commit: None }));
            continue;
        }
        if let Some((mode, object, _)) = before.modes.get(listed) {
            if mode == b"160000" {
                classified.push((
                    listed.clone(),
                    None,
                    Kind::Gitlink {
                        commit: Some(object.clone()),
                    },
                ));
                continue;
            }
        }
        // P0.14: a skip-worktree entry that isn't on disk is outside a sparse
        // checkout: counted, not read. On disk, it is an ordinary file.
        let outside_sparse = before.modes.get(listed).is_some_and(|(.., skip)| *skip);
        // A parent replaced by a symlink or a file is a stable state Git still
        // lists (as `git status` shows): exclude the entry without reading it,
        // and confirm the same state in the re-check.
        let (dir, name) = match parents.of(listed) {
            Ok(parent) => parent,
            Err(error) if matches!(error.raw_os_error(), Some(libc::ENOTDIR | libc::ELOOP)) => {
                blocked.push(listed.clone());
                classified.push((listed.clone(), None, Kind::Other));
                continue;
            }
            Err(error) if error.raw_os_error() == Some(libc::ENOENT) && outside_sparse => {
                sparse += 1;
                continue;
            }
            Err(error) if error.raw_os_error() == Some(libc::ENOENT) => {
                return Err(changing("a listed path vanished"));
            }
            Err(error) => return Err(error.into()),
        };
        let stat = match lstat_at(dir, &name) {
            Ok(stat) => stat,
            Err(error) if error.raw_os_error() == Some(libc::ENOENT) && outside_sparse => {
                sparse += 1;
                continue;
            }
            Err(error) if error.raw_os_error() == Some(libc::ENOENT) => {
                return Err(changing("a listed path vanished"));
            }
            Err(error) => return Err(error.into()),
        };
        let kind = if is_type(&stat, libc::S_IFREG) {
            Kind::Regular {
                digest: [0; 32],
                size: stat.st_size as u64,
                executable: stat.st_mode & 0o111 != 0,
                oversized: false,
            }
        } else if is_type(&stat, libc::S_IFLNK) {
            Kind::Symlink { target: Vec::new() }
        } else {
            Kind::Other
        };
        classified.push((listed.clone(), Some(stamp(&stat)), kind));
    }
    Ok((classified, blocked, sparse))
}

/// P0.13: a digest of what a capture would find before reading anything: HEAD,
/// the index, every listed path's kind and stamp (device, inode, mode, size,
/// modification and change times) in path order, and the sparse count. Equal
/// digests mean no listed file was added, removed, replaced or written since.
fn stamps_digest(
    before: &Listing,
    classified: &[(Vec<u8>, Option<Stamp>, Kind)],
    sparse: usize,
) -> String {
    let mut hasher = Sha256::new();
    let mut field = |bytes: &[u8]| {
        hasher.update((bytes.len() as u64).to_be_bytes());
        hasher.update(bytes);
    };
    field(b"atlas.architecture.stamps.v1");
    field(before.head.as_bytes());
    field(before.index_sha256.as_bytes());
    field(&(sparse as u64).to_be_bytes());
    // P0.12: the files a repository over the limit leaves off are counted in the
    // coverage, so their number is part of what the map shows.
    if before.listed > before.paths.len() {
        field(&(before.listed as u64).to_be_bytes());
    }
    for (path, stamp, kind) in classified {
        field(path);
        let tag: &[u8] = match kind {
            Kind::Regular { .. } => b"regular",
            Kind::Symlink { .. } => b"symlink",
            Kind::Gitlink {
                commit: Some(commit),
            } => commit.as_bytes(),
            Kind::Gitlink { commit: None } => b"nested",
            Kind::Other => b"other",
        };
        field(tag);
        match stamp {
            Some(s) => {
                let mut bytes = Vec::with_capacity(64);
                for n in [s.dev, s.ino, u64::from(s.mode), s.size] {
                    bytes.extend_from_slice(&n.to_be_bytes());
                }
                for (secs, nanos) in [s.mtime, s.ctime] {
                    bytes.extend_from_slice(&secs.to_be_bytes());
                    bytes.extend_from_slice(&nanos.to_be_bytes());
                }
                field(&bytes);
            }
            None => field(b""),
        }
    }
    format!("sha256:{:x}", hasher.finalize())
}

/// P0.13: `stamps_digest` without a capture: the listing and pass 1 only, no
/// file read. A run the runtime starts on its own compares it with the last
/// map's and stops when nothing changed.
pub fn quick_stamps(git: &GitReader, root: &Path, limits: Limits) -> Result<String> {
    let before = list(git, limits)?;
    let root_dir = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_CLOEXEC)
        .open(root)
        .context("repository root is unavailable")?;
    let (classified, _, sparse) = first_pass(&before, &root_dir)?;
    Ok(stamps_digest(&before, &classified, sparse))
}

pub(crate) fn capture_threads(
    git: &GitReader,
    root: &Path,
    limits: Limits,
    after_read: &mut dyn FnMut(),
    threads: usize,
) -> Result<Inventory> {
    let before = list(git, limits)?;
    super::progress::reading(before.paths.len());
    let root_dir = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_CLOEXEC)
        .open(root)
        .context("repository root is unavailable")?;
    let changing = |what: &str| anyhow::Error::new(Changing(what.to_owned()));

    // Pass 1: classify every path without reading content.
    let (mut classified, blocked, sparse) = first_pass(&before, &root_dir)?;
    let stamps_sha256 = stamps_digest(&before, &classified, sparse);

    // Code that isn't the project's own (SM21): by name or folder, and by the
    // repository's own linguist attributes, asked for the files that would
    // otherwise be read early or make the map partial.
    let mut peripheral: BTreeSet<Vec<u8>> = BTreeSet::new();
    let mut ask = Vec::new();
    for (path, _, kind) in &classified {
        if let Kind::Regular { .. } = kind {
            if is_bundled(path) {
                peripheral.insert(path.clone());
            } else if is_declaration(path) || is_source(path) || content_is_mapped(path) {
                ask.extend_from_slice(path);
                ask.push(0);
            }
        }
    }
    // Attributes refine the classification; a reply that can't be read (hostile
    // values over the limit, for example) leaves it to names, folders and line
    // length rather than failing the map. Git failing to run (a timeout) still
    // fails the capture, so the result never depends on timing.
    let attributes_unread = match git.linguist_marked(ask)? {
        Some(marked) => {
            peripheral.extend(marked);
            false
        }
        None => true,
    };

    // Decide which files adapters receive, by size only, declarations first, so the
    // choice is independent of read order.
    // Then source code adapters parse, then everything else (images, fonts and
    // the code above last), so large binaries cannot crowd out sources.
    let mut keep: BTreeSet<Vec<u8>> = BTreeSet::new();
    let mut kept_bytes = 0u64;
    let rank = |path: &[u8]| {
        if peripheral.contains(path) {
            2
        } else if is_declaration(path) {
            0
        } else if is_source(path) {
            1
        } else {
            2
        }
    };
    for tier in 0..3 {
        for (path, _, kind) in &classified {
            if let Kind::Regular { size, .. } = kind {
                if rank(path) == tier
                    && *size <= limits.max_kept_file_bytes
                    && kept_bytes + size <= limits.max_kept_bytes
                {
                    kept_bytes += size;
                    keep.insert(path.clone());
                }
            }
        }
    }

    // Pass 2: read content once, on a few threads (MD1). Each takes runs of
    // neighbouring paths, so its folders stay open between them; results go to
    // their own entries, and a thread finishes the run it took, so the error
    // returned is the first in path order, as reading in order would find.
    let runs = std::sync::Mutex::new(classified.chunks_mut(READ_RUN).enumerate());
    let stop = std::sync::atomic::AtomicBool::new(false);
    let read = || -> ReadOut {
        let mut out = ReadOut::default();
        let mut parents = Parents::new(&root_dir);
        let mut buffer = vec![0u8; 64 * 1024];
        while !stop.load(std::sync::atomic::Ordering::Relaxed) {
            let next = runs
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .next();
            let Some((run, entries)) = next else {
                break;
            };
            for (offset, (path, stamp_before, kind)) in entries.iter_mut().enumerate() {
                let read = read_entry(
                    &mut parents,
                    &mut buffer,
                    path,
                    *stamp_before,
                    kind,
                    keep.contains(path.as_slice()),
                    limits,
                );
                match read {
                    Ok((content, long_lines)) => {
                        if let Some(content) = content {
                            out.kept.push((path.clone(), content));
                        }
                        if long_lines {
                            out.long_lines.push(path.clone());
                        }
                    }
                    Err(error) => {
                        out.error = Some((run * READ_RUN + offset, error));
                        stop.store(true, std::sync::atomic::Ordering::Relaxed);
                        return out;
                    }
                }
            }
            super::progress::read(entries.len());
        }
        out
    };
    let outs: Vec<ReadOut> = std::thread::scope(|scope| {
        let workers: Vec<_> = (0..threads.max(1)).map(|_| scope.spawn(read)).collect();
        workers
            .into_iter()
            .map(|worker| {
                worker
                    .join()
                    .unwrap_or_else(|panic| std::panic::resume_unwind(panic))
            })
            .collect()
    });
    let mut kept = BTreeMap::new();
    let mut first_error: Option<(usize, anyhow::Error)> = None;
    for out in outs {
        kept.extend(out.kept);
        peripheral.extend(out.long_lines);
        if let Some((at, error)) = out.error {
            if first_error.as_ref().is_none_or(|(first, _)| at < *first) {
                first_error = Some((at, error));
            }
        }
    }
    if let Some((_, error)) = first_error {
        return Err(error);
    }

    after_read();

    // Re-check: the listing, HEAD, the index and every stamp must be unchanged.
    let after = list(git, limits)?;
    if after.head != before.head
        || after.index_sha256 != before.index_sha256
        || after.paths != before.paths
        || after.listed != before.listed
    {
        return Err(changing("HEAD, the index or the path list changed"));
    }
    // New folder caches: every folder is opened again after the reads.
    let mut parents = Parents::new(&root_dir);
    for path in &blocked {
        match parents.of(path) {
            Err(error) if matches!(error.raw_os_error(), Some(libc::ENOTDIR | libc::ELOOP)) => {}
            Err(error) if exhausted(&error) => return Err(error.into()),
            _ => return Err(changing("a replaced parent directory changed")),
        }
    }
    drop(parents);
    let mut parents = Parents::new(&root_dir);
    for (path, stamp_before, _) in &classified {
        if let Some(expected) = stamp_before {
            let now = parents
                .of(path)
                .and_then(|(dir, name)| lstat_at(dir, &name))
                .map(|s| stamp(&s));
            if let Err(error) = &now {
                if exhausted(error) {
                    return Err(std::io::Error::from_raw_os_error(
                        error.raw_os_error().unwrap_or(libc::EMFILE),
                    )
                    .into());
                }
            }
            if now.ok() != Some(*expected) {
                return Err(changing("a file changed during capture"));
            }
        }
    }

    let mut stats = Stats {
        files: classified.len(),
        kept_files: kept.len(),
        kept_bytes,
        sparse,
        listed: before.listed,
        unlisted: before.listed.saturating_sub(before.paths.len()),
        ..Stats::default()
    };
    let entries: Vec<Entry> = classified
        .into_iter()
        .map(|(path, _, kind)| {
            match &kind {
                Kind::Regular { oversized, .. } => {
                    stats.regular += 1;
                    stats.oversized += usize::from(*oversized);
                }
                Kind::Symlink { .. } => stats.symlinks += 1,
                Kind::Gitlink { .. } => stats.gitlinks += 1,
                Kind::Other => stats.other += 1,
            }
            Entry { path, kind }
        })
        .collect();
    stats.not_kept = stats.regular - stats.kept_files;
    let mut entries = entries;
    entries.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(Inventory {
        entries,
        kept,
        head: before.head,
        index_sha256: before.index_sha256,
        stamps_sha256,
        stats,
        peripheral,
        attributes_unread,
    })
}

/// The input fingerprint: profile, ignore rule and every entry's path, kind and
/// content identity, framed like derived IDs. Independent of root, mtimes and order.
pub fn fingerprint(
    inventory: &Inventory,
    profile: &super::model::Versioned,
    limits: Limits,
) -> String {
    let mut hasher = Sha256::new();
    let mut field = |bytes: &[u8]| {
        hasher.update((bytes.len() as u64).to_be_bytes());
        hasher.update(bytes);
    };
    field(b"atlas.architecture.inventory.v1");
    field(profile.id.as_bytes());
    field(profile.version.to_string().as_bytes());
    field(b"ignore_rule:repository-local");
    // P0.7: OS and editor clutter is never listed.
    field(b"skipped:clutter.v1");
    // P0.15: large files the map never uses are digested by size.
    field(b"hashed:used-or-64KiB.v1");
    for limit in [
        limits.max_files as u64,
        limits.max_kept_file_bytes,
        limits.max_kept_bytes,
        limits.max_hashed_file_bytes,
    ] {
        field(limit.to_string().as_bytes());
    }
    for entry in &inventory.entries {
        field(&entry.path);
        match &entry.kind {
            Kind::Regular {
                digest, executable, ..
            } => {
                field(if *executable {
                    b"executable"
                } else {
                    b"regular"
                });
                field(digest);
            }
            Kind::Symlink { target } => {
                field(b"symlink");
                field(target);
            }
            Kind::Gitlink { commit } => {
                field(b"gitlink");
                field(commit.as_deref().unwrap_or("").as_bytes());
            }
            Kind::Other => {
                field(b"other");
                field(b"");
            }
        }
    }
    // The repository's linguist attributes decide what is read, and
    // `info/attributes` is outside the listing.
    field(b"peripheral");
    for path in &inventory.peripheral {
        field(path);
    }
    if inventory.attributes_unread {
        field(b"attributes_unread");
    }
    format!("sha256:{:x}", hasher.finalize())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn os_and_editor_clutter_is_recognized_by_name_only() {
        for path in [
            ".DS_Store",
            "src/.DS_Store",
            "art/Icon\r",
            "src/._main.c",
            ".Trashes/501/x",
            ".Spotlight-V100",
            "a/.fseventsd/x/y",
            "App.xcodeproj/project.xcworkspace/xcuserdata/me.xcuserdatad/UserInterfaceState.xcuserstate",
            "src/.main.c.swp",
            "src/.main.c.swo",
            "src/.main.c.swa",
            "src/#main.c#",
            "src/.#main.c",
            "src/main.c~",
            "src/main.c___jb_tmp___",
            "src/main.c___jb_old___",
            "src/main.c.kate-swp",
            // An atomic save's temporary file of clutter (Xcode's window state).
            "App.xcodeproj/project.xcworkspace/xcuserdata/me.xcuserdatad/UserInterfaceState.xcuserstate.sb-f731e2ea-a1B2c3",
            "src/.DS_Store.sb-0123abcd-ZZZZZZ",
        ] {
            assert!(is_clutter(path.as_bytes()), "{path}");
        }
        for path in [
            "README.md",
            ".gitignore",
            ".github/workflows/ci.yml",
            "src/main.swp",
            "src/.swp",
            "src/.main.c.swq",
            "src/swap.c",
            "art/Icon.png",
            "src/#",
            "src/~",
            "src/a#b#",
            "docs/DS_Store.md",
            "Trashes/x",
            "App.xcodeproj/xcuserdata/me.xcuserdatad/xcschemes/App.xcscheme",
            // An atomic save's temporary file of a real file (wikipedia-ios
            // commits one), and look-alikes of the pattern.
            "Wikipedia/Localizable.stringsdict.sb-f303f421-IScUWC",
            "x/UserInterfaceState.xcuserstate.sb-f731e2e-a1B2c3",
            "x/UserInterfaceState.xcuserstate.sb-f731e2eg-a1B2c3",
            "x/UserInterfaceState.xcuserstate.sb-f731e2ea-a1B2c",
            ".sb-f731e2ea-a1B2c3",
        ] {
            assert!(!is_clutter(path.as_bytes()), "{path}");
        }
    }

    #[test]
    fn parents_open_the_folder_parent_of_opens_and_fail_alike() {
        let temp = tempfile::tempdir().unwrap();
        let base = temp.path();
        for dir in ["a/b/c", "a/b/d", "a/e", "f"] {
            std::fs::create_dir_all(base.join(dir)).unwrap();
        }
        std::fs::write(base.join("a/file"), "x").unwrap();
        std::os::unix::fs::symlink(base.join("a/b"), base.join("link")).unwrap();
        let root = File::open(base).unwrap();
        let folder = |dir: &File| {
            let metadata = dir.metadata().unwrap();
            (metadata.dev(), metadata.ino())
        };
        let mut parents = Parents::new(&root);
        // Shared prefixes, back up and down, a link and a file as parents, a
        // missing folder, then recovery.
        for path in [
            "top.txt",
            "a/b/c/x",
            "a/b/c/y",
            "a/b/d/x",
            "a/e/x",
            "a/x",
            "f/x",
            "link/c/x",
            "a/file/x",
            "a/missing/x",
            "a/b/c/z",
            "a/b/c",
            "top2",
        ] {
            let expected = parent_of(&root, path.as_bytes())
                .map(|(dir, name)| (folder(&dir), name))
                .map_err(|e| e.raw_os_error());
            let got = parents
                .of(path.as_bytes())
                .map(|(dir, name)| (folder(dir), name))
                .map_err(|e| e.raw_os_error());
            assert_eq!(got, expected, "{path}");
        }
        assert!(
            parents.of(b"link/c/x").is_err() && parents.of(b"a/file/x").is_err(),
            "a link or a file is never a parent"
        );
    }

    #[test]
    fn parents_hold_a_bounded_number_of_folders_at_any_depth() {
        let temp = tempfile::tempdir().unwrap();
        let chain: Vec<String> = (0..100).map(|i| format!("d{i}")).collect();
        let deep = chain.join("/");
        std::fs::create_dir_all(temp.path().join(&deep).join("x")).unwrap();
        std::fs::create_dir_all(temp.path().join(&deep).join("y")).unwrap();
        std::fs::create_dir_all(temp.path().join(chain[..40].join("/")).join("z")).unwrap();
        let root = File::open(temp.path()).unwrap();
        let folder = |dir: &File| {
            let metadata = dir.metadata().unwrap();
            (metadata.dev(), metadata.ino())
        };
        let mut parents = Parents::new(&root);
        // The deep part shared, then different, then shorter, then a sibling
        // past the kept folders, then back to the top.
        for path in [
            format!("{deep}/x/a"),
            format!("{deep}/x/b"),
            format!("{deep}/y/a"),
            format!("{deep}/a"),
            format!("{}/z/a", chain[..40].join("/")),
            format!("{}/a", chain[..KEPT_FOLDERS].join("/")),
            format!("{}/a", chain[..KEPT_FOLDERS + 1].join("/")),
            format!("{deep}/x/c"),
            "top".to_string(),
            format!("{deep}/missing/a"),
            format!("{deep}/x/d"),
        ] {
            let expected = parent_of(&root, path.as_bytes())
                .map(|(dir, name)| (folder(&dir), name))
                .map_err(|e| e.raw_os_error());
            let got = parents
                .of(path.as_bytes())
                .map(|(dir, name)| (folder(dir), name))
                .map_err(|e| e.raw_os_error());
            assert_eq!(got, expected, "{path}");
            assert!(
                parents.held() <= KEPT_FOLDERS + 1,
                "{} held",
                parents.held()
            );
        }
    }

    #[test]
    fn mapped_content_is_build_files_sources_and_yaml_but_not_data_or_assets() {
        for mapped in [
            "package.json",
            "apps/web/tsconfig.base.json",
            "Dockerfile",
            "src/main.rs",
            "web/page.tsx",
            "kubernetes-manifests/frontend.yaml",
            "deploy/values.yml",
        ] {
            assert!(content_is_mapped(mapped.as_bytes()), "{mapped}");
        }
        for other in [
            "docs/img/architecture.png",
            "fonts/Inter.woff2",
            "src/__snapshots__/app.test.ts.snap",
            "public/locales/en/common.json",
            "package-lock.json",
            "pnpm-lock.yaml",
            "README.md",
        ] {
            assert!(!content_is_mapped(other.as_bytes()), "{other}");
        }
    }
}
