//! AT1: `attachment.put`, and what a start, a cancelled wait and the runtime's own
//! start do with a new task's files (`crate::attachments`).
use super::*;
use crate::attachments::{self, Attachment, Owner};

/// A task's uploads among the running saves: one piece at a time for a task, and
/// a shutdown waits for it, as for a save.
fn key(task: &str) -> String {
    format!("attachment:{task}")
}

impl Server {
    /// Whether the request was `attachment.put`: answered here, or by its worker
    /// (`Message::FileWrite`). Nothing on disk is touched on the control loop.
    pub(super) fn attachment(&mut self, request: &Request) -> bool {
        if request.method != "attachment.put" {
            return false;
        }
        match self.attachment_put(request) {
            Ok(None) => {}
            result => self.reply(Response::new(
                request.id.clone(),
                result.map(|reply| reply.unwrap_or_default()),
            )),
        }
        true
    }

    fn attachment_put(&mut self, request: &Request) -> Result<Option<Value>> {
        if request.version != protocol::VERSION {
            bail!("unsupported protocol version");
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Put {
            task: String,
            file: String,
            name: String,
            kind: attachments::Kind,
            size: u64,
            sha256: String,
            offset: u64,
            data: String,
        }
        let p = Put::deserialize(&request.params)?;
        let task = crate::ids::Uuid::parse_str(&p.task)?.to_string();
        let attachment = Attachment {
            file: p.file,
            name: p.name,
            kind: p.kind,
            size: p.size,
            sha256: p.sha256,
        };
        if self.db.has_session(&task)? {
            // The start's reply was lost and the client sends again: it has them.
            if self.db.session(&task)?.attachments.contains(&attachment) {
                return Ok(Some(json!({"received": attachment.size, "done": true})));
            }
            bail!("This task has already started; files can't be added to it");
        }
        if p.data.len() > attachments::PIECE_LIMIT.div_ceil(3) * 4 {
            bail!("a piece of an attachment is at most 1 MiB");
        }
        let key = key(&task);
        if self.file_writes.contains_key(&key) {
            return Err(protocol::Busy(
                "A piece of this task's attachments is still being written",
            )
            .into());
        }
        if self.file_writes.len() >= FILE_WRITES {
            return Err(protocol::Busy("Too many files are being saved; try again shortly").into());
        }
        let (tx, data, reply_id, done) = (
            self.tx.clone(),
            self.dir.clone(),
            request.id.clone(),
            key.clone(),
        );
        let (offset, encoded) = (p.offset, p.data);
        let thread = std::thread::Builder::new()
            .name("atlas-attachment".into())
            .spawn(move || {
                let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    let bytes = base64::engine::general_purpose::STANDARD
                        .decode(encoded.as_bytes())
                        .context("data must be standard base64")?;
                    let received = attachments::put(&data, &task, &attachment, offset, &bytes)?;
                    Ok(serde_json::to_value(received)?)
                }))
                .unwrap_or_else(|_| Err(anyhow::anyhow!("Saving ended unexpectedly")));
                let _ = tx.send(Message::FileWrite(done, Response::new(reply_id, result)));
            })?;
        self.file_writes.insert(
            key,
            FileWrite {
                cancel: Default::default(),
                thread,
                project: String::new(),
                session: None,
            },
        );
        Ok(None)
    }

    /// Before a start is saved, or made to wait: its files are all here.
    pub(super) fn attachments_arrived(&self, task: &str, list: &[Attachment]) -> Result<()> {
        if !list.is_empty() && self.file_writes.contains_key(&key(task)) {
            bail!("{}", attachments::NOT_ARRIVED);
        }
        attachments::arrived(&self.dir, task, list)
    }

    /// A saved task gets its files.
    pub(super) fn deliver_attachments(&self, session: &Session) -> Result<()> {
        crate::workspace_discard::step("attachments_adopt");
        attachments::adopt(&self.dir, &session.id, &session.attachments)
            .context("Couldn't give the task its attachments")
    }

    /// A waiting task was cancelled: its files go, unless it became a task.
    pub(super) fn forget_attachments(&mut self, task: &str) -> Result<()> {
        let Ok(task) = crate::ids::Uuid::parse_str(task).map(|id| id.to_string()) else {
            return Ok(());
        };
        if !self.db.has_session(&task)? {
            attachments::remove_uploads(&self.dir, &task)?;
            self.discards.look_again();
        }
        Ok(())
    }

    /// At startup, before the waiting tasks start.
    pub(super) fn sweep_attachments(&self) -> Result<()> {
        let waiting: std::collections::HashSet<String> = self
            .after_records()?
            .into_iter()
            .map(|(id, _)| id)
            .collect();
        attachments::sweep(&self.dir, std::time::SystemTime::now(), |task| {
            match self.db.session(task) {
                Ok(session) => {
                    let gone = crate::workspace_cleanup_journal::fully_removed(&self.db.0, task);
                    if session.archived || session.attachments.is_empty() || gone.unwrap_or(false) {
                        Owner::Gone
                    } else {
                        Owner::Task(session.attachments)
                    }
                }
                Err(_) if waiting.contains(task) => Owner::Waiting,
                // A record that can't be read isn't a task that never started.
                Err(_) if self.db.has_session(task).unwrap_or(true) => Owner::Waiting,
                Err(_) => Owner::Nobody,
            }
        });
        Ok(())
    }
}
