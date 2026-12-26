//! AT1: the files the user attaches to a new task.
//!
//! A client sends them in pieces before the task exists (`attachment.put`); they
//! wait in `<data>/attachment-uploads/<task>/`. `session.start` names them again,
//! refuses to start unless each arrived whole, and moves the folder with one
//! rename to `<data>/task-temp/<task>/attachments/`, where they stay as long as
//! the task (`task_temp`). Never in the workspace, the database or the prompt.
//!
//! An upload's folder holds `manifest.json` (what was announced, written before
//! the first byte of each file), `<file>.part` while a file arrives and `<file>`
//! once its size and SHA-256 were right: that rename is what "arrived" means.
use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    fs::{self, File, OpenOptions},
    io::{ErrorKind, Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
    time::{Duration, SystemTime},
};

mod given;
pub mod later;
pub use given::Given;

pub const CAPABILITY: &str = "task_attachments_v1";
/// The limits (mirrored by the app's `TaskAttachments.swift`).
pub const COUNT_LIMIT: usize = 10;
pub const FILE_LIMIT: u64 = 20 * 1024 * 1024;
pub const TOTAL_LIMIT: u64 = 50 * 1024 * 1024;
/// The bytes one `attachment.put` carries at most.
pub const PIECE_LIMIT: usize = 1024 * 1024;
const STORED_NAME_LIMIT: usize = 64;
const SHOWN_NAME_LIMIT: usize = 255;
const UPLOADS: &str = "attachment-uploads";
const FOLDER: &str = "attachments";
const MANIFEST: &str = "manifest.json";
/// An upload whose task never started is removed after this long without a write.
const UNUSED_AFTER: Duration = Duration::from_secs(24 * 60 * 60);
pub const NOT_ARRIVED: &str = "An attached file didn't finish uploading. Send the task again.";

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Image,
    File,
}

/// One attachment as the client announces it and the task's record keeps it.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Attachment {
    /// The name on disk: `<1-10>-<letters, digits, dot, dash, underscore>`.
    pub file: String,
    /// The name the user knows.
    pub name: String,
    pub kind: Kind,
    pub size: u64,
    pub sha256: String,
}

impl Attachment {
    /// The number a stored name begins with, or None for a name Noon didn't make.
    fn number(file: &str) -> Option<usize> {
        let (number, rest) = file.split_once('-')?;
        let plain = |b: u8| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_');
        let good = file.len() <= STORED_NAME_LIMIT
            && rest.bytes().all(plain)
            && rest.bytes().next()?.is_ascii_alphanumeric()
            && number.bytes().all(|b| b.is_ascii_digit())
            && !number.starts_with('0');
        let number = number.parse().ok()?;
        (good && (1..=COUNT_LIMIT).contains(&number)).then_some(number)
    }

    fn validate(&self) -> Result<()> {
        ensure!(
            Self::number(&self.file).is_some(),
            "invalid attachment file name"
        );
        ensure!(
            !self.name.trim().is_empty()
                && self.name.len() <= SHOWN_NAME_LIMIT
                && !self.name.chars().any(char::is_control),
            "An attachment's name must be at most {SHOWN_NAME_LIMIT} bytes, without control characters"
        );
        ensure!(
            crate::file_write::valid_digest(&self.sha256),
            "an attachment's sha256 must be a lowercase hex digest"
        );
        ensure!(
            self.size <= FILE_LIMIT,
            "“{}” is larger than 20 MB, the most an attachment can be",
            self.name
        );
        Ok(())
    }
}

/// What is wrong with a list, whatever has arrived: each entry, and the limits.
/// Different numbers also keep `<file>` and another's `<file>.part` apart, and
/// names that differ only in case (one file on a Mac's disk).
pub fn validate(list: &[Attachment]) -> Result<()> {
    ensure!(
        list.len() <= COUNT_LIMIT,
        "A task can have at most {COUNT_LIMIT} attachments"
    );
    let mut numbers = std::collections::BTreeSet::new();
    for attachment in list {
        attachment.validate()?;
        ensure!(
            numbers.insert(Attachment::number(&attachment.file)),
            "two attachments have the same number"
        );
    }
    ensure!(
        list.iter().map(|a| a.size).sum::<u64>() <= TOTAL_LIMIT,
        "A task's attachments can be at most 50 MB together"
    );
    Ok(())
}

/// PNG, JPEG, GIF or WebP by content: what both agents take as an image.
fn is_image(start: &[u8]) -> bool {
    start.starts_with(b"\x89PNG\r\n\x1a\n")
        || start.starts_with(b"\xff\xd8\xff")
        || start.starts_with(b"GIF87a")
        || start.starts_with(b"GIF89a")
        || (start.starts_with(b"RIFF") && start.get(8..12) == Some(b"WEBP"))
}

