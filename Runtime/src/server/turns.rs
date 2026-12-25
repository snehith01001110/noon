//! TP0: a loop turn's message, for `runtime.health` (crate::health).
use super::Message;
use crate::health::{queued, Queued};
use crate::supervisor::Event;
use std::sync::mpsc::RecvTimeoutError;

/// Records how long the message waited in the loop's queue, and names its
/// turn for a slow-turn note: a request's method, or the kind of message.
/// None when the wait timed out.
pub(super) fn begin(received: &Result<Message, RecvTimeoutError>) -> Option<String> {
    let message = received.as_ref().ok()?;
    Some(match message {
        Message::Request(request, sent, _) => {
            queued(Queued::Request, *sent);
            request.method.clone()
        }
        Message::Session(_, _, event, sent) => {
            queued(Queued::Event, *sent);
            match event {
                Event::Output { .. } => "task output",
                _ => "task event",
            }
            .into()
        }
        Message::Invalid(..) => "invalid request".into(),
        Message::Workspace(..) | Message::WorkspaceLocked(_) | Message::WorkspaceWaiting(_) => {
            "workspace preparation".into()
        }
        Message::Lost(..) => "task supervisor lost".into(),
        Message::Inspection(..) => "inspection reply".into(),
        Message::Merged => "merge finished".into(),
        Message::Architecture(_) => "map job finished".into(),
        Message::Codegraph(_) => "code graph event".into(),
        Message::GitWrite(..) => "Git write finished".into(),
        Message::FileWrite(..) => "file save finished".into(),
        Message::OwnWrite(..) => "file save announced".into(),
        Message::Repository(..) => "repository operation".into(),
        Message::AutoFree(_) => "workspace look finished".into(),
        Message::Leftovers(_) => "project looked through".into(),
        Message::Discarded(_) => "removal finished".into(),
        Message::Landed(_) => "branch look finished".into(),
        Message::Upstream(..) => "upstream fetch finished".into(),
        Message::Terminal(_) => "terminal output".into(),
    })
}
