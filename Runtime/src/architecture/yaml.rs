//! SM10.1: a bounded YAML tree for deployment declarations, built from the
//! `yaml-rust2` event parser. Only the first document is read. Every node keeps the
//! byte offset where it starts, so claims can cite the line that declares them.
//!
//! Limits: the caller caps input at [`MAX_INPUT`]; nesting deeper than
//! [`MAX_DEPTH`] (aliases included), more than [`MAX_NODES`] nodes, or copying more
//! than [`MAX_ALIAS_NODES`] nodes or [`MAX_ALIAS_BYTES`] bytes of text for anchors
//! and aliases rejects the whole file, so an alias bomb costs at most those
//! bounds. Work is linear in the input. Tags are kept as text and never resolved;
//! nothing is evaluated.

use yaml_rust2::parser::{Event, Parser};
use yaml_rust2::scanner::TScalarStyle;

pub const MAX_INPUT: usize = 1024 * 1024;
pub const MAX_DEPTH: usize = 64;
pub const MAX_NODES: usize = 200_000;
pub const MAX_ALIAS_NODES: usize = 50_000;
/// Scalar text copied for anchors and aliases.
pub const MAX_ALIAS_BYTES: usize = 4 * MAX_INPUT;

#[derive(Clone, Debug, PartialEq)]
pub enum Value {
    /// A scalar as written (after YAML unquoting) and whether it was plain.
    Scalar(String, bool),
    Seq(Vec<Node>),
    Map(Vec<(Node, Node)>),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Node {
    pub value: Value,
    /// Byte offset of the node's first character.
    pub at: usize,
    /// The tag suffix as written (`reset` for `!reset`), if any.
    pub tag: Option<String>,
    /// Nodes in this subtree, itself included.
    size: usize,
    /// Nesting below this node (0 for a scalar).
    depth: usize,
    /// Scalar text in this subtree, keys included.
    bytes: usize,
}

impl Node {
    /// A plain scalar's text, or a quoted scalar's text.
    pub fn str(&self) -> Option<&str> {
        match &self.value {
            Value::Scalar(s, _) => Some(s),
            _ => None,
        }
    }

    /// Plain `~`, `null`, or an empty plain scalar.
    pub fn is_null(&self) -> bool {
        matches!(&self.value, Value::Scalar(s, true) if matches!(s.as_str(), "" | "~" | "null" | "Null" | "NULL"))
    }

    pub fn seq(&self) -> Option<&[Node]> {
        match &self.value {
            Value::Seq(items) => Some(items),
            _ => None,
        }
    }

    pub fn map(&self) -> Option<&[(Node, Node)]> {
        match &self.value {
            Value::Map(entries) => Some(entries),
            _ => None,
        }
    }

    /// The entry of `key` in a mapping (the first, when a file repeats a key).
    pub fn entry(&self, key: &str) -> Option<&(Node, Node)> {
        self.map()?.iter().find(|(k, _)| k.str() == Some(key))
    }

    pub fn get(&self, key: &str) -> Option<&Node> {
        self.entry(key).map(|(_, v)| v)
    }
}

/// Why a file was not read, without echoing its content.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure {
    pub line: usize,
    pub reason: String,
}

pub struct Document {
    pub root: Option<Node>,
    /// The stream holds more than one document; only the first was read.
    pub more_documents: bool,
    /// Keys repeated within one mapping (the first is kept), by byte offset.
    pub duplicate_keys: Vec<usize>,
}

enum Frame {
    Seq {
        items: Vec<Node>,
        at: usize,
        anchor: usize,
        tag: Option<String>,
    },
    Map {
        entries: Vec<(Node, Node)>,
        /// Text keys seen so far, so a repeated key is found in constant time.
        keys: std::collections::HashSet<String>,
        key: Option<Node>,
        at: usize,
        anchor: usize,
        tag: Option<String>,
    },
}

