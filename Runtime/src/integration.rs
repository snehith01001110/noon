//! Read-only integration preflight (G13-A). Computes whether the session branch's
//! exact commit merges into a local target branch without touching any ref, index
//! or worktree. `merge-tree --write-tree` may add unreachable objects to the shared
//! object store; nothing references them. The result is advisory and bound to the
//! source/target commits it reports: either moving during the check yields `stale`.
use crate::{
    database::Session,
    review::{self, GitReader},
};
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashMap},
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

const CONFLICT_LIMIT: usize = 500;
/// Raw path bytes across listed conflicts. JSON can expand control characters
/// sixfold, so this keeps a response well inside the app's review cache budget.
const CONFLICT_PATH_BYTES: usize = 256 * 1024;
pub(crate) const MERGE_OUTPUT_LIMIT: usize = 1024 * 1024;
const UNTRACKED_LIMIT: usize = 20;

/// Accepts a short branch name or `refs/heads/<name>`; returns the full ref.
pub fn target_ref(value: &str) -> Result<String> {
    if value.is_empty() || value.len() > 255 || value.bytes().any(|b| b < 0x20 || b == 0x7f) {
        bail!("Invalid target branch");
    }
    if value.starts_with("refs/") && !value.starts_with("refs/heads/") {
        bail!("Only local branches can be integration targets");
    }
    if value.starts_with('-') {
        bail!("Invalid target branch");
    }
    Ok(if value.starts_with("refs/heads/") {
        value.to_owned()
    } else {
        format!("refs/heads/{value}")
    })
}

/// The commit this exact ref points to. `rev-parse refs/heads/x` would fall back to
/// `refs/remotes/refs/heads/x` or `refs/tags/refs/heads/x` when the branch is missing.
/// Callers pass names without glob characters (`check-ref-format` or Atlas-generated).
pub(crate) fn commit(git: &GitReader, reference: &str) -> Result<Option<String>> {
    let (_, bytes, truncated) = git.status_bytes(
        &[
            "for-each-ref",
            "--count=1",
            "--format=%(refname)%00%(objecttype)%00%(objectname)",
            "--",
            reference,
        ],
        4096,
    )?;
    if truncated {
        bail!("Unexpected ref listing");
    }
    // Sorted by name, an exact match precedes `<reference>/…`, which is a different ref.
    let line = bytes.strip_suffix(b"\n").unwrap_or(&bytes);
    let mut fields = line.split(|b| *b == 0);
    match (fields.next(), fields.next(), fields.next(), fields.next()) {
        (Some(name), Some(b"commit"), Some(oid), None)
            if name == reference.as_bytes()
                && matches!(oid.len(), 40 | 64)
                && oid.iter().all(u8::is_ascii_hexdigit) =>
        {
            Ok(Some(String::from_utf8(oid.to_vec())?))
        }
        _ => Ok(None),
    }
}

/// HEAD's symbolic target as raw bytes, or `None` when detached.
pub(crate) fn symbolic_head(git: &GitReader) -> Result<Option<Vec<u8>>> {
    let (detached, bytes, _) = git.status_bytes(&["symbolic-ref", "-q", "HEAD"], 4096)?;
    Ok((!detached).then(|| bytes.strip_suffix(b"\n").unwrap_or(&bytes).to_vec()))
}

/// Where the target branch is checked out, and that worktree. Atlas workspaces take
/// precedence because a merge must never move a branch underneath an agent.
fn checkout(
    git: &GitReader,
    root: &Path,
    target: &str,
    workspaces: &[PathBuf],
) -> Result<(&'static str, Option<PathBuf>)> {
    let raw = git.bytes(&["worktree", "list", "--porcelain", "-z"])?;
    let mut path: Option<PathBuf> = None;
    let mut found = "none";
    let mut found_path = None;
    let rank = |kind: &str| {
        ["none", "project_root", "linked_worktree", "atlas_workspace"]
            .iter()
            .position(|k| *k == kind)
            .unwrap_or(0)
    };
    for field in raw.split(|b| *b == 0) {
        if field.is_empty() {
            path = None;
        } else if let Some(value) = field.strip_prefix(b"worktree ") {
            let value = PathBuf::from(std::ffi::OsStr::from_bytes(value));
            path = Some(value.canonicalize().unwrap_or(value));
        } else if field.strip_prefix(b"branch ") == Some(target.as_bytes()) {
            let kind = match &path {
                Some(p) if workspaces.contains(p) => "atlas_workspace",
                Some(p) if p == root => "project_root",
                _ => "linked_worktree",
            };
            if rank(kind) > rank(found) {
                found = kind;
                found_path = path.clone();
            }
        }
    }
    Ok((found, found_path))
}

