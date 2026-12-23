//! The `files.*` requests (FV1, WB0, FF1): their roots, resolved from the
//! database, and the jobs that read them. `files.search` runs on a lane of
//! its own, so a long search never takes one of the two shared inspection
//! slots (Changes, diffs, the map), and a newer search stops an older one.

use super::{FilesRoot, Request, Server};
use crate::protocol::{self, Response};
use anyhow::{bail, Result};
use serde::Deserialize;
use serde_json::json;
use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
};

/// Searches at once: the newest, and an older one still stopping.
const SEARCHES: usize = 2;

/// The refusal of a `computer` root by every request but `files.read` (TL1).
pub(super) const READ_ONLY_ROOT: &str = "Files outside your projects can only be read";

/// The running searches' inspection keys and stop flags.
#[derive(Default)]
pub(super) struct Searches(Vec<(u64, Arc<AtomicBool>)>);

impl Server {
    /// FV1: `files.list` and `files.read` (and WB0's `files.find`) on the inspection lane. The root is
    /// resolved here from the database; all filesystem and Git reads happen in
    /// the job.
    pub(super) fn inspect_files(&mut self, request: &Request) -> Result<()> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesList {
            root: FilesRoot,
            #[serde(default)]
            dir: String,
            #[serde(default)]
            limit: Option<usize>,
            #[serde(default)]
            include_ignored: bool,
            /// Off: skip the review that supplies `status` (FV2's app).
            #[serde(default = "status_default")]
            status: bool,
        }
        fn status_default() -> bool {
            true
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesRead {
            root: FilesRoot,
            id: String,
            /// HL0: spans for a text file of a known language.
            #[serde(default)]
            highlight: bool,
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesFind {
            root: FilesRoot,
            query: String,
            #[serde(default)]
            limit: Option<usize>,
        }
        let id = request.id.clone();
        if request.method == "files.list" {
            let p: FilesList = serde_json::from_value(request.params.clone())?;
            let limit = p.limit.unwrap_or(crate::files::LIST_LIMIT);
            let root = self.ready_root(p.root)?;
            self.queue_inspection(id, move || {
                crate::files::list(root, &p.dir, limit, p.include_ignored, p.status)
            })
        } else if request.method == "files.find" {
            let p: FilesFind = serde_json::from_value(request.params.clone())?;
            let limit = p.limit.unwrap_or(crate::files::FIND_LIMIT);
            let root = self.ready_root(p.root)?;
            self.queue_inspection(id, move || crate::files::find(root, &p.query, limit))
        } else if request.method == "files.bytes" {
            // PV2: a file in pieces.
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct FilesBytes {
                root: FilesRoot,
                id: String,
                offset: u64,
                limit: u64,
                #[serde(default)]
                version: Option<String>,
            }
            let p: FilesBytes = serde_json::from_value(request.params.clone())?;
            let piece = crate::file_bytes::Piece {
                offset: p.offset,
                limit: p.limit,
                version: p.version,
            };
            if matches!(p.root, FilesRoot::Computer) {
                return self
                    .queue_inspection(id, move || crate::file_bytes::read_computer(&p.id, &piece));
            }
            let root = self.ready_root(p.root)?;
            self.queue_inspection(id, move || crate::file_bytes::read(root, &p.id, &piece))
        } else if request.method == "files.locate" {
            let query = self.locate_query(request)?;
            self.queue_inspection(id, move || crate::locate::locate(query))
        } else {
            let p: FilesRead = serde_json::from_value(request.params.clone())?;
            if matches!(p.root, FilesRoot::Computer) {
                return self.queue_inspection(id, move || crate::locate::read(&p.id, p.highlight));
            }
            let root = self.ready_root(p.root)?;
            self.queue_inspection(id, move || crate::files::read(root, &p.id, p.highlight))
        }
    }
    /// TL1: `files.locate`: where the text was printed gives the folders a
    /// relative guess is tried in; the places are every task's workspace (the
    /// asking task's first) and every project shown in Noon.
    fn locate_query(&self, request: &Request) -> Result<crate::locate::Query> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields, rename_all = "snake_case")]
        enum Base {
            Session(String),
            Project(String),
            Terminal(String),
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Locate {
            base: Base,
            candidates: Vec<String>,
        }
        let p: Locate = serde_json::from_value(request.params.clone())?;
        let candidates = crate::locate::decode(&p.candidates)?;
        let mut sessions = self.db.sessions()?;
        let mut programs = Vec::new();
        let bases = match &p.base {
            Base::Session(id) => {
                sessions.sort_by_key(|session| session.id != *id);
                vec![PathBuf::from(self.db.session(id)?.workspace)]
            }
            Base::Project(id) => {
                self.db.require_visible_project(id)?;
                let path: String =
                    self.db
                        .0
                        .query_row("SELECT path FROM projects WHERE id=?1", [id], |r| r.get(0))?;
                vec![PathBuf::from(path)]
            }
            Base::Terminal(id) => {
                let (running, started) = self.terminals.shells.folders(id)?;
                programs = running;
                vec![started]
            }
        };
        let mut places: Vec<crate::locate::Place> = sessions
            .into_iter()
            // A task still preparing has no files to show yet.
            .filter(|session| session.state != "preparing" && !session.workspace.is_empty())
            .map(|session| crate::locate::Place {
                root: json!({ "session": session.id }),
                folder: PathBuf::from(session.workspace),
            })
            .collect();
        for (id, path) in self.db.visible_projects()? {
            places.push(crate::locate::Place {
                root: json!({ "project": id }),
                folder: PathBuf::from(path),
            });
        }
        Ok(crate::locate::Query {
            candidates,
            programs,
            bases,
            places,
            home: crate::locate::home(),
        })
    }
    /// The root a `files.*` request names, from the database. Nothing on
    /// disk is read here.
    pub(super) fn files_root(&self, root: FilesRoot) -> Result<crate::files::Root> {
        let project = |id: &str| -> Result<(String, String)> {
            Ok(self.db.0.query_row(
                "SELECT path,common_dir FROM projects WHERE id=?1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?)
        };
        match root {
            FilesRoot::Session(id) => {
                let session = self.db.session(&id)?;
                let (path, common) = project(&session.project_id)?;
                Ok(crate::files::Root::Session {
                    session: Box::new(session),
                    common: PathBuf::from(common),
                    project_root: PathBuf::from(path),
                })
            }
            FilesRoot::Project(id) => {
                self.db.require_visible_project(&id)?;
                let (path, common) = project(&id)?;
                Ok(crate::files::Root::Project {
                    path: PathBuf::from(path),
                    common: PathBuf::from(common),
                })
            }
            FilesRoot::Computer => bail!(READ_ONLY_ROOT),
        }
    }
    /// A root that can be read now: a task still preparing has no files yet.
    pub(super) fn ready_root(&self, root: FilesRoot) -> Result<crate::files::Root> {
        if let FilesRoot::Session(id) = &root {
            if self.db.session(id)?.state == "preparing" {
                bail!("Workspace is still preparing");
            }
        }
        self.files_root(root)
    }

    /// FF1: `files.search`. Every older search is told to stop; at most
    /// [`SEARCHES`] run, so one still stopping makes a third wait (`busy`).
    /// `files.search.cancel` stops them all (the app's query was cleared).
    pub(super) fn files_search(&mut self, request: &Request) -> Result<()> {
        if request.method == "files.search.cancel" {
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Cancel {}
            let _: Cancel = serde_json::from_value(request.params.clone())?;
            let mut stopped = 0;
            for (key, stop) in &self.searches.0 {
                if let Some(job) = self.inspections.get(key) {
                    stopped += usize::from(!stop.swap(true, Ordering::SeqCst));
                    job.cancel();
                }
            }
            self.reply(Response::new(
                request.id.clone(),
                Ok(json!({ "stopped": stopped })),
            ));
            return Ok(());
        }
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct FilesSearch {
            root: FilesRoot,
            query: String,
            #[serde(default)]
            regex: bool,
            #[serde(default)]
            case_sensitive: bool,
            #[serde(default)]
            whole_word: bool,
            #[serde(default)]
            include: String,
            #[serde(default)]
            exclude: String,
            #[serde(default)]
            limit: Option<usize>,
        }
        let p: FilesSearch = serde_json::from_value(request.params.clone())?;
        let root = self.ready_root(p.root)?;
        let query = crate::search::Query {
            text: p.query,
            regex: p.regex,
            case_sensitive: p.case_sensitive,
            whole_word: p.whole_word,
            include: p.include,
            exclude: p.exclude,
            limit: p.limit.unwrap_or(crate::search::DEFAULT_LIMIT),
        };
        let inspections = &self.inspections;
        self.searches
            .0
            .retain(|(key, _)| inspections.contains_key(key));
        for (key, stop) in &self.searches.0 {
            stop.store(true, Ordering::SeqCst);
            // Its Git listing ends too, even while Git prints nothing.
            if let Some(job) = self.inspections.get(key) {
                job.cancel();
            }
        }
        if self.searches.0.len() >= SEARCHES {
            return Err(protocol::Busy("An earlier search is still stopping; search again").into());
        }
        let stop = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&stop);
        let key = self.next_inspection;
        self.queue_inspection(request.id.clone(), move || {
            let cancelled =
                || flag.load(Ordering::SeqCst) || crate::inspection::check_cancelled().is_err();
            crate::search::search(root, query, &cancelled)
        })?;
        self.searches.0.push((key, stop));
        Ok(())
    }

    /// Searches still running (they don't count against the shared slots).
    pub(super) fn running_searches(&self) -> usize {
        let running = |(key, _): &&(u64, Arc<AtomicBool>)| self.inspections.contains_key(key);
        self.searches.0.iter().filter(running).count()
    }
}
