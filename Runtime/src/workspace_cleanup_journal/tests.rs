use super::*;
use crate::database::Database;
use std::{collections::BTreeMap, os::unix::fs::symlink, process::Command};

// Direct permitted table reads, with no view/trigger/CTE origin. Three
// fixture metadata rows raised to twenty ensure the VM itself is bounded.
fn long_query() -> String {
    format!(
        "SELECT count(*) FROM {}",
        (0..20)
            .map(|n| format!("metadata m{n}"))
            .collect::<Vec<_>>()
            .join(" CROSS JOIN ")
    )
}

struct Fixture {
    _home: tempfile::TempDir,
    root: PathBuf,
    data: PathBuf,
    db: Database,
    files: DatabaseFiles,
    repository: Repository,
    worktree: Worktree,
    session: Session,
    request: Request,
}
fn git(root: &Path, args: &[&str]) -> String {
    let output = Command::new("git")
        .arg("-C")
        .arg(root)
        .args(args)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_AUTHOR_NAME", "Journal fixture")
        .env("GIT_AUTHOR_EMAIL", "fixture@invalid")
        .env("GIT_COMMITTER_NAME", "Journal fixture")
        .env("GIT_COMMITTER_EMAIL", "fixture@invalid")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout)
        .unwrap()
        .trim_end_matches('\n')
        .into()
}
impl Fixture {
    fn new() -> Self {
        Self::with_linked_root(false)
    }

    fn with_linked_root(linked: bool) -> Self {
        let temp = std::env::var_os("ATLAS_TEST_TMPDIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                    .parent()
                    .unwrap()
                    .join("build")
            });
        fs::create_dir_all(&temp).unwrap();
        let home = tempfile::Builder::new()
            .prefix("journal-")
            .tempdir_in(temp)
            .unwrap();
        let mut root = home.path().join("repo");
        let data = home.path().join("data");
        fs::create_dir(&root).unwrap();
        fs::create_dir_all(data.join("workspaces")).unwrap();
        git(&root, &["init", "-b", "main"]);
        fs::write(root.join("README"), b"original committed content\n").unwrap();
        git(&root, &["add", "README"]);
        git(&root, &["commit", "-m", "original"]);
        let common_dir = root.join(".git");
        if linked {
            let linked_root = home.path().join("linked-project");
            git(
                &root,
                &[
                    "worktree",
                    "add",
                    "-b",
                    "linked-project",
                    linked_root.to_str().unwrap(),
                ],
            );
            root = linked_root;
        }
        let repository = Repository::capture(&root, &common_dir).unwrap();
        let session_id = uuid::Uuid::new_v4().to_string();
        let project_id = uuid::Uuid::new_v4().to_string();
        let intent =
            OwnerIntent::capture(&session_id, &project_id, &data, &root, repository.common())
                .unwrap();
        let common = repository.locked().unwrap();
        iso_code::Manager::create_owned(intent.clone()).unwrap();
        drop(common);
        let worktree = Worktree::capture(
            &repository,
            &intent.path,
            &format!("refs/heads/{}", intent.branch),
        )
        .unwrap();
        let base = git(&root, &["rev-parse", "HEAD"]);
        let session: Session = serde_json::from_value(serde_json::json!({
            "id":session_id,"project_id":project_id,"title":"Original title", "provider":"fixture",
            "program":"/usr/bin/true","args":[],"workspace":intent.path,"branch":intent.branch,
            "state":"stopped","created_at":123,"exit_code":0,"error":null,"attention":false,
            "base_commit":base,"archived":false
        }))
        .unwrap();
        let db = Database::open(&data.join("atlas.sqlite3")).unwrap();
        db.0.execute(
            "INSERT INTO projects(id,name,path,common_dir) VALUES(?1,'Original project',?2,?3)",
            params![project_id, root.to_str(), repository.common().to_str()],
        )
        .unwrap();
        let mut raw = serde_json::to_value(&session).unwrap();
        raw["future_unknown"] = serde_json::json!({"nested":["retain",23]});
        let raw = format!("  {}\n\n", serde_json::to_string_pretty(&raw).unwrap());
        db.0.execute(
            "INSERT INTO sessions(id,project_id,data) VALUES(?1,?2,?3)",
            params![session_id, project_id, raw],
        )
        .unwrap();
        for (key, value) in [
            (
                format!("repository_identity:{project_id}"),
                serde_json::to_string(&repository).unwrap(),
            ),
            (
                format!("worktree_identity:{session_id}"),
                serde_json::to_string(&worktree).unwrap(),
            ),
            ("unrelated".into(), "  exact unrelated bytes\n".into()),
        ] {
            db.0.execute(
                "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                params![key, value],
            )
            .unwrap();
        }
        db.0.execute("INSERT INTO drafts(id,project_id,title,provider,created_at) VALUES('draft',?1,'Preserve draft','fixture',77)", [&project_id]).unwrap();
        db.0.execute("INSERT INTO events(session_id,at,state,detail) VALUES(?1,123,'stopped','original event')", [&session_id]).unwrap();
        db.0.execute(
            "INSERT INTO output(session_id,bytes) VALUES(?1,?2)",
            params![session_id, b"original output\0\xff".as_slice()],
        )
        .unwrap();
        db.0.execute("INSERT INTO integrations(request_id,session_id,project_id,target_ref,expected_source,expected_target,skip_hooks,state,created_at,updated_at) VALUES('prior',?1,?2,'refs/heads/main',?3,?3,0,'completed',101,102)", params![session_id,project_id,base]).unwrap();
        let files = DatabaseFiles::capture(&db.0, &data).unwrap();
        let request = Request {
            version: 1,
            request_id: uuid::Uuid::new_v4().to_string(),
            confirmed: true,
            session_id: session_id.clone(),
            workspace: session.workspace.clone(),
            branch: session.branch.clone(),
            base_commit: base.clone(),
            expected_head: base.clone(),
            target_ref: "refs/heads/main".into(),
            expected_target: base,
        };
        Self {
            _home: home,
            root,
            data,
            db,
            files,
            repository,
            worktree,
            session,
            request,
        }
    }
    fn key(&self) -> String {
        format!("workspace_cleanup:{}", self.session.id)
    }
    fn record(&self) -> Result<Recorded> {
        record_requested(
            self.session.clone(),
            self.repository.clone(),
            &self.data,
            self.files.clone(),
            self.request.clone(),
        )
    }
    fn boundary(&self, operation: impl Fn(Boundary) -> Result<()>) -> Result<Recorded> {
        record_until(
            self.session.clone(),
            self.repository.clone(),
            &self.data,
            self.files.clone(),
            self.request.clone(),
            Instant::now() + Duration::from_secs(30),
            operation,
        )
    }
    fn stored(&self) -> Option<String> {
        text(&self.db.0, &self.key()).unwrap()
    }
    fn set_record(&self, value: &str) {
        self.db
            .0
            .execute(
                "INSERT OR REPLACE INTO metadata(key,value) VALUES(?1,?2)",
                params![self.key(), value],
            )
            .unwrap();
    }
    fn tables(&self) -> BTreeMap<String, Vec<Vec<rusqlite::types::Value>>> {
        let mut result = BTreeMap::new();
        for table in [
            "sessions",
            "metadata",
            "projects",
            "drafts",
            "events",
            "output",
            "integrations",
        ] {
            let sql = if table == "metadata" {
                "SELECT * FROM metadata WHERE key<>?1 ORDER BY rowid".into()
            } else {
                format!("SELECT * FROM {table} WHERE ?1 IS NOT NULL ORDER BY rowid")
            };
            let mut statement = self.db.0.prepare(&sql).unwrap();
            let columns = statement.column_count();
            let rows = statement
                .query_map([self.key()], |row| {
                    (0..columns).map(|i| row.get(i)).collect()
                })
                .unwrap()
                .map(|r| r.unwrap())
                .collect();
            result.insert(table.into(), rows);
        }
        result
    }
    fn unchanged(&self, before: &BTreeMap<String, Vec<Vec<rusqlite::types::Value>>>, iso: &[u8]) {
        assert_eq!(&self.tables(), before);
        assert_eq!(
            fs::read(self.repository.common().join("atlas-iso/state.json")).unwrap(),
            iso
        );
        assert_eq!(
            fs::read(Path::new(&self.session.workspace).join("README")).unwrap(),
            b"original committed content\n"
        );
        assert_eq!(
            git(&self.root, &["rev-parse", "refs/heads/main"]),
            self.request.expected_target
        );
        assert_eq!(
            git(Path::new(&self.session.workspace), &["rev-parse", "HEAD"]),
            self.request.expected_head
        );
        assert_eq!(
            fs::read(self.worktree.git_dir().join("locked")).unwrap(),
            b"Atlas workspace: retain until explicitly reviewed\n"
        );
        self.files.validate_cleanup_files(&self.data).unwrap();
    }
}

