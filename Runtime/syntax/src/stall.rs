//! A parse that never ends. Each parse has a time limit, but tree-sitter asks
//! about it only between steps: a grammar's scanner that loops inside one step
//! (Kotlin's did, on a file ending inside an annotation) is never asked, and
//! would hold a whole indexer for good. A process that calls `watch` notes such
//! a file by its content and ends; the next one skips that content, as if it had
//! run out of time.
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::io::Write;
use std::ops::ControlFlow;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};
use tree_sitter::{ParseOptions, ParseState, Parser, Tree};

/// Past both, a parse is stuck: far over any file's own limit (2 s), and by the
/// processor's time too, so a starved Mac's slow parse isn't one.
const WALL: Duration = Duration::from_secs(30);
const PROCESSOR: Duration = Duration::from_secs(20);
/// Contents remembered; past it a stuck parse isn't noted (`Ended::noted` false).
const KEPT: usize = 1024;

struct Watched {
    skip: BTreeSet<(usize, [u8; 32])>,
    processor: fn() -> Duration,
    running: Mutex<(u64, BTreeMap<u64, Running>)>,
}

struct Running {
    since: Instant,
    processor: Duration,
    source: *const u8,
    length: usize,
}

// SAFETY: `source` is read only under `running`'s lock, and `Parsing::drop` takes
// that lock before the borrow it came from ends.
unsafe impl Send for Running {}

static WATCHED: OnceLock<Watched> = OnceLock::new();

/// Takes a parse off the list, before its source's borrow ends.
struct Parsing<'a>(&'a Watched, u64, std::marker::PhantomData<&'a [u8]>);

impl Drop for Parsing<'_> {
    fn drop(&mut self) {
        self.0.running().1.remove(&self.1);
    }
}

impl Watched {
    fn running(&self) -> MutexGuard<'_, (u64, BTreeMap<u64, Running>)> {
        self.running.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn skips(&self, source: &[u8]) -> bool {
        // Hashed only when a noted content has this length.
        self.skip
            .range((source.len(), [0; 32])..=(source.len(), [255; 32]))
            .next()
            .is_some()
            && self.skip.contains(&(source.len(), digest(source)))
    }

    fn begin<'a>(&'a self, source: &'a [u8]) -> Parsing<'a> {
        let mut running = self.running();
        running.0 += 1;
        let id = running.0;
        running.1.insert(
            id,
            Running {
                since: Instant::now(),
                processor: (self.processor)(),
                source: source.as_ptr(),
                length: source.len(),
            },
        );
        Parsing(self, id, std::marker::PhantomData)
    }

    /// The first parse past both limits: its content's length and digest.
    fn stuck(&self, wall: Duration, processor: Duration) -> Option<(usize, [u8; 32])> {
        let running = self.running();
        let now = (self.processor)();
        let parse = running
            .1
            .values()
            .find(|p| p.since.elapsed() >= wall && now.saturating_sub(p.processor) >= processor)?;
        // SAFETY: still listed under the lock, so its `Parsing` holds the borrow.
        let source = unsafe { std::slice::from_raw_parts(parse.source, parse.length) };
        Some((parse.length, digest(source)))
    }
}

fn digest(source: &[u8]) -> [u8; 32] {
    Sha256::digest(source).into()
}

/// Parses `source`, or gives up when `progress` breaks (None, as tree-sitter's)
/// or when an earlier process was stuck on this same content.
pub fn parse(
    parser: &mut Parser,
    source: &[u8],
    progress: &mut impl FnMut(&ParseState) -> ControlFlow<()>,
) -> Option<Tree> {
    let watched = WATCHED.get();
    if watched.is_some_and(|w| w.skips(source)) {
        return None;
    }
    let _parsing = watched.map(|w| w.begin(source));
    #[cfg(debug_assertions)]
    if let Some(marker) = std::env::var_os("ATLAS_TEST_STUCK_PARSE") {
        let marker = marker.as_encoded_bytes();
        while !marker.is_empty() && source.windows(marker.len()).any(|w| w == marker) {
            std::hint::spin_loop();
        }
    }
    parser.parse_with_options(
        &mut |offset, _| source.get(offset..).unwrap_or_default(),
        None,
        Some(ParseOptions::new().progress_callback(progress)),
    )
}

/// `parse` with no time limit of its own.
pub fn parse_whole(parser: &mut Parser, source: &[u8]) -> Option<Tree> {
    parse(parser, source, &mut |_: &ParseState| {
        ControlFlow::Continue(())
    })
}

/// What a stuck parse leaves: `bytes` long, and whether it was noted (if not,
/// the next process will be stuck on it too).
pub struct Ended {
    pub bytes: usize,
    pub noted: bool,
}

