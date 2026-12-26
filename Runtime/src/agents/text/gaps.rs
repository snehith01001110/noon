//! MP4: how an answer says whose changes Noon doesn't know whole.

use super::and_more;
use crate::agents::facts::Gaps;

/// Tasks named in one such sentence; the rest are counted.
const NAMED: usize = 2;

/// "Noon doesn't have all changes of “A” yet, so WHAT." `None` when nothing is missing.
pub(super) fn gap(gaps: &Gaps, what: &str) -> Option<String> {
    if gaps.is_empty() {
        return None;
    }
    let names: Vec<String> = gaps
        .others
        .iter()
        .take(NAMED)
        .map(|t| t.name.clone())
        .collect();
    let others = and_more(&names, gaps.others.len());
    let whose = match (gaps.own, names.is_empty()) {
        (true, true) => "your task".into(),
        (true, false) => format!("your task, {others}"),
        _ => others,
    };
    Some(format!(
        "Noon doesn't have all changes of {whose} yet, so {what}."
    ))
}