#[test]
fn durable_requested_preserves_exact_history_unknown_session_and_original_state() {
    let f = Fixture::new();
    let before = f.tables();
    let iso = fs::read(f.repository.common().join("atlas-iso/state.json")).unwrap();
    assert_eq!(f.record().unwrap(), Recorded::Requested);
    let stored = f.stored().unwrap();
    let journal: Journal = serde_json::from_str(&stored).unwrap();
    assert_eq!(journal.phase, Phase::Requested);
    assert!(journal.raw_session.starts_with("  {\n"));
    assert!(journal.raw_session.contains("future_unknown"));
    assert!(journal.raw_session.ends_with("\n\n"));
    assert!(f.record().unwrap_err().to_string().contains("Unresolved"));
    assert_eq!(f.stored().unwrap(), stored);
    f.unchanged(&before, &iso);
    // Fresh read-only handle observes the committed WAL record, not an
    // uncommitted connection-local result. It performs no startup recovery.
    let reopened = Connection::open_with_flags(
        f.data.join("atlas.sqlite3"),
        OpenFlags::SQLITE_OPEN_READ_ONLY,
    )
    .unwrap();
    DatabaseFiles::preserve_sidecars(&reopened).unwrap();
    assert_eq!(text(&reopened, &f.key()).unwrap().unwrap(), stored);
    drop(reopened);
    // The acceptance launcher can retain this already-verified private
    // fixture for actual old/new runtime history round trips. No wire
    // method or shipping export path is introduced.
    if let Some(destination) = std::env::var_os("ATLAS_JOURNAL_FIXTURE_MANIFEST") {
        let destination = PathBuf::from(destination);
        let build = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .ancestors()
            .find(|p| p.file_name().is_some_and(|n| n == "build"))
            .map(Path::to_path_buf)
            .unwrap_or_else(|| {
                PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                    .parent()
                    .unwrap()
                    .join("build")
            });
        assert!(destination.starts_with(build));
        fs::write(destination, serde_json::to_vec_pretty(&serde_json::json!({"data":f.data,"session":f.session,"request":f.request,"journal":stored})).unwrap()).unwrap();
        let retained = f._home.keep();
        assert_eq!(retained, f.data.parent().unwrap());
    }
}

