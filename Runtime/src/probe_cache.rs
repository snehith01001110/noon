//! PL2: an agent's capability probes (`codex --version`, `--help` and `features
//! list`; `claude --version`) answered once per binary instead of at every task
//! start. An answer is kept for the binary it came from (its resolved path,
//! device, inode, size, modified and changed times) and asked again when any of
//! them differs, or after a Rescan (`tools.check` and `providers` forget every
//! answer). Only a yes is kept: a probe that failed or timed out (a busy Mac)
//! is asked again at the next start, so it never sticks.
use std::collections::HashMap;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
struct Binary {
    path: PathBuf,
    device: u64,
    inode: u64,
    size: u64,
    modified: (i64, i64),
    changed: (i64, i64),
}

impl Binary {
    /// The binary `program` runs now (a link resolved); none when it can't be read.
    fn of(program: &Path) -> Option<Self> {
        let path = program.canonicalize().ok()?;
        let metadata = std::fs::metadata(&path).ok()?;
        Some(Self {
            path,
            device: metadata.dev(),
            inode: metadata.ino(),
            size: metadata.size(),
            modified: (metadata.mtime(), metadata.mtime_nsec()),
            changed: (metadata.ctime(), metadata.ctime_nsec()),
        })
    }
}

/// A file whose content an answer also depends on (Codex's `config.toml`, where
/// hooks are turned on or off): its identity, or none when it is missing.
fn file_state(path: &Path) -> Option<Binary> {
    let metadata = std::fs::metadata(path).ok()?;
    Some(Binary {
        path: path.to_path_buf(),
        device: metadata.dev(),
        inode: metadata.ino(),
        size: metadata.size(),
        modified: (metadata.mtime(), metadata.mtime_nsec()),
        changed: (metadata.ctime(), metadata.ctime_nsec()),
    })
}

type Key = (&'static str, Binary, Vec<Option<Binary>>);
/// A successful check can also identify optional support on the same CLI.
#[derive(Clone, Copy, Default)]
pub struct Support {
    pub plugins: bool,
}
static ANSWERS: Mutex<Option<HashMap<Key, Support>>> = Mutex::new(None);

/// `probe`'s answer for `program`, from an earlier start of the same binary when
/// it said yes. The probe runs without the lock held (it can take seconds).
pub fn remembered(kind: &'static str, program: &Path, probe: impl FnOnce() -> bool) -> bool {
    remembered_with(kind, program, &[], probe)
}

/// `remembered`, also asked again when any of `files` changes (or appears or goes).
pub fn remembered_with(
    kind: &'static str,
    program: &Path,
    files: &[PathBuf],
    probe: impl FnOnce() -> bool,
) -> bool {
    support(kind, program, files, || probe().then(Support::default)).is_some()
}

pub fn support(
    kind: &'static str,
    program: &Path,
    files: &[PathBuf],
    probe: impl FnOnce() -> Option<Support>,
) -> Option<Support> {
    let Some(binary) = Binary::of(program) else {
        return probe();
    };
    let state = || files.iter().map(|f| file_state(f)).collect::<Vec<_>>();
    let key = (kind, binary, state());
    let known = ANSWERS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_ref()
        .and_then(|answers| answers.get(&key).copied());
    if known.is_some() {
        return known;
    }
    let answer = probe()?;
    // Kept only if the binary is still the one that answered.
    if Binary::of(program).as_ref() == Some(&key.1) && state() == key.2 {
        ANSWERS
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get_or_insert_with(HashMap::new)
            .insert(key, answer);
    }
    Some(answer)
}

/// A Rescan: every binary is asked again.
pub fn forget() {
    *ANSWERS.lock().unwrap_or_else(|e| e.into_inner()) = None;
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn script(dir: &Path, name: &str, body: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let path = dir.join(name);
        std::fs::write(&path, body).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path
    }

    // One test, so the shared cache's state is the test's own.
    #[test]
    fn a_yes_is_kept_per_binary_until_it_changes_or_a_rescan() {
        let dir = tempfile::tempdir().unwrap();
        let agent = script(dir.path(), "agent", "#!/bin/sh\necho one\n");
        let runs = Cell::new(0);
        let ask = |answer: bool| {
            runs.set(runs.get() + 1);
            answer
        };
        assert!(remembered("test.version", &agent, || ask(true)));
        assert!(remembered("test.version", &agent, || ask(true)));
        assert_eq!(runs.get(), 1, "the second start asked again");
        // Another kind of probe of the same binary is its own answer.
        assert!(remembered("test.help", &agent, || ask(true)));
        assert_eq!(runs.get(), 2);
        // A no is never kept.
        let other = script(dir.path(), "other", "#!/bin/sh\n");
        assert!(!remembered("test.version", &other, || ask(false)));
        assert!(!remembered("test.version", &other, || ask(false)));
        assert_eq!(runs.get(), 4);
        // The binary changes (an update): asked again.
        std::thread::sleep(std::time::Duration::from_millis(20));
        std::fs::write(&agent, "#!/bin/sh\necho two, longer\n").unwrap();
        assert!(!remembered("test.version", &agent, || ask(false)));
        assert_eq!(runs.get(), 5);
        assert!(remembered("test.version", &agent, || ask(true)));
        assert!(remembered("test.version", &agent, || ask(true)));
        assert_eq!(runs.get(), 6);
        // Through a link, the binary it points at.
        let link = dir.path().join("link");
        std::os::unix::fs::symlink(&agent, &link).unwrap();
        assert!(remembered("test.version", &link, || ask(false)));
        assert_eq!(runs.get(), 6);
        // A Rescan forgets.
        forget();
        assert!(remembered("test.version", &agent, || ask(true)));
        assert_eq!(runs.get(), 7);
        // A file the answer depends on changes: asked again.
        let config = dir.path().join("config.toml");
        let files = [config.clone()];
        assert!(remembered_with("test.config", &agent, &files, || ask(true)));
        assert!(remembered_with("test.config", &agent, &files, || ask(true)));
        assert_eq!(runs.get(), 8);
        std::fs::write(&config, "[features]\nhooks = false\n").unwrap();
        assert!(!remembered_with("test.config", &agent, &files, || ask(
            false
        )));
        assert_eq!(runs.get(), 9);
        runs.set(7);
        // A missing program is always asked.
        assert!(!remembered(
            "test.version",
            &dir.path().join("gone"),
            || ask(false)
        ));
        assert_eq!(runs.get(), 8);
    }
}
