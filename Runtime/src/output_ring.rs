//! TP1: terminal output served from memory, stored a tick later.
//!
//! A task's output used to be committed (with an fsync) before anyone could
//! read it, on the control loop, so every echo waited for the disk. Now each
//! batch of a task's output becomes a chunk in that task's ring, the newest
//! 1 MiB as the database keeps, and `session.output` reads the ring while it
//! exists. A tick later all tasks' new chunks are stored in one relaxed
//! transaction (`crate::durability`), with the retention the ring applied.
//!
//! `seq` stays one counter for all tasks, as the table's AUTOINCREMENT key:
//! the runtime reserves numbers ahead in `sqlite_sequence` (durably) and hands
//! them out from memory, so a number served and lost in a crash is never
//! given to other output after it, by this runtime or an older one. Rings are
//! created on a task's first output (loaded from the database, after a
//! resume) and dropped once their task has ended and every chunk is stored;
//! a task without a ring is read from the database as before.
use crate::durability::Relaxed;
use crate::protocol::OUTPUT_LIMIT;
use anyhow::{Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::{HashMap, VecDeque};
use std::time::{Duration, Instant};

/// Numbers reserved ahead in `sqlite_sequence`; renewed at half.
const RESERVE: i64 = 1 << 20;
/// How often new chunks are stored.
pub const STORE_EVERY: Duration = Duration::from_millis(200);
/// The most output one `session.output` reply carries (as `Database::output`).
const PAGE_CHUNKS: usize = 256;
pub(crate) const PAGE_BYTES: usize = 256 * 1024;
pub const MAX_TAIL_BYTES: usize = 64 * 1024;
const LIVE_CHUNK_BYTES: usize = 12 * 1024;
const CATCH_UP_PREVIEW_THRESHOLD: usize = 32 * 1024;

/// Pick a suffix of whole chunks. Keep the newest chunk even if an older
/// runtime stored it in a single batch wider than the requested tail.
pub fn tail_start(chunks: impl IntoIterator<Item = (i64, usize)>, limit: usize) -> Option<i64> {
    let mut from = None;
    let mut size = 0;
    for (seq, bytes) in chunks.into_iter().take(PAGE_CHUNKS) {
        if from.is_some() && size + bytes > limit {
            break;
        }
        from = Some(seq);
        size += bytes;
    }
    from
}

/// A regular tail always returns whole chunks. For a first paint, split an
/// oversized newest chunk in the reply only. Its cursor and stored bytes stay
/// intact for a later history read.
pub(crate) fn compact_tail(mut page: Value, limit: usize) -> Result<Value> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    let Some(encoded) = page["chunks"][0]["data"].as_str() else {
        return Ok(page);
    };
    if encoded.len() < limit.div_ceil(3) * 4 {
        return Ok(page);
    }
    let bytes = STANDARD.decode(encoded)?;
    if bytes.len() > limit {
        let start = bytes.len() - limit;
        // If the cut falls inside one UTF-8 character, start at the next one.
        let boundary = (start..bytes.len().min(start + 4))
            .find(|&index| bytes[index] & 0xc0 != 0x80)
            .unwrap_or(start);
        page["chunks"][0]["data"] = json!(STANDARD.encode(&bytes[boundary..]));
        page["omitted_prefix_bytes"] = json!(boundary);
    }
    Ok(page)
}

struct Chunk {
    seq: i64,
    data: Vec<u8>,
    stored: bool,
}

#[derive(Default)]
struct Ring {
    chunks: VecDeque<Chunk>,
    bytes: i64,
    /// The newest `seq` retention dropped (as `output_status`).
    dropped_through: i64,
    unstored: usize,
}

impl Ring {
    fn load(connection: &Connection, id: &str) -> Result<Self> {
        let mut ring = Ring {
            dropped_through: connection
                .query_row(
                    "SELECT dropped_through FROM output_status WHERE session_id=?1",
                    [id],
                    |r| r.get(0),
                )
                .optional()?
                .unwrap_or(0),
            ..Default::default()
        };
        let mut statement =
            connection.prepare("SELECT seq,bytes FROM output WHERE session_id=?1 ORDER BY seq")?;
        let rows = statement.query_map([id], |r| Ok((r.get(0)?, r.get::<_, Vec<u8>>(1)?)))?;
        for row in rows {
            let (seq, data) = row?;
            ring.bytes += data.len() as i64;
            ring.chunks.push_back(Chunk {
                seq,
                data,
                stored: true,
            });
        }
        ring.trim();
        Ok(ring)
    }

