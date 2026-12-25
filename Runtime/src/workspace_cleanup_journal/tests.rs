use super::*;

fn database(dir: &std::path::Path) -> Database {
    Database::open(&dir.join("atlas.sqlite3")).unwrap()
}
fn note(db: &Database, key: &str, value: &str) {
    db.0.execute(
        "INSERT INTO metadata(key,value) VALUES(?1,?2)",
        [key, value],
    )
    .unwrap();
}

#[test]
fn a_task_deleted_since_leaves_no_record_of_its_cleanup() {
    let dir = tempfile::tempdir().unwrap();
    let db = database(dir.path());
    let id = crate::ids::Uuid::new_v4().to_string();
    note(
        &db,
        &format!("{EARLIER}{id}"),
        r#"{"phase":{"phase":"Deleting"}}"#,
    );
    note(&db, "workspace_cleanupless", "kept");
    settle(&db).unwrap();
    let left: Vec<String> =
        db.0.prepare("SELECT key FROM metadata WHERE key LIKE 'workspace_%'")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
    assert_eq!(left, ["workspace_cleanupless"]);
}
