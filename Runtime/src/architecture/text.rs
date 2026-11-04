//! Field grammar for `architecture_map_v1`: identifiers, paths, text and redaction,
//! plus the producer-side `sanitize_text` and `redact` transforms. Every test is on
//! bytes or explicit scalar ranges, never Unicode categories or normalization, so the
//! Swift decoder can match it exactly.

use super::{clip, fail, ArchitectureError, Code};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};

pub const MAX_ID_BYTES: usize = 4_096;
pub const MAX_PATH_BYTES: usize = 4_096;
/// Placeholder `redact` writes for a credential-field value; exempt from the check.
pub const REDACTED: &str = "<redacted>";
pub const RESERVED_ADAPTERS: [&str; 4] = ["relation", "evidence", "coverage", "occurrence"];

/// `12345` as `12,345`, for counts in notes the app shows.
pub fn thousands(n: usize) -> String {
    let digits = n.to_string();
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    out
}

/// Forbidden scalars: C0/C1 controls, line/paragraph separators, bidi embeddings,
/// overrides and isolates.
pub fn is_forbidden(c: char) -> bool {
    matches!(c as u32, 0x00..=0x1F | 0x7F..=0x9F | 0x2028 | 0x2029 | 0x202A..=0x202E | 0x2066..=0x2069)
}

/// Text: `min..=max` bytes, no forbidden scalar, first and last byte not U+0020.
pub fn check_text(
    value: &str,
    min: usize,
    max: usize,
    field: &str,
) -> Result<(), ArchitectureError> {
    let bytes = value.as_bytes();
    if bytes.len() < min || bytes.len() > max {
        return fail(
            Code::InvalidText,
            format!("{field} must be {min}-{max} bytes"),
        );
    }
    if value.chars().any(is_forbidden) {
        return fail(
            Code::InvalidText,
            format!("{field} contains a forbidden character"),
        );
    }
    if bytes.first() == Some(&b' ') || bytes.last() == Some(&b' ') {
        return fail(
            Code::InvalidText,
            format!("{field} starts or ends with a space"),
        );
    }
    check_redaction(value, field)
}

/// `[a-z][a-z0-9_]{0,31}`.
pub fn is_adapter_id(value: &str) -> bool {
    let bytes = value.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 32
        && bytes[0].is_ascii_lowercase()
        && bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'_')
}

fn is_local_part(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b':' | b'-'))
}

/// An adapter-defined key `<adapter>:<local>` whose adapter is `adapter` when given.
pub fn check_record_id(
    id: &str,
    adapter: Option<&str>,
    field: &str,
) -> Result<(), ArchitectureError> {
    let valid = id.len() <= MAX_ID_BYTES
        && match id.split_once(':') {
            Some((prefix, local)) => {
                is_adapter_id(prefix)
                    && !RESERVED_ADAPTERS.contains(&prefix)
                    && is_local_part(local)
                    && adapter.is_none_or(|a| a == prefix)
            }
            None => false,
        };
    if !valid {
        return fail(
            Code::InvalidIdentifier,
            format!("{field} {} is not an adapter key", clip(id)),
        );
    }
    Ok(())
}

/// A derived identifier `<kind>:<64 lowercase hex>`.
pub fn check_derived_id(id: &str, kind: &str, field: &str) -> Result<(), ArchitectureError> {
    match id
        .strip_prefix(kind)
        .and_then(|rest| rest.strip_prefix(':'))
    {
        Some(hex) if is_hex64(hex) => Ok(()),
        _ => fail(
            Code::InvalidIdentifier,
            format!("{field} {} is not a {kind} identifier", clip(id)),
        ),
    }
}

