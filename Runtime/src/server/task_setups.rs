//! PL3: the control loop's side of a project's setup for new tasks
//! (`crate::task_setup`): `project.task_setup.get` and `.set`, and the steps a
//! new task's supervisor runs before its agent (`crate::setup_run`).
use super::*;

impl Server {
    /// `project.task_setup.get {id}`: the saved setup (or null) and suggestions
    /// read from the project's own folder (never run).
    pub(super) fn task_setup_get(&self, params: &Value) -> Result<Value> {
        let project = field(params, "id")?;
        self.db.require_visible_project(project)?;
        let identity = crate::repository_identity::load(&self.db.0, project)?;
        identity.validate()?;
        let saved = crate::task_setup::load(&self.db.0, project)?;
        Ok(json!({
            "setup": saved,
            "suggestions": crate::task_setup::suggestions(identity.root()),
        }))
    }

    /// `project.task_setup.set {id, bring, command}`: the user's choice, saved;
    /// an empty one removes it.
    pub(super) fn task_setup_set(&self, params: &Value) -> Result<Value> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Set {
            id: String,
            #[serde(default)]
            bring: Vec<String>,
            #[serde(default)]
            command: Option<String>,
        }
        let set: Set = serde_json::from_value(params.clone())?;
        self.db.require_visible_project(&set.id)?;
        let command = set.command.filter(|c| !c.trim().is_empty());
        let setup = crate::task_setup::Setup {
            bring: set.bring,
            command,
        };
        crate::task_setup::save(&self.db.0, &set.id, &setup)?;
        Ok(json!({"saved": true}))
    }

    /// The setup steps of a new task: its own project's, then each copy's
    /// project's, for the workspaces it has; none saved, none run.
    pub(super) fn setup_steps(&self, session: &Session) -> Result<Vec<crate::setup_run::Step>> {
        let mut steps = Vec::new();
        let mut add = |record: &Session| -> Result<()> {
            let Some(setup) = crate::task_setup::load(&self.db.0, &record.project_id)? else {
                return Ok(());
            };
            if setup.is_empty() {
                return Ok(());
            }
            let identity = crate::repository_identity::load(&self.db.0, &record.project_id)?;
            let name = self
                .db
                .0
                .query_row(
                    "SELECT name FROM projects WHERE id=?1",
                    [&record.project_id],
                    |r| r.get(0),
                )
                .unwrap_or_else(|_| "this project".to_owned());
            steps.push(crate::setup_run::Step {
                session_id: record.id.clone(),
                name,
                root: identity.root().to_string_lossy().into_owned(),
                workspace: record.workspace.clone(),
                bring: setup.bring,
                command: setup.command,
            });
            Ok(())
        };
        add(session)?;
        for copy in crate::copies::of(&self.db.0, &session.id)? {
            if copy.state != "failed" && !copy.archived {
                add(&copy)?;
            }
        }
        Ok(steps)
    }
}
