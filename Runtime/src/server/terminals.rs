//! T1: `terminal.*`, the user's own terminals (`crate::shells`), answered on
//! the control loop: each request only takes a terminal's buffered state, and
//! a waited `terminal.output` is held here and answered when its terminal
//! prints, ends or is closed, or when its wait runs out (as `session.output`'s,
//! SH7).

use super::{FilesRoot, Message, Request, Response, Server};
use crate::shells::{Place, Shells};
use anyhow::{bail, Result};
use base64::Engine;
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    path::PathBuf,
    sync::mpsc::SyncSender,
    time::{Duration, Instant},
};

/// The longest a poll waits, and how many wait at once (more are answered at once).
const WAIT_LIMIT: Duration = Duration::from_secs(5);
const WAITERS_LIMIT: usize = 64;

pub(super) struct Terminals {
    pub shells: Shells,
    waiters: Vec<Waiter>,
}

struct Waiter {
    request: String,
    peer: Option<crate::listen::Peer>,
    terminal: String,
    after: i64,
    until: Instant,
}

impl Terminals {
    pub fn new(tx: SyncSender<Message>) -> Self {
        Self {
            shells: Shells::new(move |id| {
                // After shutdown nobody reads: the terminal is closing anyway.
                let _ = tx.send(Message::Terminal(id.to_owned()));
            }),
            waiters: Vec::new(),
        }
    }
}

fn default_cols() -> u16 {
    80
}
fn default_rows() -> u16 {
    24
}

impl Server {
    /// A `terminal.*` request: answered now, or (a waited poll) held.
    pub(super) fn terminal(&mut self, request: &Request, peer: Option<crate::listen::Peer>) {
        match self.terminal_request(request, peer) {
            Ok(Some(result)) => self.reply(Response::new(request.id.clone(), Ok(result)).to(peer)),
            Ok(None) => {}
            Err(error) => self.reply(Response::new(request.id.clone(), Err(error)).to(peer)),
        }
    }

    fn terminal_request(
        &mut self,
        request: &Request,
        peer: Option<crate::listen::Peer>,
    ) -> Result<Option<Value>> {
        if request.version != crate::protocol::VERSION {
            bail!("unsupported protocol version");
        }
        let params = request.params.clone();
        match request.method.as_str() {
            "terminal.open" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Open {
                    id: String,
                    root: FilesRoot,
                    #[serde(default = "default_cols")]
                    cols: u16,
                    #[serde(default = "default_rows")]
                    rows: u16,
                }
                let p: Open = serde_json::from_value(params)?;
                let root = match &p.root {
                    FilesRoot::Session(id) => json!({ "session": id }),
                    FilesRoot::Project(id) => json!({ "project": id }),
                    FilesRoot::Computer => bail!(super::files::READ_ONLY_ROOT),
                };
                let folder = match self.ready_root(p.root)? {
                    crate::files::Root::Session { session, .. } => {
                        PathBuf::from(&session.workspace)
                    }
                    crate::files::Root::Project { path, .. } => path,
                };
                if !crate::shells::usable_folder(&folder) {
                    bail!("The folder no longer exists");
                }
                let place = Place { root, folder };
                Ok(Some(
                    self.terminals.shells.open(&p.id, place, p.cols, p.rows)?,
                ))
            }
            "terminal.output" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Output {
                    id: String,
                    #[serde(default)]
                    after: i64,
                    #[serde(default)]
                    wait_ms: Option<u64>,
                }
                let p: Output = serde_json::from_value(params)?;
                let page = self.terminals.shells.page(&p.id, p.after)?;
                let wait = p
                    .wait_ms
                    .map(Duration::from_millis)
                    .unwrap_or_default()
                    .min(WAIT_LIMIT);
                if wait.is_zero()
                    || self.terminals.shells.ready(&p.id, p.after)
                    || self.terminals.waiters.len() >= WAITERS_LIMIT
                {
                    return Ok(Some(page));
                }
                self.terminals.waiters.push(Waiter {
                    request: request.id.clone(),
                    peer,
                    terminal: p.id,
                    after: p.after,
                    until: Instant::now() + wait,
                });
                Ok(None)
            }
            "terminal.input" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Input {
                    id: String,
                    data: String,
                    instance: Option<i64>,
                }
                let p: Input = serde_json::from_value(params)?;
                self.terminals.shells.check_instance(&p.id, p.instance)?;
                let data = base64::engine::general_purpose::STANDARD.decode(p.data)?;
                self.terminals.shells.input(&p.id, data)?;
                Ok(Some(json!({ "queued": true })))
            }
            "terminal.resize" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Resize {
                    id: String,
                    cols: u16,
                    rows: u16,
                    instance: Option<i64>,
                }
                let p: Resize = serde_json::from_value(params)?;
                self.terminals.shells.check_instance(&p.id, p.instance)?;
                self.terminals.shells.resize(&p.id, p.cols, p.rows)?;
                Ok(Some(json!({ "resized": true })))
            }
            "terminal.close" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Close {
                    id: String,
                }
                let p: Close = serde_json::from_value(params)?;
                self.terminals.shells.close(&p.id)?;
                self.answer_terminal_waiters(|waiter| waiter.terminal == p.id);
                Ok(Some(json!({ "closed": true })))
            }
            "terminal.list" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct List {}
                let _: List = serde_json::from_value(params)?;
                Ok(Some(json!({
                    "terminals": self.terminals.shells.list(),
                    "running": self.terminals.shells.running(),
                    "limit": crate::shells::MAX_RUNNING,
                })))
            }
            _ => bail!("Unknown terminal method"),
        }
    }

    /// A terminal printed or ended: the polls waiting for it are answered.
    pub(super) fn terminal_changed(&mut self, id: &str) {
        self.terminals.shells.seen(id);
        let shells = &self.terminals.shells;
        let ready: std::collections::HashSet<String> = self
            .terminals
            .waiters
            .iter()
            .filter(|waiter| waiter.terminal == id && shells.ready(&waiter.terminal, waiter.after))
            .map(|waiter| waiter.request.clone())
            .collect();
        self.answer_terminal_waiters(|waiter| ready.contains(&waiter.request));
    }

    /// Each loop turn: the polls whose wait ran out are answered.
    pub(super) fn terminal_waits_due(&mut self) {
        if self.terminals.waiters.is_empty() {
            return;
        }
        let now = Instant::now();
        self.answer_terminal_waiters(|waiter| waiter.until <= now);
    }

    /// Answers (and forgets) the waiters `due` picks, in their order: the page
    /// as it is now, or the terminal's error once it is gone.
    fn answer_terminal_waiters(&mut self, mut due: impl FnMut(&Waiter) -> bool) {
        let (answered, waiting): (Vec<_>, Vec<_>) = std::mem::take(&mut self.terminals.waiters)
            .into_iter()
            .partition(|waiter| due(waiter));
        self.terminals.waiters = waiting;
        for waiter in answered {
            let page = self.terminals.shells.page(&waiter.terminal, waiter.after);
            self.reply(Response::new(waiter.request, page).to(waiter.peer));
        }
    }
}
