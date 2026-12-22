//! OG1 (OUTSIDE_GIT_SPRINT.md): the runtime's side of `outside_merge`. A project with
//! a task not archived, or a task waiting for another (PA5), is looked at once 10 s
//! after the runtime starts, then when its checkout's refs change (their files
//! compared each second, without Git); once a minute only where the files can't show
//! a move (a reftable repository) or after a look that failed. One look at a time, on
//! a worker, never beside Noon's own merge. What landed is written to the merge
//! journal here, on the control loop, as a completed row of its own
//! (`outside:<task>:<commit>`), and waiting tasks start. The commit each branch had
//! is remembered in `branches-seen-v1.json` in the data folder, not the database: a
//! look that finds nothing landed writes nothing there (RC19's regression: read-only
//! inspections and restarts must leave the database as it was).

use super::*;
use crate::outside_merge::{Found, Landing, Look, Task};
use rusqlite::params;
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;

/// How often the projects' refs are compared (no Git).
const SCAN: Duration = Duration::from_secs(1);
/// A look this often where the refs' files can't show a move (a reftable repository)
/// or after a look that failed.
const RELOOK: Duration = Duration::from_secs(60);
/// The first look, this long after the runtime starts (none of its Git beside the
/// start's own work).
const START: u64 = 10_000;
/// The branches remembered a project; past it only the checked-out one stays.
const SEEN_BRANCHES: usize = 8;
const SEEN_FILE: &str = "branches-seen-v1.json";

fn start_delay() -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ATLAS_TEST_LANDED_START_MS")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        return Duration::from_millis(ms);
    }
    Duration::from_millis(START)
}

/// A file's identity: a branch move writes its file anew.
type Stamp = Option<(u64, u64, i64, i64)>;
/// The checkout's HEAD and the identities of the files a branch move rewrites.
type Refs = (Vec<u8>, Vec<Stamp>);
/// MG4: the merges the project's journal holds (how many, the newest's time) and the
/// identities of the files that say where a task's own branch is.
type Taken = ((i64, i64), [Stamp; 3]);

#[derive(Default)]
pub(super) struct Landed {
    running: bool,
    last_scan: Option<Instant>,
    projects: HashMap<String, Watched>,
    /// The project looked at last: the next scan starts after it, so one project
    /// can't keep the others waiting.
    last: Option<String>,
    /// OG2: tasks whose news is being brought up to date on a worker (true: once
    /// more after it, a later Git command having finished meanwhile).
    updating: std::sync::Arc<std::sync::Mutex<HashMap<String, bool>>>,
    /// MG4: what each running task's news was last brought up to date with.
    taken: HashMap<String, Taken>,
    /// The first tick: the first look waits `start_delay()` from it.
    born: Option<Instant>,
}

#[derive(Default)]
struct Watched {
    /// The checkout's folder and its common Git directory, from the last look.
    places: Option<(PathBuf, PathBuf)>,
    refs: Option<Refs>,
    looked: Option<Instant>,
    /// The last look's failure, logged once while it repeats.
    failure: Option<String>,
    /// A reftable repository: its moves don't show in the files compared.
    reftable: bool,
}

fn stamp(path: &Path) -> Stamp {
    std::fs::symlink_metadata(path)
        .ok()
        .map(|m| (m.ino(), m.len(), m.mtime(), m.mtime_nsec()))
}

fn refs_of(root: &Path, common: &Path) -> Refs {
    let head = crate::architecture::watch::own_git_dir(root)
        .unwrap_or_else(|| common.to_path_buf())
        .join("HEAD");
    let mut text = Vec::new();
    if let Ok(file) = std::fs::File::open(&head) {
        let _ = std::io::Read::read_to_end(&mut std::io::Read::take(file, 4096), &mut text);
    }
    let mut files = vec![
        stamp(&head),
        stamp(&common.join("packed-refs")),
        stamp(&common.join("reftable/tables.list")),
    ];
    if let Some(name) = text.strip_prefix(b"ref: ") {
        files.push(stamp(
            &common.join(std::ffi::OsStr::from_bytes(name.trim_ascii())),
        ));
    }
    (text, files)
}

