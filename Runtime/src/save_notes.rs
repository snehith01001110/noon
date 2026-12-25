//! NL7: a save that never ended. Each save notes its temporary file (`file_write`) in
//! `<data>/saving` until it ends, so that what a killed runtime left beside the user's
//! file goes at the next start.
//!
//! Until the file takes its new content the temporary one is only Noon's. After it, it
//! holds what had the name, which may be another program's version: then it goes only if
//! it is the content that was replaced, or Noon's own.
use crate::files::digest;
use anyhow::Result;
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Read,
    os::unix::ffi::{OsStrExt, OsStringExt},
    path::{Path, PathBuf},
};

/// A save under way; its note goes with it.
pub struct Note {
    at: PathBuf,
    rest: Vec<u8>,
}

fn folder(data: &Path) -> PathBuf {
    data.join("saving")
}

impl Note {
    /// `temporary` is about to be made, for `content` in place of what hashes to `replaced`.
    pub fn new(
        data: &Path,
        temporary: &Path,
        content: &[u8],
        replaced: Option<&str>,
    ) -> Result<Self> {
        fs::create_dir_all(folder(data))?;
        let mut rest = Vec::new();
        for field in [
            digest(content).as_bytes(),
            replaced.unwrap_or("").as_bytes(),
        ] {
            rest.extend_from_slice(field);
            rest.push(0);
        }
        rest.extend_from_slice(temporary.as_os_str().as_bytes());
        let at = folder(data).join(crate::ids::Uuid::new_v4().to_string());
        let note = Self { at, rest };
        note.write("writing")?;
        Ok(note)
    }
    fn write(&self, stage: &str) -> Result<()> {
        let text = [stage.as_bytes(), b"\0", &self.rest].concat();
        let fresh = self.at.with_extension("new");
        fs::write(&fresh, text)?;
        Ok(fs::rename(fresh, &self.at)?)
    }
    /// The file takes its new content now.
    pub fn swapping(&self) -> Result<()> {
        self.write("swapping")
    }
}
impl Drop for Note {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.at);
    }
}

/// At the start, before any save: what killed ones left.
pub fn sweep(data: &Path) {
    for item in fs::read_dir(folder(data)).into_iter().flatten().flatten() {
        let note = item.path();
        if let Err(error) = settle(&note) {
            diag!("a save that never ended: {error:#}");
        }
        let _ = fs::remove_file(&note);
    }
    let _ = fs::remove_dir(folder(data));
}

fn settle(note: &Path) -> Result<()> {
    let text = fs::read(note)?;
    let mut fields = text.splitn(4, |b| *b == 0);
    let (Some(stage), Some(new), Some(old), Some(path)) =
        (fields.next(), fields.next(), fields.next(), fields.next())
    else {
        // Cut short itself: the temporary file wasn't made yet.
        return Ok(());
    };
    let path = PathBuf::from(std::ffi::OsString::from_vec(path.to_vec()));
    let ours = path
        .file_name()
        .is_some_and(|name| name.as_bytes().starts_with(crate::file_write::TEMP_PREFIX));
    let Ok(kind) = fs::symlink_metadata(&path) else {
        return Ok(());
    };
    if !ours || !kind.is_file() {
        return Ok(());
    }
    if stage != b"writing" {
        let mut hash = Sha256::new();
        let mut file = fs::File::open(&path)?;
        let mut part = vec![0; 64 * 1024];
        loop {
            match file.read(&mut part)? {
                0 => break,
                read => hash.update(&part[..read]),
            }
        }
        let holds = format!("{:x}", hash.finalize());
        if holds.as_bytes() != new && holds.as_bytes() != old {
            diag!("{} is kept: another program's version", path.display());
            return Ok(());
        }
    }
    Ok(fs::remove_file(&path)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_what_a_killed_save_made_goes() {
        let data = tempfile::tempdir().unwrap();
        let folder = data.path().join("project");
        fs::create_dir(&folder).unwrap();
        let temporary = |n: &str| folder.join(format!(".noon-write-{n}"));
        let old = digest(b"old");
        let left = |n: &str, swapped: bool, holds: &str| {
            let note = Note::new(data.path(), &temporary(n), b"new", Some(&old)).unwrap();
            if swapped {
                note.swapping().unwrap();
            }
            fs::write(temporary(n), holds).unwrap();
            std::mem::forget(note);
        };
        left("half", false, "ne");
        left("ready", true, "new");
        left("replaced", true, "old");
        left("theirs", true, "another program's");
        // One that ended leaves no note, and what it kept stays.
        fs::write(temporary("kept"), "kept").unwrap();
        drop(Note::new(data.path(), &temporary("kept"), b"x", None).unwrap());
        // Not a temporary file's name: never touched.
        std::mem::forget(Note::new(data.path(), &folder.join("mine.txt"), b"x", None).unwrap());
        fs::write(folder.join("mine.txt"), "x").unwrap();
        sweep(data.path());
        let mut names: Vec<String> = fs::read_dir(&folder)
            .unwrap()
            .map(|item| item.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        assert_eq!(
            names,
            [".noon-write-kept", ".noon-write-theirs", "mine.txt"]
        );
        assert!(!data.path().join("saving").exists());
    }
}
