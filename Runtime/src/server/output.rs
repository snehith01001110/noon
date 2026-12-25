//! Task output: batched into the database (`OUTPUT_BATCH_DELAY`), and
//! (SH7, capability `output_wait_v1`) `session.output` replies that wait for
//! it. A terminal that polls with `wait_ms` gets its reply as soon as output
//! after its cursor is stored, so over a slow link a keystroke's echo costs
//! one round trip, not a round trip plus a poll interval. The wait is held
//! here, off every worker: the control loop answers it.

use super::{Request, Response, Server};
use anyhow::Result;
use serde_json::Value;
use std::sync::mpsc::{SyncSender, TrySendError};
use std::time::{Duration, Instant};

/// Batch a busy agent's small redraws so several agents can stream while
/// the control loop still handles typing promptly.
pub(super) const OUTPUT_BATCH_DELAY: Duration = Duration::from_millis(40);
pub(super) const OUTPUT_BATCH_BYTES: usize = 64 * 1024;

/// The longest a reply waits.
const WAIT_LIMIT: Duration = Duration::from_secs(5);
/// Waiting replies at once; more are answered at once.
const WAITERS_LIMIT: usize = 64;
/// Replies held for a client that reads slowly. The app has at most about a
/// hundred requests out (32 bounded, 48 held polls, two inputs per terminal);
/// past this many unread replies (each at most one output page, ~350 KB) it
/// isn't reading.
const OUTBOX_LIMIT: usize = 256;

pub(super) fn output_page_limit(params: &Value) -> usize {
    let maximum = crate::output_ring::PAGE_BYTES as u64;
    params["page_bytes"]
        .as_u64()
        .unwrap_or(maximum)
        .clamp(1, maximum) as usize
}

pub(super) struct Waiter {
    request: Request,
    id: String,
    until: Instant,
    peer: Option<crate::listen::Peer>,
}

impl Server {
    pub(super) fn flush_output(&mut self, id: &str) -> Result<()> {
        if let Some((bytes, _)) = self.pending_output.remove(id) {
            self.rings.seal_live(&self.db.0, id, bytes)?;
            self.output_last_stored
                .insert(id.to_string(), Instant::now());
            if !self.output_waiters.is_empty() || self.output_pipelines.awaiting(id) {
                self.output_stored.insert(id.to_string());
            }
        }
        Ok(())
    }

    /// A page of a task's output: from its ring while it has one (TP1), else
    /// from the database.
    pub(super) fn output_page(&self, id: &str, after: i64) -> Result<Value> {
        match self.rings.page(id, after) {
            Some(page) => Ok(page),
            None => self.db.output(id, after),
        }
    }

    pub(super) fn output_request(&self, id: &str, params: &Value) -> Result<Value> {
        if let Some(bytes) = params["tail_bytes"].as_u64() {
            let bytes = bytes.clamp(1, crate::output_ring::MAX_TAIL_BYTES as u64) as usize;
            let page = match self.rings.tail(id, bytes) {
                Some(page) => page,
                None => self.db.output_tail(id, bytes)?,
            };
            return if params["compact_tail"].as_bool() == Some(true) {
                crate::output_ring::compact_tail(page, bytes)
            } else {
                Ok(page)
            };
        }
        let after = params["after"].as_i64().unwrap_or(0).max(0);
        let limit = output_page_limit(params);
        if let Some(before) = params["before"].as_i64() {
            if let Some(page) = self.rings.page_before(id, after, before, limit) {
                return Ok(page);
            }
            return self.db.output_before(id, after, Some(before), limit);
        }
        if let Some(bytes) = params["preview_if_behind"].as_u64() {
            let bytes = bytes.clamp(1, crate::output_ring::MAX_TAIL_BYTES as u64) as usize;
            if let Some(preview) = self.rings.catch_up_preview(id, after, bytes)? {
                return Ok(preview);
            }
        }
        self.output_page_with_limit(id, after, limit)
    }

    fn output_page_with_limit(&self, id: &str, after: i64, limit: usize) -> Result<Value> {
        if limit == crate::output_ring::PAGE_BYTES {
            return self.output_page(id, after);
        }
        match self.rings.limited_page(id, after, limit) {
            Some(page) => Ok(page),
            None => self.db.output_before(id, after, None, limit),
        }
    }

    /// TP1: stores every task's new output in one relaxed transaction, when
    /// due or `now`. A failure is logged and the chunks stay in memory for the
    /// next try: storing never ends the runtime.
    pub(super) fn store_output(&mut self, now: bool) {
        // TP3: the work records waiting for their batch.
        if now || self.journal_due() {
            self.write_journal();
        }
        if !now && !self.rings.due() {
            if let Err(error) = crate::durability::sync_if_due(&self.db.0) {
                diag!("syncing relaxed writes failed (tried again): {error:#}");
            }
            return;
        }
        let runners = &self.runners;
        if let Err(error) = self.rings.store(&self.db.0, |id| runners.contains_key(id)) {
            diag!("storing terminal output failed (kept in memory, tried again): {error:#}");
        }
        // A power cut loses at most about the last five seconds of what
        // relaxed commits wrote, however quiet the tasks are since.
        if let Err(error) = crate::durability::sync_if_due(&self.db.0) {
            diag!("syncing relaxed writes failed (tried again): {error:#}");
        }
    }

