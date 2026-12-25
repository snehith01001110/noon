//! TP0: where the control loop's time goes (`runtime.health`).
//!
//! Every request and supervisor event waits in the loop's one queue, then
//! takes a turn; most turns that write commit on the loop's connection. This
//! records, as recent samples and totals: how long a request or an event
//! waited in the queue, how long its turn and the loop's tail took, how long
//! each commit took (from SQLite's commit hook to its WAL hook: the WAL write
//! and, with `synchronous=FULL`, its fsync) and each checkpoint. At start a
//! thread probes the data folder: its file system, five fsyncs and five
//! POSIX locks. Nothing here holds paths, output or record contents.
//!
//! Debug builds only: `ATLAS_TEST_COMMIT_DELAY_MS` sleeps inside each commit
//! of the loop's connection, where a slow disk's fsync would be, holding the
//! write lock as an fsync does.
use rusqlite::hooks::Wal;
use rusqlite::Connection;
use serde_json::{json, Value};
use std::cell::Cell;
use std::os::raw::c_int;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

pub const CAPABILITY: &str = "runtime_health_v1";
/// Recent samples kept per series.
const SAMPLES: usize = 4096;
/// A turn this long leaves a line in the runtime log, at most every 10 s.
const SLOW_TURN: Duration = Duration::from_millis(100);
const SLOW_NOTE_EVERY: Duration = Duration::from_secs(10);
/// SQLite's default autocheckpoint, which a WAL hook replaces.
const CHECKPOINT_FRAMES: c_int = 1000;

/// Durations in microseconds: the newest `SAMPLES`, and totals since start
/// (or the last reset).
struct Series {
    ring: Vec<u32>,
    next: usize,
    count: u64,
    total_us: u64,
    max_us: u32,
}

impl Series {
    const fn new() -> Self {
        Self {
            ring: Vec::new(),
            next: 0,
            count: 0,
            total_us: 0,
            max_us: 0,
        }
    }
    fn add(&mut self, duration: Duration) {
        let us = u32::try_from(duration.as_micros()).unwrap_or(u32::MAX);
        if self.ring.len() < SAMPLES {
            self.ring.push(us);
        } else {
            self.ring[self.next] = us;
        }
        self.next = (self.next + 1) % SAMPLES;
        self.count += 1;
        self.total_us += u64::from(us);
        self.max_us = self.max_us.max(us);
    }
    fn json(&self) -> Value {
        let mut sorted = self.ring.clone();
        sorted.sort_unstable();
        let at = |q: f64| -> Value {
            if sorted.is_empty() {
                return Value::Null;
            }
            let index = ((sorted.len() as f64 * q).ceil() as usize).clamp(1, sorted.len()) - 1;
            json!(ms(sorted[index]))
        };
        json!({
            "count": self.count,
            "total_ms": ms_u64(self.total_us),
            "p50_ms": at(0.50),
            "p95_ms": at(0.95),
            "p99_ms": at(0.99),
            "max_ms": ms(self.max_us),
            "recent": sorted.len(),
        })
    }
}

fn ms(us: u32) -> f64 {
    (f64::from(us) / 10.0).round() / 100.0
}
fn ms_u64(us: u64) -> f64 {
    (us as f64 / 10.0).round() / 100.0
}

struct Health {
    since: Instant,
    requests: Series,
    events: Series,
    turns: Series,
    tails: Series,
    commits: Series,
    /// TP1: commits that don't fsync (`crate::durability::Relaxed`).
    relaxed_commits: Series,
    checkpoints: Series,
    slow_turns: u64,
    last_note: Option<Instant>,
    unnoted: u64,
    probe: Value,
}

static HEALTH: LazyLock<Mutex<Health>> = LazyLock::new(|| {
    Mutex::new(Health {
        since: Instant::now(),
        requests: Series::new(),
        events: Series::new(),
        turns: Series::new(),
        tails: Series::new(),
        commits: Series::new(),
        relaxed_commits: Series::new(),
        checkpoints: Series::new(),
        slow_turns: 0,
        last_note: None,
        unnoted: 0,
        probe: json!({"state": "running"}),
    })
});

fn with<T>(f: impl FnOnce(&mut Health) -> T) -> T {
    let mut health = HEALTH
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    f(&mut health)
}

