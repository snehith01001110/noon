//! The model and effort a task's agent works with, followed after a change in its
//! own terminal (`/model`, `/effort`), so the task box offers the same next time.
//!
//! What each agent says, measured on Claude Code 2.1.329 and Codex 0.169.0:
//! - Claude Code's hooks carry the effort (`effort.level`, on tool and Stop
//!   payloads) but no model after `/model`; `/model` saves the choice as the
//!   default for new sessions (`model` in its user `settings.json`).
//! - Codex's hooks carry the model on every payload but no effort; its `/model`
//!   picker saves model and effort (`model_reasoning_effort` in `config.toml`).
//!
//! So a hook reports a `live` value from its payload and a `saved` one from the
//! agent's own settings file, each a `Choice` packet (`kind` in its `tool`, the value
//! in its `text`). The supervisor's `Tracker` keeps the first value of each kind (or
//! the one the task was launched with) and reports only a later change.
use atlas_syntax::toml_io;
use std::collections::BTreeMap;
use std::path::PathBuf;

/// A packet's kinds: the payload's own values and the settings file's.
pub const KINDS: [&str; 4] = ["model", "effort", "saved_model", "saved_effort"];

/// A model name or effort level as agents write them ("opus", "gpt-5.5",
/// "claude-opus-5-5[1m]", "xhigh"); anything else is dropped.
pub fn valid_value(value: &str) -> bool {
    (1..=64).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-:/[]".contains(&b))
}

fn home() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .filter(|h| !h.is_empty())
        .map(PathBuf::from)
}

fn folder(variable: &str, default: &str) -> Option<PathBuf> {
    std::env::var_os(variable)
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .or_else(|| home().map(|h| h.join(default)))
}

/// Settings files are small; a larger one is not read.
const SETTINGS_LIMIT: u64 = 1024 * 1024;

fn read_small(path: PathBuf) -> Option<String> {
    use std::io::Read as _;
    let file = std::fs::File::open(path).ok()?;
    let mut text = String::new();
    file.take(SETTINGS_LIMIT + 1)
        .read_to_string(&mut text)
        .ok()?;
    (text.len() as u64 <= SETTINGS_LIMIT).then_some(text)
}

/// Claude Code's saved default model (`/model` writes it), from the user settings
/// of the configuration folder the agent runs with.
pub fn claude_saved_model() -> Option<String> {
    let path = folder("CLAUDE_CONFIG_DIR", ".claude")?.join("settings.json");
    if !path.exists() {
        return Some(DEFAULT.into());
    }
    let modified = modified_ms(&path);
    Some(saved(claude_model_in(&read_small(path)?)?, modified))
}

/// `/model default` removes the key: the agent's own default (`DEFAULT`).
pub fn claude_model_in(text: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(text).ok()?;
    match value.get("model") {
        None | Some(serde_json::Value::Null) => Some(DEFAULT.into()),
        Some(model) => model.as_str().filter(|m| valid_value(m)).map(str::to_owned),
    }
}

/// A saved setting that is absent: the agent decides (the app's "Agent's default").
pub const DEFAULT: &str = "default";

/// Codex's saved effort (its `/model` picker writes it), from the configuration
/// of the home the agent runs with, its active profile's first.
pub fn codex_saved_effort() -> Option<String> {
    let path = folder("CODEX_HOME", ".codex")?.join("config.toml");
    if !path.exists() {
        return Some(DEFAULT.into());
    }
    let modified = modified_ms(&path);
    Some(saved(codex_effort_in(&read_small(path)?)?, modified))
}

fn modified_ms(path: &std::path::Path) -> Option<i64> {
    let modified = std::fs::metadata(path).ok()?.modified().ok()?;
    let since = modified.duration_since(std::time::UNIX_EPOCH).ok()?;
    i64::try_from(since.as_millis()).ok()
}

/// A saved reading travels as `value@ms`, the settings file's modification time
/// (Unix ms), so the supervisor can tell whose terminal made it (`Tracker`).
pub fn saved(value: String, modified: Option<i64>) -> String {
    match modified {
        Some(ms) => format!("{value}@{ms}"),
        None => value,
    }
}

