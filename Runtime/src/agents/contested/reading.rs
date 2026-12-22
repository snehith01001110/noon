//! MG6: the parts of a shell command that can only read, left out of the search for
//! contested files. December 21's replay: with them two of five agents got more than
//! twice as many notes, nearly all on `cat`, `grep` and `git show`, whose plain forms
//! get their note after the read anyway (`shell_reads`).
//!
//! A light scan, not the shell's: what it can't tell counts as able to write.

use std::ops::Range;

/// Programs that write no file they are given (an output redirection's target is
/// `shell_writes`'s). `sed`, `find` and `git` are looked at below.
const READERS: &[&str] = &[
    "[", "[[", "}", "awk", "basename", "cat", "cd", "cmp", "comm", "cut", "date", "diff",
    "dirname", "done", "du", "echo", "egrep", "esac", "exit", "export", "fgrep", "fi", "file",
    "grep", "head", "jq", "less", "ls", "md5", "more", "nl", "od", "open", "popd", "printf",
    "pushd", "pwd", "readlink", "realpath", "rg", "set", "shasum", "sleep", "sort", "stat", "tail",
    "test", "tr", "tree", "true", "type", "uniq", "unset", "wc", "which", "xxd",
];
/// Git's commands that change files in the working folder; the others don't.
const GIT_WRITES: &[&str] = &[
    "am",
    "apply",
    "checkout",
    "cherry-pick",
    "merge",
    "mv",
    "pull",
    "rebase",
    "reset",
    "restore",
    "revert",
    "rm",
    "stash",
    "switch",
];
/// Words before a command's name.
const BEFORE: &[&str] = &[
    "!", "do", "else", "elif", "if", "then", "time", "until", "while", "{",
];

/// `text` with every part that can only read made spaces, a here-document given to it
/// included.
pub fn without(text: &str) -> String {
    let mut out: Vec<u8> = text.as_bytes().to_vec();
    for (ranges, words) in commands(text) {
        if only_reads(&words) {
            for byte in ranges.into_iter().flatten() {
                if out[byte] != b'\n' {
                    out[byte] = b' ';
                }
            }
        }
    }
    // Whole characters were replaced: the ranges start and end at ASCII bytes.
    String::from_utf8(out).unwrap_or_else(|_| text.to_owned())
}

fn only_reads(words: &[String]) -> bool {
    let mut words = words
        .iter()
        .map(String::as_str)
        .skip_while(|w| BEFORE.contains(w));
    let Some(name) = words.next() else {
        return true;
    };
    let name = name.rsplit('/').next().unwrap_or(name);
    match name {
        "sed" => !words.any(|w| w.starts_with("-i") || w.starts_with("--in-place")),
        "find" => !words.any(|w| w.starts_with("-exec") || w.starts_with("-ok") || w == "-delete"),
        "git" => {
            let mut skip = false;
            let command = words.find(|w| {
                let value = std::mem::replace(&mut skip, matches!(*w, "-C" | "-c"));
                !value && !w.starts_with('-')
            });
            !command.is_some_and(|c| GIT_WRITES.contains(&c))
        }
        name => READERS.contains(&name),
    }
}

/// One simple command: where it stands (its here-documents after it), its words.
type Command = (Vec<Range<usize>>, Vec<String>);

/// The simple commands of `text`, those inside `$(…)`, backquotes and parentheses each
/// their own.
fn commands(text: &str) -> Vec<Command> {
    /// A command being read; `quoted`: it stands inside double quotes.
    struct Open {
        index: usize,
        start: usize,
        word: String,
        closes: Option<u8>,
        quoted: bool,
    }
    fn end_word(open: &mut Open, done: &mut [Command]) {
        if !open.word.is_empty() {
            done[open.index].1.push(std::mem::take(&mut open.word));
        }
    }
    let bytes = text.as_bytes();
    let mut done: Vec<Command> = vec![Default::default()];
    let mut stack = vec![Open {
        index: 0,
        start: 0,
        word: String::new(),
        closes: None,
        quoted: false,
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
            open.word.push('$');
            done[open.index].0.push(open.start..at);
            done.push(Default::default());
            let index = done.len() - 1;
            stack.push(Open {
                index,
                start: at + length,
                word: String::new(),
                closes: Some(closes),
                quoted: double,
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
                }
                _ => open.word.push(byte as char),
            }
            at += 1;
            continue;
        }
        if open.closes == Some(byte) {
            end_word(open, &mut done);
            done[open.index].0.push(open.start..at);
            double = open.quoted;
            stack.pop();
            at += 1;
            if let Some(outer) = stack.last_mut() {
                outer.start = at;
            }
            continue;
        }
        match byte {
            b'\'' => {
                let close = text[at + 1..]
                    .find('\'')
                    .map_or(bytes.len(), |n| at + 1 + n);
                open.word.push_str(&text[at + 1..close]);
                at = close;
            }
            b'"' => double = true,
            b'\\' => at += 1,
            b'#' if open.word.is_empty() => {
                at = text[at..].find('\n').map_or(bytes.len(), |n| at + n);
                continue;
            }
            b'<' if text[at..].starts_with("<<") && !text[at..].starts_with("<<<") => {
                end_word(open, &mut done);
                let rest = text[at + 2..].trim_start_matches(['-', ' ']);
                let from = text.len() - rest.len();
                let length = rest
                    .find(|c: char| c.is_whitespace() || ";|&)<>".contains(c))
                    .unwrap_or(rest.len());
                let word = rest[..length].replace(['\'', '"', '\\'], "");
                documents.push((open.index, word));
                at = from + length;
                continue;
            }
            b'&' if at > 0 && bytes[at - 1] == b'>' => {}
            b';' | b'|' | b'&' | b'\n' => {
                end_word(open, &mut done);
                done[open.index].0.push(open.start..at);
                at += 1;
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
                        done[owner].0.push(from..at);
                    }
                }
                done.push(Default::default());
                open.index = done.len() - 1;
                open.start = at;
                continue;
            }
            _ if byte.is_ascii_whitespace() => end_word(open, &mut done),
            _ => open.word.push(byte as char),
        }
        at += 1;
    }
    while let Some(mut open) = stack.pop() {
        end_word(&mut open, &mut done);
        let end = bytes.len().max(open.start);
        done[open.index].0.push(open.start..end);
    }
    done
}
