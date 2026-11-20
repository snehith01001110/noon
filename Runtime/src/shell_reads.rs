//! Files a finished shell command read, for the map's agent activity. Agents often
//! read code with commands (`cat`, `sed -n`, `rg`) instead of a file tool, so the
//! command a hook reports is the only record of those reads. Only plain, literal
//! forms are followed: a word Atlas can't know exactly (a variable, a glob, a
//! substitution) is never a file, and a command with subshells, command
//! substitution or here-documents gives no files at all. Each path must still be
//! a regular file inside the task's workspace (`provider::file_identity`).
use std::path::{Component, Path, PathBuf};

/// Longer commands (generated scripts) are not read.
pub const COMMAND_LIMIT: usize = 16 * 1024;
/// Files reported for one command.
pub const FILE_LIMIT: usize = 64;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Access {
    Read,
    Search,
}

/// One shell word. `text` is exact only when `literal`.
#[derive(Debug)]
pub(crate) struct Word {
    pub(crate) text: String,
    pub(crate) literal: bool,
    assignment: bool,
    /// Starts with an unquoted `=`: zsh replaces it with a command's path and, when
    /// there is none, stops the whole command string.
    equals: bool,
    /// Has an unquoted `*`, `?` or `[`: in zsh, one that matches nothing fails.
    glob: bool,
    /// Has a `$` expansion: under `set -u`, an unset one stops the shell.
    variable: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Separator {
    /// `;`, `&`, a newline, or the start of the command.
    Sequence,
    And,
    Or,
    Pipe,
}

#[derive(Debug)]
pub(crate) struct Simple {
    /// What joins this command to the one before it.
    after: Separator,
    /// Whether a pipe joins it to the next command.
    piped: bool,
    /// Whether `&` runs it in the background (in a subshell).
    background: bool,
    /// Whether it has a redirection, which can fail.
    redirected: bool,
    pub(crate) words: Vec<Word>,
    /// The targets of its output redirections (`>`, `>>`, `>|`, `&>`, `>& file`),
    /// for `shell_writes`; not descriptor copies (`2>&1`, `>&2-`) or inputs.
    pub(crate) outputs: Vec<Word>,
}

/// What the next word is the target of.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Target {
    /// An input, or an input's descriptor copy (`<&0`): not a file written.
    Other,
    Output,
    /// After `>&`: a descriptor (`2`, `-`, bash's `2-` move) copies it; any
    /// other word is a file both streams go to (bash's and zsh's `>& file`;
    /// `2>& file`, a bash error, is zsh's write and counted as one).
    Copy,
    /// A here-document's delimiter; `true` for `<<-` (leading tabs dropped).
    HereDocument(bool),
}

/// The files `command`, run in `cwd`, read or searched, as workspace file identities,
/// at most `FILE_LIMIT`, in order of first appearance.
#[cfg(test)]
pub fn files(command: &str, cwd: Option<&Path>, workspace: &Path) -> Vec<(Access, String)> {
    files_in(command, cwd, workspace, &|_| false)
        .into_iter()
        .filter_map(|found| match found {
            Found::Workspace(access, id) => Some((access, id)),
            Found::Elsewhere(..) => None,
        })
        .collect()
}

/// A file a command read or searched (XP4): in the task's workspace (its file
/// identity) or in a folder `may_look` accepted (its path, for `place::locate`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Found {
    Workspace(Access, String),
    Elsewhere(Access, PathBuf),
}

/// `files`, also looking where `may_look` says (an imported project's folder, a
/// task's workspace): asked only for paths outside the workspace, at most
/// `FILE_LIMIT` results in all.
pub fn files_in(
    command: &str,
    cwd: Option<&Path>,
    workspace: &Path,
    may_look: &dyn Fn(&Path) -> bool,
) -> Vec<Found> {
    let mut result: Vec<Found> = Vec::new();
    // Nothing outside the workspace (or where `may_look` allows) is looked at (it
    // may be a slow volume), so a `cd` or read there is never a certain success.
    let root = workspace.canonicalize().ok();
    let in_workspace =
        |p: &Path| p.starts_with(workspace) || root.as_deref().is_some_and(|r| p.starts_with(r));
    let inside = |p: &Path| {
        if in_workspace(p) || may_look(p) {
            kind(p)
        } else {
            Kind::Other
        }
    };
    // Each candidate costs a few file-system checks in the hook's short time.
    for (access, path) in paths(command, cwd, &inside)
        .into_iter()
        .take(4 * FILE_LIMIT)
    {
        if result.len() == FILE_LIMIT {
            break;
        }
        // Elsewhere, a path is taken as spelled with `..` resolved (`../other/a`).
        let spelled = || crate::place::lexical(&path).filter(|p| !in_workspace(p) && may_look(p));
        let found = if let Some(id) = crate::provider::file_identity(workspace, &path) {
            Found::Workspace(access, id)
        } else if let Some(elsewhere) = spelled().filter(|p| kind(p) == Kind::File) {
            Found::Elsewhere(access, elsewhere)
        } else {
            continue;
        };
        if !result.contains(&found) {
            result.push(found);
        }
    }
    result
}

