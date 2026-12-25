//! ST5: up to two output reads in flight, with one cursor on the terminal lane.
use super::Server;
use crate::{
    listen::{Clients, Peer},
    protocol::{self, Request, Response},
};
use anyhow::{bail, Result};
use serde_json::Value;
use std::{
    collections::{HashMap, VecDeque},
    time::{Duration, Instant},
};

const MAX_STREAMS: usize = 32;
const IDLE_LIMIT: Duration = Duration::from_secs(30);

struct Poll {
    request: String,
    wait: Duration,
    deadline: Option<Instant>,
    limit: usize,
}

struct Stream {
    name: String,
    after: i64,
    pending: VecDeque<Poll>,
    received: Instant,
    check: bool,
}

impl Stream {
    fn advance(&mut self, page: &Value) {
        if let Some(last) = page["chunks"].as_array().and_then(|chunks| chunks.last()) {
            self.after = self.after.max(last["seq"].as_i64().unwrap_or(self.after));
        } else if page["truncated"].as_bool() == Some(true) {
            if let Some(first) = page["first_available"].as_i64() {
                self.after = self.after.max(first.saturating_sub(1));
            }
        }
    }

    fn ready(&self, now: Instant, changed: bool, running: bool) -> bool {
        self.pending.front().is_some_and(|poll| {
            self.check
                || changed
                || !running
                || poll.deadline.is_none_or(|deadline| now >= deadline)
        })
    }

    fn answer_next(
        &mut self,
        now: Instant,
        running: bool,
        read: impl FnOnce(i64, usize) -> Result<Value>,
    ) -> Option<(String, Result<Value>)> {
        let poll = self.pending.front_mut()?;
        // The second hold begins when the first replies. Quiet terminals
        // always have another poll waiting while an empty reply crosses SSH.
        let deadline = *poll.deadline.get_or_insert(now + poll.wait);
        let reply = read(self.after, poll.limit);
        if let Ok(page) = &reply {
            let empty = page["chunks"].as_array().is_none_or(Vec::is_empty);
            let truncated = page["truncated"].as_bool() == Some(true);
            if empty && !truncated && running && now < deadline {
                return None;
            }
            self.advance(page);
        }
        self.pending.pop_front().map(|poll| (poll.request, reply))
    }
}

#[derive(Default)]
pub(super) struct OutputPipelines {
    peer: Option<Peer>,
    streams: HashMap<String, Stream>,
}

impl OutputPipelines {
    pub(super) fn awaiting(&self, id: &str) -> bool {
        self.streams
            .get(id)
            .is_some_and(|stream| !stream.pending.is_empty())
    }

    fn queue(&mut self, request: &Request, peer: Peer, now: Instant) -> Result<Vec<Response>> {
        if request.version != protocol::VERSION
            || !request.params["tail_bytes"].is_null()
            || !request.params["before"].is_null()
        {
            bail!("An output stream requires a normal output poll");
        }
        protocol::nonempty(&request.id, "request id", 128)?;
        let id = super::field(&request.params, "id")?;
        let name = super::field(&request.params, "output_stream")?;
        protocol::nonempty(name, "output stream", 128)?;
        let wait = request.params["wait_ms"].as_u64().unwrap_or(0).min(5000);
        if self.peer != Some(peer) {
            self.streams.clear();
            self.peer = Some(peer);
        }
        let mut replaced = Vec::new();
        if let Some(after) = request.params["after"].as_i64() {
            if self.streams.len() >= MAX_STREAMS && !self.streams.contains_key(id) {
                bail!(protocol::Busy("Too many terminal output streams"));
            }
            let stream = Stream {
                name: name.to_owned(),
                after: after.max(0),
                pending: VecDeque::new(),
                received: now,
                check: true,
            };
            if let Some(previous) = self.streams.insert(id.to_owned(), stream) {
                replaced.extend(previous.pending.into_iter().map(|poll| {
                    Response::new(
                        poll.request,
                        Err(protocol::Busy("Terminal output stream was replaced").into()),
                    )
                    .to(Some(peer))
                }));
            }
        } else if request.params["after"].as_str() != Some("next") {
            bail!("An output stream requires a cursor or next");
        }
        let Some(stream) = self
            .streams
            .get_mut(id)
            .filter(|stream| stream.name == name)
        else {
            bail!(protocol::Busy("Terminal output stream expired"));
        };
        if stream.pending.len() == 2 {
            bail!(protocol::Busy(
                "Two terminal output polls are already waiting"
            ));
        }
        stream.pending.push_back(Poll {
            request: request.id.clone(),
            wait: Duration::from_millis(wait),
            deadline: None,
            limit: super::output::output_page_limit(&request.params),
        });
        stream.received = now;
        stream.check = true;
        Ok(replaced)
    }
}

impl Server {
    pub(super) fn queue_output_pipeline(&mut self, request: &Request, peer: Peer) {
        let queued = (|| {
            let id = super::field(&request.params, "id")?;
            if request.params["after"].is_i64() {
                self.refuse_copy(id)?;
            }
            self.output_pipelines.queue(request, peer, Instant::now())
        })();
        match queued {
            Ok(replaced) => replaced
                .into_iter()
                .for_each(|response| self.reply(response)),
            Err(error) => self.reply(Response::new(request.id.clone(), Err(error)).to(Some(peer))),
        }
    }