/// Advisory: tracked changes in the worktree where the target is checked out, which
/// would make a merge refuse. `None` when filtered files make the answer unreliable.
/// The merge re-checks with the user's own configuration before writing.
fn target_dirty(worktree: &Path, deadline: Instant) -> Result<Option<bool>> {
    let git = GitReader::until(worktree, deadline)?;
    if git.has_filtered_tracked_files()? {
        return Ok(None);
    }
    let (_, changes, truncated) = git.status_bytes(
        &[
            "status",
            "--porcelain=v2",
            "-z",
            "--untracked-files=no",
            "--ignore-submodules=none",
        ],
        4096,
    )?;
    Ok(Some(truncated || !changes.is_empty()))
}

/// Committed work is what merges; report everything else as excluded, or `None`
/// when it cannot be counted: disabled filters make the comparison unreliable, or
/// HEAD has no commit (for example, the session branch was deleted while checked out).
fn uncommitted(git: &GitReader) -> Result<Option<usize>> {
    let (no_head, _, _) = git.status_bytes(
        &[
            "rev-parse",
            "--verify",
            "--quiet",
            "--end-of-options",
            "HEAD^{commit}",
        ],
        4096,
    )?;
    if no_head || git.has_filtered_tracked_files()? {
        return Ok(None);
    }
    // The agent may be using its index: Git refreshes a copy (`review/index.rs`).
    let index = git.private_index()?;
    let changed = [
        "diff",
        "--name-only",
        "-z",
        "--no-ext-diff",
        "--no-textconv",
        "--no-renames",
        "--ignore-submodules=none",
        "HEAD",
        "--",
    ];
    let mut paths: Vec<Vec<u8>> = git
        .listed_with(&index, &changed)?
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .map(<[u8]>::to_vec)
        .collect();
    paths.extend(
        git.bytes(&["ls-files", "--others", "--exclude-standard", "-z"])?
            .split(|b| *b == 0)
            .filter(|p| !p.is_empty())
            .map(|p| [p, b"\0"].concat()),
    );
    paths.sort();
    paths.dedup();
    Ok(Some(paths.len()))
}

pub(crate) struct Conflicts {
    pub(crate) tree: String,
    pub(crate) entries: Vec<(Vec<u8>, Vec<String>)>,
    pub(crate) truncated: bool,
}

/// `merge-tree --write-tree --name-only -z --messages`: tree OID, conflicted names,
/// an empty terminator, then `count, paths…, type, message` groups.
pub(crate) fn parse(raw: &[u8], truncated: bool) -> Result<Conflicts> {
    let mut fields: Vec<&[u8]> = raw.split(|b| *b == 0).collect();
    // The remainder after the final NUL is empty for complete output and partial
    // when the read was cut off; never interpret it.
    fields.pop();
    let mut fields = fields.into_iter();
    let tree = fields.next().context("Missing merge result")?;
    if !matches!(tree.len(), 40 | 64) || !tree.iter().all(u8::is_ascii_hexdigit) {
        bail!("Unexpected merge result");
    }
    let mut kinds: BTreeMap<Vec<u8>, Vec<String>> = BTreeMap::new();
    let mut order = vec![];
    let mut complete = false;
    for name in fields.by_ref() {
        if name.is_empty() {
            complete = true;
            break;
        }
        if kinds.insert(name.to_vec(), vec![]).is_none() {
            order.push(name.to_vec());
        }
    }
    if !complete && !truncated {
        bail!("Incomplete merge conflict listing");
    }
    // Message groups attach conflict types to listed paths; Auto-merging and other
    // informational types are not conflicts. An incomplete name listing has
    // already consumed every field, so this loop ends immediately.
    while let Some(count) = fields.next() {
        let Some(count) = std::str::from_utf8(count)
            .ok()
            .and_then(|c| c.parse::<usize>().ok())
        else {
            if truncated {
                break;
            }
            bail!("Malformed merge message");
        };
        let paths: Vec<_> = fields.by_ref().take(count).collect();
        let (Some(kind), Some(_message)) = (fields.next(), fields.next()) else {
            if truncated {
                break;
            }
            bail!("Incomplete merge message");
        };
        if paths.len() != count {
            break;
        }
        let Some(kind) = std::str::from_utf8(kind)
            .ok()
            .and_then(|k| k.strip_prefix("CONFLICT ("))
            .and_then(|k| k.strip_suffix(')'))
        else {
            continue;
        };
        for path in paths {
            if let Some(list) = kinds.get_mut(path) {
                if !list.iter().any(|k| k == kind) {
                    list.push(kind.to_owned());
                }
            }
        }
    }
    // Only an incomplete name listing or these bounds omit conflicting paths. Cut-off
    // messages leave some kinds unknown, which the listing shows as plain conflicts.
    let listed = order.len();
    let mut bytes = 0;
    let entries: Vec<_> = order
        .into_iter()
        .take(CONFLICT_LIMIT)
        .take_while(|path| {
            bytes += path.len();
            bytes <= CONFLICT_PATH_BYTES
        })
        .map(|path| {
            let list = kinds.remove(&path).unwrap_or_default();
            (path, list)
        })
        .collect();
    Ok(Conflicts {
        tree: String::from_utf8(tree.to_vec())?,
        truncated: !complete || entries.len() < listed,
        entries,
    })
}

