//! PL12: where a task's work stands on its remote (`session.branch.status`, read
//! only): the commit its branch is at, what was pushed to its remote branch and how
//! many commits came since, the remote's address without credentials (the app makes
//! the pull request page from it), and whether the task's changes are already in the
//! remote's branch: by ancestry (a plain merge or a fast-forward), or, for a squash or
//! rebase merge, because merging the task's commit into that branch changes nothing
//! (`merge-tree --write-tree` gives the branch's own tree). Unknown (null) where Noon
//! won't run what that needs (a custom merge driver) or there is nothing to compare.

use crate::database::Session;
use crate::review::{self, GitReader};
use anyhow::Result;
use serde_json::{json, Value};
use std::{
    path::Path,
    time::{Duration, Instant},
};

fn commit(reader: &GitReader, rev: &str) -> Result<Option<String>> {
    let (missing, out, _) = reader.status_bytes(
        &[
            "rev-parse",
            "--verify",
            "--quiet",
            &format!("{rev}^{{commit}}"),
        ],
        4096,
    )?;
    Ok((!missing)
        .then(|| String::from_utf8_lossy(&out).trim().to_owned())
        .filter(|c| !c.is_empty()))
}

/// A remote's address with any user name and password taken out.
pub fn without_credentials(url: &str) -> String {
    if let Some((scheme, rest)) = url.split_once("://") {
        let (authority, path) = rest.split_once('/').map_or((rest, ""), |(a, p)| (a, p));
        let host = authority
            .rsplit_once('@')
            .map_or(authority, |(_, host)| host);
        return if path.is_empty() && !rest.contains('/') {
            format!("{scheme}://{host}")
        } else {
            format!("{scheme}://{host}/{path}")
        };
    }
    url.to_owned()
}

pub fn read(root: &Path, common: &Path, session: &Session) -> Result<Value> {
    let reader = GitReader::until(root, Instant::now() + Duration::from_secs(20))?;
    review::verify_identity(&reader, common)?;
    let head = commit(&reader, &format!("refs/heads/{}", session.branch))?;
    let remotes: Vec<String> = reader
        .text(&["remote"])
        .unwrap_or_default()
        .lines()
        .map(str::to_owned)
        .collect();
    let mut reply = json!({"session_id": session.id, "head": head, "remotes": remotes});
    let remote = session
        .push_target
        .as_ref()
        .map(|t| t.remote.clone())
        .or_else(|| {
            remotes
                .iter()
                .find(|r| *r == "origin")
                .or(remotes.first())
                .cloned()
        });
    let Some(remote) = remote else {
        return Ok(reply);
    };
    reply["remote"] = json!(remote);
    if let Ok(url) = reader.text(&["config", "--get", &format!("remote.{remote}.url")]) {
        reply["remote_url"] = json!(without_credentials(url.trim()));
    }
    if let Some(target) = &session.push_target {
        reply["branch"] = json!(target.branch);
        let pushed = commit(
            &reader,
            &format!("refs/remotes/{}/{}", target.remote, target.branch),
        )?;
        if let (Some(pushed), Some(head)) = (&pushed, &head) {
            let count = reader
                .text(&["rev-list", "--count", &format!("{pushed}..{head}")])
                .ok()
                .and_then(|n| n.trim().parse::<u64>().ok());
            reply["ahead"] = json!(count);
        }
        reply["pushed"] = json!(pushed);
    }
    // The remote's branch the work would land in: the checkout's upstream, else the
    // remote's default branch.
    let upstream = reader
        .text(&["rev-parse", "--symbolic-full-name", "@{upstream}"])
        .ok()
        .filter(|r| r.starts_with(&format!("refs/remotes/{remote}/")))
        .or_else(|| {
            reader
                .text(&[
                    "symbolic-ref",
                    "--quiet",
                    &format!("refs/remotes/{remote}/HEAD"),
                ])
                .ok()
        });
    let (Some(base_ref), Some(head)) = (upstream.map(|r| r.trim().to_owned()), head) else {
        return Ok(reply);
    };
    reply["base"] = json!(base_ref.trim_start_matches("refs/remotes/"));
    let Some(base) = commit(&reader, &base_ref)? else {
        return Ok(reply);
    };
    reply["contained"] = json!(contained(&reader, &head, &base)?);
    Ok(reply)
}

/// Whether `head`'s changes are in `base`: by ancestry, or because merging it there
/// changes nothing (a squash or rebase merge). None where a custom merge driver would
/// have to run. A `merge=union` file keeps lines the other side deleted, so that a
/// merge changes nothing there doesn't say that it was merged.
pub(crate) fn contained(reader: &GitReader, head: &str, base: &str) -> Result<Option<bool>> {
    let (not_ancestor, _, _) =
        reader.status_bytes(&["merge-base", "--is-ancestor", head, base], 0)?;
    Ok(if !not_ancestor {
        Some(true)
    } else if !reader.config_names(r"^merge\..*\.driver$")?.is_empty() {
        None
    } else {
        let (conflicted, out, _) = reader.status_bytes(
            &[
                "-c",
                "merge.renormalize=false",
                "-c",
                "merge.default=text",
                "merge-tree",
                "--write-tree",
                base,
                head,
            ],
            64 * 1024,
        )?;
        let tree = String::from_utf8_lossy(&out)
            .lines()
            .next()
            .unwrap_or_default()
            .trim()
            .to_owned();
        let base_tree = reader.text(&["rev-parse", &format!("{base}^{{tree}}")])?;
        Some(!conflicted && tree == base_tree.trim() && !union(reader, head, base)?)
    })
}

/// Whether `head` changed a file that merges by union.
fn union(reader: &GitReader, head: &str, base: &str) -> Result<bool> {
    let forked = reader.text(&["merge-base", head, base])?;
    let (_, names, truncated) = reader.status_bytes(
        &[
            "diff-tree",
            "-r",
            "--no-renames",
            "--name-only",
            "-z",
            forked.trim(),
            head,
        ],
        64 * 1024 * 1024,
    )?;
    if names.is_empty() {
        return Ok(false);
    }
    let (_, found, cut) = reader.run_with(
        &["check-attr", "-z", "--stdin", "merge"],
        128 * 1024 * 1024,
        Some(names),
        &[],
    )?;
    // "<path> NUL merge NUL <value> NUL"
    let mut fields = found.split(|b| *b == 0).skip(2).step_by(3);
    Ok(truncated || cut || fields.any(|value| value == b"union"))
}

#[cfg(test)]
mod tests {
    use super::without_credentials;
    #[test]
    fn credentials_never_leave_the_address() {
        assert_eq!(
            without_credentials("https://user:token@github.com/o/r.git"),
            "https://github.com/o/r.git"
        );
        assert_eq!(
            without_credentials("https://token@gitlab.example.com:8443/g/r"),
            "https://gitlab.example.com:8443/g/r"
        );
        assert_eq!(
            without_credentials("ssh://git@host:22/o/r.git"),
            "ssh://host:22/o/r.git"
        );
        assert_eq!(
            without_credentials("git@github.com:o/r.git"),
            "git@github.com:o/r.git"
        );
        assert_eq!(without_credentials("/srv/bare.git"), "/srv/bare.git");
    }
}