pub fn is_hex64(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// `sha256:` + 64 lowercase hex.
pub fn is_digest(value: &str) -> bool {
    value.strip_prefix("sha256:").is_some_and(is_hex64)
}

/// Lowercase hyphenated UUID.
pub fn is_uuid(value: &str) -> bool {
    let bytes = value.as_bytes();
    bytes.len() == 36
        && bytes.iter().enumerate().all(|(i, b)| match i {
            8 | 13 | 18 | 23 => *b == b'-',
            _ => b.is_ascii_digit() || (b'a'..=b'f').contains(b),
        })
}

/// Decodes a canonical unpadded base64url path and checks the raw path rules.
/// `""` (the repository root) is returned only when `allow_root`.
/// A safe repository-relative path: 1–4,096 bytes, no NUL, no leading `/`, and no
/// empty, `.`, `..` or `.git` (ASCII case-insensitive) component.
pub fn is_safe_relative(raw: &[u8]) -> bool {
    !raw.is_empty()
        && raw.len() <= MAX_PATH_BYTES
        && !raw.contains(&0)
        && raw.first() != Some(&b'/')
        && !raw.split(|b| *b == b'/').any(|part| {
            part.is_empty() || part == b"." || part == b".." || part.eq_ignore_ascii_case(b".git")
        })
}

pub fn decode_path(encoded: &str, allow_root: bool) -> Result<Vec<u8>, ArchitectureError> {
    if encoded.is_empty() {
        return if allow_root {
            Ok(Vec::new())
        } else {
            fail(Code::InvalidPath, "the repository root is not allowed here")
        };
    }
    let invalid = || {
        ArchitectureError::new(
            Code::InvalidPath,
            format!("path {} is not a canonical repository path", clip(encoded)),
        )
    };
    let raw = URL_SAFE_NO_PAD.decode(encoded).map_err(|_| invalid())?;
    if URL_SAFE_NO_PAD.encode(&raw) != encoded || !is_safe_relative(&raw) {
        return Err(invalid());
    }
    Ok(raw)
}

pub fn encode_path(raw: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(raw)
}

/// Whether `owned` (raw bytes; empty is the root) owns `file`.
pub fn owns(owned: &[u8], file: &[u8]) -> bool {
    owned.is_empty()
        || file == owned
        || (file.len() > owned.len() && file.starts_with(owned) && file[owned.len()] == b'/')
}

const CREDENTIAL_KEYS: [&str; 8] = [
    "password",
    "passwd",
    "secret",
    "token",
    "api_key",
    "apikey",
    "private_key",
    "credential",
];
const SENSITIVE_PARAMETERS: [&str; 15] = [
    "password",
    "passwd",
    "pwd",
    "secret",
    "token",
    "key",
    "apikey",
    "api_key",
    "access_token",
    "client_secret",
    "sig",
    "signature",
    "x-amz-signature",
    "x-amz-credential",
    "x-amz-security-token",
];

/// A key that names a credential (ASCII case-insensitive substring).
pub fn is_sensitive_key(key: &str) -> bool {
    let lower = key.to_ascii_lowercase();
    CREDENTIAL_KEYS.iter().any(|word| lower.contains(word))
}

fn is_sensitive_parameter(name: &[u8]) -> bool {
    let decoded = percent_decode(name).to_ascii_lowercase();
    let Ok(name) = std::str::from_utf8(&decoded) else {
        return false;
    };
    SENSITIVE_PARAMETERS.contains(&name)
        || ["_token", "_secret", "_key", "password"]
            .iter()
            .any(|suffix| name.ends_with(suffix))
}

fn percent_decode(bytes: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(h), Some(l)) = (
                (bytes[i + 1] as char).to_digit(16),
                (bytes[i + 2] as char).to_digit(16),
            ) {
                out.push((h * 16 + l) as u8);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    out
}

fn is_space(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r')
}

/// End of a `${…}` span starting at `at` (which points at `$`), counting nested
/// braces: the index after its closing brace, or `None` when it is unclosed.
fn interpolation_end(bytes: &[u8], at: usize) -> Option<usize> {
    let mut depth = 1usize;
    let mut i = at + 2;
    while i < bytes.len() {
        match bytes[i] {
            b'{' => depth += 1,
            b'}' => {
                depth -= 1;
                if depth == 0 {
                    return Some(i + 1);
                }
            }
            _ => {}
        }
        i += 1;
    }
    None
}

/// Skips a `${…}` span; an unclosed span runs to the end of the text.
fn skip_interpolation(bytes: &[u8], at: usize) -> usize {
    interpolation_end(bytes, at).unwrap_or(bytes.len())
}

/// Byte range of each URL userinfo: from the authority start through its last `@`
/// outside `${…}` spans.
fn userinfo_spans(bytes: &[u8]) -> Vec<(usize, usize)> {
    let mut spans = Vec::new();
    let mut search = 0;
    while let Some(found) = bytes[search..].windows(3).position(|w| w == b"://") {
        let start = search + found + 3;
        let mut i = start;
        let mut last_at = None;
        while i < bytes.len() {
            match bytes[i] {
                b'$' if bytes.get(i + 1) == Some(&b'{') => i = skip_interpolation(bytes, i),
                b'/' | b'?' | b'#' => break,
                b if is_space(b) => break,
                b'@' => {
                    last_at = Some(i);
                    i += 1;
                }
                _ => i += 1,
            }
        }
        if let Some(at) = last_at {
            spans.push((start, at + 1));
        }
        search = i;
        if search >= bytes.len() {
            break;
        }
    }
    spans
}

/// Byte ranges of sensitive query/fragment parameter values.
fn parameter_value_spans(bytes: &[u8]) -> Vec<(usize, usize)> {
    let mut spans = Vec::new();
    for (i, b) in bytes.iter().enumerate() {
        if !matches!(b, b'?' | b'&' | b'#' | b';') {
            continue;
        }
        let name_start = i + 1;
        let mut j = name_start;
        while j < bytes.len()
            && !matches!(bytes[j], b'=' | b'?' | b'&' | b'#' | b';')
            && !is_space(bytes[j])
        {
            j += 1;
        }
        if bytes.get(j) != Some(&b'=')
            || j == name_start
            || !is_sensitive_parameter(&bytes[name_start..j])
        {
            continue;
        }
        let value_start = j + 1;
        let mut k = value_start;
        while k < bytes.len() && !matches!(bytes[k], b'&' | b'#' | b';') && !is_space(bytes[k]) {
            k += 1;
        }
        if k > value_start {
            spans.push((value_start, k));
        }
    }
    spans
}

fn is_key_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.')
}