pub(crate) fn changed_paths(git: &GitReader, from: &str, to: &str) -> Result<Vec<u8>> {
    git.bytes(&[
        "diff",
        "--name-only",
        "-z",
        "--no-ext-diff",
        "--no-textconv",
        "--no-renames",
        from,
        to,
        "--",
    ])
}

/// Paths the merge would write over something untracked in the target worktree, at most
/// `UNTRACKED_LIMIT`. Git refuses to overwrite untracked files itself but silently
/// replaces ignored ones (a `.env` an agent force-committed), which Git never stored.
/// Counted: an added path that exists in the worktree and isn't tracked under any case
/// (APFS ignores case), a parent of one that exists as a non-directory, and anything
/// untracked inside a tracked folder the merge replaces with a file.
pub(crate) fn untracked_in_target(
    git: &GitReader,
    worktree: &Path,
    target: &str,
    tree: &str,
    deadline: Instant,
) -> Result<Vec<Vec<u8>>> {
    let added = git.bytes(&[
        "diff",
        "--name-only",
        "-z",
        "--no-ext-diff",
        "--no-textconv",
        "--no-renames",
        "--diff-filter=A",
        target,
        tree,
        "--",
    ])?;
    let metadata = |path: &[u8]| {
        worktree
            .join(std::ffi::OsStr::from_bytes(path))
            .symlink_metadata()
            .ok()
    };
    let mut tracked = TargetTree {
        git,
        target,
        listings: HashMap::new(),
    };
    let mut found: Vec<Vec<u8>> = vec![];
    let mut replaced_folders: Vec<Vec<u8>> = vec![];
    for path in added.split(|b| *b == 0).filter(|p| !p.is_empty()) {
        let parents = path
            .iter()
            .enumerate()
            .filter(|(_, b)| **b == b'/')
            .map(|(end, _)| &path[..end])
            .filter(|parent| metadata(parent).is_some_and(|meta| !meta.is_dir()));
        let itself = Some(path).filter(|path| metadata(path).is_some());
        for candidate in parents.chain(itself) {
            if found.iter().any(|f| f == candidate) {
                continue;
            }
            match tracked.lookup(candidate)? {
                None => found.push(candidate.to_vec()),
                Some((name, true)) if candidate == path => replaced_folders.push(name),
                Some(_) => {}
            }
            if found.len() == UNTRACKED_LIMIT {
                return Ok(found);
            }
        }
    }
    if !replaced_folders.is_empty() {
        let reader = GitReader::until(worktree, deadline)?;
        let mut args = vec!["ls-files", "-z", "--others", "--directory", "--"];
        let folders: Vec<String> = replaced_folders
            .iter()
            .map(|f| String::from_utf8_lossy(f).into_owned())
            .collect();
        args.extend(folders.iter().map(String::as_str));
        let listing = reader.bytes(&args)?;
        found.extend(
            listing
                .split(|b| *b == 0)
                .filter(|p| !p.is_empty())
                .take(UNTRACKED_LIMIT - found.len())
                .map(<[u8]>::to_vec),
        );
    }
    Ok(found)
}

/// The target commit's entries, looked up one folder at a time and ignoring ASCII case
/// as APFS does. Listings are cached: a merge adding thousands of files under one
/// folder lists it once.
struct TargetTree<'a> {
    git: &'a GitReader,
    target: &'a str,
    listings: HashMap<Vec<u8>, Vec<(Vec<u8>, bool)>>,
}

