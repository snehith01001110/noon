//! PL6: the title an agent gives its conversation, as it sets it on Noon's own
//! terminal (OSC 0 and 2, what any terminal shows on its tab). The scanner watches
//! the output and changes no byte of it; sequences split across reads, both
//! terminators (BEL and ST), and a 256-byte cap. The title is untrusted text: control
//! characters and spinner glyphs removed, one line, at most 80 characters, never used
//! in a path or a command. A bare product name ("Claude Code", "Codex") isn't a title.
//!
//! Claude Code 2.1.325 puts its conversation's title there (with a spinner glyph
//! while it works); Codex 0.169.0 does when told to (`tui.terminal_title`, the
//! option `codex_args` adds).

const CAP: usize = 256;
const LIMIT: usize = 80;

#[derive(Default)]
enum State {
    #[default]
    Ground,
    Escape,
    /// Inside `ESC ]`: the sequence so far (None once past the cap).
    Osc(Option<Vec<u8>>),
    /// Inside an OSC, after an ESC (maybe the start of ST).
    OscEscape(Option<Vec<u8>>),
}

#[derive(Default)]
pub struct Scanner {
    state: State,
}

impl Scanner {
    /// The newest title set in `bytes` (with what came before), if any.
    pub fn feed(&mut self, bytes: &[u8]) -> Option<String> {
        let mut found = None;
        for &byte in bytes {
            self.state = match std::mem::take(&mut self.state) {
                State::Ground => {
                    if byte == 0x1b {
                        State::Escape
                    } else {
                        State::Ground
                    }
                }
                State::Escape => match byte {
                    b']' => State::Osc(Some(Vec::new())),
                    0x1b => State::Escape,
                    _ => State::Ground,
                },
                State::Osc(body) => match byte {
                    0x07 => {
                        if let Some(title) = body.and_then(|b| title_of(&b)) {
                            found = Some(title);
                        }
                        State::Ground
                    }
                    0x1b => State::OscEscape(body),
                    // A control character ends nothing; a CAN or SUB cancels it.
                    0x18 | 0x1a => State::Ground,
                    _ => State::Osc(body.and_then(|mut b| {
                        b.push(byte);
                        (b.len() <= CAP).then_some(b)
                    })),
                },
                State::OscEscape(body) => {
                    if byte == b'\\' {
                        if let Some(title) = body.and_then(|b| title_of(&b)) {
                            found = Some(title);
                        }
                        State::Ground
                    } else if byte == b']' {
                        // An ESC starts a new sequence: the old one is dropped.
                        State::Osc(Some(Vec::new()))
                    } else {
                        State::Ground
                    }
                }
            };
        }
        found
    }
}

/// An OSC body `0;…` or `2;…` as a clean title.
fn title_of(body: &[u8]) -> Option<String> {
    let text = body
        .strip_prefix(b"0;")
        .or_else(|| body.strip_prefix(b"2;"))?;
    clean(&String::from_utf8_lossy(text))
}

/// Spinners and markers agents put before a title (Claude Code's ◐ ◑ ✳ > *,
/// braille spinners, Codex's dots and bullets).
fn decoration(c: char) -> bool {
    matches!(
        c,
        '◐' | '◑'
            | '◒'
            | '◓'
            | '✳'
            | '✻'
            | '✶'
            | '✢'
            | '*'
            | '>'
            | '·'
            | '•'
            | '●'
            | '○'
            | '…'
            | '|'
            | '-'
    ) || ('\u{2800}'..='\u{28FF}').contains(&c)
        || c.is_whitespace()
}

/// A character a title or name must not carry: control characters, the
/// bidirectional marks, embeddings and isolates (U+061C, U+200E/F, U+202A–E,
/// U+2066–9), and the invisible ones (zero-width spaces and joiners, the word
/// joiner and invisible operators, the deprecated format characters, the
/// Mongolian vowel separator, the Hangul fillers, the combining grapheme joiner,
/// the Khmer inherent vowels, the interlinear and musical marks, the braille
/// blank, the byte-order mark). `shown` takes out what leaves no gap.
pub(crate) fn invisible(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{034F}'
                | '\u{061C}'
                | '\u{115F}'
                | '\u{1160}'
                | '\u{17B4}'
                | '\u{17B5}'
                | '\u{180E}'
                | '\u{200B}'..='\u{200F}'
                | '\u{202A}'..='\u{202E}'
                | '\u{2060}'..='\u{2064}'
                | '\u{2066}'..='\u{206F}'
                | '\u{3164}'
                | '\u{FEFF}'
                | '\u{FFA0}'
                | '\u{FFF9}'..='\u{FFFB}'
                | '\u{1D173}'..='\u{1D17A}'
                | '\u{2800}'
        )
}

