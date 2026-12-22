use super::*;

#[test]
fn carried_administration_refuses_index_edits_and_new_operation_markers() {
    let directory = tempfile::tempdir().unwrap();
    let index = directory.path().join("index");
    fs::write(&index, b"original index").unwrap();
    let proof = AdministrativeProof {
        evidence: BTreeMap::from([(
            index.clone(),
            Some(stat(&fs::symlink_metadata(&index).unwrap())),
        )]),
        operation_directories: vec![directory.path().to_owned()],
        deadline: Instant::now() + Duration::from_secs(30),
    };
    proof.validate().unwrap();
    fs::write(directory.path().join("MERGE_HEAD"), b"new operation").unwrap();
    assert!(proof.validate().is_err());
    fs::remove_file(directory.path().join("MERGE_HEAD")).unwrap();
    proof.validate().unwrap();
    fs::write(&index, b"different index").unwrap();
    assert!(proof.validate().is_err());
}

#[test]
fn carried_administration_refuses_new_configuration_sources() {
    let directory = tempfile::tempdir().unwrap();
    let config = directory.path().join("config.worktree");
    let proof = AdministrativeProof {
        evidence: BTreeMap::from([(config.clone(), None)]),
        operation_directories: vec![directory.path().to_owned()],
        deadline: Instant::now() + Duration::from_secs(30),
    };
    proof.validate().unwrap();
    fs::write(config, b"[filter]\n").unwrap();
    assert!(proof.validate().is_err());
}

const LONG_QUERY: &str = "WITH RECURSIVE many(x) AS (VALUES(0) UNION ALL \
    SELECT x+1 FROM many WHERE x<1000000000) SELECT sum(x) FROM many";

#[test]
fn sqlite_vm_deadline_interrupts_work_and_retains_the_connection() {
    let conn = Connection::open_in_memory().unwrap();
    let started = Instant::now();
    bound_sqlite_reads(&conn, started + Duration::from_millis(100)).unwrap();
    assert_eq!(
        conn.query_row("SELECT 7", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        7
    );
    let error = conn
        .query_row(LONG_QUERY, [], |r| r.get::<_, i64>(0))
        .unwrap_err();
    assert_eq!(
        error.sqlite_error_code(),
        Some(rusqlite::ErrorCode::OperationInterrupted)
    );
    assert!(started.elapsed() < Duration::from_secs(2));
    assert!(conn.is_autocommit());
}

#[test]
fn sqlite_vm_observes_the_actual_inspection_job_cancellation() {
    use std::sync::mpsc;
    let (ready_tx, ready_rx) = mpsc::channel();
    let (run_tx, run_rx) = mpsc::channel();
    let (result_tx, result_rx) = mpsc::channel();
    let job = crate::inspection::Job::spawn(move || {
        let conn = Connection::open_in_memory().unwrap();
        bound_sqlite_reads(&conn, Instant::now() + Duration::from_secs(30)).unwrap();
        ready_tx.send(()).unwrap();
        run_rx.recv().unwrap();
        let error = conn
            .query_row(LONG_QUERY, [], |r| r.get::<_, i64>(0))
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
}
