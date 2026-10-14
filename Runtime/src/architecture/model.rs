//! Records of `architecture_map_v1` and their limits. `decode` builds them from a
//! checked JSON document; `canonical` writes them back.

pub const SCHEMA: &str = "atlas.architecture-publication";
pub const SCHEMA_VERSION: u64 = 1;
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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum ConditionKind {
    EnvironmentEquals,
    ProfileActive,
    FeatureEnabled,
    TargetMatches,
    BuildScope,
    Expression,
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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum CoverageStatus {
    Supported,
    Partial,
    Unsupported,
    Excluded,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum BasisKind {
    ImageRepository,
    Package,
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

names!(Tier { Structure => "structure", Full => "full" });
names!(EntityKind {
    Repository => "repository", SourceGroup => "source_group", Application => "application", Library => "library",
    Component => "component", Interface => "interface", Setting => "setting", Datastore => "datastore",
    Channel => "channel", ExternalEndpoint => "external_endpoint", Ingress => "ingress", BuildStep => "build_step",
});
names!(Family {
    Contains => "contains", Builds => "builds", Packages => "packages", Imports => "imports", References => "references",
    Registers => "registers", Serves => "serves", Routes => "routes", ConfiguredEndpoint => "configured_endpoint",
    Calls => "calls", Reads => "reads", Writes => "writes", Publishes => "publishes", Receives => "receives",
    StartsAfter => "starts_after", Launches => "launches", Binds => "binds",
});
names!(ConditionKind {
    EnvironmentEquals => "environment_equals", ProfileActive => "profile_active", FeatureEnabled => "feature_enabled",
    TargetMatches => "target_matches", BuildScope => "build_scope", Expression => "expression",
});
names!(ContextKind {
    Compose => "compose", Kubernetes => "kubernetes", Kustomize => "kustomize", Skaffold => "skaffold", Cargo => "cargo",
    Swiftpm => "swiftpm", Xcode => "xcode", Npm => "npm", Python => "python", Go => "go", Dockerfile => "dockerfile",
    Traefik => "traefik", Cloudflare => "cloudflare", Supabase => "supabase",
});
names!(CoverageStatus { Supported => "supported", Partial => "partial", Unsupported => "unsupported", Excluded => "excluded" });
names!(BasisKind { ImageRepository => "image_repository", Package => "package" });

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
}