/// What waited in the loop's queue.
#[derive(Clone, Copy)]
pub enum Queued {
    Request,
    Event,
}

/// A message taken from the queue, sent at `sent`.
pub fn queued(kind: Queued, sent: Instant) {
    let waited = sent.elapsed();
    with(|health| match kind {
        Queued::Request => health.requests.add(waited),
        Queued::Event => health.events.add(waited),
    });
}

/// One loop turn: its message's handling (`None` when the wait timed out)
/// and the tail every turn runs.
pub fn turn(handled: Option<(&str, Duration)>, tail: Duration) {
    let note = with(|health| {
        health.tails.add(tail);
        let (what, handler) = handled.unwrap_or(("idle", Duration::ZERO));
        if handled.is_some() {
            health.turns.add(handler);
        }
        let total = handler + tail;
        if total < SLOW_TURN {
            return None;
        }
        health.slow_turns += 1;
        let now = Instant::now();
        if health
            .last_note
            .is_some_and(|at| now.duration_since(at) < SLOW_NOTE_EVERY)
        {
            health.unnoted += 1;
            return None;
        }
        health.last_note = Some(now);
        let unnoted = std::mem::take(&mut health.unnoted);
        Some(format!(
            "slow control-loop turn: {what} {} ms, tail {} ms{}",
            handler.as_millis(),
            tail.as_millis(),
            if unnoted > 0 {
                format!(" ({unnoted} more slow turns since the last note)")
            } else {
                String::new()
            }
        ))
    });
    if let Some(line) = note {
        diag!("{line}");
    }
}

thread_local! {
    /// When the commit now running began, and whether it was relaxed.
    static COMMIT_STARTED: Cell<Option<(Instant, bool)>> = const { Cell::new(None) };
}

/// Times every commit and checkpoint of the loop's connection. The WAL hook
/// replaces SQLite's autocheckpoint, so it checkpoints as that would
/// (PASSIVE, at 1,000 frames).
pub fn install(connection: &mut Connection) -> rusqlite::Result<()> {
    connection.commit_hook(Some(|| {
        // TP1: a relaxed commit (`crate::durability`) doesn't fsync, so the
        // slow-disk hook leaves it alone; checkpoints do fsync.
        let relaxed = crate::durability::relaxed_now();
        COMMIT_STARTED.with(|started| started.set(Some((Instant::now(), relaxed))));
        #[cfg(debug_assertions)]
        if !relaxed {
            slow_disk();
        }
        false
    }))?;
    connection.wal_hook(Some(committed))
}

fn committed(wal: &mut Wal, frames: c_int) -> rusqlite::Result<()> {
    if let Some((started, relaxed)) = COMMIT_STARTED.with(Cell::take) {
        let took = started.elapsed();
        with(|health| {
            if relaxed {
                health.relaxed_commits.add(took)
            } else {
                health.commits.add(took)
            }
        });
        crate::durability::committed(relaxed);
    }
    if frames >= CHECKPOINT_FRAMES {
        let started = Instant::now();
        #[cfg(debug_assertions)]
        slow_disk();
        // As SQLite's own autocheckpoint: its outcome never fails the commit.
        let checkpointed = wal.checkpoint().is_ok();
        let took = started.elapsed();
        with(|health| health.checkpoints.add(took));
        // A checkpoint syncs the WAL before it copies it.
        if checkpointed {
            crate::durability::committed(false);
        }
    }
    Ok(())
}

/// Debug builds: as long as `ATLAS_TEST_COMMIT_DELAY_MS` says, where a slow
/// disk's fsync would be.
#[cfg(debug_assertions)]
fn slow_disk() {
    if let Some(delay) = commit_delay() {
        std::thread::sleep(delay);
    }
}

#[cfg(debug_assertions)]
fn commit_delay() -> Option<Duration> {
    static DELAY: LazyLock<Option<Duration>> = LazyLock::new(|| {
        std::env::var("ATLAS_TEST_COMMIT_DELAY_MS")
            .ok()
            .and_then(|value| value.parse::<u64>().ok())
            .filter(|&ms| ms > 0)
            .map(Duration::from_millis)
    });
    *DELAY
}