/// Converts the parser's position to a byte offset. `yaml-rust2` counts lines
/// exactly (`\r\n`, `\r` and `\n` are breaks) and columns in characters, except
/// on block-scalar content lines, where it counts bytes; no node starts on such a
/// line. So the offset is the line's start plus the column's characters. The last
/// non-ASCII line's character table is kept: events arrive in order, so the work
/// stays linear.
struct Offsets<'t> {
    text: &'t str,
    starts: Vec<usize>,
    /// Whether each line is ASCII, so a lookup never rescans a long line.
    ascii: Vec<bool>,
    cached: Option<(usize, Vec<usize>)>,
}

impl<'t> Offsets<'t> {
    fn new(text: &'t str) -> Offsets<'t> {
        let bytes = text.as_bytes();
        let mut starts = vec![0];
        let mut ascii = vec![true];
        let mut i = 0;
        while i < bytes.len() {
            match bytes[i] {
                b'\r' if bytes.get(i + 1) == Some(&b'\n') => {
                    starts.push(i + 2);
                    ascii.push(true);
                    i += 2;
                    continue;
                }
                b'\r' | b'\n' => {
                    starts.push(i + 1);
                    ascii.push(true);
                }
                b if !b.is_ascii() => *ascii.last_mut().expect("one per line") = false,
                _ => {}
            }
            i += 1;
        }
        Offsets {
            text,
            starts,
            ascii,
            cached: None,
        }
    }

    /// The byte offset of 1-based `line`, 0-based character `column`.
    fn byte(&mut self, line: usize, column: usize) -> usize {
        let Some(&start) = self.starts.get(line.saturating_sub(1)) else {
            return self.text.len();
        };
        let end = self.starts.get(line).copied().unwrap_or(self.text.len());
        let content = &self.text[start..end];
        if self.ascii[line - 1] {
            return start + column.min(content.len());
        }
        if self.cached.as_ref().is_none_or(|(l, _)| *l != line) {
            self.cached = Some((line, content.char_indices().map(|(i, _)| i).collect()));
        }
        let table = &self.cached.as_ref().expect("set above").1;
        start + table.get(column).copied().unwrap_or(content.len())
    }
}

/// Parses the first document of `source` into a bounded tree.
pub fn parse(source: &[u8]) -> Result<Document, Failure> {
    stream(source, false).map(|(document, _)| document)
}

/// Every document of a stream (`---`-separated, as Kubernetes manifests are),
/// with empty documents left out. The node, alias and depth bounds apply to the
/// whole stream; anchors belong to their document.
pub fn parse_all(source: &[u8]) -> Result<Vec<Node>, Failure> {
    stream(source, true).map(|(_, all)| all)
}

fn stream(source: &[u8], all: bool) -> Result<(Document, Vec<Node>), Failure> {
    let fail = |line: usize, reason: &str| Failure {
        line,
        reason: reason.into(),
    };
    if source.len() > MAX_INPUT {
        return Err(fail(1, "the file is larger than 1 MiB"));
    }
    let text = std::str::from_utf8(source).map_err(|_| fail(1, "the file is not UTF-8"))?;
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    let shift = source.len() - text.len();
    let mut offsets = Offsets::new(text);
    let mut parser = Parser::new_from_str(text);
    let mut stack: Vec<Frame> = Vec::new();
    let mut anchors: std::collections::HashMap<usize, Node> = std::collections::HashMap::new();
    let mut nodes = 0usize;
    let mut copied = 0usize;
    let mut copied_bytes = 0usize;
    let mut root: Option<Node> = None;
    let mut duplicate_keys = Vec::new();
    let mut started = false;
    let mut documents: Vec<Node> = Vec::new();
    loop {
        let (event, mark) = parser
            .next_token()
            .map_err(|e| fail(e.marker().line(), "the file is not valid YAML"))?;
        let at = shift + offsets.byte(mark.line(), mark.col());
        let line = mark.line();
        let tag_text = |tag: Option<yaml_rust2::parser::Tag>| tag.map(|t| t.suffix);
        let is_seq = matches!(&event, Event::SequenceStart(..));
        let completed: Option<(Node, usize)> = match event {
            Event::StreamStart | Event::Nothing => None,
            Event::StreamEnd => break,
            Event::DocumentStart => {
                if started && all {
                    documents.extend(root.take().filter(|n| !n.is_null()));
                    anchors.clear();
                } else if started {
                    return Ok((
                        Document {
                            root,
                            more_documents: true,
                            duplicate_keys,
                        },
                        documents,
                    ));
                }
                started = true;
                None
            }
            Event::DocumentEnd if all => None,
            Event::DocumentEnd => {
                // Look past the end marker for another document.
                match parser.peek() {
                    Ok((Event::StreamEnd, _)) | Err(_) => break,
                    Ok(_) => {
                        return Ok((
                            Document {
                                root,
                                more_documents: true,
                                duplicate_keys,
                            },
                            documents,
                        ))
                    }
                }
            }
            Event::Alias(id) => {
                let Some(target) = anchors.get(&id) else {
                    return Err(fail(line, "an alias names an unknown anchor"));
                };
                if stack.len() + target.depth > MAX_DEPTH {
                    return Err(fail(line, "the file is nested too deeply"));
                }
                copied += target.size;
                copied_bytes += target.bytes;
                nodes += target.size;
                if copied > MAX_ALIAS_NODES {
                    return Err(fail(line, "aliases expand to too many nodes"));
                }
                if copied_bytes > MAX_ALIAS_BYTES {
                    return Err(fail(line, "aliases expand to too much text"));
                }
                if nodes > MAX_NODES {
                    return Err(fail(line, "the file has too many nodes"));
                }
                let mut node = target.clone();
                node.at = at;
                Some((node, 0))
            }
            Event::Scalar(value, style, anchor, tag) => {
                nodes += 1;
                if nodes > MAX_NODES {
                    return Err(fail(line, "the file has too many nodes"));
                }
                let plain = matches!(style, TScalarStyle::Plain);
                let bytes = value.len();
                Some((
                    Node {
                        value: Value::Scalar(value, plain),
                        at,
                        tag: tag_text(tag),
                        size: 1,
                        depth: 0,
                        bytes,
                    },
                    anchor,
                ))
            }
            Event::SequenceStart(anchor, tag) | Event::MappingStart(anchor, tag) => {
                nodes += 1;
                if nodes > MAX_NODES {
                    return Err(fail(line, "the file has too many nodes"));
                }
                if stack.len() >= MAX_DEPTH {
                    return Err(fail(line, "the file is nested too deeply"));
                }
                let tag = tag_text(tag);
                stack.push(if is_seq {
                    Frame::Seq {
                        items: Vec::new(),
                        at,
                        anchor,
                        tag,
                    }
                } else {
                    Frame::Map {
                        entries: Vec::new(),
                        keys: std::collections::HashSet::new(),
                        key: None,
                        at,
                        anchor,
                        tag,
                    }
                });
                None
            }
            Event::SequenceEnd => match stack.pop() {
                Some(Frame::Seq {
                    items,
                    at,
                    anchor,
                    tag,
                }) => {
                    let size = 1 + items.iter().map(|n| n.size).sum::<usize>();
                    let depth = 1 + items.iter().map(|n| n.depth).max().unwrap_or(0);
                    let bytes = items.iter().map(|n| n.bytes).sum::<usize>();
                    Some((
                        Node {
                            value: Value::Seq(items),
                            at,
                            tag,
                            size,
                            depth,
                            bytes,
                        },
                        anchor,
                    ))
                }
                _ => return Err(fail(line, "the file is not valid YAML")),
            },
            Event::MappingEnd => match stack.pop() {
                Some(Frame::Map {
                    entries,
                    keys: _,
                    key: None,
                    at,
                    anchor,
                    tag,
                }) => {
                    let size = 1 + entries.iter().map(|(k, v)| k.size + v.size).sum::<usize>();
                    let bytes = entries
                        .iter()
                        .map(|(k, v)| k.bytes + v.bytes)
                        .sum::<usize>();
                    let depth = 1 + entries
                        .iter()
                        .map(|(k, v)| k.depth.max(v.depth))
                        .max()
                        .unwrap_or(0);
                    Some((
                        Node {
                            value: Value::Map(entries),
                            at,
                            tag,
                            size,
                            depth,
                            bytes,
                        },
                        anchor,
                    ))
                }
                _ => return Err(fail(line, "the file is not valid YAML")),
            },
        };
        let Some((node, anchor)) = completed else {
            continue;
        };
        if anchor > 0 {
            // Keeping an anchor copies its subtree, so it is charged like an alias.
            copied += node.size;
            copied_bytes += node.bytes;
            if copied > MAX_ALIAS_NODES {
                return Err(fail(line, "aliases expand to too many nodes"));
            }
            if copied_bytes > MAX_ALIAS_BYTES {
                return Err(fail(line, "aliases expand to too much text"));
            }
            anchors.insert(anchor, node.clone());
        }
        match stack.last_mut() {
            None => {
                if root.is_none() {
                    root = Some(node);
                }
            }
            Some(Frame::Seq { items, .. }) => items.push(node),
            Some(Frame::Map {
                entries, keys, key, ..
            }) => match key.take() {
                None => *key = Some(node),
                Some(k) => {
                    let repeated = k.str().is_some_and(|text| !keys.insert(text.to_owned()));
                    if repeated {
                        duplicate_keys.push(k.at);
                    } else {
                        entries.push((k, node));
                    }
                }
            },
        }
    }
    if all {
        documents.extend(root.take().filter(|n| !n.is_null()));
    }
    Ok((
        Document {
            root,
            more_documents: false,
            duplicate_keys,
        },
        documents,
    ))
}

/// Applies YAML merge keys (`<<: *anchor` or `<<: [*a, *b]`) in every mapping:
/// entries already present win, then earlier sources win. Bounded by the tree.
pub fn merge_keys(node: &mut Node) {
    match &mut node.value {
        Value::Scalar(..) => {}
        Value::Seq(items) => items.iter_mut().for_each(merge_keys),
        Value::Map(entries) => {
            for (_, value) in entries.iter_mut() {
                merge_keys(value);
            }
            let Some(index) = entries
                .iter()
                .position(|(k, _)| matches!(&k.value, Value::Scalar(s, true) if s == "<<"))
            else {
                return;
            };
            let (_, sources) = entries.remove(index);
            let sources: Vec<Node> = match sources.value {
                Value::Map(_) => vec![sources],
                Value::Seq(items) => items.into_iter().filter(|n| n.map().is_some()).collect(),
                Value::Scalar(..) => Vec::new(),
            };
            let mut present: std::collections::HashSet<String> = entries
                .iter()
                .filter_map(|(k, _)| k.str().map(str::to_owned))
                .collect();
            for source in sources {
                if let Value::Map(inherited) = source.value {
                    for (k, v) in inherited {
                        if k.str().is_none_or(|text| present.insert(text.to_owned())) {
                            entries.push((k, v));
                        }
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_first_document_with_byte_offsets() {
        let source = "a: 1\nb:\n  - x\n  - \"é: y\"\nc: é\n---\nd: 2\n";
        let doc = parse(source.as_bytes()).unwrap();
        assert!(doc.more_documents);
        let root = doc.root.unwrap();
        assert_eq!(root.get("a").unwrap().str(), Some("1"));
        let b = root.get("b").unwrap().seq().unwrap();
        assert_eq!(b[1].str(), Some("é: y"));
        // Offsets are bytes, also after a multi-byte character.
        let c = root.entry("c").unwrap();
        assert_eq!(&source[c.0.at..c.0.at + 1], "c");
        assert_eq!(&source[c.1.at..c.1.at + 2], "é");
        assert!(root.get("d").is_none());
    }

    #[test]
    fn alias_bombs_and_deep_nesting_are_rejected() {
        let mut bomb = String::from("a: &a [x, x, x, x, x, x, x, x, x]\n");
        let mut previous = 'a';
        for name in ['b', 'c', 'd', 'e', 'f', 'g', 'h', 'i'] {
            bomb.push_str(&format!(
                "{name}: &{name} [*{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}]\n"
            ));
            previous = name;
        }
        let error = parse(bomb.as_bytes()).err().unwrap();
        assert!(error.reason.contains("aliases"), "{error:?}");
        let deep = format!("{}{}", "[".repeat(200), "]".repeat(200));
        assert!(parse(deep.as_bytes()).is_err());
        assert!(parse(&vec![b'a'; MAX_INPUT + 1]).is_err());
        assert!(parse(b"a: [1, 2\n").is_err());
        assert!(parse(b"a: *missing\n").is_err());
    }

    #[test]
    fn large_aliased_text_and_many_keys_stay_bounded() {
        // One large scalar aliased many times: the copies are charged by bytes.
        let mut source = format!("a: &a \"{}\"\nb: [", "x".repeat(600_000));
        source.push_str(&vec!["*a"; 20].join(", "));
        source.push_str("]\n");
        let error = parse(source.as_bytes()).err().unwrap();
        assert!(error.reason.contains("too much text"), "{error:?}");
        // Well under the byte cap is fine.
        assert!(parse(b"a: &a \"small\"\nb: [*a, *a, *a]\n").is_ok());
        // A mapping with 80,000 keys (half repeated) parses in linear time.
        let mut many = String::from("{");
        for i in 0..80_000 {
            many.push_str(&format!("k{}: 1, ", i % 40_000));
        }
        many.push_str("}\n");
        let started = std::time::Instant::now();
        let doc = parse(many.as_bytes()).unwrap();
        assert_eq!(doc.duplicate_keys.len(), 40_000);
        assert_eq!(doc.root.unwrap().map().unwrap().len(), 40_000);
        assert!(
            started.elapsed() < std::time::Duration::from_secs(10),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn offsets_survive_non_ascii_block_scalars_and_line_breaks() {
        let source = "x-doc: |\n  éééé déjà vu\n  ünïcödé\nservices:\r\n  db:\r    image: é\n";
        let root = parse(source.as_bytes()).unwrap().root.unwrap();
        assert!(root.get("services").is_some(), "{root:?}");
        let (key, services) = root.entry("services").unwrap();
        assert_eq!(&source[key.at..key.at + 8], "services");
        let (db, value) = services.map().unwrap()[0].clone();
        assert_eq!(&source[db.at..db.at + 2], "db");
        let image = value.entry("image").unwrap();
        assert_eq!(&source[image.0.at..image.0.at + 5], "image");
        assert_eq!(&source[image.1.at..image.1.at + 2], "é");
    }

    #[test]
    fn merge_keys_and_duplicates() {
        let source =
            "base: &base\n  image: x\n  ports: [1]\nsvc:\n  <<: *base\n  image: y\n  image: z\n";
        let doc = parse(source.as_bytes()).unwrap();
        assert_eq!(doc.duplicate_keys.len(), 1);
        let mut root = doc.root.unwrap();
        merge_keys(&mut root);
        let svc = root.get("svc").unwrap();
        assert_eq!(svc.get("image").unwrap().str(), Some("y"));
        assert_eq!(svc.get("ports").unwrap().seq().unwrap().len(), 1);
        assert!(svc.get("<<").is_none());
    }

    #[test]
    fn tags_are_kept_and_nulls_recognized() {
        let doc = parse(b"a: !reset []\nb:\nc: ~\nd: 'null'\n").unwrap();
        let root = doc.root.unwrap();
        assert_eq!(root.get("a").unwrap().tag.as_deref(), Some("reset"));
        assert!(root.get("b").unwrap().is_null());
        assert!(root.get("c").unwrap().is_null());
        assert!(!root.get("d").unwrap().is_null());
    }

    #[test]
    fn every_document_of_a_stream_is_read() {
        let source = b"a: 1\n---\nb: &x 2\nc: *x\n---\n---\nd: [1]\n";
        let all = parse_all(source).unwrap();
        assert_eq!(all.len(), 3);
        assert_eq!(all[1].get("c").and_then(Node::str), Some("2"));
        let key = &all[2].map().unwrap()[0].0;
        assert_eq!(key.at, source.windows(2).position(|w| w == b"d:").unwrap());
        // Anchors belong to their document.
        assert!(parse_all(b"a: &x 1\n---\nb: *x\n").is_err());
        // The first-document reader is unchanged.
        assert!(parse(source).unwrap().more_documents);
    }
}
