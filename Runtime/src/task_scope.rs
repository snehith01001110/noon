//! User-requested context, independent of observed file activity and permissions.
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Area {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Scope {
    pub project_id: String,
    pub areas: Vec<Area>,
}

impl Scope {
    pub fn validate(&self, project: &str) -> Result<()> {
        if self.project_id != project || self.areas.is_empty() || self.areas.len() > 16 {
            bail!("Requested scope must contain 1–16 areas from the selected project");
        }
        let mut seen = BTreeSet::new();
        for area in &self.areas {
            let prefix = ["dir", "logical", "module-family"]
                .into_iter()
                .find_map(|kind| area.id.strip_prefix(&format!("{kind}:{project}:")));
            if area.id.len() > 4096
                || prefix.is_none_or(|id| {
                    id.is_empty()
                        || !id
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
                })
                || area.id.chars().any(char::is_control)
                || area.name.trim().is_empty()
                || area.name.len() > 256
                || area.name.chars().any(char::is_control)
                || !seen.insert(&area.id)
            {
                bail!("Invalid, foreign or duplicate requested area");
            }
        }
        if serde_json::to_vec(self)?.len() > 16 * 1024 {
            bail!("Requested scope exceeds metadata budget");
        }
        Ok(())
    }

    pub fn prompt(&self, instructions: &str) -> Result<String> {
        Ok(format!(
            "{instructions}\n\nAtlas requested areas (context only; file access is unrestricted):\n{}",
            serde_json::to_string(&self.areas)?
        ))
    }
}
