//! What a supervisor tells the runtime, one JSON line each (split from supervisor.rs, N9).
use serde::{Deserialize, Serialize};

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Event {
    /// The agent's process runs; PL1: with the supervisor's own phases.
    Started {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        phases: Option<crate::server::start_timing::SupervisorPhases>,
    },
    /// PL1: the project's lock is held (another task's checkout, a merge or a
    /// cleanup); the agent launches when its turn comes.
    Waiting,
    /// PL3: the task's setup is `running`, `failed` (waiting for Run Again or
    /// Start the Agent Anyway) or `done`.
    Setup {
        state: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        exit_code: Option<i32>,
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        timed_out: bool,
    },
    /// PL6: the title the agent gives its conversation (cleaned, at most 80
    /// characters), and where it was read (`terminal`).
    Title {
        title: String,
        source: String,
    },
    /// `agent_choice`: the agent's `model` or `effort` changed in its own terminal.
    Choice {
        field: String,
        value: String,
    },
    /// MG10: another session's message reached the agent, from this process.
    Message {
        from: u32,
    },
    /// PL22: the commands the agent started in sessions of their own, still running
    /// (Stop Task… says it ends them too).
    Commands {
        count: usize,
    },
    /// PL22: processes the agent started that Stop couldn't end, as "name (pid)".
    LeftAfterStop {
        names: Vec<String>,
    },
    /// PL3: what a workspace's setup brought along (PL13 checks it unchanged).
    SetupCopied {
        session: String,
        files: u64,
    },
    Output {
        data: String,
    },
    Exited {
        code: u32,
    },
    Error {
        message: String,
    },
    Agent {
        state: String,
    },
    Activity {
        observation: crate::provider::ClaudeActivity,
    },
    Git {
        observation: crate::git_activity::Metadata,
    },
    /// A workspace write observation (AM4), stored like Git's; XP8: with the
    /// copy whose workspace it was written in.
    Workspace {
        observation: crate::git_activity::Metadata,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        copy: Option<String>,
    },
}
