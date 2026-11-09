//! Task output: batched into the database (`OUTPUT_BATCH_DELAY`), and
//! (SH7, capability `output_wait_v1`) `session.output` replies that wait for
//! it. A terminal that polls with `wait_ms` gets its reply as soon as output
//! after its cursor is stored, so over a slow link a keystroke's echo costs
//! one round trip, not a round trip plus a poll interval. The wait is held
//! here, off every worker: the control loop answers it.

use super::{Request, Response, Server, OUTPUT_BATCH_DELAY};
use anyhow::Result;
use std::time::{Duration, Instant};

/// The longest a reply waits.
const WAIT_LIMIT: Duration = Duration::from_secs(5);
/// Waiting replies at once; more are answered at once.
const WAITERS_LIMIT: usize = 64;

pub(super) struct Waiter {
    request: Request,
    id: String,
    until: Instant,
}

impl Server {
    pub(super) fn flush_output(&mut self, id: &str) -> Result<()> {
        if let Some((bytes, _)) = self.pending_output.remove(id) {
            self.db.append_output(id, &bytes)?;
            self.output_last_stored
                .insert(id.to_string(), Instant::now());
            if !self.output_waiters.is_empty() {
                self.output_stored.insert(id.to_string());
            }
        }
        Ok(())
    }

    pub(super) fn flush_all_output(&mut self) -> Result<()> {
        let ids: Vec<_> = self.pending_output.keys().cloned().collect();
        for id in ids {
            self.flush_output(&id)?;
        }
        Ok(())
    }

    /// Stores output that has waited `OUTPUT_BATCH_DELAY`; returns how long
    /// until the next batch is due.
    pub(super) fn flush_due_output(&mut self) -> Result<Option<Duration>> {
        let due: Vec<_> = self
            .pending_output
            .iter()
            .filter(|(_, (_, since))| since.elapsed() >= OUTPUT_BATCH_DELAY)
            .map(|(id, _)| id.clone())
            .collect();
        for id in due {
            self.flush_output(&id)?;
        }
        Ok(self
            .pending_output
            .values()
            .map(|(_, since)| OUTPUT_BATCH_DELAY.saturating_sub(since.elapsed()))
            .min())
    }

    /// Whether a reply waits for this task's output and its last store was
    /// a batch ago or more: then new output is stored at once (an echo after
    /// a pause); a task streaming output keeps its 40 ms batch (review of SH7:
    /// a tight poll would otherwise commit every chunk on the control loop).
    pub(super) fn awaited(&self, id: &str) -> bool {
        self.output_waiters.iter().any(|waiter| waiter.id == id)
            && self
                .output_last_stored
                .get(id)
                .is_none_or(|at| at.elapsed() >= OUTPUT_BATCH_DELAY)
    }

    /// `session.output` with `wait_ms` while the task runs and has nothing
    /// after the cursor: held, and true. Otherwise false, and the caller
    /// answers it now (with the output, an error, or the ended task's page).
    pub(super) fn wait_for_output(&mut self, request: &Request) -> Result<bool> {
        let wait = request.params["wait_ms"].as_u64().unwrap_or(0);
        if request.method != "session.output" || wait == 0 {
            return Ok(false);
        }
        let Some(id) = request.params["id"].as_str() else {
            return Ok(false);
        };
        if self.output_waiters.len() >= WAITERS_LIMIT
            || self.runners.get(id).is_none_or(|runner| runner.preparing)
        {
            return Ok(false);
        }
        // Stored output only: pending bytes are stored by their batch (or at
        // once by `awaited`), which then answers this reply.
        let after = request.params["after"].as_i64().unwrap_or(0).max(0);
        let page = self.db.output(id, after)?;
        if page["chunks"]
            .as_array()
            .is_some_and(|chunks| !chunks.is_empty())
        {
            return Ok(false);
        }
        self.output_waiters.push(Waiter {
            request: request.clone(),
            id: id.to_string(),
            until: Instant::now() + Duration::from_millis(wait).min(WAIT_LIMIT),
        });
        Ok(true)
    }

    /// The waiting replies due now: output stored for their task, their
    /// task no longer running, or their wait over.
    pub(super) fn answer_output_waiters(&mut self) -> Vec<Response> {
        if self.output_waiters.is_empty() {
            self.output_stored.clear();
            return Vec::new();
        }
        let stored = std::mem::take(&mut self.output_stored);
        let now = Instant::now();
        let (due, waiting): (Vec<_>, Vec<_>) = std::mem::take(&mut self.output_waiters)
            .into_iter()
            .partition(|waiter| {
                now >= waiter.until
                    || stored.contains(&waiter.id)
                    || !self.runners.contains_key(&waiter.id)
            });
        self.output_waiters = waiting;
        due.into_iter()
            .map(|waiter| {
                let reply = self.handle(&waiter.request);
                Response::new(waiter.request.id, reply)
            })
            .collect()
    }
}