/// What is at a path, as far as knowing that a `cd` or a plain read succeeded.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    File,
    Directory,
    Other,
}
fn kind(path: &Path) -> Kind {
    match std::fs::metadata(path) {
        Ok(m) if m.is_file() => Kind::File,
        Ok(m) if m.is_dir() => Kind::Directory,
        _ => Kind::Other,
    }
}

/// Candidate paths, before the workspace checks.
///
/// Neither agent reports a command's exit status, so a command counts only when it
/// certainly ran:
/// - never after `||`, and nothing from the first compound command (`if`, a loop,
///   `{ …; }`) or `exit`, `exec`, `eval` or `source` on;
/// - after `&&` (or `;` under `set -e`) only when everything before it certainly
///   succeeded. Atlas knows that only for a whole pipeline, in this shell, with no
///   redirection: a `cd` into an existing directory, `true`, `:`, `echo`, `pwd`,
///   valid `set` options, and `cat`/`nl`/`head`/`tail` of existing files with
///   option forms macOS's tools accept.
///
/// Relative paths resolve against `cwd` only while the directory is known: a hook may
/// report the directory from before or after the command, so in a command with any
/// `cd`, `pushd` or `popd` a relative path counts only after a `cd` to an absolute path.
fn paths(
    command: &str,
    cwd: Option<&Path>,
    kind: &dyn Fn(&Path) -> Kind,
) -> Vec<(Access, PathBuf)> {
    if command.len() > COMMAND_LIMIT {
        return Vec::new();
    }
    let Some(commands) = parse(command) else {
        return Vec::new();
    };
    let changes = |w: &Word| w.literal && matches!(w.text.as_str(), "cd" | "pushd" | "popd");
    let changes_directory = commands.iter().flat_map(|c| &c.words).any(changes);
    let mut base = cwd
        .filter(|p| p.is_absolute() && !changes_directory)
        .map(Path::to_path_buf);
    let resolve = |base: &Option<PathBuf>, text: &str| {
        let path = Path::new(text);
        if path.is_absolute() {
            normal(path)
        } else {
            base.as_ref().and_then(|b| normal(&b.join(path)))
        }
    };
    let mut result = Vec::new();
    // Whether the current command certainly runs, whether the previous pipeline
    // certainly succeeded, and whether `set -e` may be on.
    let (mut runs, mut succeeded, mut errexit, mut nounset) = (true, true, false, false);
    for simple in &commands {
        runs = match simple.after {
            Separator::Sequence if errexit => runs && succeeded,
            Separator::Sequence => true,
            Separator::And => runs && succeeded,
            Separator::Or => false,
            Separator::Pipe => runs,
        };
        // zsh stops the whole command string at an `=word` it can't expand, and
        // under `set -u` an unset variable stops the shell.
        if simple
            .words
            .iter()
            .any(|w| w.equals || (nounset && w.variable))
        {
            break;
        }
        // Alone: a whole pipeline, run in this shell, with no redirection to fail.
        let alone = simple.after != Separator::Pipe
            && !simple.piped
            && !simple.background
            && !simple.redirected;
        succeeded = false;
        let words: Vec<&Word> = simple.words.iter().skip_while(|w| w.assignment).collect();
        let Some(first) = words.first() else {
            // Literal assignments only.
            succeeded = runs && alone;
            continue;
        };
        // Compound commands (`if`, loops, `{ …; }`) run their parts conditionally,
        // and `exit`, `exec`, `eval` and `source` may end or change anything after
        // them: nothing from here on is known to run.
        if matches!(
            first.text.as_str(),
            "if" | "then"
                | "elif"
                | "else"
                | "fi"
                | "while"
                | "until"
                | "for"
                | "do"
                | "done"
                | "select"
                | "case"
                | "esac"
                | "function"
                | "coproc"
                | "{"
                | "}"
                | "repeat"
                | "exit"
                | "return"
                | "exec"
                | "logout"
                | "eval"
                | "source"
                | "."
        ) {
            break;
        }
        let name = first.literal.then_some(first.text.as_str());
        let args = &words[1..];
        // In zsh a glob that matches nothing stops the whole command string at a
        // builtin, and keeps any other command from running at all.
        let glob = simple.words.iter().any(|w| w.glob);
        let reader = name.is_some_and(|n| READERS.iter().any(|(r, _, _)| *r == n));
        if glob && !reader {
            break;
        }
        match name {
            Some("cd") if runs && alone => {
                base = match args {
                    [target] if target.literal && target.text != "-" => {
                        resolve(&base, &target.text)
                    }
                    _ => None,
                };
                succeeded = base.as_deref().is_some_and(|b| kind(b) == Kind::Directory);
                continue;
            }
            Some("set") => {
                // zsh option names ignore case and underscores (`ERR_EXIT`).
                let sets = |flag: char, option: &str| {
                    args.iter().any(|a| {
                        !a.literal
                            || (a.text.starts_with('-')
                                && !a.text.starts_with("--")
                                && a.text.contains(flag))
                            || a.text.to_ascii_lowercase().replace('_', "") == option
                    })
                };
                errexit |= sets('e', "errexit");
                nounset |= sets('u', "nounset");
                succeeded = runs && alone && valid_set(args);
                continue;
            }
            // zsh's `setopt` may turn on `ERR_EXIT` under any spelling.
            Some("setopt" | "unsetopt") => {
                errexit = true;
                nounset = true;
                continue;
            }
            // A glob that matches nothing fails the command in zsh.
            Some("true" | ":" | "echo") => {
                succeeded = runs && alone && args.iter().all(|a| a.literal);
                continue;
            }
            Some("pwd") => {
                succeeded = runs && alone && args.is_empty();
                continue;
            }
            _ => {}
        }
        // A change of directory Atlas can't follow: piped, conditional, in the
        // background, or not the command itself (`command cd sub`).
        if words.iter().any(|w| changes(w)) {
            base = None;
        }
        let Some((access, operands)) = name.and_then(|name| operands(name, args)) else {
            continue;
        };
        // A reader with a glob may not run at all (zsh), so none of its files count.
        if !runs || glob {
            continue;
        }
        let mut all_files = !operands.is_empty();
        for word in operands {
            let full = (word.literal && !word.text.is_empty() && word.text != "-")
                .then(|| resolve(&base, &word.text))
                .flatten();
            all_files &= full.as_deref().is_some_and(|p| kind(p) == Kind::File);
            if let Some(full) = full {
                result.push((access, full));
            }
        }
        succeeded = alone && all_files && name.is_some_and(|name| plain_read(name, args));
    }
    result
}

