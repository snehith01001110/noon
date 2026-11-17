//! The configuration and attribute files a cleanup's proof pins (split from
//! workspace_cleanup_preview.rs, N9): what Git reads, and (PL25) Noon's own superset
//! where Git can't say.
use crate::{inspection::check_cancelled, review::GitReader};
use anyhow::{bail, Context, Result};
use std::{
    collections::BTreeSet,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
};

/// Cheap named evidence protects earlier Git observations while later commands
/// are still running. No Git command follows its final comparison.
pub(super) fn configuration_paths(reader: &GitReader) -> Result<BTreeSet<PathBuf>> {
    let mut paths = BTreeSet::new();
    // Origins are requested without values: no credential/config payload is
    // copied into the preview. Include files and conditional sources are pinned.
    let origins = reader.bytes(&["config", "--null", "--name-only", "--show-origin", "--list"])?;
    let body = origins
        .strip_suffix(&[0])
        .context("Incomplete configuration origins")?;
    let fields: Vec<_> = body.split(|b| *b == 0).collect();
    if fields.len() % 2 != 0 {
        bail!("Ambiguous configuration origins; retained");
    }
    for pair in fields.chunks_exact(2) {
        check_cancelled()?;
        if pair[0] == b"command line:" {
            continue;
        }
        let path = pair[0]
            .strip_prefix(b"file:")
            .context("Unsupported configuration origin; retained")?;
        let path = PathBuf::from(std::str::from_utf8(path)?);
        paths.insert(if path.is_absolute() {
            path
        } else {
            reader.root.join(path)
        });
        if paths.len() > 512 {
            bail!("Configuration source inventory exceeds its limit; retained");
        }
    }
    // A comments-only or absent included file emits no origin above. Pin every
    // declared include path as well, including conservative inactive contexts.
    // Only include-path values are read, never credentials or unrelated values.
    let (missing, includes, truncated) = reader.status_bytes(
        &[
            "config",
            "--includes",
            "--null",
            "--show-origin",
            "--path",
            "--get-regexp",
            r"^(include\.path|includeif\..*\.path)$",
        ],
        4 * 1024 * 1024,
    )?;
    if truncated || missing && !includes.is_empty() {
        bail!("Include source inventory is unavailable; retained");
    }
    if !includes.is_empty() {
        let fields = includes
            .strip_suffix(&[0])
            .context("Incomplete include source records")?
            .split(|b| *b == 0)
            .collect::<Vec<_>>();
        if fields.len() % 2 != 0 {
            bail!("Ambiguous include source records; retained");
        }
        for pair in fields.chunks_exact(2) {
            check_cancelled()?;
            let origin = pair[0]
                .strip_prefix(b"file:")
                .context("Unsupported include origin; retained")?;
            let origin = PathBuf::from(std::str::from_utf8(origin)?);
            let origin = if origin.is_absolute() {
                origin
            } else {
                reader.root.join(origin)
            };
            let newline = pair[1]
                .iter()
                .position(|b| *b == b'\n')
                .context("Incomplete include path; retained")?;
            let (key, value) = pair[1].split_at(newline);
            let value = &value[1..];
            if !(key == b"include.path"
                || key.starts_with(b"includeif.") && key.ends_with(b".path"))
                || value.is_empty()
            {
                bail!("Ambiguous include path; retained");
            }
            // Git --path performs tilde/runtime-prefix expansion. Relative
            // includes resolve against their originating config directory.
            let path = PathBuf::from(std::str::from_utf8(value)?);
            paths.insert(if path.is_absolute() {
                path
            } else {
                origin
                    .parent()
                    .context("Include origin directory is unavailable")?
                    .join(path)
            });
            if paths.len() > 512 {
                bail!("Configuration source inventory exceeds its limit; retained");
            }
        }
    }
    // Capture absent default files as well: newly created configuration or
    // attributes must not appear after an earlier clean diagnostic unnoticed.
    // Git var frames paths with LF, without escaping significant pathname LF.
    // Global config can legitimately contain two paths. Reject LF in its two
    // inherited path inputs so one filename cannot masquerade as that pair.
    // Cleanup's GitReader removes GIT_* configuration overrides; HOME and XDG
    // remain inherited. Other whitespace is part of the filename and retained.
    for name in ["HOME", "XDG_CONFIG_HOME"] {
        if std::env::var_os(name).is_some_and(|value| value.as_bytes().contains(&b'\n')) {
            bail!("Ambiguous configuration or attribute source paths; retained");
        }
    }
    // PL25: Git before 2.42 has no `git var` for these (Debian 12's 2.39): Noon
    // works out where Git looks itself, a superset of Git's own answer.
    if !git_var_knows_sources(reader)? {
        for path in default_sources(reader)? {
            check_cancelled()?;
            paths.insert(path);
        }
        if paths.len() > 512 {
            bail!("Configuration source inventory exceeds its limit; retained");
        }
        return Ok(paths);
    }
    for name in [
        "GIT_CONFIG_SYSTEM",
        "GIT_CONFIG_GLOBAL",
        "GIT_ATTR_SYSTEM",
        "GIT_ATTR_GLOBAL",
    ] {
        let raw = reader.bytes(&["var", name])?;
        let body = raw
            .strip_suffix(b"\n")
            .context("Incomplete configuration or attribute source paths; retained")?;
        let body = std::str::from_utf8(body)?;
        // Remove exactly the framing LF, and do not use lines(): it also strips
        // a significant CR before LF. A single-path record containing LF is
        // ambiguous and refused rather than pinning a different file.
        let lines: Vec<_> = body.split('\n').collect();
        if lines.is_empty()
            || lines.len() > if name == "GIT_CONFIG_GLOBAL" { 2 } else { 1 }
            || lines.iter().any(|p| p.is_empty() || p.contains('\0'))
        {
            bail!("Ambiguous configuration or attribute source paths; retained");
        }
        for path in lines {
            check_cancelled()?;
            let path = PathBuf::from(path);
            paths.insert(if path.is_absolute() {
                path
            } else {
                reader.root.join(path)
            });
            if paths.len() > 512 {
                bail!("Configuration source inventory exceeds its limit; retained");
            }
        }
    }
    Ok(paths)
}