/// Byte ranges of credential-field values. A sensitive key, an optional closing
/// quote, optional spaces, `=` or `:`, optional spaces, then the value: a quoted
/// value runs to its matching quote, an unquoted one to whitespace, `,`, `;` or `&`
/// (stepping over `${…}` spans). A value that is exactly one closed `${…}` span or
/// exactly `<redacted>` is not a credential.
fn credential_value_spans(bytes: &[u8]) -> Vec<(usize, usize)> {
    let mut spans = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if !is_key_byte(bytes[i]) {
            i += 1;
            continue;
        }
        let key_start = i;
        while i < bytes.len() && is_key_byte(bytes[i]) {
            i += 1;
        }
        let key = std::str::from_utf8(&bytes[key_start..i]).unwrap_or("");
        if !is_sensitive_key(key) {
            continue;
        }
        let mut j = i;
        if matches!(bytes.get(j), Some(b'"' | b'\'')) {
            j += 1;
        }
        while j < bytes.len() && bytes[j] == b' ' {
            j += 1;
        }
        if !matches!(bytes.get(j), Some(b'=' | b':')) {
            continue;
        }
        j += 1;
        while j < bytes.len() && bytes[j] == b' ' {
            j += 1;
        }
        let (value_start, value_end, resume) = match bytes.get(j) {
            Some(&quote @ (b'"' | b'\'')) => {
                let start = j + 1;
                let end = bytes[start..]
                    .iter()
                    .position(|b| *b == quote)
                    .map_or(bytes.len(), |p| start + p);
                (start, end, (end + 1).min(bytes.len()))
            }
            _ => {
                let mut k = j;
                while k < bytes.len() {
                    if bytes[k] == b'$' && bytes.get(k + 1) == Some(&b'{') {
                        k = skip_interpolation(bytes, k);
                    } else if is_space(bytes[k]) || matches!(bytes[k], b',' | b';' | b'&') {
                        break;
                    } else {
                        k += 1;
                    }
                }
                (j, k, k)
            }
        };
        if let Some((start, end)) = credential_literal(&bytes[value_start..value_end]) {
            spans.push((value_start + start, value_start + end));
        }
        i = resume.max(i);
    }
    spans
}

/// The credential part of a credential-field value, as a range within `value`, or
/// `None` when the value is safe: empty, exactly `<redacted>`, or one closed
/// `${NAME}`, `${NAME:?message}` or `${NAME?message}`. A default or alternate
/// (`:-`, `-`, `:=`, `=`, `:+`, `+`) is a committed literal and is checked in turn;
/// any other `${…}` form is a credential as a whole.
fn credential_literal(value: &[u8]) -> Option<(usize, usize)> {
    if value.is_empty() || value == REDACTED.as_bytes() {
        return None;
    }
    if !(value.starts_with(b"${") && interpolation_end(value, 0) == Some(value.len())) {
        return Some((0, value.len()));
    }
    let inner_end = value.len() - 1;
    let mut i = 2;
    while i < inner_end && (value[i].is_ascii_alphanumeric() || value[i] == b'_') {
        i += 1;
    }
    if i == 2 {
        return Some((0, value.len()));
    }
    let rest = &value[i..inner_end];
    if rest.is_empty() || rest.starts_with(b":?") || rest.starts_with(b"?") {
        return None;
    }
    let operator = [&b":-"[..], b":=", b":+", b"-", b"=", b"+"]
        .into_iter()
        .find(|op| rest.starts_with(op));
    let Some(operator) = operator else {
        return Some((0, value.len()));
    };
    let start = i + operator.len();
    credential_literal(&value[start..inner_end]).map(|(a, b)| (start + a, start + b))
}

