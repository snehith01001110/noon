//! PL1: how long each task's start took, phase by phase, from the request to its
//! agent's process. One line per start in the log (no path, no instruction) and
//! the last 20 starts for `starts.recent` (Help → Save Performance Report).
//!
//! The phases follow one another, each the time since the previous mark, so they
//! add up to the total: the request's own checks; the login shell's environment;
//! the agent's probes (Codex); waiting for the project's lock (behind other
//! tasks' checkouts, a merge or a cleanup) and the checkout through `iso-code`;
//! the baseline; the task's copies of other projects; then the supervisor's
//! start, the launch lock, the agent's setup (hooks, `claude --version`) and the
//! spawn, as the supervisor reports them.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{HashMap, VecDeque};
use std::time::{Duration, Instant};

/// Starts kept for `starts.recent`.
pub(crate) const KEPT: usize = 20;
/// How long a ready task keeps the next checkout in its repository waiting: longer than
/// a checkout that already runs may take (45 s), which it waits for itself.
const LAUNCH_TURN: Duration = Duration::from_secs(60);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Phase {
    Checks,
    LoginEnvironment,
    AgentCheck,
    Waiting,
    Checkout,
    Baseline,
    Copies,
    SupervisorStart,
    Setup,
    LaunchLock,
    AgentSetup,
    Spawn,
}

impl Phase {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Phase::Checks => "checks",
            Phase::LoginEnvironment => "login_environment",
            Phase::AgentCheck => "agent_check",
            Phase::Waiting => "waiting",
            Phase::Checkout => "checkout",
            Phase::Baseline => "baseline",
            Phase::Copies => "copies",
            Phase::SupervisorStart => "supervisor_start",
            Phase::Setup => "setup",
            Phase::LaunchLock => "launch_lock",
            Phase::AgentSetup => "agent_setup",
            Phase::Spawn => "spawn",
        }
    }
    fn words(self) -> &'static str {
        match self {
            Phase::Checks => "checks",
            Phase::LoginEnvironment => "login environment",
            Phase::AgentCheck => "agent check",
            Phase::Waiting => "waiting for the lock",
            Phase::Checkout => "checkout",
            Phase::Baseline => "baseline",
            Phase::Copies => "copies",
            Phase::SupervisorStart => "supervisor start",
            Phase::Setup => "setup",
            Phase::LaunchLock => "launch lock",
            Phase::AgentSetup => "agent setup",
            Phase::Spawn => "spawn",
        }
    }
}

/// What a preparing task is doing, as the snapshot's `starting` says it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Doing {
    /// Its workspace: waiting for the project's lock, then checking out.
    Checkout,
    /// Its copies of other projects.
    Copies,
    /// PL3: its project's setup (files brought along, its command).
    Setup,
    /// Its agent: the supervisor, the launch lock, the setup, the spawn.
    Agent,
}

impl Doing {
    fn name(self) -> &'static str {
        match self {
            Doing::Checkout => "checkout",
            Doing::Copies => "copies",
            Doing::Setup => "setup",
            Doing::Agent => "agent",
        }
    }
}

/// The supervisor's own part, in milliseconds, sent with its `started` event.
#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, PartialEq)]
pub struct SupervisorPhases {
    /// PL3: the task's setup (files brought along, its command); absent before.
    #[serde(default)]
    pub setup_ms: f64,
    pub launch_lock_ms: f64,
    pub agent_setup_ms: f64,
    pub spawn_ms: f64,
}

struct Clock {
    began: Instant,
    began_at: i64,
    last: Instant,
    provider: String,
    together: usize,
    phases: Vec<(Phase, Duration)>,
    doing: Doing,
    /// When its agent was next to start: its launch began, or its setup ended.
    ready: Instant,
    /// The supervisor waits for the project's lock before it launches (SK2b).
    launch_waiting: bool,
    /// PL3: its setup failed and waits for Run Again or Start the Agent Anyway.
    setup: Option<Value>,
}

#[derive(Default)]
pub(crate) struct StartTimes {
    clocks: HashMap<String, Clock>,
    done: VecDeque<Value>,
}

fn seconds(duration: Duration) -> f64 {
    (duration.as_secs_f64() * 1000.0).round() / 1000.0
}

