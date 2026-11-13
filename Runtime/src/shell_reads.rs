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
    /// The targets of its output redirections (`>`, `>>`, `>|`, `&>`), for
    /// `shell_writes`; not descriptor copies (`2>&1`) or inputs.
    pub(crate) outputs: Vec<Word>,
}

/// What the next word is the target of.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Target {
    /// An input, or a descriptor copy: not a file written.
    Other,
    Output,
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
                    return None;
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
                    return None;
                }
                separate(&mut current, &mut commands, next);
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
                    return None;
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
                    ('<', Some('<' | '(')) | ('>', Some('(')) => return None,
                    ('>', Some('&')) => {
                        // `>&2`: a descriptor copy.
                        chars.next();
                        target = Target::Other;
                    }
                    (_, Some('>' | '&' | '|')) => {
                        chars.next();
                    }
                    _ => {}
                }
                redirect = true;
            }
            '(' | ')' | '`' => return None,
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
                        match chars.next()? {
                            '\'' => break,
                            c => w.text.push(c),
                        }
                    },
                    '"' => loop {
                        match chars.next()? {
                            '"' => break,
                            '`' => return None,
                            '$' => {
                                if chars.peek() == Some(&'(') {
                                    return None;
                                }
                                w.literal = false;
                                w.variable = true;
                            }
                            '\\' => match chars.next()? {
                                c @ ('$' | '`' | '"' | '\\') => w.text.push(c),
                                '\n' => {}
                                c => {
                                    w.text.push('\\');
                                    w.text.push(c);
                                }
                            },
                            c => w.text.push(c),
                        }
                    },
                    '\\' => match chars.next() {
                        Some('\n') => {}
                        Some(c) => w.text.push(c),
                        None => return None,
                    },
                    '$' => {
                        if chars.peek() == Some(&'(') {
                            return None;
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
        return None;
    }
    separate(&mut current, &mut commands, Separator::Sequence);
    Some(commands)
}

