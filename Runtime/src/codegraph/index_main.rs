//! LM2: the indexer child, `atlas-runtime index --data-dir D`, one per runtime.
//! Tree-sitter (LM3+) is C, a base of a large repository takes minutes, and
//! deltas must not wait on it, so the code graph is built here, apart from the
//! runtime and the map worker, at background priority.
//!
//! Its input is JSON lines (`op`):
//! - `base {project, generation, publication_id, root, common}`: build the
//!   project's base for that map (a newer one for the same project replaces a
//!   queued or running one);
//! - `forget {project}`: drop its work, close and delete its code graph;
//! - `pause`, `resume`: base work only;
//! - `delta {project, session, worktree, paths, relist, live, observed_at}`
//!   (LM4, LM5a): a task's changed paths, folded into its overlay;
//! - `drop {project, session}`: a task's overlay goes (the task deleted or
//!   cleaned up);
//! - `retain {project, sessions}` (RB1): every other overlay of the project
//!   goes.
//!
//! Deltas, drops and retains run in order, paused or not, between a build's
//! batches too, except that a delta naming paths goes ahead of other tasks'
//! relists waiting (SK2a: a relist of a large worktree takes seconds, and a
//! task has one delta in flight at a time, so none overtakes its own).
//!
//! Its output is JSON lines (`event`): `ready {pid}`, `base_progress {project,
//! generation, files_done, files_total}` (at most every 250 ms, and the last),
//! `base_done {project, generation, files, edges, status, rebuilt?,
//! coordination}`, `delta_done {project, session, paths, relist, changed, …,
//! coordination?}`, `dropped {project, session, coordination?}`, `retained
//! {project, dropped, error, coordination?}` (`error` null unless a drop
//! failed; no `coordination` for a project without a code graph), `error {project?, generation?,
//! message}`, `forgotten {project}`, and `recycle {resident_bytes}` before it
//! exits to give back memory (the runtime starts another and sends its work
//! again); `recycle {stuck_parse}` before it exits for a parse that never ends,
//! its file noted for the next to skip (`watch_parses`). `coordination` is the live tasks' counts (CO1); against a new base
//! they include rows still stale until the relist that follows.
//!
//! Orders are read between batches, so one waits at most a batch. Its input is
//! its lifeline: at its end the child stops after the current batch, and in any
//! case within two seconds.

use super::base::{self, Request, Step};
use super::overlay;
use super::store::{self, Store};
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, VecDeque};
use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::mpsc;
use std::time::{Duration, Instant};

#[derive(serde::Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Op {
    Base(Request),
    /// LM10a review: a base's symbol pass, sent again to a new child until it
    /// says `symbols_done` (a recycle or a crash cut it short).
    Symbols(Request),
    Forget {
        project: String,
    },
    Pause,
    Resume,
    /// LM4: a task's worktree changed (its paths base64, or `relist`). Never
    /// paused: LM5a indexes it into the task's overlay before base work, and
    /// between a base's batches.
    Delta {
        project: String,
        session: String,
        worktree: PathBuf,
        paths: Vec<String>,
        relist: bool,
        /// LM5a: the task runs (an ended one's overlay is kept, not live).
        live: bool,
        observed_at: i64,
    },
    /// LM4: a task is gone; LM5 drops its overlay.
    Drop {
        project: String,
        session: String,
    },
    /// RB1: the tasks the runtime has in a project; every other overlay is
    /// dropped (orphans of drops lost at a shutdown).
    Retain {
        project: String,
        sessions: Vec<String>,
    },
}

enum Input {
    Op(Op),
    Invalid(String),
    End,
}

/// Memory footprint past which the child exits to give it back.
const RSS_LIMIT: u64 = 512 * 1024 * 1024;

fn emit(value: Value) {
    let mut out = std::io::stdout().lock();
    if writeln!(out, "{value}").and_then(|()| out.flush()).is_err() {
        // The runtime is gone.
        std::process::exit(0);
    }
}

fn background() {
    crate::platform::background();
}

fn resident() -> Option<u64> {
    crate::platform::resident()
}

/// Debug builds only: test knobs.
fn debug_number(name: &str) -> Option<u64> {
    if !cfg!(debug_assertions) {
        return None;
    }
    std::env::var(name).ok()?.parse().ok()
}

