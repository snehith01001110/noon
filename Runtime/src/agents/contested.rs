//! MG6: the files a shell command names, looked up among those other tasks changed,
//! for a note before it runs, whatever language writes the file (a Python or Ruby
//! one-liner, a here-document). `shell_writes` says what a command writes; this says
//! only that a path is in its text. A path built from pieces, or named in a script
//! the command runs, isn't seen. The command is never stored.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::rc::Rc;

mod reading;

/// Commands longer than this aren't searched (the cost is in the contract).
pub const TEXT_LIMIT: usize = 256 * 1024;
/// Names looked up for one command.
const NAMES: usize = 4_096;
/// Stands for the workspace's folder in the text searched.
const ROOT: char = '\u{1}';
/// Folders looked up for one command.
const FOLDERS: usize = 64;
/// A path in quotes is at most this long.
const QUOTED: usize = 1_024;

/// The repository-relative paths `command`, run in `cwd`, may name, in order, each
/// once: every word of it and every quoted string, taken whole, but none of a part
/// that can only read (`reading`). A relative one is
/// taken against the folder its part runs in (`cd`, `git -C`, else `cwd`); none counts
/// when that folder is outside the workspace or can't be known.
pub fn names(command: &str, cwd: Option<&Path>, workspace: &Path) -> Vec<String> {
    if command.len() > TEXT_LIMIT || command.contains(ROOT) {
        return Vec::new();
    }
    let Ok(root) = workspace.canonicalize() else {
        return Vec::new();
    };
    // Each folder's path in the workspace, looked up once.
    let mut bases: BTreeMap<Rc<Path>, Option<String>> = BTreeMap::new();
    let mut base_of = |folder: &Rc<Path>| -> Option<String> {
        if let Some(known) = bases.get(folder) {
            return known.clone();
        }
        if bases.len() == FOLDERS {
            return None;
        }
        let inside = || {
            let folder = match folder.to_str()?.strip_prefix(ROOT) {
                Some(inside) => root.join(inside),
                None => folder.to_path_buf(),
            };
            let folder = folder.canonicalize().ok()?;
            Some(folder.strip_prefix(&root).ok()?.to_str()?.to_owned())
        };
        let base = inside();
        bases.insert(folder.clone(), base.clone());
        base
    };
    // The workspace's own folder may hold spaces (macOS's Application Support).
    let mut text = command.to_owned();
    for folder in [workspace.to_str(), root.to_str()].into_iter().flatten() {
        for written in [folder.to_owned(), folder.replace(' ', "\\ ")] {
            text = text.replace(&format!("{written}/"), &ROOT.to_string());
        }
    }
    let mut found: Vec<(usize, &str, usize)> = Vec::new();
    let parts = reading::parts(&text, cwd);
    for (part, ranges) in parts.iter().map(|p| &p.ranges).enumerate() {
        let mut here: Vec<(usize, &str)> = Vec::new();
        for line in ranges.iter().flat_map(|range| text[range.clone()].lines()) {
            let at = line.as_ptr() as usize;
            words(line, at, &mut here);
            quoted(line, at, &mut here);
        }
        found.extend(here.into_iter().map(|(at, name)| (at, name, part)));
    }
    found.sort_unstable();
    let mut seen = BTreeSet::new();
    // The part last looked at, and its folder's.
    let mut here: (usize, Option<String>) = (usize::MAX, None);
    let mut paths = Vec::new();
    for (_, name, part) in found {
        let path = match name.strip_prefix(ROOT) {
            Some(inside) => plain("", inside),
            None if name.starts_with(['/', '~', '$', '-']) => None,
            None => {
                if here.0 != part {
                    here = (part, parts[part].folder.as_ref().and_then(&mut base_of));
                }
                here.1.as_deref().and_then(|base| plain(base, name))
            }
        };
        if let Some(path) = path.filter(|p| like_a_file(p)) {
            if seen.insert(path.clone()) {
                paths.push(path);
            }
        }
        if paths.len() == NAMES {
            break;
        }
    }
    paths
}

/// A line's words: what stands between spaces, quotes and the shell's and most
/// languages' punctuation, without a sentence's own ("see src/a.ts.").
fn words<'a>(line: &'a str, at: usize, found: &mut Vec<(usize, &'a str)>) {
    let parts = line.split(|c: char| c.is_whitespace() || "'\"`()[]<>|&;,=:#\\".contains(c));
    for word in parts {
        let offset = word.as_ptr() as usize - line.as_ptr() as usize;
        // A patch's header names a file under `a/` or `b/`.
        let word = if matches!(&line[..offset], "+++ " | "--- ") {
            word.strip_prefix("a/")
                .or_else(|| word.strip_prefix("b/"))
                .unwrap_or(word)
        } else {
            word
        };
        let word = word.trim_start_matches('{').trim_end_matches(['}', '.']);
        if !word.is_empty() {
            found.push((at + offset, word));
        }
    }
}

/// What stands between two of the same quote on one line, when `words` would cut it:
/// a path with a space or a bracket in it.
fn quoted<'a>(line: &'a str, at: usize, found: &mut Vec<(usize, &'a str)>) {
    for quote in ['\'', '"', '`'] {
        let mut open = None;
        for (here, _) in line.match_indices(quote) {
            if let Some(from) = open {
                let inside = &line[from..here];
                if inside.len() <= QUOTED && inside.contains([' ', '(', '[', ',', '=', '#', '&']) {
                    found.push((at + from, inside));
                }
            }
            open = Some(here + 1);
        }
    }
}

/// `base/name` without `.` and `..`; `None` when it leaves the workspace.
fn plain(base: &str, name: &str) -> Option<String> {
    let mut parts: Vec<&str> = Vec::new();
    for part in base.split('/').chain(name.split('/')) {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop()?;
            }
            part => parts.push(part),
        }
    }
    (!parts.is_empty()).then(|| parts.join("/"))
}

/// Whether a word could be a file's path rather than an ordinary word: a file named
/// `test` at the root isn't looked for, `Makefile` and `a.ts` are.
fn like_a_file(path: &str) -> bool {
    path.contains(['/', '.']) || path.starts_with(|c: char| c.is_uppercase())
}