    pub(super) fn flush_all_output(&mut self) -> Result<()> {
        // TP3: a request that changes or removes tasks sees the journal whole.
        self.write_journal();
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
        (self.output_waiters.iter().any(|waiter| waiter.id == id)
            || self.output_pipelines.awaiting(id))
            && self
                .output_last_stored
                .get(id)
                .is_none_or(|at| at.elapsed() >= OUTPUT_BATCH_DELAY)
    }

    /// `session.output` with `wait_ms` while the task runs and has nothing
    /// after the cursor: held, and true. Otherwise false, and the caller
    /// answers it now (with the output, an error, or the ended task's page).
    pub(super) fn wait_for_output(
        &mut self,
        request: &Request,
        peer: Option<crate::listen::Peer>,
    ) -> bool {
        let wait = request.params["wait_ms"].as_u64().unwrap_or(0);
        // One of another version is refused now, not when its wait ends.
        if request.method != "session.output"
            || wait == 0
            || request.version != crate::protocol::VERSION
            || !request.params["tail_bytes"].is_null()
            || !request.params["before"].is_null()
        {
            return false;
        }
        let Some(id) = request.params["id"].as_str() else {
            return false;
        };
        if self.output_waiters.len() >= WAITERS_LIMIT
            || self.runners.get(id).is_none_or(|runner| runner.preparing)
        {
            return false;
        }
        // Stored output only: pending bytes are stored by their batch (or at
        // once by `awaited`), which then answers this reply.
        let after = request.params["after"].as_i64().unwrap_or(0).max(0);
        let page = match self.output_page_with_limit(id, after, output_page_limit(&request.params))
        {
            Ok(page) => page,
            Err(error) => {
                diag!("reading {id}'s output for a waiting reply failed: {error:#}");
                return false;
            }
        };
        if page["chunks"]
            .as_array()
            .is_some_and(|chunks| !chunks.is_empty())
        {
            return false;
        }
        self.output_waiters.push(Waiter {
            request: request.clone(),
            id: id.to_string(),
            until: Instant::now() + Duration::from_millis(wait).min(WAIT_LIMIT),
            peer,
        });
        true
    }

    /// TP3: the loop's connection without an fsync at commit until the guard
    /// drops: for records of a task's work and its agent's state, which a
    /// power cut may lose (about five seconds of them); lifecycle records
    /// never take it.
    pub(super) fn relaxed(&self) -> rusqlite::Result<crate::durability::Relaxed<'_>> {
        crate::durability::Relaxed::new(&self.db.0)
    }

    /// TP1: a reply, sent at the end of this turn (`deliver_replies`).
    pub(super) fn reply(&mut self, response: Response) {
        if matches!(response.peer, Some(crate::listen::Peer::Terminal(_))) {
            self.terminal_outbox.push_back(response);
        } else {
            self.outbox.push_back(response);
        }
    }

    /// TP1: sends this turn's replies and answered waits, and those held
    /// before, as far as the reply channel has room; the rest wait for the
    /// next turn, so a client that reads slowly never ends the runtime (the
    /// stdio channel holds 16). One that reads nothing for `OUTBOX_LIMIT`
    /// replies is gone, as before.
    pub(super) fn deliver_replies(
        &mut self,
        responses: &SyncSender<Response>,
        terminals: Option<&SyncSender<Response>>,
        clients: Option<&crate::listen::Clients>,
    ) -> Result<()> {
        if let Some(clients) = clients {
            self.deliver_output_pipelines(clients);
        }
        for response in self.answer_output_waiters() {
            self.reply(response);
        }
        if let (Some(terminals), Some(clients)) = (terminals, clients) {
            self.terminal_outbox
                .retain(|reply| reply.peer.is_some_and(|peer| clients.current(peer)));
            if Self::send_outbox(&mut self.terminal_outbox, terminals).is_err() {
                clients.drop_terminal();
                self.terminal_outbox.clear();
            }
        }
        Self::send_outbox(&mut self.outbox, responses)
    }

    fn send_outbox(
        outbox: &mut std::collections::VecDeque<Response>,
        responses: &SyncSender<Response>,
    ) -> Result<()> {
        while let Some(response) = outbox.pop_front() {
            match responses.try_send(response) {
                Ok(()) => {}
                Err(TrySendError::Full(response)) => {
                    outbox.push_front(response);
                    break;
                }
                Err(TrySendError::Disconnected(_)) => {
                    anyhow::bail!("client is not consuming responses")
                }
            }
        }
        if outbox.len() > OUTBOX_LIMIT {
            anyhow::bail!("client is not consuming responses");
        }
        Ok(())
    }

    /// At exit: the held replies, while the client takes them, for up to `limit`.
    pub(super) fn drain_replies(&mut self, responses: &SyncSender<Response>, limit: Duration) {
        let deadline = Instant::now() + limit;
        while let Some(response) = self.outbox.pop_front() {
            match responses.try_send(response) {
                Ok(()) => {}
                Err(TrySendError::Full(response)) if Instant::now() < deadline => {
                    self.outbox.push_front(response);
                    std::thread::sleep(Duration::from_millis(5));
                }
                Err(_) => return,
            }
        }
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
                Response::new(waiter.request.id, reply).to(waiter.peer)
            })
            .collect()
    }
}