#[test]
fn completed_replay_is_readonly_without_workspace_iso_or_common_lock() {
    let f = Fixture::new();
    f.record().unwrap();
    let mut journal: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
    // Only a fixture creates Completed. This slice has no completion writer.
    journal.phase = Phase::Completed {
        outcome: CompletedOutcome::Retained {
            reason: "original result".into(),
        },
    };
    let original = serde_json::to_string_pretty(&journal).unwrap();
    f.set_record(&original);
    let before = f.tables();
    fs::rename(
        Path::new(&f.session.workspace),
        f.data.join("retained-workspace"),
    )
    .unwrap();
    fs::rename(
        f.repository.common().join("atlas-iso"),
        f.repository.common().join("retained-iso"),
    )
    .unwrap();
    fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
    f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Retained {
            reason: "original result".into()
        })
    );
    assert_eq!(f.stored().unwrap(), original);
    assert_eq!(f.tables(), before);
    assert!(!f.repository.common().join("atlas-iso").exists());
    assert!(!f.repository.common().join("atlas-operation.lock").exists());
    assert!(!Path::new(&f.session.workspace).exists());
    f.db.0.execute_batch("ROLLBACK").unwrap();
}

#[test]
fn conflicting_unknown_corrupt_oversized_and_unresolved_records_preserve_bytes() {
    let f = Fixture::new();
    f.record().unwrap();
    let original = f.stored().unwrap();
    let mut variants = vec![
        "broken json".into(),
        "x".repeat(RECORD_LIMIT + 1),
        original.clone(),
    ];
    for field in ["version", "request", "phase", "unknown"] {
        let mut value: serde_json::Value = serde_json::from_str(&original).unwrap();
        match field {
            "version" => value["version"] = 2.into(),
            "request" => value["request"]["request_id"] = uuid::Uuid::new_v4().to_string().into(),
            "phase" => value["phase"] = serde_json::json!({"phase":"future"}),
            _ => value["unknown"] = true.into(),
        }
        variants.push(serde_json::to_string(&value).unwrap());
    }
    for value in variants {
        f.set_record(&value);
        assert!(f.record().is_err());
        let raw: String =
            f.db.0
                .query_row("SELECT value FROM metadata WHERE key=?1", [f.key()], |r| {
                    r.get(0)
                })
                .unwrap();
        assert_eq!(raw, value);
    }
}

#[test]
fn missing_confirmation_active_or_changed_session_and_missing_history_refuse() {
    for case in ["confirm", "running", "title", "base", "binding", "large"] {
        let mut f = Fixture::new();
        match case {
            "confirm" => f.request.confirmed = false,
            "binding" => {
                f.db.0
                    .execute(
                        "DELETE FROM metadata WHERE key=?1",
                        [format!("worktree_identity:{}", f.session.id)],
                    )
                    .unwrap();
            }
            _ => {
                let raw: String =
                    f.db.0
                        .query_row(
                            "SELECT data FROM sessions WHERE id=?1",
                            [&f.session.id],
                            |r| r.get(0),
                        )
                        .unwrap();
                let mut raw: serde_json::Value = serde_json::from_str(&raw).unwrap();
                match case {
                    "running" => raw["state"] = "running".into(),
                    "title" => raw["title"] = "changed".into(),
                    "base" => raw["base_commit"] = "a".repeat(40).into(),
                    _ => raw["future_unknown"] = "x".repeat(RECORD_LIMIT).into(),
                }
                f.db.0
                    .execute(
                        "UPDATE sessions SET data=?1 WHERE id=?2",
                        params![serde_json::to_string(&raw).unwrap(), f.session.id],
                    )
                    .unwrap();
            }
        }
        let before = f.tables();
        assert!(f.record().is_err(), "{case}");
        assert!(f.stored().is_none(), "{case}");
        assert_eq!(f.tables(), before, "{case}");
    }
}

#[test]
fn foreign_owner_manual_git_lock_symbolic_or_moving_target_refuse() {
    for case in ["owner", "manual", "symbolic", "target"] {
        let f = Fixture::new();
        match case {
            "owner" => {
                let state = f.repository.common().join("atlas-iso/state.json");
                let mut value: serde_json::Value =
                    serde_json::from_slice(&fs::read(&state).unwrap()).unwrap();
                value["active_worktrees"][&f.session.branch][OWNER_KEY]["project_id"] =
                    uuid::Uuid::new_v4().to_string().into();
                fs::write(state, serde_json::to_vec(&value).unwrap()).unwrap();
            }
            "manual" => {
                fs::write(f.worktree.git_dir().join("locked"), b"human retention\n").unwrap()
            }
            "symbolic" => {
                git(
                    &f.root,
                    &[
                        "symbolic-ref",
                        "refs/heads/main",
                        &format!("refs/heads/{}", f.session.branch),
                    ],
                );
            }
            _ => {
                git(
                    &f.root,
                    &["commit", "--allow-empty", "-m", "changed target"],
                );
            }
        }
        let before = f.tables();
        assert!(f.record().is_err(), "{case}");
        assert!(f.stored().is_none());
        assert_eq!(f.tables(), before);
    }
}

