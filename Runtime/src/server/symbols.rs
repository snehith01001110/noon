//! KB4: `project.symbols.find` (definitions by name, from the project's
//! index) and `files.symbols` (those of text the app holds), on the inspection
//! lane.

use super::{Request, Server};
use crate::codegraph::find;
use anyhow::Result;
use serde::Deserialize;

impl Server {
    pub(super) fn inspect_symbols(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Text {
            path: String,
            content: String,
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Find {
            id: String,
            query: String,
            #[serde(default)]
            exact: bool,
            session: Option<String>,
            near: Option<String>,
            limit: Option<usize>,
        }
        let id = request.id.clone();
        if request.method == "files.symbols" {
            let p: Text = serde_json::from_value(request.params.clone())?;
            return self.queue_inspection(id, move || Ok(find::outline(&p.path, &p.content)));
        }
        let p: Find = serde_json::from_value(request.params.clone())?;
        self.known_project(&p.id)?;
        let known = self
            .db
            .sessions()?
            .into_iter()
            .filter(|s| s.project_id == p.id)
            .map(|s| s.id)
            .collect();
        let dir = crate::architecture::jobs::project_directory(self.architecture.data(), &p.id);
        let query = find::Query {
            text: p.query,
            exact: p.exact,
            session: p.session,
            near: p.near,
            limit: p.limit.unwrap_or(find::DEFAULT_LIMIT),
        };
        self.queue_inspection(id, move || find::find(&dir, &query, &known))
    }
}