/// Whether a read of existing files certainly succeeds: `cat`, `nl`, `head` and
/// `tail` with only option forms macOS's tools accept. A GNU-only option (`cat -A`,
/// `head -n -5`) fails there, so it never counts as success.
fn plain_read(name: &str, args: &[&Word]) -> bool {
    if !matches!(name, "cat" | "nl" | "head" | "tail") {
        return false;
    }
    // `head` fails on a count of 0; `tail` doesn't.
    let digits = |t: &str| {
        !t.is_empty()
            && t.bytes().all(|b| b.is_ascii_digit())
            && (name == "tail" || t.bytes().any(|b| b != b'0'))
    };
    let mut i = 0;
    let mut operand_seen = false;
    while i < args.len() {
        let (word, text) = (args[i], args[i].text.as_str());
        i += 1;
        if !word.literal {
            return false;
        }
        if !text.starts_with('-') || text == "-" {
            operand_seen = true;
            continue;
        }
        // macOS's tools take options only before the first operand; a later one
        // is a missing file, and the command fails.
        if operand_seen {
            return false;
        }
        let valid = match name {
            "cat" => text.len() > 1 && text[1..].bytes().all(|b| b"bensuv".contains(&b)),
            "nl" => text == "-ba",
            "head" | "tail" => {
                if text == "-n" || text == "-c" {
                    i += 1;
                    args.get(i - 1).is_some_and(|v| {
                        v.literal
                            && (digits(&v.text)
                                || (name == "tail" && v.text.strip_prefix('+').is_some_and(digits)))
                    })
                } else {
                    digits(&text[1..])
                        || ((text.starts_with("-n") || text.starts_with("-c"))
                            && digits(&text[2..]))
                }
            }
            _ => false,
        };
        if !valid {
            return false;
        }
    }
    true
}

