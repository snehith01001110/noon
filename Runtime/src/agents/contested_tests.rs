//! MG6: the files a command names, and the note before it runs.
use super::contested::{names, TEXT_LIMIT};
use super::hooks::{self, Context, Moment};
use super::merges_tests::said;
use super::tests::{noted, put, told_answer};
use crate::codegraph::store::OverlayStatus::Modified;
use std::path::{Path, PathBuf};

const NOW: i64 = 1_000_000_000;

/// A workspace whose folder holds a space, as macOS's does, and one beside it.
fn workspace(dir: &Path) -> PathBuf {
    let root = dir.join("Application Support/w1");
    std::fs::create_dir_all(root.join("Core/Sources")).unwrap();
    std::fs::create_dir_all(dir.join("Application Support/w2/src")).unwrap();
    root
}

fn found(command: &str, cwd: &Path, root: &Path) -> Vec<String> {
    names(command, Some(cwd), root)
}

#[test]
fn a_path_is_found_whole_in_any_language() {
    let dir = tempfile::tempdir().unwrap();
    let root = workspace(dir.path());
    let w = root.to_str().unwrap();
    let has = |command: &str| found(command, &root, &root).contains(&"src/a.ts".to_owned());
    for command in [
        "python3 -c \"import re; open('src/a.ts','w').write('x')\"",
        "python3 - <<'EOF'\nfor p in ['src/a.ts', 'src/b.ts']:\n    pass\nEOF",
        "ruby -i -pe 'gsub(/a/, \"b\")' ./src/a.ts",
        "node -e 'require(\"fs\").writeFileSync(`src/a.ts`, \"\")'",
        "tool 'see src/a.ts.' | tail",
        "x=$(git rev-parse HEAD); perl fix.pl src/a.ts",
        "tool --file=src/a.ts;true",
        "cp /tmp/new {src/a.ts,/tmp/old}",
        "git apply <<'EOF'\n--- a/src/a.ts\n+++ b/src/a.ts\nEOF",
        "F=src/a.ts; vim $F",
        "vim Core/../src/a.ts:12",
        "for f in src/a.ts; do sed -i '' s/a/b/ $f; done",
        "git checkout main -- src/a.ts",
        "git -C . -c x=y stash push src/a.ts",
        "find src/a.ts -exec rm {} +",
        "cat <<EOF | python3 -\nopen('src/b.ts')\nEOF\npython3 fix.py src/a.ts",
        "echo \"$(python3 fix.py src/a.ts)\"",
        "(cd . && ruby fix.rb src/a.ts)",
        // A reader's output redirected there, wherever it stands.
        "V=$(git rev-parse HEAD)\ncat > src/a.ts <<'EOF'\nx\nEOF",
        "cd Core && cat >../src/a.ts <<'EOF'\nx\nEOF",
        "git show main:x >| 'src/a.ts'",
        "V=$(date); sed -Ei 's/a/b/' src/a.ts",
        "sort -o src/a.ts src/a.ts",
        "export F=src/a.ts; python3 fix.py",
        // A here-string isn't a here-document.
        "grep -q foo <<< \"$OUT\"\npython3 - <<'EOF'\nopen('src/a.ts','w')\nEOF",
        "while read f; do echo $f; done <<< \"$LIST\"\npython3 fix.py src/a.ts",
        "echo $'don\\'t'; python3 fix.py src/a.ts",
        "cat <<\"END MARK\"\nx\nEND MARK\npython3 fix.py src/a.ts",
        // What a reader prints is run, or names what is written.
        "cat <<'EOF' | python3 -\nopen('src/a.ts','w')\nEOF",
        "echo src/a.ts | sort | xargs -n 1 sed -i '' s/a/b/",
        "grep -l foo src/a.ts | xargs sed -i '' s/a/b/",
        "git diff src/a.ts | git apply -R",
        "ls src/a.ts | while read f; do rm $f; done",
        "sed -i '' s/a/b/ $(grep -l foo src/a.ts)",
        "cat > /tmp/edit.py <<'EOF'\nopen('src/a.ts','w')\nEOF\npython3 /tmp/edit.py",
    ] {
        assert!(has(command), "{command}");
    }
    for command in [
        "vim other/src/a.ts",
        "vim src/a.ts.bak src/a.tsx",
        "vim $DIR/src/a.ts ~/src/a.ts",
        "vim ../src/a.ts",
        "vim /tmp/src/a.ts",
        "python3 -c \"open('src/' + 'a.ts')\"",
        "vim src",
        // Only reading: its note comes after the read, as before.
        "cat src/a.ts | grep -n 'x|y;z' | head -5",
        "cd \"$(git rev-parse --show-toplevel)\"; sed -n 1,5p src/a.ts",
        "git diff main...HEAD -- src/a.ts | head",
        "git show main:src/a.ts > /tmp/x",
        "git add src/a.ts && git commit -qm 'Fix the parser in src/a.ts.'",
        "cat > notes.md <<'EOF'\nsee src/a.ts; don't\nEOF\nls",
        "cat src/a.ts | python3 -c 'import sys; print(sys.stdin.read())'",
        "LC_ALL=C sort src/a.ts | xargs -n 1 grep foo",
        "N=$(grep -c foo src/a.ts); echo $N 2>&1",
        "for i in 1 2 3; do grep foo src/a.ts 2>&1 | head; done",
        "timeout 1 make; cat src/a.ts 2>&1",
        "if [ -f src/a.ts ]; then echo src/a.ts; fi # src/a.ts",
    ] {
        assert!(!has(command), "{command}");
    }
    // Its own folder written out, plainly quoted or with its space escaped.
    assert!(has(&format!("vim '{w}/src/a.ts'")));
    assert!(has(&format!("vim {}/src/a.ts", w.replace(' ', "\\ "))));
    assert!(!has(&format!("vim '{}/src/a.ts'", w.replace("w1", "w2"))));
    // Quoted paths with spaces and brackets.
    let odd = found("vim 'app/(site)/[id]/my page.tsx' \"it's\"", &root, &root);
    assert!(
        odd.contains(&"app/(site)/[id]/my page.tsx".to_owned()),
        "{odd:?}"
    );
    // Ordinary words aren't files; a root file with a capital is.
    assert_eq!(found("make test -f Makefile", &root, &root), ["Makefile"]);
}

