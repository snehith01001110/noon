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
                        !trace
                            .lines()
                            .any(|l| l.starts_with('+') && l.split_whitespace().any(|w| w == *file))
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