/// Rejects URL userinfo, sensitive query values and credential fields.
pub fn check_redaction(value: &str, field: &str) -> Result<(), ArchitectureError> {
    let bytes = value.as_bytes();
    if !userinfo_spans(bytes).is_empty()
        || !parameter_value_spans(bytes).is_empty()
        || !credential_value_spans(bytes).is_empty()
    {
        return fail(
            Code::UnredactedCredential,
            format!("{field} contains an unredacted credential"),
        );
    }
    Ok(())
}

/// Producer transform: removes userinfo, drops sensitive parameter values and replaces
/// credential-field values with `<redacted>`. The result passes `check_redaction`.
pub fn redact(value: &str) -> String {
    let mut text = value.as_bytes().to_vec();
    loop {
        let spans = userinfo_spans(&text);
        let Some(&(start, end)) = spans.first() else {
            break;
        };
        text.drain(start..end);
    }
    loop {
        let spans = parameter_value_spans(&text);
        let Some(&(start, end)) = spans.first() else {
            break;
        };
        text.drain(start..end);
    }
    loop {
        let spans = credential_value_spans(&text);
        let Some(&(start, end)) = spans.first() else {
            break;
        };
        text.splice(start..end, REDACTED.bytes());
    }
    String::from_utf8(text).unwrap_or_default()
}