#[test]
fn a_relative_path_is_taken_against_the_folder_the_command_works_in() {
    let dir = tempfile::tempdir().unwrap();
    let root = workspace(dir.path());
    let w = root.to_str().unwrap();
    let core = root.join("Core");
    let one = |command: &str, cwd: &Path| found(command, cwd, &root);
    let core_file = "Core/Sources/P.swift".to_owned();
    assert!(one("vim Sources/P.swift", &core).contains(&core_file));
    assert!(one("cd Core && vim Sources/P.swift", &root).contains(&core_file));
    assert!(one(&format!("cd '{w}/Core'; vim Sources/P.swift"), &root).contains(&core_file));
    // Another checkout, or a folder that can't be known: relative paths aren't this
    // workspace's, its own folder written out still is.
    let other = w.replace("w1", "w2");
    for to in [
        format!("'{other}'"),
        "$SCRATCH/next".to_owned(),
        "nowhere".to_owned(),
    ] {
        let named = one(&format!("cd {to} && vim src/a.ts '{w}/src/b.ts'"), &root);
        assert_eq!(named, ["src/b.ts"], "{to}");
    }
    // The folder of the part that names it, not the command's first or last.
    let long = "# filler\n".repeat(3_000);
    for command in [
        "S=$(mktemp -d); cd \"$S\" && python3 fix.py src/a.ts".to_owned(),
        format!("(cd '{other}' && python3 fix.py src/a.ts)"),
        format!("cd '{other}' && python3 - <<'EOF'\n{long}open('src/a.ts')\nEOF"),
        format!("git -C '{other}' checkout main -- src/a.ts"),
        "cd nowhere || cd elsewhere; vim src/a.ts".to_owned(),
        "cd Core; popd; vim src/a.ts".to_owned(),
        "cd; vim src/a.ts".to_owned(),
    ] {
        let named = one(&command, &root);
        assert!(!named.contains(&"src/a.ts".to_owned()), "{command}");
    }
    for command in [
        "(cd Core && python3 fix.py Sources/P.swift)".to_owned(),
        "(cd nowhere && ls); vim Core/Sources/P.swift".to_owned(),
        format!("cd '{other}' && make; cd '{w}/Core' && vim Sources/P.swift"),
        format!("cd {}/Core; vim Sources/P.swift", w.replace(' ', "\\ ")),
        "git -C Core checkout main -- Sources/P.swift".to_owned(),
        "cd Core && cat > Sources/P.swift <<'EOF'\nx\nEOF".to_owned(),
        "cd Core || exit 1; vim Sources/P.swift".to_owned(),
        format!("cat > Core/Sources/P.swift <<'EOF'\n{long}EOF"),
    ] {
        assert!(one(&command, &root).contains(&core_file), "{command}");
    }
    assert!(one(&"x".repeat(TEXT_LIMIT + 1), &root).is_empty());
}