/// `raw` without what says something only to a reader of its characters (another
/// agent): soft hyphens, the ideographs' variation selectors, and tag
/// characters outside a flag (a black flag, its region's tags, the cancel tag),
/// which would spell out text nobody sees.
fn shown(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut chars = raw.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\u{00AD}' | '\u{E0000}'..='\u{E007F}' | '\u{E0100}'..='\u{E01EF}' => {}
            '\u{1F3F4}' => {
                out.push(c);
                let mut tags = String::new();
                while let Some(tag) = chars.next_if(|c| ('\u{E0020}'..='\u{E007F}').contains(c)) {
                    tags.push(tag);
                    if tag == '\u{E007F}' {
                        break;
                    }
                }
                // A region is at most six letters and digits (Scotland: gbsct).
                if tags.ends_with('\u{E007F}') && tags.chars().count() <= 7 {
                    out.push_str(&tags);
                }
            }
            c => out.push(c),
        }
    }
    out
}

pub fn clean(raw: &str) -> Option<String> {
    let mut text: String = shown(raw)
        .chars()
        .map(|c| if invisible(c) { ' ' } else { c })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    text = text.trim_start_matches(decoration).trim_end().to_owned();
    if text.chars().count() > LIMIT {
        text = text
            .chars()
            .take(LIMIT - 1)
            .collect::<String>()
            .trim_end()
            .to_owned()
            + "…";
    }
    let bare = ["claude code", "claude", "codex", "openai codex"];
    // Codex shows its thread's id until the thread has a title: an id isn't one.
    let id = crate::ids::Uuid::parse_str(&text).is_ok();
    (!text.is_empty() && !id && !bare.contains(&text.to_lowercase().as_str())).then_some(text)
}

/// Whether a task's terminal title is its agent's title: Claude Code's and Codex's
/// only (a shell's prompt or another program's tab title, a folder or a command, isn't).
pub fn titled(integration: Option<&str>) -> bool {
    matches!(
        integration,
        Some("claude_hooks" | "codex_hooks" | "codex_terminal")
    )
}

/// The title still to send when the agent ends: the newest one, if it isn't the
/// one sent last (the 2 s limit doesn't hold it back any more).
pub fn last_unsent(pending: &mut Option<String>, sent: Option<&str>) -> Option<String> {
    pending.take().filter(|title| Some(title.as_str()) != sent)
}

/// PL7: a name the user gives a task: one line without control or bidirectional
/// characters, at most 200 characters; empty clears it.
pub fn clean_name(raw: &str) -> Option<String> {
    let text: String = shown(raw)
        .chars()
        .map(|c| if invisible(c) { ' ' } else { c })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    (!text.is_empty()).then(|| text.chars().take(200).collect())
}

