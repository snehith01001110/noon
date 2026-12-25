//! SH4: connection metadata, folder presence on the actual host, and names
//! delivered through the protocol instead of writes on the Mac's filesystem.
use super::Server;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{collections::HashSet, fs::File, path::Path, time::Instant};

impl Server {
    pub(super) fn hello(&self) -> Value {
        let capabilities: Vec<_> = crate::capabilities::ALL
            .iter()
            .copied()
            .filter(|capability| *capability != crate::listen::TERMINAL_LANE)
            .collect();
        json!({"protocol_version":1,"runtime_version":env!("CARGO_PKG_VERSION"),"capabilities":capabilities,"max_sessions":super::MAX_RUNNING,"build":crate::listen::BUILD,"host":crate::listen::host(),"startup_ms":self.startup.timings})
    }

    pub(super) fn snapshot_request(&mut self, params: &Value) -> Result<Value> {
        let snapshot = self.host_snapshot()?;
        let Some(previous) = params.get("if_changed_since") else {
            return Ok(snapshot);
        };
        conditional_snapshot(snapshot, previous)
    }

    pub(super) fn host_snapshot(&mut self) -> Result<Value> {
        let mut snapshot = self.db.snapshot()?;
        // AG-R3: the terminal tasks that look busy, as of this reply.
        let busy = self.busy.sessions(
            snapshot["sessions"]
                .as_array()
                .map_or(&[][..], Vec::as_slice),
            Instant::now(),
        );
        snapshot["busy"] = json!(busy);
        // PA5: tasks waiting for another to be merged; the draft each will
        // start from isn't offered as a draft to launch (PA5b's review: a
        // second task, or a removed draft breaking the waiter).
        let waiting = self.waiting_list()?;
        let held: HashSet<&str> = waiting
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|w| w["start"]["draft_id"].as_str())
            .collect();
        if let Some(drafts) = snapshot["drafts"].as_array_mut() {
            drafts.retain(|d| d["id"].as_str().is_none_or(|id| !held.contains(id)));
        }
        snapshot["waiting"] = waiting;
        // SK2b: the tasks whose workspace waits its turn for the
        // project's lock, behind other tasks' checkouts.
        // XP6: a copy waiting its turn names its task.
        let queued: Vec<&String> = self
            .runners
            .iter()
            .filter(|(id, r)| {
                r.preparing && r.waiting && !r.locked
                    // PL1: or its supervisor waits for the lock to launch.
                    || self.start_times.is_launch_waiting(id)
            })
            .map(|(id, _)| self.copies.task_of(id).unwrap_or(id))
            .collect();
        snapshot["queued"] = json!(queued);
        // PL1: what each starting task is doing (`checkout`, `copies`, `agent`).
        let (runners, copies) = (&self.runners, &self.copies);
        self.start_times
            .retain(|id| runners.contains_key(id) || copies.is_pending(id));
        snapshot["starting"] = self.start_times.starting();
        // PL3: tasks whose setup failed, waiting for Run Again or Start the Agent Anyway.
        snapshot["setup"] = self.start_times.setups();
        snapshot["login_environment_ready"] = json!(crate::login_env::ready());
        // PL22: commands Stop would also end, and what a Stop couldn't end.
        snapshot["commands"] = json!(self.stop_commands);
        snapshot["left_after_stop"] = json!(self.left_after_stop);
        // MG10: which tasks' agents messaged each other.
        snapshot["messages"] = crate::messages::listed(&self.db.0)?;
        // MG11: this computer's load, while it has more than it can do.
        snapshot["machine_load"] = self.machine_load.shown();
        // One stat per project per snapshot. This is on the computer owning
        // the path; the Mac must never test a remote path on its local disk.
        if let Some(projects) = snapshot["projects"].as_array_mut() {
            for project in projects {
                let present = project["path"]
                    .as_str()
                    .is_some_and(|p| Path::new(p).is_dir());
                project["folder_present"] = json!(present);
            }
        }
        Ok(snapshot)
    }
    pub(super) fn set_agent_identities(&self, params: &Value) -> Result<Value> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Params {
            agents: Vec<Agent>,
        }
        #[derive(Deserialize, Serialize)]
        #[serde(deny_unknown_fields)]
        struct Agent {
            #[serde(rename = "sessionID")]
            session: String,
            slot: u32,
            name: Option<String>,
        }
        let params: Params = serde_json::from_value(params.clone())?;
        let (mut sessions, mut slots) = (HashSet::new(), HashSet::new());
        for agent in &params.agents {
            if agent.session.is_empty()
                || agent.session.len() > 128
                || agent.session.chars().any(char::is_control)
                || !sessions.insert(&agent.session)
                || !(1..=1_000_000).contains(&agent.slot)
                || !slots.insert(agent.slot)
                || agent
                    .name
                    .as_ref()
                    .is_some_and(|name| name.len() > 160 || name.chars().any(char::is_control))
            {
                bail!("invalid or duplicate agent identity");
            }
        }
        let body = serde_json::to_vec(&json!({"schemaVersion":1,"agents":params.agents}))?;
        if body.len() > crate::agents::facts::NAMES_BYTES as usize {
            bail!("agent identities exceed 256 KiB");
        }
        let directory = File::open(&self.dir)?;
        crate::architecture::files::write_plain(&directory, "agent-identities-v1.json", &body)?;
        Ok(json!({"saved":true}))
    }
}

