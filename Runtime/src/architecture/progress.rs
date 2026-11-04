//! P0.8: the worker's progress, for the app's status line. One stdout line per
//! report, `{"progress":{"phase":"reading","done":N,"total":M}}`, beside the two
//! status lines (`worker::Status`); the runtime's reader keeps the latest and
//! never counts these against the status budget. A report goes out at each
//! phase change and at most once a second while files are read. Nothing here
//! is part of a publication, so maps stay a function of the repository.
use serde::{Deserialize, Serialize};
use std::io::Write;
use std::sync::atomic::{AtomicU8, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

/// Longest progress line the runtime accepts.
pub const LINE_LIMIT: usize = 512;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Phase {
    /// Listing the repository's files with Git.
    Listing = 1,
    /// Reading and hashing them (`done` of `total`).
    Reading = 2,
    /// Folders, packages and the structure tier.
    Structure = 3,
    /// The full tier: connections, deployment and code-level declarations.
    Connections = 4,
}

impl Phase {
    pub fn as_str(self) -> &'static str {
        match self {
            Phase::Listing => "listing",
            Phase::Reading => "reading",
            Phase::Structure => "structure",
            Phase::Connections => "connections",
        }
    }

    fn from_u8(value: u8) -> Option<Phase> {
        [
            Phase::Listing,
            Phase::Reading,
            Phase::Structure,
            Phase::Connections,
        ]
        .into_iter()
        .find(|p| *p as u8 == value)
    }

    pub fn parse(text: &str) -> Option<Phase> {
        (1..=4)
            .filter_map(Phase::from_u8)
            .find(|p| p.as_str() == text)
    }
}

/// One report, as printed and as the runtime keeps it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Report {
    pub phase: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub done: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Line {
    progress: Report,
}

/// A progress line, if `line` is one; `Err` for a progress line that is too long
/// or malformed (the reader fails the run as invalid output).
pub fn parse(line: &[u8]) -> Option<Result<Report, &'static str>> {
    if !line.starts_with(b"{\"progress\":") {
        return None;
    }
    if line.len() > LINE_LIMIT {
        return Some(Err("progress line exceeds 512 bytes"));
    }
    Some(
        serde_json::from_slice::<Line>(line)
            .ok()
            .map(|l| l.progress)
            .filter(|r| Phase::parse(&r.phase).is_some())
            .ok_or("malformed progress line"),
    )
}

static PHASE: AtomicU8 = AtomicU8::new(0);
static DONE: AtomicUsize = AtomicUsize::new(0);
static TOTAL: AtomicUsize = AtomicUsize::new(0);

pub fn set(phase: Phase) {
    PHASE.store(phase as u8, Ordering::Relaxed);
}

/// The reading phase begins, with `total` listed files.
pub fn reading(total: usize) {
    DONE.store(0, Ordering::Relaxed);
    TOTAL.store(total, Ordering::Relaxed);
    set(Phase::Reading);
}

/// `n` more files read.
pub fn read(n: usize) {
    DONE.fetch_add(n, Ordering::Relaxed);
}

fn report(phase: Phase) -> Report {
    let counted = phase == Phase::Reading;
    Report {
        phase: phase.as_str().into(),
        done: counted.then(|| DONE.load(Ordering::Relaxed) as u64),
        total: counted.then(|| TOTAL.load(Ordering::Relaxed) as u64),
    }
}

/// Starts the worker's reporter thread; it ends with the process. Lines are
/// written whole under stdout's lock, so they never split a status line.
pub fn start() {
    let _ = std::thread::Builder::new()
        .name("atlas-analyze-progress".into())
        .spawn(|| {
            let mut last: Option<Report> = None;
            let mut printed = Instant::now();
            loop {
                std::thread::sleep(Duration::from_millis(200));
                let Some(phase) = Phase::from_u8(PHASE.load(Ordering::Relaxed)) else {
                    continue;
                };
                let now = report(phase);
                let new_phase = last.as_ref().map(|l| l.phase.as_str()) != Some(phase.as_str());
                let moved = last.as_ref() != Some(&now);
                if new_phase || (moved && printed.elapsed() >= Duration::from_secs(1)) {
                    let line = serde_json::json!({ "progress": now }).to_string();
                    let mut out = std::io::stdout().lock();
                    // The runtime may be gone; the lifeline ends the process then.
                    let _ = writeln!(out, "{line}").and_then(|_| out.flush());
                    last = Some(now);
                    printed = Instant::now();
                }
            }
        });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn progress_lines_are_told_apart_and_bounded() {
        assert_eq!(parse(br#"{"tier":"structure","status":"ok"}"#), None);
        assert_eq!(
            parse(br#"{"progress":{"phase":"reading","done":3,"total":10}}"#),
            Some(Ok(Report {
                phase: "reading".into(),
                done: Some(3),
                total: Some(10)
            }))
        );
        assert_eq!(
            parse(br#"{"progress":{"phase":"connections"}}"#)
                .unwrap()
                .unwrap()
                .phase,
            "connections"
        );
        assert!(matches!(
            parse(br#"{"progress":{"phase":"dreaming"}}"#),
            Some(Err(_))
        ));
        assert!(matches!(
            parse(br#"{"progress":{"phase":"reading","extra":1}}"#),
            Some(Err(_))
        ));
        let long = format!(r#"{{"progress":{{"phase":"{}"}}}}"#, "x".repeat(600));
        assert!(matches!(parse(long.as_bytes()), Some(Err(_))));
        for phase in [
            Phase::Listing,
            Phase::Reading,
            Phase::Structure,
            Phase::Connections,
        ] {
            assert_eq!(Phase::parse(phase.as_str()), Some(phase));
        }
    }
}