/// Whether `set`'s arguments are all valid shell options (then it succeeds).
fn valid_set(args: &[&Word]) -> bool {
    let name = |w: Option<&&Word>| {
        w.is_some_and(|w| {
            w.literal
                && ["errexit", "pipefail", "nounset", "xtrace", "verbose"]
                    .contains(&w.text.as_str())
        })
    };
    let mut i = 0;
    while i < args.len() {
        let text = args[i].text.as_str();
        let flags = text.strip_prefix('-').or_else(|| text.strip_prefix('+'));
        match flags {
            Some(flags)
                if args[i].literal
                    && !flags.is_empty()
                    && flags.bytes().all(|b| b"euxvo".contains(&b)) =>
            {
                if flags.contains('o') {
                    i += 1;
                    if !name(args.get(i)) {
                        return false;
                    }
                }
            }
            _ => return false,
        }
        i += 1;
    }
    true
}

/// `.` components dropped; `..` refused (a symlinked parent would change its meaning).
fn normal(path: &Path) -> Option<PathBuf> {
    let mut result = PathBuf::new();
    for component in path.components() {
        match component {
            Component::RootDir => result.push("/"),
            Component::Normal(part) => result.push(part),
            Component::CurDir => {}
            Component::ParentDir | Component::Prefix(_) => return None,
        }
    }
    result.is_absolute().then_some(result)
}

/// Options of one command: those taking a value, those that mean it may write, and
/// whether a pattern or program can come from an option instead of the first operand.
struct Spec {
    value_short: &'static str,
    value_long: &'static [&'static str],
    refuse_short: &'static str,
    refuse_long: &'static [&'static str],
    /// Short options that supply the pattern or program (`-e`, `-f`).
    pattern_short: &'static str,
    pattern_long: &'static [&'static str],
    /// The first operand is a pattern, script or program unless an option gave one.
    leading_pattern: bool,
}

const READERS: [(&str, Access, Spec); 11] = [
    ("cat", Access::Read, spec("", &[], "", &[], false)),
    ("nl", Access::Read, spec("bdfhilnsvw", &[], "", &[], false)),
    (
        "head",
        Access::Read,
        spec("nc", &["lines", "bytes"], "", &[], false),
    ),
    (
        "tail",
        Access::Read,
        spec("ncb", &["lines", "bytes"], "", &[], false),
    ),
    (
        "sed",
        Access::Read,
        Spec {
            value_short: "efl",
            value_long: &["expression", "file", "line-length"],
            // `-i` (GNU and BSD) and BSD `-I` edit in place.
            refuse_short: "iI",
            refuse_long: &["in-place"],
            pattern_short: "ef",
            pattern_long: &["expression", "file"],
            leading_pattern: true,
        },
    ),
    ("awk", Access::Read, awk()),
    ("gawk", Access::Read, awk()),
    ("grep", Access::Search, grep()),
    ("egrep", Access::Search, grep()),
    ("fgrep", Access::Search, grep()),
    (
        "rg",
        Access::Search,
        Spec {
            value_short: "efgtTmABCMjdrE",
            value_long: &[
                "regexp",
                "file",
                "glob",
                "iglob",
                "type",
                "type-not",
                "type-add",
                "type-clear",
                "max-count",
                "after-context",
                "before-context",
                "context",
                "max-columns",
                "threads",
                "max-depth",
                "replace",
                "encoding",
                "sort",
                "sortr",
                "max-filesize",
                "path-separator",
                "pre",
                "pre-glob",
                "context-separator",
                "field-match-separator",
                "field-context-separator",
                "colors",
                "color",
                "engine",
                "ignore-file",
                "dfa-size-limit",
                "regex-size-limit",
                "hostname-bin",
                "hyperlink-format",
                "generate",
            ],
            refuse_short: "",
            // Listing paths reads no file.
            refuse_long: &["files", "type-list"],
            pattern_short: "ef",
            pattern_long: &["regexp", "file"],
            leading_pattern: true,
        },
    ),
];
const fn spec(
    value_short: &'static str,
    value_long: &'static [&'static str],
    refuse_short: &'static str,
    refuse_long: &'static [&'static str],
    leading_pattern: bool,
) -> Spec {
    Spec {
        value_short,
        value_long,
        refuse_short,
        refuse_long,
        pattern_short: "",
        pattern_long: &[],
        leading_pattern,
    }
}
const fn awk() -> Spec {
    Spec {
        value_short: "Fvf",
        value_long: &[],
        refuse_short: "",
        refuse_long: &[],
        pattern_short: "f",
        pattern_long: &[],
        leading_pattern: true,
    }
}
const fn grep() -> Spec {
    Spec {
        value_short: "efmABCdD",
        value_long: &[
            "regexp",
            "file",
            "max-count",
            "after-context",
            "before-context",
            "context",
            "directories",
            "devices",
            "include",
            "exclude",
            "exclude-dir",
            "label",
        ],
        refuse_short: "",
        refuse_long: &[],
        pattern_short: "ef",
        pattern_long: &["regexp", "file"],
        leading_pattern: true,
    }
}

