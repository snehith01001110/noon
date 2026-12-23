//! PL13: freeing merged workspaces without a click. One test: a workspace goes, as
//! the user's own cleanup does it, only while it holds nothing
//! (`workspace_discard`); "automatic" adds rules:
//!
//! 1. the agent has ended and the task is merged: at once unless the user chose to
//!    wait 1, 3 or 7 days, or never (WL3); a task whose agent ended because Noon quit
//!    waits a day, so it can be resumed. Noon never stops an agent to free its
//!    workspace;
//! 2. merged by ancestry (its branch is deleted only then).
//!    A task that committed nothing is kept until the user removes it;
//! 3. no file of it is open and unsaved in Noon (the app says which), and no program
//!    uses it.
//!
//! Files Git ignores (build output, dependencies, logs) go with it. A task the user
//! removed is deleted whole, its record too, once it holds nothing (WL5): that is
//! what "Remove" says, whatever the setting.
//!
//! The scheduler (`server/auto_free.rs`) looks at one finished workspace a minute
//! (every few seconds while there is something to free), never in the runtime's first
//! minute nor while anything starts, merges or cleans; its looks also give the
//! standing total ("12.4 GB in finished workspaces · 3 can be freed"). An interrupted
//! freeing is finished by itself, and so is one an earlier version left half done
//! (NL2), whatever the setting.

use crate::database::Session;
use serde::{Deserialize, Serialize};

/// How long a workspace's freed record is kept.
pub const FREED_DAYS: i64 = 30;
pub const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// Now, moved by `ATLAS_TEST_NOW_OFFSET_MS` in debug builds (the day-count tests).
pub fn now() -> i64 {
    #[cfg(debug_assertions)]
    if let Some(offset) = std::env::var("ATLAS_TEST_NOW_OFFSET_MS")
        .ok()
        .and_then(|v| v.parse::<i64>().ok())
    {
        return crate::protocol::now() + offset;
    }
    crate::protocol::now()
}

/// What the scheduler last saw of a finished workspace.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Seen {
    pub bytes: Option<u64>,
    /// It passed every rule but the days (and the user's setting).
    pub can_free: bool,
    /// Why it is kept, in a sentence.
    pub kept: Option<String>,
    /// When a look first found it merged at its current commit (Unix ms).
    pub merged_since: Option<i64>,
    /// That commit: new commits (a resumed task's) start the days again.
    pub head: Option<String>,
    /// This look found it merged (the cleanup's preview was eligible).
    pub eligible: bool,
    pub at: i64,
    /// A program was using it: when to look again, sooner than usual.
    pub again: Option<i64>,
    /// NL5: what keeps it (`workspace_loss::Kept`, or "in_use", "no_commits"), and
    /// what it holds that nothing else does; None when it couldn't be read.
    #[serde(default)]
    pub code: Option<String>,
    #[serde(default)]
    pub commits: Option<u64>,
    #[serde(default)]
    pub files: Option<u64>,
    /// Its branch's commit and its files, to tell whether they changed since the
    /// user chose to keep them.
    #[serde(default)]
    pub holds: String,
    /// Why its freeing was refused, and since when it has been that.
    #[serde(default)]
    pub refused: Option<(String, i64)>,
    /// The user had removed the task by then: what an earlier look found doesn't ask.
    #[serde(default)]
    pub removed: bool,
}

/// One freed workspace, for Cleanup's "Freed automatically" (30 days).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Freed {
    pub session_id: String,
    pub title: String,
    pub project_id: String,
    pub bytes: Option<u64>,
    pub at: i64,
}

/// When finished, merged workspaces are freed (`auto_free_days` in the metadata:
/// absent or "merged", "0", or a number of days).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum When {
    /// As soon as the task is merged and its agent has ended (the default, WL3).
    Merged,
    Never,
    Days(i64),
}
impl When {
    pub fn read(stored: Option<&str>) -> Self {
        match stored.map(str::parse::<i64>) {
            Some(Ok(days)) if days > 0 => Self::Days(days),
            Some(Ok(_)) => Self::Never,
            _ => Self::Merged,
        }
    }
}