#[test]
fn missing_symlinked_hardlinked_common_and_iso_locks_are_never_recreated() {
    for name in ["atlas-operation.lock", "atlas-iso/state.lock"] {
        for kind in ["missing", "symlink", "hardlink"] {
            let f = Fixture::new();
            let path = f.repository.common().join(name);
            let original = path.with_extension("original");
            fs::rename(&path, &original).unwrap();
            match kind {
                "symlink" => symlink(&original, &path).unwrap(),
                "hardlink" => fs::hard_link(&original, &path).unwrap(),
                _ => {}
            }
            let before = f.tables();
            assert!(f.record().is_err(), "{name} {kind}");
            assert!(f.stored().is_none());
            assert_eq!(f.tables(), before);
            if kind == "missing" {
                assert!(fs::symlink_metadata(path).is_err());
            }
        }
    }
}

#[test]
fn database_family_replacements_symlinks_and_hardlinks_refuse_preserving_sentinels() {
    for suffix in ["", "-wal", "-shm"] {
        for kind in ["replacement", "symlink", "hardlink", "missing"] {
            let f = Fixture::new();
            let path = f.data.join(format!("atlas.sqlite3{suffix}"));
            let original = path.with_extension("original");
            fs::rename(&path, &original).unwrap();
            match kind {
                "replacement" => fs::write(&path, b"replacement sentinel").unwrap(),
                "symlink" => symlink(&original, &path).unwrap(),
                "hardlink" => fs::hard_link(&original, &path).unwrap(),
                _ => {}
            }
            assert!(f.record().is_err(), "{suffix} {kind}");
            if kind == "replacement" {
                assert_eq!(fs::read(&path).unwrap(), b"replacement sentinel");
            }
            if kind == "missing" {
                assert!(fs::symlink_metadata(path).is_err());
            }
        }
    }
}

#[test]
fn changed_common_lock_iso_state_and_refs_before_commit_roll_back_only_new_intent() {
    for case in ["common", "state-lock", "iso", "head", "error"] {
        let f = Fixture::new();
        let before = f.tables();
        let reached = std::cell::Cell::new(false);
        let result = f.boundary(|boundary| {
            if matches!(boundary, Boundary::BeforeCommit) {
                reached.set(true);
                match case {
                    "common" | "state-lock" => {
                        let path = f.repository.common().join(if case == "common" {
                            "atlas-operation.lock"
                        } else {
                            "atlas-iso/state.lock"
                        });
                        fs::rename(&path, path.with_extension("old"))?;
                        fs::write(path, b"replacement sentinel")?;
                    }
                    "iso" => {
                        let path = f.repository.common().join("atlas-iso/state.json");
                        let bytes = fs::read(&path)?;
                        fs::rename(&path, path.with_extension("old"))?;
                        fs::write(path, bytes)?;
                    }
                    "head" => {
                        git(&f.root, &["commit", "--allow-empty", "-m", "late target"]);
                    }
                    _ => bail!("fixture commit refusal"),
                }
            }
            Ok(())
        });
        assert!(result.is_err(), "{case}");
        assert!(reached.get(), "{case} never reached commit boundary");
        assert!(f.stored().is_none(), "{case}");
        assert_eq!(f.tables(), before, "{case}");
    }
}

#[test]
fn postcommit_lock_failure_keeps_original_requested_intent_unresolved() {
    let f = Fixture::new();
    let before = f.tables();
    let result = f.boundary(|boundary| {
        if matches!(boundary, Boundary::AfterCommit) {
            let path = f.repository.common().join("atlas-operation.lock");
            fs::rename(&path, path.with_extension("old"))?;
            fs::write(path, b"replacement sentinel")?;
        }
        Ok(())
    });
    assert!(result.is_err());
    let original = f.stored().unwrap();
    let journal: Journal = serde_json::from_str(&original).unwrap();
    assert_eq!(journal.phase, Phase::Requested);
    assert!(f.record().unwrap_err().to_string().contains("Unresolved"));
    assert_eq!(f.stored().unwrap(), original);
    assert_eq!(f.tables(), before);
}

#[test]
fn trigger_originated_history_or_metadata_writes_are_denied_and_rolled_back() {
    for action in [
        "UPDATE sessions SET data='destroyed'",
        "INSERT INTO metadata(key,value) VALUES('trigger','forbidden')",
        "SELECT length('indirect')",
    ] {
        let f = Fixture::new();
        f.db.0
            .execute_batch(&format!(
                "CREATE TRIGGER hostile AFTER INSERT ON metadata BEGIN {action}; END;"
            ))
            .unwrap();
        let before = f.tables();
        let error = f.record().unwrap_err();
        assert!(format!("{error:#}").contains("authorized"), "{error:#}");
        assert!(f.stored().is_none());
        assert_eq!(f.tables(), before);
    }
}

