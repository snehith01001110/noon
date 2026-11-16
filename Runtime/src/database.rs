pub(crate) use crate::copies::validate_transition;
use crate::protocol::{now, OUTPUT_LIMIT};
use anyhow::{bail, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    fs::OpenOptions,
    io::Read,
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
    time::{Duration, Instant},
};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Session {
    pub id: String,
    pub project_id: String,
    pub title: String,
    pub provider: String,
    pub program: String,
    pub args: Vec<String>,
    pub workspace: String,
    pub branch: String,
    pub state: String,
    pub created_at: i64,
    pub exit_code: Option<u32>,
    pub error: Option<String>,
    pub attention: bool,
    #[serde(default)]
    pub archived: bool,
    #[serde(default)]
    pub base_commit: Option<String>,
    #[serde(default)]
    pub draft_id: Option<String>,
    #[serde(default)]
    pub integration: Option<String>,
    #[serde(default)]
    pub agent_state: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub requested_scope: Option<crate::task_scope::Scope>,
    /// Systems selected on the map (SM12); absent for older sessions.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub requested_context: Option<crate::task_context::Context>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effective_prompt: Option<String>,
    /// How many times the agent was resumed in this workspace after it ended
    /// (`session.resume`); absent until the first resume.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub resumes: u32,
    /// AC4: false when the task was started with Noon's tools off (the app's
    /// Settings switch); absent means on. Notes are given either way.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_tools: Option<bool>,
    /// XP6: the task this record is a copy for (`copies`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub copy_of: Option<String>,
    /// PL5: the agent's own options the user chose (model, mode, others), placed
    /// before Noon's; kept for Resume. Absent when none.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub agent_options: Vec<String>,
    /// PL6: the title the agent gave its conversation, and its source (`terminal`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_title_source: Option<String>,
}
fn is_zero(value: &u32) -> bool {
    *value == 0
}
/// The largest stored session record any reader accepts. A launch request
/// fits a 64 KiB frame, so a new record (its instructions, the effective
/// prompt that repeats them with the requested scope and systems, and those
/// objects) stays under about 200 KiB; `session.start` refuses one over
/// `SESSION_START_LIMIT`, leaving room for later errors.
pub const SESSION_RECORD_LIMIT: usize = 512 * 1024;
pub const SESSION_START_LIMIT: usize = 256 * 1024;
/// The largest record that copies a session record: a cleanup journal holds
/// it as an escaped string (at most twice as long), an incomplete annotation
/// as a value, each with at most 64 KiB of identities beside it.
pub const EMBEDDED_RECORD_LIMIT: usize = 2 * SESSION_RECORD_LIMIT + 64 * 1024;
/// How much of a task's instructions the snapshot carries; it is read every
/// second, and instructions reach 32 KiB (RG2). The session record keeps them
/// whole.
pub const SNAPSHOT_INSTRUCTIONS: usize = 4096;
/// A session as the snapshot sends it: longer instructions are cut at a
/// character boundary and marked `instructions_truncated`, and the effective
/// prompt that repeats them is left out.
fn snapshot_session(session: &Session) -> Result<Value> {
    let mut value = serde_json::to_value(session)?;
    if session.title.len() > SNAPSHOT_INSTRUCTIONS {
        let mut end = SNAPSHOT_INSTRUCTIONS;
        while !session.title.is_char_boundary(end) {
            end -= 1;
        }
        value["title"] = json!(session.title[..end]);
        value["instructions_truncated"] = json!(true);
        if let Some(fields) = value.as_object_mut() {
            fields.remove("effective_prompt");
        }
    }
    Ok(value)
}
/// The connection, and each session's retained output size (see `append_output`).
pub struct Database(
    pub Connection,
    std::cell::RefCell<std::collections::HashMap<String, Retained>>,
);
/// A session's retained terminal output: its total size and oldest chunk.
/// Kept in memory so retention costs the same however long the history is.
#[derive(Clone, Copy)]
struct Retained {
    bytes: i64,
    oldest: i64,
}
/// The most output one `session.output` reply carries.
const OUTPUT_PAGE_CHUNKS: usize = 256;
const OUTPUT_PAGE_BYTES: usize = 256 * 1024;
fn wal_checksum(bytes: &[u8], big_endian: bool, state: &mut [u32; 2]) {
    for words in bytes.chunks_exact(8) {
        let word = |bytes: &[u8]| {
            let bytes = bytes.try_into().expect("four-byte WAL word");
            if big_endian {
                u32::from_be_bytes(bytes)
            } else {
                u32::from_le_bytes(bytes)
            }
        };
        state[0] = state[0]
            .wrapping_add(word(&words[..4]))
            .wrapping_add(state[1]);
        state[1] = state[1]
            .wrapping_add(word(&words[4..]))
            .wrapping_add(state[0]);
    }
}

struct WalCommitHint {
    frame: u32,
    pages: u32,
    checksum: [u32; 2],
}