fn before(context: &Context, command: &str, now: i64) -> String {
    let names = names(command, Some(&context.data), &context.data);
    let moment = Moment::Command {
        writes: vec![],
        names,
    };
    said(
        told_answer(
            "PreToolUse",
            moment,
            context,
            std::time::Instant::now(),
            now,
        )
        .unwrap(),
    )
}

#[test]
fn a_command_naming_contested_files_gets_two_notes_once() {
    let dir = tempfile::tempdir().unwrap();
    let (_db, mut store, context) = noted(dir.path());
    let rows: Vec<String> = (0..12).map(|n| format!("src/f{n:02}.ts")).collect();
    for row in &rows {
        put(&mut store, &[("b", row, Modified, &[])]);
    }
    // `me` changed src/mine.ts itself: no one else did.
    put(&mut store, &[("me", "src/mine.ts", Modified, &[])]);
    assert_eq!(
        before(&context, "python3 fix.py src/mine.ts src/none.ts", NOW),
        ""
    );
    let first = before(&context, "python3 -c \"open('src/a.ts','w')\"", NOW);
    assert!(
        first.starts_with("Noon: your command names src/a.ts, which “Task a” (Codex) modified "),
        "{first}"
    );
    assert_eq!(
        before(&context, "python3 -c \"open('src/a.ts','w')\"", NOW + 1),
        ""
    );
    // Many at once: two a command, the ones not told of yet first.
    let all = format!("tool {}", rows.join(" "));
    let mut told = String::new();
    for n in 0..6 {
        let notes = before(&context, &all, NOW + 10 + n);
        assert_eq!(notes.matches("your command names").count(), 2, "{notes}");
        told.push_str(&notes);
    }
    assert!(rows.iter().all(|row| told.contains(row)), "{told}");
    assert_eq!(before(&context, &all, NOW + 20), "");
    // A file it is known to write is said as an edit, not again as a name.
    let moment = Moment::Command {
        writes: vec!["src/a.ts".into()],
        names: vec!["src/a.ts".into()],
    };
    let later = NOW + 2 * hooks::REPEAT_MS;
    let edit = said(
        told_answer(
            "PreToolUse",
            moment,
            &context,
            std::time::Instant::now(),
            later,
        )
        .unwrap(),
    );
    assert!(
        edit.starts_with("Noon: “Task a” (Codex) modified src/a.ts "),
        "{edit}"
    );
    assert_eq!(edit.matches("Noon:").count(), 1, "{edit}");
}

#[test]
fn a_command_note_keeps_its_bound() {
    use super::text::{self, Touch};
    let touch = |n: &str| Touch {
        task: super::facts::TaskRef {
            session: n.into(),
            name: format!("“{}”", n.repeat(60)),
            provider: "Claude Code".into(),
        },
        verb: "modified".into(),
        at: 0,
    };
    let path = format!("{}P.swift", "Sources/".repeat(30));
    for touches in [vec![touch("a")], vec![touch("a"), touch("b")]] {
        let note = text::note(
            &path,
            true,
            &touches,
            true,
            true,
            0,
            Some("some changes aren't indexed yet"),
        );
        let note = note.unwrap();
        assert!(note.chars().count() <= text::NOTE_CHARS, "{note}");
        assert!(note.contains("P.swift, which "), "{note}");
    }
}

