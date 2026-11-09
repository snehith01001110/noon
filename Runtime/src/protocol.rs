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
#[derive(Debug, Serialize)]
pub struct Response {
    pub version: u32,
    pub id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<RpcError>,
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
            version: VERSION,
            id,
            result,
            error,
        }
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
pub fn now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}
