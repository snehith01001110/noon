//! What the control loop looks at every turn beside its messages, each on its own clock;
//! a failure is logged and the loop goes on.

use super::Server;
use std::time::Instant;

impl Server {
    pub(super) fn ticks(&mut self) {
        if let Err(error) = self.discard_tick() {
            diag!("finishing removed tasks failed: {error:#}");
        }
        if let Err(error) = self.auto_free_tick() {
            diag!("looking at finished workspaces failed: {error:#}");
        }
        if let Err(error) = self.landed_tick() {
            diag!("looking at the projects' branches failed: {error:#}");
        }
        if let Err(error) = self.upstream_tick() {
            diag!("looking for upstreams to fetch failed: {error:#}");
        }
        let running = !self.runners.is_empty();
        let read = crate::machine_load::Load::read;
        self.machine_load.tick(running, Instant::now(), read);
    }
}