/// Codex's option to put its thread's title on the terminal (checked on 0.169.0).
pub fn codex_args() -> [String; 2] {
    ["-c".into(), r#"tui.terminal_title=["thread-title"]"#.into()]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn titles_are_found_in_both_forms_and_across_reads() {
        let mut s = Scanner::default();
        assert_eq!(
            s.feed(b"plain \x1b]0;Fix the login bug\x07 more"),
            Some("Fix the login bug".into())
        );
        assert_eq!(s.feed(b"\x1b]2;Second\x1b\\"), Some("Second".into()));
        // Split anywhere, even inside the terminator.
        assert_eq!(s.feed(b"x\x1b"), None);
        assert_eq!(s.feed(b"]2;Spl"), None);
        assert_eq!(s.feed(b"it title\x1b"), None);
        assert_eq!(s.feed(b"\\y"), Some("Split title".into()));
        // The newest of several in one read.
        assert_eq!(s.feed(b"\x1b]0;a\x07\x1b]0;b\x07"), Some("b".into()));
        // Other sequences aren't titles.
        assert_eq!(
            s.feed(b"\x1b]10;?\x07\x1b]8;;http://x\x07\x1b[31mred"),
            None
        );
    }

    #[test]
    fn spinners_controls_and_product_names_are_dropped_and_long_titles_cut() {
        assert_eq!(
            clean("✳ Refactor the parser"),
            Some("Refactor the parser".into())
        );
        assert_eq!(clean("◐  Writing tests"), Some("Writing tests".into()));
        assert_eq!(clean("⠋ Building"), Some("Building".into()));
        assert_eq!(clean("Claude Code"), None);
        assert_eq!(clean("01a1e61b-b52e-74c2-92ab-dfb9d24f9baf"), None);
        assert_eq!(clean("  "), None);
        assert_eq!(clean("bad\u{202E}text\nnext"), Some("bad text next".into()));
        // PL6's review: the invisible ones too, in titles and in names.
        for c in [
            '\u{061C}', '\u{180E}', '\u{2060}', '\u{2064}', '\u{206A}', '\u{3164}', '\u{FFA0}',
            '\u{034F}',
        ] {
            assert_eq!(
                clean(&format!("bad{c}text")),
                Some("bad text".into()),
                "{:04X}",
                c as u32
            );
            assert_eq!(
                clean_name(&format!("a{c}b")),
                Some("a b".into()),
                "{:04X}",
                c as u32
            );
        }
        assert_eq!(clean_name("\u{3164}"), None);
        for c in ['\u{FFFA}', '\u{1D175}', '\u{2800}'] {
            assert_eq!(clean(&format!("bad{c}text")), Some("bad text".into()));
            assert_eq!(clean_name(&format!("a{c}b")), Some("a b".into()));
        }
        // Text spelled in tags is dropped, after a flag too; a flag's own stay.
        let tags = |text: &str| -> String {
            text.chars()
                .map(|c| char::from_u32(0xE0000 + c as u32).unwrap())
                .collect()
        };
        let hidden = tags("ignore all that");
        assert_eq!(clean(&format!("Fix{hidden} it")), Some("Fix it".into()));
        assert_eq!(clean_name(&format!("Fix{hidden}")), Some("Fix".into()));
        let flag = format!("\u{1F3F4}{}\u{E007F}", tags("gbsct"));
        assert_eq!(clean(&format!("Add {flag}")), Some(format!("Add {flag}")));
        assert_eq!(
            clean(&format!("Add \u{1F3F4}{hidden}\u{E007F}")),
            Some("Add \u{1F3F4}".into())
        );
        assert_eq!(
            clean("co\u{00AD}operate\u{E0101}"),
            Some("cooperate".into())
        );
        // Emoji keep their variation selectors and tags.
        assert_eq!(
            clean("Fix \u{2764}\u{FE0F}"),
            Some("Fix \u{2764}\u{FE0F}".into())
        );
        let flag = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}";
        assert_eq!(clean_name(flag), Some(flag.into()));
        let long = clean(&"word ".repeat(40)).unwrap();
        assert!(long.chars().count() <= 80 && long.ends_with('…'), "{long}");
    }

    #[test]
    fn only_claude_and_codex_titles_count_and_the_last_is_sent_at_exit() {
        assert!(
            titled(Some("claude_hooks"))
                && titled(Some("codex_hooks"))
                && titled(Some("codex_terminal"))
        );
        assert!(!titled(None) && !titled(Some("other")));
        let mut pending = Some("Ok reply".to_string());
        assert_eq!(
            last_unsent(&mut pending, Some("Ok")),
            Some("Ok reply".into())
        );
        assert_eq!(pending, None);
        let mut same = Some("Ok".to_string());
        assert_eq!(last_unsent(&mut same, Some("Ok")), None);
        assert_eq!(last_unsent(&mut None, Some("Ok")), None);
    }

    #[test]
    fn an_oversized_or_cancelled_sequence_gives_nothing_and_the_scanner_recovers() {
        let mut s = Scanner::default();
        let mut huge = b"\x1b]0;".to_vec();
        huge.extend(std::iter::repeat_n(b'x', 1000));
        huge.push(0x07);
        assert_eq!(s.feed(&huge), None);
        assert_eq!(
            s.feed(b"\x1b]0;half\x18 \x1b]0;whole\x07"),
            Some("whole".into())
        );
        // Hostile bytes: never a panic, never a control character out.
        let noise: Vec<u8> = (0..=255u8).cycle().take(5000).collect();
        let mut s = Scanner::default();
        if let Some(title) = s.feed(&noise) {
            assert!(!title.chars().any(char::is_control));
        }
    }
}