impl StartTimes {
    /// A start's request arrived. `together`: the other tasks preparing now.
    pub(crate) fn begin(&mut self, id: &str, provider: &str, began: Instant, together: usize) {
        self.clocks.insert(
            id.to_owned(),
            Clock {
                began,
                began_at: crate::protocol::now(),
                last: began,
                provider: provider.to_owned(),
                together,
                phases: Vec::new(),
                doing: Doing::Checkout,
                ready: began,
                launch_waiting: false,
                setup: None,
            },
        );
    }
    /// The time since the last mark was spent in `phase`. Nothing for a task
    /// with no clock (a resume, a copy, a start from before a restart).
    pub(crate) fn mark(&mut self, id: &str, phase: Phase) {
        if let Some(clock) = self.clocks.get_mut(id) {
            let now = Instant::now();
            clock.phases.push((phase, now - clock.last));
            clock.last = now;
        }
    }
    pub(crate) fn doing(&mut self, id: &str, doing: Doing) {
        if let Some(clock) = self.clocks.get_mut(id) {
            clock.doing = doing;
            clock.ready = Instant::now();
            clock.launch_waiting = false;
        }
    }
    /// The supervisor found the project's lock held and waits its turn.
    pub(crate) fn launch_waiting(&mut self, id: &str) {
        if let Some(clock) = self.clocks.get_mut(id) {
            clock.launch_waiting = true;
        }
    }
    /// #187: its checkout runs, or its workspace is ready and its agent is about to
    /// start. Not while its copies or its setup, which don't hold the lock, are made,
    /// and not for longer than `LAUNCH_TURN`, should its supervisor be stuck.
    pub(crate) fn launches_next(&self, id: &str) -> bool {
        self.clocks.get(id).is_some_and(|clock| match clock.doing {
            Doing::Checkout => clock.phases.iter().any(|(p, _)| *p == Phase::Waiting),
            Doing::Agent => clock.ready.elapsed() < LAUNCH_TURN,
            Doing::Copies | Doing::Setup => false,
        })
    }
    pub(crate) fn is_launch_waiting(&self, id: &str) -> bool {
        self.clocks.get(id).is_some_and(|c| c.launch_waiting)
    }
    /// PL3: a task's setup state (`running`, `failed`, `done`).
    pub(crate) fn setup(&mut self, id: &str, state: &str, exit_code: Option<i32>, timed_out: bool) {
        if let Some(clock) = self.clocks.get_mut(id) {
            clock.doing = if state == "done" {
                Doing::Agent
            } else {
                Doing::Setup
            };
            clock.ready = Instant::now();
            clock.setup = (state == "failed")
                .then(|| json!({"state": state, "exit_code": exit_code, "timed_out": timed_out}));
        }
    }
    /// PL3: `setup`: the starting tasks whose setup failed and waits for an answer.
    pub(crate) fn setups(&self) -> Value {
        Value::Object(
            self.clocks
                .iter()
                .filter_map(|(id, clock)| clock.setup.clone().map(|s| (id.clone(), s)))
                .collect(),
        )
    }
    /// `starting`: what each preparing task with a clock is doing.
    pub(crate) fn starting(&self) -> Value {
        Value::Object(
            self.clocks
                .iter()
                .map(|(id, clock)| (id.clone(), json!(clock.doing.name())))
                .collect(),
        )
    }
    /// The agent's process runs: the start is recorded and its log line returned.
    pub(crate) fn finish(
        &mut self,
        id: &str,
        supervisor: Option<SupervisorPhases>,
    ) -> Option<String> {
        let mut clock = self.clocks.remove(id)?;
        let now = Instant::now();
        let since = now - clock.last;
        // The supervisor's phases come from its own clock; what is left of the
        // time since the runtime launched it is its start (exec, reading its
        // specification). Scaled down if they add up to more, so the phases
        // always add up to the total.
        let reported = supervisor.unwrap_or_default();
        let parts = [
            (Phase::Setup, reported.setup_ms),
            (Phase::LaunchLock, reported.launch_lock_ms),
            (Phase::AgentSetup, reported.agent_setup_ms),
            (Phase::Spawn, reported.spawn_ms),
        ]
        .map(|(phase, ms)| (phase, Duration::from_secs_f64(ms.max(0.0) / 1000.0)));
        let sum: Duration = parts.iter().map(|(_, d)| *d).sum();
        let scale = if sum > since && !sum.is_zero() {
            since.as_secs_f64() / sum.as_secs_f64()
        } else {
            1.0
        };
        let scaled: Vec<(Phase, Duration)> = parts
            .iter()
            .map(|(phase, d)| (*phase, d.mul_f64(scale)))
            .collect();
        let used: Duration = scaled.iter().map(|(_, d)| *d).sum();
        clock
            .phases
            .push((Phase::SupervisorStart, since.saturating_sub(used)));
        clock.phases.extend(scaled);
        let total = now - clock.began;
        let line = format!(
            "started ({}) in {:.2} s: {}",
            clock.provider,
            total.as_secs_f64(),
            clock
                .phases
                .iter()
                .map(|(phase, d)| format!("{} {:.2}", phase.words(), d.as_secs_f64()))
                .collect::<Vec<_>>()
                .join(", ")
        );
        let record = json!({
            "session_id": id,
            "provider": clock.provider,
            "at": clock.began_at,
            "together": clock.together,
            "total_s": seconds(total),
            "phases": clock.phases.iter().map(|(p, d)| json!({"name": p.name(), "s": seconds(*d)})).collect::<Vec<_>>(),
        });
        self.done.push_front(record);
        self.done.truncate(KEPT);
        Some(line)
    }
    /// Clocks of tasks that are no longer starting (failed, stopped, gone).
    pub(crate) fn retain(&mut self, starting: impl Fn(&str) -> bool) {
        self.clocks.retain(|id, _| starting(id));
    }
    /// `starts.recent`: the last starts, newest first.
    pub(crate) fn recent(&self) -> Value {
        json!({"starts": self.done})
    }
    pub(crate) fn preparing(&self) -> usize {
        self.clocks.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_task_goes_first_from_its_checkout_to_its_launch() {
        let mut times = StartTimes::default();
        times.begin("t1", "Claude Code", Instant::now(), 0);
        times.mark("t1", Phase::Checks);
        assert!(!times.launches_next("t1"), "it waits for the lock itself");
        times.mark("t1", Phase::Waiting);
        assert!(times.launches_next("t1"), "its checkout runs");
        times.doing("t1", Doing::Copies);
        assert!(!times.launches_next("t1"), "its copies are other projects'");
        times.doing("t1", Doing::Agent);
        assert!(times.launches_next("t1"));
        times.setup("t1", "running", None, false);
        assert!(!times.launches_next("t1"), "a setup can take minutes");
        // A setup longer than a turn: the turn counts from its end.
        let long_ago = Instant::now() - LAUNCH_TURN * 2;
        let clock = times.clocks.get_mut("t1").unwrap();
        (clock.last, clock.ready) = (long_ago, long_ago);
        times.setup("t1", "done", None, false);
        assert!(times.launches_next("t1"));
        times.clocks.get_mut("t1").unwrap().ready = long_ago;
        assert!(!times.launches_next("t1"), "a stuck launch lets others go");
        times.finish("t1", None);
        assert!(!times.launches_next("t1") && !times.launches_next("unknown"));
    }

    #[test]
    fn phases_add_up_to_the_total_and_name_no_path() {
        let mut times = StartTimes::default();
        let began = Instant::now() - Duration::from_millis(900);
        times.begin("t1", "Claude Code", began, 2);
        times.mark("t1", Phase::Checks);
        times.mark("t1", Phase::LoginEnvironment);
        times.doing("t1", Doing::Agent);
        let line = times
            .finish(
                "t1",
                Some(SupervisorPhases {
                    setup_ms: 0.0,
                    launch_lock_ms: 1.0,
                    agent_setup_ms: 2.0,
                    spawn_ms: 3.0,
                }),
            )
            .unwrap();
        assert!(line.starts_with("started (Claude Code) in 0."), "{line}");
        assert!(
            line.contains("agent setup") && !line.contains('/'),
            "{line}"
        );
        let recent = times.recent();
        let record = &recent["starts"][0];
        let total = record["total_s"].as_f64().unwrap();
        let sum: f64 = record["phases"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p["s"].as_f64().unwrap())
            .sum();
        assert!(
            (sum - total).abs() <= total * 0.05 + 0.002,
            "{sum} vs {total}"
        );
        assert_eq!(record["together"], 2);
        assert!(times.clocks.is_empty());
    }

    #[test]
    fn a_supervisor_reporting_more_than_its_share_is_scaled_to_fit() {
        let mut times = StartTimes::default();
        times.begin("t1", "Codex", Instant::now(), 0);
        let _ = times.finish(
            "t1",
            Some(SupervisorPhases {
                setup_ms: 0.0,
                launch_lock_ms: 5_000.0,
                agent_setup_ms: 5_000.0,
                spawn_ms: 0.0,
            }),
        );
        let record = &times.recent()["starts"][0];
        let sum: f64 = record["phases"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p["s"].as_f64().unwrap())
            .sum();
        assert!(sum <= record["total_s"].as_f64().unwrap() + 0.002);
    }

    #[test]
    fn only_the_last_twenty_are_kept_newest_first_and_unknown_tasks_are_ignored() {
        let mut times = StartTimes::default();
        times.mark("nobody", Phase::Checks);
        assert!(times.finish("nobody", None).is_none());
        for n in 0..25 {
            let id = format!("t{n}");
            times.begin(&id, "Shell", Instant::now(), 0);
            times.finish(&id, None);
        }
        let recent = times.recent();
        let starts = recent["starts"].as_array().unwrap();
        assert_eq!(starts.len(), KEPT);
        assert_eq!(starts[0]["session_id"], "t24");
    }

    #[test]
    fn starting_names_what_each_task_does_and_retain_drops_the_rest() {
        let mut times = StartTimes::default();
        times.begin("a", "Shell", Instant::now(), 0);
        times.begin("b", "Shell", Instant::now(), 1);
        times.doing("b", Doing::Copies);
        times.launch_waiting("b");
        assert!(times.is_launch_waiting("b"));
        assert_eq!(times.starting(), json!({"a": "checkout", "b": "copies"}));
        times.retain(|id| id == "b");
        assert_eq!(times.preparing(), 1);
    }
}