    /// Keeps the newest 1 MiB, as `append_output` did: the oldest chunks go
    /// while the rest is over the limit.
    fn trim(&mut self) {
        while self.bytes > OUTPUT_LIMIT && self.chunks.len() > 1 {
            let chunk = self.chunks.pop_front().expect("more than one chunk");
            self.bytes -= chunk.data.len() as i64;
            self.dropped_through = self.dropped_through.max(chunk.seq);
            if !chunk.stored {
                self.unstored -= 1;
            }
        }
    }

    fn page(&self, after: i64) -> Value {
        self.bounded_page(after, None, PAGE_BYTES)
    }

    fn bounded_page(&self, after: i64, before: Option<i64>, limit: usize) -> Value {
        use base64::Engine as _;
        let start = self.chunks.partition_point(|chunk| chunk.seq <= after);
        let end = before
            .map_or(self.chunks.len(), |limit| {
                self.chunks.partition_point(|chunk| chunk.seq < limit)
            })
            .max(start);
        let mut chunks = Vec::new();
        let mut size = 0;
        let mut more = false;
        for chunk in self.chunks.range(start..end) {
            if chunks.len() == PAGE_CHUNKS
                || size >= limit
                || ((before.is_some() || limit < PAGE_BYTES)
                    && !chunks.is_empty()
                    && size + chunk.data.len() > limit)
            {
                more = true;
                break;
            }
            size += chunk.data.len();
            chunks.push(json!({"seq": chunk.seq, "data": base64::engine::general_purpose::STANDARD.encode(&chunk.data)}));
        }
        json!({
            "chunks": chunks,
            "first_available": self.chunks.front().map(|chunk| chunk.seq),
            "retention_bytes": OUTPUT_LIMIT,
            "truncated": after < self.dropped_through,
            "more": more,
        })
    }
}

pub struct Rings {
    rings: HashMap<String, Ring>,
    /// The next `seq` to hand out, and the first one not reserved.
    next: i64,
    reserved: i64,
    stored_at: Instant,
}

