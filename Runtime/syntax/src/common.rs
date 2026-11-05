//! EN1: what the parsers share with the map's analysis: the per-path
//! observations a coverage report reads (`graph_coverage`), the graph's
//! diagnostics and identities (`graph`).
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

/// Codes one path keeps at most.
pub const ISSUES: usize = 32;

/// Sidecar attribution never changes adapter decisions or aggregate diagnostics.
#[derive(Default)]
pub struct Observations {
    pub paths: BTreeMap<Vec<u8>, BTreeMap<String, usize>>,
    pub incomplete: bool,
    bytes: usize,
}
impl Observations {
    pub fn record(&mut self, raw: &[u8], code: &str, count: usize) {
        if !self.paths.contains_key(raw) {
            if self.paths.len() >= 4096 || self.bytes + raw.len() + 128 > 1024 * 1024 {
                self.incomplete = true;
                return;
            }
            self.bytes += raw.len() + 128;
        }
        let codes = self.paths.entry(raw.to_vec()).or_default();
        if !codes.contains_key(code) {
            if codes.len() >= ISSUES || self.bytes + code.len() + 32 > 1024 * 1024 {
                self.incomplete = true;
                return;
            }
            self.bytes += code.len() + 32;
        }
        let value = codes.entry(code.into()).or_default();
        *value = value.saturating_add(count);
    }
}

#[derive(Serialize)]
pub struct Diagnostic {
    pub code: String,
    pub count: usize,
    pub message: String,
}

pub fn identity(kind: &str, project: &str, raw: &[u8]) -> String {
    format!("{kind}:{project}:{}", URL_SAFE_NO_PAD.encode(raw))
}

pub fn hash_field(hash: &mut Sha256, bytes: &[u8]) {
    hash.update((bytes.len() as u64).to_be_bytes());
    hash.update(bytes);
}
