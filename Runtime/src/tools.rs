//! What Noon needs from the Mac (Apple's Git, the installed agents), found
//! without side effects for `tools.check` and `providers` (moved from
//! `server.rs`, N11's split).

use serde_json::{json, Value};
use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// What Atlas needs from the Mac, checked without side effects: Apple's Git from
/// the Command Line Tools, and the installed agents.
/// SP6: never waits for the login shell (up to 5 s at launch): agents are
/// looked for on the PATH at hand, and `login_environment_pending` says the
/// login shell's PATH is still being read; the app asks again once the
/// snapshot's `login_environment_ready` is true.
pub fn check() -> Value {
    // PL2: a Rescan asks every agent again.
    crate::probe_cache::forget();
    let (path, pending) = crate::login_env::path_now();
    json!({"git": git_check(), "providers": providers_on(&path), "login_environment_pending": pending})
}

/// The Shell provider's program: zsh on the Mac; on a host without zsh, bash.
#[cfg(target_os = "macos")]
const SHELL: &str = "zsh";
#[cfg(not(target_os = "macos"))]
const SHELL: &str = "bash";

/// The oldest Git Noon supports on a computer (PL25).
pub const MINIMUM_GIT: &str = "2.39";

/// Whether `git --version`'s answer ("git version 2.34.1", "git version 2.39.5 (Apple
/// Git-154)") names a Git older than `MINIMUM_GIT`; an answer it can't read isn't.
pub fn too_old(answer: &str) -> bool {
    let number = answer.split_whitespace().nth(2).unwrap_or_default();
    let mut parts = number.split('.').map(|p| p.parse::<u32>().ok());
    match (parts.next().flatten(), parts.next().flatten()) {
        (Some(major), Some(minor)) => (major, minor) < (2, 39),
        _ => false,
    }
}

pub(crate) fn git_check() -> Value {
    let deadline = || Instant::now() + Duration::from_secs(2);
    // Without the Command Line Tools, `/usr/bin/git` is a shim that offers to
    // install them; `xcode-select -p` reports the developer folder and never prompts.
    // A developer folder left behind (for example by a macOS upgrade) has no Git.
    #[cfg(target_os = "macos")]
    {
        let developer =
            crate::codex::probe(Path::new("/usr/bin/xcode-select"), &["-p"], deadline());
        if !developer.is_some_and(|d| Path::new(d.trim()).join("usr/bin/git").is_file()) {
            return json!({"available": false, "reason": "command_line_tools_missing"});
        }
    }
    // A host (SH0): Git is whatever the system has, if anything.
    #[cfg(not(target_os = "macos"))]
    if !crate::platform::git().is_file() {
        return json!({"available": false, "reason": "git_missing"});
    }
    match crate::codex::probe(crate::platform::git(), &["--version"], deadline()) {
        // PL25: merges need `merge-tree --write-tree` (2.38); 2.39 is Debian 12's.
        Some(version) if too_old(version.trim()) => {
            json!({"available": false, "reason": "git_too_old",
            "version": version.trim(), "minimum": MINIMUM_GIT})
        }
        Some(version) => json!({"available": true, "version": version.trim()}),
        // For example, an Xcode whose license was never accepted.
        None => json!({"available": false, "reason": "git_unusable"}),
    }
}

