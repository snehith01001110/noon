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
    /// The file this task changed: one of them.
    pub mine: String,
    /// MG5: how many more files this task changed depend on it the same way.
    pub more: usize,
    /// `imports` (mine imports theirs) or `imported_by`.
    pub direction: &'static str,
    /// The import is only likely (the code graph's `likely` edges).
    pub likely: bool,
}

/// PA3: at most this many imports are looked at, and two dependencies told a prompt.
pub(super) const DEPENDS: usize = 64;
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

    /// The dependencies now, each with its `Known` key, in key order: one for each
    /// file another task changed, however many of this task's files import it (MG5).
    /// The first file named is one that imports it, a proved import before a likely
    /// one.
    pub(super) fn depends_now(&self) -> Result<Vec<(String, Depends)>> {
        let Some(store) = self.store() else {
            return Ok(Vec::new());
        };
        let others = self.live_others();
        let mut found =
            crate::codegraph::depends::depends(&store, &self.session, &others, DEPENDS)?;
        found.sort_by(|a, b| {
            let order =
                |d: &crate::codegraph::depends::Depends| (d.direction != "imports", d.likely);
            (&a.other, &a.theirs, order(a), &a.mine).cmp(&(&b.other, &b.theirs, order(b), &b.mine))
        });
        let mut out: Vec<(String, Depends)> = Vec::new();
        for d in found {
            let theirs = String::from_utf8_lossy(&d.theirs).into_owned();
            let key = format!("{}|{theirs}", d.other);
            match out.last_mut() {
                Some((last, first)) if *last == key => {
                    first.more += usize::from(first.direction == d.direction);
                }
                _ => out.push((
                    key.clone(),
                    Depends {
                        key,
                        with: self.task_ref_of(&d.other),
                        theirs,
                        mine: String::from_utf8_lossy(&d.mine).into_owned(),
                        more: 0,
                        direction: d.direction,
                        likely: d.likely,
                    },
                )),
            }
        }
        Ok(out)
    }
}