/// MG6's costs: the text's search by length, and the whole hook with 500 contested
/// paths. Run in release: `cargo test --release mg6_cost -- --ignored --nocapture`.
#[test]
#[ignore]
fn mg6_cost() {
    let dir = tempfile::tempdir().unwrap();
    let (_db, mut store, context) = noted(dir.path());
    let rows: Vec<String> = (0..500)
        .map(|n| format!("src/deep/folder/file{n:04}.ts"))
        .collect();
    for row in &rows {
        put(&mut store, &[("b", row, Modified, &[])]);
    }
    let line =
        "for p in ['Core/Sources/x.swift', \"src/deep/other.ts\"]: s = s.replace('a b', \"c\")\n";
    for kib in [1, 16, 64, 256] {
        let command = line.repeat(kib * 1024 / line.len()) + &rows[7];
        // Every word differs in the worst case.
        let words: String = (0..kib * 1024 / 12)
            .map(|n| format!("src/f{n:06} "))
            .collect();
        for (kind, command) in [("script", &command), ("all paths", &words)] {
            let mut took: Vec<_> = (0..200)
                .map(|n| {
                    let started = std::time::Instant::now();
                    let names = names(command, Some(&context.data), &context.data);
                    let moment = Moment::Command {
                        writes: vec![],
                        names,
                    };
                    let _ = told_answer("PreToolUse", moment, &context, started, NOW + n);
                    started.elapsed()
                })
                .collect();
            took.sort();
            eprintln!(
                "MG6 {kib} KiB {kind}: p50 {:?} p95 {:?}",
                took[100], took[190]
            );
        }
    }
}

/// The replay's half in Rust (`NOON_MG6_IN`: one `{"command","cwd","workspace"}` a
/// line; `NOON_MG6_OUT`: each one's names).
#[test]
#[ignore]
fn mg6_replay() {
    let input = std::fs::read_to_string(std::env::var("NOON_MG6_IN").unwrap()).unwrap();
    let mut out = String::new();
    for line in input.lines() {
        let v: serde_json::Value = serde_json::from_str(line).unwrap();
        let text = |k: &str| v[k].as_str().unwrap().to_owned();
        let cwd = PathBuf::from(text("cwd"));
        let named = names(&text("command"), Some(&cwd), Path::new(&text("workspace")));
        out.push_str(&(serde_json::to_string(&named).unwrap() + "\n"));
    }
    std::fs::write(std::env::var("NOON_MG6_OUT").unwrap(), out).unwrap();
}

/// Hostile text of the greatest length: nothing grows with its square or its depth.
#[test]
fn a_hostile_command_is_searched_in_time() {
    let dir = tempfile::tempdir().unwrap();
    let root = workspace(dir.path());
    let settings = "A=1 ".repeat(TEXT_LIMIT / 8);
    let deep = format!("cd {}\n", "d/".repeat(400));
    for (before, unit) in [
        ("", "|"),
        ("", "cat a.b|"),
        ("", "xargs "),
        ("", "$("),
        ("", "("),
        ("", "`"),
        ("", "<<E "),
        ("", "<<'"),
        ("", "cd a;"),
        ("", "cd /;(cd .);"),
        ("sed ", "$(ls a.b) "),
        ("cd ", "a.b/"),
        (deep.as_str(), "ls;"),
        ("", "cat >a.b;"),
        ("", "cat >$("),
        ("", "cat >("),
        ("", "cat &>$(a "),
        ("", "xargs { "),
        ("", "A=1 ./xargs if "),
        (settings.as_str(), "$(ls a.b) "),
        ("", "\""),
        ("", "'a.b "),
        ("x ", "./a.b "),
    ] {
        let command = before.to_owned() + &unit.repeat((TEXT_LIMIT - before.len()) / unit.len());
        let started = std::time::Instant::now();
        found(&command, &root, &root);
        // An unoptimised build on a busy machine; a square would take minutes.
        let took = started.elapsed();
        eprintln!("{unit:?}: {took:?}");
        assert!(took.as_secs() < 5, "{unit:?}: {took:?}");
    }
}

#[test]
fn no_command_breaks_the_search() {
    let dir = tempfile::tempdir().unwrap();
    let root = workspace(dir.path());
    let parts = [
        "src/a.ts", "é", "'", "\"", "`", "$(", "(", ")", "\\", "<<", "<<'E'", "E", "\n", ";", "|",
        "&&", ">", "#", " ", "python3", "cat", "$", "<<<", "\t", "`x`", "\u{1}", "{", "}",
        "sed -i", "cd ", "git -C ", "xargs ", "$'", "&>", ">|", "=", "||",
    ];
    // A fixed pseudo-random walk: the same commands every run.
    let mut state = 0x2545_f491_4f6c_dd1d_u64;
    for _ in 0..20_000 {
        let mut command = String::new();
        for _ in 0..12 {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            command.push_str(parts[(state >> 32) as usize % parts.len()]);
        }
        found(&command, &root, &root);
    }
}
