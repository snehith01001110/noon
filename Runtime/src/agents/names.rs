//! The app's agent names, as the runtime's facts read them (moved whole out of
//! `facts.rs` for XP10).
use super::facts::NAMES_BYTES;
use serde::Deserialize;
use std::collections::HashMap;
use std::path::Path;

/// The app's agent names (`agent-identities-v1.json`): a name the user chose,
/// or "Agent <slot>". Anything unreadable gives none.
pub fn agent_names(data: &Path) -> HashMap<String, String> {
    #[derive(Deserialize)]
    struct Agent {
        #[serde(rename = "sessionID")]
        session: String,
        slot: u32,
        name: Option<String>,
    }
    #[derive(Deserialize)]
    struct Document {
        #[serde(rename = "schemaVersion")]
        version: u32,
        agents: Vec<Agent>,
    }
    let path = data.join("agent-identities-v1.json");
    let readable =
        std::fs::symlink_metadata(&path).is_ok_and(|m| m.is_file() && m.len() <= NAMES_BYTES);
    let document = readable
        .then(|| std::fs::read(&path).ok())
        .flatten()
        .and_then(|bytes| serde_json::from_slice::<Document>(&bytes).ok())
        .filter(|d| d.version == 1);
    document
        .map(|d| {
            d.agents
                .into_iter()
                .map(|a| {
                    let name = a
                        .name
                        .map(|n| n.trim().to_owned())
                        .filter(|n| !n.is_empty())
                        .unwrap_or_else(|| format!("Agent {}", a.slot));
                    (a.session, name)
                })
                .collect()
        })
        .unwrap_or_default()
}