/// A packet's value and, for a saved reading, when its file was written.
pub fn decode(text: &str) -> Option<(&str, Option<i64>)> {
    let (value, at) = match text.split_once('@') {
        Some((value, ms)) => (value, Some(ms.parse::<i64>().ok().filter(|ms| *ms > 0)?)),
        None => (text, None),
    };
    valid_value(value).then_some((value, at))
}

/// A `Choice` packet's text: a value, with a time only for a saved kind.
pub fn valid_text(kind: &str, text: &str) -> bool {
    KINDS.contains(&kind)
        && decode(text).is_some_and(|(_, at)| at.is_none() || kind.starts_with("saved_"))
}

pub fn codex_effort_in(text: &str) -> Option<String> {
    let value: toml_io::Table = toml_io::from_str(text).ok()?;
    let key = "model_reasoning_effort";
    let profile = value
        .get("profile")
        .and_then(|p| p.as_str())
        .and_then(|p| value.get("profiles")?.get(p)?.get(key));
    match profile.or_else(|| value.get(key)) {
        None => Some(DEFAULT.into()),
        Some(effort) => effort
            .as_str()
            .filter(|e| valid_value(e))
            .map(str::to_owned),
    }
}

/// The value Claude Code's payload reports for its effort (`effort.level`).
pub fn claude_effort(payload: &serde_json::Value) -> Option<String> {
    payload["effort"]["level"]
        .as_str()
        .filter(|e| valid_value(e))
        .map(str::to_owned)
}

/// The model and effort the task was launched with (`agent_options`), if chosen.
pub fn launched(options: &[String], provider: &str) -> (Option<String>, Option<String>) {
    let mut model = None;
    let mut effort = None;
    let mut words = options.iter().peekable();
    while let Some(word) = words.next() {
        let mut value_of = |name: &str| -> Option<String> {
            if word == name {
                words.peek().map(|v| v.to_string())
            } else {
                word.strip_prefix(&format!("{name}=")).map(str::to_owned)
            }
        };
        if let Some(value) = value_of("--model").or_else(|| {
            if provider == "Codex" {
                value_of("-m")
            } else {
                None
            }
        }) {
            model = Some(value);
        } else if provider == "Claude Code" {
            if let Some(value) = value_of("--effort") {
                effort = Some(value);
            }
        } else if let Some(value) = value_of("-c").or_else(|| value_of("--config")) {
            if let Some(level) = value
                .trim()
                .strip_prefix("model_reasoning_effort")
                .and_then(|rest| rest.trim_start().strip_prefix('='))
            {
                effort = Some(level.trim().trim_matches(['"', '\'']).to_owned());
            }
        }
    }
    let valid = |v: Option<String>| v.filter(|v| valid_value(v));
    (valid(model), valid(effort))
}

/// The change a supervisor reports: `model` or `effort`, and its new value.
#[derive(Debug, PartialEq)]
pub struct Change {
    pub field: &'static str,
    pub value: String,
}

/// How soon after a keystroke in this task's terminal the agent must have saved a
/// setting for the change to be this task's (`/model` saves on its last Enter).
pub const TYPED_WINDOW_MS: i64 = 5_000;
/// A file system may keep modification times to the second, so the recorded time
/// can fall up to a second before the keystroke that caused the write.
const TIME_SLACK_MS: i64 = 1_000;

