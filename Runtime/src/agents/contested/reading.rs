//! MG6: the parts of a shell command that may write a file they name, each with the
//! folder it runs in, for the search for contested files. What can only read is left
//! out: December 21's replay gave two of five agents more than twice as many notes
//! with it, nearly all on `cat`, `grep` and `git show`, whose plain forms get their
//! note after the read anyway (`shell_reads`).
//!
//! A light scan, not the shell's: what it can't tell counts as able to write, and a
//! folder it can't tell as unknown.

use super::ROOT;
use std::collections::HashSet;
use std::ops::Range;
use std::path::Path;
use std::rc::Rc;

/// Programs that write no file they are given, but for an output redirection's.
/// `awk`, `find`, `git`, `sed`, `sort` and `xargs` are looked at below.
const READERS: &[&str] = &[
    "[", "[[", "}", "basename", "cat", "cd", "cmp", "comm", "cut", "date", "diff", "dirname", "du",
    "echo", "egrep", "esac", "exit", "fgrep", "fi", "file", "grep", "head", "jq", "less", "ls",
    "md5", "more", "nl", "od", "open", "popd", "printf", "pushd", "pwd", "readlink", "realpath",
    "rg", "set", "shasum", "sleep", "stat", "tail", "test", "tr", "tree", "true", "type", "uniq",
    "unset", "wc", "which",
];
/// Git's commands that change files in the working folder; the others don't.
const GIT_WRITES: &[&str] = &[
    "am",
    "apply",
    "checkout",
    "checkout-index",
    "cherry-pick",
    "clean",
    "merge",
    "merge-file",
    "mv",
    "pull",
    "read-tree",
    "rebase",
    "reset",
    "restore",
    "revert",
    "rm",
    "stash",
    "switch",
];
/// Programs that run what they are given as input when no script is named.
const INTERPRETERS: &[&str] = &[
    "bash", "deno", "ed", "ex", "node", "perl", "python", "ruby", "sh", "swift", "zsh",
];
/// Programs whose output may be the names of the files they were given.
const LISTS: &[&str] = &["echo", "find", "git", "grep", "ls", "printf", "rg"];
/// Pipes followed from a reader to what reads its output.
const PIPES: usize = 16;
/// A folder's name longer than this counts as unknown.
const LONGEST: usize = 1_024;
/// Words before a command's name.
const BEFORE: &[&str] = &[
    "!", "do", "else", "elif", "if", "then", "time", "until", "while", "{",
];

/// A part of a command that may write what it names.
pub struct Part {
    pub ranges: Vec<Range<usize>>,
    /// Where it runs, `ROOT` standing for the workspace's folder; `None` unknown.
    pub folder: Option<Rc<Path>>,
}

/// The parts of `text`, run in `cwd`, that may write.
pub fn parts(text: &str, cwd: Option<&Path>) -> Vec<Part> {
    let mut commands = commands(text, cwd);
    for command in &mut commands {
        command.reads = command.only_reads();
        command.runs = command.program().is_some();
    }
    // A file written here and named again by what isn't a reader is likely run by it.
    let run: HashSet<&str> = commands
        .iter()
        .filter(|c| !c.reads)
        .flat_map(|c| &c.words)
        .map(|w| w.trim_start_matches("./"))
        .collect();
    let mut parts = Vec::new();
    for command in &commands {
        let is_run = |(_, name): &(_, String)| run.contains(name.trim_start_matches("./"));
        let writes = !command.reads
            || command.targets.iter().any(is_run)
            || feeds_a_writer(command, &commands);
        let ranges = if writes {
            command.ranges.clone()
        } else {
            command.targets.iter().map(|(at, _)| at.clone()).collect()
        };
        parts.push(Part {
            ranges,
            folder: command.works_in(),
        });
    }
    parts
}

/// Whether what a reader prints is run, or names the files another command writes.
fn feeds_a_writer(command: &Command, commands: &[Command]) -> bool {
    let mut from = command;
    for _ in 0..PIPES {
        let Some(next) = from.into.map(|index| &commands[index]) else {
            break;
        };
        if next.runs_its_input() {
            return true;
        }
        if !next.reads {
            return false;
        }
        from = next;
    }
    let lists = command.program().is_some_and(|(p, _)| LISTS.contains(&p));
    lists
        && from.within.is_some_and(|outer| {
            let outer = &commands[outer];
            // A variable set to it is common, and seldom a list of files to write.
            outer.runs && !outer.reads
        })
}