fn wal_commit_hint(path: &Path, header: &[u8; 32]) -> Result<Option<WalCommitHint>> {
    let shm = path.with_file_name(format!(
        "{}-shm",
        path.file_name()
            .context("database filename missing")?
            .to_string_lossy()
    ));
    let mut file = match OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
        .open(shm)
    {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error).context("read retained WAL index; data preserved"),
    };
    if !file.metadata()?.is_file() {
        bail!("Retained WAL index is not regular; data preserved");
    }
    let mut copies = [0; 96];
    if let Err(error) = file.read_exact(&mut copies) {
        if error.kind() == std::io::ErrorKind::UnexpectedEof {
            return Ok(None);
        }
        return Err(error).context("read retained WAL index header; data preserved");
    }
    // SQLite's index is only an optional hint when both native-endian copies
    // agree, their checksum/version match, and they describe this exact epoch.
    let h = &copies[..48];
    let word =
        |bytes: &[u8]| u32::from_ne_bytes(bytes.try_into().expect("four-byte WAL index field"));
    let size = u16::from_ne_bytes(h[14..16].try_into().expect("two-byte WAL index field"));
    let size = if size == 1 { 65536 } else { u32::from(size) };
    let mut checksum = [0, 0];
    wal_checksum(&h[..40], cfg!(target_endian = "big"), &mut checksum);
    if h != &copies[48..]
        || word(&h[..4]) != 3_007_000
        || h[12] != 1
        || h[13] != header[3] & 1
        || h[32..40] != header[16..24]
        || size != u32::from_be_bytes(header[8..12].try_into().expect("WAL page size"))
        || checksum != [word(&h[40..44]), word(&h[44..48])]
    {
        return Ok(None);
    }
    Ok(Some(WalCommitHint {
        frame: word(&h[16..20]),
        pages: word(&h[20..24]),
        checksum: [word(&h[24..28]), word(&h[28..32])],
    }))
}

fn validate_retained_wal(path: &Path) -> Result<()> {
    let wal = path.with_file_name(format!(
        "{}-wal",
        path.file_name()
            .context("database filename missing")?
            .to_string_lossy()
    ));
    let mut file = match OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
        .open(&wal)
    {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error).context("read retained WAL; data preserved"),
    };
    let metadata = file.metadata()?;
    if !metadata.is_file() {
        bail!("Retained WAL is not regular; data preserved");
    }
    if metadata.len() == 0 {
        return Ok(());
    }
    if metadata.len() < 32 {
        bail!("Retained WAL header truncated; data preserved");
    }
    let mut header = [0; 32];
    file.read_exact(&mut header)
        .context("retained WAL header truncated; data preserved")?;
    let word = |bytes: &[u8]| u32::from_be_bytes(bytes.try_into().expect("four-byte WAL field"));
    let magic = word(&header[..4]);
    let page_size = word(&header[8..12]);
    if !matches!(magic, 0x377f0682 | 0x377f0683)
        || word(&header[4..8]) != 3_007_000
        || !(512..=65536).contains(&page_size)
        || !page_size.is_power_of_two()
    {
        bail!("Retained WAL header is invalid or unsupported; data preserved");
    }
    let big_endian = magic & 1 != 0;
    let mut checksum = [0, 0];
    wal_checksum(&header[..24], big_endian, &mut checksum);
    if checksum != [word(&header[24..28]), word(&header[28..32])] {
        bail!("Retained WAL header checksum failed; data preserved");
    }
    // Follow the bundled SQLite WAL format, with at most one 64KiB page in
    // memory and a five-second scan budget. Incomplete crash tails, prior-salt
    // reset tails and same-salt uncommitted rollback tails remain normal.
    // With a usable index, damage before its commit boundary is refused.
    // Without one (the index isn't durable: a power loss while tasks were
    // writing leaves it stale or torn), the WAL ends where SQLite's own
    // recovery ends it, at the first older-salt frame or checksum break, and
    // `quick_check` judges the result after opening.
    let deadline = Instant::now() + Duration::from_secs(5);
    let frame_size = page_size as usize + 24;
    let mut frame = vec![0; frame_size];
    let mut invalid_prefix = false;
    let complete_frames = (metadata.len() - 32) / frame_size as u64;
    let committed = wal_commit_hint(path, &header)?;
    if committed
        .as_ref()
        .is_some_and(|hint| u64::from(hint.frame) > complete_frames)
    {
        bail!("Retained WAL committed frames are missing; data preserved");
    }
    for index in 1..=complete_frames {
        if Instant::now() >= deadline {
            bail!("Retained WAL verification deadline exceeded; data preserved");
        }
        file.read_exact(&mut frame)
            .context("retained WAL changed during verification; data preserved")?;
        if frame[8..16] != header[16..24] {
            if committed
                .as_ref()
                .is_some_and(|hint| index <= u64::from(hint.frame))
            {
                bail!("Retained WAL epoch changed before verified commit boundary; data preserved");
            }
            break;
        }
        invalid_prefix |= word(&frame[..4]) == 0;
        wal_checksum(&frame[..8], big_endian, &mut checksum);
        wal_checksum(&frame[24..], big_endian, &mut checksum);
        invalid_prefix |= checksum != [word(&frame[16..20]), word(&frame[20..24])];
        // Rollback can leave complete same-salt spill frames beyond a smaller
        // later commit. Refuse damage through a complete commit marker, while
        // retaining SQLite's normal discard of an uncommitted trailing suffix.
        if invalid_prefix {
            match &committed {
                None => break,
                Some(hint) if word(&frame[4..8]) != 0 || index <= u64::from(hint.frame) => {
                    bail!("Retained WAL committed-frame checksum failed; data preserved");
                }
                Some(_) => {}
            }
        }
        if let Some(hint) = &committed {
            if index == u64::from(hint.frame)
                && (word(&frame[4..8]) != hint.pages || checksum != hint.checksum)
            {
                bail!("Retained WAL contradicts verified commit boundary; data preserved");
            }
        }
    }
    let named = std::fs::symlink_metadata(wal)?;
    if !named.is_file()
        || named.dev() != metadata.dev()
        || named.ino() != metadata.ino()
        || named.len() != metadata.len()
    {
        bail!("Retained WAL changed during verification; data preserved");
    }
    Ok(())
}

