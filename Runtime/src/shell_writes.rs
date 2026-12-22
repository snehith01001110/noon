//! Files a shell command is about to write, for the notes an agent gets
//! before it edits a file another task changed (AF1: Claude edited through
//! Bash in 15 of 22 AC6 tasks, and those edits got no note).
//!
//! Only plain, literal forms are followed, as for reads (`shell_reads`): the
//! targets of output redirections (`>`, `>>`, `>|`, `&>`, `>& file`;
//! here-documents allowed), `tee`'s files, and the files of `sed -i` and `perl -i`. A word
//! Atlas can't know exactly (a variable, a glob) is never a file. This is a
//! heads-up before the command runs, so a command that may not reach the
//! write (after `||`, a failed `cd`) still counts. Relative paths resolve
//! against `cwd` until a `cd` to a place that isn't a literal absolute path.
//! A subshell or a substitution ends what is followed, not the command: the
//! plain commands before it still name their files (XP11's agent edited and
//! then ran its server in one command).
use crate::shell_reads::{parse_prefix, Word, COMMAND_LIMIT};
use std::path::{Path, PathBuf};

/// Files reported for one command.
pub const FILE_LIMIT: usize = 16;

/// The files `command`, run in `cwd`, writes, as written (absolute, or
/// joined to the known directory), at most `FILE_LIMIT`, each once, in
/// order. Nothing for a command the parser finds invalid before any
/// construct it doesn't follow (an unterminated quote, an empty command).
pub fn targets(command: &str, cwd: Option<&Path>) -> Vec<PathBuf> {
    if command.len() > COMMAND_LIMIT {
        return Vec::new();
    }
    let Some(commands) = parse_prefix(command) else {
        return Vec::new();
    };
    let mut here = cwd.map(Path::to_path_buf);
    let mut found: Vec<PathBuf> = Vec::new();
    for simple in &commands {
        let words: Vec<&Word> = simple
            .words
            .iter()
            .skip_while(|w| w.literal && is_assignment(&w.text))
            .collect();
        let name = words
            .first()
            .filter(|w| w.literal)
            .map(|w| w.text.rsplit('/').next().unwrap_or(&w.text).to_owned());
        let args = words.get(1..).unwrap_or(&[]);
        let mut files: Vec<&Word> = simple.outputs.iter().collect();
        match name.as_deref() {
            Some("cd" | "pushd" | "popd") => {
                here = args
                    .iter()
                    .find(|w| !w.text.starts_with('-'))
                    .filter(|w| w.literal && w.text.starts_with('/'))
                    .map(|w| PathBuf::from(&w.text));
            }
            Some("tee") => files.extend(args.iter().filter(|w| !w.text.starts_with('-'))),
            Some("sed") => files.extend(sed_files(args)),
            Some("perl") => files.extend(perl_files(args)),
            _ => {}
        }
        for word in files {
            if !word.literal || word.text.is_empty() || word.text == "/dev/null" {
                continue;
            }
            let path = Path::new(&word.text);
            let path = if path.is_absolute() {
                path.to_path_buf()
            } else if let Some(here) = &here {
                here.join(path)
            } else {
                continue;
            };
            if !found.contains(&path) {
                found.push(path);
            }
            if found.len() == FILE_LIMIT {
                return found;
            }
        }
    }
    found
}

/// MG6: where `command`, run in `cwd`, works: the first folder it changes to, else
/// `cwd`. `None` when that isn't written plainly (a variable, `popd`).
pub fn folder(command: &str, cwd: Option<&Path>) -> Option<PathBuf> {
    let here = cwd.map(Path::to_path_buf);
    let Some(commands) = (command.len() <= COMMAND_LIMIT)
        .then(|| parse_prefix(command))
        .flatten()
    else {
        return here;
    };
    for simple in &commands {
        let mut words = simple
            .words
            .iter()
            .skip_while(|w| w.literal && is_assignment(&w.text));
        let name = words.next().filter(|w| w.literal);
        if name.is_none_or(|w| !matches!(w.text.as_str(), "cd" | "pushd" | "popd")) {
            continue;
        }
        let to = words
            .find(|w| !w.text.starts_with('-'))
            .filter(|w| w.literal)?;
        let to = Path::new(&to.text);
        return if to.is_absolute() {
            Some(to.to_path_buf())
        } else {
            Some(here?.join(to))
        };
    }
    here
}

fn is_assignment(text: &str) -> bool {
    text.split_once('=').is_some_and(|(name, _)| {
        !name.is_empty()
            && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
            && !name.as_bytes()[0].is_ascii_digit()
    })
}