/// Each kind's last value; the first is the baseline (the launched value for a
/// payload's own kind when the task chose one). A saved setting is the agent's for
/// every session (another task's terminal, one outside Noon), so its change is this
/// task's only when this task's terminal was typed in within `TYPED_WINDOW_MS`
/// before the file was written; otherwise the new value is only the next baseline.
#[derive(Default)]
pub struct Tracker {
    last: BTreeMap<&'static str, String>,
}
impl Tracker {
    pub fn new(options: &[String], provider: &str) -> Self {
        let (model, effort) = launched(options, provider);
        let mut last = BTreeMap::new();
        if let Some(model) = model {
            last.insert("model", model);
        }
        if let Some(effort) = effort {
            last.insert("effort", effort);
        }
        Self { last }
    }
    /// `typed`: when this task's terminal was typed in (`Typing`'s bursts).
    pub fn seen(&mut self, kind: &str, text: &str, typed: &[(i64, i64)]) -> Option<Change> {
        let kind = KINDS.into_iter().find(|k| *k == kind)?;
        if !valid_text(kind, text) {
            return None;
        }
        let (value, written) = decode(text)?;
        let ours = !kind.starts_with("saved_")
            || written.is_some_and(|at| {
                typed.iter().any(|(start, end)| {
                    *start <= at + TIME_SLACK_MS && at - *end <= TYPED_WINDOW_MS
                })
            });
        let previous = self.last.insert(kind, value.to_owned())?;
        (previous != value && ours).then(|| Change {
            field: kind.strip_prefix("saved_").unwrap_or(kind),
            value: value.to_owned(),
        })
    }
}

/// When the task's terminal was typed in, as bursts of keystrokes (start and end,
/// Unix ms; a new burst after a pause of `BURST_GAP_MS`), kept for `KEPT_MS`. A
/// burst per prompt, not an entry per key, so a `/model` typed before a long
/// prompt is still there when the turn's end reads the saved setting.
#[derive(Default)]
pub struct Typing(std::collections::VecDeque<(i64, i64)>);
const BURST_GAP_MS: i64 = 1_000;
const KEPT_MS: i64 = 6 * 60 * 60 * 1_000;
const KEPT_BURSTS: usize = 4_096;
impl Typing {
    pub fn record(&mut self, bytes: &[u8]) {
        if is_typing(bytes) {
            self.at(crate::protocol::now());
        }
    }
    fn at(&mut self, now: i64) {
        match self.0.back_mut() {
            Some((_, end)) if now - *end < BURST_GAP_MS => *end = now.max(*end),
            _ => self.0.push_back((now, now)),
        }
        while self.0.front().is_some_and(|(_, end)| now - end > KEPT_MS)
            || self.0.len() > KEPT_BURSTS
        {
            self.0.pop_front();
        }
    }
    pub fn bursts(&mut self) -> &[(i64, i64)] {
        self.0.make_contiguous()
    }
}