impl Server {
    /// Each turn: at most once a second, the projects' refs compared; one look
    /// started when a project's changed or its last is a minute old.
    pub(super) fn landed_tick(&mut self) -> Result<()> {
        let born = *self.landed.born.get_or_insert_with(Instant::now);
        if self.landed.running
            || self.merging
            || born.elapsed() < start_delay()
            || self.landed.last_scan.is_some_and(|at| at.elapsed() < SCAN)
        {
            return Ok(());
        }
        self.landed.last_scan = Some(Instant::now());
        let sessions = self.db.sessions()?;
        if let Err(error) = self.tasks_took(&sessions) {
            diag!("looking at the tasks' branches: {error:#}");
        }
        let mut projects: BTreeSet<String> = sessions
            .iter()
            .filter(|s| !s.archived)
            .map(|s| s.project_id.clone())
            .collect();
        for (_, record) in self.after_records()? {
            if let Some(project) = record["start"]["project_id"].as_str() {
                projects.insert(project.to_owned());
            }
        }
        self.landed.projects.retain(|id, _| projects.contains(id));
        let last = self.landed.last.clone().unwrap_or_default();
        let (later, rest): (Vec<String>, Vec<String>) =
            projects.into_iter().partition(|p| *p > last);
        let due = later.into_iter().chain(rest).find(|project| {
            let watched = self.landed.projects.entry(project.clone()).or_default();
            // The first look; then a move the files show; a minute on only where
            // they can't (reftable) or after a failure (unknown places included).
            let Some(looked) = watched.looked else {
                return true;
            };
            let moved = watched
                .places
                .as_ref()
                .is_some_and(|(root, common)| Some(refs_of(root, common)) != watched.refs);
            moved || ((watched.reftable || watched.failure.is_some()) && looked.elapsed() >= RELOOK)
        });
        if let Some(project) = due {
            self.landed.last = Some(project.clone());
            if let Err(error) = self.look_at(&project, &sessions) {
                let watched = self.landed.projects.entry(project.clone()).or_default();
                watched.looked = Some(Instant::now());
                let error = format!("{error:#}");
                if watched.failure.as_deref() != Some(error.as_str()) {
                    diag!("looking at project {project}'s branch: {error}");
                }
                watched.failure = Some(error);
            }
        }
        Ok(())
    }