/// Ends this process (the indexer, or a map's worker) when a parse never does,
/// noting the file's content so that the next one skips it (`stall`).
pub fn watch_parses(
    data: &std::path::Path,
    who: &'static str,
    ended: impl Fn(bool) + Send + 'static,
) -> Result<()> {
    let notes = data.join("stuck-parses-v1");
    atlas_syntax::stall::watch(notes, base::EXTRACTOR, processor_time, move |stuck| {
        eprintln!(
            "{who}: a file of {} bytes never finished parsing; {}",
            stuck.bytes,
            if stuck.noted {
                "skipped from now on"
            } else {
                "it couldn't be noted"
            }
        );
        ended(stuck.noted);
        std::process::exit(76);
    })?;
    Ok(())
}

/// The processor time this process has used, all its threads together.
fn processor_time() -> Duration {
    clock(libc::CLOCK_PROCESS_CPUTIME_ID)
}

/// The processor time this thread has used, for a test's time limit: what else a busy
/// Mac runs beside it doesn't count. The work must stay on the test's own thread.
#[cfg(test)]
pub(crate) fn thread_time() -> Duration {
    clock(libc::CLOCK_THREAD_CPUTIME_ID)
}

pub(crate) fn clock(id: libc::clockid_t) -> Duration {
    let mut time = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    unsafe { libc::clock_gettime(id, &mut time) };
    Duration::new(
        time.tv_sec.max(0) as u64,
        time.tv_nsec.clamp(0, 999_999_999) as u32,
    )
}

pub fn run() -> Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let data = match args.as_slice() {
        [_, _, flag, dir] if flag == "--data-dir" => PathBuf::from(dir),
        _ => bail!("usage: atlas-runtime index --data-dir PATH"),
    };
    background();
    // Git children share this process group, so killing the group (the
    // runtime's `Running::drop`) ends them too. The lifeline's exit doesn't:
    // a listing still running then ends on its own, as the map worker's does.
    crate::inspection::share_caller_group();
    let (tx, rx) = mpsc::channel();
    std::thread::Builder::new()
        .name("atlas-codegraph-input".into())
        .spawn(move || {
            for line in std::io::stdin().lock().lines() {
                let Ok(line) = line else { break };
                let input = match serde_json::from_str::<Op>(&line) {
                    Ok(op) => Input::Op(op),
                    Err(error) => Input::Invalid(error.to_string()),
                };
                if tx.send(input).is_err() {
                    return;
                }
            }
            let _ = tx.send(Input::End);
            // The lifeline: stop even if a batch is stuck.
            std::thread::sleep(Duration::from_secs(2));
            std::process::exit(0);
        })?;
    watch_parses(&data, "index", |noted| {
        if noted {
            // The next child skips it: not a crash.
            emit(json!({"event": "recycle", "stuck_parse": true}));
        }
    })?;
    emit(json!({"event": "ready", "pid": std::process::id()}));
    Child {
        data,
        rx,
        work: VecDeque::new(),
        stores: BTreeMap::new(),
        queue: VecDeque::new(),
        pending: BTreeMap::new(),
        symbols: VecDeque::new(),
        paused: false,
        forget_current: false,
        rss_limit: debug_number("ATLAS_CODEGRAPH_RSS_LIMIT_MB").map_or(RSS_LIMIT, |mb| mb << 20),
        batch_delay: debug_number("ATLAS_CODEGRAPH_BATCH_DELAY_MS").map(Duration::from_millis),
    }
    .serve();
    Ok(())
}

/// What an input means for the build in progress.
enum Effect {
    None,
    End,
    /// The current project has newer work, or is to be forgotten.
    Interrupts,
}

/// A delta or drop that failed still answers: a delta with its reason, so its
/// task isn't listed again in a loop.
fn failure(work: &Work, project: &str, error: &anyhow::Error) -> Value {
    match work {
        Work::Delta(_, delta) => json!({
            "event": "delta_done", "project": project, "session": delta.session,
            "paths": delta.paths.len(), "relist": delta.relist, "failed": format!("{error:#}")}),
        Work::Drop(_, session) => json!({
            "event": "error", "project": project, "session": session, "message": format!("{error:#}")}),
        Work::Retain(..) => json!({
            "event": "error", "project": project, "message": format!("{error:#}")}),
    }
}