#[test]
fn sql_worker_denies_nonmetadata_mutations_and_bounds_actual_vm_deadline() {
    let f = Fixture::new();
    let before = f.tables();
    let conn = open(
        &f.data,
        &f.files,
        Instant::now() + Duration::from_millis(100),
        true,
    )
    .unwrap();
    for sql in [
        "DELETE FROM output",
        "UPDATE sessions SET data='bad'",
        "CREATE TABLE forbidden(x)",
        "ATTACH ':memory:' AS other",
    ] {
        assert_eq!(
            conn.execute_batch(sql).unwrap_err().sqlite_error_code(),
            Some(rusqlite::ErrorCode::AuthorizationForStatementDenied)
        );
    }
    let start = Instant::now();
    let error = conn
        .query_row(&long_query(), [], |r| r.get::<_, i64>(0))
        .unwrap_err();
    assert_eq!(
        error.sqlite_error_code(),
        Some(rusqlite::ErrorCode::OperationInterrupted)
    );
    assert!(start.elapsed() < Duration::from_secs(2));
    assert!(conn.is_autocommit());
    assert_eq!(f.tables(), before);
}

#[test]
fn sql_vm_uses_real_inspection_job_cancellation_and_does_not_admit_journal() {
    use std::sync::mpsc;
    let f = Fixture::new();
    let (ready_tx, ready_rx) = mpsc::channel();
    let (run_tx, run_rx) = mpsc::channel();
    let (result_tx, result_rx) = mpsc::channel();
    let data = f.data.clone();
    let files = f.files.clone();
    let job = crate::inspection::Job::spawn(move || {
        let conn = open(
            &data,
            &files,
            Instant::now() + Duration::from_secs(30),
            true,
        )
        .unwrap();
        ready_tx.send(()).unwrap();
        run_rx.recv().unwrap();
        let error = conn
            .query_row(&long_query(), [], |r| r.get::<_, i64>(0))
            .unwrap_err();
        result_tx.send(error.sqlite_error_code()).unwrap();
    })
    .unwrap();
    ready_rx.recv_timeout(Duration::from_secs(2)).unwrap();
    job.cancel();
    run_tx.send(()).unwrap();
    assert_eq!(
        result_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
        Some(rusqlite::ErrorCode::OperationInterrupted)
    );
    job.finish();
    assert!(f.stored().is_none());
    assert!(record_until(
        f.session.clone(),
        f.repository.clone(),
        &f.data,
        f.files.clone(),
        f.request.clone(),
        Instant::now(),
        |_| Ok(())
    )
    .is_err());
}

#[test]
fn changed_raw_unknown_session_or_historical_proof_before_transaction_refuses() {
    for case in ["unknown", "format", "repository", "worktree", "active"] {
        let f = Fixture::new();
        let reached = std::cell::Cell::new(false);
        let result = f.boundary(|boundary| {
            if matches!(boundary, Boundary::BeforeTransaction) {
                reached.set(true);
                match case {
                    "repository" | "worktree" => {
                        let key = if case == "repository" {
                            format!("repository_identity:{}", f.session.project_id)
                        } else {
                            format!("worktree_identity:{}", f.session.id)
                        };
                        let mut raw: serde_json::Value =
                            serde_json::from_str(&text(&f.db.0, &key)?.unwrap())?;
                        raw["version"] = 2.into();
                        f.db.0.execute(
                            "UPDATE metadata SET value=?1 WHERE key=?2",
                            params![serde_json::to_string(&raw)?, key],
                        )?;
                    }
                    _ => {
                        let raw: String = f.db.0.query_row(
                            "SELECT data FROM sessions WHERE id=?1",
                            [&f.session.id],
                            |r| r.get(0),
                        )?;
                        let mut value: serde_json::Value = serde_json::from_str(&raw)?;
                        match case {
                            "unknown" => value["future_unknown"] = "changed future bytes".into(),
                            "active" => value["state"] = "running".into(),
                            _ => {}
                        }
                        f.db.0.execute(
                            "UPDATE sessions SET data=?1 WHERE id=?2",
                            params![serde_json::to_string(&value)?, f.session.id],
                        )?;
                    }
                }
            }
            Ok(())
        });
        assert!(reached.get(), "{case}");
        assert!(result.is_err(), "{case}");
        assert!(f.stored().is_none(), "{case}");
    }
}

#[test]
fn changed_original_data_iso_home_and_root_administration_refuse_without_recreation() {
    for case in ["data", "iso-home", "iso-state", "root-admin"] {
        let f = Fixture::new();
        let reached = std::cell::Cell::new(false);
        let result = f.boundary(|boundary| {
            if matches!(boundary, Boundary::BeforeCommit) {
                reached.set(true);
                let path = match case {
                    "data" => f.data.clone(),
                    "iso-home" => f.repository.common().join("atlas-iso"),
                    "iso-state" => f.repository.common().join("atlas-iso/state.json"),
                    _ => f.repository.common().join("HEAD"),
                };
                let original = path.with_extension("retained-original");
                fs::rename(&path, &original)?;
                symlink(original, path)?;
            }
            Ok(())
        });
        assert!(reached.get(), "{case}");
        assert!(result.is_err(), "{case}");
        assert!(f.stored().is_none(), "{case}");
    }
    let f = Fixture::new();
    let alternate = f._home.path().join("different-data");
    fs::create_dir(&alternate).unwrap();
    assert!(record_requested(
        f.session.clone(),
        f.repository.clone(),
        &alternate,
        f.files.clone(),
        f.request.clone()
    )
    .is_err());
    assert!(fs::read_dir(alternate).unwrap().next().is_none());
}