/// `sed -i`'s files: BSD's `-i ''`/`-i .bak` and `-i.bak`, GNU's `-i`,
/// `--in-place`; the first operand is the script unless `-e` or `-f` gave one.
fn sed_files<'a>(args: &[&'a Word]) -> Vec<&'a Word> {
    let mut in_place = false;
    let mut script_given = false;
    let mut operands = Vec::new();
    let mut i = 0;
    while i < args.len() {
        let word = args[i];
        i += 1;
        let text = word.text.as_str();
        if !word.literal || !text.starts_with('-') || text == "-" {
            operands.push(word);
            continue;
        }
        if text == "--" {
            operands.extend(&args[i..]);
            break;
        }
        if text.starts_with("--in-place") {
            in_place = true;
            continue;
        }
        if text == "--expression" || text == "--file" {
            script_given = true;
            i += 1;
            continue;
        }
        if text.starts_with("--expression=") || text.starts_with("--file=") {
            script_given = true;
            continue;
        }
        if text.starts_with("--") {
            continue;
        }
        for (at, letter) in text[1..].char_indices() {
            let last = at + 1 == text.len() - 1;
            match letter {
                'i' => {
                    in_place = true;
                    // `-i` alone: BSD's next word is its suffix when empty
                    // or a suffix (`''`, `.bak`); GNU's takes none.
                    if last
                        && args.get(i).is_some_and(|w| {
                            w.literal && (w.text.is_empty() || w.text.starts_with('.'))
                        })
                    {
                        i += 1;
                    }
                    break;
                }
                'e' | 'f' => {
                    script_given = true;
                    if last {
                        i += 1;
                    }
                    break;
                }
                'l' => {
                    if last {
                        i += 1;
                    }
                    break;
                }
                _ => {}
            }
        }
    }
    if !in_place {
        return Vec::new();
    }
    if !script_given && !operands.is_empty() {
        operands.remove(0);
    }
    operands
}

/// `perl -i`'s files (`-pi -e '…' f`, `-i.bak -pe '…' f`): every operand
/// after the options, the first being the script unless `-e`/`-E` gave one.
fn perl_files<'a>(args: &[&'a Word]) -> Vec<&'a Word> {
    let mut in_place = false;
    let mut script_given = false;
    let mut operands = Vec::new();
    let mut i = 0;
    let mut options = true;
    while i < args.len() {
        let word = args[i];
        i += 1;
        let text = word.text.as_str();
        if !options || !word.literal || !text.starts_with('-') || text == "-" {
            options = false;
            operands.push(word);
            continue;
        }
        if text == "--" {
            options = false;
            continue;
        }
        for (at, letter) in text[1..].char_indices() {
            let last = at + 1 == text.len() - 1;
            match letter {
                // The rest of the word is `-i`'s suffix.
                'i' => {
                    in_place = true;
                    break;
                }
                'e' | 'E' => {
                    script_given = true;
                    if last {
                        i += 1;
                    }
                    break;
                }
                'I' | 'M' | 'm' | 'x' | 'C' | 'd' | 'D' | '0' => break,
                _ => {}
            }
        }
    }
    if !in_place {
        return Vec::new();
    }
    if !script_given && !operands.is_empty() {
        operands.remove(0);
    }
    operands
}

#[cfg(test)]
mod tests {
    use super::targets;
    use std::path::{Path, PathBuf};

    fn t(command: &str) -> Vec<PathBuf> {
        targets(command, Some(Path::new("/w")))
    }
    fn p(paths: &[&str]) -> Vec<PathBuf> {
        paths.iter().map(PathBuf::from).collect()
    }

