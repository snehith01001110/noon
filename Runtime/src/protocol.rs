use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::io::BufRead;

pub const VERSION: u32 = 1;
pub const MAX_FRAME: usize = 64 * 1024;
/// The app connection's request frame (`frames_v2`, ED0): a `files.write`
/// carries up to 2 MiB as base64 (2.8 MiB) in one request. Only the app's
/// connection reads with it; supervisors and the workspace helper keep
/// [`MAX_FRAME`]. A larger frame still ends the connection.
pub const REQUEST_FRAME: usize = 4 * 1024 * 1024;
/// A task's instructions (its title), in bytes (RG2). With its requested scope
/// and systems the launch request still fits a frame unless most of the text
/// needs JSON escaping.
pub const INSTRUCTIONS_LIMIT: usize = 32 * 1024;
/// The supervisor's session specification: the session record, whose
/// instructions and effective prompt each reach 32 KiB and more once escaped,
/// with the repository identities.
pub const SPECIFICATION_FRAME: usize = 1024 * 1024;
pub const OUTPUT_LIMIT: i64 = 1024 * 1024;

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub version: u32,
    pub id: String,
    pub method: String,
    #[serde(default)]
    pub params: Value,
}
/// A reply's first member is `id` (SP2): the app finds whose reply a frame is
/// from its first bytes and decodes the rest off its framing queue. Serde writes a
/// struct's fields in declaration order, so keep `id` first.
#[derive(Debug, Serialize)]
pub struct Response {
    pub id: String,
    pub version: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<RpcError>,
    #[serde(skip)]
    pub peer: Option<crate::listen::Peer>,
}
#[derive(Debug, Serialize)]
pub struct RpcError {
    pub code: String,
    pub message: String,
}
/// Refused before any effect because the runtime is busy; safe to repeat.
#[derive(Debug)]
pub struct Busy(pub &'static str);
impl std::fmt::Display for Busy {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.0)
    }
}
impl std::error::Error for Busy {}

impl Response {
    pub fn new(id: String, result: Result<Value>) -> Self {
        let (result, error) = match result {
            Ok(v) => (Some(v), None),
            Err(e) => (
                None,
                Some(RpcError {
                    // Architecture methods report stable codes; a request refused
                    // before doing anything is `busy`; everything else is generic.
                    code: if e.downcast_ref::<Busy>().is_some() {
                        "busy"
                    } else {
                        e.downcast_ref::<crate::architecture::store::MethodError>()
                            .map_or("operation_failed", |m| m.code())
                    }
                    .into(),
                    message: format!("{e:#}"),
                }),
            ),
        };
        Self {
            id,
            version: VERSION,
            result,
            error,
            peer: None,
        }
    }
    pub fn to(mut self, peer: Option<crate::listen::Peer>) -> Self {
        self.peer = peer;
        self
    }
}
// A frame is bounded before allocation; oversized input terminates this connection.
pub fn read_frame(reader: &mut impl BufRead) -> Result<Option<Vec<u8>>> {
    read_frame_limited(reader, MAX_FRAME)
}
pub fn read_frame_limited(reader: &mut impl BufRead, limit: usize) -> Result<Option<Vec<u8>>> {
    let mut bytes = Vec::new();
    loop {
        let buffer = reader.fill_buf()?;
        if buffer.is_empty() {
            if bytes.is_empty() {
                return Ok(None);
            }
            bail!("truncated protocol frame");
        }
        let end = buffer.iter().position(|b| *b == b'\n').map(|n| n + 1);
        let count = end.unwrap_or(buffer.len());
        if bytes.len() + count > limit {
            bail!("protocol frame exceeds {} KiB", limit / 1024);
        }
        bytes.extend_from_slice(&buffer[..count]);
        reader.consume(count);
        if end.is_some() {
            return Ok(Some(bytes));
        }
    }
}
pub fn nonempty(value: &str, name: &str, max: usize) -> Result<()> {
    if value.trim().is_empty() || value.len() > max || value.contains('\0') {
        bail!("{name} must be nonempty and at most {max} bytes");
    }
    Ok(())
}
/// `value`, unless it is over `limit` bytes as JSON.
pub fn bounded(value: Value, limit: usize) -> Result<Value> {
    if serde_json::to_vec(&value)?.len() > limit {
        bail!("The reply is over its {limit}-byte limit");
    }
    Ok(value)
}
pub fn now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

#[cfg(test)]
mod tests {
    use super::*;

    // SP2: the app reads a reply's id from its first 64 bytes, so `id` comes first
    // (then `version`), for results and errors alike, whatever the result holds.
    #[test]
    fn replies_begin_with_their_id() {
        let id = "0F4E8C2A-5B7D-4E61-9A3C-2D1B0E9F8A76".to_string();
        let ok = serde_json::to_vec(&Response::new(
            id.clone(),
            Ok(serde_json::json!({"a": {"id": "x"}})),
        ))
        .unwrap();
        let failed =
            serde_json::to_vec(&Response::new(id.clone(), Err(anyhow::anyhow!("no")))).unwrap();
        for bytes in [ok, failed] {
            let prefix = format!(r#"{{"id":"{id}","version":1,"#);
            assert!(
                bytes.starts_with(prefix.as_bytes()),
                "{}",
                String::from_utf8_lossy(&bytes)
            );
            assert!(prefix.len() <= 64);
        }
    }
}
