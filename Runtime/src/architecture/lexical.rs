//! Stage 2 of the architecture decoder: a byte-level pass that every document passes
//! before serde sees it. It enforces what serde and Foundation disagree on (byte-order
//! marks, integer spellings, `null`, duplicate keys) so both languages report the same
//! code. Iterative, so nesting cannot exhaust the stack.

use super::{fail, ArchitectureError, Code};
use std::collections::BTreeSet;

pub const MAX_DEPTH: usize = 16;
pub const MAX_TOKENS: usize = 8_000_000;
pub const MAX_INTEGER: u64 = (1 << 53) - 1;

enum Frame {
    Object { keys: BTreeSet<Vec<u8>> },
    Array,
}

pub fn check(bytes: &[u8]) -> Result<(), ArchitectureError> {
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return fail(Code::MalformedJson, "byte-order mark");
    }
    if bytes.contains(&0) {
        return fail(Code::MalformedJson, "raw NUL byte");
    }
    if std::str::from_utf8(bytes).is_err() {
        return fail(Code::MalformedJson, "invalid UTF-8");
    }
    let mut lexer = Lexer {
        bytes,
        at: 0,
        tokens: 0,
    };
    let mut stack: Vec<Frame> = Vec::new();
    lexer.skip_space();
    // `need_value` is true when the grammar expects a value next.
    let mut need_value = true;
    loop {
        lexer.skip_space();
        if need_value {
            lexer.count()?;
            match lexer.peek() {
                Some(b'{') => {
                    lexer.at += 1;
                    if stack.len() >= MAX_DEPTH {
                        return fail(Code::MalformedJson, "nesting deeper than 16");
                    }
                    stack.push(Frame::Object {
                        keys: BTreeSet::new(),
                    });
                    lexer.skip_space();
                    if lexer.peek() == Some(b'}') {
                        lexer.at += 1;
                        stack.pop();
                        need_value = false;
                    } else {
                        lexer.key(&mut stack)?;
                        need_value = true;
                    }
                    continue;
                }
                Some(b'[') => {
                    lexer.at += 1;
                    if stack.len() >= MAX_DEPTH {
                        return fail(Code::MalformedJson, "nesting deeper than 16");
                    }
                    stack.push(Frame::Array);
                    lexer.skip_space();
                    if lexer.peek() == Some(b']') {
                        lexer.at += 1;
                        stack.pop();
                        need_value = false;
                    } else {
                        need_value = true;
                    }
                    continue;
                }
                Some(b'"') => {
                    lexer.string()?;
                }
                Some(b't') => lexer.literal(b"true")?,
                Some(b'f') => lexer.literal(b"false")?,
                Some(b'n') => {
                    lexer.literal(b"null")?;
                    return fail(Code::InvalidValue, "null is not allowed");
                }
                Some(b'-' | b'0'..=b'9') => lexer.number()?,
                _ => return fail(Code::MalformedJson, "expected a value"),
            }
            need_value = false;
            continue;
        }
        // After a value: close containers or continue them.
        lexer.skip_space();
        match stack.last_mut() {
            None => {
                if lexer.at != bytes.len() {
                    return fail(Code::MalformedJson, "trailing characters");
                }
                return Ok(());
            }
            Some(Frame::Array) => match lexer.peek() {
                Some(b',') => {
                    lexer.at += 1;
                    need_value = true;
                }
                Some(b']') => {
                    lexer.at += 1;
                    stack.pop();
                }
                _ => return fail(Code::MalformedJson, "expected , or ]"),
            },
            Some(Frame::Object { .. }) => match lexer.peek() {
                Some(b',') => {
                    lexer.at += 1;
                    lexer.skip_space();
                    lexer.key(&mut stack)?;
                    need_value = true;
                }
                Some(b'}') => {
                    lexer.at += 1;
                    stack.pop();
                }
                _ => return fail(Code::MalformedJson, "expected , or }"),
            },
        }
    }
}

