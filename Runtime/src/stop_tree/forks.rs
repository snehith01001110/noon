//! macOS: the forks in an agent's tree, recorded as they happen.
use super::{Process, LIMIT};
use std::collections::{BTreeMap, BTreeSet};
use std::time::Duration;

/// macOS: a thread that learns each fork in the agent's tree from kqueue and records
/// the new process at once (the forking process's children, walked right then).
pub(super) struct ForkWatch {
    pub(super) found: std::sync::Arc<std::sync::Mutex<BTreeSet<Process>>>,
    stop: std::sync::Arc<std::sync::atomic::AtomicBool>,
}

impl ForkWatch {
    pub(super) fn start(agent: i32, places: Vec<std::path::PathBuf>) -> Option<Self> {
        use std::sync::{atomic::AtomicBool, Arc, Mutex};
        let queue = unsafe { libc::kqueue() };
        if queue < 0 {
            return None;
        }
        let found = Arc::new(Mutex::new(BTreeSet::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let (found_in, stop_in) = (found.clone(), stop.clone());
        let started = std::thread::Builder::new()
            .name("atlas-fork-watch".into())
            .spawn(move || {
                let watch = |pid: i32| {
                    let change = libc::kevent {
                        ident: pid as usize,
                        filter: libc::EVFILT_PROC,
                        flags: libc::EV_ADD,
                        fflags: libc::NOTE_FORK | libc::NOTE_EXIT,
                        data: 0,
                        udata: std::ptr::null_mut(),
                    };
                    unsafe {
                        libc::kevent(queue, &change, 1, std::ptr::null_mut(), 0, std::ptr::null())
                    };
                };
                // Each process watched, by ID, with the number no other gets.
                let mut watched: BTreeMap<i32, u64> = BTreeMap::new();
                // Records what `from` has forked, and what those have, watching each.
                // Children are read after the watch began, so a fork is in the one or
                // the other; those of a process already gone, by who forked them.
                let follow = |watched: &mut BTreeMap<i32, u64>, from: (i32, u64)| {
                    let mut walk = vec![from];
                    while let Some((parent, number)) = walk.pop() {
                        let lives = || {
                            crate::platform::process_started(parent as u32).is_some()
                                && crate::platform::lineage(parent).is_some_and(|l| l.0 == number)
                        };
                        let mut children = crate::platform::children(parent, LIMIT);
                        if !lives() {
                            children = crate::platform::forked_by(number);
                        }
                        for child in children {
                            let (Some(started), Some((own, _))) = (
                                crate::platform::process_started(child as u32),
                                crate::platform::lineage(child),
                            ) else {
                                continue;
                            };
                            {
                                let mut found = found_in.lock().unwrap();
                                if found.len() < LIMIT {
                                    found.insert((child, started));
                                }
                            }
                            if watched.get(&child) != Some(&own) && watched.len() < LIMIT {
                                watched.insert(child, own);
                                watch(child);
                                walk.push((child, own));
                            }
                        }
                    }
                };
                watch(agent);
                if let Some((number, _)) = crate::platform::lineage(agent) {
                    watched.insert(agent, number);
                    follow(&mut watched, (agent, number));
                }
                let timeout = libc::timespec {
                    tv_sec: 0,
                    tv_nsec: 200_000_000,
                };
                let mut events: [libc::kevent; 16] = unsafe { std::mem::zeroed() };
                while !stop_in.load(std::sync::atomic::Ordering::Relaxed) {
                    let count = unsafe {
                        libc::kevent(
                            queue,
                            std::ptr::null(),
                            0,
                            events.as_mut_ptr(),
                            16,
                            &timeout,
                        )
                    };
                    let session = unsafe { libc::getsid(agent) };
                    for event in events.iter().take(count.max(0) as usize) {
                        let parent = event.ident as i32;
                        let Some(&number) = watched.get(&parent) else {
                            continue;
                        };
                        // Gone: no longer watched (kqueue drops it too). One event tells a
                        // fork and the exit right after it.
                        let gone = event.fflags & libc::NOTE_EXIT != 0;
                        if gone {
                            watched.remove(&parent);
                        }
                        if event.fflags & libc::NOTE_FORK == 0 {
                            continue;
                        }
                        // Followed only while it is the agent's: in its session, or
                        // working in the task's places (a command that detached there).
                        // One that is gone can't be asked; it was when it was found.
                        let ours = gone
                            || crate::platform::process_started(parent as u32).is_none()
                            || unsafe { libc::getsid(parent) } == session
                            || crate::workspace_holders::cwd(parent as u32)
                                .is_some_and(|cwd| places.iter().any(|p| cwd.starts_with(p)));
                        if ours {
                            follow(&mut watched, (parent, number));
                        }
                    }
                }
                unsafe { libc::close(queue) };
            });
        if started.is_err() {
            unsafe { libc::close(queue) };
            return None;
        }
        Some(Self { found, stop })
    }
}

impl Drop for ForkWatch {
    fn drop(&mut self) {
        self.stop.store(true, std::sync::atomic::Ordering::Relaxed);
    }
}
