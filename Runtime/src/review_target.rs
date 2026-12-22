//! How a task's HEAD compares with the branch checked out in the project's folder (the
//! target, what Merge merges into) and, since OG8, with that branch's upstream as last
//! fetched. A task merged on GitHub has its commits in `origin/main` while the
//! project's `main` was never pulled; the target's counts alone read it as unmerged.
//! The upstream is read from the remote-tracking ref already on disk (kept fresh by
//! `upstream_fetch` while a pushed task waits): no network here, no GitHub API.
//! Read only, through the review's own bounded reader.
use crate::review::{validate_oid, GitReader};
use anyhow::{bail, Result};
use serde_json::{json, Value};

/// `git rev-list --left-right --count <head>...<target>`: (ahead, behind) and the
/// merge base, or None when the two share no history.
pub(crate) fn ahead_behind(
    git: &GitReader,
    head: &str,
    target: &str,
) -> Result<Option<((u64, u64), String)>> {
    let (none, merge_base, _) = git.status_bytes(&["merge-base", head, target], 4096)?;
    if none {
        return Ok(None);
    }
    let merge_base = validate_oid(String::from_utf8(merge_base)?.trim_end())?;
    let counts = git.text(&[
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

/// The target branch's upstream (`branch.<name>.remote` and `.merge`, as `git status`
/// reads them) when it is a remote-tracking branch that exists: its ref and short
/// name, its commit, how many commits the target is behind it, whether the task's
/// HEAD is in it, and whether work of the task's own is (`contains_own`): HEAD in it,
/// and a commit the task's branch made (its reflog, OG1's rule) that the target lacks.
/// A task that only caught up with the upstream (`git merge --ff-only origin/main`)
/// has its HEAD there and made nothing (review). None with no upstream, a local one
/// (`remote = .`), or a gone one.
pub(crate) fn upstream(
    git: &GitReader,
    target_ref: &str,
    target_commit: &str,
    head: &str,
    branch: &str,
    ahead: u64,
) -> Result<Option<Value>> {
    let (_, listing, truncated) = git.status_bytes(
        &[
            "for-each-ref",
            "--count=1",
            "--format=%(refname)%00%(upstream)",
            "--",
            target_ref,
        ],
        4096,
    )?;
    if truncated {
        bail!("Unexpected ref listing");
    }
    let line = listing.strip_suffix(b"\n").unwrap_or(&listing);
    let mut fields = line.split(|b| *b == 0);
    let (Some(name), Some(upstream), None) = (fields.next(), fields.next(), fields.next()) else {
        return Ok(None);
    };
    let Ok(upstream) = std::str::from_utf8(upstream) else {
        return Ok(None);
    };
    let Some(short) = upstream.strip_prefix("refs/remotes/") else {
        return Ok(None);
    };
    if name != target_ref.as_bytes() || short.is_empty() {
        return Ok(None);
    }
    // A gone upstream (the remote branch deleted and pruned) has no commit.
    let Some(commit) = crate::integration::commit(git, upstream)? else {
        return Ok(None);
    };
    let behind: u64 = git
        .text(&["rev-list", "--count", &format!("{target_commit}..{commit}")])?
        .trim()
        .parse()?;
    let (not_in, _, _) = git.status_bytes(&["merge-base", "--is-ancestor", head, &commit], 0)?;
    // Only for a task ahead of the target: the reflog walk is up to 128 Git runs.
    let contains_own =
        !not_in && ahead > 0 && crate::outside_merge::made_some(git, branch, head, target_commit)?;
    Ok(Some(json!({
        "ref": upstream, "name": short, "commit": commit,
        "target_behind": behind, "contains_head": !not_in, "contains_own": contains_own,
    })))
}

#[cfg(test)]
#[path = "review_target_tests.rs"]
mod tests;