/// Probes the data folder on a thread of its own.
pub fn probe(dir: &Path) {
    let dir = dir.to_path_buf();
    std::thread::spawn(move || {
        let result =
            probe_folder(&dir).unwrap_or_else(|error| json!({"error": format!("{error:#}")}));
        with(|health| health.probe = result);
    });
}

fn probe_folder(dir: &Path) -> anyhow::Result<Value> {
    use std::io::Write as _;
    use std::os::fd::AsRawFd as _;
    let path: PathBuf = dir.join("health-probe.tmp");
    let _ = std::fs::remove_file(&path);
    let mut file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .open(&path)?;
    let removal = scopeguard(&path);
    let block = [0u8; 4096];
    let mut fsyncs = Vec::new();
    for _ in 0..5 {
        file.write_all(&block)?;
        let started = Instant::now();
        // What SQLite calls: fdatasync on Linux, fsync on macOS (not F_FULLFSYNC).
        #[cfg(target_os = "linux")]
        let status = unsafe { libc::fdatasync(file.as_raw_fd()) };
        #[cfg(not(target_os = "linux"))]
        let status = unsafe { libc::fsync(file.as_raw_fd()) };
        if status != 0 {
            anyhow::bail!("fsync failed: {}", std::io::Error::last_os_error());
        }
        fsyncs.push(micros(started.elapsed()));
    }
    let mut locks = Vec::new();
    for _ in 0..5 {
        let started = Instant::now();
        lock(&file, libc::F_WRLCK as libc::c_short)?;
        lock(&file, libc::F_UNLCK as libc::c_short)?;
        locks.push(micros(started.elapsed()));
    }
    drop(file);
    drop(removal);
    Ok(json!({"filesystem": filesystem(dir), "fsync_ms": fsyncs, "lock_ms": locks}))
}

fn micros(duration: Duration) -> f64 {
    ms(u32::try_from(duration.as_micros()).unwrap_or(u32::MAX))
}

/// A POSIX record lock, as SQLite takes.
fn lock(file: &std::fs::File, kind: libc::c_short) -> anyhow::Result<()> {
    use std::os::fd::AsRawFd as _;
    let mut request: libc::flock = unsafe { std::mem::zeroed() };
    request.l_type = kind;
    request.l_whence = libc::SEEK_SET as libc::c_short;
    if unsafe { libc::fcntl(file.as_raw_fd(), libc::F_SETLK, &request) } != 0 {
        anyhow::bail!("lock failed: {}", std::io::Error::last_os_error());
    }
    Ok(())
}

/// Removes the probe's file however the probe ends.
fn scopeguard(path: &Path) -> impl Drop + '_ {
    struct Remove<'a>(&'a Path);
    impl Drop for Remove<'_> {
        fn drop(&mut self) {
            let _ = std::fs::remove_file(self.0);
        }
    }
    Remove(path)
}

/// The data folder's file system: its name on macOS, a known magic number's
/// name on Linux (a network one says so), else the number.
fn filesystem(dir: &Path) -> String {
    use std::os::unix::ffi::OsStrExt as _;
    let Ok(path) = std::ffi::CString::new(dir.as_os_str().as_bytes()) else {
        return "unknown".into();
    };
    let mut stats: libc::statfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statfs(path.as_ptr(), &mut stats) } != 0 {
        return "unknown".into();
    }
    #[cfg(target_os = "macos")]
    {
        let name = unsafe { std::ffi::CStr::from_ptr(stats.f_fstypename.as_ptr()) };
        name.to_string_lossy().into_owned()
    }
    #[cfg(not(target_os = "macos"))]
    {
        #[allow(clippy::unnecessary_cast)]
        let magic = stats.f_type as u64;
        linux_filesystem(magic)
    }
}

#[cfg(not(target_os = "macos"))]
fn linux_filesystem(magic: u64) -> String {
    match magic {
        0xEF53 => "ext4",
        0x5846_5342 => "xfs",
        0x9123_683E => "btrfs",
        0x0102_1994 => "tmpfs",
        0x794C_7630 => "overlayfs",
        0x2FC1_2FC1 => "zfs",
        0x6969 => "nfs (network)",
        0xFF53_4D42 => "cifs (network)",
        0xFE53_4D42 => "smb2 (network)",
        0x0102_1997 => "9p (network)",
        0x00C3_6400 => "ceph (network)",
        0x6573_5546 => "fuse",
        0x6A65_6A63 => "virtiofs",
        _ => return format!("0x{magic:x}"),
    }
    .into()
}

