//! AT4: a file for a task that has started, from its terminal (a drop, or a picture
//! pasted there). It arrives as a new task's files do (`super::put`), then moves into
//! the task's own folder under the next number, and the reply says where it is. The
//! task's record isn't changed: it lists what came with the instructions.
use super::*;

pub const CAPABILITY: &str = "later_attachments_v1";

#[derive(Debug, Serialize)]
pub struct Arrived {
    pub received: u64,
    pub done: bool,
    /// Once done: the file as the agent's `TMPDIR` names the folder.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

/// The number and the rest of a stored name.
fn parts(file: &str) -> Option<(usize, &str)> {
    let (number, rest) = file.split_once('-')?;
    Some((number.parse().ok()?, rest))
}

/// The files in the task's folder with their sizes; a link or a folder the agent
/// made there isn't one.
fn listed(folder: &Path) -> Result<Vec<(String, u64)>> {
    let mut files = Vec::new();
    for item in fs::read_dir(folder)? {
        let item = item?;
        let metadata = fs::symlink_metadata(item.path())?;
        if let (true, Ok(name)) = (metadata.is_file(), item.file_name().into_string()) {
            files.push((name, metadata.size()));
        }
    }
    Ok(files)
}

/// `given`: the files on the task's record. One call at a time for a task, and one
/// file: another one takes the place of what an upload left unfinished.
pub fn put(
    data: &Path,
    task: &str,
    given: &[Attachment],
    attachment: &Attachment,
    offset: u64,
    bytes: &[u8],
) -> Result<Arrived> {
    attachment.validate()?;
    let temp = crate::task_temp::prepare(data, task)?;
    let folder = super::folder(&temp);
    // Its own files come first: a start that failed before it got them has none here,
    // and a later one would take the folder they are moved to.
    ensure!(
        given.is_empty() || crate::workspace_loss::folder_exists(&folder)?,
        "This task never got the files it was started with"
    );
    crate::task_temp::private_directory(&folder)?;
    let path = |file: &str| -> Result<Option<String>> {
        let folder = super::folder(&crate::task_temp::short_path(data, task)?);
        Ok(Some(folder.join(file).to_string_lossy().into_owned()))
    };
    let rest = parts(&attachment.file).map(|(_, rest)| rest);
    let files = listed(&folder)?;
    let staging = uploads(data).join(task);
    let sending = if crate::workspace_loss::folder_exists(&staging)? {
        announced(&staging)?
    } else {
        vec![]
    };
    if !sending.contains(attachment) {
        // Sent before (the last reply was lost, or the same picture again): it is there.
        for (file, size) in &files {
            if *size == attachment.size
                && parts(file).map(|(_, rest)| rest) == rest
                && check(&folder.join(file), attachment).is_ok()
            {
                return Ok(Arrived {
                    received: attachment.size,
                    done: true,
                    path: path(file)?,
                });
            }
        }
        ensure!(
            files.len() < COUNT_LIMIT,
            "A task can have up to {COUNT_LIMIT} attachments"
        );
        let total: u64 = files.iter().map(|(_, size)| size).sum();
        ensure!(
            total.saturating_add(attachment.size) <= TOTAL_LIMIT,
            "A task's attachments can be up to 50 MB together"
        );
        remove_uploads(data, task)?;
    }
    let received = super::put(data, task, attachment, offset, bytes)?;
    if !received.done {
        return Ok(Arrived {
            received: received.received,
            done: false,
            path: None,
        });
    }
    let last = files
        .iter()
        .filter_map(|(file, _)| parts(file))
        .map(|p| p.0);
    let number = last.max().unwrap_or(0).saturating_add(1);
    let file = format!("{number}-{}", rest.unwrap_or("file"));
    let target = folder.join(&file);
    ensure!(
        size_of(&target)?.is_none(),
        "an attachment's place is taken by another file"
    );
    fs::rename(staging.join(&attachment.file), &target)?;
    // The file is there: what is left of its upload goes now, or when the runtime starts.
    let _ = remove_uploads(data, task);
    Ok(Arrived {
        received: attachment.size,
        done: true,
        path: path(&file)?,
    })
}