impl TargetTree<'_> {
    /// The tracked path's own spelling and whether it is a folder, or `None`.
    fn lookup(&mut self, path: &[u8]) -> Result<Option<(Vec<u8>, bool)>> {
        let mut found: Vec<u8> = vec![];
        let mut folder = true;
        for component in path.split(|b| *b == b'/') {
            if !folder {
                return Ok(None);
            }
            let Some((name, is_folder)) = self
                .list(&found)?
                .iter()
                .find(|(name, _)| name.eq_ignore_ascii_case(component))
                .cloned()
            else {
                return Ok(None);
            };
            if !found.is_empty() {
                found.push(b'/');
            }
            found.extend_from_slice(&name);
            folder = is_folder;
        }
        Ok(Some((found, folder)))
    }

    fn list(&mut self, folder: &[u8]) -> Result<&Vec<(Vec<u8>, bool)>> {
        if !self.listings.contains_key(folder) {
            let spec = format!("{}/", String::from_utf8_lossy(folder));
            let mut args = vec!["ls-tree", "-z", "--full-tree", self.target];
            if !folder.is_empty() {
                args.extend(["--", spec.as_str()]);
            }
            let entries = self
                .git
                .bytes(&args)?
                .split(|b| *b == 0)
                .filter_map(|entry| {
                    let tab = entry.iter().position(|b| *b == b'\t')?;
                    let name = entry[tab + 1..].rsplit(|b| *b == b'/').next()?.to_vec();
                    let kind = entry[..tab].split(|b| *b == b' ').nth(1)?;
                    Some((name, kind == b"tree"))
                })
                .collect();
            self.listings.insert(folder.to_vec(), entries);
        }
        Ok(&self.listings[folder])
    }
}

/// A preflight answer plus what a merge needs: the clean merge tree and the worktree
/// where the target is checked out. Neither is authority on its own; G13-B re-checks.
pub struct Inspection {
    pub value: Value,
    pub tree: Option<String>,
    pub worktree: Option<PathBuf>,
}

pub fn preflight(
    session: Session,
    identity: &crate::repository_identity::Repository,
    requested_target: Option<String>,
    workspaces: Vec<PathBuf>,
) -> Result<Value> {
    Ok(inspect(session, identity, requested_target, workspaces)?.value)
}