/// One simple command.
#[derive(Default)]
struct Command {
    /// Where it stands, its here-documents after it.
    ranges: Vec<Range<usize>>,
    words: Vec<String>,
    /// The files its output is redirected to: where they stand, and their names.
    targets: Vec<(Range<usize>, String)>,
    /// The folder its shell was in.
    folder: Option<Rc<Path>>,
    /// It can only read (`only_reads`, asked once).
    reads: bool,
    /// It names a program (`program`, looked for once).
    runs: bool,
    /// The command its output is piped into.
    into: Option<usize>,
    /// The command whose `$(…)` it stands in.
    within: Option<usize>,
}

impl Command {
    /// Its program's name without folders, and the words after it.
    fn program(&self) -> Option<(&str, &[String])> {
        let at = self
            .words
            .iter()
            .position(|w| !BEFORE.contains(&w.as_str()) && !assigns(w))?;
        let name = self.words[at].rsplit('/').next().unwrap_or_default();
        Some((name, &self.words[at + 1..]))
    }

    fn only_reads(&self) -> bool {
        let Some((name, args)) = self.program() else {
            // A variable may be set to a path for what follows.
            return !self.words.iter().any(|w| assigns(w));
        };
        match name {
            "sed" => !in_place(args),
            "awk" => !args.iter().any(|w| w.starts_with("-i")),
            "sort" => !args
                .iter()
                .any(|w| w.starts_with("-o") || w.starts_with("--o")),
            "find" => !args
                .iter()
                .any(|w| ["-exec", "-ok", "-delete"].iter().any(|o| w.starts_with(o))),
            "git" => !git(args).0.is_some_and(|c| GIT_WRITES.contains(&c)),
            "xargs" => {
                let runs = after_options(args, &["-I", "-J", "-L", "-n", "-P", "-R", "-s", "-E"]);
                // (One inside another counts as able to write.)
                runs.is_none_or(|at| {
                    let words = args[at..].to_vec();
                    let runs = Command {
                        words,
                        ..Default::default()
                    };
                    let again = runs.program().is_some_and(|(name, _)| name == "xargs");
                    !again && runs.only_reads()
                })
            }
            name => READERS.contains(&name),
        }
    }

    /// Whether what is piped into it is a program or a patch, or names files it writes.
    fn runs_its_input(&self) -> bool {
        let Some((name, args)) = self.program() else {
            return false;
        };
        match name {
            "xargs" => !self.reads,
            "patch" | "read" => true,
            "git" => matches!(git(args).0, Some("apply" | "am")),
            // `python3 -c …` and `python3 fix.py` read data.
            name => {
                let name = name.trim_end_matches(|c: char| c.is_ascii_digit() || c == '.');
                INTERPRETERS.contains(&name)
                    && !args
                        .iter()
                        .any(|w| !w.starts_with('-') || w.starts_with("-c") || w.starts_with("-e"))
            }
        }
    }

    /// Where its relative paths are: Git's `-C` counts.
    fn works_in(&self) -> Option<Rc<Path>> {
        let mut folder = self.folder.clone();
        if let Some(("git", args)) = self.program() {
            for to in git(args).1 {
                folder = moved(folder.as_deref(), to);
            }
        }
        folder
    }

    /// The folder its shell is in after it; `or`: it runs only if the one before failed.
    fn leaves(&self, or: bool) -> Option<Rc<Path>> {
        let Some((name @ ("cd" | "pushd" | "popd"), args)) = self.program() else {
            return self.folder.clone();
        };
        let to = args.iter().find(|w| !w.starts_with('-') || *w == "-")?;
        if or || name == "popd" {
            return None;
        }
        moved(self.folder.as_deref(), to)
    }
}

/// `to`, seen from `from`; `None` when it isn't written out.
fn moved(from: Option<&Path>, to: &str) -> Option<Rc<Path>> {
    if to.is_empty()
        || to.len() > LONGEST
        || to == "-"
        || to.starts_with('~')
        || to.contains(['$', '`', '*', '?'])
    {
        return None;
    }
    // (An absolute path, and `ROOT`'s, replaces it.)
    if to.starts_with(['/', ROOT]) {
        return Some(Path::new(to).into());
    }
    let folder = from?.join(to);
    (folder.as_os_str().len() <= LONGEST).then(|| folder.into())
}

