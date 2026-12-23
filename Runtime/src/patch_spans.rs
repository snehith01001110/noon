//! PL8: syntax spans for a file's patch, as byte offsets into the patch itself, so
//! Changes colours a diff like code without knowing the language. The hunks' old
//! side (context and removed lines) and new side (context and added lines) are each
//! highlighted as text of their own, and every span is mapped back onto the lines it
//! came from: removed lines take the old side's spans, added and context lines the
//! new side's. Hunks are fragments of a file, so a construct opened outside them (a
//! comment begun above a hunk) can colour wrongly; nothing else changes.

use crate::highlight::{self, Class, Highlights, Language};

/// One patch line's content (after its `+`, `-` or space) on one side.
struct Segment {
    /// Where it starts in that side's text.
    side: usize,
    /// Where it starts in the patch.
    patch: usize,
    len: usize,
}

#[derive(Default)]
struct Side {
    text: Vec<u8>,
    segments: Vec<Segment>,
}

impl Side {
    fn push(&mut self, patch_at: usize, content: &[u8], mapped: bool) {
        if mapped {
            self.segments.push(Segment {
                side: self.text.len(),
                patch: patch_at,
                len: content.len(),
            });
        }
        self.text.extend_from_slice(content);
    }
}

/// The spans of `patch` (one file's, as `session.diff` returns it) for the
/// language of `path`; None when the language isn't one Noon colours.
pub fn spans(path: &[u8], patch: &str) -> Option<Highlights> {
    let language = Language::of_path(path)?;
    Some(spans_with(patch, |text| {
        highlight::highlight(language, text).unwrap_or_else(|_| Highlights::incomplete())
    }))
}

/// `language`, `highlights` and `highlights_truncated` on a `session.diff`
/// reply whose path names a language Noon colours (none for a binary file).
pub fn add(reply: &mut serde_json::Value) {
    let (Some(path), Some(patch)) = (reply["path"].as_str(), reply["patch"].as_str()) else {
        return;
    };
    if reply["binary"] == true {
        return;
    }
    let Some(found) = spans(path.as_bytes(), patch) else {
        return;
    };
    let language = Language::of_path(path.as_bytes()).map(Language::name);
    reply["language"] = serde_json::json!(language);
    reply["highlights"] = serde_json::json!(found.spans_base64());
    reply["highlights_truncated"] = serde_json::json!(found.truncated);
}

fn spans_with(patch: &str, highlight: impl Fn(&[u8]) -> Highlights) -> Highlights {
    let bytes = patch.as_bytes();
    let (mut old, mut new) = (Side::default(), Side::default());
    let mut in_hunk = false;
    let mut at = 0;
    let mut first = true;
    while at < bytes.len() {
        let end = bytes[at..]
            .iter()
            .position(|b| *b == b'\n')
            .map_or(bytes.len(), |i| at + i + 1);
        let line = &bytes[at..end];
        if first && line.starts_with(b"New file: ") {
            // The runtime's patch of an untracked file: `+` lines, no hunk header.
            in_hunk = true;
        } else if line.starts_with(b"@@") {
            in_hunk = true;
        } else if in_hunk {
            match line.first() {
                Some(b'+') => new.push(at + 1, &line[1..], true),
                Some(b'-') => old.push(at + 1, &line[1..], true),
                Some(b' ') => {
                    old.push(at + 1, &line[1..], false);
                    new.push(at + 1, &line[1..], true);
                }
                Some(b'\\') => {}
                _ => in_hunk = false,
            }
        }
        first = false;
        at = end;
    }
    let mut out = Highlights::default();
    for side in [&old, &new] {
        if side.segments.is_empty() {
            continue;
        }
        let found = highlight(&side.text);
        out.truncated |= found.truncated;
        map(&found.spans, &side.segments, &mut out.spans);
    }
    out.spans.sort_by_key(|span| span.0);
    out
}