fn has_retained_sidecars(path: &Path) -> Result<bool> {
    for suffix in ["-wal", "-shm"] {
        let sidecar = path.with_file_name(format!(
            "{}{suffix}",
            path.file_name()
                .context("database filename missing")?
                .to_string_lossy()
        ));
        match std::fs::symlink_metadata(sidecar) {
            Ok(metadata) if !metadata.is_file() || metadata.len() > 0 => return Ok(true),
            Ok(_) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => {
                return Err(error)
                    .context("read retained database sidecar metadata; data preserved")
            }
        }
    }
    Ok(false)
}
impl Database {
    /// AC1: a read-only connection for the agents' facts (hooks, the MCP
    /// server), which run beside the runtime and must never write: no WAL,
    /// pragma or migration, no recovery of interrupted sessions, no
    /// `quick_check`. The header is checked as `open` checks it; a missing or
    /// empty database is an error (nothing to read). Waits 1 s for a writer.
    pub fn open_read_only(path: &Path) -> Result<Self> {
        // SQLite's no-follow flag refuses a link anywhere in the path (macOS's
        // /var, /tmp): the folder is resolved, the file itself never followed.
        let folder = path.parent().context("a database path has a folder")?;
        let name = path
            .file_name()
            .context("a database path has a file name")?;
        let path = &std::fs::canonicalize(folder)
            .context("open Noon database read-only")?
            .join(name);
        let mut file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
            .open(path)
            .context("open Noon database read-only")?;
        let metadata = file.metadata()?;
        let mut header = [0; 100];
        if !metadata.is_file()
            || file.read_exact(&mut header).is_err()
            || &header[..16] != b"SQLite format 3\0"
        {
            bail!("Noon database header is invalid or missing");
        }
        drop(file);
        let flags = rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY
            | rusqlite::OpenFlags::SQLITE_OPEN_NOFOLLOW
            | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let conn =
            Connection::open_with_flags(path, flags).context("open Noon database read-only")?;
        conn.busy_timeout(std::time::Duration::from_secs(1))?;
        let version: i64 = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
        if !(1..=5).contains(&version) {
            bail!("database schema {version} isn't one this runtime reads");
        }
        Ok(Self(conn, Default::default()))
    }
    #[cfg(test)]
    pub fn open(path: &Path) -> Result<Self> {
        Ok(Self::open_with(path, false)?.0)
    }
    /// `full_check`: SQLite's `integrity_check`, not `quick_check` (SP6, `database_check`).
    pub fn open_with(path: &Path, full_check: bool) -> Result<(Self, Value)> {
        // A retained WAL can make a corrupt main readable: refuse a bad header before
        // SQLite opens the family. An empty main with no pending WAL is a new database.
        match OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
            .open(path)
        {
            Ok(mut file) => {
                let metadata = file.metadata()?;
                if !metadata.is_file() {
                    bail!("Noon database is not a regular file; data preserved");
                }
                if metadata.len() == 0 {
                    if has_retained_sidecars(path)? {
                        bail!("Noon database header is missing with retained sidecars; data preserved");
                    }
                } else {
                    let mut header = [0; 100];
                    if file.read_exact(&mut header).is_err()
                        || &header[..16] != b"SQLite format 3\0"
                    {
                        bail!("Noon database header is invalid or truncated; data preserved");
                    }
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                if has_retained_sidecars(path)? {
                    bail!("Noon database is missing with retained sidecars; data preserved");
                }
            }
            Err(error) => return Err(error).context("read Noon database header; data preserved"),
        }
        validate_retained_wal(path)?;
        let mut conn = Connection::open(path)
            .context("open Noon database (existing data has not been reset)")?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        let version: i64 = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
        if version > 5 {
            bail!("database schema {version} requires a newer version of Noon; data preserved");
        }
        let check = crate::database_check::run(&conn, full_check)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "FULL")?;
        // Every transaction here may write. A deferred one that has already read gets
        // SQLITE_BUSY at once, without the busy timeout, when it tries to write while
        // another connection (the merge worker, a cleanup) holds the write lock, and
        // the control loop exits on it. IMMEDIATE takes the lock first and waits.
        conn.set_transaction_behavior(rusqlite::TransactionBehavior::Immediate);
        if version == 0 {
            let tx = conn.transaction()?;
            tx.execute_batch("CREATE TABLE projects(id TEXT PRIMARY KEY, name TEXT NOT NULL, path TEXT NOT NULL, common_dir TEXT NOT NULL UNIQUE);
                CREATE TABLE drafts(id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE RESTRICT, title TEXT NOT NULL, provider TEXT NOT NULL, created_at INTEGER NOT NULL);
                CREATE TABLE sessions(id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE RESTRICT, data TEXT NOT NULL);
                CREATE TABLE events(seq INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL REFERENCES sessions(id), at INTEGER NOT NULL, state TEXT NOT NULL, detail TEXT);
                CREATE TABLE output(seq INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL REFERENCES sessions(id), bytes BLOB NOT NULL);
                CREATE INDEX output_session ON output(session_id,seq);
                CREATE TABLE output_status(session_id TEXT PRIMARY KEY REFERENCES sessions(id), dropped_through INTEGER NOT NULL);
                CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                PRAGMA user_version=2;")?;
            tx.commit()?;
        }
        if version == 1 {
            let tx = conn.transaction()?;
            tx.execute_batch("CREATE TABLE output_status(session_id TEXT PRIMARY KEY REFERENCES sessions(id), dropped_through INTEGER NOT NULL); PRAGMA user_version=2;")?;
            tx.commit()?;
        }
        if version < 3 {
            let tx = conn.transaction()?;
            tx.execute_batch("CREATE TABLE graph_configuration(project_id TEXT PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE, revision INTEGER NOT NULL, data TEXT NOT NULL); PRAGMA user_version=3;")?;
            tx.commit()?;
        }
        if version < 4 {
            let tx = conn.transaction()?;
            crate::activity::migrate(&tx)?;
            tx.pragma_update(None, "user_version", 4)?;
            tx.commit()?;
        }
        if version < 5 {
            // G13-B merge journal; additive, existing records are untouched.
            let tx = conn.transaction()?;
            tx.execute_batch(crate::merge::SCHEMA)?;
            tx.pragma_update(None, "user_version", 5)?;
            tx.commit()?;
        }
        crate::merge::migrate(&conn)?;
        // Derived data: a failure leaves the touches as they were, never the
        // database unopened (the transaction rolls back).
        if let Err(error) = crate::presence::catch_up(&conn) {
            diag!("last touches not caught up: {error:#}");
        }
        let db = Self(conn, Default::default());
        for mut session in db.sessions()? {
            if matches!(session.state.as_str(), "preparing" | "running" | "stopping") {
                session.state = "interrupted".into();
                session.error = Some("Noon stopped before observing an exit. Workspace retained; this process will not be automatically restarted.".into());
                session.attention = true;
                session.agent_state = None;
                db.save_session(&session)?;
            }
        }
        Ok((db, check))
    }
    pub fn sessions(&self) -> Result<Vec<Session>> {
        let mut stmt = self
            .0
            .prepare("SELECT data FROM sessions ORDER BY rowid DESC")?;
        let mut values = Vec::new();
        for row in stmt.query_map([], |row| row.get::<_, String>(0))? {
            values.push(
                serde_json::from_str(&row?).context("invalid session record; data preserved")?,
            );
        }
        Ok(values)
    }
    pub fn session(&self, id: &str) -> Result<Session> {
        let data: String = self
            .0
            .query_row("SELECT data FROM sessions WHERE id=?1", [id], |r| r.get(0))
            .context("unknown session")?;
        Ok(serde_json::from_str(&data)?)
    }
    pub fn save_session(&self, session: &Session) -> Result<()> {
        self.save_session_binding(session, None, false)
    }
    /// Commit the worker's historical identity and creation baseline together.
    pub fn save_prepared_session(
        &self,
        session: &Session,
        worktree: &crate::repository_identity::Worktree,
    ) -> Result<()> {
        if session.state != "preparing"
            || session.base_commit.is_none()
            || !worktree.agrees(
                Path::new(&session.workspace),
                &format!("refs/heads/{}", session.branch),
            )
        {
            bail!("Prepared workspace identity contradicts session; artifacts retained");
        }
        self.save_session_binding(session, Some(worktree), false)
    }
    /// An ended task whose agent starts again in its retained workspace. The
    /// caller proved the workspace's identity and ownership unchanged.
    pub fn save_resumed_session(&self, session: &Session) -> Result<()> {
        if session.state != "running" || session.base_commit.is_none() {
            bail!("A resumed task must be running in its prepared workspace");
        }
        self.save_session_binding(session, None, true)
    }
    fn save_session_binding(
        &self,
        session: &Session,
        worktree: Option<&crate::repository_identity::Worktree>,
        resume: bool,
    ) -> Result<()> {
        let tx = self.0.unchecked_transaction()?;
        if let Some(worktree) = worktree {
            tx.execute(
                "INSERT INTO metadata(key,value) VALUES(?1,?2)",
                params![
                    format!("worktree_identity:{}", session.id),
                    serde_json::to_string(worktree)?
                ],
            )
            .context("Cannot persist workspace identity; existing proof and files retained")?;
        }
        let previous: Option<String> = tx
            .query_row(
                "SELECT data FROM sessions WHERE id=?1",
                [&session.id],
                |r| r.get(0),
            )
            .optional()?;
        let old: Option<Session> = previous.map(|s| serde_json::from_str(&s)).transpose()?;
        let old_state = old.as_ref().map(|s| s.state.as_str());
        if resume {
            if !matches!(old_state, Some("stopped" | "exited" | "interrupted")) {
                bail!("Only a stopped or interrupted task can be resumed");
            }
        } else {
            validate_transition(old_state, &session.state)?;
        }
        tx.execute("INSERT INTO sessions(id,project_id,data) VALUES(?1,?2,?3) ON CONFLICT(id) DO UPDATE SET data=excluded.data",
            params![session.id,session.project_id,serde_json::to_string(session)?])?;
        crate::copies::mirror(&tx, session, resume)?;
        tx.execute(
            "INSERT INTO events(session_id,at,state,detail) VALUES(?1,?2,?3,?4)",
            params![session.id, now(), session.state, session.error],
        )?;
        let observation = |kind: &str, source: &str, value: &str| crate::activity::Observation {
            session_id: session.id.clone(),
            project_id: session.project_id.clone(),
            at: now(),
            kind: kind.into(),
            source: source.into(),
            value: value.into(),
            ..Default::default()
        };
        // XP6: a copy has no process; only its task's state is journaled.
        if old.as_ref().map(|s| &s.state) != Some(&session.state)
            && !crate::copies::is_copy(session)
        {
            crate::activity::append(
                &tx,
                &observation("process_state", "runtime", &session.state),
            )?;
        }
        if matches!(
            session.integration.as_deref(),
            Some("claude_hooks" | "codex_hooks")
        ) && session.state == "running"
            && old.as_ref().and_then(|s| s.agent_state.as_ref()) != session.agent_state.as_ref()
        {
            if let Some(state) = session
                .agent_state
                .as_deref()
                .filter(|s| *s != "connecting")
            {
                crate::activity::append(
                    &tx,
                    &observation(
                        "provider_state",
                        session.integration.as_deref().unwrap(),
                        state,
                    ),
                )?;
            }
        }
        if session.error.is_some()
            && old.as_ref().and_then(|s| s.error.as_ref()) != session.error.as_ref()
        {
            crate::activity::append(&tx, &observation("session_error", "runtime", "reported"))?;
        }
        tx.commit()?;
        Ok(())
    }
    /// Delete a finished task's record and history for good (CL5). The caller
    /// proves its workspace and Git bookkeeping were removed by cleanup. A
    /// removed project whose last task this was leaves the database too.
    #[cfg(test)]
    pub fn delete_session(&self, id: &str) -> Result<()> {
        self.delete_sessions(&[id])
    }
    /// XP7: a task and its copies in one transaction, all or nothing.
    pub fn delete_sessions(&self, ids: &[&str]) -> Result<()> {
        let tx = self.0.unchecked_transaction()?;
        for id in ids {
            self.delete_one(&tx, id)?;
        }
        Ok(tx.commit()?)
    }
    fn delete_one(&self, tx: &rusqlite::Transaction, id: &str) -> Result<()> {
        let session = self.session(id)?;
        if !matches!(
            session.state.as_str(),
            "stopped" | "exited" | "failed" | "interrupted"
        ) {
            anyhow::bail!("Stop the task before deleting it");
        }
        let unfinished: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM integrations WHERE session_id=?1 AND state IN ('requested','merging'))",
            [id],
            |r| r.get(0),
        )?;
        if unfinished {
            anyhow::bail!("A merge of this task is still finishing; delete it afterwards");
        }
        for table in [
            "events",
            "output",
            "output_status",
            "activity",
            "integrations",
        ] {
            tx.execute(&format!("DELETE FROM {table} WHERE session_id=?1"), [id])?;
        }
        crate::presence::forget(tx, id)?;
        crate::outside::forget(tx, id)?;
        for prefix in [
            "workspace_cleanup",
            "worktree_identity",
            "workspace_adoption",
            "workspace_incomplete",
            "workspace_reconciliation",
        ] {
            tx.execute(
                "DELETE FROM metadata WHERE key=?1",
                [format!("{prefix}:{id}")],
            )?;
        }
        tx.execute("DELETE FROM sessions WHERE id=?1", [id])?;
        // The draft it was started from goes too, unless another task still
        // refers to it; otherwise the task would come back as a draft.
        if let Some(draft) = &session.draft_id {
            let shared = self
                .sessions()?
                .iter()
                .any(|other| other.id != session.id && other.draft_id.as_ref() == Some(draft));
            if !shared {
                tx.execute("DELETE FROM drafts WHERE id=?1", [draft])?;
                tx.execute(
                    "DELETE FROM metadata WHERE key IN (?1,?2)",
                    [
                        format!("draft_scope:{draft}"),
                        format!("draft_context:{draft}"),
                    ],
                )?;
            }
        }
        let project = &session.project_id;
        let retired: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM metadata WHERE key=?1) \
             AND NOT EXISTS(SELECT 1 FROM sessions WHERE project_id=?2) \
             AND NOT EXISTS(SELECT 1 FROM drafts WHERE project_id=?2)",
            rusqlite::params![format!("removed_project:{project}"), project],
            |r| r.get(0),
        )?;
        if retired {
            tx.execute("DELETE FROM projects WHERE id=?1", [project])?;
            tx.execute(
                "DELETE FROM metadata WHERE key IN (?1,?2)",
                [
                    format!("repository_identity:{project}"),
                    format!("removed_project:{project}"),
                ],
            )?;
        }
        Ok(())
    }

    /// Remove a project from the workspace without deleting retained ISO files or history.
    pub fn remove_project(&self, id: &str) -> Result<()> {
        let tx = self.0.unchecked_transaction()?;
        let sessions = self.sessions()?;
        let owned: Vec<_> = sessions
            .into_iter()
            .filter(|s| s.project_id == id)
            .collect();
        if owned
            .iter()
            .any(|s| matches!(s.state.as_str(), "preparing" | "running" | "stopping"))
        {
            anyhow::bail!(
                "This project has running tasks. Stop or remove them before removing the project."
            );
        }
        let has_drafts: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM drafts WHERE project_id=?1)",
            [id],
            |r| r.get(0),
        )?;
        if owned.is_empty() && !has_drafts {
            tx.execute("DELETE FROM projects WHERE id=?1", [id])?;
            tx.execute(
                "DELETE FROM metadata WHERE key IN (?1,?2)",
                [
                    format!("repository_identity:{id}"),
                    format!("removed_project:{id}"),
                ],
            )?;
            tx.commit()?;
            return Ok(());
        }
        for mut session in owned {
            session.archived = true;
            session.attention = false;
            tx.execute(
                "UPDATE sessions SET data=?2 WHERE id=?1",
                rusqlite::params![session.id, serde_json::to_string(&session)?],
            )?;
        }
        tx.execute(
            "INSERT OR REPLACE INTO metadata(key,value) VALUES(?1,'removed')",
            [format!("removed_project:{id}")],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn require_visible_project(&self, id: &str) -> Result<()> {
        let visible: bool = self.0.query_row("SELECT EXISTS(SELECT 1 FROM projects WHERE id=?1 AND NOT EXISTS(SELECT 1 FROM metadata WHERE key='removed_project:' || projects.id))", [id], |r| r.get(0))?;
        anyhow::ensure!(visible, "Add this project to Noon before starting a task.");
        Ok(())
    }

    pub fn snapshot(&self) -> Result<Value> {
        let sessions = self.sessions()?;
        // A draft a task started from can't start another (`session.start`) and
        // the app doesn't list it, so only drafts that can still launch are sent.
        let launched: std::collections::HashSet<&str> = sessions
            .iter()
            .filter(|s| !matches!(s.state.as_str(), "failed" | "interrupted"))
            .filter_map(|s| s.draft_id.as_deref())
            .collect();
        let mut stmt = self
            .0
            .prepare("SELECT id,name,path,NOT EXISTS(SELECT 1 FROM metadata WHERE key='repository_identity:' || projects.id) FROM projects WHERE NOT EXISTS(SELECT 1 FROM metadata WHERE key='removed_project:' || projects.id) ORDER BY rowid")?;
        let projects: Vec<Value> = stmt.query_map([], |r| Ok(json!({"id":r.get::<_,String>(0)?,"name":r.get::<_,String>(1)?,"path":r.get::<_,String>(2)?,"requires_folder_confirmation":r.get::<_,bool>(3)?})))?.collect::<Result<_,_>>()?;
        let mut stmt = self.0.prepare(
            "SELECT id,project_id,title,provider,created_at FROM drafts WHERE NOT EXISTS(SELECT 1 FROM metadata WHERE key='removed_project:' || drafts.project_id) ORDER BY created_at DESC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, i64>(4)?,
            ))
        })?;
        let mut drafts = Vec::new();
        for row in rows {
            let (id, project, title, provider, created) = row?;
            if launched.contains(id.as_str()) {
                continue;
            }
            let mut draft = json!({"id":id,"project_id":project,"title":title,"provider":provider,"created_at":created});
            if let Some(scope) = self.draft_scope(&id)? {
                draft["requested_scope"] = serde_json::to_value(scope)?;
            }
            if let Some(context) = self.draft_context(&id)? {
                draft["requested_context"] = serde_json::to_value(context)?;
            }
            drafts.push(draft);
        }
        // Each task's last touched file (AG-R2), whatever the journal still holds.
        let mut touches = crate::presence::all(&self.0)?;
        let last_touches: serde_json::Map<String, Value> = sessions
            .iter()
            .filter_map(|s| touches.remove(&s.id).map(|t| (s.id.clone(), json!(t))))
            .collect();
        // N10: each task's work in another checkout of the repository.
        let mut elsewhere = crate::outside::all(&self.0)?;
        let outside: serde_json::Map<String, Value> = sessions
            .iter()
            .filter_map(|s| elsewhere.remove(&s.id).map(|o| (s.id.clone(), json!(o))))
            .collect();
        Ok(json!({"projects":projects,"drafts":drafts,
            "sessions":sessions.iter().map(snapshot_session).collect::<Result<Vec<_>>>()?,
            "last_touches":last_touches,
            "outside":outside,
            "integrations":crate::merge::recent(&self.0)?,
            "integrated":crate::merge::integrated(&self.0)?}))
    }
    pub fn draft_context(&self, id: &str) -> Result<Option<crate::task_context::Context>> {
        let data: Option<String> = self
            .0
            .query_row(
                "SELECT value FROM metadata WHERE key=?1",
                [format!("draft_context:{id}")],
                |r| r.get(0),
            )
            .optional()?;
        data.map(|value| {
            serde_json::from_str(&value).context("Invalid saved task context; data preserved")
        })
        .transpose()
    }

    pub fn draft_scope(&self, id: &str) -> Result<Option<crate::task_scope::Scope>> {
        let data: Option<String> = self
            .0
            .query_row(
                "SELECT value FROM metadata WHERE key=?1",
                [format!("draft_scope:{id}")],
                |r| r.get(0),
            )
            .optional()?;
        data.map(|value| {
            serde_json::from_str(&value).context("Invalid saved task scope; data preserved")
        })
        .transpose()
    }

    pub fn append_output(&self, id: &str, bytes: &[u8]) -> Result<()> {
        let tx = self.0.unchecked_transaction()?;
        // Retain the newest 1 MiB per session. Byte cursors make any gap explicit.
        // The running total is trusted only while the session's oldest chunk is
        // the one it was computed for; otherwise it is recomputed once.
        let oldest: Option<i64> = tx.query_row(
            "SELECT min(seq) FROM output WHERE session_id=?1",
            [id],
            |r| r.get(0),
        )?;
        let known = self.1.borrow().get(id).copied();
        let mut retained = match (known, oldest) {
            (Some(known), Some(oldest)) if known.oldest == oldest => known,
            (_, Some(oldest)) => Retained {
                bytes: tx.query_row(
                    "SELECT coalesce(sum(length(bytes)),0) FROM output WHERE session_id=?1",
                    [id],
                    |r| r.get(0),
                )?,
                oldest,
            },
            (_, None) => Retained {
                bytes: 0,
                oldest: 0,
            },
        };
        tx.execute(
            "INSERT INTO output(session_id,bytes) VALUES(?1,?2)",
            params![id, bytes],
        )?;
        if oldest.is_none() {
            retained.oldest = tx.last_insert_rowid();
        }
        retained.bytes += bytes.len() as i64;
        let mut cutoff = None;
        while retained.bytes > OUTPUT_LIMIT {
            let mut stmt = tx.prepare_cached(
                "SELECT seq,length(bytes) FROM output WHERE session_id=?1 AND seq>=?2 ORDER BY seq LIMIT 64",
            )?;
            let rows: Vec<(i64, i64)> = stmt
                .query_map(params![id, retained.oldest], |r| Ok((r.get(0)?, r.get(1)?)))?
                .collect::<Result<_, _>>()?;
            if rows.is_empty() {
                break;
            }
            for (seq, length) in rows {
                if retained.bytes <= OUTPUT_LIMIT {
                    break;
                }
                retained.bytes -= length;
                retained.oldest = seq + 1;
                cutoff = Some(seq);
            }
        }
        if let Some(cutoff) = cutoff {
            tx.execute(
                "DELETE FROM output WHERE session_id=?1 AND seq<=?2",
                params![id, cutoff],
            )?;
            tx.execute("INSERT INTO output_status(session_id,dropped_through) VALUES(?1,?2) ON CONFLICT(session_id) DO UPDATE SET dropped_through=excluded.dropped_through", params![id,cutoff])?;
            // The next chunk's seq is the true oldest; `seq + 1` above is a lower bound.
            retained.oldest = tx.query_row(
                "SELECT coalesce(min(seq),0) FROM output WHERE session_id=?1",
                [id],
                |r| r.get(0),
            )?;
        }
        tx.commit()?;
        self.1.borrow_mut().insert(id.to_owned(), retained);
        Ok(())
    }
    pub fn output(&self, id: &str, after: i64) -> Result<Value> {
        use base64::Engine;
        self.session(id)?;
        let first: Option<i64> = self.0.query_row(
            "SELECT min(seq) FROM output WHERE session_id=?1",
            [id],
            |r| r.get(0),
        )?;
        // A page ends at 256 chunks or once 256 KiB is reached; `more` says
        // whether later output is already stored, so a reader can continue at once.
        let mut stmt = self.0.prepare(
            "SELECT seq,bytes FROM output WHERE session_id=?1 AND seq>?2 ORDER BY seq LIMIT ?3",
        )?;
        let mut rows = stmt.query(params![id, after, OUTPUT_PAGE_CHUNKS as i64 + 1])?;
        let mut chunks = Vec::new();
        let mut size = 0;
        let mut more = false;
        while let Some(row) = rows.next()? {
            if chunks.len() == OUTPUT_PAGE_CHUNKS || size >= OUTPUT_PAGE_BYTES {
                more = true;
                break;
            }
            let bytes: Vec<u8> = row.get(1)?;
            size += bytes.len();
            chunks.push(json!({"seq":row.get::<_,i64>(0)?,"data":base64::engine::general_purpose::STANDARD.encode(bytes)}));
        }
        let dropped: i64 = self
            .0
            .query_row(
                "SELECT dropped_through FROM output_status WHERE session_id=?1",
                [id],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or(0);
        Ok(
            json!({"chunks":chunks,"first_available":first,"retention_bytes":OUTPUT_LIMIT,"truncated":after<dropped,"more":more}),
        )
    }
}