/// CO1: what the live tasks share, or null when it couldn't be counted.
fn counts_json(store: &Store) -> Value {
    match super::coordination::counts(store) {
        Ok((pairs, warnings)) => json!({"pairs": pairs, "warnings": warnings}),
        // RB3 (CO1 review): best-effort, so a delta still lands, but said.
        Err(error) => {
            diag!("codegraph: the coordination couldn't be counted: {error:#}");
            Value::Null
        }
    }
}

/// LM5a: a task's delta or drop, run before base work and between batches.
enum Work {
    Delta(String, overlay::Delta),
    /// RB1: the project's tasks the runtime has; other overlays go.
    Retain(String, Vec<String>),
    Drop(String, String),
}

struct Child {
    data: PathBuf,
    rx: mpsc::Receiver<Input>,
    /// Deltas, drops and retains in arrival order, a delta naming paths ahead
    /// of the relists waiting (SK2a).
    work: VecDeque<Work>,
    /// LM5a review: each project's store, kept open for its deltas (opening one
    /// checks the whole database); closed before its base is built, and when it
    /// is forgotten.
    stores: BTreeMap<String, Store>,
    /// Projects with a base to build, oldest order first.
    queue: VecDeque<String>,
    pending: BTreeMap<String, Request>,
    /// LM10: symbol passes to run, after every base due (one project's at a
    /// time, oldest first).
    symbols: VecDeque<Request>,
    paused: bool,
    /// `forget` arrived for the project being built.
    forget_current: bool,
    rss_limit: u64,
    batch_delay: Option<Duration>,
}

impl Child {
    fn serve(mut self) {
        loop {
            while let Ok(input) = self.rx.try_recv() {
                if let Effect::End = self.take(input, None) {
                    return;
                }
            }
            // Deltas first, paused or not. RB1: once some ran, their peak counts
            // too (a 250,000-file view, the parse caches), not only a build's
            // batches. Their answers have gone out, so the next child goes on
            // from there.
            // RB2 (RB1's review): not while a base is due, whose build checks
            // between its batches, so a child past its limit still makes
            // progress on it.
            let ran = self.run_work(None);
            let base_due = !self.paused && (!self.queue.is_empty() || !self.symbols.is_empty());
            if let Some(bytes) =
                resident().filter(|bytes| ran > 0 && !base_due && *bytes > self.rss_limit)
            {
                emit(json!({"event": "recycle", "resident_bytes": bytes}));
                return;
            }
            if self.paused || (self.queue.is_empty() && self.symbols.is_empty()) {
                let Ok(input) = self.rx.recv() else { return };
                if let Effect::End = self.take(input, None) {
                    return;
                }
                continue;
            }
            let Some(project) = self.queue.pop_front() else {
                // Every base built: a symbol pass (LM10).
                if let Some(request) = self.symbols.pop_front() {
                    if !self.make_symbols(request) {
                        return;
                    }
                }
                continue;
            };
            let Some(request) = self.pending.remove(&project) else {
                continue;
            };
            if !self.build(request) {
                return;
            }
        }
    }