/// Where agents are installed, beyond PATH: an app opened from Finder gets only
/// the system PATH, so the usual per-user and package-manager folders are added.
fn search_paths(path: &OsStr) -> Vec<PathBuf> {
    let mut paths: Vec<PathBuf> = std::env::split_paths(path)
        .filter(|p| p.is_absolute())
        .collect();
    if let Some(home) = std::env::var_os("HOME") {
        let home = PathBuf::from(home);
        paths.extend(
            [
                ".local/bin",
                ".cargo/bin",
                ".npm-global/bin",
                ".volta/bin",
                ".bun/bin",
            ]
            .map(|p| home.join(p)),
        );
        // nvm keeps one folder per Node version; the newest first.
        let mut versions: Vec<(Vec<u64>, PathBuf)> =
            std::fs::read_dir(home.join(".nvm/versions/node"))
                .into_iter()
                .flatten()
                .flatten()
                .filter_map(|entry| {
                    let name = entry.file_name().into_string().ok()?;
                    let number = name
                        .strip_prefix('v')?
                        .split('.')
                        .map(|part| part.parse().ok())
                        .collect::<Option<Vec<u64>>>()?;
                    Some((number, entry.path().join("bin")))
                })
                .collect();
        versions.sort_by(|a, b| b.0.cmp(&a.0));
        paths.extend(versions.into_iter().take(16).map(|(_, path)| path));
    }
    paths.extend([
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
        PathBuf::from("/opt/local/bin"),
        PathBuf::from("/usr/bin"),
        PathBuf::from("/bin"),
    ]);
    paths
}

/// Why a found agent can't run from Atlas: its launcher is a script whose
/// interpreter (`#!/usr/bin/env node`) is not on the PATH Atlas runs agents with,
/// which sessions inherit. Reads only the first line.
fn interpreter_problem(name: &str, program: &Path, path: &OsStr) -> Option<String> {
    use std::io::Read;
    let mut head = [0u8; 256];
    let n = std::fs::File::open(program)
        .and_then(|mut f| f.read(&mut head))
        .ok()?;
    let line = head[..n].split(|b| *b == b'\n').next()?;
    let line = std::str::from_utf8(line.strip_prefix(b"#!")?).ok()?;
    let mut words = line.split_whitespace();
    let first = words.next()?;
    let interpreter = if first.ends_with("/env") {
        words.find(|w| !w.starts_with('-') && !w.contains('='))?
    } else {
        first
    };
    let found = if interpreter.contains('/') {
        crate::server::executable(Path::new(interpreter))
    } else {
        std::env::split_paths(path).any(|dir| crate::server::executable(&dir.join(interpreter)))
    };
    (!found).then(|| {
        format!("{name} was found at {}, but it needs {interpreter}, which Noon can’t find. Install {interpreter} (for example with Homebrew), or install {name} with its own installer, then click Rescan.", program.display())
    })
}

/// The agents on the login shell's PATH, waiting for it (`providers`).
pub fn providers() -> Vec<Value> {
    crate::probe_cache::forget();
    providers_on(&crate::login_env::path())
}

fn providers_on(search: &OsStr) -> Vec<Value> {
    let paths = search_paths(search);
    [("Claude Code","claude"),("Codex","codex"),("Gemini CLI","gemini"),("OpenCode","opencode"),("Shell",SHELL)].iter().map(|(name,bin)|{
        let path=paths.iter().map(|p|p.join(bin)).find(|p|crate::server::executable(p));
        let mut problem = path.as_deref().and_then(|p| interpreter_problem(name, p, search));
        let codex = *name == "Codex" && path.as_ref().is_some_and(|p| crate::codex::supported(p));
        let terminal = (*name == "Codex" && !codex).then(|| path.as_deref().map(crate::codex::terminal_check)).flatten();
        let codex_terminal = codex || terminal.as_ref().is_some_and(|check| check.is_ok());
        let observed = (*name == "Claude Code" && path.is_some()) || codex;
        let mut capabilities = vec!["terminal","input","resize","interrupt"];
        if observed { capabilities.extend(["initial_prompt","observed_attention"]); }
        if codex_terminal { capabilities.push("codex_terminal_v1"); if !observed { capabilities.push("initial_prompt"); } }
        if codex { capabilities.extend(["codex_hooks_v1","observed_tools","hook_trust_required"]); }
        if let (None, Some(Err(refusal))) = (&problem, &terminal) {
            problem = Some(refusal.message());
        }
        let mut descriptor = json!({"name":name,"program":path,"capabilities":capabilities,"structured_attention":observed && problem.is_none(),"resume":false,"problem":problem});
        if *name == "Codex" && codex_terminal && problem.is_none() {
            if let Some(program) = &path {
                descriptor["models"] = json!(crate::codex::bundled_models(program));
            }
        }
        descriptor
    }).collect()
}