    fn look_at(&mut self, project: &str, sessions: &[crate::database::Session]) -> Result<()> {
        let repository = crate::repository_identity::load_record(&self.db.0, project)?;
        let places = (
            repository.root().to_path_buf(),
            repository.common().to_path_buf(),
        );
        let tasks = sessions
            .iter()
            .filter(|s| s.project_id == project)
            .map(|s| Task {
                id: s.id.clone(),
                branch: s.branch.clone(),
                base_commit: s.base_commit.clone(),
                // PA1's rule (`merge_news::Pending::of`): told what a merge changed.
                live: crate::agents::facts::is_live(s)
                    && s.state != "preparing"
                    && s.base_commit.is_some(),
            })
            .collect();
        let mut statement = self.db.0.prepare_cached(
            "SELECT session_id, expected_source FROM integrations WHERE project_id=?1 AND state='completed'",
        )?;
        let recorded: HashSet<(String, String)> = statement
            .query_map([project], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        drop(statement);
        let look = Look {
            project: project.to_owned(),
            repository,
            seen: seen(&self.dir).remove(project).unwrap_or_default(),
            tasks,
            recorded,
            told: crate::branch_moves::told(&self.db.0, project)?,
        };
        let watched = self.landed.projects.entry(project.to_owned()).or_default();
        // Read before the look: a move during it is looked at again.
        watched.refs = Some(refs_of(&places.0, &places.1));
        watched.reftable = places.1.join("reftable").is_dir();
        watched.places = Some(places);
        let tx = self.tx.clone();
        std::thread::Builder::new()
            .name("atlas-landed".into())
            .spawn(move || {
                let project = look.project.clone();
                let found = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    crate::outside_merge::look(look)
                }))
                .unwrap_or_else(|_| Found {
                    project,
                    error: Some("The look ended unexpectedly".into()),
                    ..Default::default()
                });
                let _ = tx.send(Message::Landed(Box::new(found)));
            })?;
        self.landed.running = true;
        Ok(())
    }

    /// A look ended: what landed becomes rows of the merge journal, the branch's
    /// commit is remembered, and waiting tasks whose task landed start.
    pub(super) fn landed_done(&mut self, found: Found) {
        let project = found.project.clone();
        if let Err(error) = self.record_landed(found) {
            // Looked at again after a minute (the failure rule), and logged once
            // while the same failure holds.
            let error = format!("{error:#}");
            let watched = self.landed.projects.entry(project).or_default();
            if watched.failure.as_deref() != Some(error.as_str()) {
                diag!("recording what landed in a branch failed: {error}");
            }
            watched.failure = Some(error);
        }
    }

    fn record_landed(&mut self, found: Found) -> Result<()> {
        self.landed.running = false;
        let watched = self
            .landed
            .projects
            .entry(found.project.clone())
            .or_default();
        watched.looked = Some(Instant::now());
        if let Some(error) = found.error {
            if watched.failure.as_deref() != Some(error.as_str()) {
                diag!("looking at project {}'s branch: {error}", found.project);
            }
            watched.failure = Some(error);
            return Ok(());
        }
        watched.failure = None;
        if self.merging {
            // Noon's own merge began meanwhile: its row says what it merged, and a
            // look after it the rest (nothing is remembered from this one).
            watched.refs = None;
            return Ok(());
        }
        let Some((reference, commit)) = found.now else {
            return Ok(());
        };
        let at = crate::protocol::now();
        let mut recorded = Vec::new();
        let moves = &found.moves;
        if !found.landed.is_empty() || *moves != Default::default() {
            let transaction = self.db.0.unchecked_transaction()?;
            for landing in &found.landed {
                if record(&transaction, &found.project, landing, at)? {
                    recorded.push(landing);
                }
            }
            for (rows, dropped) in [(&moves.dropped, true), (&moves.back, false)] {
                crate::branch_moves::set_aside(&transaction, &found.project, rows, dropped)?;
            }
            for moved in &moves.gained {
                crate::branch_moves::record(&transaction, &found.project, moved, at)?;
            }
            transaction.commit()?;
        }
        // After the rows: a failure between the two looks at the same move again,
        // and the rows already written aren't written twice.
        let mut all = seen(&self.dir);
        let branches = all.entry(found.project.clone()).or_default();
        if branches.get(&reference) != Some(&commit) {
            branches.insert(reference.clone(), commit);
            if branches.len() > SEEN_BRANCHES {
                branches.retain(|r, _| *r == reference);
            }
            save_seen(&self.dir, &all)?;
        }
        for landing in &recorded {
            diag!(
                "task {} landed in {} outside Noon ({}..{}, {} files)",
                landing.session,
                landing.target_ref,
                &landing.before[..landing.before.len().min(10)],
                &landing.after[..landing.after.len().min(10)],
                landing.paths.len()
            );
        }
        if !recorded.is_empty() {
            self.start_waiting();
        }
        Ok(())
    }
}

/// The commit each branch of each project had at its last look (project → branch →
/// commit); unreadable or absent, nothing (every branch is then first seen).
fn seen(data: &Path) -> BTreeMap<String, BTreeMap<String, String>> {
    std::fs::read(data.join(SEEN_FILE))
        .ok()
        .and_then(|raw| serde_json::from_slice(&raw).ok())
        .unwrap_or_default()
}

