//! OG3 (OUTSIDE_GIT_SPRINT.md): whether Git is rewriting a task's workspace now, so
//! the files it writes there aren't journaled as the agent's edits. On November 20 an
//! agent's own `git merge main` wrote three files, the watcher journaled them as its
//! edits, and another task's brief said it "last edited" a file it never touched.
//!
//! Shared, in the task's supervisor, by the Trace2 reader (which sees the agent's Git
//! start and end in the workspace) and the workspace watcher (which drops what
//! arrives while a rewriting command runs and for a short settle after, when its
//! events are still on their way). The runtime holds it too while its own Git write
//! runs in a running task's workspace ("Update from …", a discard). Nothing is
//! relabelled: the records are absent, so older runtimes and apps read the journal as
//! before; the change list and the map's overlay still follow from the relist a
//! finished Git command already asks for.
//!
//! What the reader can't follow fails towards the agent (MG3): a command beyond its
//! limits, or one whose packet it had to drop, holds nothing, so what it writes is
//! journaled as edits. An edit too many is a smaller fault than an agent's own work
//! going unseen, and it ends with that command: the reader never stops for good.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// Commands that rewrite the working tree from Git's own objects. `add`, `commit`,
/// `rm` and `mv` write what the agent decided; `apply` and `am` aren't traced, which
/// is right: a patch the agent applies is its edit.
pub const REWRITING: &[&str] = &[
    "checkout",
    "switch",
    "restore",
    "reset",
    "merge",
    "rebase",
    "cherry-pick",
    "revert",
    "stash",
    "pull",
];

/// After the last rewriting command ends, its writes' events may still arrive.
const SETTLE: Duration = Duration::from_millis(500);
/// A command running longer than this no longer counts (its exit lost, an editor
/// left open in a rebase): the watcher is never silenced for good.
const LONGEST: Duration = Duration::from_secs(600);

pub fn settle() -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_GIT_WRITING_SETTLE_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return Duration::from_millis(ms);
    }
    SETTLE
}

#[derive(Default, Debug)]
pub struct GitWriting {
    inner: Mutex<Inner>,
}

#[derive(Default, Debug)]
struct Inner {
    /// Trace2 session id → when its rewriting command started.
    running: HashMap<String, Instant>,
    ended: Option<Instant>,
    /// Noon's own Git write in the workspace, until then.
    held: Option<Instant>,
}

impl GitWriting {
    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// A traced command started; it counts only if it rewrites files.
    pub fn began(&self, key: &str, command: &str) {
        if REWRITING.contains(&command) {
            self.lock().running.insert(key.to_owned(), Instant::now());
        }
    }

    pub fn ended(&self, key: &str) {
        let mut inner = self.lock();
        if inner.running.remove(key).is_some() {
            inner.ended = Some(Instant::now());
        }
    }

    /// Noon's own Git in the workspace: its writes aren't the agent's until `until`
    /// (the write's deadline when it starts, its settle when it ends).
    pub fn hold_until(&self, until: Instant) {
        self.lock().held = Some(until);
    }

    /// Whether a write seen at `at` is Git's.
    pub fn writing(&self, at: Instant) -> bool {
        let inner = self.lock();
        inner
            .running
            .values()
            .any(|started| at.saturating_duration_since(*started) < LONGEST)
            || inner
                .ended
                .is_some_and(|ended| at.saturating_duration_since(ended) < settle())
            || inner.held.is_some_and(|until| at < until)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_rewriting_commands_count_while_they_run_and_for_the_settle() {
        let w = GitWriting::default();
        let t = Instant::now();
        assert!(!w.writing(t));
        w.began("a", "commit");
        w.began("b", "status");
        assert!(
            !w.writing(Instant::now()),
            "commit and status write nothing of Git's own"
        );
        w.began("c", "merge");
        assert!(w.writing(Instant::now()));
        w.ended("c");
        let ended = Instant::now();
        assert!(w.writing(ended));
        assert!(!w.writing(ended + settle() + Duration::from_millis(1)));
        // A command whose exit was lost counts no longer than LONGEST.
        w.began("d", "rebase");
        assert!(w.writing(Instant::now()));
        assert!(!w.writing(Instant::now() + LONGEST + settle()));
        w.ended("d");
        assert!(!w.writing(Instant::now() + settle() + Duration::from_millis(1)));
        // Noon's own write holds it until its deadline, which the end shortens.
        let now = Instant::now() + LONGEST;
        w.hold_until(now + Duration::from_secs(60));
        assert!(w.writing(now + Duration::from_secs(30)));
        w.hold_until(now);
        assert!(!w.writing(now + Duration::from_millis(1)));
    }
}