struct Lexer<'a> {
    bytes: &'a [u8],
    at: usize,
    tokens: usize,
}

impl Lexer<'_> {
    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.at).copied()
    }

    fn count(&mut self) -> Result<(), ArchitectureError> {
        self.tokens += 1;
        if self.tokens > MAX_TOKENS {
            return fail(Code::TooLarge, "more than 8 million tokens");
        }
        Ok(())
    }

    fn skip_space(&mut self) {
        while matches!(self.peek(), Some(b' ' | b'\t' | b'\n' | b'\r')) {
            self.at += 1;
        }
    }

    /// Reads `"key":` for the innermost object, rejecting a repeated key.
    fn key(&mut self, stack: &mut [Frame]) -> Result<(), ArchitectureError> {
        self.count()?;
        if self.peek() != Some(b'"') {
            return fail(Code::MalformedJson, "expected an object key");
        }
        let key = self.string()?;
        self.skip_space();
        if self.peek() != Some(b':') {
            return fail(Code::MalformedJson, "expected :");
        }
        self.at += 1;
        if let Some(Frame::Object { keys }) = stack.last_mut() {
            if !keys.insert(key.clone()) {
                return fail(
                    Code::DuplicateField,
                    format!("duplicate key {}", String::from_utf8_lossy(&key)),
                );
            }
        }
        Ok(())
    }

    /// Returns the decoded UTF-8 bytes of a string token.
    fn string(&mut self) -> Result<Vec<u8>, ArchitectureError> {
        self.at += 1; // opening quote
        let mut out = Vec::new();
        loop {
            let Some(byte) = self.peek() else {
                return fail(Code::MalformedJson, "unterminated string");
            };
            self.at += 1;
            match byte {
                b'"' => return Ok(out),
                b'\\' => {
                    let Some(escape) = self.peek() else {
                        return fail(Code::MalformedJson, "unterminated escape");
                    };
                    self.at += 1;
                    match escape {
                        b'"' => out.push(b'"'),
                        b'\\' => out.push(b'\\'),
                        b'/' => out.push(b'/'),
                        b'b' => out.push(0x08),
                        b'f' => out.push(0x0C),
                        b'n' => out.push(b'\n'),
                        b'r' => out.push(b'\r'),
                        b't' => out.push(b'\t'),
                        b'u' => {
                            let unit = self.hex4()?;
                            let scalar = match unit {
                                0xD800..=0xDBFF => {
                                    if self.bytes.get(self.at..self.at + 2) != Some(b"\\u") {
                                        return fail(
                                            Code::MalformedJson,
                                            "unpaired surrogate escape",
                                        );
                                    }
                                    self.at += 2;
                                    let low = self.hex4()?;
                                    if !(0xDC00..=0xDFFF).contains(&low) {
                                        return fail(
                                            Code::MalformedJson,
                                            "unpaired surrogate escape",
                                        );
                                    }
                                    0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                                }
                                0xDC00..=0xDFFF => {
                                    return fail(Code::MalformedJson, "unpaired surrogate escape")
                                }
                                other => other,
                            };
                            let character = char::from_u32(scalar).ok_or_else(|| {
                                ArchitectureError::new(Code::MalformedJson, "invalid escape")
                            })?;
                            let mut buffer = [0u8; 4];
                            out.extend_from_slice(character.encode_utf8(&mut buffer).as_bytes());
                        }
                        _ => return fail(Code::MalformedJson, "invalid escape"),
                    }
                }
                0x00..=0x1F => return fail(Code::MalformedJson, "control character in string"),
                _ => out.push(byte),
            }
        }
    }

    fn hex4(&mut self) -> Result<u32, ArchitectureError> {
        let digits = self
            .bytes
            .get(self.at..self.at + 4)
            .ok_or_else(|| ArchitectureError::new(Code::MalformedJson, "short \\u escape"))?;
        self.at += 4;
        // `from_str_radix` alone would accept a leading `+`.
        digits.iter().try_fold(0u32, |value, digit| {
            let nibble = (*digit as char)
                .to_digit(16)
                .ok_or_else(|| ArchitectureError::new(Code::MalformedJson, "invalid \\u escape"))?;
            Ok(value * 16 + nibble)
        })
    }

    fn literal(&mut self, word: &[u8]) -> Result<(), ArchitectureError> {
        if self.bytes.get(self.at..self.at + word.len()) != Some(word) {
            return fail(Code::MalformedJson, "invalid literal");
        }
        self.at += word.len();
        Ok(())
    }

    /// Consumes a JSON number token; only `0|[1-9][0-9]{0,15}` up to 2^53−1 is accepted.
    fn number(&mut self) -> Result<(), ArchitectureError> {
        let start = self.at;
        while matches!(
            self.peek(),
            Some(b'-' | b'+' | b'.' | b'e' | b'E' | b'0'..=b'9')
        ) {
            self.at += 1;
        }
        let token = &self.bytes[start..self.at];
        let digits_only = token.iter().all(u8::is_ascii_digit);
        let minimal = token == b"0" || (token.first() != Some(&b'0') && token.len() <= 16);
        if !digits_only || !minimal {
            return fail(
                Code::InvalidValue,
                format!(
                    "number {} is not a non-negative integer",
                    String::from_utf8_lossy(token)
                ),
            );
        }
        let value: u64 = std::str::from_utf8(token)
            .ok()
            .and_then(|text| text.parse().ok())
            .unwrap_or(u64::MAX);
        if value > MAX_INTEGER {
            return fail(Code::InvalidValue, "integer above 2^53-1");
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn code(text: &[u8]) -> Option<&'static str> {
        check(text).err().map(|error| error.code.as_str())
    }

    #[test]
    fn lexical_pass_accepts_plain_documents_and_rejects_each_hazard() {
        assert_eq!(
            code(br#"{"a":[1,2,{"b":"c"}],"d":true,"e":false,"f":0}"#),
            None
        );
        assert_eq!(code(b" {} "), None);
        assert_eq!(code(br#"{"k":"\u00e9\ud83d\ude00\/"}"#), None);
        for (text, expected) in [
            (&b"\xef\xbb\xbf{}"[..], "malformed_json"),
            (b"{\"a\":\"\x00\"}", "malformed_json"),
            (b"{\"a\":\"\xff\"}", "malformed_json"),
            (br#"{"a":"\ud800"}"#, "malformed_json"),
            (br#"{"a":"\udc00x"}"#, "malformed_json"),
            (b"{\"a\":\"\t\"}", "malformed_json"),
            (b"{} x", "malformed_json"),
            (b"{\"a\":1,}", "malformed_json"),
            (br#"{"a":1.0}"#, "invalid_value"),
            (br#"{"a":1e0}"#, "invalid_value"),
            (br#"{"a":-0}"#, "invalid_value"),
            (br#"{"a":01}"#, "invalid_value"),
            (br#"{"a":9007199254740992}"#, "invalid_value"),
            (br#"{"a":null}"#, "invalid_value"),
            (br#"{"a":1,"a":2}"#, "duplicate_field"),
            (br#"{"a":"\u+041"}"#, "malformed_json"),
            (br#"{"a":1,"\u0061":2}"#, "duplicate_field"),
        ] {
            assert_eq!(
                code(text),
                Some(expected),
                "{}",
                String::from_utf8_lossy(text)
            );
        }
        assert_eq!(code(br#"{"a":9007199254740991}"#), None);
        // Equal keys in different objects are not duplicates.
        assert_eq!(code(br#"{"a":{"a":1},"b":{"a":2}}"#), None);
        let deep = format!("{}{}", "[".repeat(16), "]".repeat(16));
        assert_eq!(code(deep.as_bytes()), None);
        let deeper = format!("{}{}", "[".repeat(17), "]".repeat(17));
        assert_eq!(code(deeper.as_bytes()), Some("malformed_json"));
    }
}
