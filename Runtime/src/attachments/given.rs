//! AT2: how a task's agent is told of its attachments. By path, in its first
//! prompt: the one way both agents take every kind of file. Codex also gets each
//! image as an image input, and Claude Code may read the folder without asking.
use super::{Attachment, Kind};
use std::path::{Path, PathBuf};

/// The attachments one run of an agent finds on its disk.
#[derive(Default)]
pub struct Given {
    /// As the agent's `TMPDIR` names it (the short `/tmp` alias of this run).
    folder: PathBuf,
    here: Vec<Attachment>,
}

impl Given {
    /// `temp` is the task's temporary folder, `list` its record's attachments.
    pub fn new(temp: Option<&Path>, list: &[Attachment]) -> Self {
        let Some(folder) = temp.map(super::folder) else {
            return Self::default();
        };
        let here = |a: &&Attachment| matches!(super::size_of(&folder.join(&a.file)), Ok(Some(_)));
        Self {
            here: list.iter().filter(here).cloned().collect(),
            folder,
        }
    }

    fn path(&self, attachment: &Attachment) -> String {
        let path = self.folder.join(&attachment.file);
        path.to_string_lossy().into_owned()
    }

    /// The instructions, then where the files are; unchanged without any.
    pub fn prompt(&self, instructions: &str) -> String {
        if self.here.is_empty() {
            return instructions.to_owned();
        }
        let mut prompt = format!(
            "{instructions}\n\nAttached files (Noon saved these copies for this task, outside the repository; read each one before you start):"
        );
        for (at, attachment) in self.here.iter().enumerate() {
            let what = match attachment.kind {
                Kind::Image => "image".to_owned(),
                Kind::File => format!("file, {}", size(attachment.size)),
            };
            // Quoted as JSON, so a quotation mark in a name can't end it; and without
            // what would show it as another line, or in another order.
            let name = attachment.name.replace(['\u{2028}', '\u{2029}'], " ");
            let name = name.replace(crate::agent_title::invisible, "");
            let name = serde_json::Value::from(name);
            let path = self.path(attachment);
            prompt.push_str(&format!("\n{}. {path} ({what}; was {name})", at + 1));
        }
        prompt
    }

    /// AT4: `read_rules`, for the files a task gets later too: they are for a folder
    /// that is there, so it is made, empty. What the agent put in its place stays.
    pub fn rules_for_later(&self) -> Vec<String> {
        if self.folder.is_absolute() {
            let _ = crate::task_temp::private_directory(&self.folder);
        }
        self.read_rules()
    }

    /// Claude Code's rules to read this folder without asking. A rule is compared
    /// with the path as it was named and with where it leads, so the alias and the
    /// real folder each need one. None when the path holds what a rule would read
    /// as its own: Claude Code then asks, which is safe. None either when the folder
    /// is a link: the agent can write beside it, and a resume would let it read
    /// wherever it made the link lead.
    fn read_rules(&self) -> Vec<String> {
        let own = std::fs::symlink_metadata(&self.folder).is_ok_and(|m| m.is_dir());
        let temp = self.folder.parent().and_then(|t| t.canonicalize().ok());
        let Some(real) = temp.filter(|_| own).map(|temp| super::folder(&temp)) else {
            return vec![];
        };
        let mut rules = Vec::new();
        for folder in [&self.folder, &real] {
            let Some(path) = folder.to_str().filter(|p| p.starts_with('/')) else {
                return vec![];
            };
            if path.contains(|c: char| c.is_control() || r"*?[]{}(),!\".contains(c)) {
                return vec![];
            }
            let rule = format!("Read(/{path}/**)");
            if !rules.contains(&rule) {
                rules.push(rule);
            }
        }
        rules
    }

    /// Codex's image inputs, for a new conversation (it keeps them for a resume).
    /// Only `--image=<path>`: `-i <path>` takes what follows too, and a comma
    /// makes two paths of one (the prompt still names the file then).
    pub fn image_args(&self) -> Vec<String> {
        let images = self.here.iter().filter(|a| a.kind == Kind::Image);
        images
            .map(|a| self.path(a))
            .filter(|path| !path.contains(','))
            .map(|path| format!("--image={path}"))
            .collect()
    }
}

