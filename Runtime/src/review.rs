//! Read-only, bounded inspection of a retained workspace. Never refresh the index,
//! run repository filters/drivers, or guess the baseline from a moving branch.
use crate::database::Session;
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::{OsStr, OsString},
    fs::{File, OpenOptions},
    io::{Read, Write},
    os::unix::{ffi::OsStrExt, fs::OpenOptionsExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

const LIST_LIMIT: usize = 4 * 1024 * 1024;
const PATCH_LIMIT: usize = 256 * 1024;
/// LF1: working-tree changes checked against Git LFS pointers per review, and
/// the time spent hashing them.
const LFS_CANDIDATES: usize = 2048;
const LFS_SECONDS: Duration = Duration::from_secs(2);

pub struct GitReader {
    pub root: PathBuf,
    overrides: Vec<OsString>,
    disabled_filters: BTreeSet<String>,
    preserve_config: bool,
    original_objects: bool,
    deadline: Instant,
    /// Each command's own limit within the deadline (none: the deadline only).
    command_limit: Option<Duration>,
    literal_pathspecs: bool,
    /// `GIT_ATTR_NOSYSTEM`: attributes from the repository only.
    repository_attributes: bool,
}
/// A streamed Git record longer than its limit (SM27).
#[derive(Debug)]
pub struct RecordTooLong;

impl std::fmt::Display for RecordTooLong {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "A Git listing record is too long")
    }
}

impl std::error::Error for RecordTooLong {}

