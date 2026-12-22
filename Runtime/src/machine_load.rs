//! MG11: whether the computer this runtime runs on is overloaded, as a fact for its user
//! (the snapshot's `machine_load`, the status bar) and its agents (`noon_status`): the
//! work of several agents, their builds and tests, shares it. Noon only says so; it
//! pauses and queues nothing.
//!
//! The load is the kernel's one-minute average of what runs or waits to run. On the
//! maintainer's Mac (18 cores) tests with time limits passed at loads up to 14 and failed
//! at 47, 66, 71 and 79 (December 21 and 22, 2026): overloaded is twice the cores.

use serde_json::{json, Value};
use std::time::{Duration, Instant};

/// Overloaded from this many times the cores, and no longer below `CLEAR` times.
const TIMES: f64 = 2.0;
const CLEAR: f64 = 1.5;
/// How often it is read while a task runs, and how long it must hold.
const EVERY: Duration = Duration::from_secs(30);
const HELD: Duration = Duration::from_secs(60);

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Load {
    pub load: f64,
    pub cores: usize,
}

impl Load {
    /// This computer's, now.
    pub fn read() -> Option<Load> {
        // Tests put "47 18" in a file and change it.
        if let Some(file) = std::env::var_os("ATLAS_TEST_LOAD_FILE") {
            let text = std::fs::read_to_string(file).ok()?;
            let (load, cores) = text.trim().split_once(' ')?;
            return Some(Load {
                load: load.parse().ok()?,
                cores: cores.parse().ok()?,
            });
        }
        let mut averages = [0f64; 1];
        let read = unsafe { libc::getloadavg(averages.as_mut_ptr(), 1) };
        // Every core, whatever a container lets this process use: the load is of them all.
        let cores = unsafe { libc::sysconf(libc::_SC_NPROCESSORS_ONLN) };
        let load = averages[0];
        (read == 1 && cores > 0 && load.is_finite()).then_some(Load {
            load,
            cores: cores as usize,
        })
    }

    fn over(&self, times: f64) -> bool {
        self.load >= times * self.cores as f64
    }

    /// `noon_status`'s line, when overloaded. (Read once: the average is a minute's.)
    pub fn told(&self) -> Option<String> {
        self.over(TIMES).then(|| {
            format!(
                "This computer is overloaded: load {:.0} on {} cores; tests with time limits may fail.",
                self.load, self.cores
            )
        })
    }
}

/// The runtime's own look, for the snapshot.
#[derive(Default)]
pub struct Watch {
    read: Option<Instant>,
    over: Option<Instant>,
    shown: Option<Load>,
}

impl Watch {
    /// Reads the load when it is due; never while no task runs.
    pub fn tick(&mut self, running: bool, now: Instant, read: impl FnOnce() -> Option<Load>) {
        if !running {
            *self = Watch::default();
            return;
        }
        let quick = std::env::var_os("ATLAS_TEST_LOAD_FILE").is_some();
        let scale = if quick { 300 } else { 1 };
        let elapsed = |at: Instant| now.duration_since(at) * scale;
        if self.read.is_some_and(|at| elapsed(at) < EVERY) {
            return;
        }
        self.read = Some(now);
        let Some(load) = read() else {
            (self.over, self.shown) = (None, None);
            return;
        };
        let times = if self.shown.is_some() { CLEAR } else { TIMES };
        if !load.over(times) {
            (self.over, self.shown) = (None, None);
        } else if elapsed(*self.over.get_or_insert(now)) >= HELD {
            self.shown = Some(load);
        }
    }

    /// The snapshot's `machine_load`: null unless overloaded.
    pub fn shown(&self) -> Value {
        self.shown
            .map_or(Value::Null, |l| json!({"load": l.load, "cores": l.cores}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(load: f64) -> Option<Load> {
        Some(Load { load, cores: 18 })
    }

    #[test]
    fn overload_is_shown_once_held_for_a_minute_and_until_it_is_well_past() {
        let start = Instant::now();
        let mut watch = Watch::default();
        let mut tick = |seconds: u64, load: f64| {
            watch.tick(true, start + Duration::from_secs(seconds), || at(load));
            watch.shown.map(|l| l.load)
        };
        assert_eq!(tick(0, 47.0), None);
        assert_eq!(tick(29, 1.0), None, "not read again yet");
        assert_eq!(tick(30, 47.0), None);
        assert_eq!(tick(60, 50.0), Some(50.0));
        assert_eq!(tick(90, 28.0), Some(28.0), "above 1.5 times the cores");
        assert_eq!(tick(120, 26.9), None);
        assert_eq!(tick(150, 35.9), None, "below twice the cores");
        assert_eq!(tick(180, 36.0), None);
        assert_eq!(tick(210, 20.0), None, "a peak that passed");
        assert_eq!(tick(240, 36.0), None);
        assert_eq!(tick(270, 36.0), None);
        assert_eq!(tick(300, 36.0), Some(36.0));
    }

    #[test]
    fn nothing_is_read_while_no_task_runs() {
        let start = Instant::now();
        let mut watch = Watch::default();
        for minute in 0..3 {
            let now = start + Duration::from_secs(minute * 60);
            watch.tick(false, now, || panic!("read with no task"));
        }
        for minute in 3..5 {
            watch.tick(true, start + Duration::from_secs(minute * 60), || at(99.0));
        }
        assert_eq!(watch.shown(), json!({"load": 99.0, "cores": 18}));
        watch.tick(false, start + Duration::from_secs(301), || panic!("read"));
        assert_eq!(watch.shown(), Value::Null);
    }

    #[test]
    fn this_computers_load_reads_and_is_told_in_words() {
        let load = Load::read().unwrap();
        assert!(load.load >= 0.0 && load.cores > 0, "{load:?}");
        assert_eq!(at(35.9).unwrap().told(), None);
        assert_eq!(
            at(47.4).unwrap().told().as_deref(),
            Some("This computer is overloaded: load 47 on 18 cores; tests with time limits may fail.")
        );
    }
}