    /// Applies one input; `current` is the project being built, if any.
    fn take(&mut self, input: Input, current: Option<&str>) -> Effect {
        match input {
            Input::End => Effect::End,
            Input::Invalid(message) => {
                emit(json!({"event": "error", "message": format!("invalid order: {message}")}));
                Effect::None
            }
            Input::Op(Op::Pause) => {
                self.paused = true;
                Effect::None
            }
            Input::Op(Op::Resume) => {
                self.paused = false;
                Effect::None
            }
            Input::Op(Op::Base(request)) => {
                let project = request.project.clone();
                // Its symbols follow the new base (LM10).
                self.symbols.retain(|r| r.project != project);
                let newer = current == Some(project.as_str());
                if !self.pending.contains_key(&project) {
                    if newer {
                        self.queue.push_front(project.clone());
                    } else {
                        self.queue.push_back(project.clone());
                    }
                }
                self.pending.insert(project, request);
                if newer {
                    Effect::Interrupts
                } else {
                    Effect::None
                }
            }
            Input::Op(Op::Delta {
                project,
                session,
                worktree,
                paths,
                relist,
                live,
                observed_at,
            }) => {
                let paths = paths
                    .iter()
                    .filter_map(|p| {
                        base64::Engine::decode(&base64::engine::general_purpose::STANDARD, p).ok()
                    })
                    .collect();
                let work = Work::Delta(
                    project,
                    overlay::Delta {
                        session,
                        worktree,
                        paths,
                        relist,
                        live,
                        observed_at,
                    },
                );
                // SK2a: a task's few paths go ahead of other tasks' relists
                // (each lists a whole worktree, seconds on a large one), so one
                // slow listing doesn't hold every task's edits. A session has
                // one delta in flight at a time, so its own order holds.
                let at = if relist {
                    self.work.len()
                } else {
                    self.work
                        .iter()
                        .position(|w| matches!(w, Work::Delta(_, d) if d.relist))
                        .unwrap_or(self.work.len())
                };
                self.work.insert(at, work);
                Effect::None
            }
            Input::Op(Op::Drop { project, session }) => {
                self.work.push_back(Work::Drop(project, session));
                Effect::None
            }
            Input::Op(Op::Retain { project, sessions }) => {
                self.work.push_back(Work::Retain(project, sessions));
                Effect::None
            }
            Input::Op(Op::Symbols(request)) => {
                // Not twice, and not ahead of the project's own base.
                if !self.pending.contains_key(&request.project)
                    && current != Some(request.project.as_str())
                {
                    self.symbols.retain(|r| r.project != request.project);
                    self.symbols.push_back(request);
                }
                Effect::None
            }
            Input::Op(Op::Forget { project }) => {
                self.pending.remove(&project);
                self.symbols.retain(|r| r.project != project);
                self.queue.retain(|p| *p != project);
                if current == Some(project.as_str()) {
                    // Forgotten once the build has let go of its database.
                    self.forget_current = true;
                    return Effect::Interrupts;
                }
                self.forget(&project);
                Effect::None
            }
        }
    }

    /// Runs the deltas and drops queued, in order: with `current`'s store for
    /// its project (a base being built holds it), another project's opened for
    /// it. A failed delta still answers, with its reason, so its task isn't
    /// listed again in a loop.
    /// How many it ran.
    fn run_work(&mut self, mut current: Option<(&str, &mut Store)>) -> usize {
        let mut ran = 0;
        while let Some(work) = self.work.pop_front() {
            ran += 1;
            let project = match &work {
                Work::Delta(project, _) | Work::Drop(project, _) | Work::Retain(project, _) => {
                    project.clone()
                }
            };
            let run = |store: &mut Store| -> Result<Value> {
                match &work {
                    Work::Delta(_, delta) => {
                        let applied = overlay::apply(store, delta, crate::protocol::now())?;
                        // CO1: what the live tasks now share, when an overlay moved.
                        // Best-effort (CO1 review): an error here mustn't hide the
                        // overlay `apply` committed.
                        let counting = Instant::now();
                        let coordination = if applied.changed {
                            counts_json(store)
                        } else {
                            Value::Null
                        };
                        // SK2a: the delta's phases, for the runtime's log of slow ones.
                        let mut ms = applied.timings.json();
                        ms["counts"] = json!(counting.elapsed().as_millis() as u64);
                        Ok(
                            json!({"event": "delta_done", "project": project, "session": delta.session,
                                  "paths": delta.paths.len(), "relist": delta.relist,
                                  "observed_at": delta.observed_at, "revision": applied.revision,
                                  "changed": applied.changed, "files": applied.files,
                                  "overlay_digest": applied.overlay_digest,
                                  "tracking_limited": applied.tracking_limited,
                                  "listing_failed": applied.listing_failed,
                                  "unread": applied.unread,
                                  "unread_reason": applied.unread_reason,
                                  "unchecked": applied.unchecked,
                                  "coordination": coordination,
                                  "edge_notes": applied.edge_notes.iter()
                                      .map(|n| json!({"code": n.code, "message": n.message}))
                                      .collect::<Vec<_>>(),
                                  "ms": ms}),
                        )
                    }
                    Work::Drop(_, session) => {
                        store.drop_session(session)?;
                        Ok(
                            json!({"event": "dropped", "project": project, "session": session,
                                  "coordination": counts_json(store)}),
                        )
                    }
                    Work::Retain(_, keep) => {
                        // RB1: overlays of tasks the runtime no longer has
                        // (a drop lost at a shutdown) go.
                        let gone: Vec<String> = store
                            .sessions()?
                            .into_iter()
                            .map(|s| s.row.session)
                            .filter(|s| !keep.contains(s))
                            .collect();
                        // RB2: each drop commits on its own, so one that fails
                        // still answers with those made (the Indexer counts them).
                        let mut dropped = Vec::new();
                        let mut failed = None;
                        for session in gone {
                            match store.drop_session(&session) {
                                Ok(()) => dropped.push(session),
                                Err(error) => {
                                    failed = Some(format!("{error:#}"));
                                    break;
                                }
                            }
                        }
                        Ok(
                            json!({"event": "retained", "project": project, "dropped": dropped,
                                  "error": failed, "coordination": counts_json(store)}),
                        )
                    }
                }
            };
            let result = match current.as_mut().filter(|(p, _)| *p == project) {
                Some((_, store)) => run(store),
                None => {
                    let database = base::project_dir(&self.data, &project)
                        .map(|dir| super::store::database_path(&dir));
                    if !self.stores.contains_key(&project)
                        && database.as_ref().is_ok_and(|path| !path.exists())
                    {
                        // No code graph (yet, or any more), and none is created
                        // (LM5a review): a drop has nothing to remove, and a delta
                        // waits for the base, whose end lists every task again.
                        emit(match &work {
                            Work::Drop(_, session) => {
                                json!({"event": "dropped", "project": project, "session": session})
                            }
                            Work::Delta(_, delta) => json!({
                                "event": "delta_done", "project": project, "session": delta.session,
                                "paths": delta.paths.len(), "relist": delta.relist,
                                "changed": false, "no_base": true}),
                            Work::Retain(..) => {
                                json!({"event": "retained", "project": project, "dropped": []})
                            }
                        });
                        continue;
                    }
                    if !self.stores.contains_key(&project) {
                        match base::project_dir(&self.data, &project)
                            .and_then(|dir| Ok(Store::open(&dir)?.store))
                        {
                            Ok(store) => {
                                self.stores.insert(project.clone(), store);
                            }
                            Err(error) => {
                                emit(failure(&work, &project, &error));
                                continue;
                            }
                        }
                    }
                    run(self.stores.get_mut(&project).expect("opened"))
                }
            };
            emit(match result {
                Ok(event) => event,
                Err(error) => failure(&work, &project, &error),
            });
        }
        ran
    }