impl GitReader {
    pub fn until(root: &Path, deadline: Instant) -> Result<Self> {
        Self::with_config(root, deadline, false)
    }
    pub fn for_observation(root: &Path, deadline: Instant) -> Result<Self> {
        Self::with_config(root, deadline, true)
    }
    /// SK2a review: a reader whose commands may take its whole deadline (a
    /// task's Git status sampler, which paces itself by what `git status`
    /// costs and runs in a `Cancellable`), not 5 s each.
    pub fn whole_deadline(mut self) -> Self {
        self.command_limit = None;
        self
    }
    /// Cleanup ancestry and content must come from immutable original objects,
    /// never repository replacement refs or legacy graft parent overrides.
    pub fn original_objects_until(root: &Path, deadline: Instant) -> Result<Self> {
        let mut reader = Self::until(root, deadline)?;
        reader.original_objects = true;
        Ok(reader)
    }
    fn with_config(root: &Path, deadline: Instant, preserve_config: bool) -> Result<Self> {
        let mut reader = Self {
            root: root
                .canonicalize()
                .context("Workspace is unavailable; its files have not been removed by Noon")?,
            overrides: vec![],
            disabled_filters: BTreeSet::new(),
            preserve_config,
            original_objects: false,
            deadline,
            command_limit: Some(Duration::from_secs(5)),
            literal_pathspecs: true,
            repository_attributes: false,
        };
        // --no-textconv does not disable clean filters. Override all configured
        // clean/process filters as well, including required ones such as Git LFS.
        let (keys, truncated) = reader.command(
            &[
                "config",
                "--null",
                "--name-only",
                "--get-regexp",
                r"^filter\..*\.(clean|process|required)$",
            ],
            LIST_LIMIT,
            true,
        )?;
        if truncated {
            bail!("Git filter configuration exceeds the inspection limit");
        }
        for key in keys.split(|b| *b == 0).filter(|k| !k.is_empty()) {
            let key = std::str::from_utf8(key)?;
            if let Some(name) = key.strip_prefix("filter.").and_then(|k| {
                k.strip_suffix(".clean")
                    .or_else(|| k.strip_suffix(".process"))
            }) {
                reader.disabled_filters.insert(name.into());
            }
            reader.overrides.push("-c".into());
            reader.overrides.push(
                format!(
                    "{key}={}",
                    if key.ends_with(".required") {
                        "false"
                    } else {
                        ""
                    }
                )
                .into(),
            );
        }
        Ok(reader)
    }
    pub fn bytes(&self, args: &[&str]) -> Result<Vec<u8>> {
        let (bytes, truncated) = self.command(args, LIST_LIMIT, false)?;
        if truncated {
            bail!("Repository listing exceeds 4 MiB; narrow the project before reviewing it");
        }
        Ok(bytes)
    }
    /// Streams Git's NUL-terminated output records to `each`, never holding the
    /// whole output (SM27): the listing of a large repository is parsed as it
    /// arrives. `each` returns false to stop, and Git is then terminated: the
    /// result is `Ok(false)`. A record longer than `record_limit`, a failed
    /// command, cancellation or the deadline (this reader's, or `seconds`) fail.
    pub fn records<S: AsRef<OsStr>>(
        &self,
        args: &[S],
        input: Option<Vec<u8>>,
        record_limit: usize,
        seconds: u64,
        each: &mut dyn FnMut(&[u8]) -> bool,
    ) -> Result<bool> {
        let mut command = self.git_command(args, self.preserve_config);
        command
            .stdin(if input.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let mut child = crate::inspection::CommandChild::spawn(&mut command)?;
        let writer = input.map(|bytes| {
            let mut stdin = child.take_stdin().unwrap();
            std::thread::spawn(move || stdin.write_all(&bytes))
        });
        let mut stdout = child.take_stdout().unwrap();
        let mut stderr = child.take_stderr().unwrap();
        // Bounded: at most 16 chunks of 64 KiB wait for the parser.
        let (sender, chunks) = std::sync::mpsc::sync_channel::<std::io::Result<Vec<u8>>>(16);
        let out = std::thread::spawn(move || {
            let mut buffer = vec![0u8; 64 * 1024];
            loop {
                match stdout.read(&mut buffer) {
                    Ok(0) => break,
                    Ok(n) => {
                        if sender.send(Ok(buffer[..n].to_vec())).is_err() {
                            break;
                        }
                    }
                    Err(error) => {
                        let _ = sender.send(Err(error));
                        break;
                    }
                }
            }
        });
        let err = std::thread::spawn(move || drain(&mut stderr, 8192));
        let deadline = self
            .deadline
            .min(Instant::now() + Duration::from_secs(seconds));
        let mut pending: Vec<u8> = Vec::new();
        let outcome: Result<bool> = loop {
            if child.cancelled() {
                break Err(anyhow::anyhow!(
                    "Repository inspection cancelled during runtime shutdown"
                ));
            }
            if Instant::now() >= deadline {
                break Err(anyhow::anyhow!(
                    "Git inspection timed out; refresh to try again"
                ));
            }
            match chunks.recv_timeout(Duration::from_millis(20)) {
                Ok(Ok(chunk)) => {
                    pending.extend_from_slice(&chunk);
                    let mut start = 0;
                    let mut stopped = false;
                    while let Some(end) = pending[start..].iter().position(|b| *b == 0) {
                        if !each(&pending[start..start + end]) {
                            stopped = true;
                            break;
                        }
                        start += end + 1;
                    }
                    if stopped {
                        break Ok(false);
                    }
                    pending.drain(..start);
                    if pending.len() > record_limit {
                        break Err(RecordTooLong.into());
                    }
                }
                Ok(Err(error)) => break Err(error.into()),
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break Ok(true),
            }
        };
        if !matches!(outcome, Ok(true)) {
            // Stopped, failed or out of time: end Git, then let the readers finish.
            child.terminate();
            drop(chunks);
            let _ = out.join();
            let _ = err.join();
            if let Some(writer) = writer {
                let _ = writer.join();
            }
            return outcome;
        }
        let status = loop {
            if child.cancelled() {
                child.terminate();
                bail!("Repository inspection cancelled during runtime shutdown");
            }
            match child.try_wait() {
                Ok(Some(status)) => break status,
                Ok(None) if Instant::now() >= deadline => {
                    child.terminate();
                    bail!("Git inspection timed out; refresh to try again");
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(5)),
                Err(error) => {
                    child.terminate();
                    return Err(error.into());
                }
            }
        };
        let _ = out.join();
        let diagnostic = err
            .join()
            .map_err(|_| anyhow::anyhow!("Git diagnostic reader failed"))??;
        if let Some(writer) = writer {
            writer
                .join()
                .map_err(|_| anyhow::anyhow!("Git input writer failed"))??;
        }
        if !status.success() {
            bail!(
                "Git inspection failed: {}",
                crate::review_retry::describe(&diagnostic.0, &status)
            );
        }
        if !pending.is_empty() {
            bail!("Git listed an incomplete record");
        }
        Ok(true)
    }
    pub fn text(&self, args: &[&str]) -> Result<String> {
        Ok(String::from_utf8(self.bytes(args)?)?
            .trim_end_matches('\n')
            .to_owned())
    }
    pub fn has_filtered_tracked_files(&self) -> Result<bool> {
        if self.disabled_filters.is_empty() {
            return Ok(false);
        }
        // Inspect all tracked paths: disabling a filter can produce either a
        // false dirty result or a false clean result. Stdin preserves raw names
        // without exceeding ARG_MAX; all reads share the same deadline.
        let paths = self.bytes(&["ls-files", "--cached", "-z"])?;
        self.paths_use_disabled_filter(paths, None)
    }
    /// Every tracked path with a `filter` attribute, and its value. Cleanup
    /// retains every filter but Git LFS's. `--all` distinguishes absent
    /// attributes from literal "unspecified"; "unset" remains ambiguous with a
    /// negative attribute and is conservatively retained as well.
    pub fn filter_attributes(&self) -> Result<BTreeMap<Vec<u8>, Vec<u8>>> {
        let paths = self.bytes(&["ls-files", "--cached", "-z"])?;
        if paths.is_empty() {
            return Ok(BTreeMap::new());
        }
        let names = paths
            .strip_suffix(&[0])
            .context("Incomplete tracked attribute paths")?
            .split(|b| *b == 0)
            .collect::<BTreeSet<_>>();
        let (output, truncated) = self.command_with_config(
            &["check-attr", "-z", "--stdin", "--all"],
            LIST_LIMIT,
            false,
            self.preserve_config,
            Some(paths.clone()),
        )?;
        if truncated {
            bail!("Git attributes exceed the inspection limit");
        }
        let mut filtered = BTreeMap::new();
        if output.is_empty() {
            return Ok(filtered);
        }
        let fields = output
            .strip_suffix(&[0])
            .context("Incomplete Git attribute response")?
            .split(|b| *b == 0)
            .collect::<Vec<_>>();
        if fields.len() % 3 != 0 {
            bail!("Incomplete Git attribute records");
        }
        let mut seen = BTreeSet::new();
        for record in fields.chunks_exact(3) {
            crate::inspection::check_cancelled()?;
            if !names.contains(record[0])
                || record[1].is_empty()
                || !seen.insert((record[0], record[1]))
            {
                bail!("Mismatched Git attribute response");
            }
            if record[1] == b"filter" {
                filtered.insert(record[0].to_vec(), record[2].to_vec());
            }
        }
        Ok(filtered)
    }
    /// NUL-terminated raw paths; attributes come from `source` when given.
    pub fn paths_use_disabled_filter(&self, paths: Vec<u8>, source: Option<&str>) -> Result<bool> {
        if self.disabled_filters.is_empty() || paths.is_empty() {
            return Ok(false);
        }
        Ok(self.filter_values(paths, source)?.iter().any(|(_, value)| {
            std::str::from_utf8(value).is_ok_and(|name| self.disabled_filters.contains(name))
        }))
    }
    /// Each path's `filter` attribute value, in order (`check-attr -z --stdin
    /// filter`); `paths` are NUL-terminated raw paths. With `source`, the
    /// attributes are that commit's: `check-attr --source` from Git 2.40; on an
    /// older Git (macOS 14's is 2.39.5, OS2) a private temporary index of the
    /// commit's tree, asked with `--cached`, which reads `.gitattributes` from
    /// the index only, as `--source` reads them from the tree.
    fn filter_values(
        &self,
        paths: Vec<u8>,
        source: Option<&str>,
    ) -> Result<Vec<(Vec<u8>, Vec<u8>)>> {
        self.filter_values_with(paths, source, check_attr_has_source())
    }
    /// `filter_values`, told whether Git has `check-attr --source`.
    fn filter_values_with(
        &self,
        paths: Vec<u8>,
        source: Option<&str>,
        has_source: bool,
    ) -> Result<Vec<(Vec<u8>, Vec<u8>)>> {
        let tree_index = match source {
            Some(source) if !has_source => Some(self.tree_index(source)?),
            _ => None,
        };
        // Git 2.39's `--cached` skips a nested `.gitattributes` outside a
        // cone-mode sparse checkout's cone (the cone comes from the work tree,
        // not the index); `--source` reads every one. check-attr never touches
        // the work tree, so sparse checkout is off for it.
        let mut args: Vec<String> = if tree_index.is_some() {
            vec!["-c".into(), "core.sparseCheckout=false".into()]
        } else {
            Vec::new()
        };
        args.extend(["check-attr".to_owned(), "-z".into()]);
        match (source, &tree_index) {
            (Some(_), Some(_)) => args.push("--cached".into()),
            (Some(source), None) => args.push(format!("--source={source}")),
            (None, _) => {}
        }
        args.extend(["--stdin".into(), "filter".into()]);
        let env: Vec<(&str, &OsStr)> = tree_index
            .iter()
            .map(|(_, index)| ("GIT_INDEX_FILE", index.as_os_str()))
            .collect();
        let (raw, truncated) = self
            .execute(
                &args,
                LIST_LIMIT,
                false,
                self.preserve_config,
                Some(paths.clone()),
                &env,
            )
            .map(|(_, output)| output)?;
        let body = raw
            .strip_suffix(&[0])
            .context("Incomplete Git filter attributes")?;
        let fields: Vec<_> = body.split(|b| *b == 0).collect();
        let paths: Vec<_> = paths
            .strip_suffix(&[0])
            .context("Incomplete tracked paths")?
            .split(|b| *b == 0)
            .collect();
        if truncated || fields.len() != paths.len() * 3 {
            bail!("Incomplete Git filter attributes");
        }
        let mut values = Vec::with_capacity(paths.len());
        for (path, fields) in paths.iter().zip(fields.chunks_exact(3)) {
            if fields[0] != *path || fields[1] != b"filter" {
                bail!("Mismatched Git filter attributes");
            }
            values.push((path.to_vec(), fields[2].to_vec()));
        }
        Ok(values)
    }
    /// CO3: `args` with this reader's sanitized environment and overrides plus
    /// `env` (a private index, a fixed identity), `input` on stdin: the exit
    /// code (1 isn't an error), the output and whether it was cut at `limit`.
    pub fn run_with(
        &self,
        args: &[&str],
        limit: usize,
        input: Option<Vec<u8>>,
        env: &[(&str, &OsStr)],
    ) -> Result<(i32, Vec<u8>, bool)> {
        let (code, (output, truncated)) =
            self.execute(args, limit, true, self.preserve_config, input, env)?;
        Ok((code, output, truncated))
    }
    /// OS2: a private temporary index holding commit `source`'s tree, for Git
    /// without `check-attr --source`. Only the temporary file is written; the
    /// folder goes when the result is dropped.
    fn tree_index(&self, source: &str) -> Result<(tempfile::TempDir, PathBuf)> {
        if source.is_empty() || !source.bytes().all(|b| b.is_ascii_hexdigit()) {
            bail!("Git attributes can only be read from a commit ID");
        }
        let folder = tempfile::Builder::new().prefix("atlas-attr-").tempdir()?;
        let index = folder.path().join("index");
        // CO3 review: a private index writes no shared index or cache beside
        // the repository's own (`core.splitIndex` would, in its gitdir).
        self.execute(
            &[
                "-c",
                "core.splitIndex=false",
                "-c",
                "core.untrackedCache=false",
                "-c",
                "index.sparse=false",
                "read-tree",
                source,
            ],
            4096,
            false,
            self.preserve_config,
            None,
            &[("GIT_INDEX_FILE", index.as_os_str())],
        )?;
        Ok((folder, index))
    }
    /// The Git LFS pointers among the blobs `oids` (hex object IDs), by ID
    /// (LF1, LF2). A blob larger than a pointer, or not one in git-lfs's own
    /// layout, is left out. Only object IDs reach Git, never paths.
    pub fn lfs_pointer_blobs(
        &self,
        oids: BTreeSet<String>,
    ) -> Result<BTreeMap<String, crate::lfs::Pointer>> {
        if oids.is_empty() {
            return Ok(BTreeMap::new());
        }
        let mut request = String::new();
        for oid in &oids {
            request.push_str(oid);
            request.push('\n');
        }
        let (sizes, truncated) = self.command_with_config(
            &["cat-file", "--batch-check"],
            LIST_LIMIT,
            false,
            self.preserve_config,
            Some(request.into_bytes()),
        )?;
        if truncated {
            bail!("Incomplete Git object listing");
        }
        let small: Vec<&str> = std::str::from_utf8(&sizes)?
            .lines()
            .filter_map(|line| {
                let mut fields = line.split(' ');
                let (oid, kind, size) = (fields.next()?, fields.next()?, fields.next()?);
                (kind == "blob" && size.parse::<u64>().ok()? <= crate::lfs::POINTER_LIMIT)
                    .then_some(oid)
            })
            .collect();
        let mut contents: BTreeMap<String, Vec<u8>> = BTreeMap::new();
        if !small.is_empty() {
            let request: String = small.iter().map(|oid| format!("{oid}\n")).collect();
            let (output, truncated) = self.command_with_config(
                &["cat-file", "--batch"],
                LIST_LIMIT,
                false,
                self.preserve_config,
                Some(request.into_bytes()),
            )?;
            if truncated {
                bail!("Incomplete Git object contents");
            }
            // `<oid> blob <size>\n<content>\n`, in request order.
            let mut rest = &output[..];
            while !rest.is_empty() {
                let end = rest
                    .iter()
                    .position(|b| *b == b'\n')
                    .context("Incomplete Git object header")?;
                let header = std::str::from_utf8(&rest[..end])?;
                let mut fields = header.split(' ');
                let (Some(oid), Some("blob"), Some(size)) =
                    (fields.next(), fields.next(), fields.next())
                else {
                    bail!("Unexpected Git object header");
                };
                let size: usize = size.parse()?;
                let body = rest
                    .get(end + 1..end + 1 + size)
                    .context("Incomplete Git object")?;
                contents.insert(oid.to_owned(), body.to_vec());
                rest = rest.get(end + 2 + size..).unwrap_or_default();
            }
        }
        Ok(contents
            .iter()
            .filter_map(|(oid, blob)| Some((oid.clone(), crate::lfs::parse_pointer(blob)?)))
            .collect())
    }
    pub fn has_trace_configuration(&self) -> Result<bool> {
        // Trace2 reads system/global configuration only. Local overrides and
        // command-line config do not replace those targets. Honor explicit
        // disabled targets as well as existing logging, including redirected
        // global/system configuration inherited by the owned terminal.
        for scope in ["--global", "--system"] {
            let (bytes, truncated) = self.command_with_config(
                &[
                    "config",
                    scope,
                    "--includes",
                    "--name-only",
                    "--get-regexp",
                    r"^trace2\.(eventtarget|normaltarget|perftarget|envvars)$",
                ],
                4096,
                true,
                true,
                None,
            )?;
            if truncated {
                bail!("Trace configuration exceeds observation limit");
            }
            if !bytes.is_empty() {
                return Ok(true);
            }
        }
        Ok(false)
    }
    /// Names of configured keys matching `pattern`, read with the same scrubbed environment.
    pub fn config_names(&self, pattern: &str) -> Result<Vec<String>> {
        let (bytes, truncated) = self.command(
            &["config", "--null", "--name-only", "--get-regexp", pattern],
            65536,
            true,
        )?;
        if truncated {
            bail!("Git configuration exceeds the inspection limit");
        }
        bytes
            .split(|b| *b == 0)
            .filter(|k| !k.is_empty())
            .map(|k| Ok(std::str::from_utf8(k)?.to_owned()))
            .collect()
    }
    /// Exit status 1 is a result, not a failure: `Ok((true, ..))`. Other failures error.
    /// `git check-ignore -z --stdin` with repository-local rules only: the
    /// NUL-separated `paths` that are ignored. check-ignore refuses literal
    /// pathspecs but matches each path literally; callers leave out paths that
    /// start with `:` (pathspec magic).
    pub fn check_ignore(&self, paths: Vec<u8>, limit: usize) -> Result<(Vec<u8>, bool)> {
        let reader = GitReader {
            root: self.root.clone(),
            overrides: self.overrides.clone(),
            disabled_filters: self.disabled_filters.clone(),
            preserve_config: self.preserve_config,
            original_objects: self.original_objects,
            deadline: self.deadline,
            command_limit: self.command_limit,
            literal_pathspecs: false,
            repository_attributes: false,
        };
        reader
            .execute(
                &[
                    "-c",
                    "core.excludesFile=/dev/null",
                    "check-ignore",
                    "-z",
                    "--stdin",
                ],
                limit,
                true,
                self.preserve_config,
                Some(paths),
                &[],
            )
            .map(|(_, output)| output)
    }
    /// The NUL-terminated `paths` that `linguist-vendored` or `linguist-generated`
    /// marks (set or `true`), from the repository's own attributes only: its
    /// `.gitattributes` files and `info/attributes`, never the global or system
    /// file. `None` when the reply can't be read (over `limit`, or not one
    /// record per path and attribute); Git failing to run is an error.
    /// Paths the repository's own attributes mark `linguist-vendored` or
    /// `linguist-generated`, streamed (SM27). `None` when the reply can't be
    /// read (a miscount, an unexpected attribute, a value over 1 MiB): the caller
    /// then falls back to names. A failing or timed-out Git still fails.
    pub fn linguist_marked(&self, paths: Vec<u8>) -> Result<Option<BTreeSet<Vec<u8>>>> {
        if paths.is_empty() {
            return Ok(Some(BTreeSet::new()));
        }
        let asked = paths
            .strip_suffix(&[0])
            .context("Incomplete attribute paths")?
            .split(|b| *b == 0)
            .count();
        let reader = GitReader {
            root: self.root.clone(),
            overrides: self.overrides.clone(),
            disabled_filters: self.disabled_filters.clone(),
            preserve_config: self.preserve_config,
            original_objects: self.original_objects,
            deadline: self.deadline,
            command_limit: self.command_limit,
            literal_pathspecs: self.literal_pathspecs,
            repository_attributes: true,
        };
        let mut fields = 0usize;
        let mut triple: Vec<Vec<u8>> = Vec::with_capacity(3);
        let mut marked = BTreeSet::new();
        let mut unexpected = false;
        let outcome = reader.records(
            &[
                "-c",
                "core.attributesFile=/dev/null",
                // A global `attr.tree` would read another tree's attributes.
                "-c",
                "attr.tree=",
                "check-attr",
                "-z",
                "--stdin",
                "linguist-vendored",
                "linguist-generated",
            ],
            Some(paths),
            1024 * 1024,
            60,
            &mut |field| {
                fields += 1;
                triple.push(field.to_vec());
                if triple.len() == 3 {
                    if triple[1] != b"linguist-vendored" && triple[1] != b"linguist-generated" {
                        unexpected = true;
                        return false;
                    }
                    if triple[2] == b"set" || triple[2] == b"true" {
                        marked.insert(std::mem::take(&mut triple[0]));
                    }
                    triple.clear();
                }
                fields <= asked * 6
            },
        );
        match outcome {
            Ok(true) if !unexpected && fields == asked * 6 => Ok(Some(marked)),
            Ok(_) => Ok(None),
            Err(error) if error.is::<RecordTooLong>() => Ok(None),
            Err(error) => Err(error),
        }
    }
    /// `git cat-file <mode>` with object IDs on its input, at most `limit`
    /// bytes of output (CL8: sizes and contents of files to put back).
    pub fn cat_file_batch(&self, mode: &str, oids: &[&str], limit: usize) -> Result<Vec<u8>> {
        let mut input = Vec::new();
        for oid in oids {
            validate_oid(oid)?;
            input.extend_from_slice(oid.as_bytes());
            input.push(b'\n');
        }
        let (bytes, truncated) = self.command_with_config(
            &["cat-file", mode],
            limit,
            false,
            self.preserve_config,
            Some(input),
        )?;
        if truncated {
            bail!("Git object output exceeds its limit");
        }
        Ok(bytes)
    }
    pub fn status_bytes(&self, args: &[&str], limit: usize) -> Result<(bool, Vec<u8>, bool)> {
        self.os_status_bytes(args, limit)
    }
    /// `status_bytes` with arguments that need not be UTF-8 (raw ref names).
    pub fn os_status_bytes<S: AsRef<OsStr>>(
        &self,
        args: &[S],
        limit: usize,
    ) -> Result<(bool, Vec<u8>, bool)> {
        let (code, (bytes, truncated)) =
            self.execute(args, limit, true, self.preserve_config, None, &[])?;
        Ok((code == 1, bytes, truncated))
    }
    /// `bytes` with arguments that need not be UTF-8 (raw ref names).
    pub fn os_bytes<S: AsRef<OsStr>>(&self, args: &[S]) -> Result<Vec<u8>> {
        let (bytes, truncated) = self.command(args, LIST_LIMIT, false)?;
        if truncated {
            bail!("Repository listing exceeds 4 MiB");
        }
        Ok(bytes)
    }
    fn command<S: AsRef<OsStr>>(
        &self,
        args: &[S],
        limit: usize,
        allow_one: bool,
    ) -> Result<(Vec<u8>, bool)> {
        self.command_with_config(args, limit, allow_one, self.preserve_config, None)
    }
    fn command_with_config<S: AsRef<OsStr>>(
        &self,
        args: &[S],
        limit: usize,
        allow_one: bool,
        preserve_config: bool,
        input: Option<Vec<u8>>,
    ) -> Result<(Vec<u8>, bool)> {
        self.execute(args, limit, allow_one, preserve_config, input, &[])
            .map(|(_, output)| output)
    }
    /// Git with this reader's sanitized environment and overrides, for `args`.
    fn git_command<S: AsRef<OsStr>>(&self, args: &[S], preserve_config: bool) -> Command {
        let mut command = Command::new(crate::platform::git());
        // Inherited Git variables can redirect a read into another repository.
        for (key, _) in std::env::vars_os() {
            let config_key = [
                "GIT_CONFIG_GLOBAL",
                "GIT_CONFIG_SYSTEM",
                "GIT_CONFIG_NOSYSTEM",
                "GIT_CONFIG_COUNT",
                "GIT_CONFIG_PARAMETERS",
            ]
            .iter()
            .any(|name| key == OsStr::new(name))
                || key.as_bytes().starts_with(b"GIT_CONFIG_KEY_")
                || key.as_bytes().starts_with(b"GIT_CONFIG_VALUE_");
            if key.as_bytes().starts_with(b"GIT_") && !(preserve_config && config_key) {
                command.env_remove(key);
            }
        }
        // After the inherited variables are removed, so a caller cannot unset it.
        if self.literal_pathspecs {
            command.env("GIT_LITERAL_PATHSPECS", "1");
        }
        if self.repository_attributes {
            command.env("GIT_ATTR_NOSYSTEM", "1");
        }
        if self.original_objects {
            command
                .env("GIT_NO_REPLACE_OBJECTS", "1")
                .env("GIT_GRAFT_FILE", "/dev/null");
        }
        command
            .env("GIT_OPTIONAL_LOCKS", "0")
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("GIT_NO_LAZY_FETCH", "1")
            .env("GIT_TRACE2_EVENT", "0")
            .env("GIT_TRACE2", "0")
            .env("GIT_TRACE2_PERF", "0")
            .args([
                "--no-pager",
                "-c",
                "core.fsmonitor=false",
                "-c",
                "core.hooksPath=/dev/null",
                "-c",
                "diff.submodule=short",
                "-c",
                "diff.ignoreSubmodules=none",
            ])
            .args(&self.overrides)
            .arg("-C")
            .arg(&self.root)
            .args(args);
        command
    }
    fn execute<S: AsRef<OsStr>>(
        &self,
        args: &[S],
        limit: usize,
        allow_one: bool,
        preserve_config: bool,
        input: Option<Vec<u8>>,
        env: &[(&str, &OsStr)],
    ) -> Result<(i32, (Vec<u8>, bool))> {
        let mut command = self.git_command(args, preserve_config);
        // After the sanitized environment: only this reader's own variables.
        for (key, value) in env {
            command.env(key, value);
        }
        command
            .stdin(if input.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        // CommandChild puts Git in its own process group (except in the analysis worker).
        let mut child = crate::inspection::CommandChild::spawn(&mut command)?;
        let writer = input.map(|bytes| {
            let mut stdin = child.take_stdin().unwrap();
            std::thread::spawn(move || stdin.write_all(&bytes))
        });
        let mut stdout = child.take_stdout().unwrap();
        let mut stderr = child.take_stderr().unwrap();
        let out = std::thread::spawn(move || drain(&mut stdout, limit));
        let err = std::thread::spawn(move || drain(&mut stderr, 8192));
        let deadline = match self.command_limit {
            Some(limit) => self.deadline.min(Instant::now() + limit),
            None => self.deadline,
        };
        let status = loop {
            if child.cancelled() {
                break Err(anyhow::anyhow!(
                    "Repository inspection cancelled during runtime shutdown"
                ));
            }
            match child.try_wait() {
                Ok(Some(status)) => break Ok(status),
                Err(error) => break Err(error.into()),
                _ if Instant::now() >= deadline => {
                    break Err(anyhow::anyhow!(
                        "Git inspection timed out; refresh to try again"
                    ))
                }
                _ => std::thread::sleep(Duration::from_millis(5)),
            }
        };
        if status.is_err() {
            child.terminate();
        }
        let input_result = writer
            .map(|writer| {
                writer
                    .join()
                    .map_err(|_| anyhow::anyhow!("Git input writer failed"))?
                    .map_err(anyhow::Error::from)
            })
            .transpose();
        let output = out
            .join()
            .map_err(|_| anyhow::anyhow!("Git output reader failed"))??;
        let diagnostic = err
            .join()
            .map_err(|_| anyhow::anyhow!("Git diagnostic reader failed"))??;
        let status = status?;
        if !(status.success() || allow_one && status.code() == Some(1)) {
            bail!(
                "Git inspection failed: {}",
                crate::review_retry::describe(&diagnostic.0, &status)
            );
        }
        input_result?;
        Ok((status.code().unwrap_or(-1), output))
    }
}
/// Whether `/usr/bin/git` has `check-attr --source` (Git 2.40; macOS 14's Git is
/// 2.39.5). Asked once per process; an unreadable version takes the fallback,
/// which works on every Git. Debug runtimes take it for
/// `ATLAS_GIT_CHECK_ATTR_SOURCE=0` (OS2's tests).
fn check_attr_has_source() -> bool {
    #[cfg(debug_assertions)]
    if std::env::var("ATLAS_GIT_CHECK_ATTR_SOURCE").as_deref() == Ok("0") {
        return false;
    }
    static HAS: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *HAS.get_or_init(|| {
        let mut command = Command::new(crate::platform::git());
        for (key, _) in std::env::vars_os() {
            if key.as_bytes().starts_with(b"GIT_") {
                command.env_remove(key);
            }
        }
        command
            .arg("--version")
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output()
            .ok()
            .and_then(|out| git_version(&String::from_utf8_lossy(&out.stdout)))
            .is_some_and(|version| version >= (2, 40))
    })
}

/// "git version 2.39.5 (Apple Git-154)" → (2, 39).
fn git_version(text: &str) -> Option<(u32, u32)> {
    let mut numbers = text.strip_prefix("git version ")?.split(['.', ' ']);
    Some((numbers.next()?.parse().ok()?, numbers.next()?.parse().ok()?))
}

fn drain(pipe: &mut impl Read, limit: usize) -> Result<(Vec<u8>, bool)> {
    let mut bytes = Vec::new();
    let mut truncated = false;
    let mut buffer = [0; 8192];
    loop {
        let n = pipe.read(&mut buffer)?;
        if n == 0 {
            break;
        }
        let keep = n.min(limit.saturating_sub(bytes.len()));
        bytes.extend_from_slice(&buffer[..keep]);
        truncated |= keep < n;
    }
    Ok((bytes, truncated))
}

pub fn creation_base(session: &Session, common: &Path) -> Result<String> {
    if let Some(base) = &session.base_commit {
        return validate_oid(base);
    }
    let file = File::open(common.join("atlas-iso/state.json")).context(
        "The workspace's starting commit is unavailable; Noon will not guess a comparison base",
    )?;
    let mut bytes = Vec::new();
    file.take((LIST_LIMIT + 1) as u64).read_to_end(&mut bytes)?;
    if bytes.len() > LIST_LIMIT {
        bail!("ISO metadata exceeds review limit");
    }
    let value: Value = serde_json::from_slice(&bytes)?;
    if value["schema_version"] != 2 {
        bail!("Unsupported ISO metadata version");
    }
    let entry = value["active_worktrees"].as_object().context("Missing ISO workspace metadata")?
        .values().find(|entry| entry["path"].as_str() == Some(&session.workspace) && entry["branch"].as_str() == Some(&session.branch))
        .context("The workspace's starting commit is unavailable; Noon will not compare against the current HEAD")?;
    validate_oid(
        entry["base_commit"]
            .as_str()
            .context("Missing starting commit")?,
    )
}
pub(crate) fn validate_oid(oid: &str) -> Result<String> {
    if !matches!(oid.len(), 40 | 64) || !oid.bytes().all(|b| b.is_ascii_hexdigit()) {
        bail!("Invalid starting commit");
    }
    Ok(oid.to_owned())
}

#[derive(Serialize)]
pub struct ChangedFile {
    pub id: String,
    pub path: String,
    /// Against the starting commit, working tree included.
    pub status: String,
    pub additions: Option<u64>,
    pub deletions: Option<u64>,
    pub binary: bool,
    /// `git diff <compare> HEAD`: committed on the branch and not yet on the target
    /// (`git diff <target>...HEAD`), or since the task started without a target.
    pub head_status: Option<String>,
    /// `git diff --cached`: changes to be committed.
    pub index_status: Option<String>,
    /// `git diff`: changes not staged for commit.
    pub worktree_status: Option<String>,
    /// LF1: the working-tree bytes were compared with the file's Git LFS
    /// pointer, so the disabled filter leaves nothing uncertain. With no
    /// `worktree_status` left they matched, and the file's diff is the staged one.
    #[serde(skip)]
    pub lfs_checked: bool,
}
pub struct Review {
    git: GitReader,
    base: String,
    session: Session,
    common: PathBuf,
    project_root: PathBuf,
    deadline: Instant,
    /// What the files are listed against: the merge base with the target when it
    /// descends from the starting commit (work already on the target isn't listed),
    /// otherwise the starting commit.
    compare: String,
    head: Option<String>,
    target: Option<(String, String)>,
    counts: Option<(u64, u64)>,
}
/// Fails closed unless `root` is its own top level and shares the registered common directory.
pub fn verify_identity(git: &GitReader, common: &Path) -> Result<()> {
    let top = PathBuf::from(git.text(&["rev-parse", "--show-toplevel"])?).canonicalize()?;
    let actual =
        PathBuf::from(git.text(&["rev-parse", "--path-format=absolute", "--git-common-dir"])?)
            .canonicalize()?;
    if top != git.root || actual != common.canonicalize()? {
        bail!("Workspace repository identity changed; review refused");
    }
    Ok(())
}
/// The session's verified workspace reader and exact creation commit.
pub fn owned_workspace(
    session: &Session,
    common: &Path,
    deadline: Instant,
) -> Result<(GitReader, String)> {
    let git = GitReader::until(Path::new(&session.workspace), deadline)?;
    verify_identity(&git, common)?;
    let base = creation_base(session, common)?;
    git.text(&["cat-file", "-t", &base]).and_then(|kind| {
        if kind == "commit" {
            Ok(())
        } else {
            bail!("Starting object is not a commit")
        }
    })?;
    Ok((git, base))
}
impl Review {
    pub fn new(session: Session, common: &Path, project_root: &Path) -> Result<Self> {
        Self::until(
            session,
            common,
            project_root,
            Instant::now() + Duration::from_secs(15),
        )
    }
    /// A review whose Git reads all end by `deadline` (FV1's statuses).
    pub fn until(
        session: Session,
        common: &Path,
        project_root: &Path,
        deadline: Instant,
    ) -> Result<Self> {
        let (git, base) = owned_workspace(&session, common, deadline)?;
        let mut review = Self {
            git,
            compare: base.clone(),
            base,
            session,
            common: common.to_path_buf(),
            project_root: project_root.to_path_buf(),
            deadline,
            head: None,
            target: None,
            counts: None,
        };
        review.head = review.git.text(&["rev-parse", "HEAD"]).ok();
        // The comparison is extra: a project folder that moved or changed identity
        // leaves it out (the fields null) instead of failing the review.
        if let (Some(head), Some((name, commit))) =
            (review.head.clone(), review.target().ok().flatten())
        {
            if let Ok(Some((counts, merge_base))) = review.ahead_behind(&head, &commit) {
                let not_ancestor = review
                    .git
                    .status_bytes(
                        &["merge-base", "--is-ancestor", &review.base, &merge_base],
                        0,
                    )
                    .map_or(true, |(not_ancestor, _, _)| not_ancestor);
                if !not_ancestor {
                    review.compare = merge_base;
                }
                review.counts = Some(counts);
                review.target = Some((name, commit));
            }
        }
        Ok(review)
    }
    /// `git diff --name-status` of one comparison, by raw path.
    fn name_status(&self, extra: &[&str], commits: &[&str]) -> Result<BTreeMap<Vec<u8>, String>> {
        let mut args = vec![
            "diff",
            "--name-status",
            "-z",
            "--no-ext-diff",
            "--no-textconv",
            "--no-color",
            "--no-renames",
            "--ignore-submodules=none",
        ];
        args.extend_from_slice(extra);
        args.extend_from_slice(commits);
        args.push("--");
        let raw = self.git.bytes(&args)?;
        let mut parts = raw.split(|b| *b == 0).filter(|p| !p.is_empty());
        let mut result = BTreeMap::new();
        while let Some(status) = parts.next() {
            let path = parts.next().context("Incomplete Git file listing")?;
            result.insert(path.to_vec(), std::str::from_utf8(status)?.to_owned());
        }
        Ok(result)
    }
    /// The branch checked out in the project root (`refs/heads/…`) and its commit, the way
    /// `git status` reports "Your branch is ahead of …". None when the project is detached,
    /// on something other than a local branch, or on the task's own branch.
    fn target(&self) -> Result<Option<(String, String)>> {
        let project = GitReader::until(&self.project_root, self.deadline)?;
        verify_identity(&project, &self.common)
            .context("Project repository identity changed; review refused")?;
        let Some(raw) = crate::integration::symbolic_head(&project)? else {
            return Ok(None);
        };
        let Ok(name) = String::from_utf8(raw) else {
            return Ok(None);
        };
        if !name.starts_with("refs/heads/") || name == format!("refs/heads/{}", self.session.branch)
        {
            return Ok(None);
        }
        Ok(crate::integration::commit(&project, &name)?.map(|commit| (name, commit)))
    }
    /// `git rev-list --left-right --count <head>...<target>`: (ahead, behind) and the
    /// merge base, or None when the two share no history.
    fn ahead_behind(&self, head: &str, target: &str) -> Result<Option<((u64, u64), String)>> {
        let (none, merge_base, _) = self.git.status_bytes(&["merge-base", head, target], 4096)?;
        if none {
            return Ok(None);
        }
        let merge_base = validate_oid(String::from_utf8(merge_base)?.trim_end())?;
        let counts = self.git.text(&[
            "rev-list",
            "--left-right",
            "--count",
            &format!("{head}...{target}"),
        ])?;
        let mut fields = counts.split_whitespace();
        let (Some(ahead), Some(behind)) = (fields.next(), fields.next()) else {
            bail!("Unexpected rev-list output");
        };
        Ok(Some(((ahead.parse()?, behind.parse()?), merge_base)))
    }
    fn diff_args<'a>(&'a self, format: &'a str) -> Vec<&'a str> {
        vec![
            "diff",
            format,
            "--no-ext-diff",
            "--no-textconv",
            "--no-color",
            "--no-renames",
            "--ignore-submodules=none",
            &self.compare,
            "--",
        ]
    }
    /// Line counts against the compare commit, working tree included, or with
    /// `cached` the index only, for files already in `files`.
    fn numstat(&self, cached: bool, files: &mut BTreeMap<Vec<u8>, ChangedFile>) -> Result<()> {
        let mut args = self.diff_args("--numstat");
        args.insert(2, "-z");
        if cached {
            args.insert(2, "--cached");
        }
        for record in self
            .git
            .bytes(&args)?
            .split(|b| *b == 0)
            .filter(|p| !p.is_empty())
        {
            let mut fields = record.splitn(3, |b| *b == b'\t');
            let added = fields.next().context("Missing added count")?;
            let removed = fields.next().context("Missing removed count")?;
            let path = fields.next().context("Missing stat path")?;
            if let Some(file) = files.get_mut(path) {
                file.binary = added == b"-";
                file.additions = std::str::from_utf8(added)?.parse().ok();
                file.deletions = std::str::from_utf8(removed)?.parse().ok();
            }
        }
        Ok(())
    }
    pub fn files(&self) -> Result<Vec<ChangedFile>> {
        let mut files: BTreeMap<Vec<u8>, ChangedFile> = BTreeMap::new();
        let mut args = self.diff_args("--name-status");
        args.insert(2, "-z");
        let raw = self.git.bytes(&args)?;
        let mut parts = raw.split(|b| *b == 0).filter(|p| !p.is_empty());
        while let Some(status) = parts.next() {
            let path = parts.next().context("Incomplete Git file listing")?;
            files.insert(path.to_vec(), changed(path, std::str::from_utf8(status)?));
        }
        self.numstat(false, &mut files)?;
        for path in self
            .git
            .bytes(&["ls-files", "--others", "--exclude-standard", "-z"])?
            .split(|b| *b == 0)
            .filter(|p| !p.is_empty())
        {
            // A staged deletion and an untracked replacement can share a path.
            // Keep both operations reviewable rather than hiding the new content.
            let mut key = path.to_vec();
            key.push(0);
            let mut file = changed(path, "?");
            file.id = format!("untracked:{}", file.id);
            files.insert(key, file);
        }
        for record in self
            .git
            .bytes(&["ls-files", "--unmerged", "-z"])?
            .split(|b| *b == 0)
            .filter(|p| !p.is_empty())
        {
            let path = record
                .splitn(2, |b| *b == b'\t')
                .nth(1)
                .context("Missing conflict path")?;
            files
                .entry(path.to_vec())
                .or_insert_with(|| changed(path, "U"))
                .status = "U".into();
        }
        // Where each change stands, as `git status` reports it. A file committed and
        // then changed back in the working tree is listed by its commit alone.
        let head = self.name_status(&[], &[&self.compare, "HEAD"])?;
        let index = self.name_status(&["--cached"], &["HEAD"])?;
        let worktree = self.name_status(&[], &[])?;
        for (listing, pick) in [(&head, 0usize), (&index, 1), (&worktree, 2)] {
            for (path, status) in listing {
                let file = files
                    .entry(path.clone())
                    .or_insert_with(|| changed(path, status));
                match pick {
                    0 => file.head_status = Some(status.clone()),
                    1 => file.index_status = Some(status.clone()),
                    _ => file.worktree_status = Some(status.clone()),
                }
            }
        }
        if files.len() > 10_000 {
            bail!("More than 10,000 changed files; review in an external editor");
        }
        self.check_lfs(&mut files);
        Ok(files.into_values().collect())
    }
    /// LF1: a working-tree change to a Git LFS file is checked against its
    /// pointer (size and SHA-256), never by running Git LFS. Matching content
    /// leaves the list, or, when the file is also committed or staged, is listed
    /// by that change alone. Anything that can't be checked (no pointer in the
    /// index, a link, the time running out) stays listed as before.
    fn check_lfs(&self, files: &mut BTreeMap<Vec<u8>, ChangedFile>) {
        // Only when the user's Git has LFS set up: then Atlas's disabled filter is
        // what makes such a file look changed.
        if !self.git.disabled_filters.contains("lfs") {
            return;
        }
        let candidates: Vec<Vec<u8>> = files
            .iter()
            .filter(|(key, file)| {
                key.last() != Some(&0)
                    && file.status != "U"
                    && file.worktree_status.as_deref() == Some("M")
            })
            .map(|(key, _)| key.clone())
            .take(LFS_CANDIDATES)
            .collect();
        if candidates.is_empty() {
            return;
        }
        let Ok(pointers) = self.lfs_pointers(&candidates) else {
            return;
        };
        // Smallest first, for at most two seconds per review so Changes stays
        // quick (a large file continues next time), and never into the last
        // second of the review's deadline.
        let deadline = self
            .deadline
            .checked_sub(Duration::from_secs(1))
            .unwrap_or(self.deadline)
            .min(Instant::now() + LFS_SECONDS);
        let mut unchanged = Vec::new();
        for (path, pointer) in pointers {
            let Ok(mut file) = self.workspace_file(&path) else {
                continue;
            };
            let key = (self.git.root.clone(), path.clone());
            let Ok(same) = crate::lfs::matches(&mut file, key, &pointer, deadline) else {
                continue;
            };
            let Some(entry) = files.get_mut(&path) else {
                continue;
            };
            entry.lfs_checked = true;
            if same {
                entry.worktree_status = None;
                if entry.head_status.is_none() && entry.index_status.is_none() {
                    files.remove(&path);
                } else {
                    unchanged.push(path);
                }
            }
        }
        if unchanged.is_empty() {
            return;
        }
        // Committed or staged too: what's listed is the compare commit against the
        // index, the working tree being the same as it.
        let mut staged: BTreeMap<Vec<u8>, ChangedFile> = unchanged
            .iter()
            .filter_map(|path| Some((path.clone(), files.remove(path)?)))
            .collect();
        if let Ok(statuses) = self.name_status(&["--cached"], &[&self.compare]) {
            for (path, file) in staged.iter_mut() {
                if let Some(status) = statuses.get(path) {
                    file.status = status.clone();
                }
            }
        }
        let _ = self.numstat(true, &mut staged);
        files.extend(staged);
    }
    /// The index pointers of `paths` whose `filter` attribute is `lfs`, smallest
    /// content first. A path whose index entry isn't a regular file unchanged in
    /// mode, or whose blob isn't a pointer, is left out.
    fn lfs_pointers(&self, paths: &[Vec<u8>]) -> Result<Vec<(Vec<u8>, crate::lfs::Pointer)>> {
        let mut input = Vec::new();
        for path in paths {
            input.extend_from_slice(path);
            input.push(0);
        }
        let lfs: BTreeSet<Vec<u8>> = self
            .git
            .filter_values(input, None)?
            .into_iter()
            .filter(|(_, value)| value == b"lfs")
            .map(|(path, _)| path)
            .collect();
        if lfs.is_empty() {
            return Ok(vec![]);
        }
        // The index side of `git diff --raw`: object IDs as hex only, so no path
        // ever enters Git's object syntax.
        let raw = self.git.bytes(&[
            "diff",
            "--raw",
            "-z",
            "--no-abbrev",
            "--no-ext-diff",
            "--no-textconv",
            "--no-renames",
            "--ignore-submodules=none",
            "--",
        ])?;
        let mut blobs: BTreeMap<Vec<u8>, String> = BTreeMap::new();
        let mut parts = raw.split(|b| *b == 0).filter(|p| !p.is_empty());
        while let Some(meta) = parts.next() {
            let path = parts.next().context("Incomplete Git raw listing")?;
            let meta = std::str::from_utf8(meta)?;
            let fields: Vec<&str> = meta.trim_start_matches(':').split(' ').collect();
            let [source_mode, target_mode, oid, _, status] = fields[..] else {
                bail!("Unexpected Git raw listing");
            };
            if status == "M"
                && source_mode == target_mode
                && matches!(source_mode, "100644" | "100755")
                && lfs.contains(path)
            {
                blobs.insert(path.to_vec(), validate_oid(oid)?);
            }
        }
        let found = self
            .git
            .lfs_pointer_blobs(blobs.values().cloned().collect())?;
        let mut pointers: Vec<(Vec<u8>, crate::lfs::Pointer)> = blobs
            .into_iter()
            .filter_map(|(path, oid)| Some((path, found.get(&oid)?.clone())))
            .collect();
        pointers.sort_by_key(|(_, pointer)| pointer.size);
        Ok(pointers)
    }
    pub fn summary(&self) -> Result<Value> {
        let head = match &self.head {
            Some(head) => head.clone(),
            None => self.git.text(&["rev-parse", "HEAD"])?,
        };
        let (target, counts) = (&self.target, self.counts);
        let files = self.files()?;
        // RG5: files are read with configured Git filters switched off, so a
        // working-tree change to a file that uses one can be listed when there is
        // none (committed and staged changes compare stored blobs, unaffected).
        // Git LFS files checked against their pointers (LF1) are certain. An
        // unreadable answer leaves the note out rather than failing the review.
        let mut listed = Vec::new();
        for file in files
            .iter()
            .filter(|f| f.status != "?" && f.worktree_status.is_some() && !f.lfs_checked)
        {
            if let Ok(path) = STANDARD.decode(&file.id) {
                listed.extend(path);
                listed.push(0);
            }
        }
        let content_filter = self
            .git
            .paths_use_disabled_filter(listed, None)
            .unwrap_or(false);
        Ok(
            json!({"session_id":self.session.id, "base_commit":self.base,
            "compare_commit":self.compare, "head_commit":head,
            "target_ref":target.as_ref().map(|t| t.0.clone()),
            "target_commit":target.as_ref().map(|t| t.1.clone()),
            "ahead":counts.map(|c| c.0), "behind":counts.map(|c| c.1),
            "files":files, "content_filter":content_filter,
            "observed_at":crate::protocol::now()}),
        )
    }
    pub fn patch(&self, id: &str) -> Result<Value> {
        let file = self
            .files()?
            .into_iter()
            .find(|f| f.id == id)
            .context("File is no longer changed; refresh the review")?;
        let path = STANDARD.decode(id.strip_prefix("untracked:").unwrap_or(id))?;
        let (bytes, truncated) = if file.status == "?" {
            self.untracked(&path)?
        } else {
            let mut args: Vec<OsString> = self
                .diff_args("--patch")
                .iter()
                .map(OsString::from)
                .collect();
            args.insert(2, "--no-color".into());
            // LF1: the working tree matched the LFS pointer; show what's staged.
            if file.lfs_checked && file.worktree_status.is_none() {
                args.insert(2, "--cached".into());
            }
            args.push(OsStr::from_bytes(&path).to_owned());
            self.git.command(&args, PATCH_LIMIT, false)?
        };
        let binary = file.binary || bytes.contains(&0);
        Ok(
            json!({"session_id":self.session.id, "file_id":id, "path":file.path,
            "patch":if binary { String::new() } else { String::from_utf8_lossy(&bytes).into_owned() },
            "binary":binary, "truncated":truncated, "observed_at":crate::protocol::now()}),
        )
    }
    /// The workspace path of raw `relative`, each parent a real folder, so a
    /// symlink never leads out of the workspace.
    fn workspace_path(&self, raw: &[u8]) -> Result<PathBuf> {
        crate::files::resolve(&self.git.root, raw)
    }
    /// A tracked regular file of the workspace, opened without following a link
    /// or blocking on a FIFO or device.
    fn workspace_file(&self, raw: &[u8]) -> Result<File> {
        crate::files::open_regular(&self.git.root, raw)
    }
    fn untracked(&self, raw: &[u8]) -> Result<(Vec<u8>, bool)> {
        // Do not follow symlinks out of the workspace or block on FIFOs/devices.
        let relative = Path::new(OsStr::from_bytes(raw));
        let path = self.workspace_path(raw)?;
        let metadata = path.symlink_metadata()?;
        let bytes = if metadata.file_type().is_symlink() {
            std::fs::read_link(path)?.as_os_str().as_bytes().to_vec()
        } else {
            if !metadata.is_file() {
                bail!("Preview is available for regular files and symlinks only");
            }
            let file = OpenOptions::new()
                .read(true)
                .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                .open(path)?;
            if !file.metadata()?.is_file() {
                bail!("File type changed; refresh the review");
            }
            let mut bytes = Vec::new();
            file.take((PATCH_LIMIT + 1) as u64)
                .read_to_end(&mut bytes)?;
            bytes
        };
        if bytes.contains(&0) {
            return Ok((vec![0], bytes.len() > PATCH_LIMIT));
        }
        let truncated = bytes.len() > PATCH_LIMIT;
        let text = String::from_utf8_lossy(&bytes[..bytes.len().min(PATCH_LIMIT)]);
        let mut patch = format!("New file: {}\n", relative.display());
        for line in text.split_inclusive('\n') {
            patch.push('+');
            patch.push_str(line);
        }
        if !text.is_empty() && !text.ends_with('\n') {
            patch.push_str("\n\\ No newline at end of file\n");
        }
        // Added-line prefixes can double the size of a newline-heavy file.
        let mut result = patch.into_bytes();
        let truncated = truncated || result.len() > PATCH_LIMIT;
        result.truncate(PATCH_LIMIT);
        Ok((result, truncated))
    }
}
fn changed(path: &[u8], status: &str) -> ChangedFile {
    ChangedFile {
        id: STANDARD.encode(path),
        path: String::from_utf8_lossy(path).into_owned(),
        status: status.to_owned(),
        additions: None,
        deletions: None,
        binary: false,
        head_status: None,
        index_status: None,
        worktree_status: None,
        lfs_checked: false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn git(root: &Path, args: &[&str]) -> String {
        let out = Command::new(crate::platform::git())
            .current_dir(root)
            .args(args)
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .output()
            .unwrap();
        assert!(out.status.success(), "{args:?}");
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    }

    #[test]
    fn a_commits_filter_attributes_read_the_same_without_check_attr_source() {
        // OS2: Merge's check reads each tip's filter attributes. Git 2.40's
        // `check-attr --source` and the temporary-index fallback for older Git
        // (macOS 14's 2.39.5) agree, and both read the commit, not the work tree.
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("repo");
        std::fs::create_dir(&root).unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        for (key, value) in [
            ("user.email", "a@b"),
            ("user.name", "a"),
            ("filter.lfs.clean", "cat"),
            ("filter.lfs.smudge", "cat"),
        ] {
            git(&root, &["config", key, value]);
        }
        std::fs::write(root.join(".gitattributes"), "*.bin filter=lfs\n").unwrap();
        std::fs::write(root.join("a.bin"), "x").unwrap();
        std::fs::write(root.join("a.txt"), "y").unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "marked"]);
        let marked = git(&root, &["rev-parse", "HEAD"]);
        std::fs::write(root.join(".gitattributes"), "").unwrap();
        git(&root, &["commit", "-qam", "unmarked"]);
        let unmarked = git(&root, &["rev-parse", "HEAD"]);
        // The work tree marks both, uncommitted: only reads without a commit see it.
        std::fs::write(
            root.join(".gitattributes"),
            "*.bin filter=lfs\n*.txt filter=lfs\n",
        )
        .unwrap();
        let index = std::fs::read(root.join(".git/index")).unwrap();
        let reader = GitReader::until(&root, Instant::now() + Duration::from_secs(60)).unwrap();
        assert!(reader.disabled_filters.contains("lfs"));
        let paths = b"a.bin\0a.txt\0".to_vec();
        let pair = |path: &str, value: &str| (path.as_bytes().to_vec(), value.as_bytes().to_vec());
        // `--source` only where this Git has it (GitHub's macOS runner has
        // 2.39.5); the fallback everywhere.
        let ways: &[bool] = if check_attr_has_source() {
            &[true, false]
        } else {
            &[false]
        };
        for &has_source in ways {
            let values = |source: &str| {
                reader
                    .filter_values_with(paths.clone(), Some(source), has_source)
                    .unwrap()
            };
            assert_eq!(
                values(&marked),
                vec![pair("a.bin", "lfs"), pair("a.txt", "unspecified")],
                "has_source {has_source}"
            );
            assert_eq!(
                values(&unmarked),
                vec![pair("a.bin", "unspecified"), pair("a.txt", "unspecified")],
                "has_source {has_source}"
            );
        }
        assert_eq!(
            reader
                .filter_values_with(paths.clone(), None, false)
                .unwrap(),
            vec![pair("a.bin", "lfs"), pair("a.txt", "lfs")]
        );
        // The repository's own index is untouched, and only a commit ID is read.
        assert_eq!(std::fs::read(root.join(".git/index")).unwrap(), index);
        // A nested `.gitattributes` outside a cone-mode sparse checkout's cone
        // still counts (the review's case; Git 2.39's `--cached` alone skips it).
        std::fs::create_dir_all(root.join("assets")).unwrap();
        std::fs::create_dir_all(root.join("other")).unwrap();
        std::fs::write(root.join(".gitattributes"), "").unwrap();
        std::fs::write(root.join("assets/.gitattributes"), "*.psd filter=lfs\n").unwrap();
        std::fs::write(root.join("assets/a.psd"), "p").unwrap();
        std::fs::write(root.join("other/b.txt"), "b").unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "nested"]);
        let nested = git(&root, &["rev-parse", "HEAD"]);
        git(&root, &["sparse-checkout", "set", "--cone", "other"]);
        let sparse = GitReader::until(&root, Instant::now() + Duration::from_secs(60)).unwrap();
        for &has_source in ways {
            assert_eq!(
                sparse
                    .filter_values_with(b"assets/a.psd\0".to_vec(), Some(&nested), has_source)
                    .unwrap(),
                vec![pair("assets/a.psd", "lfs")],
                "sparse, has_source {has_source}"
            );
        }
        assert!(reader
            .filter_values_with(paths, Some("--output=x"), false)
            .is_err());
        assert_eq!(
            git_version("git version 2.39.5 (Apple Git-154)"),
            Some((2, 39))
        );
        assert_eq!(git_version("git version 2.54.0"), Some((2, 54)));
        assert_eq!(git_version("not git"), None);
    }
}
