//! What the runtime tells a task's supervisor (moved out of supervisor.rs whole for
//! OG3, at its size limit).
use serde::{Deserialize, Serialize};

#[derive(Debug, Deserialize, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Control {
    Input {
        data: String,
    },
    Resize {
        rows: u16,
        cols: u16,
    },
    Interrupt,
    Stop,
    /// ED0: the user saves this file (`path`: the id, base64 of its raw path
    /// in the workspace) now; its first edit before `until` (ms since the
    /// epoch) is the user's, not the agent's.
    OwnWrite {
        path: String,
        until: i64,
    },
    /// OG3: Noon's own Git write in the workspace runs until `until` (ms since the
    /// epoch; its deadline when it starts, its settle when it ends): what it writes
    /// isn't the agent's.
    GitWriting {
        until: i64,
    },
    /// PL3: after a failed setup, run its command again, or start the agent anyway.
    SetupRetry,
    SetupSkip,
}
