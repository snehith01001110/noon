//! The filesystem watcher API used by the workspace and map watchers.

pub(crate) use notify::{
    event, recommended_watcher, Event, EventKind, RecommendedWatcher, RecursiveMode, Result,
    Watcher,
};

#[cfg(test)]
pub(crate) use notify::Error;