/// Claude Code's PostToolBatch hook, from the version whose contract we inspected, 2.1.289,
/// and its Interrupt hook (PN3), from the one its documentation names, 2.1.335, onward, so
/// a Claude Code update keeps them. Older or unreadable versions keep the other hooks; a probe failure never prevents the
/// terminal from starting. No model request or settings mutation.
pub fn newer_hooks(program: &Path) -> crate::provider::waiting::NewerHooks {
    crate::provider::waiting::NewerHooks {
        batches: claude_since(program, "claude.batch", (2, 1, 289)),
        interrupts: claude_since(program, "claude.interrupt", (2, 1, 335)),
    }
}

fn claude_since(program: &Path, key: &'static str, first: (u64, u64, u64)) -> bool {
    // PL2: once per binary (`probe_cache`).
    crate::probe_cache::remembered(key, program, || {
        crate::codex::probe(
            program,
            &["--version"],
            Instant::now() + Duration::from_millis(450),
        )
        .and_then(|s| claude_version(&s))
        .is_some_and(|version| version >= first)
    })
}

/// `X.Y.Z (Claude Code)` as numbers.
fn claude_version(output: &str) -> Option<(u64, u64, u64)> {
    let text = output.trim().strip_suffix(" (Claude Code)")?;
    let mut parts = text.split('.').map(|part| {
        (!part.is_empty() && part.len() <= 9 && part.bytes().all(|b| b.is_ascii_digit()))
            .then(|| part.parse::<u64>().ok())
            .flatten()
    });
    let version = (parts.next()??, parts.next()??, parts.next()??);
    parts.next().is_none().then_some(version)
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_git_older_than_the_minimum_is_named() {
        assert!(super::too_old("git version 2.34.1"));
        assert!(super::too_old("git version 2.38.0"));
        assert!(!super::too_old("git version 2.39.5"));
        assert!(!super::too_old("git version 2.54.0 (Apple Git-157)"));
        assert!(!super::too_old("git version 3.0.0"));
        assert!(!super::too_old("something else"));
    }

    use super::*;

    #[test]
    fn a_launcher_whose_interpreter_is_missing_is_reported() {
        let dir = std::env::temp_dir().join(format!("atlas-interpreter-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let write = |name: &str, text: &[u8]| {
            let path = dir.join(name);
            std::fs::write(&path, text).unwrap();
            path
        };
        let missing = write(
            "missing",
            b"#!/usr/bin/env atlas-no-such-interpreter\nconsole.log(1)\n",
        );
        let path = crate::login_env::path();
        let problem = interpreter_problem("Claude Code", &missing, &path).unwrap();
        assert!(
            problem.contains("atlas-no-such-interpreter") && problem.contains("Rescan"),
            "{problem}"
        );
        assert!(
            interpreter_problem("X", &write("absolute", b"#!/bin/sh\necho\n"), &path).is_none()
        );
        assert!(interpreter_problem(
            "X",
            &write("flags", b"#!/usr/bin/env -S sh -e\necho\n"),
            &path
        )
        .is_none());
        assert!(interpreter_problem(
            "X",
            &write("assign", b"#!/usr/bin/env FOO=1 sh\necho\n"),
            &path
        )
        .is_none());
        assert!(
            interpreter_problem("X", &write("gone", b"#!/opt/atlas-nowhere/node\n"), &path)
                .is_some()
        );
        assert!(
            interpreter_problem("X", &write("binary", b"\xcf\xfa\xed\xfe\x0c\x00"), &path)
                .is_none()
        );
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