/// The file operands of a known reading command, or None.
fn operands<'a>(name: &str, args: &[&'a Word]) -> Option<(Access, Vec<&'a Word>)> {
    let (_, access, spec) = READERS.iter().find(|(n, _, _)| *n == name)?;
    let mut positional = Vec::new();
    let mut pattern_given = false;
    let mut options = true;
    let mut i = 0;
    while i < args.len() {
        let word = args[i];
        i += 1;
        let text = word.text.as_str();
        if !options || !word.literal || !text.starts_with('-') || text == "-" {
            positional.push(word);
            continue;
        }
        if text == "--" {
            options = false;
            continue;
        }
        if let Some(long) = text.strip_prefix("--") {
            let (option, attached) = match long.split_once('=') {
                Some((option, _)) => (option, true),
                None => (long, false),
            };
            if spec.refuse_long.contains(&option) {
                return None;
            }
            pattern_given |= spec.pattern_long.contains(&option);
            if !attached && spec.value_long.contains(&option) {
                i += 1;
            }
            continue;
        }
        // A cluster of short options; a value-taking one ends it.
        for (at, letter) in text[1..].char_indices() {
            if spec.refuse_short.contains(letter) {
                return None;
            }
            pattern_given |= spec.pattern_short.contains(letter);
            if spec.value_short.contains(letter) {
                if at + letter.len_utf8() == text.len() - 1 {
                    i += 1;
                }
                break;
            }
        }
    }
    if spec.leading_pattern && !pattern_given && !positional.is_empty() {
        positional.remove(0);
    }
    Some((*access, positional))
}

/// Simple commands, or None for anything that isn't a plain list of them.
fn parse(command: &str) -> Option<Vec<Simple>> {
    parse_with(command, false)
}

/// `parse`; with `here_documents`, a here-document (`<<`, `<<-`, `<<<`) is
/// allowed and its body skipped (`shell_writes`: `cat > f <<'EOF'` is how
/// agents write files). Reads keep refusing them.
pub(crate) fn parse_with(command: &str, here_documents: bool) -> Option<Vec<Simple>> {
    let mut commands = Vec::new();
    match scan(command, here_documents, &mut commands) {
        Scan::Done => Some(commands),
        Scan::Unsupported | Scan::Invalid => None,
    }
}

/// `parse_with(command, true)`, except that a subshell, a command or process
/// substitution or backquotes end the list instead of refusing it: the commands
/// complete before it, those the shell runs first (`shell_writes`: agents often
/// edit and then run a server as `(cd api && node server.js) &`).
pub(crate) fn parse_prefix(command: &str) -> Option<Vec<Simple>> {
    let mut commands = Vec::new();
    match scan(command, true, &mut commands) {
        Scan::Done | Scan::Unsupported => Some(commands),
        Scan::Invalid => None,
    }
}

/// How a scan ended: the whole command, a construct this parser doesn't follow
/// (the commands before it are in the list), or a command the shell refuses.
enum Scan {
    Done,
    Unsupported,
    Invalid,
}