/// `runtime.health`: the series and the probe; `reset: true` starts the
/// series again (for a measurement window).
pub fn read(params: &Value) -> Value {
    with(|health| {
        let reply = json!({
            "since_ms": health.since.elapsed().as_millis() as u64,
            "request_queue": health.requests.json(),
            "event_queue": health.events.json(),
            "turns": health.turns.json(),
            "tails": health.tails.json(),
            "commits": health.commits.json(),
            "relaxed_commits": health.relaxed_commits.json(),
            "checkpoints": health.checkpoints.json(),
            "slow_turns": health.slow_turns,
            "data_folder": health.probe.clone(),
        });
        if params["reset"].as_bool() == Some(true) {
            health.since = Instant::now();
            for series in [
                &mut health.requests,
                &mut health.events,
                &mut health.turns,
                &mut health.tails,
                &mut health.commits,
                &mut health.relaxed_commits,
                &mut health.checkpoints,
            ] {
                *series = Series::new();
            }
            health.slow_turns = 0;
        }
        reply
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_series_reports_percentiles_of_its_recent_samples() {
        let mut series = Series::new();
        for ms in 1..=100 {
            series.add(Duration::from_millis(ms));
        }
        let value = series.json();
        assert_eq!(value["count"], 100);
        assert_eq!(value["p50_ms"], 50.0);
        assert_eq!(value["p95_ms"], 95.0);
        assert_eq!(value["max_ms"], 100.0);
        for _ in 0..SAMPLES {
            series.add(Duration::from_millis(1));
        }
        assert_eq!(series.json()["p99_ms"], 1.0, "only recent samples rank");
        assert_eq!(series.json()["max_ms"], 100.0, "the maximum is since start");
    }

    #[test]
    fn commits_and_checkpoints_are_timed_and_the_wal_is_still_checkpointed() {
        let dir = tempfile::tempdir().unwrap();
        let mut connection = Connection::open(dir.path().join("t.sqlite3")).unwrap();
        connection
            .pragma_update(None, "journal_mode", "WAL")
            .unwrap();
        install(&mut connection).unwrap();
        connection.execute_batch("CREATE TABLE t(b BLOB)").unwrap();
        let before = with(|health| (health.commits.count, health.checkpoints.count));
        // About 1,100 frames: past the checkpoint threshold.
        for _ in 0..550 {
            connection
                .execute("INSERT INTO t VALUES(zeroblob(5000))", [])
                .unwrap();
        }
        let after = with(|health| (health.commits.count, health.checkpoints.count));
        assert!(after.0 >= before.0 + 550, "{before:?} {after:?}");
        assert!(
            after.1 > before.1,
            "the hook checkpoints: {before:?} {after:?}"
        );
        let wal = std::fs::metadata(dir.path().join("t.sqlite3-wal"))
            .unwrap()
            .len();
        // A checkpointed WAL is reused from its start rather than growing past it.
        assert!(wal < 2_000 * 8_192, "{wal}");
    }

    #[test]
    fn the_probe_names_the_file_system_and_times_fsyncs_and_locks() {
        let dir = tempfile::tempdir().unwrap();
        let value = probe_folder(dir.path()).unwrap();
        assert_eq!(value["fsync_ms"].as_array().unwrap().len(), 5);
        assert_eq!(value["lock_ms"].as_array().unwrap().len(), 5);
        assert_ne!(value["filesystem"], "unknown");
        assert!(!dir.path().join("health-probe.tmp").exists());
    }

    #[test]
    fn a_reset_starts_the_series_again() {
        queued(Queued::Request, Instant::now());
        assert!(
            read(&json!({"reset": true}))["request_queue"]["count"]
                .as_u64()
                .unwrap()
                >= 1
        );
        // Other tests may add meanwhile; the reset itself leaves few.
        assert!(read(&json!({}))["request_queue"]["count"].as_u64().unwrap() < 50);
    }
}
