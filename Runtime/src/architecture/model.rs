//! Records of `architecture_map_v1` and their limits. `decode` builds them from a
//! checked JSON document; `canonical` writes them back.

pub const SCHEMA: &str = "atlas.architecture-publication";
pub const SCHEMA_VERSION: u64 = 1;
/// EN2: the newest schema version a reader accepts. A version 2 document may
/// carry fields and enumeration values this reader doesn't know: they're kept
/// (in its tree, `Publication::extended`) and counted in its hashes. Writers
/// still write version 1.
pub const MAX_SCHEMA_VERSION: u64 = 2;
pub const MAX_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_ENTITIES: usize = 50_000;
pub const MAX_RELATIONS: usize = 100_000;
pub const MAX_EVIDENCE: usize = 100_000;
pub const MAX_CONTEXTS: usize = 1_000;
pub const MAX_COVERAGE: usize = 10_000;
pub const MAX_OCCURRENCES: usize = 100_000;
pub const MAX_OWNED_PATHS: usize = 256;
pub const MAX_TOTAL_OWNED_PATHS: usize = 100_000;
pub const MAX_PROOF: usize = 64;
pub const MAX_CONDITIONS: usize = 16;
pub const MAX_NOTES: usize = 64;
pub const MAX_NOTE_EVIDENCE: usize = 16;
pub const MAX_ADAPTERS: usize = 64;
pub const MAX_INPUTS: usize = 64;
pub const MAX_PROFILES: usize = 16;
pub const MAX_RECORD_BYTES: usize = 256 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Tier {
    Structure,
    Full,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum EntityKind {
    Repository,
    SourceGroup,
    Application,
    Library,
    Component,
    Interface,
    Setting,
    Datastore,
    Channel,
    ExternalEndpoint,
    Ingress,
    BuildStep,
    /// EN2: a value of a newer schema (version 2), kept as written.
    Unknown(&'static str),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Family {
    Contains,
    Builds,
    Packages,
    Imports,
    References,
    Registers,
    Serves,
    Routes,
    ConfiguredEndpoint,
    Calls,
    Reads,
    Writes,
    Publishes,
    Receives,
    StartsAfter,
    Launches,
    Binds,
    /// EN2: a value of a newer schema (version 2), kept as written.
    Unknown(&'static str),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum ConditionKind {
    EnvironmentEquals,
    ProfileActive,
    FeatureEnabled,
    TargetMatches,
    BuildScope,
    Expression,
    /// EN2: a value of a newer schema (version 2), kept as written.
    Unknown(&'static str),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum ContextKind {
    Compose,
    Kubernetes,
    Kustomize,
    Skaffold,
    Cargo,
    Swiftpm,
    Xcode,
    Npm,
    Python,
    Go,
    Dockerfile,
    Traefik,
    /// A Cloudflare Workers configuration (`wrangler.json`, `.jsonc`, `.toml`; SM24).
    Cloudflare,
    /// A Supabase project folder (`supabase/`; SM25).
    Supabase,
    /// EN2: a value of a newer schema (version 2), kept as written.
    Unknown(&'static str),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum CoverageStatus {
    Supported,
    Partial,
    Unsupported,
    Excluded,
    /// EN2: a value of a newer schema (version 2), kept as written.
    Unknown(&'static str),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum BasisKind {
    ImageRepository,
    Package,
    /// EN2: a value of a newer schema (version 2), kept as written.
    Unknown(&'static str),
}

macro_rules! names {
    ($ty:ty { $($variant:ident => $text:literal),+ $(,)? }) => {
        impl $ty {
            pub fn as_str(self) -> &'static str {
                match self { $(Self::$variant => $text),+ }
            }
            pub fn parse(text: &str) -> Option<Self> {
                match text { $($text => Some(Self::$variant),)+ _ => None }
            }
        }
    };
}

/// EN2: enumerations a version 2 document may extend.
macro_rules! open_names {
    ($ty:ty { $($variant:ident => $text:literal),+ $(,)? }) => {
        impl $ty {
            pub fn as_str(self) -> &'static str {
                match self { $(Self::$variant => $text,)+ Self::Unknown(text) => text }
            }
            /// A value this version knows.
            pub fn parse(text: &str) -> Option<Self> {
                match text { $($text => Some(Self::$variant),)+ _ => None }
            }
            /// A value this version knows, or (version 2) one it doesn't that
            /// is spelled like one (`unknown_value`).
            pub fn parse_open(text: &str) -> Option<Self> {
                Self::parse(text).or_else(|| unknown_value(text).map(Self::Unknown))
            }
            pub fn is_known(self) -> bool {
                !matches!(self, Self::Unknown(_))
            }
        }
    };
}

/// EN2: distinct unknown values one document may use (both decoders).
pub const MAX_UNKNOWN_VALUES: usize = 256;
/// Distinct unknown values a process keeps (each is kept for its life, so
/// they stay `Copy`): a safeguard past which this reader refuses more.
const MAX_KEPT_UNKNOWN_VALUES: usize = 16_384;

thread_local! {
    /// The unknown values of the document being decoded.
    static DOCUMENT_UNKNOWN: std::cell::RefCell<std::collections::BTreeSet<&'static str>> =
        const { std::cell::RefCell::new(std::collections::BTreeSet::new()) };
}

/// Starts counting a document's unknown values.
pub fn begin_document() {
    DOCUMENT_UNKNOWN.with(|seen| seen.borrow_mut().clear());
}

/// EN2: an enumeration value a newer schema added, kept once a process: a
/// lowercase identifier (`[a-z][a-z0-9_]*`, at most 64 bytes); None for any
/// other text, or past `MAX_UNKNOWN_VALUES` in the document being decoded.
pub fn unknown_value(text: &str) -> Option<&'static str> {
    let kept = keep_unknown(text)?;
    DOCUMENT_UNKNOWN.with(|seen| {
        let mut seen = seen.borrow_mut();
        seen.insert(kept);
        (seen.len() <= MAX_UNKNOWN_VALUES).then_some(kept)
    })
}

/// EN2: a lowercase identifier (`[a-z][a-z0-9_]{0,63}`): how a newer
/// schema's values and every version 2 key are spelled.
pub fn unknown_spelling(text: &str) -> Option<&str> {
    let bytes = text.as_bytes();
    (!bytes.is_empty()
        && bytes.len() <= 64
        && bytes[0].is_ascii_lowercase()
        && bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'_'))
    .then_some(text)
}

fn keep_unknown(text: &str) -> Option<&'static str> {
    use std::collections::BTreeSet;
    use std::sync::Mutex;
    static VALUES: Mutex<BTreeSet<&'static str>> = Mutex::new(BTreeSet::new());
    unknown_spelling(text)?;
    let mut values = VALUES.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(&known) = values.get(text) {
        return Some(known);
    }
    if values.len() >= MAX_KEPT_UNKNOWN_VALUES {
        return None;
    }
    let kept: &'static str = Box::leak(text.to_owned().into_boxed_str());
    values.insert(kept);
    Some(kept)
}

names!(Tier { Structure => "structure", Full => "full" });
open_names!(EntityKind {
    Repository => "repository", SourceGroup => "source_group", Application => "application", Library => "library",
    Component => "component", Interface => "interface", Setting => "setting", Datastore => "datastore",
    Channel => "channel", ExternalEndpoint => "external_endpoint", Ingress => "ingress", BuildStep => "build_step",
});
open_names!(Family {
    Contains => "contains", Builds => "builds", Packages => "packages", Imports => "imports", References => "references",
    Registers => "registers", Serves => "serves", Routes => "routes", ConfiguredEndpoint => "configured_endpoint",
    Calls => "calls", Reads => "reads", Writes => "writes", Publishes => "publishes", Receives => "receives",
    StartsAfter => "starts_after", Launches => "launches", Binds => "binds",
});
open_names!(ConditionKind {
    EnvironmentEquals => "environment_equals", ProfileActive => "profile_active", FeatureEnabled => "feature_enabled",
    TargetMatches => "target_matches", BuildScope => "build_scope", Expression => "expression",
});
open_names!(ContextKind {
    Compose => "compose", Kubernetes => "kubernetes", Kustomize => "kustomize", Skaffold => "skaffold", Cargo => "cargo",
    Swiftpm => "swiftpm", Xcode => "xcode", Npm => "npm", Python => "python", Go => "go", Dockerfile => "dockerfile",
    Traefik => "traefik", Cloudflare => "cloudflare", Supabase => "supabase",
});
open_names!(CoverageStatus { Supported => "supported", Partial => "partial", Unsupported => "unsupported", Excluded => "excluded" });
open_names!(BasisKind { ImageRepository => "image_repository", Package => "package" });

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Versioned {
    pub id: String,
    pub version: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProofStep {
    pub evidence_id: String,
    pub claim: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Basis {
    pub kind: BasisKind,
    pub key: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Technology {
    pub id: String,
    pub label: String,
    pub basis: Basis,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entity {
    pub id: String,
    pub kind: EntityKind,
    pub name: String,
    pub adapter: String,
    pub owned_paths: Vec<String>,
    pub proof: Vec<ProofStep>,
    pub evidence_count: u64,
    pub context_id: Option<String>,
    pub detail: Option<String>,
    pub reference: Option<String>,
    pub technology: Option<Technology>,
    pub unresolved: Option<String>,
    pub legacy_area_key: Option<String>,
    /// Only on `source_group`, both or neither (SM19): the admitted regular files
    /// under its owned paths, and those that are source code or declarations.
    pub file_count: Option<u64>,
    pub source_file_count: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Condition {
    pub kind: ConditionKind,
    pub subject: String,
    pub value: Option<String>,
    pub negated: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Relation {
    pub id: String,
    pub family: Family,
    pub source: String,
    pub target: String,
    pub adapter: String,
    pub proof: Vec<ProofStep>,
    pub evidence_count: u64,
    pub context_id: Option<String>,
    pub label: Option<String>,
    pub protocol: Option<String>,
    pub conditions: Vec<Condition>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Evidence {
    pub id: String,
    pub path: String,
    pub digest: String,
    pub start: u64,
    pub end: u64,
    pub line_start: u64,
    pub line_end: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Context {
    pub id: String,
    pub kind: ContextKind,
    pub name: String,
    pub adapter: String,
    pub inputs: Vec<String>,
    pub is_default: bool,
    pub profiles: Vec<String>,
    pub parent_id: Option<String>,
    pub instantiated_by: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Note {
    pub code: String,
    pub message: String,
    pub path: Option<String>,
    pub subject_id: Option<String>,
    pub evidence_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Coverage {
    pub id: String,
    pub entity_id: String,
    pub adapter: String,
    pub status: CoverageStatus,
    pub declarations: u64,
    pub relations: u64,
    pub notes: Vec<Note>,
    pub omitted_notes: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Occurrence {
    pub id: String,
    pub entity_id: String,
    pub context_id: String,
    pub parent_entity_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Publication {
    pub schema: String,
    pub schema_version: u64,
    pub project_id: String,
    pub generation: u64,
    pub tier: Tier,
    pub profile: Versioned,
    pub input_fingerprint: String,
    pub semantic_revision: String,
    pub publication_id: String,
    pub adapters: Vec<Versioned>,
    pub entities: Vec<Entity>,
    pub relations: Vec<Relation>,
    pub evidence: Vec<Evidence>,
    pub contexts: Vec<Context>,
    pub coverage: Vec<Coverage>,
    pub occurrences: Vec<Occurrence>,
    /// EN2: a version 2 document's own tree, fields and values this reader
    /// doesn't know included: its hashes and canonical bytes come from it.
    /// None for version 1 (and for every publication this runtime makes).
    pub extended: Option<std::sync::Arc<serde_json::Value>>,
}