/// Whether a finished task's workspace may go now, when the cleanup's proof
/// agrees. With days: that long after the latest of its last Noon merge, the
/// look that first found it merged since it last wasn't, and its agent's end.
/// An agent that ended because Noon quit or stopped (`quit_at`, or the state
/// `interrupted`) didn't end its task: it can be resumed for a day.
pub fn due(
    session: &Session,
    merged_since: Option<i64>,
    when: When,
    quit_at: Option<i64>,
    now: i64,
) -> bool {
    if !matches!(
        session.state.as_str(),
        "stopped" | "exited" | "failed" | "interrupted"
    ) {
        return false;
    }
    let ended = session.ended_at.unwrap_or(i64::MIN);
    let cut_short = session.state == "interrupted"
        || quit_at.is_some_and(|at| ended <= at.saturating_add(60 * 1000));
    let grace = if cut_short {
        ended
            .max(quit_at.unwrap_or(i64::MIN))
            .max(session.created_at)
    } else {
        i64::MIN
    };
    if cut_short && now.saturating_sub(grace) < DAY_MS {
        return false;
    }
    match when {
        When::Merged => true,
        When::Never => false,
        When::Days(days) => {
            merged_since.is_some_and(|since| now - since.max(ended) >= days * DAY_MS)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn session(state: &str) -> Session {
        serde_json::from_value(json!({"id":"s","project_id":"p","title":"t","provider":"Shell",
            "program":"/bin/sh","args":[],"workspace":"/w","branch":"atlas/s","state":state,"created_at":0,
            "exit_code":null,"error":null,"attention":false}))
        .unwrap()
    }

    #[test]
    fn the_setting_reads_what_older_versions_stored() {
        assert_eq!(When::read(None), When::Merged);
        assert_eq!(When::read(Some("merged")), When::Merged);
        assert_eq!(When::read(Some("0")), When::Never);
        assert_eq!(When::read(Some("3")), When::Days(3));
    }

    #[test]
    fn the_days_count_from_the_merge_and_only_for_an_ended_agent() {
        let mut session = session("exited");
        let old = |s: &Session, since, days, now| due(s, since, When::Days(days), None, now);
        assert!(old(&session, Some(0), 3, 3 * DAY_MS));
        assert!(!old(&session, Some(0), 3, 3 * DAY_MS - 1));
        assert!(!old(&session, None, 1, 100 * DAY_MS), "never merged");
        // Counted from the agent's end when that came after the merge (a resume).
        session.ended_at = Some(2 * DAY_MS);
        assert!(!old(&session, Some(0), 3, 3 * DAY_MS));
        assert!(old(&session, Some(0), 3, 5 * DAY_MS));
        assert!(!due(&session, Some(0), When::Never, None, 100 * DAY_MS));
        session.state = "running".into();
        for when in [When::Merged, When::Days(1)] {
            assert!(
                !due(&session, Some(0), when, None, 100 * DAY_MS),
                "an agent is never stopped for it"
            );
        }
    }

    #[test]
    fn a_task_ended_by_quitting_noon_can_be_resumed_for_a_day() {
        let mut ended = session("stopped");
        ended.ended_at = Some(1_000);
        assert!(due(&ended, None, When::Merged, None, 1_001));
        assert!(!due(&ended, None, When::Merged, Some(900), DAY_MS));
        assert!(due(&ended, None, When::Merged, Some(900), DAY_MS + 1_000));
        // It ran again after that quit and ended by itself.
        ended.ended_at = Some(900 + 61_000);
        assert!(due(&ended, None, When::Merged, Some(900), 62_000));
        // Noon itself was killed.
        let mut lost = session("interrupted");
        lost.ended_at = Some(1_000);
        assert!(!due(&lost, None, When::Merged, None, DAY_MS));
        assert!(due(&lost, None, When::Merged, None, DAY_MS + 1_000));
    }
}