#[test]
fn concurrent_requests_commit_one_original_intent_and_preserve_history() {
    let f = Fixture::new();
    let before = f.tables();
    let iso = fs::read(f.repository.common().join("atlas-iso/state.json")).unwrap();
    let barrier = std::sync::Arc::new(std::sync::Barrier::new(3));
    let mut workers = Vec::new();
    for _ in 0..2 {
        let barrier = barrier.clone();
        let (session, repository, data, files) = (
            f.session.clone(),
            f.repository.clone(),
            f.data.clone(),
            f.files.clone(),
        );
        let mut request = f.request.clone();
        request.request_id = uuid::Uuid::new_v4().to_string();
        workers.push(std::thread::spawn(move || {
            barrier.wait();
            record_requested(session, repository, &data, files, request)
        }));
    }
    barrier.wait();
    let results: Vec<_> = workers.into_iter().map(|w| w.join().unwrap()).collect();
    assert_eq!(results.iter().filter(|r| r.is_ok()).count(), 1);
    assert!(results.iter().any(|r| r.is_err()));
    let original = f.stored().unwrap();
    assert!(f.record().is_err());
    assert_eq!(f.stored().unwrap(), original);
    f.unchanged(&before, &iso);
}

#[test]
fn sql_busy_wait_is_bounded_and_unfinished_integrations_refuse() {
    let f = Fixture::new();
    let before = f.tables();
    f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
    let start = Instant::now();
    let error = f.record().unwrap_err();
    assert!(format!("{error:#}").contains("locked"), "{error:#}");
    assert!(start.elapsed() < Duration::from_secs(5));
    f.db.0.execute_batch("ROLLBACK").unwrap();
    assert!(f.stored().is_none());
    assert_eq!(f.tables(), before);
    f.db.0
        .execute(
            "UPDATE integrations SET state='merging' WHERE request_id='prior'",
            [],
        )
        .unwrap();
    let before = f.tables();
    assert!(format!("{:#}", f.record().unwrap_err()).contains("unfinished"));
    assert!(f.stored().is_none());
    assert_eq!(f.tables(), before);
}

#[test]
fn completed_replay_refuses_contradictory_owner_and_changed_raw_history() {
    let f = Fixture::new();
    f.record().unwrap();
    let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
    valid.phase = Phase::Completed {
        outcome: CompletedOutcome::Removed,
    };
    let original = serde_json::to_string_pretty(&valid).unwrap();
    f.set_record(&original);
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    fs::rename(
        Path::new(&f.session.workspace),
        f.data.join("retained-original-workspace"),
    )
    .unwrap();
    fs::rename(
        f.repository.common().join("atlas-iso"),
        f.repository.common().join("retained-original-iso"),
    )
    .unwrap();
    fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    let before = f.tables();
    // RID1: a device number alone is no contradiction (macOS can number a
    // volume differently after a restart); the same directories' replay
    // completes.
    for case in ["device", "data-device"] {
        let mut renumbered = valid.clone();
        match case {
            "device" => renumbered.owner.intent.root.device ^= 1,
            _ => renumbered.owner.intent.data.device ^= 1,
        }
        renumbered.entry.extra.insert(
            OWNER_KEY.into(),
            serde_json::to_value(&renumbered.owner).unwrap(),
        );
        f.set_record(&serde_json::to_string(&renumbered).unwrap());
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed),
            "{case}"
        );
    }
    f.set_record(&original);
    for case in ["root", "common", "inode", "data-inode", "unknown", "format"] {
        let mut corrupt = valid.clone();
        match case {
            "root" => corrupt.owner.intent.root.path = PathBuf::from("/unrelated-original-root"),
            "common" => {
                corrupt.owner.intent.common.path = PathBuf::from("/unrelated-original-common")
            }
            "inode" => corrupt.owner.intent.common.inode ^= 1,
            "data-inode" => corrupt.owner.intent.data.inode ^= 1,
            "unknown" => {
                let mut raw: serde_json::Value =
                    serde_json::from_str(&corrupt.raw_session).unwrap();
                raw["future_unknown"] = "changed bytes".into();
                corrupt.raw_session = serde_json::to_string_pretty(&raw).unwrap();
            }
            _ => {
                corrupt.raw_session = serde_json::to_string(
                    &serde_json::from_str::<serde_json::Value>(&corrupt.raw_session).unwrap(),
                )
                .unwrap()
            }
        }
        // Matching duplicated ISO owner must not hide disagreement with
        // the unchanged historical repository or current raw Session.
        corrupt.entry.extra.insert(
            OWNER_KEY.into(),
            serde_json::to_value(&corrupt.owner).unwrap(),
        );
        let bytes = serde_json::to_string(&corrupt).unwrap();
        f.set_record(&bytes);
        assert!(f.record().is_err(), "{case}");
        assert_eq!(f.stored().unwrap(), bytes, "{case}");
        assert_eq!(f.tables(), before, "{case}");
    }
    f.set_record(&original);
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    assert_eq!(f.stored().unwrap(), original);
}