    fn forget(&mut self, project: &str) {
        // Its open store first: removing the database needs it closed.
        self.stores.remove(project);
        match base::project_dir(&self.data, project) {
            Ok(dir) if dir.is_dir() => {
                if let Err(error) = Store::remove(&dir) {
                    emit(
                        json!({"event": "error", "project": project, "message": format!("{error:#}")}),
                    );
                }
            }
            _ => {}
        }
        emit(json!({"event": "forgotten", "project": project}));
    }

    /// LM10: a base's symbol pass; false when the child must exit.
    ///
    /// It yields to any base order (put back at the end of the queue), stops
    /// for a newer base or the project's forget, and runs deltas between its
    /// batches. Memory is checked once one of its own batches committed, so a
    /// recycled child always gets further; the runtime sends the pass to the
    /// next one.
    fn make_symbols(&mut self, request: Request) -> bool {
        let (project, generation) = (request.project.clone(), request.generation);
        let opened = match self.stores.remove(&project) {
            Some(store) => Ok(store),
            None => {
                base::project_dir(&self.data, &project).and_then(|dir| {
                    // A folder that lost its code graph waits for the next base:
                    // opening would make an empty one, read as a whole one.
                    let path = dir.join(super::store::FILE_NAME);
                    anyhow::ensure!(path.exists(), "the project has no code graph");
                    Ok(Store::open(&dir)?.store)
                })
            }
        };
        let mut store = match opened {
            Ok(store) => store,
            Err(error) => {
                emit(
                    json!({"event": "symbols_done", "project": project, "generation": generation,
                            "error": format!("{error:#}")}),
                );
                return true;
            }
        };
        let root = match super::symbols::open_root(&request.root) {
            Ok(root) => root,
            Err(error) => {
                self.stores.insert(project.clone(), store);
                emit(
                    json!({"event": "symbols_done", "project": project, "generation": generation,
                            "error": format!("{error:#}")}),
                );
                return true;
            }
        };
        let mut parents = crate::architecture::inventory::Parents::new(&root);
        let (mut end, mut yielded, mut recycle, mut batches) = (false, false, None, 0usize);
        let result = {
            let mut between = |store: &mut Store| -> Step {
                if let Some(delay) = self.batch_delay {
                    std::thread::sleep(delay);
                }
                loop {
                    let input = if self.paused {
                        match self.rx.recv() {
                            Ok(input) => input,
                            Err(_) => Input::End,
                        }
                    } else {
                        match self.rx.try_recv() {
                            Ok(input) => input,
                            Err(mpsc::TryRecvError::Empty) => break,
                            Err(mpsc::TryRecvError::Disconnected) => Input::End,
                        }
                    };
                    match self.take(input, Some(&project)) {
                        Effect::End => {
                            end = true;
                            return Step::Stop;
                        }
                        Effect::Interrupts => return Step::Stop,
                        Effect::None => {}
                    }
                    if self.paused {
                        self.run_work(Some((&project, store)));
                    }
                }
                self.run_work(Some((&project, store)));
                // A base waits for no symbol pass.
                if !self.queue.is_empty() {
                    yielded = true;
                    return Step::Stop;
                }
                batches += 1;
                if batches > 1 {
                    if let Some(bytes) = resident().filter(|bytes| *bytes > self.rss_limit) {
                        recycle = Some(bytes);
                        return Step::Stop;
                    }
                }
                Step::Continue
            };
            store.file_rows().and_then(|rows| {
                super::symbols::index(&mut store, &mut parents, &rows, &mut between)
            })
        };
        let forgotten = std::mem::take(&mut self.forget_current);
        match result {
            Ok(Some(files)) => emit(json!({"event": "symbols_done", "project": project,
                                          "generation": generation, "files": files})),
            Ok(None) if yielded && !forgotten => {
                self.symbols.retain(|r| r.project != project);
                self.symbols.push_back(request);
            }
            Ok(None) => {}
            Err(error) => emit(json!({"event": "symbols_done", "project": project,
                                     "generation": generation, "error": format!("{error:#}")})),
        }
        self.stores.insert(project.clone(), store);
        if forgotten {
            self.forget(&project);
        }
        if let Some(bytes) = recycle {
            emit(json!({"event": "recycle", "resident_bytes": bytes}));
            return false;
        }
        !end
    }

