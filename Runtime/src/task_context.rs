//! SM12: architecture task context (`architecture_task_context_v1`). Systems the
//! user selected on the map are captured with a task as explicit context. Like a
//! requested scope, it is context only: never observed membership or a
//! permission boundary. The capture names the publication it was taken from and
//! is checked against it when a draft is saved; a saved draft then launches with
//! exactly the context it captured, whatever the map shows later.
use crate::architecture::model::Publication;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

pub const CAPABILITY: &str = "architecture_task_context_v1";
const MAX_SYSTEMS: usize = 16;
const MAX_BYTES: usize = 16 * 1024;
const KINDS: [&str; 12] = [
    "repository",
    "source_group",
    "application",
    "library",
    "component",
    "interface",
    "setting",
    "datastore",
    "channel",
    "external_endpoint",
    "ingress",
    "build_step",
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct System {
    pub id: String,
    pub name: String,
    pub kind: String,
    /// Owned paths as published (unpadded base64url; `""` is the root).
    pub paths: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Context {
    pub project_id: String,
    pub publication_id: String,
    pub systems: Vec<System>,
}

fn identifier(id: &str) -> bool {
    let Some((adapter, local)) = id.split_once(':') else {
        return false;
    };
    let a = adapter.as_bytes();
    !a.is_empty()
        && a.len() <= 32
        && a[0].is_ascii_lowercase()
        && a.iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'_')
        && !local.is_empty()
        && local
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_.:-".contains(&b))
}

fn text(value: &str) -> bool {
    !value.trim().is_empty() && value.len() <= 256 && !value.chars().any(char::is_control)
}

impl Context {
    /// Structure only: 1–16 distinct systems of this project, well-formed
    /// identifiers, names and paths, at most 16 KiB.
    pub fn validate(&self, project: &str) -> Result<()> {
        let publication_ok = self
            .publication_id
            .strip_prefix("sha256:")
            .is_some_and(|h| {
                h.len() == 64
                    && h.bytes()
                        .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
            });
        if self.project_id != project
            || !publication_ok
            || self.systems.is_empty()
            || self.systems.len() > MAX_SYSTEMS
        {
            bail!("Selected systems must be 1–16 systems from the selected project's map");
        }
        let mut seen = BTreeSet::new();
        for system in &self.systems {
            let paths_ok = system.paths.len() <= 256
                && system
                    .paths
                    .iter()
                    .all(|p| crate::architecture::text::decode_path(p, true).is_ok());
            if system.id.len() > 4096
                || !identifier(&system.id)
                || !text(&system.name)
                || !KINDS.contains(&system.kind.as_str())
                || !paths_ok
                || !seen.insert(&system.id)
            {
                bail!("Invalid or duplicate selected system");
            }
        }
        if serde_json::to_vec(self)?.len() > MAX_BYTES {
            bail!("Selected systems exceed the metadata budget");
        }
        Ok(())
    }

    /// Checks the capture against the publication it names: every system exists
    /// there with the same name, kind and owned paths.
    pub fn matches(&self, publication: &Publication) -> Result<()> {
        if publication.publication_id != self.publication_id
            || publication.project_id != self.project_id
        {
            bail!("Selected systems come from another map");
        }
        let entities: BTreeMap<&str, &crate::architecture::model::Entity> = publication
            .entities
            .iter()
            .map(|e| (e.id.as_str(), e))
            .collect();
        for system in &self.systems {
            let current = entities.get(system.id.as_str());
            let same = current.is_some_and(|e| {
                e.name == system.name
                    && e.kind.as_str() == system.kind
                    && e.owned_paths == system.paths
            });
            if !same {
                bail!(
                    "Selected system {} is not in the current map; select it again",
                    system.name
                );
            }
        }
        Ok(())
    }

    /// The labeled block appended to the effective prompt (only for providers
    /// that take one), with decoded paths.
    pub fn block(&self) -> Result<String> {
        let systems: Vec<serde_json::Value> = self
            .systems
            .iter()
            .map(|s| {
                let paths: Vec<String> = s
                    .paths
                    .iter()
                    .filter_map(|p| crate::architecture::text::decode_path(p, true).ok())
                    .map(|raw| {
                        if raw.is_empty() {
                            ".".into()
                        } else {
                            String::from_utf8_lossy(&raw).into_owned()
                        }
                    })
                    .collect();
                serde_json::json!({"name": s.name, "kind": s.kind, "paths": paths})
            })
            .collect();
        Ok(format!(
            "Atlas selected systems (context only; file access is unrestricted):\n{}",
            serde_json::to_string(&systems)?
        ))
    }
}

/// The effective prompt: the literal instructions, then the requested-scope
/// block, then the selected-systems block, each only when present.
pub fn effective_prompt(
    instructions: &str,
    scope: Option<&crate::task_scope::Scope>,
    context: Option<&Context>,
) -> Result<Option<String>> {
    if scope.is_none() && context.is_none() {
        return Ok(None);
    }
    let mut prompt = match scope {
        Some(scope) => scope.prompt(instructions)?,
        None => instructions.to_owned(),
    };
    if let Some(context) = context {
        prompt.push_str("\n\n");
        prompt.push_str(&context.block()?);
    }
    Ok(Some(prompt))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn context() -> Context {
        Context {
            project_id: "p".into(),
            publication_id: format!("sha256:{}", "a".repeat(64)),
            systems: vec![System {
                id: "compose:d.Lg.s.YmFja2VuZA".into(),
                name: "backend".into(),
                kind: "application".into(),
                paths: vec!["YmFja2VuZA".into()],
            }],
        }
    }

    #[test]
    fn structure_is_checked() {
        context().validate("p").unwrap();
        let mut bad = vec![];
        let mut c = context();
        c.project_id = "q".into();
        bad.push(c);
        let mut c = context();
        c.systems.clear();
        bad.push(c);
        let mut c = context();
        c.systems.push(c.systems[0].clone());
        bad.push(c);
        let mut c = context();
        c.systems[0].name = "bad\nname".into();
        bad.push(c);
        let mut c = context();
        c.systems[0].kind = "role".into();
        bad.push(c);
        let mut c = context();
        c.systems[0].paths = vec!["Li4vZXRj".into()]; // ../etc
        bad.push(c);
        let mut c = context();
        c.publication_id = "sha256:short".into();
        bad.push(c);
        let mut c = context();
        c.systems = (0..17)
            .map(|i| System {
                id: format!("structure:x{i}"),
                name: "n".into(),
                kind: "library".into(),
                paths: vec![],
            })
            .collect();
        bad.push(c);
        let mut c = context();
        c.systems[0].paths = vec!["YWFh".repeat(1500)];
        bad.push(c);
        for c in bad {
            assert!(c.validate("p").is_err(), "{c:?}");
        }
    }

    #[test]
    fn prompts_append_blocks_in_order() {
        let c = context();
        assert_eq!(effective_prompt("do it", None, None).unwrap(), None);
        let prompt = effective_prompt("do it", None, Some(&c)).unwrap().unwrap();
        assert_eq!(
            prompt,
            "do it\n\nAtlas selected systems (context only; file access is unrestricted):\n[{\"kind\":\"application\",\"name\":\"backend\",\"paths\":[\"backend\"]}]"
        );
    }
}