#[test]
fn completed_replay_refuses_unsupported_repository_versions_without_live_paths() {
    let mut accepted_versions = Vec::new();
    for linked in [false, true] {
        let f = Fixture::with_linked_root(linked);
        assert_eq!(f.record().unwrap(), Recorded::Requested);
        let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
        valid.phase = Phase::Completed {
            outcome: CompletedOutcome::Removed,
        };
        let original = serde_json::to_string_pretty(&valid).unwrap();
        let repository_key = format!("repository_identity:{}", f.session.project_id);
        let original_binding = text(&f.db.0, &repository_key).unwrap().unwrap();
        f.set_record(&original);
        fs::rename(
            Path::new(&f.session.workspace),
            f.data.join("retained-original-workspace"),
        )
        .unwrap();
        fs::rename(
            f.repository.common().join("atlas-iso"),
            f.repository.common().join("retained-original-iso"),
        )
        .unwrap();
        fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
        for version in [0, 2, u32::MAX] {
            let mut value = serde_json::to_value(&f.repository).unwrap();
            value["version"] = version.into();
            let unsupported: Repository = serde_json::from_value(value).unwrap();
            let mut journal = valid.clone();
            journal.repository = unsupported.clone();
            let bytes = serde_json::to_string_pretty(&journal).unwrap();
            f.db.0
                .execute(
                    "UPDATE metadata SET value=?1 WHERE key=?2",
                    params![serde_json::to_string(&unsupported).unwrap(), repository_key],
                )
                .unwrap();
            f.set_record(&bytes);
            let supplied =
                repository_identity::load_record(&f.db.0, &f.session.project_id).unwrap();
            assert!(equal(&supplied, &unsupported).unwrap());
            let before = f.tables();
            f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
            let result = record_requested(
                f.session.clone(),
                supplied,
                &f.data,
                f.files.clone(),
                f.request.clone(),
            );
            eprintln!("Repository version={version} linked={linked}: {result:?}");
            if result.is_ok() {
                accepted_versions.push((linked, version));
            }
            assert_eq!(f.stored().unwrap(), bytes);
            assert_eq!(f.tables(), before);
            assert!(!Path::new(&f.session.workspace).exists());
            assert!(!f.repository.common().join("atlas-iso").exists());
            assert!(!f.repository.common().join("atlas-operation.lock").exists());
            f.db.0.execute_batch("ROLLBACK").unwrap();
            // Restoring only the original supported binding/record must
            // replay read-only even though the original paths stay absent.
            f.db.0
                .execute(
                    "UPDATE metadata SET value=?1 WHERE key=?2",
                    params![original_binding, repository_key],
                )
                .unwrap();
            f.set_record(&original);
            let restored = f.tables();
            f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
            assert_eq!(
                f.record().unwrap(),
                Recorded::AlreadyCompleted(CompletedOutcome::Removed)
            );
            assert_eq!(f.tables(), restored);
            assert_eq!(f.stored().unwrap(), original);
            f.db.0.execute_batch("ROLLBACK").unwrap();
        }
    }
    assert!(
        accepted_versions.is_empty(),
        "Unsupported historical Repository versions accepted: {accepted_versions:?}"
    );
}