/// Written whole, through a temporary file renamed over it.
fn save_seen(data: &Path, all: &BTreeMap<String, BTreeMap<String, String>>) -> Result<()> {
    let path = data.join(SEEN_FILE);
    let temporary = data.join(format!(".{SEEN_FILE}.{}", std::process::id()));
    std::fs::write(&temporary, serde_json::to_vec(all)?)?;
    std::fs::rename(&temporary, &path)?;
    Ok(())
}

/// One landing's row, unless Noon's merge or an earlier look recorded that commit
/// of the task, or the task is gone. Whether it was written.
fn record(conn: &rusqlite::Connection, project: &str, landing: &Landing, at: i64) -> Result<bool> {
    let skip: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM integrations WHERE session_id=?1 AND state='completed' AND expected_source=?2)
             OR NOT EXISTS(SELECT 1 FROM sessions WHERE id=?1)",
        params![landing.session, landing.tip],
        |r| r.get(0),
    )?;
    if skip {
        return Ok(false);
    }
    let written = conn.execute(
        "INSERT OR IGNORE INTO integrations(request_id, session_id, project_id, target_ref,
             expected_source, expected_target, skip_hooks, state, result_commit, created_at,
             updated_at, changed_paths, live_sessions)
         VALUES(?1, ?2, ?3, ?4, ?5, ?6, 0, 'completed', ?7, ?8, ?8, ?9, ?10)",
        params![
            format!("outside:{}:{}", landing.session, landing.after),
            landing.session,
            project,
            landing.target_ref,
            landing.tip,
            landing.before,
            landing.after,
            at,
            serde_json::to_string(&landing.paths)?,
            serde_json::to_string(&landing.live)?,
        ],
    )?;
    Ok(written == 1)
}

/// OG2: Git commands that can bring the project's branch into a task's own branch
/// when they finish in its workspace.
const TAKES: &[&str] = &[
    // A conflicted merge or pull ends with the agent's own commit.
    "commit",
    "merge",
    "pull",
    "rebase",
    "reset",
    "checkout",
    "switch",
    "cherry-pick",
];

impl Server {
    /// OG2 (OUTSIDE_GIT_SPRINT.md): a task's own Git that may have brought the
    /// project's branch into its branch finished in its workspace (Trace2). The merges
    /// it now has are taken out of its news (`merge_news::updated`, as after Noon's
    /// "Update from …"), on a worker since that runs Git; one at a time a task, a
    /// second request meanwhile run once more after it.
    pub(super) fn took_branch(
        &mut self,
        session: &crate::database::Session,
        observation: &crate::git_activity::Metadata,
    ) {
        if observation.source != "git_trace2" || observation.kind != "git_operation" {
            return;
        }
        let Some((command, "finished")) = observation.value.split_once(':') else {
            return;
        };
        if !TAKES.contains(&command) {
            return;
        }
        // The scan needn't look at this move again.
        let taken = self.merges().map(|merges| self.taken(session, &merges));
        match taken {
            Ok(Some(taken)) => drop(self.landed.taken.insert(session.id.clone(), taken)),
            _ => drop(self.landed.taken.remove(&session.id)),
        }
        self.bring_up_to_date(session);
    }