/// Each span's parts that fall on mapped segments, moved to patch offsets.
fn map(
    spans: &[(usize, usize, Class)],
    segments: &[Segment],
    out: &mut Vec<(usize, usize, Class)>,
) {
    let mut first = 0;
    for &(start, end, class) in spans {
        // Segments are in side order; skip those wholly before this span.
        while first < segments.len() && segments[first].side + segments[first].len <= start {
            first += 1;
        }
        for segment in &segments[first..] {
            if segment.side >= end {
                break;
            }
            let from = start.max(segment.side);
            let to = end.min(segment.side + segment.len);
            if from < to {
                out.push((
                    segment.patch + (from - segment.side),
                    segment.patch + (to - segment.side),
                    class,
                ));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Text at a span's patch offsets.
    fn texts(patch: &str, found: &Highlights) -> Vec<(String, Class)> {
        found
            .spans
            .iter()
            .map(|(s, e, c)| (patch[*s..*e].to_owned(), *c))
            .collect()
    }

    #[test]
    fn each_line_takes_its_sides_colours_at_its_place_in_the_patch() {
        let patch = "diff --git a/x.rs b/x.rs\nindex 1..2 100644\n--- a/x.rs\n+++ b/x.rs\n@@ -1,3 +1,3 @@\n fn keep() {}\n-let old = 1;\n+let new = \"two\";\n // done\n\\ No newline at end of file\n";
        let found = spans(b"src/x.rs", patch).unwrap();
        let got = texts(patch, &found);
        assert!(got.contains(&("fn".into(), Class::Keyword)), "{got:?}");
        assert!(got.contains(&("\"two\"".into(), Class::String)), "{got:?}");
        assert!(
            got.iter().any(|(t, c)| t == "1" && *c == Class::Constant),
            "{got:?}"
        );
        assert!(
            got.iter()
                .any(|(t, c)| t.starts_with("// done") && *c == Class::Comment),
            "{got:?}"
        );
        // Nothing lands on headers, prefixes or the no-newline marker; spans are
        // sorted and disjoint.
        let body = patch.find("@@ -1").unwrap();
        let line_starts: Vec<usize> = std::iter::once(0)
            .chain(patch.match_indices('\n').map(|(i, _)| i + 1))
            .collect();
        for (s, e, _) in &found.spans {
            assert!(*s > body, "a span on a header");
            assert!(!line_starts.contains(s), "a span on a line's prefix");
            assert!(!patch[*s..*e].contains("No newline"));
        }
        assert!(found.spans.windows(2).all(|w| w[0].1 <= w[1].0));
    }

    #[test]
    fn untracked_files_unknown_languages_and_a_span_across_lines() {
        let patch = "New file: a.py\n+x = 1\n+y = 'z'\n";
        let got = texts(patch, &spans(b"a.py", patch).unwrap());
        assert!(got.contains(&("'z'".into(), Class::String)), "{got:?}");
        assert!(spans(b"README.txt", patch).is_none());
        assert!(spans(b"README.md", patch).is_some());
        // A span crossing lines splits at each line's place in the patch.
        let patch = "@@ -1,2 +1,2 @@\n+ab\n+cd\n";
        let found = spans_with(patch, |text| {
            assert_eq!(text, b"ab\ncd\n");
            Highlights {
                spans: vec![(1, 4, Class::String)],
                truncated: false,
            }
        });
        assert_eq!(
            texts(patch, &found),
            [("b\n".into(), Class::String), ("c".into(), Class::String)]
        );
        // A truncated side says so.
        let found = spans_with(patch, |_| Highlights::incomplete());
        assert!(found.truncated && found.spans.is_empty());
    }

    /// For the screen renders' fixture (scripts/render_screens.sh): prints the spans
    /// of the patch at $PATCH_SPANS_FILE for the path $PATCH_SPANS_PATH, base64.
    #[test]
    #[ignore]
    fn print_spans_for_a_fixture() {
        let file = std::env::var("PATCH_SPANS_FILE").expect("PATCH_SPANS_FILE");
        let path = std::env::var("PATCH_SPANS_PATH").expect("PATCH_SPANS_PATH");
        let patch = std::fs::read_to_string(file).unwrap();
        let found = spans(path.as_bytes(), &patch).expect("a language Noon colours");
        println!("SPANS:{}", found.spans_base64());
    }
}