    pub(super) fn deliver_output_pipelines(&mut self, clients: &Clients) {
        let Some(peer) = self.output_pipelines.peer else {
            return;
        };
        if !clients.current(peer) {
            self.output_pipelines = OutputPipelines::default();
            return;
        }
        let now = Instant::now();
        let mut streams = std::mem::take(&mut self.output_pipelines.streams);
        streams.retain(|id, stream| {
            let running = self.runners.get(id).is_some_and(|runner| !runner.preparing);
            if stream.ready(now, self.output_stored.contains(id), running) {
                stream.check = false;
                while let Some((request, reply)) =
                    stream.answer_next(now, running, |after, limit| {
                        self.pipelined_output_page(id, after, limit)
                    })
                {
                    self.reply(Response::new(request, reply).to(Some(peer)));
                }
            }
            !stream.pending.is_empty() || now.duration_since(stream.received) < IDLE_LIMIT
        });
        self.output_pipelines.streams = streams;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn request(id: &str, name: &str, after: Value) -> Request {
        Request {
            version: protocol::VERSION,
            id: id.to_owned(),
            method: "session.output".to_owned(),
            params: json!({"id": "task", "output_stream": name, "after": after, "wait_ms": 2000}),
        }
    }

    #[test]
    fn each_waiter_starts_at_the_previous_reply_even_when_history_was_trimmed() {
        let start = Instant::now();
        let mut pipelines = OutputPipelines::default();
        let peer = Peer::Terminal(1);
        let mut first = request("first", "one", json!(2));
        first.params["page_bytes"] = json!(12 * 1024);
        pipelines.queue(&first, peer, start).unwrap();
        pipelines
            .queue(&request("next", "one", json!("next")), peer, start)
            .unwrap();
        assert!(pipelines
            .queue(&request("overflow", "one", json!("next")), peer, start)
            .is_err());
        let stream = pipelines.streams.get_mut("task").unwrap();
        let (first, result) = stream.answer_next(start, true, |after, limit| {
            assert_eq!(after, 2);
            assert_eq!(limit, 12 * 1024);
            Ok(json!({"truncated": true, "first_available": 8, "chunks": [{"seq": 8}, {"seq": 9}]}))
        }).unwrap();
        assert_eq!(first, "first");
        assert_eq!(result.unwrap()["first_available"], 8);
        assert!(
            stream
                .answer_next(start, true, |after, _| {
                    assert_eq!(after, 9);
                    Ok(json!({"chunks": []}))
                })
                .is_none(),
            "the second poll must stay held if the first drained all output"
        );
        let (next, result) = stream
            .answer_next(start, true, |after, limit| {
                assert_eq!(after, 9);
                assert_eq!(limit, crate::output_ring::PAGE_BYTES);
                Ok(json!({"chunks": [{"seq": 10}]}))
            })
            .unwrap();
        assert_eq!(next, "next");
        assert_eq!(result.unwrap()["chunks"][0]["seq"], 10);
    }

    #[test]
    fn a_replacement_or_new_peer_must_anchor_again() {
        let start = Instant::now();
        let mut pipelines = OutputPipelines::default();
        let peer = Peer::Terminal(1);
        pipelines
            .queue(&request("old", "one", json!(30)), peer, start)
            .unwrap();
        let replaced = pipelines
            .queue(&request("new", "two", json!(18)), peer, start)
            .unwrap();
        assert_eq!(replaced[0].id, "old");
        assert!(pipelines
            .queue(&request("retired", "one", json!("next")), peer, start)
            .is_err());
        let reconnected = Peer::Terminal(2);
        assert!(pipelines
            .queue(
                &request("unanchored", "two", json!("next")),
                reconnected,
                start
            )
            .is_err());
        assert!(!pipelines.awaiting("task"));
        pipelines
            .queue(&request("resume", "three", json!(19)), reconnected, start)
            .unwrap();
        assert_eq!(pipelines.streams["task"].after, 19);
    }

    #[test]
    fn quiet_polls_expire_one_at_a_time() {
        let start = Instant::now();
        let mut pipelines = OutputPipelines::default();
        let peer = Peer::Terminal(1);
        pipelines
            .queue(&request("first", "one", json!(1)), peer, start)
            .unwrap();
        pipelines
            .queue(&request("next", "one", json!("next")), peer, start)
            .unwrap();
        let stream = pipelines.streams.get_mut("task").unwrap();
        let empty = |_, _| Ok(json!({"chunks": []}));
        assert!(stream.answer_next(start, true, empty).is_none());
        let rollover = start + Duration::from_secs(2);
        assert_eq!(
            stream.answer_next(rollover, true, empty).unwrap().0,
            "first"
        );
        assert!(stream.answer_next(rollover, true, empty).is_none());
        let echo = stream
            .answer_next(rollover + Duration::from_millis(20), true, |after, _| {
                assert_eq!(after, 1);
                Ok(json!({"chunks": [{"seq": 2}]}))
            })
            .unwrap();
        assert_eq!(echo.0, "next");
    }
}