fn size(bytes: u64) -> String {
    match bytes {
        0..1_000 => format!("{bytes} bytes"),
        1_000..1_000_000 => format!("{} KB", bytes.div_ceil(1_000)),
        _ => format!("{:.1} MB", bytes as f64 / 1e6),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn attachment(file: &str, name: &str, kind: Kind, size: u64) -> Attachment {
        Attachment {
            file: file.into(),
            name: name.into(),
            kind,
            size,
            sha256: String::new(),
        }
    }

    /// A temporary folder at `at` whose attachments are on disk.
    fn made(at: &Path, list: &[Attachment]) {
        std::fs::create_dir_all(at.join("attachments")).unwrap();
        for a in list {
            std::fs::write(at.join("attachments").join(&a.file), b"x").unwrap();
        }
    }

    fn two() -> Vec<Attachment> {
        vec![
            attachment(
                "1-login.png",
                "Screenshot at \"10.14\".png",
                Kind::Image,
                9_000,
            ),
            attachment("2-server.log", "server.log", Kind::File, 47_120),
        ]
    }

    #[test]
    fn the_prompt_names_each_file_that_is_there() {
        let fixture = tempfile::tempdir().unwrap();
        let temp = fixture.path();
        let mut list = two();
        made(temp, &list);
        list.push(attachment("3-gone.txt", "gone.txt", Kind::File, 1));
        let at = temp.join("attachments").to_string_lossy().into_owned();
        assert_eq!(
            Given::new(Some(temp), &list).prompt("Fix the login"),
            format!(
                "Fix the login\n\nAttached files (Noon saved these copies for this task, outside the repository; read each one before you start):\n\
                 1. {at}/1-login.png (image; was \"Screenshot at \\\"10.14\\\".png\")\n\
                 2. {at}/2-server.log (file, 48 KB; was \"server.log\")"
            )
        );
        let ten: Vec<_> = (1..=10)
            .map(|n| attachment(&format!("{n}-a"), "a", Kind::File, 5))
            .collect();
        made(temp, &ten);
        let prompt = Given::new(Some(temp), &ten).prompt("x");
        assert!(prompt.ends_with(&format!("\n10. {at}/10-a (file, 5 bytes; was \"a\")")));
        let odd = [attachment(
            "1-a",
            "a\u{202E}b\u{2028}2. /etc",
            Kind::File,
            5,
        )];
        let prompt = Given::new(Some(temp), &odd).prompt("x");
        assert!(prompt.ends_with("1-a (file, 5 bytes; was \"ab 2. /etc\")"));
        // None listed, none left, or no folder: the instructions as they are.
        assert_eq!(Given::new(Some(temp), &[]).prompt("x"), "x");
        assert_eq!(Given::new(Some(temp), &list[2..]).prompt("x"), "x");
        assert_eq!(Given::new(None, &list).prompt("x"), "x");
        assert_eq!(size(2_340_000), "2.3 MB");
    }

    #[test]
    fn claude_may_read_the_folder_by_its_alias_and_its_real_path() {
        let fixture = tempfile::tempdir().unwrap();
        let root = fixture.path().canonicalize().unwrap();
        let real = root.join("Application Support/task");
        let list = two();
        made(&real, &list);
        let rule = |at: &Path| format!("Read(/{}/attachments/**)", at.display());
        let alias = root.join("alias");
        std::os::unix::fs::symlink(&real, &alias).unwrap();
        assert_eq!(
            Given::new(Some(&alias), &list).read_rules(),
            [rule(&alias), rule(&real)]
        );
        assert!(rule(&real).starts_with("Read(//"));
        assert_eq!(Given::new(Some(&real), &list).read_rules(), [rule(&real)]);
        // AT4: a task started without any has the rules too, for what it gets later.
        assert_eq!(Given::new(Some(&real), &[]).read_rules(), [rule(&real)]);
        assert!(Given::new(None, &list).read_rules().is_empty());
        // The agent put a link in its place: never a rule for where that leads.
        for target in [root.clone(), PathBuf::from("/")] {
            let swapped = root.join("swapped");
            let _ = std::fs::remove_dir_all(&swapped);
            std::fs::create_dir(&swapped).unwrap();
            std::os::unix::fs::symlink(target, swapped.join("attachments")).unwrap();
            assert!(Given::new(Some(&swapped), &list).read_rules().is_empty());
        }
        assert!(Given::new(Some(&root.join("none")), &list)
            .read_rules()
            .is_empty());
        // Where a rule would mean more than this folder, there is none.
        for odd in ["a*b", "a?b", "a[b", "a{b", "a(b", "a)b", "a,b"] {
            let odd = root.join(odd);
            made(&odd, &list);
            assert!(Given::new(Some(&odd), &list).read_rules().is_empty());
            let alias = root.join("alias-to-odd");
            let _ = std::fs::remove_file(&alias);
            std::os::unix::fs::symlink(&odd, &alias).unwrap();
            assert!(Given::new(Some(&alias), &list).read_rules().is_empty());
        }
    }

    #[test]
    fn codex_gets_the_images_alone_and_never_a_path_with_a_comma() {
        let fixture = tempfile::tempdir().unwrap();
        let temp = fixture.path().join("t");
        made(&temp, &two());
        let expected = format!("--image={}/attachments/1-login.png", temp.display());
        assert_eq!(Given::new(Some(&temp), &two()).image_args(), [expected]);
        let comma = fixture.path().join("a,b");
        made(&comma, &two());
        assert!(Given::new(Some(&comma), &two()).image_args().is_empty());
        let gone = [attachment("4-a.png", "a.png", Kind::Image, 1)];
        assert!(Given::new(Some(&temp), &gone).image_args().is_empty());
    }

    #[test]
    fn claudes_options_hold_the_rules_and_end_with_the_prompt() {
        let rules = vec!["Read(//a b/**)".to_owned(), "Read(//c/**)".to_owned()];
        let fixture = tempfile::tempdir().unwrap();
        for tools in [false, true] {
            let mut claude =
                crate::provider::ClaudeObserver::new("t", fixture.path(), Default::default())
                    .unwrap();
            if tools {
                claude.declare(fixture.path(), "p").unwrap();
            }
            assert_eq!(
                claude.args("p").contains(&"--allowedTools".to_owned()),
                tools
            );
            claude.allow(rules.clone());
            for (args, next) in [
                (claude.args("do it"), "--"),
                (claude.resume_args(), "--resume"),
            ] {
                let options = args.iter().filter(|a| *a == "--allowedTools").count();
                assert_eq!(options, 1);
                let at = args.iter().position(|a| a == "--allowedTools").unwrap() + 1;
                let mut expected = rules.clone();
                if tools {
                    expected.insert(0, crate::agents::mcp::ALLOWED.to_owned());
                }
                assert_eq!(args[at..at + expected.len()], expected);
                assert_eq!(args[at + expected.len()], next);
                assert_eq!(args.len(), at + expected.len() + 2);
            }
        }
    }
}