pub fn inspect(
    session: Session,
    identity: &crate::repository_identity::Repository,
    requested_target: Option<String>,
    workspaces: Vec<PathBuf>,
) -> Result<Inspection> {
    identity.validate()?;
    let root = identity.root();
    let common = identity.common();
    let deadline = Instant::now() + Duration::from_secs(15);
    let workspaces: Vec<PathBuf> = workspaces
        .into_iter()
        .filter_map(|path| path.canonicalize().ok())
        .collect();
    let (workspace, base) = review::owned_workspace(&session, common, deadline)?;
    let project = GitReader::until(root, deadline)?;
    review::verify_identity(&project, common)
        .context("Project repository identity changed; integration check refused")?;
    let source_ref = format!("refs/heads/{}", session.branch);
    let on_branch = symbolic_head(&workspace)?.as_deref() == Some(source_ref.as_bytes());
    let excluded = uncommitted(&workspace)?;
    let explicit = requested_target.is_some();
    // Git lets HEAD name any ref under refs/, including remote-tracking refs and tags.
    let (target, local) = match requested_target {
        Some(value) => (Some(target_ref(&value)?), true),
        None => match symbolic_head(&project)? {
            None => (None, true),
            Some(raw) => match String::from_utf8(raw) {
                Ok(name) => {
                    let local = name.starts_with("refs/heads/");
                    (Some(name), local)
                }
                Err(error) => (
                    Some(String::from_utf8_lossy(error.as_bytes()).into()),
                    false,
                ),
            },
        },
    };
    let branch = target.as_ref().filter(|_| local);
    if let Some(target) = branch {
        let (invalid, _, _) = project.status_bytes(&["check-ref-format", target], 4096)?;
        if invalid {
            bail!("Invalid target branch");
        }
    }
    let source = commit(&project, &source_ref)?;
    let target_commit = match branch {
        Some(t) => commit(&project, t)?,
        None => None,
    };
    let (checkout, worktree) = match branch {
        Some(t) => checkout(&project, &project.root, t, &workspaces)?,
        None => ("none", None),
    };
    let mut response = json!({
        "session_id": session.id,
        "source_ref": source_ref,
        "source_commit": source,
        "base_commit": base,
        "workspace_on_session_branch": on_branch,
        "excluded_uncommitted": excluded,
        "target_ref": target,
        "target_commit": target_commit,
        "target_checkout": checkout,
        "target_worktree": worktree.as_ref().filter(|_| checkout != "atlas_workspace")
            .map(|path| path.to_string_lossy()),
        "merge_base": null,
        "target_worktree_dirty": null,
        "result": "unavailable",
        "reason": null,
        "conflicts": [],
        "conflicts_truncated": false,
        "observed_at": crate::protocol::now(),
    });
    let unavailable = |mut value: Value, reason: &str| -> Result<Inspection> {
        value["reason"] = reason.into();
        Ok(Inspection {
            value,
            tree: None,
            worktree: None,
        })
    };
    let Some(source) = source else {
        return unavailable(response, "source_missing");
    };
    let Some(target) = target else {
        return unavailable(response, "target_detached");
    };
    if !local {
        return unavailable(response, "target_not_local_branch");
    }
    if target == source_ref {
        return unavailable(response, "target_is_session_branch");
    }
    let Some(target_commit) = target_commit else {
        return unavailable(
            response,
            if explicit {
                "target_missing"
            } else {
                "target_unborn"
            },
        );
    };
    let mut tree = None;
    let result = if source == base {
        "no_commits"
    } else {
        let (none, merge_base, _) =
            project.status_bytes(&["merge-base", &source, &target_commit], 4096)?;
        if none {
            return unavailable(response, "no_merge_base");
        }
        response["merge_base"] = String::from_utf8(merge_base)?.trim_end().into();
        let (not_ancestor, _, _) =
            project.status_bytes(&["merge-base", "--is-ancestor", &source, &target_commit], 0)?;
        if !not_ancestor {
            "up_to_date"
        } else {
            // Custom merge drivers run configured commands; Atlas never runs them.
            if !project.config_names(r"^merge\..*\.driver$")?.is_empty() {
                return unavailable(response, "merge_driver_configured");
            }
            let merge_base = response["merge_base"]
                .as_str()
                .unwrap_or_default()
                .to_owned();
            for tip in [&source, &target_commit] {
                let paths = changed_paths(&project, &merge_base, tip)?;
                if project.paths_use_disabled_filter(paths, Some(tip))? {
                    return unavailable(response, "filtered_content");
                }
            }
            // merge-tree can write unreachable objects. Recheck the historical
            // binding at this write boundary, not only when inspection started.
            identity.validate()?;
            let (conflicted, raw, truncated) = project.status_bytes(
                &[
                    "-c",
                    "merge.renormalize=false",
                    "merge-tree",
                    "--write-tree",
                    "--name-only",
                    "-z",
                    "--messages",
                    &target_commit,
                    &source,
                ],
                MERGE_OUTPUT_LIMIT,
            )?;
            let parsed = parse(&raw, truncated)?;
            tree = Some(parsed.tree.clone());
            if conflicted {
                response["conflicts"] = parsed
                    .entries
                    .into_iter()
                    .map(|(path, kinds)| {
                        json!({"id": STANDARD.encode(&path),
                            "path": String::from_utf8_lossy(&path), "kinds": kinds})
                    })
                    .collect();
                response["conflicts_truncated"] = parsed.truncated.into();
                "conflicts"
            } else {
                "clean"
            }
        }
    };
    identity.validate()?;
    // Bind the answer to the commits it was computed for.
    if commit(&project, &source_ref)?.as_deref() != Some(source.as_str())
        || commit(&project, &target)?.as_deref() != Some(target_commit.as_str())
    {
        response["conflicts"] = json!([]);
        response["conflicts_truncated"] = false.into();
        response["result"] = "stale".into();
        return Ok(Inspection {
            value: response,
            tree: None,
            worktree: None,
        });
    }
    if let (Some(path), Some(tree)) = (
        worktree.as_ref().filter(|_| checkout != "atlas_workspace"),
        tree.as_deref().filter(|_| result == "clean"),
    ) {
        let untracked = untracked_in_target(&project, path, &target_commit, tree, deadline)?;
        if !untracked.is_empty() {
            response["target_untracked"] = untracked
                .iter()
                .map(|path| String::from_utf8_lossy(path))
                .collect::<Vec<_>>()
                .into();
            return unavailable(response, "untracked_in_target");
        }
    }
    response["result"] = result.into();
    if result == "clean" {
        if let Some(path) = worktree.as_ref().filter(|_| checkout != "atlas_workspace") {
            response["target_worktree_dirty"] = target_dirty(path, deadline)?.into();
        }
    }
    Ok(Inspection {
        value: response,
        tree: tree.filter(|_| result == "clean"),
        worktree: worktree.filter(|_| checkout != "atlas_workspace"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    const TREE: &[u8] = b"b3070e0e63c97c42f0ab2b139ec090a511896420";

    #[test]
    fn targets_are_local_branches_only() {
        assert_eq!(target_ref("main").unwrap(), "refs/heads/main");
        assert_eq!(target_ref("refs/heads/x/y").unwrap(), "refs/heads/x/y");
        assert!(target_ref("refs/remotes/origin/main").is_err());
        assert!(target_ref("refs/tags/v1").is_err());
        assert!(target_ref("-main").is_err());
        assert!(target_ref("a\nb").is_err());
        assert!(target_ref("").is_err());
    }

    #[test]
    fn parses_names_and_conflict_types() {
        let mut raw = TREE.to_vec();
        raw.extend(b"\0del.txt\0f.txt\0\0");
        raw.extend(b"1\0del.txt\0CONFLICT (modify/delete)\0msg\n\0");
        raw.extend(b"1\0f.txt\0Auto-merging\0Auto-merging f.txt\n\0");
        raw.extend(b"1\0f.txt\0CONFLICT (contents)\0msg\n\0");
        let parsed = parse(&raw, false).unwrap();
        assert!(!parsed.truncated);
        assert_eq!(
            parsed.entries,
            vec![
                (b"del.txt".to_vec(), vec!["modify/delete".to_owned()]),
                (b"f.txt".to_vec(), vec!["contents".to_owned()]),
            ]
        );
    }

    #[test]
    fn clean_output_and_malformed_output() {
        let mut clean = TREE.to_vec();
        clean.extend(b"\0\0");
        assert!(parse(&clean, false).unwrap().entries.is_empty());
        assert!(parse(b"not-a-tree\0\0", false).is_err());
        let mut incomplete = TREE.to_vec();
        incomplete.extend(b"\0a\0");
        assert!(parse(&incomplete, false).is_err());
    }

    #[test]
    fn truncated_output_never_reports_a_partial_name() {
        let mut raw = TREE.to_vec();
        raw.extend(b"\0complete\0partial-na");
        let parsed = parse(&raw, true).unwrap();
        assert!(parsed.truncated);
        assert_eq!(parsed.entries, vec![(b"complete".to_vec(), vec![])]);
    }

    #[test]
    fn conflict_list_is_bounded() {
        let mut raw = TREE.to_vec();
        raw.push(0);
        for n in 0..CONFLICT_LIMIT + 5 {
            raw.extend(format!("f{n}\0").as_bytes());
        }
        raw.push(0);
        let parsed = parse(&raw, false).unwrap();
        assert!(parsed.truncated);
        assert_eq!(parsed.entries.len(), CONFLICT_LIMIT);
    }

    #[test]
    fn conflict_paths_are_bounded_in_bytes() {
        let mut raw = TREE.to_vec();
        raw.push(0);
        let name = vec![1u8; 100 * 1024];
        for _ in 0..3 {
            raw.extend(&name);
            raw.extend(format!("{}\0", raw.len()).as_bytes());
        }
        raw.push(0);
        let parsed = parse(&raw, false).unwrap();
        assert!(parsed.truncated);
        assert_eq!(parsed.entries.len(), 2);
        assert!(parsed.entries.iter().map(|(p, _)| p.len()).sum::<usize>() <= CONFLICT_PATH_BYTES);
    }

    #[test]
    fn cut_off_messages_do_not_mark_a_complete_listing_truncated() {
        let mut raw = TREE.to_vec();
        raw.extend(b"\0a.txt\0b.txt\0\0");
        raw.extend(b"1\0a.txt\0CONFLICT (contents)\0msg\n\0");
        raw.extend(b"1\0b.txt\0CONFLICT (mod");
        let parsed = parse(&raw, true).unwrap();
        assert!(!parsed.truncated);
        assert_eq!(
            parsed.entries,
            vec![
                (b"a.txt".to_vec(), vec!["contents".to_owned()]),
                (b"b.txt".to_vec(), vec![]),
            ]
        );
    }
}
