//! OG1 (OUTSIDE_GIT_SPRINT.md): the runtime's side of `outside_merge`. A project with
//! a task not archived, or a task waiting for another (PA5), is looked at when its
//! checkout's refs change (their files compared each second, without Git) and at
//! least once a minute; one look at a time, on a worker, never beside Noon's own
//! merge. What landed is written to the merge journal here, on the control loop, as a
//! completed row of its own (`outside:<task>:<commit>`), and waiting tasks start.

use super::*;
use crate::outside_merge::{Found, Landing, Look, Task};
use rusqlite::{params, OptionalExtension};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;

/// How often the projects' refs are compared (no Git).
const SCAN: Duration = Duration::from_secs(1);
/// A look at least this often: what the refs' files may not show (a reftable
/// repository, a write that kept a file's identity).
const RELOOK: Duration = Duration::from_secs(60);
/// The branches remembered a project; past it only the checked-out one stays.
const SEEN_BRANCHES: usize = 8;
const SEEN: &str = "branch_seen:";

/// The checkout's HEAD and the identities of the files a branch move rewrites.
type Refs = (Vec<u8>, Vec<Option<(u64, u64, i64, i64)>>);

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
}

#[derive(Default)]
struct Watched {
    /// The checkout's folder and its common Git directory, from the last look.
    places: Option<(PathBuf, PathBuf)>,
    refs: Option<Refs>,
    looked: Option<Instant>,
    /// The last look's failure, logged once while it repeats.
    failure: Option<String>,
}

fn refs_of(root: &Path, common: &Path) -> Refs {
    let head = crate::architecture::watch::own_git_dir(root)
        .unwrap_or_else(|| common.to_path_buf())
        .join("HEAD");
    let mut text = Vec::new();
    if let Ok(file) = std::fs::File::open(&head) {
        let _ = std::io::Read::read_to_end(&mut std::io::Read::take(file, 4096), &mut text);
    }
    let stat = |path: &Path| {
        std::fs::symlink_metadata(path)
            .ok()
            .map(|m| (m.ino(), m.len(), m.mtime(), m.mtime_nsec()))
    };
    let mut files = vec![
        stat(&head),
        stat(&common.join("packed-refs")),
        stat(&common.join("reftable/tables.list")),
    ];
    if let Some(name) = text.strip_prefix(b"ref: ") {
        files.push(stat(
            &common.join(std::ffi::OsStr::from_bytes(name.trim_ascii())),
        ));
    }
    (text, files)
}

impl Server {
    /// Each turn: at most once a second, the projects' refs compared; one look
    /// started when a project's changed or its last is a minute old.
    pub(super) fn landed_tick(&mut self) -> Result<()> {
        if self.landed.running
            || self.merging
            || self.landed.last_scan.is_some_and(|at| at.elapsed() < SCAN)
        {
            return Ok(());
        }
        self.landed.last_scan = Some(Instant::now());
        let sessions = self.db.sessions()?;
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
            // Unknown places (a look that couldn't start) wait for RELOOK too.
            watched.looked.is_none_or(|at| at.elapsed() >= RELOOK)
                || watched
                    .places
                    .as_ref()
                    .is_some_and(|(root, common)| Some(refs_of(root, common)) != watched.refs)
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
            seen: seen(&self.db.0, project)?,
            tasks,
            recorded,
        };
        let watched = self.landed.projects.entry(project.to_owned()).or_default();
        // Read before the look: a move during it is looked at again.
        watched.refs = Some(refs_of(&places.0, &places.1));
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
        if let Err(error) = self.record_landed(found) {
            diag!("recording what landed in a branch failed: {error:#}");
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
        let transaction = self.db.0.unchecked_transaction()?;
        let mut recorded = Vec::new();
        for landing in &found.landed {
            if record(&transaction, &found.project, landing, at)? {
                recorded.push(landing);
            }
        }
        let mut branches = seen(&transaction, &found.project)?;
        branches.insert(reference.clone(), commit);
        if branches.len() > SEEN_BRANCHES {
            branches.retain(|r, _| *r == reference);
        }
        transaction.execute(
            "INSERT INTO metadata(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            params![format!("{SEEN}{}", found.project), serde_json::to_string(&branches)?],
        )?;
        transaction.commit()?;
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

/// The commit each branch of `project` had at its last look.
fn seen(conn: &rusqlite::Connection, project: &str) -> Result<BTreeMap<String, String>> {
    let value: Option<String> = conn
        .query_row(
            "SELECT value FROM metadata WHERE key=?1",
            [format!("{SEEN}{project}")],
            |r| r.get(0),
        )
        .optional()?;
    Ok(value
        .and_then(|v| serde_json::from_str(&v).ok())
        .unwrap_or_default())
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
    /// second request meanwhile run once more after it. Nothing runs for a task no
    /// merge would tell.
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
        let told: bool = self
            .db
            .0
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM integrations WHERE project_id=?1 AND state='completed'
                     AND (instr(coalesce(live_sessions, ''), ?2) > 0
                          OR instr(coalesce(took_sessions, ''), ?2) > 0))",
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
