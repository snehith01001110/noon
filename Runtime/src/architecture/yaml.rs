//! SM10.1: a bounded YAML tree for deployment declarations, built from the
//! `yaml-rust2` event parser. Only the first document is read. Every node keeps the
//! byte offset where it starts, so claims can cite the line that declares them.
//!
//! Limits: the caller caps input at [`MAX_INPUT`]; nesting deeper than
//! [`MAX_DEPTH`] (aliases included), more than [`MAX_NODES`] nodes, or more than
//! [`MAX_ALIAS_NODES`] nodes copied for anchors and aliases rejects the whole file,
//! so an alias bomb costs at most those bounds. Tags are kept as text and never resolved; nothing is
//! evaluated.

use yaml_rust2::parser::{Event, Parser};
use yaml_rust2::scanner::TScalarStyle;

pub const MAX_INPUT: usize = 1024 * 1024;
pub const MAX_DEPTH: usize = 64;
pub const MAX_NODES: usize = 200_000;
pub const MAX_ALIAS_NODES: usize = 50_000;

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
        key: Option<Node>,
        at: usize,
        anchor: usize,
        tag: Option<String>,
    },
}

/// Converts the parser's character index to a byte offset.
struct Offsets(Option<Vec<usize>>);

impl Offsets {
    fn new(source: &str) -> Offsets {
        if source.is_ascii() {
            Offsets(None)
        } else {
            Offsets(Some(
                source
                    .char_indices()
                    .map(|(i, _)| i)
                    .chain([source.len()])
                    .collect(),
            ))
        }
    }

    fn byte(&self, char_index: usize) -> usize {
        match &self.0 {
            None => char_index,
            Some(table) => table
                .get(char_index)
                .copied()
                .unwrap_or_else(|| *table.last().unwrap_or(&0)),
        }
    }
}

/// Parses the first document of `source` into a bounded tree.
pub fn parse(source: &[u8]) -> Result<Document, Failure> {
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
    let offsets = Offsets::new(text);
    let mut parser = Parser::new_from_str(text);
    let mut stack: Vec<Frame> = Vec::new();
    let mut anchors: std::collections::HashMap<usize, Node> = std::collections::HashMap::new();
    let mut nodes = 0usize;
    let mut copied = 0usize;
    let mut root: Option<Node> = None;
    let mut duplicate_keys = Vec::new();
    let mut started = false;
    loop {
        let (event, mark) = parser
            .next_token()
            .map_err(|e| fail(e.marker().line(), "the file is not valid YAML"))?;
        let at = shift + offsets.byte(mark.index());
        let line = mark.line();
        let tag_text = |tag: Option<yaml_rust2::parser::Tag>| tag.map(|t| t.suffix);
        let is_seq = matches!(&event, Event::SequenceStart(..));
        let completed: Option<(Node, usize)> = match event {
            Event::StreamStart | Event::Nothing => None,
            Event::StreamEnd => break,
            Event::DocumentStart => {
                if started {
                    return Ok(Document {
                        root,
                        more_documents: true,
                        duplicate_keys,
                    });
                }
                started = true;
                None
            }
            Event::DocumentEnd => {
                // Look past the end marker for another document.
                match parser.peek() {
                    Ok((Event::StreamEnd, _)) | Err(_) => break,
                    Ok(_) => {
                        return Ok(Document {
                            root,
                            more_documents: true,
                            duplicate_keys,
                        })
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
                nodes += target.size;
                if copied > MAX_ALIAS_NODES {
                    return Err(fail(line, "aliases expand to too many nodes"));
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
                Some((
                    Node {
                        value: Value::Scalar(value, plain),
                        at,
                        tag: tag_text(tag),
                        size: 1,
                        depth: 0,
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
                    Some((
                        Node {
                            value: Value::Seq(items),
                            at,
                            tag,
                            size,
                            depth,
                        },
                        anchor,
                    ))
                }
                _ => return Err(fail(line, "the file is not valid YAML")),
            },
            Event::MappingEnd => match stack.pop() {
                Some(Frame::Map {
                    entries,
                    key: None,
                    at,
                    anchor,
                    tag,
                }) => {
                    let size = 1 + entries.iter().map(|(k, v)| k.size + v.size).sum::<usize>();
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
            if copied > MAX_ALIAS_NODES {
                return Err(fail(line, "aliases expand to too many nodes"));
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
            Some(Frame::Map { entries, key, .. }) => match key.take() {
                None => *key = Some(node),
                Some(k) => {
                    let repeated = k.str().is_some()
                        && entries
                            .iter()
                            .any(|(e, _)| e.str().is_some() && e.str() == k.str());
                    if repeated {
                        duplicate_keys.push(k.at);
                    } else {
                        entries.push((k, node));
                    }
                }
            },
        }
    }
    Ok(Document {
        root,
        more_documents: false,
        duplicate_keys,
    })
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
            for source in sources {
                if let Value::Map(inherited) = source.value {
                    for (k, v) in inherited {
                        let present = entries
                            .iter()
                            .any(|(e, _)| e.str().is_some() && e.str() == k.str());
                        if !present {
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
}