/// How much of a file has arrived.
#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct Received {
    pub received: u64,
    pub done: bool,
}

pub fn uploads(data: &Path) -> PathBuf {
    data.join(UPLOADS)
}

/// The task's own folder of attachments inside its temporary folder.
pub fn folder(temp: &Path) -> PathBuf {
    temp.join(FOLDER)
}

/// The size of a plain file, None when nothing is there; a link or a folder in
/// its place is refused.
fn size_of(path: &Path) -> Result<Option<u64>> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.is_file() => Ok(Some(metadata.size())),
        Ok(_) => bail!("an attachment's place is taken by something that isn't a file"),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

fn private_file(path: &Path) -> Result<File> {
    Ok(OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(path)?)
}

fn announced(folder: &Path) -> Result<Vec<Attachment>> {
    let path = folder.join(MANIFEST);
    if size_of(&path)?.is_none() {
        return Ok(vec![]);
    }
    serde_json::from_slice(&fs::read(&path)?).context("an upload's list can't be read")
}

fn announce(folder: &Path, list: &[Attachment]) -> Result<()> {
    let new = folder.join("manifest.new");
    if size_of(&new)?.is_some() {
        fs::remove_file(&new)?;
    }
    private_file(&new)?.write_all(&serde_json::to_vec(list)?)?;
    Ok(fs::rename(new, folder.join(MANIFEST))?)
}

/// Adds one piece of a file. A piece that isn't the next one writes nothing: the
/// reply says how much has arrived, so a client repeats a piece without harm and
/// goes on where it stopped (an empty piece only asks). One call at a time for a
/// task (the server's rule).
pub fn put(
    data: &Path,
    task: &str,
    attachment: &Attachment,
    offset: u64,
    bytes: &[u8],
) -> Result<Received> {
    crate::ids::Uuid::parse_str(task)?;
    attachment.validate()?;
    ensure!(
        bytes.len() <= PIECE_LIMIT,
        "a piece of an attachment is at most 1 MiB"
    );
    ensure!(
        offset
            .checked_add(bytes.len() as u64)
            .is_some_and(|end| end <= attachment.size),
        "a piece goes past the end of the attachment"
    );
    let folder = uploads(data).join(task);
    let known = if crate::workspace_loss::folder_exists(&folder)? {
        announced(&folder)?
    } else {
        vec![]
    };
    if let Some(same) = known.iter().find(|a| a.file == attachment.file) {
        ensure!(
            same == attachment,
            "another attachment is already being sent under this file name"
        );
    } else {
        let mut list = known;
        list.push(attachment.clone());
        validate(&list)?;
        crate::task_temp::private_directory(&uploads(data))?;
        crate::task_temp::private_directory(&folder)?;
        announce(&folder, &list)?;
    }
    let done = folder.join(&attachment.file);
    let part = folder.join(format!("{}.part", attachment.file));
    if size_of(&done)? == Some(attachment.size) {
        return Ok(Received {
            received: attachment.size,
            done: true,
        });
    }
    let mut received = size_of(&part)?;
    if offset == received.unwrap_or(0) && (received.is_none() || !bytes.is_empty()) {
        let mut file = match received {
            None => private_file(&part)?,
            Some(_) => OpenOptions::new()
                .append(true)
                .custom_flags(libc::O_NOFOLLOW)
                .open(&part)?,
        };
        file.write_all(bytes)?;
        received = Some(offset + bytes.len() as u64);
    }
    let received = received.unwrap_or(0);
    if received < attachment.size {
        return Ok(Received {
            received,
            done: false,
        });
    }
    if let Err(problem) = check(&part, attachment) {
        // Nothing of it stays, so that it can be sent again from its start.
        fs::remove_file(&part)?;
        let mut list = announced(&folder)?;
        list.retain(|a| a.file != attachment.file);
        announce(&folder, &list)?;
        return Err(problem);
    }
    File::open(&part)?.sync_all()?;
    fs::rename(&part, &done)?;
    Ok(Received {
        received,
        done: true,
    })
}

/// Whether a file that arrived whole is what was announced.
fn check(part: &Path, attachment: &Attachment) -> Result<()> {
    let mut file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(part)?;
    let mut hasher = Sha256::new();
    let (mut start, mut first) = (Vec::new(), true);
    let mut buffer = vec![0; 256 * 1024];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        if std::mem::take(&mut first) {
            start.extend_from_slice(&buffer[..read.min(16)]);
        }
        hasher.update(&buffer[..read]);
    }
    ensure!(
        format!("{:x}", hasher.finalize()) == attachment.sha256,
        "“{}” didn't arrive as it was sent. Send the task again.",
        attachment.name
    );
    ensure!(
        attachment.kind == Kind::File || is_image(&start),
        "“{}” isn't a PNG, JPEG, GIF or WebP image",
        attachment.name
    );
    Ok(())
}

