//! Systems-map fact model `architecture_map_v1` (SM03): records, the staged decoder
//! and validator, canonical bytes and hashes. The contract is `docs/PROTOCOL.md`
//! ("Architecture map v1"); `scripts/architecture_vectors.py` generates the shared
//! vectors that this module and the Swift decoder must agree on. The analysis worker
//! (SM04) and the publication store (SM05) consume it.

pub mod cache;
pub mod canonical;
pub mod cargo;
pub mod catalog;
pub mod cloudflare;
pub mod compose;
pub mod decode;
pub mod dockerfile;
pub mod dockerimage;
pub mod entity_files;
pub mod evidence;
pub mod files;
pub mod full_tier;
pub mod grpc;
pub mod inventory;
pub mod jobs;
pub mod jvm;
pub mod kubernetes;
pub mod launch;
pub mod lexical;
pub mod model;
pub mod names;
pub mod nextjs;
pub mod nodehttp;
pub mod packages;
pub mod progress;
pub mod pyimports;
pub mod python;
pub mod regroup;
pub mod store;
pub mod structure;
pub mod supabase;
pub mod swift;
pub mod swiftrefs;
pub mod text;
pub mod validate;
pub mod watch;
pub mod webclient;
pub mod webimports;
pub mod worker;
pub mod yaml;

use std::fmt;

/// Stable rejection codes, identical in Rust and Swift.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Code {
    MalformedJson,
    TooLarge,
    UnknownField,
    DuplicateField,
    MissingField,
    InvalidValue,
    UnsupportedSchema,
    TooMany,
    InvalidIdentifier,
    InvalidPath,
    InvalidText,
    UnredactedCredential,
    LegacyArea,
    DuplicateIdentifier,
    NotCanonical,
    MixedVersions,
    DanglingReference,
    MissingEvidence,
    MissingContext,
    ContextMismatch,
    ContainmentCycle,
    MultipleContainers,
    OwnershipContainment,
    RepositoryEntity,
    IncompatibleConditions,
    TierViolation,
    DerivedIdMismatch,
    HashMismatch,
}

impl Code {
    pub fn as_str(self) -> &'static str {
        match self {
            Code::MalformedJson => "malformed_json",
            Code::TooLarge => "too_large",
            Code::UnknownField => "unknown_field",
            Code::DuplicateField => "duplicate_field",
            Code::MissingField => "missing_field",
            Code::InvalidValue => "invalid_value",
            Code::UnsupportedSchema => "unsupported_schema",
            Code::TooMany => "too_many",
            Code::InvalidIdentifier => "invalid_identifier",
            Code::InvalidPath => "invalid_path",
            Code::InvalidText => "invalid_text",
            Code::UnredactedCredential => "unredacted_credential",
            Code::LegacyArea => "legacy_area",
            Code::DuplicateIdentifier => "duplicate_identifier",
            Code::NotCanonical => "not_canonical",
            Code::MixedVersions => "mixed_versions",
            Code::DanglingReference => "dangling_reference",
            Code::MissingEvidence => "missing_evidence",
            Code::MissingContext => "missing_context",
            Code::ContextMismatch => "context_mismatch",
            Code::ContainmentCycle => "containment_cycle",
            Code::MultipleContainers => "multiple_containers",
            Code::OwnershipContainment => "ownership_containment",
            Code::RepositoryEntity => "repository_entity",
            Code::IncompatibleConditions => "incompatible_conditions",
            Code::TierViolation => "tier_violation",
            Code::DerivedIdMismatch => "derived_id_mismatch",
            Code::HashMismatch => "hash_mismatch",
        }
    }
}

/// A rejection with its stable code and a bounded, human-readable message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ArchitectureError {
    pub code: Code,
    pub message: String,
}

impl ArchitectureError {
    pub fn new(code: Code, message: impl Into<String>) -> Self {
        let mut message = message.into();
        if message.len() > 512 {
            let mut cut = 509;
            while !message.is_char_boundary(cut) {
                cut -= 1;
            }
            message.truncate(cut);
            message.push_str("...");
        }
        Self { code, message }
    }
}

impl fmt::Display for ArchitectureError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.code.as_str(), self.message)
    }
}

impl std::error::Error for ArchitectureError {}

pub(crate) fn fail<T>(code: Code, message: impl Into<String>) -> Result<T, ArchitectureError> {
    Err(ArchitectureError::new(code, message))
}

/// Clips untrusted text placed in diagnostics.
pub(crate) fn clip(value: &str) -> String {
    if value.len() <= 64 {
        return value.to_string();
    }
    let mut cut = 64;
    while !value.is_char_boundary(cut) {
        cut -= 1;
    }
    format!("{}…", &value[..cut])
}
