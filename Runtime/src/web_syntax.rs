//! Literal web syntax observations. No embedded code or configuration is executed.
use crate::js_index::{Import, Location, Parsed};
use serde_json::Value;
use std::{collections::BTreeMap, time::Instant};
use tree_sitter::Node;

fn children(n: Node<'_>) -> Vec<Node<'_>> {
    let mut c = n.walk();
    n.named_children(&mut c).collect()
}
fn text<'a>(n: Node<'_>, source: &'a [u8]) -> &'a str {
    n.utf8_text(source).unwrap_or("")
}
/// The pinned CSS grammar rejects ordinary unquoted ../ URLs. Validate their
/// lexical form and mask only token contents to an equal-length identifier for
/// parsing. Extraction always reads the original bytes and original locations.
pub fn css_parser_source(source: &[u8]) -> Vec<u8> {
    let mut out = source.to_vec();
    let mut i = 0;
    while i < source.len() {
        if source[i..].starts_with(b"/*") {
            i += 2;
            while i + 1 < source.len() && !source[i..].starts_with(b"*/") {
                i += 1;
            }
            i = (i + 2).min(source.len());
        } else if matches!(source[i], b'\'' | b'"') {
            let quote = source[i];
            i += 1;
            while i < source.len() {
                let b = source[i];
                i += 1;
                if b == b'\\' {
                    i = (i + 1).min(source.len());
                } else if b == quote {
                    break;
                }
            }
        } else if source
            .get(i..i + 4)
            .is_some_and(|s| s.eq_ignore_ascii_case(b"url("))
            && (i == 0
                || !matches!(source[i-1], b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'_' | b'-' | b'\\'))
        {
            i += 4;
            while source.get(i).is_some_and(u8::is_ascii_whitespace) {
                i += 1;
            }
            let start = i;
            if source.get(i).is_some_and(|b| matches!(b, b'\'' | b'"')) {
                continue;
            }
            let mut valid = true;
            while i < source.len() && source[i] != b')' {
                if source[i] == b'\\' {
                    i += 1;
                    if i >= source.len() || matches!(source[i], b'\r' | b'\n' | 0) {
                        valid = false;
                        break;
                    }
                } else if source[i].is_ascii_whitespace() {
                    let end = i;
                    while source.get(i).is_some_and(u8::is_ascii_whitespace) {
                        i += 1;
                    }
                    if source.get(i) != Some(&b')') {
                        valid = false;
                    }
                    if valid && end > start {
                        out[start..end].fill(b'x');
                    }
                    break;
                } else if matches!(source[i], b'(' | b'\'' | b'"' | 0..=0x1f | 0x7f) {
                    valid = false;
                    break;
                }
                i += 1;
            }
            if valid && source.get(i) == Some(&b')') && i > start {
                let end = source[start..i]
                    .iter()
                    .rposition(|b| !b.is_ascii_whitespace())
                    .map(|p| start + p + 1)
                    .unwrap_or(start);
                out[start..end].fill(b'x');
            }
        } else {
            i += 1;
        }
    }
    out
}
fn record(p: &mut Parsed, n: Node<'_>, value: Option<String>, kind: &str, starts: &[usize]) {
    let Some(specifier) = value.filter(|s| !s.is_empty() && s.len() <= 4096) else {
        p.diagnostic("web_literal_unsupported");
        return;
    };
    if p.imports.len() >= 50_000 {
        p.diagnostic("dependency_record_budget");
        return;
    }
    let offset = n.start_byte();
    let line = starts.partition_point(|s| *s <= offset);
    p.imports.push(Import {
        specifier,
        location: Location {
            line,
            column: offset - starts[line - 1] + 1,
        },
        offset,
        kind: kind.into(),
    });
}
pub fn html(root: Node<'_>, source: &[u8], p: &mut Parsed, deadline: Instant) {
    let starts = crate::js_index::line_starts(source);
    let mut stack = vec![root];
    let mut tags = vec![];
    let mut count = 0;
    let mut base = false;
    while let Some(n) = stack.pop() {
        count += 1;
        if count > 200_000 || Instant::now() >= deadline {
            p.imports.clear();
            p.cacheable = false;
            p.diagnostic("javascript_time_budget");
            return;
        }
        if matches!(n.kind(), "start_tag" | "self_closing_tag") {
            tags.push(n)
        }
        if n.kind() == "raw_text" && !text(n, source).trim().is_empty() {
            p.diagnostic("html_inline_unsupported")
        }
        stack.extend(children(n));
    }
    tags.sort_by_key(Node::start_byte);
    for tag in &tags {
        let cs = children(*tag);
        let name = cs
            .iter()
            .find(|n| n.kind() == "tag_name")
            .map(|n| text(*n, source).to_ascii_lowercase())
            .unwrap_or_default();
        if name == "base" {
            base = true
        }
    }
    if base {
        p.diagnostic("html_base_unsupported");
        return;
    }
    for tag in tags {
        if Instant::now() >= deadline {
            p.cacheable = false;
            p.diagnostic("javascript_time_budget");
            p.imports.clear();
            return;
        }
        let cs = children(tag);
        let name = cs
            .iter()
            .find(|n| n.kind() == "tag_name")
            .map(|n| text(*n, source).to_ascii_lowercase())
            .unwrap_or_default();
        let mut attrs = BTreeMap::new();
        let mut duplicate = false;
        for attr in cs.iter().filter(|n| n.kind() == "attribute") {
            let ac = children(*attr);
            let Some(key) = ac.iter().find(|n| n.kind() == "attribute_name") else {
                continue;
            };
            let value = ac
                .iter()
                .find(|n| matches!(n.kind(), "attribute_value" | "quoted_attribute_value"))
                .copied();
            if attrs
                .insert(text(*key, source).to_ascii_lowercase(), value)
                .is_some()
            {
                duplicate = true
            }
        }
        if duplicate {
            p.diagnostic("html_duplicate_attributes");
            continue;
        }
        if name == "script" && attrs.contains_key("src") {
            if !attrs.contains_key("type") && attrs.contains_key("language") {
                p.diagnostic("html_script_type_unsupported");
                continue;
            }
            let script_type = match attrs.get("type").and_then(|n| *n) {
                Some(n) => match html_value(n, source) {
                    Some(value) => value,
                    None => {
                        p.diagnostic("html_script_type_unsupported");
                        continue;
                    }
                },
                None => String::new(),
            };
            if !matches!(
                script_type.to_ascii_lowercase().as_str(),
                "" | "module"
                    | "text/javascript"
                    | "application/javascript"
                    | "text/ecmascript"
                    | "application/ecmascript"
            ) {
                p.diagnostic("html_script_type_unsupported");
                continue;
            }
        }
        let key_kind = match name.as_str() {
            "script" => Some(("src", "html_script")),
            "link"
                if attrs
                    .get("rel")
                    .and_then(|n| *n)
                    .and_then(|n| html_value(n, source))
                    .is_some_and(|s| {
                        s.split_ascii_whitespace()
                            .any(|t| t.eq_ignore_ascii_case("stylesheet"))
                    }) =>
            {
                Some(("href", "html_stylesheet"))
            }
            "img" | "audio" | "video" | "source" => Some(("src", "html_asset")),
            _ => None,
        };
        if let Some((key, kind)) = key_kind {
            if let Some(Some(n)) = attrs.get(key) {
                record(p, *n, html_value(*n, source), kind, &starts)
            }
        }
        if attrs.contains_key("srcset") {
            p.diagnostic("html_srcset_unsupported")
        }
    }
}
fn html_value(n: Node<'_>, source: &[u8]) -> Option<String> {
    let value = text(n, source);
    let value = if value.starts_with(['\'', '"']) {
        &value[1..value.len().checked_sub(1)?]
    } else {
        value
    };
    let mut result = String::new();
    let mut tail = value;
    while let Some(pos) = tail.find('&') {
        result.push_str(&tail[..pos]);
        tail = &tail[pos + 1..];
        let end = tail.find(';')?;
        if end > 16 {
            return None;
        }
        let entity = &tail[..end];
        let c = match entity {
            "amp" => '&',
            "quot" => '"',
            "apos" => '\'',
            "lt" => '<',
            "gt" => '>',
            _ => {
                let code = if let Some(s) = entity
                    .strip_prefix("#x")
                    .or_else(|| entity.strip_prefix("#X"))
                {
                    u32::from_str_radix(s, 16).ok()?
                } else {
                    entity.strip_prefix('#')?.parse().ok()?
                };
                char::from_u32(code)?
            }
        };
        result.push(c);
        tail = &tail[end + 1..];
    }
    result.push_str(tail);
    Some(result)
}
pub fn css(root: Node<'_>, source: &[u8], p: &mut Parsed, deadline: Instant) {
    let starts = crate::js_index::line_starts(source);
    // Compute the import prefix once rather than scanning siblings per import.
    let mut import_end = root.end_byte();
    for n in children(root) {
        if Instant::now() >= deadline {
            p.cacheable = false;
            p.diagnostic("javascript_time_budget");
            return;
        }
        let allowed = matches!(
            n.kind(),
            "comment" | "charset_statement" | "import_statement"
        ) || (n.kind() == "at_rule"
            && children(n).iter().any(|c| {
                c.kind() == "at_keyword" && text(*c, source).eq_ignore_ascii_case("@layer")
            })
            && !children(n).iter().any(|c| c.kind() == "block"));
        if !allowed {
            import_end = n.start_byte();
            break;
        }
    }
    let mut stack = vec![root];
    let mut count = 0;
    while let Some(n) = stack.pop() {
        count += 1;
        if count > 200_000 || Instant::now() >= deadline {
            p.imports.clear();
            p.cacheable = false;
            p.diagnostic("javascript_time_budget");
            return;
        }
        if n.kind() == "import_statement" {
            if n.start_byte() >= import_end || n.parent().is_none_or(|p| p.kind() != "stylesheet") {
                p.diagnostic("css_import_unsupported");
                continue;
            }
            let cs = children(n);
            if let Some(value) = cs.iter().find(|n| n.kind() == "string_value") {
                record(p, *value, css_value(*value, source), "css_import", &starts)
            } else if !cs.iter().any(|n| {
                n.kind() == "call_expression"
                    && children(*n).iter().any(|c| {
                        c.kind() == "function_name" && text(*c, source).eq_ignore_ascii_case("url")
                    })
            }) {
                p.diagnostic("css_import_unsupported");
                continue;
            }
        }
        if n.kind() == "call_expression" {
            let cs = children(n);
            if cs
                .iter()
                .find(|n| n.kind() == "function_name")
                .is_some_and(|n| text(*n, source).eq_ignore_ascii_case("url"))
            {
                let values = cs
                    .iter()
                    .find(|n| n.kind() == "arguments")
                    .map(|n| children(*n))
                    .unwrap_or_default();
                if values.len() == 1 && matches!(values[0].kind(), "plain_value" | "string_value") {
                    let mut parent = n.parent();
                    let mut imported = false;
                    let mut declaration = false;
                    while let Some(a) = parent {
                        if a.kind() == "import_statement" {
                            imported = children(a)
                                .iter()
                                .find(|c| c.kind() != "comment")
                                .is_some_and(|c| c.id() == n.id());
                            break;
                        }
                        if a.kind() == "declaration" {
                            declaration = a.parent().is_some_and(|p| p.kind() == "block");
                            break;
                        }
                        parent = a.parent()
                    }
                    if !imported && !declaration {
                        p.diagnostic("css_url_context_unsupported");
                        continue;
                    }
                    record(
                        p,
                        values[0],
                        css_value(values[0], source),
                        if imported { "css_import" } else { "css_asset" },
                        &starts,
                    )
                } else {
                    p.diagnostic("css_computed_url_unsupported")
                }
            }
        }
        let mut cs = children(n);
        cs.reverse();
        stack.extend(cs);
    }
}
fn css_value(n: Node<'_>, source: &[u8]) -> Option<String> {
    let raw = text(n, source);
    let raw = if n.kind() == "string_value" {
        &raw[1..raw.len().checked_sub(1)?]
    } else {
        raw
    };
    let mut out = String::new();
    let mut chars = raw.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        let c = chars.next()?;
        if c == '\n' || c == '\r' {
            if c == '\r' && chars.peek() == Some(&'\n') {
                chars.next();
            }
            continue;
        }
        if c.is_ascii_hexdigit() {
            let mut hex = String::from(c);
            while hex.len() < 6 && chars.peek().is_some_and(char::is_ascii_hexdigit) {
                hex.push(chars.next()?)
            }
            let value = u32::from_str_radix(&hex, 16).ok()?;
            out.push(char::from_u32(value)?);
            if chars.peek().is_some_and(|c| c.is_ascii_whitespace()) {
                let ws = chars.next()?;
                if ws == '\r' && chars.peek() == Some(&'\n') {
                    chars.next();
                }
            }
        } else {
            out.push(c)
        }
    }
    Some(out)
}
// Bound config parsing and reject duplicate keys rather than silently choosing one.
pub fn config(source: &[u8], jsonc: bool) -> Option<Value> {
    if source.len() > 64 * 1024 {
        return None;
    }
    let mut bytes = source.to_vec();
    let mut offset = 0;
    while offset < bytes.len() {
        match bytes[offset] {
            b'"' => {
                offset += 1;
                while offset < bytes.len() {
                    let b = bytes[offset];
                    offset += 1;
                    if b == b'\\' {
                        offset += 1
                    } else if b == b'"' {
                        break;
                    }
                }
            }
            b'/' if jsonc && bytes.get(offset + 1) == Some(&b'/') => {
                while offset < bytes.len() && !matches!(bytes[offset], b'\n' | b'\r') {
                    bytes[offset] = b' ';
                    offset += 1
                }
            }
            b'/' if jsonc && bytes.get(offset + 1) == Some(&b'*') => {
                bytes[offset] = b' ';
                bytes[offset + 1] = b' ';
                offset += 2;
                while offset + 1 < bytes.len() && &bytes[offset..offset + 2] != b"*/" {
                    bytes[offset] = b' ';
                    offset += 1
                }
                if offset + 1 >= bytes.len() {
                    return None;
                }
                bytes[offset] = b' ';
                bytes[offset + 1] = b' ';
                offset += 2
            }
            _ => offset += 1,
        }
    }
    if jsonc {
        let mut i = 0;
        while i < bytes.len() {
            if bytes[i] == b'"' {
                i += 1;
                while i < bytes.len() {
                    let b = bytes[i];
                    i += 1;
                    if b == b'\\' {
                        i += 1
                    } else if b == b'"' {
                        break;
                    }
                }
            } else {
                if bytes[i] == b',' {
                    let next = bytes[i + 1..].iter().find(|b| !b.is_ascii_whitespace());
                    if matches!(next, Some(b'}' | b']')) {
                        bytes[i] = b' '
                    }
                }
                i += 1
            }
        }
    }
    use serde::de::{DeserializeSeed, Error, MapAccess, SeqAccess, Visitor};
    struct Seed(usize);
    impl<'de> DeserializeSeed<'de> for Seed {
        type Value = Value;
        fn deserialize<D: serde::Deserializer<'de>>(self, d: D) -> Result<Value, D::Error> {
            if self.0 > 32 {
                return Err(D::Error::custom("config depth"));
            }
            d.deserialize_any(self)
        }
    }
    impl<'de> Visitor<'de> for Seed {
        type Value = Value;
        fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
            f.write_str("bounded configuration")
        }
        fn visit_map<A: MapAccess<'de>>(self, mut a: A) -> Result<Value, A::Error> {
            let mut m = serde_json::Map::new();
            while let Some(key) = a.next_key::<String>()? {
                if m.len() >= 512 || m.contains_key(&key) {
                    return Err(A::Error::custom("duplicate or oversized config"));
                }
                m.insert(key, a.next_value_seed(Seed(self.0 + 1))?);
            }
            Ok(Value::Object(m))
        }
        fn visit_seq<A: SeqAccess<'de>>(self, mut a: A) -> Result<Value, A::Error> {
            let mut v = vec![];
            while let Some(item) = a.next_element_seed(Seed(self.0 + 1))? {
                if v.len() >= 512 {
                    return Err(A::Error::custom("config array budget"));
                }
                v.push(item)
            }
            Ok(Value::Array(v))
        }
        fn visit_str<E: Error>(self, v: &str) -> Result<Value, E> {
            if v.len() > 4096 {
                return Err(E::custom("config string budget"));
            }
            Ok(Value::String(v.into()))
        }
        fn visit_bool<E: Error>(self, v: bool) -> Result<Value, E> {
            Ok(Value::Bool(v))
        }
        fn visit_unit<E: Error>(self) -> Result<Value, E> {
            Ok(Value::Null)
        }
        fn visit_i64<E: Error>(self, v: i64) -> Result<Value, E> {
            Ok(v.into())
        }
        fn visit_u64<E: Error>(self, v: u64) -> Result<Value, E> {
            Ok(v.into())
        }
        fn visit_f64<E: Error>(self, v: f64) -> Result<Value, E> {
            Ok(serde_json::Number::from_f64(v)
                .map(Value::Number)
                .unwrap_or(Value::Null))
        }
    }
    let mut d = serde_json::Deserializer::from_slice(&bytes);
    let mut v = Seed(0).deserialize(&mut d).ok()?;
    d.end().ok()?;
    let object = v.as_object_mut()?;
    object.retain(|k, _| {
        if jsonc {
            matches!(
                k.as_str(),
                "extends" | "compilerOptions" | "include" | "exclude" | "files" | "references"
            )
        } else {
            matches!(
                k.as_str(),
                "name"
                    | "version"
                    | "workspaces"
                    | "dependencies"
                    | "devDependencies"
                    | "peerDependencies"
                    | "optionalDependencies"
                    | "exports"
                    | "imports"
                    | "main"
                    | "types"
                    | "typings"
                    | "typesVersions"
                    | "module"
                    | "browser"
                    | "type"
            )
        }
    });
    Some(v)
}