/// Lifecycle changes are validated inside the same transaction as the journal entry.
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn terminal_states_cannot_restart() {
        for state in ["exited", "stopped", "failed", "interrupted"] {
            assert!(validate_transition(Some(state), "running").is_err());
            assert!(validate_transition(Some(state), state).is_ok());
        }
        assert!(validate_transition(None, "running").is_err());
        assert!(validate_transition(Some("running"), "preparing").is_err());
        assert!(validate_transition(Some("preparing"), "running").is_ok());
        assert!(validate_transition(Some("stopping"), "exited").is_ok());
    }

    fn output_fixture(dir: &Path) -> Database {
        let db = Database::open(&dir.join("state.sqlite3")).unwrap();
        db.0.execute(
            "INSERT INTO projects VALUES('p','fixture','/fixture','/fixture/.git')",
            [],
        )
        .unwrap();
        let session: Session = serde_json::from_value(json!({"id":"s","project_id":"p","title":"fixture","provider":"generic","program":"/bin/sh","args":[],"workspace":"/fixture/workspace","branch":"atlas/s","state":"preparing","created_at":1,"attention":false})).unwrap();
        db.save_session(&session).unwrap();
        db
    }
    /// The newest chunks whose total fits the limit, as the window query kept them.
    fn expected_retained(all: &[(i64, usize)]) -> Vec<i64> {
        let mut total = 0;
        let mut kept: Vec<i64> = all
            .iter()
            .rev()
            .take_while(|(_, length)| {
                total += *length as i64;
                total <= OUTPUT_LIMIT
            })
            .map(|(seq, _)| *seq)
            .collect();
        kept.reverse();
        kept
    }
    fn retained(db: &Database) -> Vec<i64> {
        let mut stmt =
            db.0.prepare("SELECT seq FROM output WHERE session_id='s' ORDER BY seq")
                .unwrap();
        stmt.query_map([], |r| r.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap()
    }

    #[test]
    fn output_retention_keeps_the_newest_mebibyte_across_reopen_and_removal() {
        let dir = tempfile::tempdir().unwrap();
        let mut db = output_fixture(dir.path());
        let mut all = Vec::new();
        let mut state = 7u64;
        for round in 0..3000 {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            let length = 1 + (state >> 33) as usize % if round % 97 == 0 { 70_000 } else { 900 };
            db.append_output("s", &vec![b'x'; length]).unwrap();
            all.push((db.0.last_insert_rowid(), length));
            if round == 1500 {
                // A restart forgets the running total; it is recomputed once.
                drop(db);
                db = Database::open(&dir.path().join("state.sqlite3")).unwrap();
            }
        }
        let kept = expected_retained(&all);
        assert_eq!(retained(&db), kept);
        let dropped: i64 =
            db.0.query_row(
                "SELECT dropped_through FROM output_status WHERE session_id='s'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(dropped, kept[0] - 1);
        // Output removed behind its back (a deleted history) is noticed.
        db.0.execute("DELETE FROM output WHERE session_id='s'", [])
            .unwrap();
        db.append_output("s", b"after").unwrap();
        assert_eq!(retained(&db).len(), 1);
        let page = db.output("s", 0).unwrap();
        assert_eq!(page["chunks"].as_array().unwrap().len(), 1);
        assert_eq!(page["more"], json!(false));
    }

    #[test]
    fn small_chunk_appends_cost_the_same_however_long_the_history() {
        let dir = tempfile::tempdir().unwrap();
        let db = output_fixture(dir.path());
        db.0.pragma_update(None, "synchronous", "OFF").unwrap();
        let chunk = [b'y'; 60];
        let time = |count: usize| {
            let start = std::time::Instant::now();
            for _ in 0..count {
                db.append_output("s", &chunk).unwrap();
            }
            start.elapsed()
        };
        let first = time(1000);
        time(20_000);
        let last = time(1000);
        // The window query this replaced took ~18 ms per append at this size.
        assert!(
            last < first * 4 + std::time::Duration::from_millis(250),
            "first {first:?}, last {last:?}"
        );
        assert!(retained(&db).len() < 20_000);
    }

    #[test]
    fn output_pages_are_bounded_and_say_when_more_is_stored() {
        let dir = tempfile::tempdir().unwrap();
        let db = output_fixture(dir.path());
        for _ in 0..300 {
            db.append_output("s", &[b'z'; 100]).unwrap();
        }
        let page = db.output("s", 0).unwrap();
        assert_eq!(page["chunks"].as_array().unwrap().len(), OUTPUT_PAGE_CHUNKS);
        assert_eq!(page["more"], json!(true));
        let last = page["chunks"][OUTPUT_PAGE_CHUNKS - 1]["seq"]
            .as_i64()
            .unwrap();
        let rest = db.output("s", last).unwrap();
        assert_eq!(
            rest["chunks"].as_array().unwrap().len(),
            300 - OUTPUT_PAGE_CHUNKS
        );
        assert_eq!(rest["more"], json!(false));
        for _ in 0..8 {
            db.append_output("s", &[b'w'; 60 * 1024]).unwrap();
        }
        let big = db
            .output("s", rest["chunks"][43]["seq"].as_i64().unwrap())
            .unwrap();
        let bytes: usize = big["chunks"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| c["data"].as_str().unwrap().len() * 3 / 4)
            .sum();
        assert!(bytes <= OUTPUT_PAGE_BYTES + 60 * 1024, "{bytes}");
        assert_eq!(big["more"], json!(true));
    }

    /// A transaction that reads, then writes while another connection holds
    /// the write lock, waits for it instead of failing with "database is
    /// locked" (the runtime exit found in AC6's research, under a merge).
    #[test]
    fn a_transaction_that_reads_then_writes_waits_for_another_writer() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("atlas.sqlite3");
        let db = Database::open(&path).unwrap();
        let other = Connection::open(&path).unwrap();
        other
            .busy_timeout(std::time::Duration::from_secs(5))
            .unwrap();
        let (held, wait) = std::sync::mpsc::channel();
        let writer = std::thread::spawn(move || {
            other
                .execute_batch("BEGIN IMMEDIATE; INSERT INTO metadata(key,value) VALUES('w','1');")
                .unwrap();
            held.send(()).unwrap();
            std::thread::sleep(std::time::Duration::from_millis(300));
            other.execute_batch("COMMIT").unwrap();
        });
        wait.recv().unwrap();
        let start = std::time::Instant::now();
        let tx = db.0.unchecked_transaction().unwrap();
        let count: i64 = tx
            .query_row("SELECT count(*) FROM metadata", [], |r| r.get(0))
            .unwrap();
        tx.execute(
            "INSERT INTO metadata(key,value) VALUES('r',?1)",
            params![count.to_string()],
        )
        .unwrap();
        tx.commit().unwrap();
        writer.join().unwrap();
        assert!(start.elapsed() >= std::time::Duration::from_millis(200));
        let seen: String =
            db.0.query_row("SELECT value FROM metadata WHERE key='r'", [], |r| r.get(0))
                .unwrap();
        // It started after the other writer committed, so it read its row.
        let before: i64 =
            db.0.query_row("SELECT count(*) FROM metadata WHERE key<>'r'", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(seen, before.to_string());
    }
}