fn scan(command: &str, here_documents: bool, commands: &mut Vec<Simple>) -> Scan {
    let mut current = Simple {
        after: Separator::Sequence,
        piped: false,
        background: false,
        redirected: false,
        words: Vec::new(),
        outputs: Vec::new(),
    };
    let mut word: Option<Word> = None;
    // The next word is a redirection target, not an argument.
    let mut redirect = false;
    let mut target = Target::Other;
    // Here-documents whose bodies start at the next line break.
    let mut pending: Vec<(String, bool)> = Vec::new();
    let mut chars = command.chars().peekable();
    fn finish(
        word: &mut Option<Word>,
        current: &mut Simple,
        redirect: &mut bool,
        target: Target,
        pending: &mut Vec<(String, bool)>,
    ) {
        if let Some(w) = word.take() {
            if *redirect {
                *redirect = false;
                match target {
                    Target::Output => current.outputs.push(w),
                    Target::Copy if !(w.literal && descriptor(&w.text)) => current.outputs.push(w),
                    Target::Copy => {}
                    Target::HereDocument(tabs) => pending.push((w.text, tabs)),
                    Target::Other => {}
                }
            } else {
                current.words.push(w);
            }
        }
    }
    let separate = |current: &mut Simple, commands: &mut Vec<Simple>, next: Separator| {
        let finished = std::mem::replace(
            current,
            Simple {
                after: next,
                piped: false,
                background: false,
                redirected: false,
                words: Vec::new(),
                outputs: Vec::new(),
            },
        );
        if !finished.words.is_empty() {
            commands.push(finished);
        }
    };
    while let Some(c) = chars.next() {
        match c {
            ' ' | '\t' => finish(&mut word, &mut current, &mut redirect, target, &mut pending),
            '\n' | ';' | '&' | '|' => {
                finish(&mut word, &mut current, &mut redirect, target, &mut pending);
                if redirect {
                    return Scan::Invalid;
                }
                if c == '\n' && !pending.is_empty() {
                    // The bodies follow, each up to its delimiter's own line.
                    for (delimiter, tabs) in std::mem::take(&mut pending) {
                        loop {
                            let mut line = String::new();
                            let mut ended = true;
                            for c in chars.by_ref() {
                                if c == '\n' {
                                    ended = false;
                                    break;
                                }
                                line.push(c);
                            }
                            let line = if tabs {
                                line.trim_start_matches('\t')
                            } else {
                                &line
                            };
                            if line == delimiter || ended {
                                break;
                            }
                        }
                    }
                }
                // A line break after an operator continues its list, as does a
                // blank line.
                if c == '\n' && current.words.is_empty() && !current.redirected {
                    continue;
                }
                let next = match c {
                    '&' if chars.peek() == Some(&'&') => {
                        chars.next();
                        Separator::And
                    }
                    '&' if chars.peek() == Some(&'>') => {
                        // `&>file`: both streams to a file.
                        chars.next();
                        if chars.peek() == Some(&'>') {
                            chars.next();
                        }
                        redirect = true;
                        target = Target::Output;
                        current.redirected = true;
                        continue;
                    }
                    '|' if chars.peek() == Some(&'|') => {
                        chars.next();
                        Separator::Or
                    }
                    '|' => {
                        if chars.peek() == Some(&'&') {
                            chars.next();
                        }
                        current.piped = true;
                        Separator::Pipe
                    }
                    '&' => {
                        current.background = true;
                        Separator::Sequence
                    }
                    _ => Separator::Sequence,
                };
                // An empty command before `;`, `&`, `&&`, `||` or `|` is a syntax
                // error: the shell runs nothing.
                if current.words.is_empty() {
                    return Scan::Invalid;
                }
                separate(&mut current, commands, next);
            }
            '<' | '>' => {
                // A descriptor number just before the operator belongs to it; any
                // other word just before it is an ordinary argument.
                match word.take() {
                    Some(w)
                        if !redirect
                            && w.literal
                            && !w.text.is_empty()
                            && w.text.bytes().all(|b| b.is_ascii_digit()) => {}
                    other => {
                        word = other;
                        finish(&mut word, &mut current, &mut redirect, target, &mut pending);
                    }
                }
                if redirect {
                    return Scan::Invalid;
                }
                current.redirected = true;
                target = if c == '>' {
                    Target::Output
                } else {
                    Target::Other
                };
                match (c, chars.peek()) {
                    ('<', Some('<')) if here_documents => {
                        chars.next();
                        match chars.peek() {
                            // A here-string: its word is text, not a file.
                            Some('<') => {
                                chars.next();
                            }
                            Some('-') => {
                                chars.next();
                                target = Target::HereDocument(true);
                            }
                            _ => target = Target::HereDocument(false),
                        }
                    }
                    ('<', Some('<' | '(')) | ('>', Some('(')) => return Scan::Unsupported,
                    ('>', Some('&')) => {
                        // `>&2`: a descriptor copy; `>& file`: a file.
                        chars.next();
                        target = Target::Copy;
                    }
                    (_, Some('>' | '&' | '|')) => {
                        chars.next();
                    }
                    _ => {}
                }
                redirect = true;
            }
            '(' | ')' | '`' => return Scan::Unsupported,
            '#' if word.is_none() => {
                while chars.peek().is_some_and(|c| *c != '\n') {
                    chars.next();
                }
            }
            // A line continuation joins lines without starting or ending a word.
            '\\' if chars.peek() == Some(&'\n') => {
                chars.next();
            }
            _ => {
                let starting = word.is_none();
                let w = word.get_or_insert_with(|| Word {
                    text: String::new(),
                    literal: true,
                    assignment: false,
                    equals: false,
                    glob: false,
                    variable: false,
                });
                match c {
                    '=' if starting => {
                        w.equals = true;
                        w.literal = false;
                        w.text.push(c);
                    }
                    '\'' => loop {
                        match chars.next() {
                            Some('\'') => break,
                            Some(c) => w.text.push(c),
                            None => return Scan::Invalid,
                        }
                    },
                    '"' => loop {
                        match chars.next() {
                            None => return Scan::Invalid,
                            Some('"') => break,
                            Some('`') => return Scan::Unsupported,
                            Some('$') => {
                                if chars.peek() == Some(&'(') {
                                    return Scan::Unsupported;
                                }
                                w.literal = false;
                                w.variable = true;
                            }
                            Some('\\') => match chars.next() {
                                None => return Scan::Invalid,
                                Some(c @ ('$' | '`' | '"' | '\\')) => w.text.push(c),
                                Some('\n') => {}
                                Some(c) => {
                                    w.text.push('\\');
                                    w.text.push(c);
                                }
                            },
                            Some(c) => w.text.push(c),
                        }
                    },
                    '\\' => match chars.next() {
                        Some('\n') => {}
                        Some(c) => w.text.push(c),
                        None => return Scan::Invalid,
                    },
                    '$' => {
                        if chars.peek() == Some(&'(') {
                            return Scan::Unsupported;
                        }
                        w.literal = false;
                        w.variable = true;
                    }
                    '=' if w.literal
                        && !w.assignment
                        && current.words.iter().all(|w| w.assignment)
                        && is_name(&w.text) =>
                    {
                        w.assignment = true;
                        w.text.push(c);
                    }
                    '*' | '?' | '[' => {
                        w.literal = false;
                        w.glob = true;
                        w.text.push(c);
                    }
                    '{' | '}' => {
                        w.literal = false;
                        w.text.push(c);
                    }
                    '~' if w.text.is_empty() => {
                        w.literal = false;
                        w.text.push(c);
                    }
                    c => w.text.push(c),
                }
            }
        }
    }
    finish(&mut word, &mut current, &mut redirect, target, &mut pending);
    if redirect || (current.words.is_empty() && current.after != Separator::Sequence) {
        return Scan::Invalid;
    }
    separate(&mut current, commands, Separator::Sequence);
    Scan::Done
}

/// A word after `>&` naming a descriptor, not a file: `2`, `-`, `2-` (empty
/// too: bash refuses it).
fn descriptor(text: &str) -> bool {
    let digits = text.strip_suffix('-').unwrap_or(text);
    digits.bytes().all(|b| b.is_ascii_digit())
}

fn is_name(text: &str) -> bool {
    let mut bytes = text.bytes();
    bytes
        .next()
        .is_some_and(|b| b == b'_' || b.is_ascii_alphabetic())
        && bytes.all(|b| b == b'_' || b.is_ascii_alphanumeric())
}

#[cfg(test)]
mod tests;