/// `NAME=value`.
fn assigns(word: &str) -> bool {
    word.split_once('=').is_some_and(|(name, _)| {
        !name.is_empty()
            && !name.starts_with(|c: char| c.is_ascii_digit())
            && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
    })
}

/// `sed -i`, `-Ei`, `-i.bak`, `--in-place`.
fn in_place(args: &[String]) -> bool {
    args.iter().any(|w| {
        w.starts_with("--in-place")
            || w.strip_prefix('-').is_some_and(|letters| {
                // After `e`, `f` or `l`, the rest is that option's value.
                let flags = letters.split(['e', 'f', 'l']).next().unwrap_or_default();
                !letters.starts_with('-') && flags.contains('i')
            })
    })
}

/// Git's command and the folders its `-C`s name.
fn git(args: &[String]) -> (Option<&str>, Vec<&str>) {
    let mut folders = Vec::new();
    let mut words = args.iter().map(String::as_str);
    while let Some(word) = words.next() {
        match word {
            "-C" => folders.extend(words.next()),
            "-c" | "--git-dir" | "--work-tree" => drop(words.next()),
            word if word.starts_with('-') => {}
            word => return (Some(word), folders),
        }
    }
    (None, folders)
}

/// Where the first word stands that is neither an option nor the value of one of
/// `valued`.
fn after_options(args: &[String], valued: &[&str]) -> Option<usize> {
    let mut at = 0;
    while let Some(word) = args.get(at) {
        if !word.starts_with('-') {
            return Some(at);
        }
        at += 1 + usize::from(valued.contains(&word.as_str()));
    }
    None
}

/// A command being read.
struct Open {
    index: usize,
    start: usize,
    word: Vec<u8>,
    /// Where the redirection's target it is reading starts.
    target: Option<usize>,
    closes: Option<u8>,
    /// It stands inside double quotes.
    quoted: bool,
    /// It runs only if the one before failed.
    or: bool,
    /// Its shell's folder now.
    folder: Option<Rc<Path>>,
}

impl Open {
    fn end_word(&mut self, at: usize, done: &mut [Command]) {
        if self.word.is_empty() {
            return;
        }
        let word = String::from_utf8_lossy(&std::mem::take(&mut self.word)).into_owned();
        let command = &mut done[self.index];
        match self.target.take() {
            Some(from) => command.targets.push((from..at, word)),
            None => command.words.push(word),
        }
    }

    /// The command ends at `at`: its shell may be in another folder now.
    fn end(&mut self, at: usize, done: &mut [Command]) {
        self.end_word(at, done);
        self.target = None;
        done[self.index].ranges.push(self.start..at);
        self.folder = done[self.index].leaves(self.or);
    }

    /// The next one of the same shell.
    fn next(&mut self, at: usize, done: &mut Vec<Command>) {
        done.push(Command {
            folder: self.folder.clone(),
            within: done[self.index].within,
            ..Default::default()
        });
        self.index = done.len() - 1;
        self.start = at;
    }
}

