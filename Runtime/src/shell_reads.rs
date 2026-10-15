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
struct Word {
    text: String,
    literal: bool,
    assignment: bool,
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
struct Simple {
    /// What joins this command to the one before it.
    after: Separator,
    /// Whether a pipe joins it to the next command.
    piped: bool,
    words: Vec<Word>,
}

/// The files `command`, run in `cwd`, read or searched, as workspace file identities,
/// at most `FILE_LIMIT`, in order of first appearance.
pub fn files(command: &str, cwd: Option<&Path>, workspace: &Path) -> Vec<(Access, String)> {
    let mut result: Vec<(Access, String)> = Vec::new();
    // Each candidate costs a few file-system checks in the hook's short time.
    for (access, path) in paths(command, cwd, &kind).into_iter().take(4 * FILE_LIMIT) {
        if result.len() == FILE_LIMIT {
            break;
        }
        if let Some(id) = crate::provider::file_identity(workspace, &path) {
            if !result.iter().any(|(a, known)| *a == access && *known == id) {
                result.push((access, id));
            }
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
/// certainly ran: never after `||`, `exit` or `exec`, and after `&&` (or `;` under
/// `set -e`) only when everything before it certainly succeeded. Atlas knows that only
/// for a `cd` into an existing directory, `true`, `:`, `echo`, `pwd`, and
/// `cat`/`nl`/`head`/`tail` of existing files.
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
    let (mut runs, mut succeeded, mut errexit) = (true, true, false);
    for simple in &commands {
        runs = match simple.after {
            Separator::Sequence if errexit => runs && succeeded,
            Separator::Sequence => true,
            Separator::And => runs && succeeded,
            Separator::Or => false,
            Separator::Pipe => runs,
        };
        let alone = simple.after != Separator::Pipe && !simple.piped;
        succeeded = false;
        let words: Vec<&Word> = simple.words.iter().skip_while(|w| w.assignment).collect();
        let Some(first) = words.first() else {
            // Literal assignments only.
            succeeded = runs && alone;
            continue;
        };
        let name = first.literal.then_some(first.text.as_str());
        let args = &words[1..];
        match name {
            Some("exit" | "return" | "exec" | "logout") => break,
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
                errexit |= args.iter().any(|a| {
                    a.literal
                        && ((a.text.starts_with('-')
                            && !a.text.starts_with("--")
                            && a.text.contains('e'))
                            || a.text == "errexit")
                });
                succeeded = runs && alone;
                continue;
            }
            Some("true" | ":" | "echo" | "pwd") => {
                succeeded = runs && alone;
                continue;
            }
            _ => {}
        }
        // A change of directory Atlas can't follow: piped, conditional, or not
        // the command itself (`then cd sub`, `command cd sub`).
        if words.iter().any(|w| changes(w)) {
            base = None;
        }
        let Some((access, operands)) = name.and_then(|name| operands(name, args)) else {
            continue;
        };
        let mut all_files = !operands.is_empty();
        for word in operands {
            let full = (word.literal && !word.text.is_empty() && word.text != "-")
                .then(|| resolve(&base, &word.text))
                .flatten();
            all_files &= full.as_deref().is_some_and(|p| kind(p) == Kind::File);
            if let (true, Some(full)) = (runs, full) {
                result.push((access, full));
            }
        }
        succeeded =
            runs && alone && all_files && matches!(name, Some("cat" | "nl" | "head" | "tail"));
    }
    result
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
    let mut commands = Vec::new();
    let mut current = Simple {
        after: Separator::Sequence,
        piped: false,
        words: Vec::new(),
    };
    let mut word: Option<Word> = None;
    // The next word is a redirection target, not an argument.
    let mut redirect = false;
    let mut chars = command.chars().peekable();
    fn finish(word: &mut Option<Word>, current: &mut Simple, redirect: &mut bool) {
        if let Some(w) = word.take() {
            if *redirect {
                *redirect = false;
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
                words: Vec::new(),
            },
        );
        if !finished.words.is_empty() {
            commands.push(finished);
        }
    };
    while let Some(c) = chars.next() {
        match c {
            ' ' | '\t' => finish(&mut word, &mut current, &mut redirect),
            '\n' | ';' | '&' | '|' => {
                finish(&mut word, &mut current, &mut redirect);
                if redirect {
                    return None;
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
                    _ => Separator::Sequence,
                };
                if next != Separator::Sequence && current.words.is_empty() {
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
                        finish(&mut word, &mut current, &mut redirect);
                    }
                }
                if redirect {
                    return None;
                }
                match (c, chars.peek()) {
                    ('<', Some('<' | '(')) | ('>', Some('(')) => return None,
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
            _ => {
                let w = word.get_or_insert_with(|| Word {
                    text: String::new(),
                    literal: true,
                    assignment: false,
                });
                match c {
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
                    }
                    '=' if w.literal
                        && !w.assignment
                        && current.words.iter().all(|w| w.assignment)
                        && is_name(&w.text) =>
                    {
                        w.assignment = true;
                        w.text.push(c);
                    }
                    '*' | '?' | '[' | '{' | '}' => {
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
    finish(&mut word, &mut current, &mut redirect);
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