fn is_name(text: &str) -> bool {
    let mut bytes = text.bytes();
    bytes
        .next()
        .is_some_and(|b| b == b'_' || b.is_ascii_alphabetic())
        && bytes.all(|b| b == b'_' || b.is_ascii_alphanumeric())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A stand-in file system: these are directories, a path naming "missing" is
    /// absent, and anything else is a file.
    fn fake(path: &Path) -> Kind {
        let text = path.to_string_lossy();
        if ["/w", "/w/sub", "/w/sub/inner"].contains(&text.as_ref()) {
            Kind::Directory
        } else if text.contains("missing") {
            Kind::Other
        } else {
            Kind::File
        }
    }
    fn found(command: &str, cwd: Option<&str>) -> Vec<(Access, String)> {
        paths(command, cwd.map(Path::new), &fake)
            .into_iter()
            .map(|(a, p)| (a, p.to_string_lossy().into_owned()))
            .collect()
    }
    fn reads(paths: &[&str]) -> Vec<(Access, String)> {
        paths
            .iter()
            .map(|p| (Access::Read, p.to_string()))
            .collect()
    }

    #[test]
    fn plain_reading_commands_name_their_files() {
        let cwd = Some("/w");
        assert_eq!(
            found(
                "cat -n Runtime/src/a.rs; echo ----; cat -n Core/b.swift",
                cwd
            ),
            reads(&["/w/Runtime/src/a.rs", "/w/Core/b.swift"])
        );
        assert_eq!(
            found("sed -n '1,100p' docs/WORKTABLE.md; tail -40 x.md", cwd),
            reads(&["/w/docs/WORKTABLE.md", "/w/x.md"])
        );
        assert_eq!(found("sed -n -e 1,5p a b", cwd), reads(&["/w/a", "/w/b"]));
        assert_eq!(
            found("head -n 20 ./a.rs | nl -ba", cwd),
            reads(&["/w/a.rs"])
        );
        assert_eq!(
            found("nl -ba src/x.rs | sed -n '10,20p'", cwd),
            reads(&["/w/src/x.rs"])
        );
        assert_eq!(found("awk 'NR>3' -F: f.txt", cwd), reads(&["/w/f.txt"]));
        assert_eq!(
            found("LC_ALL=C cat \"with space.md\" 2>/dev/null", cwd),
            reads(&["/w/with space.md"])
        );
        assert_eq!(
            found(
                "rg -n 'evidence|proof' -g '*.rs' Runtime/src/x.rs README.md",
                cwd
            ),
            vec![
                (Access::Search, "/w/Runtime/src/x.rs".into()),
                (Access::Search, "/w/README.md".into())
            ]
        );
        assert_eq!(
            found("grep -e foo -- a.c", cwd),
            vec![(Access::Search, "/w/a.c".into())]
        );
        assert_eq!(found("cat /abs/file", None), reads(&["/abs/file"]));
    }

    #[test]
    fn anything_not_known_exactly_names_no_file() {
        let cwd = Some("/w");
        for command in [
            "cat $(git ls-files)",
            "cat `ls`",
            "(cat a)",
            "cat <<EOF\nx\nEOF",
            "diff <(cat a) b",
            "cat 'unterminated",
            "rg --files src",
            "sed -i 's/a/b/' a.rs",
            "sed -ni 's/a/b/p' a.rs",
            "sed --in-place=.bak 1d a.rs",
            "sed -I .bak 1d a.rs",
            "git show HEAD:a.rs",
            "xargs cat < list",
            "ls src",
            "| cat a",
        ] {
            assert!(found(command, cwd).is_empty(), "{command}");
        }
        // Variables, globs, home and parents are never files.
        assert!(found("cat $F *.rs ~/x ../y a/../b {a,b}.rs", cwd).is_empty());
        assert!(found("cat \"$HOME/a\"", cwd).is_empty());
        // The pattern of grep/rg/sed/awk is not a file.
        assert!(found("rg a.rs", cwd).is_empty());
        assert!(found("sed -n 1p", cwd).is_empty());
        // Comments are not arguments.
        assert_eq!(found("cat a # b", cwd), reads(&["/w/a"]));
        assert_eq!(found("cat a>b c", cwd), reads(&["/w/a", "/w/c"]));
        assert_eq!(
            found("rg --files-with-matches x a.c", cwd),
            vec![(Access::Search, "/w/a.c".into())]
        );
    }

    #[test]
    fn a_changed_directory_is_followed_only_when_known() {
        // The hook's directory may be from before or after the command.
        assert_eq!(
            found("cat /w/a && cd /w/sub && cat b", Some("/w")),
            reads(&["/w/a", "/w/sub/b"])
        );
        assert_eq!(
            found("cd /w/sub && cd inner && cat b /abs", Some("/w")),
            reads(&["/w/sub/inner/b", "/abs"])
        );
        assert!(found("cd sub && cat b", Some("/w")).is_empty());
        assert!(found("cd /w && cd - && cat b", Some("/w")).is_empty());
        assert!(found("cd /x | cat b", Some("/w")).is_empty());
        assert!(found("cat a", Some("relative")).is_empty());
        // A `cd` that may fail ends what is known to run after it.
        assert!(found("cd \"$D\" && cat b /abs", Some("/w")).is_empty());
        assert!(found("cd /w/missing && cat /w/a", Some("/w")).is_empty());
        // A `cd` Atlas can't follow makes the directory unknown, wherever it is.
        assert!(found("if [ -d sub ]; then cd sub; fi; cat a", Some("/w")).is_empty());
        assert_eq!(
            found("cd /w/sub; command cd inner; cat b /abs", Some("/w")),
            reads(&["/abs"])
        );
    }

    #[test]
    fn only_commands_that_certainly_ran_count() {
        let cwd = Some("/w");
        // No exit status is known, so nothing after `||`, and after `&&` only
        // what follows certain success.
        assert!(found("false && cat a", cwd).is_empty());
        assert!(found("true || cat a", cwd).is_empty());
        assert!(found("cat a || cat b && cat c", cwd) == reads(&["/w/a"]));
        assert_eq!(
            found("rg -q x a.rs && sed -n 1,50p b.rs", cwd),
            vec![(Access::Search, "/w/a.rs".into())]
        );
        assert_eq!(
            found("cat a && echo --- && head -5 b && sed -n 1p c", cwd),
            reads(&["/w/a", "/w/b", "/w/c"])
        );
        assert_eq!(found("cat missing && cat b", cwd), reads(&["/w/missing"]));
        assert_eq!(found("cat a | head -1 && cat b", cwd), reads(&["/w/a"]));
        assert_eq!(
            found("A=1 && cat a; false; cat b", cwd),
            reads(&["/w/a", "/w/b"])
        );
        // `set -e` makes `;` conditional, and nothing runs after `exit` or `exec`.
        assert!(found("set -euo pipefail; false; cat a", cwd).is_empty());
        assert_eq!(found("set -e; cat a; cat b", cwd), reads(&["/w/a", "/w/b"]));
        assert_eq!(found("cat a; exit 0; cat b", cwd), reads(&["/w/a"]));
        assert_eq!(found("cat a; exec sh; cat b", cwd), reads(&["/w/a"]));
    }

    #[test]
    fn a_line_break_keeps_the_operator_before_it() {
        let cwd = Some("/w");
        assert!(found("false &&\ncat a", cwd).is_empty());
        assert!(found("true ||\n  cat a", cwd).is_empty());
        assert!(found("false &&  # comment\ncat a", cwd).is_empty());
        assert_eq!(
            found("rg -q x a.rs &&\n  sed -n 1,40p b.rs", cwd),
            vec![(Access::Search, "/w/a.rs".into())]
        );
        assert_eq!(found("cat a &&\n\n  cat b", cwd), reads(&["/w/a", "/w/b"]));
        assert_eq!(found("cat a\n\ncat b\n", cwd), reads(&["/w/a", "/w/b"]));
        // An empty command before an operator is a syntax error: nothing runs.
        for command in [
            "false && ;cat a",
            "cat a;; cat b",
            "cat a\n;cat b",
            "cat a &&",
            "cat a & & cat b",
        ] {
            assert!(found(command, cwd).is_empty(), "{command:?}");
        }
    }

    #[test]
    fn nothing_counts_from_a_compound_command_on() {
        let cwd = Some("/w");
        for command in [
            "false && { echo x; cat a; }",
            "true || { echo; cat a; }",
            "if rg -q foo a.rs; then\n  sed -n 1,40p b.rs\nelse\n  sed -n 1,40p c.rs\nfi",
            "while false; do\n  cat a\ndone",
            "for f in a b; do cat \"$f\"; done",
            "if [ -f a ]; then exit 0; fi; cat b",
            "if true; then set -e; fi; false; cat a",
            "eval 'cd /x'; cat /w/a",
            "source env.sh; cat /w/a",
            ". env.sh; cat /w/a",
        ] {
            assert!(found(command, cwd).is_empty(), "{command:?}");
        }
        assert_eq!(
            found("cat a; if x; then cat b; fi; cat c", cwd),
            reads(&["/w/a"])
        );
    }

    #[test]
    fn only_forms_macos_accepts_are_certain_success() {
        let cwd = Some("/w");
        // GNU-only options fail on macOS, so what follows `&&` may not run.
        for command in [
            "head -n -5 a && cat b",
            "cat -A a && cat b",
            "cat --number a && cat b",
        ] {
            assert_eq!(found(command, cwd), reads(&["/w/a"]), "{command}");
        }
        assert!(found("pwd -Z && cat b", cwd).is_empty());
        // A redirection can fail; a backgrounded command runs in a subshell.
        assert!(found("true > /w/missing/x && cat a", cwd).is_empty());
        assert!(found("cat a 2>/dev/null && cat b", cwd) == reads(&["/w/a"]));
        assert!(found("cd /w/sub & cat b", cwd).is_empty());
        assert_eq!(
            found(
                "cat -n a && tail -n +3 b && head -20 c && nl -ba d && pwd && cat e",
                cwd
            ),
            reads(&["/w/a", "/w/b", "/w/c", "/w/d", "/w/e"])
        );
        // `set` succeeds only with valid options; under `set -e`, `;` is conditional.
        assert_eq!(
            found("set -euo pipefail; cat a; cat b", cwd),
            reads(&["/w/a", "/w/b"])
        );
        assert!(found("set -e -o bogus; cat a", cwd).is_empty());
    }

    #[test]
    fn searches_and_scripts_are_never_certain_success() {
        let cwd = Some("/w");
        // They fail on no match or a bad script, so what follows `&&` may not run.
        assert_eq!(
            found("rg foo a.rs && sed -n 1,50p b.rs", cwd),
            vec![(Access::Search, "/w/a.rs".into())]
        );
        assert_eq!(
            found("grep foo a && cat b", cwd),
            vec![(Access::Search, "/w/a".into())]
        );
        assert_eq!(found("sed 's/x/' a && cat b", cwd), reads(&["/w/a"]));
        assert_eq!(found("awk 1 a && cat b", cwd), reads(&["/w/a"]));
        assert_eq!(
            found("set -e; grep foo a; cat b", cwd),
            vec![(Access::Search, "/w/a".into())]
        );
        // Options after an operand are missing files on macOS.
        assert_eq!(found("head a -n 5 && cat b", cwd), reads(&["/w/a"]));
        assert_eq!(
            found("tail a.log -n 20 && cat b", cwd),
            reads(&["/w/a.log"])
        );
        assert_eq!(found("cat a -n && cat b", cwd), reads(&["/w/a"]));
        // `head` fails on a count of 0; `tail` doesn't.
        assert_eq!(found("head -n 0 a && cat b", cwd), reads(&["/w/a"]));
        assert_eq!(found("tail -n 0 a && cat b", cwd), reads(&["/w/a", "/w/b"]));
    }

    #[test]
    fn zsh_stops_and_fails_where_bash_would_not() {
        let cwd = Some("/w");
        // An unquoted `=word` zsh can't expand stops the whole command string.
        assert_eq!(found("cat a; echo ===; cat b", cwd), reads(&["/w/a"]));
        assert!(found("echo ==== && cat b", cwd).is_empty());
        assert_eq!(
            found("cat a; echo '==='; cat b", cwd),
            reads(&["/w/a", "/w/b"])
        );
        assert_eq!(
            found("cat a; echo x=y && cat b", cwd),
            reads(&["/w/a", "/w/b"])
        );
        // A glob that matches nothing fails `echo`.
        assert!(found("echo *.md && cat b", cwd).is_empty());
        // `ERR_EXIT` under any spelling, and zsh's `repeat` loop.
        assert!(found("set -o ERR_EXIT; false; cat b", cwd).is_empty());
        assert!(found("setopt err_exit; false; cat b", cwd).is_empty());
        assert!(found("repeat 3 cat a; cat b", cwd).is_empty());
    }

    #[test]
    fn a_line_continuation_joins_lines() {
        let cwd = Some("/w");
        assert_eq!(found("cat a && \\\n  cat b", cwd), reads(&["/w/a", "/w/b"]));
        assert_eq!(found("cat a \\\n  && cat b", cwd), reads(&["/w/a", "/w/b"]));
        assert_eq!(found("cat \\\n  a", cwd), reads(&["/w/a"]));
        assert_eq!(found("cat sr\\\nc/a", cwd), reads(&["/w/src/a"]));
    }

    /// Generated command chains, run by the real bash and zsh with tracing: every
    /// file the parser credits must belong to a command that ran in both shells.
    #[test]
    fn claims_match_what_bash_and_zsh_actually_ran() {
        let shells = ["/bin/bash", "/bin/zsh"];
        if !shells.iter().all(|s| Path::new(s).exists()) {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        for k in 0..8 {
            std::fs::write(root.join(format!("f{k}")), "alpha\nbeta\n").unwrap();
        }
        // `{k}` is replaced by a file number unique within the chain.
        let atoms = [
            "cat f{k}",
            "cat -n f{k}",
            "head -n 1 f{k}",
            "tail -n +2 f{k}",
            "nl -ba f{k}",
            "sed -n 1p f{k}",
            "grep -q alpha f{k}",
            "grep zzz f{k}",
            "rg -q zzz f{k}",
            "cat m{k}",
            "false",
            "true",
            "echo x",
            "echo ===",
            "echo *.nomatch",
            "exit 0",
            "set -e",
            "{ cat f{k}; }",
            "if true; then cat f{k}; fi",
            "cat f{k} | head -1",
            "awk 'NR==1' f{k}",
            "cat f{k} *.nomatch",
            "set -u",
            "echo $NOPE",
            "cat \"$NOPE\" f{k}",
            "head -n 0 f{k}",
            "cat f{k} -n",
            "cat f{k} \\\n f{k}",
        ];
        let joiners = [" && ", " || ", "; ", "\n", " &&\n", " | ", " & "];
        let mut seed: u64 = 0x5eed;
        let mut next = |n: usize| {
            seed = seed
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            ((seed >> 33) as usize) % n
        };
        let mut claimed_total = 0;
        for _ in 0..300 {
            let mut command = String::new();
            for k in 0..2 + next(4) {
                if k > 0 {
                    command.push_str(joiners[next(joiners.len())]);
                }
                command.push_str(&atoms[next(atoms.len())].replace("{k}", &k.to_string()));
            }
            let claims: Vec<String> = paths(&command, Some(&root), &kind)
                .into_iter()
                .filter(|(_, p)| p.exists())
                .map(|(_, p)| p.file_name().unwrap().to_string_lossy().into_owned())
                .collect();
            claimed_total += claims.len();
            for shell in shells {
                // No startup files: only the command's own behaviour is compared.
                let quiet = if shell.ends_with("zsh") {
                    "-f"
                } else {
                    "--norc"
                };
                // A background job's error can land in the middle of a trace
                // line (zsh), so a run whose trace misses a file is tried again:
                // a claim fails only when three runs never show it.
                let mut missing = None;
                for _ in 0..3 {
                    let output = std::process::Command::new(shell)
                        .args([quiet, "-x", "-c", &command])
                        .current_dir(&root)
                        .env("PS4", "+ ")
                        .env_remove("BASH_ENV")
                        .env_remove("ENV")
                        .stdin(std::process::Stdio::null())
                        .output()
                        .unwrap();
                    let trace = String::from_utf8_lossy(&output.stderr).into_owned();
                    missing = claims
                        .iter()
                        .find(|file| {
                            !trace.lines().any(|l| {
                                l.starts_with('+') && l.split_whitespace().any(|w| w == *file)
                            })
                        })
                        .map(|file| (file.clone(), trace));
                    if missing.is_none() {
                        break;
                    }
                }
                if let Some((file, trace)) = missing {
                    panic!("{shell} never ran the command reading {file}:\n{command}\n{trace}");
                }
            }
        }
        // The chains do credit files: the check isn't vacuous.
        assert!(claimed_total > 100, "{claimed_total}");
    }

    #[test]
    fn only_regular_workspace_files_are_reported_once_and_bounded() {
        use base64::Engine;
        let workspace = tempfile::tempdir().unwrap();
        let root = workspace.path().canonicalize().unwrap();
        std::fs::create_dir(root.join("src")).unwrap();
        std::fs::write(root.join("src/a.rs"), "").unwrap();
        std::fs::write(root.join("b.md"), "").unwrap();
        std::os::unix::fs::symlink(root.join("b.md"), root.join("link.md")).unwrap();
        let id = |p: &str| base64::engine::general_purpose::STANDARD.encode(p);
        assert_eq!(
            files(
                "cat src/a.rs src b.md link.md missing /etc/hosts src/a.rs; rg x b.md",
                Some(&root),
                &root
            ),
            vec![
                (Access::Read, id("src/a.rs")),
                (Access::Read, id("b.md")),
                (Access::Search, id("b.md"))
            ]
        );
        let many = (0..100).map(|i| format!("f{i}")).collect::<Vec<_>>();
        for name in &many {
            std::fs::write(root.join(name), "").unwrap();
        }
        assert_eq!(
            files(&format!("cat {}", many.join(" ")), Some(&root), &root).len(),
            FILE_LIMIT
        );
        assert!(files(
            &format!("cat {}", "a ".repeat(COMMAND_LIMIT)),
            Some(&root),
            &root
        )
        .is_empty());
    }
}