/// A focus report (`ESC [ I`, `ESC [ O`) the terminal sends on its own, not typing.
pub fn is_typing(bytes: &[u8]) -> bool {
    !matches!(
        bytes,
        b"\x1b[I" | b"\x1b[O" | b"\x1b[I\x1b[O" | b"\x1b[O\x1b[I"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn the_launched_choices_are_read_as_the_app_writes_them() {
        assert_eq!(
            launched(
                &v(&[
                    "--model",
                    "opus",
                    "--permission-mode",
                    "plan",
                    "--effort",
                    "high"
                ]),
                "Claude Code"
            ),
            (Some("opus".into()), Some("high".into()))
        );
        assert_eq!(
            launched(
                &v(&[
                    "--model",
                    "gpt-5.5",
                    "-c",
                    "model_reasoning_effort=\"xhigh\""
                ]),
                "Codex"
            ),
            (Some("gpt-5.5".into()), Some("xhigh".into()))
        );
        assert_eq!(
            launched(
                &v(&["--config=model_reasoning_effort=low", "-m", "o3"]),
                "Codex"
            ),
            (Some("o3".into()), Some("low".into()))
        );
        assert_eq!(launched(&[], "Claude Code"), (None, None));
        // Claude Code's -c is --continue, never a configuration.
        assert_eq!(
            launched(&v(&["-c", "model_reasoning_effort=high"]), "Claude Code"),
            (None, None)
        );
    }

    #[test]
    fn only_a_change_after_the_first_value_is_reported() {
        let mut tracker = Tracker::new(&v(&["--effort", "high"]), "Claude Code");
        // The launched effort is the baseline.
        assert_eq!(tracker.seen("effort", "high", &[]), None);
        assert_eq!(
            tracker.seen("effort", "max", &[]),
            Some(Change {
                field: "effort",
                value: "max".into()
            })
        );
        assert_eq!(tracker.seen("effort", "max", &[]), None);
        // A saved value's first reading is its baseline, whatever it is.
        assert_eq!(tracker.seen("saved_model", "sonnet@1000", &[]), None);
        // Written by another terminal: nothing typed here shortly before it was
        // written (a prompt typed after it doesn't count), so only the baseline.
        assert_eq!(
            tracker.seen(
                "saved_model",
                "haiku@20000",
                &[(10_000, 10_000), (21_500, 30_000)]
            ),
            None
        );
        // `/model opus` typed here, then saved on its Enter.
        assert_eq!(
            tracker.seen(
                "saved_model",
                "opus@31000",
                &[(10_000, 10_000), (30_000, 30_900)]
            ),
            Some(Change {
                field: "model",
                value: "opus".into()
            })
        );
        // No modification time: never this task's.
        assert_eq!(
            tracker.seen("saved_model", "default", &[(30_000, 30_000)]),
            None
        );
        assert_eq!(
            tracker
                .seen("saved_model", "fable@41000", &[(40_000, 40_000)])
                .map(|c| c.value),
            Some("fable".into())
        );
        // A time only on a saved kind; malformed values dropped.
        assert_eq!(
            tracker.seen("effort", "low@41000", &[(40_000, 40_000)]),
            None
        );
        assert_eq!(tracker.seen("saved_model", "x@", &[(40_000, 40_000)]), None);
        assert_eq!(tracker.seen("other", "x", &[]), None);
        assert_eq!(tracker.seen("effort", "bad value", &[]), None);
        assert!(!is_typing(b"\x1b[I") && is_typing(b"/") && is_typing(b"\r"));
    }

    #[test]
    fn typing_is_kept_as_bursts_so_a_long_prompt_keeps_the_model_switch() {
        let mut typing = Typing::default();
        // `/model` and its Enter, the file written at 1_400, then a 300-key prompt
        // typed from 5_000.
        for t in (1_000..=1_300).step_by(50) {
            typing.at(t);
        }
        for key in 0..300 {
            typing.at(5_000 + key * 80);
        }
        assert_eq!(typing.bursts(), &[(1_000, 1_300), (5_000, 28_920)]);
        let mut tracker = Tracker::default();
        assert_eq!(tracker.seen("saved_model", "sonnet@500", &[]), None);
        assert_eq!(
            tracker
                .seen("saved_model", "opus@1400", typing.bursts())
                .map(|c| c.value),
            Some("opus".into())
        );
        // Kept for hours, then dropped.
        typing.at(28_920 + KEPT_MS + 1);
        assert_eq!(typing.bursts().len(), 1);
    }

    #[test]
    fn saved_values_are_read_from_each_agents_settings() {
        assert_eq!(
            claude_model_in(r#"{"model":"sonnet","modelSettings":{}}"#),
            Some("sonnet".into())
        );
        // `/model default` removes the key.
        assert_eq!(claude_model_in(r#"{"theme":"dark"}"#), Some(DEFAULT.into()));
        assert_eq!(claude_model_in(r#"{"model":7}"#), None);
        assert_eq!(claude_model_in("not json"), None);
        assert_eq!(
            codex_effort_in("model = \"gpt-5.5\"\nmodel_reasoning_effort = \"high\"\n"),
            Some("high".into())
        );
        assert_eq!(
            codex_effort_in(
                "profile = \"work\"\nmodel_reasoning_effort = \"low\"\n[profiles.work]\nmodel_reasoning_effort = \"xhigh\"\n"
            ),
            Some("xhigh".into())
        );
        assert_eq!(
            codex_effort_in("model = \"gpt-5.5\"\n"),
            Some(DEFAULT.into())
        );
        assert_eq!(codex_effort_in("not = [toml"), None);
        assert_eq!(
            claude_effort(&serde_json::json!({"effort": {"level": "max"}})),
            Some("max".into())
        );
        assert_eq!(claude_effort(&serde_json::json!({})), None);
    }
}