fn conditional_snapshot(mut snapshot: Value, previous: &Value) -> Result<Value> {
    if !previous.is_null() && !previous.is_string() {
        bail!("if_changed_since must be a string or null");
    }
    // Activity updates this map independently of the task and project inventory.
    let fields = snapshot
        .as_object_mut()
        .expect("host snapshots are objects");
    let touches = fields.remove("last_touches");
    let inventory_tag = format!("{:x}", Sha256::digest(serde_json::to_vec(fields)?));
    let touches_tag = Sha256::digest(serde_json::to_vec(&touches)?);
    let etag = format!("{inventory_tag}.{touches_tag:x}");
    if previous.as_str() == Some(etag.as_str()) {
        return Ok(json!({"unchanged": true}));
    }
    if previous
        .as_str()
        .and_then(|tag| tag.split_once('.'))
        .map(|(inventory, _)| inventory)
        == Some(inventory_tag.as_str())
    {
        return Ok(json!({"etag": etag, "last_touches": touches}));
    }
    if let Some(touches) = touches {
        fields.insert("last_touches".to_owned(), touches);
    }
    Ok(json!({"etag": etag, "snapshot": snapshot}))
}

#[cfg(test)]
mod snapshot_tests {
    use super::*;

    #[test]
    fn unchanged_snapshot_is_small_and_any_observed_fact_can_invalidate_it() {
        let first =
            json!({"sessions": [{"id": "fixture", "state": "running", "attention": false}]});
        let reply = conditional_snapshot(first.clone(), &Value::Null).unwrap();
        assert_eq!(reply["snapshot"], first);
        let etag = &reply["etag"];
        assert_eq!(
            conditional_snapshot(first, etag).unwrap(),
            json!({"unchanged": true})
        );
        let next = json!({"sessions": [{"id": "fixture", "state": "running", "attention": true}]});
        let reply = conditional_snapshot(next.clone(), etag).unwrap();
        assert_eq!(reply["snapshot"], next);
        assert_ne!(&reply["etag"], etag);
    }

    #[test]
    fn a_touch_only_update_replaces_the_map_and_keeps_the_inventory() {
        let mut snapshot = json!({"sessions": [], "last_touches": {"task": {"seq": 1}}});
        let first = conditional_snapshot(snapshot.clone(), &Value::Null).unwrap();
        assert_eq!(first["snapshot"], snapshot);
        snapshot["last_touches"] = json!({"other-task": {"seq": 2}});
        let next = conditional_snapshot(snapshot.clone(), &first["etag"]).unwrap();
        assert_eq!(next["last_touches"], snapshot["last_touches"]);
        assert!(next.get("snapshot").is_none());
        assert_eq!(
            conditional_snapshot(snapshot.clone(), &next["etag"]).unwrap(),
            json!({"unchanged": true})
        );
        snapshot["last_touches"] = json!({});
        let cleared = conditional_snapshot(snapshot, &next["etag"]).unwrap();
        assert_eq!(cleared["last_touches"], json!({}));
    }
}