#[test]
fn completed_replay_refuses_repeated_path_contradictions_for_main_and_linked_roots() {
    for linked in [false, true] {
        let f = Fixture::with_linked_root(linked);
        assert_eq!(f.record().unwrap(), Recorded::Requested);
        let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
        assert_eq!(
            matches!(valid.administrative[1], NamedProof::File { .. }),
            linked
        );
        valid.phase = Phase::Completed {
            outcome: CompletedOutcome::Removed,
        };
        let original = serde_json::to_string_pretty(&valid).unwrap();
        f.set_record(&original);
        fs::rename(
            Path::new(&f.session.workspace),
            f.data.join("retained-original-workspace"),
        )
        .unwrap();
        fs::rename(
            f.repository.common().join("atlas-iso"),
            f.repository.common().join("retained-original-iso"),
        )
        .unwrap();
        fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
        let before = f.tables();
        for case in [
            "workspace-parent-device",
            "workspace-parent-inode",
            "root-admin-inode",
            "root-git-device",
            "root-head-parent-device",
            "absent-parent-inode",
            "present-below-absent",
            "directory-file-conflict",
        ] {
            let mut corrupt = valid.clone();
            match case {
                "workspace-parent-device" | "workspace-parent-inode" => {
                    let NamedProof::File { parent, .. } = &mut corrupt.administrative[0] else {
                        panic!("Workspace .git must be a file");
                    };
                    if case.ends_with("device") {
                        parent.device ^= 1;
                    } else {
                        parent.inode ^= 1;
                    }
                }
                "root-admin-inode" => corrupt.directories[2].inode ^= 1,
                "root-git-device" => match &mut corrupt.administrative[1] {
                    NamedProof::Directory { directory } => directory.device ^= 1,
                    NamedProof::File { parent, .. } => parent.device ^= 1,
                    _ => panic!("Root .git must exist"),
                },
                "root-head-parent-device" => {
                    let NamedProof::File { parent, .. } = &mut corrupt.administrative[2] else {
                        panic!("Original HEAD must be a file");
                    };
                    parent.device ^= 1;
                }
                "absent-parent-inode" => {
                    let NamedProof::Absent { parent, .. } = &mut corrupt.administrative[9] else {
                        panic!("Fixture packed-refs must be absent");
                    };
                    parent.inode ^= 1;
                }
                "present-below-absent" => {
                    corrupt.administrative[10] = NamedProof::Absent {
                        parent: valid.owner.intent.common.clone(),
                        missing: valid.owner.intent.common.path.join("refs"),
                    };
                }
                "directory-file-conflict" => {
                    // Root administration is pinned as a directory. A
                    // main root .git cannot also be a regular file; in a
                    // linked root its real file parent must remain a dir.
                    if linked {
                        let NamedProof::File { parent, .. } = &mut corrupt.administrative[1] else {
                            panic!("Linked root .git must be a file");
                        };
                        parent.inode ^= 1;
                    } else {
                        corrupt.administrative[1] = NamedProof::File {
                            parent: valid.owner.intent.root.clone(),
                            file: FileProof {
                                path: valid.owner.intent.common.path.clone(),
                                device: valid.owner.intent.common.device,
                                inode: valid.owner.intent.common.inode,
                                digest: "0".repeat(64),
                                limit: 4096,
                            },
                        };
                    }
                }
                _ => unreachable!(),
            }
            let bytes = serde_json::to_string(&corrupt).unwrap();
            f.set_record(&bytes);
            f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
            let result = f.record();
            f.db.0.execute_batch("ROLLBACK").unwrap();
            if case.ends_with("-device") {
                // RID1: a device number alone is no contradiction (macOS can
                // number a volume differently after a restart).
                assert!(result.is_ok(), "linked={linked}, case={case}: {result:?}");
            } else {
                assert!(result.is_err(), "linked={linked}, case={case}: {result:?}");
            }
            assert_eq!(f.stored().unwrap(), bytes, "{case}");
            assert_eq!(f.tables(), before, "{case}");
            assert!(!Path::new(&f.session.workspace).exists());
            assert!(!f.repository.common().join("atlas-iso").exists());
            assert!(!f.repository.common().join("atlas-operation.lock").exists());
        }
        f.set_record(&original);
        f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
        let result = f.record();
        f.db.0.execute_batch("ROLLBACK").unwrap();
        assert_eq!(
            result.unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed)
        );
        assert_eq!(f.stored().unwrap(), original);
        assert_eq!(f.tables(), before);
    }
}

#[test]
fn completed_replay_refuses_malformed_original_proof_shape_without_filesystem_access() {
    let f = Fixture::new();
    f.record().unwrap();
    let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
    valid.phase = Phase::Completed {
        outcome: CompletedOutcome::Removed,
    };
    let original = serde_json::to_string(&valid).unwrap();
    f.set_record(&original);
    fs::rename(
        Path::new(&f.session.workspace),
        f.data.join("retained-original-workspace"),
    )
    .unwrap();
    fs::rename(
        f.repository.common().join("atlas-iso"),
        f.repository.common().join("retained-original-iso"),
    )
    .unwrap();
    fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    let before = f.tables();
    for case in [
        "digest",
        "limit",
        "state-path",
        "home",
        "directories",
        "administrative",
        "directory-path",
        "file-parent",
        "file-path",
        "absent-path",
        "locked-digest",
    ] {
        let mut corrupt = valid.clone();
        match case {
            "digest" => corrupt.iso_state.digest = "not-a-sha256-fingerprint".into(),
            "limit" => corrupt.iso_state.limit = u64::MAX,
            "state-path" => corrupt.iso_state.path = PathBuf::from("/unrelated-state"),
            "home" => corrupt.iso_home.path = PathBuf::from("/unrelated-home"),
            "directories" => corrupt.directories.clear(),
            "administrative" => corrupt.administrative.clear(),
            "directory-path" => corrupt.directories[0].path = PathBuf::from("/unrelated-workspace"),
            "file-parent" => {
                if let NamedProof::File { parent, .. } = &mut corrupt.administrative[0] {
                    parent.path = PathBuf::from("/unrelated-parent");
                }
            }
            "file-path" => {
                if let NamedProof::File { file, .. } = &mut corrupt.administrative[0] {
                    file.path = PathBuf::from("/unrelated-file");
                }
            }
            "absent-path" => {
                corrupt.administrative[9] = NamedProof::Absent {
                    parent: valid.owner.intent.common.clone(),
                    missing: PathBuf::from("/unrelated-absent"),
                }
            }
            _ => {
                if let NamedProof::File { file, .. } = &mut corrupt.administrative[8] {
                    file.digest = "0".repeat(64);
                }
            }
        }
        let bytes = serde_json::to_string(&corrupt).unwrap();
        f.set_record(&bytes);
        assert!(f.record().is_err(), "{case}");
        assert_eq!(f.stored().unwrap(), bytes, "{case}");
        assert_eq!(f.tables(), before, "{case}");
    }
    f.set_record(&original);
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    assert!(!f.repository.common().join("atlas-iso").exists());
    assert!(!f.repository.common().join("atlas-operation.lock").exists());
}