impl Rings {
    /// Reserves numbers ahead of every `seq` ever used (durably: the
    /// connection is FULL here).
    pub fn open(connection: &Connection) -> Result<Self> {
        let used: i64 = connection.query_row(
            "SELECT max(coalesce((SELECT seq FROM sqlite_sequence WHERE name='output'),0),
                        coalesce((SELECT max(seq) FROM output),0))",
            [],
            |r| r.get(0),
        )?;
        let mut rings = Self {
            rings: HashMap::new(),
            next: used + 1,
            reserved: used + 1,
            stored_at: Instant::now(),
        };
        rings.reserve(connection)?;
        Ok(rings)
    }

    fn reserve(&mut self, connection: &Connection) -> Result<()> {
        let reserved = self.next + RESERVE;
        let tx = connection.unchecked_transaction()?;
        if tx.execute(
            "UPDATE sqlite_sequence SET seq=?1 WHERE name='output'",
            [reserved],
        )? == 0
        {
            tx.execute(
                "INSERT INTO sqlite_sequence(name,seq) VALUES('output',?1)",
                [reserved],
            )?;
        }
        tx.commit()?;
        self.reserved = reserved;
        Ok(())
    }

    /// A task's next batch of output, readable at once.
    pub fn seal(&mut self, connection: &Connection, id: &str, data: Vec<u8>) -> Result<()> {
        self.seal_chunks(connection, id, std::iter::once(data))
    }

    /// Keep a large PTY burst within the live page budget during a first
    /// view. The chunks still enter the ring together on this loop turn.
    pub fn seal_live(&mut self, connection: &Connection, id: &str, data: Vec<u8>) -> Result<()> {
        if data.len() <= LIVE_CHUNK_BYTES {
            return self.seal(connection, id, data);
        }
        self.seal_chunks(
            connection,
            id,
            data.chunks(LIVE_CHUNK_BYTES).map(<[u8]>::to_vec),
        )
    }

    fn seal_chunks(
        &mut self,
        connection: &Connection,
        id: &str,
        chunks: impl ExactSizeIterator<Item = Vec<u8>>,
    ) -> Result<()> {
        if self.reserved - self.next < RESERVE / 2 + chunks.len() as i64 {
            self.reserve(connection)?;
        }
        if !self.rings.contains_key(id) {
            let ring = Ring::load(connection, id).context("load a task's output")?;
            self.rings.insert(id.to_owned(), ring);
        }
        let ring = self.rings.get_mut(id).expect("inserted above");
        for data in chunks {
            let seq = self.next;
            self.next += 1;
            ring.bytes += data.len() as i64;
            ring.unstored += 1;
            ring.chunks.push_back(Chunk {
                seq,
                data,
                stored: false,
            });
        }
        ring.trim();
        Ok(())
    }

    /// A task's page from memory, or None when it has no ring (read the
    /// database).
    pub fn page(&self, id: &str, after: i64) -> Option<Value> {
        self.rings.get(id).map(|ring| ring.page(after))
    }

    pub fn limited_page(&self, id: &str, after: i64, limit: usize) -> Option<Value> {
        self.rings
            .get(id)
            .map(|ring| ring.bounded_page(after, None, limit))
    }

    pub fn page_before(&self, id: &str, after: i64, before: i64, limit: usize) -> Option<Value> {
        self.rings
            .get(id)
            .map(|ring| ring.bounded_page(after, Some(before), limit))
    }

    pub fn tail(&self, id: &str, bytes: usize) -> Option<Value> {
        let ring = self.rings.get(id)?;
        let start = tail_start(
            ring.chunks
                .iter()
                .rev()
                .map(|chunk| (chunk.seq, chunk.data.len())),
            bytes,
        );
        let mut page = ring.page(start.map_or(0, |seq| seq - 1));
        page["truncated"] = json!(ring.dropped_through > 0);
        Some(page)
    }

    /// Offer a separate look at the newest output before a costly cursor read.
    pub fn catch_up_preview(&self, id: &str, after: i64, bytes: usize) -> Result<Option<Value>> {
        let Some(ring) = self.rings.get(id) else {
            return Ok(None);
        };
        let start = ring.chunks.partition_point(|chunk| chunk.seq <= after);
        let mut pending = 0;
        for chunk in ring.chunks.range(start..) {
            pending += chunk.data.len();
            if pending > CATCH_UP_PREVIEW_THRESHOLD {
                return self
                    .tail(id, bytes)
                    .map(|page| {
                        let mut page = compact_tail(page, bytes)?;
                        page["catch_up_preview"] = json!(true);
                        Ok(page)
                    })
                    .transpose();
            }
        }
        Ok(None)
    }

    /// A task removed for good: its ring goes unstored.
    pub fn forget(&mut self, id: &str) {
        self.rings.remove(id);
    }

    pub fn due(&self) -> bool {
        self.stored_at.elapsed() >= STORE_EVERY && self.rings.values().any(|ring| ring.unstored > 0)
    }

    /// Stores every task's new chunks in one relaxed transaction, applies the
    /// ring's retention to the database, then drops the rings of tasks that
    /// ended (`running` says which still run).
    pub fn store(&mut self, connection: &Connection, running: impl Fn(&str) -> bool) -> Result<()> {
        self.stored_at = Instant::now();
        if self.rings.values().any(|ring| ring.unstored > 0) {
            let _relaxed = Relaxed::new(connection)?;
            let tx = connection.unchecked_transaction()?;
            for (id, ring) in &self.rings {
                if ring.unstored == 0 {
                    continue;
                }
                // A task deleted or erased meanwhile has nothing to keep.
                let exists: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM sessions WHERE id=?1)",
                    [id],
                    |r| r.get(0),
                )?;
                if !exists {
                    continue;
                }
                let mut insert =
                    tx.prepare_cached("INSERT INTO output(seq,session_id,bytes) VALUES(?1,?2,?3) ON CONFLICT(seq) DO NOTHING")?;
                for chunk in ring.chunks.iter().filter(|chunk| !chunk.stored) {
                    insert.execute(params![chunk.seq, id, chunk.data])?;
                }
                if let Some(first) = ring.chunks.front() {
                    tx.execute(
                        "DELETE FROM output WHERE session_id=?1 AND seq<?2",
                        params![id, first.seq],
                    )?;
                }
                if ring.dropped_through > 0 {
                    tx.execute(
                        "INSERT INTO output_status(session_id,dropped_through) VALUES(?1,?2)
                         ON CONFLICT(session_id) DO UPDATE SET dropped_through=max(dropped_through,excluded.dropped_through)",
                        params![id, ring.dropped_through],
                    )?;
                }
            }
            tx.commit()?;
            for ring in self.rings.values_mut() {
                for chunk in &mut ring.chunks {
                    chunk.stored = true;
                }
                ring.unstored = 0;
            }
        }
        self.rings.retain(|id, _| running(id));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::database::Database;
    use std::path::Path;

    fn fixture(dir: &Path) -> Database {
        let db = Database::open(&dir.join("state.sqlite3")).unwrap();
        db.0.execute(
            "INSERT INTO projects VALUES('p','fixture','/fixture','/fixture/.git')",
            [],
        )
        .unwrap();
        for id in ["s", "t"] {
            let session: crate::database::Session = serde_json::from_value(json!({"id":id,"project_id":"p","title":"fixture","provider":"generic","program":"/bin/sh","args":[],"workspace":format!("/fixture/{id}"),"branch":format!("atlas/{id}"),"state":"preparing","created_at":1,"attention":false})).unwrap();
            db.save_session(&session).unwrap();
        }
        db
    }

    fn texts(page: &Value) -> Vec<String> {
        use base64::Engine as _;
        page["chunks"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| {
                String::from_utf8(
                    base64::engine::general_purpose::STANDARD
                        .decode(c["data"].as_str().unwrap())
                        .unwrap(),
                )
                .unwrap()
            })
            .collect()
    }

    #[test]
    fn output_is_readable_at_once_and_stored_with_the_same_numbers() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        rings.seal(&db.0, "s", b"one".to_vec()).unwrap();
        rings.seal(&db.0, "t", b"other".to_vec()).unwrap();
        rings.seal(&db.0, "s", b"two".to_vec()).unwrap();
        let page = rings.page("s", 0).unwrap();
        assert_eq!(texts(&page), ["one", "two"]);
        assert_eq!(
            db.output("s", 0).unwrap()["chunks"]
                .as_array()
                .unwrap()
                .len(),
            0,
            "not stored yet"
        );
        rings.store(&db.0, |_| true).unwrap();
        // The database page is the ring's page, number for number.
        assert_eq!(db.output("s", 0).unwrap(), page);
        let first = page["chunks"][0]["seq"].as_i64().unwrap();
        assert_eq!(texts(&rings.page("s", first).unwrap()), ["two"]);
    }

    #[test]
    fn tail_and_earlier_pages_join_without_repeating_a_chunk() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        for text in ["one", "two", "three", "four"] {
            rings.seal(&db.0, "s", text.as_bytes().to_vec()).unwrap();
        }
        let tail = rings.tail("s", 9).unwrap();
        assert_eq!(texts(&tail), ["three", "four"]);
        let first_tail = tail["chunks"][0]["seq"].as_i64().unwrap();
        let earlier = rings.page_before("s", 0, first_tail, PAGE_BYTES).unwrap();
        assert_eq!(texts(&earlier), ["one", "two"]);
        assert_eq!(earlier["more"], false);
        rings.store(&db.0, |_| false).unwrap();
        assert_eq!(db.output_tail("s", 9).unwrap(), tail);
        assert_eq!(
            db.output_before("s", 0, Some(first_tail), PAGE_BYTES)
                .unwrap(),
            earlier
        );
        assert_eq!(texts(&db.output_tail("s", 1).unwrap()), ["four"]);
    }

    #[test]
    fn catch_up_preview_leaves_the_cursor_and_retained_chunks_untouched() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        rings.seal(&db.0, "s", b"already shown".to_vec()).unwrap();
        let after = rings.page("s", 0).unwrap()["chunks"][0]["seq"]
            .as_i64()
            .unwrap();
        rings
            .seal_live(&db.0, "s", vec![b'x'; CATCH_UP_PREVIEW_THRESHOLD])
            .unwrap();
        assert!(rings.catch_up_preview("s", after, 4).unwrap().is_none());
        rings.seal(&db.0, "s", b"newest text".to_vec()).unwrap();
        let exact = rings.page("s", after).unwrap();
        let preview = rings.catch_up_preview("s", after, 4).unwrap().unwrap();
        assert_eq!(preview["catch_up_preview"], true);
        assert_eq!(preview["omitted_prefix_bytes"], 7);
        assert_eq!(texts(&preview), ["text"]);
        assert_eq!(rings.page("s", after).unwrap(), exact);
        let latest = exact["chunks"].as_array().unwrap().last().unwrap()["seq"]
            .as_i64()
            .unwrap();
        assert!(rings.catch_up_preview("s", latest, 4).unwrap().is_none());
    }

    #[test]
    fn bounded_history_keeps_large_chunks_and_continues_at_the_returned_cursor() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        for text in ["oversized", "two", "three", "tail"] {
            rings.seal(&db.0, "s", text.as_bytes().to_vec()).unwrap();
        }
        let before = rings.tail("s", 4).unwrap()["chunks"][0]["seq"]
            .as_i64()
            .unwrap();
        let first = rings.page_before("s", 0, before, 7).unwrap();
        assert_eq!(texts(&first), ["oversized"]);
        assert_eq!(first["more"], true);
        let after = first["chunks"][0]["seq"].as_i64().unwrap();
        let second = rings.page_before("s", after, before, 7).unwrap();
        assert_eq!(texts(&second), ["two"]);
        assert_eq!(second["more"], true);
        let next = second["chunks"][0]["seq"].as_i64().unwrap();
        let third = rings.page_before("s", next, before, 7).unwrap();
        assert_eq!(texts(&third), ["three"]);
        assert_eq!(third["more"], false);
        rings.store(&db.0, |_| false).unwrap();
        for (cursor, page) in [(0, first), (after, second), (next, third)] {
            assert_eq!(
                db.output_before("s", cursor, Some(before), 7).unwrap(),
                page
            );
        }
    }

    #[test]
    fn compact_preview_splits_only_the_reply_and_keeps_its_original_cursor() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        rings
            .seal(&db.0, "s", "previous".as_bytes().to_vec())
            .unwrap();
        let prefix = format!("{}🌙", "x".repeat(64 * 1024));
        let newest = format!("{prefix}tail");
        rings.seal(&db.0, "s", newest.as_bytes().to_vec()).unwrap();
        let whole = rings.tail("s", 6).unwrap();
        let preview = compact_tail(whole.clone(), 6).unwrap();
        assert_eq!(texts(&preview), ["tail"]);
        assert_eq!(preview["chunks"][0]["seq"], whole["chunks"][0]["seq"]);
        assert_eq!(preview["omitted_prefix_bytes"], prefix.len());
        let through = preview["chunks"][0]["seq"].as_i64().unwrap();
        let history = rings.page_before("s", 0, through + 1, PAGE_BYTES).unwrap();
        assert_eq!(texts(&history), ["previous", newest.as_str()]);
        rings.store(&db.0, |_| false).unwrap();
        assert_eq!(
            compact_tail(db.output_tail("s", 6).unwrap(), 6).unwrap(),
            preview
        );
    }

    #[test]
    fn live_bursts_are_readable_in_small_pages_without_losing_bytes() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        let burst = "pattern!".repeat(9001);
        rings
            .seal_live(&db.0, "s", burst.as_bytes().to_vec())
            .unwrap();
        rings.store(&db.0, |_| true).unwrap();
        let mut cursor = 0;
        let mut received = String::new();
        loop {
            let page = rings.limited_page("s", cursor, LIVE_CHUNK_BYTES).unwrap();
            assert_eq!(
                page,
                db.output_before("s", cursor, None, LIVE_CHUNK_BYTES)
                    .unwrap()
            );
            assert_eq!(page["chunks"].as_array().unwrap().len(), 1);
            let text = texts(&page);
            assert!(text[0].len() <= LIVE_CHUNK_BYTES);
            received.push_str(&text[0]);
            if page["more"] == false {
                break;
            }
            cursor = page["chunks"][0]["seq"].as_i64().unwrap();
        }
        assert_eq!(received, burst);
    }

    #[test]
    fn retention_and_truncation_match_the_database() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        let mut state = 7u64;
        for round in 0..3000 {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            let length = 1 + (state >> 33) as usize % if round % 97 == 0 { 70_000 } else { 900 };
            rings.seal(&db.0, "s", vec![b'x'; length]).unwrap();
            if round % 13 == 0 {
                rings.store(&db.0, |_| true).unwrap();
            }
        }
        rings.store(&db.0, |_| true).unwrap();
        let memory = rings.page("s", 0).unwrap();
        assert_eq!(memory["truncated"], json!(true));
        let mut after = 0;
        let mut stored = Vec::new();
        loop {
            let page = db.output("s", after).unwrap();
            for chunk in page["chunks"].as_array().unwrap() {
                stored.push(chunk["seq"].as_i64().unwrap());
                after = chunk["seq"].as_i64().unwrap();
            }
            if page["more"] == json!(false) {
                break;
            }
        }
        let ring = &rings.rings["s"];
        let kept: Vec<i64> = ring.chunks.iter().map(|c| c.seq).collect();
        assert_eq!(stored, kept);
        assert!(ring.bytes <= OUTPUT_LIMIT);
        assert_eq!(
            db.output("s", 0).unwrap()["first_available"],
            memory["first_available"]
        );
        assert_eq!(db.output("s", 0).unwrap()["truncated"], json!(true));
    }

    #[test]
    fn a_number_handed_out_is_never_used_again_after_a_crash() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        rings
            .seal(&db.0, "s", b"served, never stored".to_vec())
            .unwrap();
        let served = rings.page("s", 0).unwrap()["chunks"][0]["seq"]
            .as_i64()
            .unwrap();
        drop(rings); // killed before its store
        let mut again = Rings::open(&db.0).unwrap();
        again
            .seal(&db.0, "s", b"after the restart".to_vec())
            .unwrap();
        assert!(
            again.page("s", 0).unwrap()["chunks"][0]["seq"]
                .as_i64()
                .unwrap()
                > served
        );
        // An older runtime's AUTOINCREMENT also starts past every reservation.
        db.0.execute("INSERT INTO output(session_id,bytes) VALUES('s',x'00')", [])
            .unwrap();
        assert!(db.0.last_insert_rowid() > served + RESERVE);
    }

    #[test]
    fn a_resumed_task_continues_its_stored_history() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        rings.seal(&db.0, "s", b"before".to_vec()).unwrap();
        rings.store(&db.0, |_| false).unwrap();
        assert!(
            rings.page("s", 0).is_none(),
            "an ended task's ring goes once stored"
        );
        rings.seal(&db.0, "s", b"after".to_vec()).unwrap();
        assert_eq!(texts(&rings.page("s", 0).unwrap()), ["before", "after"]);
    }

    #[test]
    fn a_deleted_task_is_never_stored_again() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        rings.seal(&db.0, "s", b"x".to_vec()).unwrap();
        db.delete_session("s").unwrap_or_else(|_| {
            // A preparing task can't be deleted through the record's rules.
            db.0.execute_batch("PRAGMA foreign_keys=OFF; DELETE FROM sessions WHERE id='s'; PRAGMA foreign_keys=ON;").unwrap();
        });
        rings.store(&db.0, |_| true).unwrap();
        let rows: i64 =
            db.0.query_row("SELECT count(*) FROM output", [], |r| r.get(0))
                .unwrap();
        assert_eq!(rows, 0);
    }

    #[test]
    fn pages_are_bounded_and_say_when_more_is_there() {
        let dir = tempfile::tempdir().unwrap();
        let db = fixture(dir.path());
        let mut rings = Rings::open(&db.0).unwrap();
        for _ in 0..300 {
            rings.seal(&db.0, "s", vec![b'z'; 100]).unwrap();
        }
        let page = rings.page("s", 0).unwrap();
        assert_eq!(page["chunks"].as_array().unwrap().len(), PAGE_CHUNKS);
        assert_eq!(page["more"], json!(true));
        rings.store(&db.0, |_| true).unwrap();
        assert_eq!(db.output("s", 0).unwrap(), page);
    }
}