/// Producer transform turning raw name bytes into valid text of at most `limit` bytes.
pub fn sanitize_text(raw: &[u8], limit: usize) -> String {
    let lossy = String::from_utf8_lossy(raw);
    let replaced: String = lossy
        .chars()
        .map(|c| if is_forbidden(c) { '\u{FFFD}' } else { c })
        .collect();
    let trimmed = replaced.trim_matches(' ');
    let mut out = if trimmed.is_empty() {
        "\u{FFFD}".to_string()
    } else {
        trimmed.to_string()
    };
    if out.len() > limit {
        let mut cut = limit;
        while !out.is_char_boundary(cut) {
            cut -= 1;
        }
        out.truncate(cut);
        out = out.trim_end_matches(' ').to_string();
        if out.is_empty() {
            out.push('\u{FFFD}');
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redaction_rejects_credentials_and_keeps_ordinary_labels() {
        for ok in [
            "DATABASE_URL",
            "postgresql://db:5432/app",
            "Host(`${DOMAIN:-localhost}`)",
            "token: ${GITHUB_TOKEN}",
            "password: ${POSTGRES_PASSWORD:?Variable not set}",
            "password: ${P?missing}",
            "password: ${P:-<redacted>}",
            "password: ${P:-}",
            "password: ${A:-${B}}",
            r#""password": "<redacted>""#,
            "https://example.com/a?page=2&sort=name",
            "SMTP_HOST is symbolic in compose.yml",
            "man\u{200d}woman",
            "routes /api",
            "email user@example.com",
        ] {
            assert!(check_redaction(ok, "t").is_ok(), "{ok}");
        }
        for bad in [
            "postgresql://postgres:${POSTGRES_PASSWORD:?Variable not set}@db:5432/app",
            "https://ghp_token@github.com/x",
            "https://api.example/v1?Access_Token=abc",
            "https://x.example/cb#id_token=abc",
            "https://x.example/?X-Amz-Signature=deadbeef",
            "https://x.example/?api%5Fkey=1",
            "POSTGRES_PASSWORD: changethis",
            "SECRET_KEY=changethis",
            r#"{"password": "hunter2"}"#,
            r#""client_secret":"abc123""#,
            "'api_key': 'sk-live-abc123'",
            "PASSWORD=${X}hunter2",
            "password: ${UNCLOSED",
            "POSTGRES_PASSWORD=${POSTGRES_PASSWORD:-changethis}",
            "SECRET_KEY: ${SECRET_KEY:-changethis}",
            "password: ${A:-${B:-hunter2}}",
            "password: ${#PASSWORD}",
        ] {
            assert_eq!(
                check_redaction(bad, "t").unwrap_err().code,
                Code::UnredactedCredential,
                "{bad}"
            );
        }
    }

    #[test]
    fn redact_produces_text_that_passes_the_check() {
        let cases = [
            (
                "postgresql://postgres:${POSTGRES_PASSWORD:?Variable not set}@db:5432/app",
                "postgresql://db:5432/app",
            ),
            ("https://ghp_x@github.com/a", "https://github.com/a"),
            ("https://h/?token=abc&page=2", "https://h/?token=&page=2"),
            (
                r#"{"password": "hunter2", "x": 1}"#,
                r#"{"password": "<redacted>", "x": 1}"#,
            ),
            ("PASSWORD=${X}hunter2", "PASSWORD=<redacted>"),
            ("PASSWORD=${P:-change me}", "PASSWORD=${P:-<redacted>}"),
            ("token=${A:-${B:-x}}", "token=${A:-${B:-<redacted>}}"),
            (
                "POSTGRES_PASSWORD: changethis",
                "POSTGRES_PASSWORD: <redacted>",
            ),
        ];
        for (input, expected) in cases {
            let output = redact(input);
            assert_eq!(output, expected);
            assert!(check_redaction(&output, "t").is_ok(), "{output}");
        }
    }

    #[test]
    fn paths_are_canonical_unpadded_base64url_of_safe_relative_bytes() {
        assert_eq!(decode_path("QQ", false).unwrap(), b"A");
        assert_eq!(
            decode_path(&encode_path(b"a/\xff\xfe"), false).unwrap(),
            b"a/\xff\xfe"
        );
        for bad in ["QR", "QQ==", "Q", "a+b", "a/b"] {
            assert_eq!(
                decode_path(bad, false).unwrap_err().code,
                Code::InvalidPath,
                "{bad}"
            );
        }
        for raw in [
            &b"/abs"[..],
            b"a//b",
            b"a/./b",
            b"a/../b",
            b"a/",
            b"x/.GIT/config",
            b"a\0b",
        ] {
            assert_eq!(
                decode_path(&encode_path(raw), false).unwrap_err().code,
                Code::InvalidPath
            );
        }
        assert!(decode_path("", false).is_err() && decode_path("", true).unwrap().is_empty());
        assert!(owns(b"", b"x") && owns(b"a", b"a") && owns(b"a", b"a/b") && !owns(b"a", b"ab"));
    }

    #[test]
    fn text_rules_are_byte_and_range_based() {
        assert!(check_text("back\u{00ad}end", 1, 256, "t").is_ok());
        assert!(
            check_text("caf\u{e9}", 1, 256, "t").is_ok()
                && check_text("cafe\u{301}", 1, 256, "t").is_ok()
        );
        for bad in [
            "",
            " x",
            "x ",
            "a\tb",
            "a\u{202e}b",
            "a\u{2028}b",
            "a\u{85}b",
            "a\u{2066}b",
        ] {
            assert_eq!(
                check_text(bad, 1, 256, "t").unwrap_err().code,
                Code::InvalidText,
                "{bad:?}"
            );
        }
        assert!(check_text(&"x".repeat(257), 1, 256, "t").is_err());
        assert_eq!(sanitize_text(b" a\tb\xff ", 256), "a\u{FFFD}b\u{FFFD}");
        assert_eq!(sanitize_text(b"   ", 256), "\u{FFFD}");
        assert_eq!(sanitize_text("ééé".as_bytes(), 3), "é");
        for value in [
            sanitize_text(b"\x01\x02", 8),
            sanitize_text("\u{202e}x".as_bytes(), 8),
        ] {
            assert!(check_text(&value, 1, 256, "t").is_ok());
        }
    }

    #[test]
    fn identifiers_follow_the_adapter_key_grammar() {
        assert!(check_record_id("compose:c2VydmljZTpkYg", Some("compose"), "id").is_ok());
        for bad in [
            "compose:",
            "Compose:x",
            "compose:a/b",
            "relation:x",
            "nocolon",
        ] {
            assert!(check_record_id(bad, None, "id").is_err(), "{bad}");
        }
        assert!(check_record_id("cargo:x", Some("compose"), "id").is_err());
        assert!(
            check_derived_id(&format!("evidence:{}", "a".repeat(64)), "evidence", "id").is_ok()
        );
        assert!(
            check_derived_id(&format!("evidence:{}", "A".repeat(64)), "evidence", "id").is_err()
        );
        assert!(
            is_uuid("0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44")
                && !is_uuid("0B7C35A2-8d3e-4f53-9a51-0c9c2f1e6d44")
        );
    }
}
