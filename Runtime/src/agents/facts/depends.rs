//! PA3: the dependencies between this task's changes and the other live
//! tasks', from the code graph (`codegraph::depends`), keyed for `Known`.

use super::{Facts, TaskRef};
use anyhow::Result;
use serde::Serialize;

/// PA3: a dependency between this task's changes and another task's, newly
/// true since the agent was last told.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Depends {
    /// Its key in `Known::depends`.
    #[serde(skip)]
    pub key: String,
    pub with: TaskRef,
    /// The file the other task changed.
    pub theirs: String,
    /// The file this task changed.
    pub mine: String,
    /// `imports` (mine imports theirs) or `imported_by`.
    pub direction: &'static str,
    /// The import is only likely (the code graph's `likely` edges).
    pub likely: bool,
}

/// PA3: at most this many dependencies are looked at, and two told a prompt.
pub(super) const DEPENDS: usize = 16;
pub const NEWLY_DEPENDS: usize = 2;

impl Facts {
    /// The dependencies `told` doesn't hold, at most `NEWLY_DEPENDS`.
    pub(super) fn newly_depends(&self, told: &super::Known) -> Result<Vec<Depends>> {
        Ok(self
            .depends_now()?
            .into_iter()
            .filter(|(key, _)| !told.depends.contains(key))
            .map(|(_, d)| d)
            .take(NEWLY_DEPENDS)
            .collect())
    }

    /// The dependencies now, each with its `Known` key, in key order.
    pub(super) fn depends_now(&self) -> Result<Vec<(String, Depends)>> {
        let Some(store) = self.store() else {
            return Ok(Vec::new());
        };
        let others = self.live_others();
        Ok(
            crate::codegraph::depends::depends(&store, &self.session, &others, DEPENDS)?
                .into_iter()
                .map(|d| {
                    let theirs = String::from_utf8_lossy(&d.theirs).into_owned();
                    let mine = String::from_utf8_lossy(&d.mine).into_owned();
                    let key = format!("{}|{theirs}|{mine}|{}", d.other, d.direction);
                    let depends = Depends {
                        key: key.clone(),
                        with: self.task_ref_of(&d.other),
                        theirs,
                        mine,
                        direction: d.direction,
                        likely: d.likely,
                    };
                    (key, depends)
                })
                .collect(),
        )
    }
}