/// Watches this process's parses for good. `notes` holds the contents to skip,
/// for one `version` of the parsers (another's are forgotten); `processor` is the
/// process's own processor time; `ended` must end the process.
pub fn watch(
    notes: PathBuf,
    version: &'static str,
    processor: fn() -> Duration,
    ended: impl Fn(Ended) + Send + 'static,
) -> std::io::Result<()> {
    let watched = Watched {
        skip: read(&notes, version),
        processor,
        running: Mutex::default(),
    };
    if WATCHED.set(watched).is_err() {
        return Ok(());
    }
    let limit = |name: &str, usual: Duration| match std::env::var(name) {
        Ok(ms) if cfg!(debug_assertions) => ms.parse().map_or(usual, Duration::from_millis),
        _ => usual,
    };
    let wall = limit("ATLAS_TEST_STUCK_MS", WALL);
    let used = limit("ATLAS_TEST_STUCK_MS", PROCESSOR);
    std::thread::Builder::new()
        .name("atlas-stuck-parses".into())
        .spawn(move || loop {
            std::thread::sleep(wall / 10);
            let watched = WATCHED.get().expect("set above");
            if let Some((bytes, digest)) = watched.stuck(wall, used) {
                let noted = note(&notes, version, (bytes, digest)).unwrap_or(false);
                ended(Ended { bytes, noted });
            }
        })?;
    Ok(())
}

/// `version`, then a line for each content: its length and SHA-256.
fn read(notes: &Path, version: &str) -> BTreeSet<(usize, [u8; 32])> {
    let Ok(text) = std::fs::read_to_string(notes) else {
        return BTreeSet::new();
    };
    let mut lines = text.lines();
    if lines.next() != Some(version) {
        return BTreeSet::new();
    }
    lines
        .take(KEPT)
        .filter_map(|line| {
            let (length, hex) = line.split_once(' ')?;
            let mut digest = [0; 32];
            if hex.len() != 64 || !hex.is_ascii() {
                return None;
            }
            for (i, byte) in digest.iter_mut().enumerate() {
                *byte = u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).ok()?;
            }
            Some((length.parse().ok()?, digest))
        })
        .collect()
}

/// Adds one content (whole, renamed into place); false when it can't help: too
/// many, or noted already.
fn note(notes: &Path, version: &str, stuck: (usize, [u8; 32])) -> std::io::Result<bool> {
    let mut all = read(notes, version);
    if all.len() >= KEPT || !all.insert(stuck) {
        return Ok(false);
    }
    let mut text = format!("{version}\n");
    for (length, digest) in &all {
        let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
        text.push_str(&format!("{length} {hex}\n"));
    }
    let new = notes.with_extension(format!("{}.new", std::process::id()));
    let mut file = std::fs::File::create(&new)?;
    file.write_all(text.as_bytes())?;
    file.sync_all()?;
    std::fs::rename(&new, notes)?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("atlas-stall-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_noted_content_is_kept_for_its_version_only() {
        let dir = folder("notes");
        let notes = dir.join("stuck");
        assert!(read(&notes, "v1").is_empty());
        let (one, two) = ((3, digest(b"one")), (5, digest(b"three")));
        assert!(note(&notes, "v1", one).unwrap());
        assert!(note(&notes, "v1", two).unwrap());
        assert!(!note(&notes, "v1", two).unwrap(), "noted already");
        assert_eq!(read(&notes, "v1"), BTreeSet::from([one, two]));
        assert!(read(&notes, "v2").is_empty());
        std::fs::write(&notes, "v1\n3 zz\nnot a line\n").unwrap();
        assert!(read(&notes, "v1").is_empty());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn only_a_parse_past_both_limits_is_stuck_and_only_its_content_is_skipped() {
        let watched = Watched {
            skip: BTreeSet::from([(3, digest(b"bad"))]),
            processor: || Duration::from_secs(5),
            running: Mutex::default(),
        };
        assert!(watched.skips(b"bad"));
        assert!(!watched.skips(b"bat") && !watched.skips(b"good"));
        let parsing = watched.begin(b"source");
        // The processor's time hasn't moved: a starved parse isn't stuck.
        assert!(watched
            .stuck(Duration::ZERO, Duration::from_secs(1))
            .is_none());
        assert!(watched
            .stuck(Duration::from_secs(60), Duration::ZERO)
            .is_none());
        let stuck = watched.stuck(Duration::ZERO, Duration::ZERO);
        assert_eq!(stuck, Some((6, digest(b"source"))));
        drop(parsing);
        assert!(watched.stuck(Duration::ZERO, Duration::ZERO).is_none());
    }
}
