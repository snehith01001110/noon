//! MP4: how an answer says whose changes Noon doesn't know whole.

use super::and_more;
use crate::agents::facts::Gaps;

/// Tasks named in one such sentence; the rest are counted.
const NAMED: usize = 2;

/// "Noon doesn't have all changes of “A” yet, so WHAT." `None` when nothing is missing.
/// `own`: this task's are told too; only where it matters, since an agent knows its own.
pub(super) fn gap(gaps: &Gaps, own: bool, what: &str) -> Option<String> {
    let own = own && gaps.own;
    if !own && gaps.others.is_empty() {
        return None;
    }
    let names: Vec<String> = gaps
        .others
        .iter()
        .take(NAMED)
        .map(|t| t.name.clone())
        .collect();
    let others = and_more(&names, gaps.others.len());
    let whose = match (own, names.is_empty()) {
        (true, true) => "your own task".into(),
        (true, false) => format!("your own task and {others}"),
        _ => others,
    };
    Some(format!(
        "Noon doesn't have all changes of {whose} yet, so {what}."
    ))
}