/// Before a start is saved: every listed file arrived, as it is listed.
pub fn arrived(data: &Path, task: &str, list: &[Attachment]) -> Result<()> {
    if list.is_empty() {
        return Ok(());
    }
    let folder = uploads(data).join(task);
    ensure!(
        crate::workspace_loss::folder_exists(&folder)?,
        "{NOT_ARRIVED}"
    );
    let known = announced(&folder)?;
    for attachment in list {
        ensure!(
            known.contains(attachment)
                && size_of(&folder.join(&attachment.file))? == Some(attachment.size),
            "{NOT_ARRIVED}"
        );
    }
    Ok(())
}

/// Moves a saved task's uploads into its own folder. Again, harmlessly, before
/// its agent starts: a runtime that stopped in between still delivers them.
pub fn adopt(data: &Path, task: &str, list: &[Attachment]) -> Result<()> {
    if list.is_empty() {
        return Ok(());
    }
    let source = uploads(data).join(task);
    let folder = folder(&crate::task_temp::prepare(data, task)?);
    if crate::workspace_loss::folder_exists(&source)?
        && crate::workspace_loss::folder_exists(&folder)?
    {
        // AT4: it has its files; this is a later one's upload that was never finished.
        remove_uploads(data, task)?;
    } else if crate::workspace_loss::folder_exists(&source)? {
        // Only what the task lists: not the manifest, nor a file it left out.
        for item in fs::read_dir(&source)? {
            let item = item?;
            if !list.iter().any(|a| item.file_name() == a.file.as_str()) {
                fs::remove_file(item.path())?;
            }
        }
        fs::rename(&source, &folder)?;
    }
    for attachment in list {
        ensure!(
            size_of(&folder.join(&attachment.file))? == Some(attachment.size),
            "The attached file “{}” is missing",
            attachment.name
        );
    }
    Ok(())
}

/// Removes a task's uploads, as `task_temp::remove` does: aside at once, deleted
/// in the background.
pub fn remove_uploads(data: &Path, task: &str) -> Result<()> {
    crate::ids::Uuid::parse_str(task)?;
    let folder = uploads(data).join(task);
    if crate::workspace_loss::folder_exists(&folder)? {
        let trash = crate::workspace_discard::trash(data);
        let removed = trash.join(format!("{task}.uploads.{}", crate::ids::Uuid::new_v4()));
        let aside = || fs::create_dir_all(&trash).and_then(|()| fs::rename(&folder, &removed));
        // The emptied folder can be removed between the two: once more.
        aside().or_else(|_| aside())?;
    }
    Ok(())
}

/// Whose an uploads folder is, when the runtime starts.
pub enum Owner {
    /// A task that was saved with these files: it gets them now.
    Task(Vec<Attachment>),
    /// A task that waits for a merge: kept until it starts.
    Waiting,
    /// A task that is over: its files go.
    Gone,
    /// No task yet: kept while it may still be started.
    Nobody,
}

/// What earlier runs left: uploads whose task started get to it, unused ones go.
pub fn sweep(data: &Path, now: SystemTime, owner: impl Fn(&str) -> Owner) {
    let Ok(entries) = fs::read_dir(uploads(data)) else {
        return;
    };
    for item in entries.flatten() {
        let name = item.file_name();
        let Some(task) = name
            .to_str()
            .filter(|id| crate::ids::Uuid::parse_str(id).is_ok())
        else {
            continue;
        };
        let swept = match owner(task) {
            Owner::Task(list) => adopt(data, task, &list),
            Owner::Gone => remove_uploads(data, task),
            Owner::Nobody if unused(&item.path(), now) => remove_uploads(data, task),
            Owner::Waiting | Owner::Nobody => Ok(()),
        };
        if let Err(error) = swept {
            diag!("the attachments sent for task {task}: {error:#}");
        }
    }
    let _ = fs::remove_dir(uploads(data)); // only when empty
}

/// Whether nothing was written in the folder for `UNUSED_AFTER`.
fn unused(folder: &Path, now: SystemTime) -> bool {
    let files = fs::read_dir(folder)
        .into_iter()
        .flatten()
        .flatten()
        .map(|item| item.path());
    files
        .chain([folder.to_owned()])
        .filter_map(|path| fs::symlink_metadata(path).ok()?.modified().ok())
        .max()
        .is_some_and(|newest| {
            now.duration_since(newest)
                .is_ok_and(|age| age > UNUSED_AFTER)
        })
}

#[cfg(test)]
#[path = "attachments_tests.rs"]
mod tests;