    /// MG4: how many completed merges each project's journal holds (MG7: and moves of
    /// its branch), and the newest's time. One pass for every task (MG4 review: each second, on the control loop).
    fn merges(&self) -> Result<HashMap<String, (i64, i64)>> {
        let mut statement = self.db.0.prepare_cached(
            "SELECT project_id, count(*), coalesce(max(updated_at), 0) FROM
               (SELECT project_id, updated_at FROM integrations WHERE state='completed'
                UNION ALL SELECT project_id, updated_at FROM branch_moves WHERE NOT dropped)
             GROUP BY project_id",
        )?;
        let rows = statement.query_map([], |r| Ok((r.get(0)?, (r.get(1)?, r.get(2)?))))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// MG4: where a task's branch is, from files, and what its project's journal holds.
    /// None before the project's first look.
    fn taken(
        &self,
        session: &crate::database::Session,
        merges: &HashMap<String, (i64, i64)>,
    ) -> Option<Taken> {
        let (_, common) = self
            .landed
            .projects
            .get(&session.project_id)?
            .places
            .as_ref()?;
        let branch = common.join("refs/heads").join(&session.branch);
        Some((
            merges.get(&session.project_id).copied().unwrap_or_default(),
            [
                stamp(&branch),
                stamp(&common.join("packed-refs")),
                stamp(&common.join("reftable/tables.list")),
            ],
        ))
    }

    /// MG4 (MANAGED_AGENTS_SPRINT.md): a running task whose branch moved, or whose
    /// project's journal gained a merge, since the last scan. Trace2 tells of most
    /// moves sooner (`took_branch`), but not when the agent unset its trace target,
    /// the user has their own, Git is older than 2.54, or the branch took the work
    /// just before its landing was recorded. Files compared, no Git, until one moved.
    fn tasks_took(&mut self, sessions: &[crate::database::Session]) -> Result<()> {
        let running: Vec<_> = sessions
            .iter()
            .filter(|s| !s.archived && crate::agents::facts::is_live(s) && !s.branch.is_empty())
            .collect();
        self.landed
            .taken
            .retain(|id, _| running.iter().any(|s| s.id == *id));
        if running.is_empty() {
            return Ok(());
        }
        let merges = self.merges()?;
        for session in running {
            let Some(taken) = self.taken(session, &merges) else {
                continue;
            };
            if self.landed.taken.get(&session.id) == Some(&taken) {
                continue;
            }
            self.landed.taken.insert(session.id.clone(), taken);
            self.bring_up_to_date(session);
        }
        Ok(())
    }

    /// The merges the task's branch has are taken out of its news and those it lost
    /// put back, on a worker. Nothing runs for a task no merge names.
    fn bring_up_to_date(&mut self, session: &crate::database::Session) {
        let told: bool = self
            .db
            .0
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM
                    (SELECT live_sessions, took_sessions FROM integrations
                       WHERE project_id=?1 AND state='completed'
                     UNION ALL
                     SELECT live_sessions, took_sessions FROM branch_moves
                       WHERE project_id=?1 AND NOT dropped)
                  WHERE instr(coalesce(live_sessions, ''), ?2) > 0
                     OR instr(coalesce(took_sessions, ''), ?2) > 0)",
                params![session.project_id, format!("\"{}\"", session.id)],
                |r| r.get(0),
            )
            .unwrap_or(false);
        if !told {
            return;
        }
        let updating = std::sync::Arc::clone(&self.landed.updating);
        {
            let mut running = updating.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(again) = running.get_mut(&session.id) {
                *again = true;
                return;
            }
            running.insert(session.id.clone(), false);
        }
        let database = self.dir.join("atlas.sqlite3");
        let session = session.clone();
        let spawned = std::thread::Builder::new()
            .name("atlas-took-branch".into())
            .spawn({
                let updating = std::sync::Arc::clone(&updating);
                let session = session.clone();
                move || loop {
                    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        match crate::review::GitReader::until(
                            Path::new(&session.workspace),
                            Instant::now() + crate::outside_merge::DEADLINE,
                        ) {
                            Ok(reader) => crate::merge_news::updated(&database, &session, &reader),
                            Err(error) => {
                                diag!("merge news after {}'s own Git: {error:#}", session.id)
                            }
                        }
                    }));
                    let mut running = updating.lock().unwrap_or_else(|p| p.into_inner());
                    match running.get_mut(&session.id) {
                        Some(again) if *again => *again = false,
                        _ => {
                            running.remove(&session.id);
                            break;
                        }
                    }
                }
            });
        if spawned.is_err() {
            updating
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .remove(&session.id);
        }
    }
}