    #[test]
    fn redirections_and_here_documents_name_their_files() {
        assert_eq!(t("echo hi > a.txt"), p(&["/w/a.txt"]));
        assert_eq!(t("printf x >> logs/b.log 2>&1"), p(&["/w/logs/b.log"]));
        assert_eq!(
            t("cmd &> out.txt; cmd2 >| /abs/c"),
            p(&["/w/out.txt", "/abs/c"])
        );
        assert_eq!(
            t("cat > src/shared.py <<'EOF'\ndef f():\n    return \"x\" > 'y'\nEOF\n"),
            p(&["/w/src/shared.py"])
        );
        assert_eq!(
            t("cat <<-EOF > a.py\n\tbody ; | &\n\tEOF\necho done > b.txt"),
            p(&["/w/a.py", "/w/b.txt"])
        );
        assert_eq!(t("python3 - <<'PY'\nopen('x','w')\nPY"), p(&[]));
        // Inputs, descriptor copies and /dev/null aren't files written.
        assert_eq!(t("sort < in.txt 2>&1 >&2 > /dev/null"), p(&[]));
        assert_eq!(t("cat <<< 'text' > here.txt"), p(&["/w/here.txt"]));
        // `>& file` sends both streams to a file (AF1's review); `>&2` and
        // `>&-` don't name one.
        assert_eq!(t("make >& build.log"), p(&["/w/build.log"]));
        assert_eq!(t("make >&build.log 2>&1"), p(&["/w/build.log"]));
        assert_eq!(
            t("echo x >&2; echo y 1>&-; echo z >&2-; echo w >&\"2\" <&0"),
            p(&[])
        );
        // `2>& f`: bash refuses it, zsh writes f (named, as a write that may not happen).
        assert_eq!(t("cmd 2>& f.log"), p(&["/w/f.log"]));
        assert_eq!(t("echo x >& $LOG"), p(&[]));
    }

    #[test]
    fn in_place_editors_and_tee_name_their_files() {
        assert_eq!(t("sed -i '' 's/a/b/' shared.py"), p(&["/w/shared.py"]));
        assert_eq!(
            t("sed -i.bak -e 's/a/b/' x.py y.py"),
            p(&["/w/x.py", "/w/y.py"])
        );
        assert_eq!(t("sed -i -E 's/a/b/' z.py"), p(&["/w/z.py"]));
        assert_eq!(t("sed --in-place 's/a/b/' g.py"), p(&["/w/g.py"]));
        assert_eq!(t("sed -n 's/a/b/p' read.py"), p(&[]));
        assert_eq!(t("perl -pi -e 's/a/b/' p.pl"), p(&["/w/p.pl"]));
        assert_eq!(t("perl -i.orig -pe 's/a/b/' q.pl"), p(&["/w/q.pl"]));
        assert_eq!(t("perl -ne 'print' r.pl"), p(&[]));
        assert_eq!(
            t("echo x | tee -a one.txt two.txt"),
            p(&["/w/one.txt", "/w/two.txt"])
        );
        assert_eq!(t("LC_ALL=C sed -i '' 's/a/b/' env.py"), p(&["/w/env.py"]));
    }

    #[test]
    fn unknown_words_and_directories_name_nothing() {
        assert_eq!(t("echo x > $OUT"), p(&[]));
        assert_eq!(t("sed -i '' 's/a/b/' *.py"), p(&[]));
        assert_eq!(t("echo $(date) > d.txt"), p(&[]));
        assert_eq!(targets("echo x > rel.txt", None), p(&[]));
        assert_eq!(t("cd /other && echo x > a.txt"), p(&["/other/a.txt"]));
        assert_eq!(
            t("cd sub && echo x > a.txt; echo y > /abs.txt"),
            p(&["/abs.txt"])
        );
        // A command the shell refuses names nothing.
        assert_eq!(t("echo x > a.txt; echo 'open"), p(&[]));
        assert_eq!(t("echo x > a.txt; ; echo y > b.txt"), p(&[]));
    }

    #[test]
    fn a_subshell_or_substitution_keeps_the_writes_before_it() {
        // XP11: Claude Code edited two files and ran the server and the
        // client in one command.
        let edit = "cd /ws\nsed -i '' \"s#routes = { '/health': () => 'ok' };#x#\" api/server.js\n\
                    cat > web/index.js <<'EOF'\nmain();\nfunction main() { (x) }\nEOF\n";
        let written = p(&["/ws/api/server.js", "/ws/web/index.js"]);
        for run in [
            "(cd api && node server.js) &\nsleep 1\nnode web/index.js > out.txt",
            "node api/server.js & sleep 1; node web/index.js; kill $(lsof -ti:3000)",
            "echo \"$(date)\" > stamp.txt",
            "echo `date` > stamp.txt",
            "diff <(git -C api diff) /dev/null",
        ] {
            assert_eq!(t(&format!("{edit}{run}")), written, "{run}");
        }
        // The command the construct is in, and every one after it, name nothing.
        assert_eq!(t("echo x > a.txt $(date); echo y > b.txt"), p(&[]));
        assert_eq!(
            t("echo x > a.txt && (echo y > b.txt); echo z > c.txt"),
            p(&["/w/a.txt"])
        );
        // Reads still refuse such a command whole.
        assert!(crate::shell_reads::parse_with("cat a.txt; (cat b.txt)", true).is_none());
    }
}