    /// Builds one base; false when the child must exit.
    fn build(&mut self, request: Request) -> bool {
        let (project, generation) = (request.project.clone(), request.generation);
        let symbols = request.clone();
        // The build opens the project's store itself (it holds the folder's lock).
        self.stores.remove(&project);
        let data = self.data.clone();
        let mut end = false;
        let mut recycle = None;
        // `between` runs before each batch; memory is checked only once one
        // committed, so a recycled child always gets further than the last.
        let mut batches = 0usize;
        let mut last_progress: Option<Instant> = None;
        // PL26: `updating`, a new extractor's update built beside the index served.
        let mut progress = |done: usize, total: usize, updating: bool| {
            if done == total
                || last_progress.is_none_or(|t| t.elapsed() >= Duration::from_millis(250))
            {
                last_progress = Some(Instant::now());
                emit(
                    json!({"event": "base_progress", "project": project, "generation": generation,
                            "files_done": done, "files_total": total, "updating": updating}),
                );
            }
        };
        let result = {
            let mut between = |store: &mut Store| -> Step {
                if let Some(delay) = self.batch_delay {
                    std::thread::sleep(delay);
                }
                loop {
                    let input = if self.paused {
                        match self.rx.recv() {
                            Ok(input) => input,
                            Err(_) => Input::End,
                        }
                    } else {
                        match self.rx.try_recv() {
                            Ok(input) => input,
                            Err(mpsc::TryRecvError::Empty) => break,
                            Err(mpsc::TryRecvError::Disconnected) => Input::End,
                        }
                    };
                    match self.take(input, Some(&project)) {
                        Effect::End => {
                            end = true;
                            return Step::Stop;
                        }
                        Effect::Interrupts => {
                            return Step::Stop;
                        }
                        Effect::None => {}
                    }
                    // Paused, the build waits here for its resume: deltas don't
                    // (LM5a review).
                    if self.paused {
                        self.run_work(Some((&project, store)));
                    }
                }
                // Deltas wait at most one batch (LM5a).
                self.run_work(Some((&project, store)));
                batches += 1;
                if batches > 1 {
                    if let Some(bytes) = resident().filter(|bytes| *bytes > self.rss_limit) {
                        recycle = Some(bytes);
                        return Step::Stop;
                    }
                }
                Step::Continue
            };
            base::build(&data, &request, &mut progress, &mut between)
        };
        match result {
            Ok(Some((done, store))) => {
                // RB1: what the tasks share against the new base, so a project
                // followed after its tasks changed gets its counts. RB2: the
                // build's own store, kept for the deltas that follow (no second
                // open and `quick_check`).
                let coordination = counts_json(&store);
                if !self.forget_current {
                    self.stores.insert(project.clone(), store);
                    // LM10: its symbols next, once no other base is due.
                    self.symbols.retain(|r| r.project != project);
                    self.symbols.push_back(symbols);
                }
                emit(json!({
                    "event": "base_done", "project": project, "generation": generation,
                    "files": done.files, "edges": done.edges, "read": done.read,
                    "status": done.status.as_str(),
                    "rebuilt": done.rebuilt,
                    "coordination": coordination,
                    "symbols": "pending",
                }))
            }
            Ok(None) => {}
            Err(error) => {
                // A damaged database is deleted; the runtime's next order builds
                // it again.
                // PL26: during an update, the next index only; the last complete one
                // stays served (when it is the damaged one, it can't say it is
                // being updated, and goes too).
                if store::damaged(&error) {
                    if let Ok(dir) = base::project_dir(&self.data, &project) {
                        let _ = if base::updating(&self.data, &project) {
                            Store::discard_next(&dir)
                        } else {
                            Store::remove(&dir)
                        };
                    }
                }
                emit(
                    json!({"event": "error", "project": project, "generation": generation,
                            "message": format!("{error:#}")}),
                );
            }
        }
        if std::mem::take(&mut self.forget_current) {
            self.forget(&project);
        }
        if let Some(bytes) = recycle {
            // The interrupted request goes back to the runtime with the rest.
            emit(json!({"event": "recycle", "resident_bytes": bytes}));
            return false;
        }
        !end
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn child() -> Child {
        let (_tx, rx) = mpsc::channel();
        Child {
            data: PathBuf::from("/unused"),
            rx,
            work: VecDeque::new(),
            stores: BTreeMap::new(),
            queue: VecDeque::new(),
            pending: BTreeMap::new(),
            symbols: VecDeque::new(),
            paused: false,
            forget_current: false,
            rss_limit: 0,
            batch_delay: None,
        }
    }

    fn delta(session: &str, relist: bool) -> Input {
        Input::Op(Op::Delta {
            project: "p".into(),
            session: session.into(),
            worktree: PathBuf::from(format!("/w/{session}")),
            paths: Vec::new(),
            relist,
            live: true,
            observed_at: 1,
        })
    }

    fn order(child: &Child) -> Vec<(String, bool)> {
        child
            .work
            .iter()
            .map(|w| match w {
                Work::Delta(_, d) => (d.session.clone(), d.relist),
                Work::Drop(_, s) => (format!("drop {s}"), false),
                Work::Retain(..) => ("retain".into(), false),
            })
            .collect()
    }

    #[test]
    fn a_tasks_few_paths_go_ahead_of_other_tasks_relists() {
        // SK2a: a relist lists a whole worktree; edits shouldn't wait for it.
        let mut child = child();
        for (session, relist) in [
            ("a", true),
            ("b", true),
            ("c", false),
            ("d", false),
            ("e", true),
        ] {
            child.take(delta(session, relist), None);
        }
        child.take(
            Input::Op(Op::Drop {
                project: "p".into(),
                session: "x".into(),
            }),
            None,
        );
        let expected: Vec<(String, bool)> = [
            ("c", false),
            ("d", false),
            ("a", true),
            ("b", true),
            ("e", true),
        ]
        .iter()
        .map(|(s, r)| (s.to_string(), *r))
        .chain([("drop x".to_string(), false)])
        .collect();
        assert_eq!(order(&child), expected);
    }
}