/// Whether this Git answers `git var GIT_CONFIG_SYSTEM` (2.42 and later). Debug
/// builds can pretend it doesn't (`ATLAS_TEST_GIT_VAR_UNSUPPORTED`), so the fallback
/// is tested on any Git.
fn git_var_knows_sources(reader: &GitReader) -> Result<bool> {
    #[cfg(debug_assertions)]
    if std::env::var_os("ATLAS_TEST_GIT_VAR_UNSUPPORTED").is_some() {
        return Ok(false);
    }
    // Only a Git that says it is older than 2.42 takes the fallback; any other
    // failure of `git var` (a timeout, a busy repository) still keeps the workspace.
    let answer = reader.text(&["--version"])?;
    let number = answer.split_whitespace().nth(2).unwrap_or_default();
    let mut parts = number.split('.').map(|p| p.parse::<u32>().ok());
    Ok(match (parts.next().flatten(), parts.next().flatten()) {
        (Some(major), Some(minor)) => (major, minor) >= (2, 42),
        _ => true,
    })
}

/// PL25: the configuration and attribute files Git reads by default, as Git before
/// 2.42 can't say: the system's (`/etc`, as Apple's and the distributions' Git use,
/// and `<prefix>/etc` of a Git built from source, from its exec path), the user's
/// (`~/.gitconfig`, `$XDG_CONFIG_HOME/git/config`, else `~/.config/git/config`), the
/// system's and the user's attributes, and `core.attributesFile` when set. Pinning
/// more files than Git reads only makes the proof stricter.
fn default_sources(reader: &GitReader) -> Result<Vec<PathBuf>> {
    let absolute = |name: &str| {
        std::env::var_os(name)
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
    };
    let home = absolute("HOME").context("No home folder to find Git's settings; retained")?;
    // As Git uses it: any non-empty value, a relative one from Git's working folder.
    let xdg = std::env::var_os("XDG_CONFIG_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .map(|p| {
            if p.is_absolute() {
                p
            } else {
                reader.root.join(p)
            }
        })
        .unwrap_or_else(|| home.join(".config"));
    let mut paths = vec![
        home.join(".gitconfig"),
        xdg.join("git/config"),
        xdg.join("git/attributes"),
        PathBuf::from("/etc/gitconfig"),
        PathBuf::from("/etc/gitattributes"),
    ];
    let exec = reader.text(&["--exec-path"])?;
    if let Some(prefix) = Path::new(exec.trim()).parent().and_then(Path::parent) {
        paths.push(prefix.join("etc/gitconfig"));
        paths.push(prefix.join("etc/gitattributes"));
    }
    // Homebrew and Linuxbrew build Git with sysconfdir outside its own prefix: the
    // brew's `etc` above its `Cellar`.
    let exec_text = exec.trim();
    if let Some(at) = exec_text.find("/Cellar/") {
        let brew = Path::new(&exec_text[..at]);
        paths.push(brew.join("etc/gitconfig"));
        paths.push(brew.join("etc/gitattributes"));
    }
    let (unset, attributes, truncated) = reader.status_bytes(
        &["config", "--path", "--get", "core.attributesFile"],
        64 * 1024,
    )?;
    if truncated {
        bail!("Ambiguous configuration or attribute source paths; retained");
    }
    if !unset {
        let value = std::str::from_utf8(attributes.strip_suffix(b"\n").unwrap_or(&attributes))?;
        if value.is_empty() || value.contains('\n') || value.contains('\0') {
            bail!("Ambiguous configuration or attribute source paths; retained");
        }
        let path = PathBuf::from(value);
        paths.push(if path.is_absolute() {
            path
        } else {
            reader.root.join(path)
        });
    }
    Ok(paths)
}
