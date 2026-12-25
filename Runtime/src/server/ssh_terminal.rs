use super::Server;
use crate::{
    listen::{self, Clients, Peer},
    protocol::{Request, Response},
};
use anyhow::anyhow;
use serde_json::json;

impl Server {
    pub(super) fn ssh_terminal_request(
        &mut self,
        request: &Request,
        peer: Option<Peer>,
        clients: Option<&Clients>,
    ) -> bool {
        let (Some(peer), Some(clients)) = (peer, clients) else {
            return false;
        };
        let method = request.method.as_str();
        let control = listen::terminal_control(method);
        match peer {
            Peer::Terminal(epoch) => {
                if !clients.accepts_terminal_requests(epoch) {
                    return true;
                }
                if !listen::terminal_method(method) {
                    self.reply(
                        Response::new(
                            request.id.clone(),
                            Err(anyhow!("Method is unavailable on the terminal lane")),
                        )
                        .to(Some(peer)),
                    );
                } else if control && request.params["instance"].as_u64().is_none() {
                    self.reply(
                        Response::new(
                            request.id.clone(),
                            Err(anyhow!("A terminal control requires its process instance")),
                        )
                        .to(Some(peer)),
                    );
                } else if method == "session.output"
                    && request.params.get("output_stream").is_some()
                {
                    self.queue_output_pipeline(request, peer);
                } else {
                    self.terminal_io(request, peer);
                }
            }
            Peer::Primary(epoch) if method == "hello" => {
                let mut result = self.handle(request);
                if let (Ok(hello), Some(token)) = (&mut result, clients.terminal_token(epoch)) {
                    hello["terminal_lane_token"] = json!(token);
                    if let Some(capabilities) = hello["capabilities"].as_array_mut() {
                        capabilities.push(json!(listen::TERMINAL_LANE));
                    }
                }
                self.reply(Response::new(request.id.clone(), result).to(Some(peer)));
            }
            Peer::Primary(epoch) if control && request.params.get("instance").is_some() => {
                if clients.fence_terminal(epoch) {
                    self.terminal_io(request, peer);
                }
            }
            Peer::Primary(_) => return false,
        }
        true
    }

    fn terminal_io(&mut self, request: &Request, peer: Peer) {
        if request.method.starts_with("terminal.") {
            self.terminal(request, Some(peer));
        } else if !self.wait_for_output(request, Some(peer)) {
            let result = self.handle(request);
            self.reply(Response::new(request.id.clone(), result).to(Some(peer)));
        }
    }
}
