//! The filesystem watcher API used by the workspace and graph watchers.

pub(crate) use notify::{
    event, recommended_watcher, Config, Event, EventKind, RecommendedWatcher, RecursiveMode,
    Result, Watcher,
};

#[cfg(test)]
pub(crate) use notify::Error;