/// The simple commands of `text`, those inside `$(…)`, backquotes and parentheses each
/// their own.
fn commands(text: &str, cwd: Option<&Path>) -> Vec<Command> {
    let bytes = text.as_bytes();
    let folder = cwd.map(Rc::from);
    let mut done = vec![Command {
        folder: folder.clone(),
        ..Default::default()
    }];
    let mut stack = vec![Open {
        index: 0,
        start: 0,
        word: Vec::new(),
        target: None,
        closes: None,
        quoted: false,
        or: false,
        folder,
    }];
    // Here-documents announced on this line: whose, and the word that ends each.
    let mut documents: Vec<(usize, String)> = Vec::new();
    let mut double = false;
    let mut at = 0;
    while at < bytes.len() {
        let Some(open) = stack.last_mut() else {
            break;
        };
        let byte = bytes[at];
        // `$(`, a backquote or `(`: a command inside this one.
        let inner = match byte {
            b'$' if bytes.get(at + 1) == Some(&b'(') => Some((2, b')')),
            b'`' if open.closes != Some(b'`') => Some((1, b'`')),
            b'(' if !double => Some((1, b')')),
            _ => None,
        };
        if let Some((length, closes)) = inner {
            open.word.push(b'$');
            // A target ends here: what follows is the inner command's to say.
            if let Some(from) = open.target.take() {
                let word = String::from_utf8_lossy(&open.word).into_owned();
                done[open.index].targets.push((from..at, word));
            }
            done[open.index].ranges.push(open.start..at);
            let within = (byte != b'(').then_some(open.index);
            let folder = open.folder.clone();
            done.push(Command {
                folder: folder.clone(),
                within,
                ..Default::default()
            });
            stack.push(Open {
                index: done.len() - 1,
                start: at + length,
                word: Vec::new(),
                target: None,
                closes: Some(closes),
                quoted: double,
                or: false,
                folder,
            });
            double = false;
            at += length;
            continue;
        }
        if double {
            match byte {
                b'"' => double = false,
                b'\\' => {
                    at += 1;
                    open.word.extend(bytes.get(at));
                }
                _ => open.word.push(byte),
            }
            at += 1;
            continue;
        }
        if open.closes == Some(byte) {
            open.end(at, &mut done);
            double = open.quoted;
            stack.pop();
            at += 1;
            if let Some(outer) = stack.last_mut() {
                outer.start = at;
            }
            continue;
        }
        let rest = &text.as_bytes()[at..];
        match byte {
            b'\'' => {
                // `$'…'` may hold an escaped quote.
                let escapes = at > 0 && bytes[at - 1] == b'$';
                let mut close = at + 1;
                while close < bytes.len() && bytes[close] != b'\'' {
                    close += 1 + usize::from(escapes && bytes[close] == b'\\');
                }
                let close = close.min(bytes.len());
                open.word.extend_from_slice(&bytes[at + 1..close]);
                at = close;
            }
            b'"' => double = true,
            b'\\' => {
                at += 1;
                open.word.extend(bytes.get(at).filter(|b| **b != b'\n'));
            }
            b'#' if open.word.is_empty() => {
                at += rest.iter().position(|b| *b == b'\n').unwrap_or(rest.len());
                continue;
            }
            b'<' if rest.starts_with(b"<<<") => {
                open.end_word(at, &mut done);
                at += 2;
            }
            b'<' if rest.starts_with(b"<<") => {
                open.end_word(at, &mut done);
                let after = text[at + 2..].trim_start_matches(['-', ' ']);
                let from = text.len() - after.len();
                let quote = after.chars().next().filter(|c| matches!(c, '\'' | '"'));
                let closed = quote.and_then(|q| after[1..].find(q)).map(|n| n + 2);
                let length = closed
                    .or_else(|| after.find(|c: char| c.is_whitespace() || ";|&)<>".contains(c)))
                    .unwrap_or(after.len());
                let word = after[..length].replace(['\'', '"', '\\'], "");
                documents.push((open.index, word));
                at = from + length;
                continue;
            }
            b'<' => open.end_word(at, &mut done),
            b'>' => {
                open.end_word(at, &mut done);
                open.target = Some(at + 1);
            }
            b'&' | b'|' if at > 0 && bytes[at - 1] == b'>' => {
                // `2>&1` and `>&-` name no file.
                if bytes
                    .get(at + 1)
                    .is_some_and(|b| b.is_ascii_digit() || *b == b'-')
                {
                    open.target = None;
                }
            }
            b';' | b'|' | b'&' | b'\n' => {
                open.end(at, &mut done);
                let doubled = bytes.get(at + 1) == Some(&byte);
                let ended = open.index;
                at += 1 + usize::from(doubled && byte != b'\n' && byte != b';');
                if byte == b'\n' {
                    for (owner, word) in documents.drain(..) {
                        let from = at;
                        while at < bytes.len() {
                            let end = text[at..].find('\n').map_or(bytes.len(), |n| at + n);
                            let line = &text[at..end];
                            at = (end + 1).min(bytes.len());
                            if line.trim_start_matches('\t') == word {
                                break;
                            }
                        }
                        done[owner].ranges.push(from..at);
                    }
                }
                open.next(at, &mut done);
                open.or = byte == b'|' && doubled;
                if byte == b'|' && !doubled {
                    done[ended].into = Some(open.index);
                }
                continue;
            }
            _ if byte.is_ascii_whitespace() => open.end_word(at, &mut done),
            _ => open.word.push(byte),
        }
        at += 1;
    }
    while let Some(mut open) = stack.pop() {
        let end = bytes.len().max(open.start);
        open.end(end, &mut done);
        // Never closed: the rest was the inner one's.
        if let Some(outer) = stack.last_mut() {
            outer.start = end;
        }
    }
    done
}
