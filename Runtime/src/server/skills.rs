//! SK1: `agent.skills {project_id, provider}`: the skills an agent offers a new task
//! of the project (`crate::skills`), on `tools.check`'s lane.

use super::*;

impl Server {
    pub(super) fn agent_skills(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Params {
            project_id: String,
            provider: String,
        }
        let params: Params = serde_json::from_value(request.params.clone())?;
        let agent = crate::skills::Agent::named(&params.provider)
            .context("Skills are listed for Claude Code and Codex")?;
        self.db.require_visible_project(&params.project_id)?;
        let path: String = self.db.0.query_row(
            "SELECT path FROM projects WHERE id=?1",
            [&params.project_id],
            |r| r.get(0),
        )?;
        self.agent_lane(
            &request.id,
            "Noon is already listing skills; try again shortly",
            move || crate::skills::list(agent, std::path::Path::new(&path)),
        )
    }
}
