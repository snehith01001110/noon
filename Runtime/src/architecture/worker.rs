//! `atlas-runtime analyze`: the one-shot analysis worker (SM04). It reads one JSON
//! line, captures the inventory, writes each tier's publication file and prints one
//! status line per tier. The parent owns the process group, enforces the deadline
//! and re-checks the repository; the worker keeps no wall-clock budget of its own,
//! so its output depends only on repository bytes and the profile.

use super::canonical;
use super::files;
use super::inventory::{self, Inventory, Limits};
use super::model::*;
use super::packages::{Budget, Declarations};
use super::text::{check_text, encode_path, redact, sanitize_text, thousands};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::io::{BufRead, Read, Write};
use std::path::PathBuf;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct ProfileInput {
    pub id: String,
    pub version: u64,
    /// Explicit bounds, only for the `measure` profile (SM27's measurement
    /// script runs the worker directly; the runtime never sends it).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limits: Option<LimitsInput>,
}

/// The `measure` profile's bounds.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct LimitsInput {
    pub max_files: usize,
    pub max_kept_file_bytes: u64,
    pub max_kept_bytes: u64,
}

/// The single stdin line.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Input {
    pub project_id: String,
    pub generation: u64,
    /// A UUID for this run; it names the staging file the runtime promotes.
    pub run_id: String,
    /// The project's display name, used for the repository entity.
    pub name: String,
    pub repository_identity: crate::repository_identity::Repository,
    pub profile: ProfileInput,
    pub output_dir: PathBuf,
    pub cache_dir: PathBuf,
    pub deadline_ms: u64,
    /// P0.13: the last map's capture, for a run the runtime started on its own:
    /// when the repository's stamps and the analysis are unchanged, the worker
    /// stops at once with `unchanged`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected: Option<Expected>,
}

/// What the last map was made from (P0.13).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Expected {
    pub stamps_sha256: String,
    pub analysis: String,
}

#[derive(Debug, Default, Serialize, Deserialize, PartialEq, Eq, Clone)]
#[serde(deny_unknown_fields)]
pub struct StatusStats {
    pub files: usize,
    pub regular: usize,
    pub kept_files: usize,
    pub kept_bytes: u64,
    pub not_kept: usize,
    pub oversized: usize,
    pub symlinks: usize,
    pub gitlinks: usize,
    pub other: usize,
}

/// One stdout line per tier. `status` is `ok`, `repository_changing`,
/// `too_many_files` or (P0.13, the only line) `unchanged`; the remaining
/// fields are present only for `ok`.
#[derive(Debug, Serialize, Deserialize, PartialEq, Eq, Clone)]
#[serde(deny_unknown_fields)]
pub struct Status {
    pub tier: String,
    pub status: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub output: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub index_sha256: Option<String>,
    /// P0.13: the capture's stamps and the repository's attributes file, and
    /// the analysis key of the worker that made the map, for the next check.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stamps_sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub analysis: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stats: Option<StatusStats>,
    /// The run's cost, on the full tier's line (SM27).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run: Option<RunCost>,
}

/// What a run took (SM27): wall time from the worker's start, and the peak
/// resident memory of the worker and of its Git children.
#[derive(Debug, Default, Serialize, Deserialize, PartialEq, Eq, Clone, Copy)]
#[serde(deny_unknown_fields)]
pub struct RunCost {
    pub milliseconds: u64,
    pub peak_memory_bytes: u64,
}

/// Peak resident memory of this process and of its reaped children, in bytes
/// (`ru_maxrss` is bytes on macOS).
fn peak_memory() -> u64 {
    let peak = |who| unsafe {
        let mut usage: libc::rusage = std::mem::zeroed();
        if libc::getrusage(who, &mut usage) == 0 {
            usage.ru_maxrss.max(0) as u64
        } else {
            0
        }
    };
    peak(libc::RUSAGE_SELF).max(peak(libc::RUSAGE_CHILDREN))
}

/// Version 2 (SM27): 256 MiB of text in all (was 25 MiB).
pub const DEFAULT_PROFILE: (&str, u64) = ("default", 2);
pub const STATUS_LIMIT: usize = 16 * 1024;
const INPUT_LIMIT: usize = 64 * 1024;

/// SM27's measurement profile: bounds given in the input.
pub const MEASURE_PROFILE: (&str, u64) = ("measure", 1);
/// SM27's "Read everything" profile, and its run deadline.
pub const EVERYTHING_PROFILE: (&str, u64) = ("everything", 1);
pub const EVERYTHING_DEADLINE: Duration = Duration::from_secs(120);

/// The analysis profile's admission bounds.
pub fn limits(profile: &ProfileInput) -> Result<Limits> {
    match ((profile.id.as_str(), profile.version), profile.limits) {
        (key, None) if key == DEFAULT_PROFILE => Ok(inventory::DEFAULT_LIMITS),
        (key, None) if key == EVERYTHING_PROFILE => Ok(inventory::EVERYTHING_LIMITS),
        (key, Some(given)) if key == MEASURE_PROFILE => Ok(Limits {
            max_files: given.max_files.clamp(1, 1_000_000),
            max_kept_file_bytes: given.max_kept_file_bytes.clamp(1, 64 * 1024 * 1024),
            max_kept_bytes: given.max_kept_bytes.clamp(1, 1024 * 1024 * 1024),
            max_hashed_file_bytes: inventory::DEFAULT_LIMITS.max_hashed_file_bytes,
        }),
        _ => bail!(
            "unknown analysis profile {} v{}",
            profile.id,
            profile.version
        ),
    }
}

/// "a", "a and b", "a, b and c".
fn list(parts: &[String]) -> String {
    match parts {
        [] => String::new(),
        [one] => one.clone(),
        [rest @ .., last] => format!("{} and {last}", rest.join(", ")),
    }
}

/// Debug-only failure hooks for the runtime's ownership tests.
fn hook(stage: &str) {
    #[cfg(debug_assertions)]
    if let Ok(hook) = std::env::var("ATLAS_ARCHITECTURE_WORKER_HOOK") {
        match (hook.as_str(), stage) {
            ("abort", "start") => std::process::abort(),
            ("hang", "start") => loop {
                std::thread::sleep(Duration::from_secs(3600));
            },
            ("allocate", "start") => {
                // An allocation the system refuses ends the process like an OOM kill.
                let size = isize::MAX as usize / 2;
                let layout = std::alloc::Layout::from_size_align(size, 8).unwrap();
                let pointer = unsafe { std::alloc::alloc(layout) };
                if pointer.is_null() {
                    std::alloc::handle_alloc_error(layout);
                }
            }
            ("partial", "written") => std::process::abort(),
            // Dies after the structure tier is complete, before the full tier.
            ("structure-only", "structure") => std::process::abort(),
            // Holds the full tier back after the structure tier is out (SF1), for
            // `ATLAS_ARCHITECTURE_FULL_DELAY_MS` (default 3 s).
            ("slow-full", "structure") => {
                let ms = std::env::var("ATLAS_ARCHITECTURE_FULL_DELAY_MS")
                    .ok()
                    .and_then(|v| v.parse::<u64>().ok())
                    .unwrap_or(3_000);
                std::thread::sleep(Duration::from_millis(ms.min(60_000)));
            }
            ("malformed", "start") => {
                println!("{{\"tier\":\"structure\",\"status\":");
                std::process::exit(0);
            }
            _ => {}
        }
    }
    let _ = stage;
}

pub fn run() -> Result<()> {
    let mut line = Vec::new();
    std::io::stdin()
        .lock()
        .take(INPUT_LIMIT as u64 + 1)
        .read_until(b'\n', &mut line)?;
    if line.len() > INPUT_LIMIT {
        bail!("analysis input exceeds 64 KiB");
    }
    let input: Input = serde_json::from_slice(&line).context("invalid analysis input")?;
    // P0.5: a panic reports only where it happened. Its message can quote the
    // repository's text (a string slice's bounds name the characters), and
    // stderr reaches the runtime's log.
    std::panic::set_hook(Box::new(|info| {
        let place = info
            .location()
            .map(|l| format!("{}:{}", l.file(), l.line()))
            .unwrap_or_else(|| "an unknown place".into());
        let thread = std::thread::current();
        eprintln!(
            "analysis panicked at {place} (thread {})",
            thread.name().unwrap_or("unnamed")
        );
    }));
    // The runtime holds stdin open for the life of the run. End of input means the
    // runtime is gone, so stop at once; Git children share this process group.
    crate::inspection::share_caller_group();
    std::thread::Builder::new()
        .name("atlas-analyze-lifeline".into())
        .spawn(|| {
            let mut byte = [0u8; 1];
            loop {
                match std::io::stdin().read(&mut byte) {
                    Ok(0) | Err(_) => unsafe { libc::_exit(75) },
                    Ok(_) => {}
                }
            }
        })?;
    hook("start");
    let started = Instant::now();
    let deadline = started + Duration::from_millis(input.deadline_ms.clamp(1_000, 600_000));
    let limits = limits(&input.profile)?;
    if !super::text::is_uuid(&input.project_id)
        || !super::text::is_uuid(&input.run_id)
        || !input.output_dir.is_absolute()
        || !input.cache_dir.is_absolute()
    {
        bail!("analysis input has an invalid project or directory");
    }
    input.repository_identity.validate_until(deadline)?;
    let output = files::private_directory(&input.output_dir)?;
    files::sweep_temporaries(&output)?;
    // Adapters (SM06+) read and fill the extraction cache; it is trimmed after each run.
    let cache = super::cache::Cache::open(&input.cache_dir, super::cache::DEFAULT_BUDGET)?;
    let git = inventory::reader(
        input.repository_identity.root(),
        input.repository_identity.common(),
        deadline,
    )?;
    // P0.8: progress lines go out beside the status lines, each written whole.
    super::progress::start();
    super::progress::set(super::progress::Phase::Listing);
    let emit = |line: &str| -> Result<()> {
        let mut stdout = std::io::stdout().lock();
        writeln!(stdout, "{line}")?;
        stdout.flush()?;
        Ok(())
    };
    // P0.13: a run the runtime started on its own stops here when nothing the
    // last map was made from changed: the listing and every stamp (no file
    // read) and the analysis itself.
    // Read before the capture: an attributes change during it only makes the
    // next check analyze again.
    let attributes = attributes_digest(input.repository_identity.common());
    if let Some(expected) = &input.expected {
        let current = inventory::quick_stamps(&git, &git.root, limits)
            .ok()
            .map(|stamps| checked_digest(&stamps, &attributes));
        if expected.analysis == analysis_key()
            && current.as_deref() == Some(expected.stamps_sha256.as_str())
        {
            let status = Status {
                tier: Tier::Structure.as_str().into(),
                status: "unchanged".into(),
                output: None,
                sha256: None,
                head: None,
                index_sha256: None,
                stamps_sha256: None,
                analysis: None,
                stats: None,
                run: None,
            };
            emit(&serde_json::to_string(&status)?)?;
            return Ok(());
        }
    }
    let inventory = match inventory::capture(&git, &git.root, limits, &mut inventory::capture_pause)
    {
        Ok(inventory) => inventory,
        Err(error)
            if error.downcast_ref::<inventory::Changing>().is_some()
                || error.downcast_ref::<inventory::TooManyFiles>().is_some() =>
        {
            let changing = error.downcast_ref::<inventory::Changing>().is_some();
            let status = Status {
                tier: Tier::Structure.as_str().into(),
                status: if changing {
                    "repository_changing"
                } else {
                    "too_many_files"
                }
                .into(),
                output: None,
                sha256: None,
                head: None,
                index_sha256: None,
                stamps_sha256: None,
                analysis: None,
                stats: None,
                run: None,
            };
            emit(&serde_json::to_string(&status)?)?;
            return Ok(());
        }
        Err(error) => return Err(error),
    };
    super::progress::set(super::progress::Phase::Structure);
    let publication = structure_publication(&input, &inventory, limits)?;
    super::validate::validate(&publication)
        .map_err(|error| anyhow::anyhow!("worker produced an invalid publication: {error}"))?;
    // Only the runtime gives a publication its final name, after verifying it.
    let name = files::pending_name(input.generation, &input.run_id);
    let sha256 = files::write(
        &output,
        &name,
        &super::validate::encode_publication(&publication),
    )?;
    hook("written");
    cache.trim()?;
    let s = inventory.stats;
    let status = |tier: Tier, name: String, sha256: String| Status {
        tier: tier.as_str().into(),
        status: "ok".into(),
        output: Some(name),
        sha256: Some(sha256),
        head: Some(inventory.head.clone()),
        index_sha256: Some(inventory.index_sha256.clone()),
        stamps_sha256: Some(checked_digest(&inventory.stamps_sha256, &attributes)),
        analysis: Some(analysis_key()),
        stats: Some(StatusStats {
            files: s.files,
            regular: s.regular,
            kept_files: s.kept_files,
            kept_bytes: s.kept_bytes,
            not_kept: s.not_kept,
            oversized: s.oversized,
            symlinks: s.symlinks,
            gitlinks: s.gitlinks,
            other: s.other,
        }),
        run: None,
    };
    // Two lines share the 16 KiB status budget; each is far smaller.
    let line = serde_json::to_string(&status(Tier::Structure, name, sha256))?;
    if line.len() >= STATUS_LIMIT / 2 {
        bail!("status line exceeds 8 KiB");
    }
    emit(&line)?;
    super::progress::set(super::progress::Phase::Connections);
    hook("structure");
    // The full tier: the structure tier plus deployment declarations (SM10.1).
    let full = full_publication(&inventory, &publication)?;
    super::validate::validate(&full)
        .map_err(|error| anyhow::anyhow!("worker produced an invalid full publication: {error}"))?;
    let name = files::pending_tier_name(input.generation, &input.run_id, Tier::Full);
    let sha256 = files::write(&output, &name, &super::validate::encode_publication(&full))?;
    let mut full_status = status(Tier::Full, name, sha256);
    full_status.run = Some(RunCost {
        milliseconds: started.elapsed().as_millis() as u64,
        peak_memory_bytes: peak_memory(),
    });
    let line = serde_json::to_string(&full_status)?;
    if line.len() >= STATUS_LIMIT / 2 {
        bail!("status line exceeds 8 KiB");
    }
    emit(&line)?;
    Ok(())
}

/// The full tier (SM10+): every structure record plus deployment declarations
/// (Compose, SM10) and code-level declarations (FastAPI and settings, SM11).
/// If they make the publication invalid, exceed a decode limit or the 48 MiB
/// budget, it is published with less (without the code level, then without
/// deployments) and says why.
/// Canonical bytes a set of declarations adds to a publication.
fn spent(set: &super::packages::Declarations) -> usize {
    set.entities
        .iter()
        .map(|e| canonical::entity(e, true).bytes().len())
        .chain(
            set.relations
                .iter()
                .map(|r| canonical::relation(r, true).bytes().len()),
        )
        .chain(
            set.evidence
                .iter()
                .map(|e| canonical::evidence(e).bytes().len()),
        )
        .sum()
}

#[cfg(test)]
thread_local! {
    /// FU1: a unit test's panic hook (the environment's is process-wide, and
    /// tests run in parallel).
    static TEST_PANIC: std::cell::RefCell<Option<String>> = const { std::cell::RefCell::new(None) };
}

/// P0.5: runs one step of the analysis; `None` when it panicked, so the
/// caller leaves that step's part of the map out instead of failing the run.
/// Adapters only read the inventory and what earlier steps returned (callers
/// hand fallible in-place steps a copy), so nothing shared is left half
/// updated (the web parse cache recovers a poisoned lock). The worker's panic
/// hook writes where it happened to stderr, which the runtime logs. Debug
/// runtimes panic on purpose for `ATLAS_ARCHITECTURE_WORKER_HOOK=panic:<id>`
/// when `id` is one of `ids`.
fn caught<T>(ids: &[&str], run: impl FnOnce() -> T) -> Option<T> {
    // A release runtime has no hooks (the build's only warning otherwise).
    #[cfg(not(any(test, debug_assertions)))]
    let _ = ids;
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        #[cfg(test)]
        if TEST_PANIC.with(|hook| hook.borrow().as_deref().is_some_and(|id| ids.contains(&id))) {
            panic!("a test panic");
        }
        #[cfg(debug_assertions)]
        if std::env::var("ATLAS_ARCHITECTURE_WORKER_HOOK")
            .ok()
            .and_then(|hook| hook.strip_prefix("panic:").map(str::to_owned))
            .is_some_and(|id| ids.contains(&id.as_str()))
        {
            panic!("a test panic");
        }
        run()
    }))
    .ok()
}

/// An adapter's declarations after it panicked: none, and an `adapter_failed`
/// note on each of its coverage records (`ids`).
fn failed_declarations(ids: &[&'static str], label: &str) -> super::packages::Declarations {
    let mut failed = super::packages::Declarations::default();
    for id in ids {
        failed.notes.entry(id).or_default().push(note(
            "adapter_failed",
            format!(
                "The {label} analysis stopped unexpectedly, so its part of the map isn't shown."
            ),
        ));
    }
    failed
}

/// P0.5: runs one adapter (`caught`); a panic costs its part of the map.
fn guarded(
    ids: &[&'static str],
    label: &str,
    run: impl FnOnce() -> super::packages::Declarations,
) -> super::packages::Declarations {
    caught(ids, run).unwrap_or_else(|| failed_declarations(ids, label))
}

pub fn full_publication(inventory: &Inventory, structure: &Publication) -> Result<Publication> {
    let size = super::validate::encode_publication(structure).len();
    let mut budget = Budget {
        entities: MAX_ENTITIES.saturating_sub(structure.entities.len()),
        relations: MAX_RELATIONS.saturating_sub(structure.relations.len()),
        bytes: PUBLICATION_BUDGET.saturating_sub(size + 1024 * 1024),
    };
    let mut c = Run {
        inventory,
        structure,
        deployment: Declarations::default(),
        images: Vec::new(),
        workloads: Vec::new(),
        known: Vec::new(),
        code: Vec::new(),
        owners: Vec::new(),
        imports: Vec::new(),
    };
    let mut layer = Layer::Deployment;
    for adapter in &FULL_TIER {
        if adapter.layer != layer {
            c.begin(adapter.layer);
            layer = adapter.layer;
        }
        let ids: Vec<&'static str> = adapter.versions.iter().map(|(id, _)| *id).collect();
        let found = guarded(&ids, adapter.label, || (adapter.run)(&mut c, budget));
        // Each adapter has what the ones before it left (the sum of records
        // and bytes is the same in any grouping).
        budget = Budget {
            entities: budget.entities.saturating_sub(found.entities.len()),
            relations: budget.relations.saturating_sub(found.relations.len()),
            bytes: budget.bytes.saturating_sub(spent(&found)),
        };
        match adapter.layer {
            Layer::Deployment => merge(&mut c.deployment, found),
            Layer::Code => c.code.push((adapter.versions, adapter.owns, found)),
            Layer::Imports => c.imports.push(found),
        }
    }
    let problem = |full: &Publication| {
        super::validate::validate(full)
            .err()
            .map(|e| e.to_string())
            .or_else(|| super::validate::exceeds_limits(full))
            .or_else(|| {
                let size = super::validate::encode_publication(full).len();
                (size > PUBLICATION_BUDGET)
                    .then(|| format!("the publication would be {size} bytes"))
            })
    };
    let code = c.code.into_iter().map(|(_, _, set)| set).collect();
    Ok(layered(structure, c.deployment, code, c.imports, &problem))
}

/// EN3: which of `layered`'s layers an adapter's declarations are in, in table
/// order; when the full tier is too large, `layered` drops them in reverse
/// (imports first, then code, then deployment).
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
enum Layer {
    Deployment,
    Code,
    Imports,
}

/// Coverage records' adapters, with their versions.
type Versions = &'static [(&'static str, u64)];

/// EN3: one adapter of the full tier.
struct Adapter {
    /// Its coverage records' adapters, with their versions.
    versions: Versions,
    /// What its failure note calls it.
    label: &'static str,
    layer: Layer,
    /// Its entities own files for the import adapters.
    owns: bool,
    run: fn(&mut Run<'_>, Budget) -> Declarations,
}

/// EN3: what the full tier's adapters read besides the inventory: the
/// structure tier, and what earlier adapters returned or handed on.
struct Run<'a> {
    inventory: &'a Inventory,
    structure: &'a Publication,
    /// The deployment layer so far, merged.
    deployment: Declarations,
    /// Compose's analyzed service images (SM10.2).
    images: Vec<super::compose::ServiceImage>,
    /// Kubernetes workloads (SM16.1).
    workloads: Vec<super::packages::WorkloadFact>,
    /// The structure and deployment entities, from the code layer on.
    known: Vec<Entity>,
    /// The code layer so far: (its adapters, whether they own files, their
    /// declarations).
    code: Vec<(Versions, bool, Declarations)>,
    /// Who owns files for the import adapters: `known`, then each owning
    /// code adapter's entities.
    owners: Vec<Entity>,
    imports: Vec<Declarations>,
}

impl Run<'_> {
    /// What a layer reads, made as it starts.
    fn begin(&mut self, layer: Layer) {
        match layer {
            Layer::Deployment => {}
            Layer::Code => {
                self.known = self
                    .structure
                    .entities
                    .iter()
                    .chain(self.deployment.entities.iter())
                    .cloned()
                    .collect();
            }
            Layer::Imports => {
                self.owners = self
                    .known
                    .iter()
                    .chain(
                        self.code
                            .iter()
                            .filter(|(_, owns, _)| *owns)
                            .flat_map(|(_, _, set)| set.entities.iter()),
                    )
                    .cloned()
                    .collect();
            }
        }
    }

    /// The declarations of the code adapter with `adapter` among its ids
    /// (None before it runs).
    fn code_of(&self, adapter: &str) -> Option<&Declarations> {
        self.code
            .iter()
            .find(|(versions, _, _)| versions.iter().any(|(id, _)| *id == adapter))
            .map(|(_, _, set)| set)
    }
}

/// EN3: the full tier's adapters, in the order they spend its budget.
const FULL_TIER: [Adapter; 14] = [
    Adapter {
        versions: &[(super::compose::ADAPTER, super::compose::VERSION)],
        label: "Compose",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| {
            let mut found = super::compose::declarations(c.inventory, budget);
            c.images = std::mem::take(&mut found.images);
            found
        },
    },
    // SM16.1: Skaffold, Kustomize and Kubernetes objects join the deployment set.
    Adapter {
        versions: &[(super::kubernetes::ADAPTER, super::kubernetes::VERSION)],
        label: "Kubernetes",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| {
            let mut found = super::kubernetes::declarations(c.inventory, budget);
            c.workloads = std::mem::take(&mut found.workloads);
            // A Compose default keeps the map opening there.
            if c.deployment.contexts.iter().any(|x| x.is_default) {
                for context in &mut found.contexts {
                    context.is_default = false;
                }
            }
            found
        },
    },
    // SM24: Cloudflare Workers.
    Adapter {
        versions: &[(super::cloudflare::ADAPTER, super::cloudflare::VERSION)],
        label: "Cloudflare",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| super::cloudflare::declarations(c.inventory, budget),
    },
    // SM25: Dockerfiles that no Compose service or Skaffold artifact builds.
    Adapter {
        versions: &[(super::dockerimage::ADAPTER, super::dockerimage::VERSION)],
        label: "Dockerfile",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| {
            let built = std::mem::take(&mut c.deployment.built_dockerfiles);
            let image_dirs = std::mem::take(&mut c.deployment.image_dirs);
            super::dockerimage::declarations(
                c.inventory,
                budget,
                &built,
                &image_dirs,
                &c.structure.entities,
            )
        },
    },
    // SM25: Supabase projects (functions, the Postgres they use).
    Adapter {
        versions: &[(super::supabase::ADAPTER, super::supabase::VERSION)],
        label: "Supabase",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| super::supabase::declarations(c.inventory, budget),
    },
    Adapter {
        versions: &[
            (super::python::FASTAPI, super::python::VERSION),
            (super::python::BINDING, super::python::VERSION),
        ],
        label: "Python web",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| super::python::declarations(c.inventory, budget, &c.known, &c.images),
    },
    Adapter {
        versions: &[(super::nextjs::ADAPTER, super::nextjs::VERSION)],
        label: "Next.js",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| super::nextjs::declarations(c.inventory, budget, &c.structure.entities),
    },
    Adapter {
        versions: &[
            (super::nodehttp::EXPRESS, super::nodehttp::VERSION),
            (super::nodehttp::FASTIFY, super::nodehttp::VERSION),
        ],
        label: "Express and Fastify",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| super::nodehttp::declarations(c.inventory, budget, &c.structure.entities),
    },
    Adapter {
        versions: &[(super::webclient::ADAPTER, super::webclient::VERSION)],
        label: "OpenAPI client",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| {
            let none = Declarations::default();
            let python = c.code_of(super::python::FASTAPI).unwrap_or(&none);
            super::webclient::declarations(c.inventory, budget, &c.known, &c.images, python)
        },
    },
    Adapter {
        versions: &[(super::launch::ADAPTER, super::launch::VERSION)],
        label: "process launch",
        layer: Layer::Code,
        owns: false,
        run: |c, budget| super::launch::declarations(c.inventory, budget, c.structure),
    },
    Adapter {
        versions: &[(super::grpc::ADAPTER, super::grpc::VERSION)],
        label: "gRPC",
        layer: Layer::Code,
        owns: false,
        run: |c, budget| super::grpc::declarations(c.inventory, budget, &c.known, &c.workloads),
    },
    // Imports join each file's owner among every entity published so far.
    Adapter {
        versions: &[(super::webimports::ADAPTER, super::webimports::VERSION)],
        label: "web import",
        layer: Layer::Imports,
        owns: false,
        run: |c, budget| super::webimports::declarations(c.inventory, budget, &c.owners),
    },
    // SM22: Python imports.
    Adapter {
        versions: &[(super::pyimports::ADAPTER, super::pyimports::VERSION)],
        label: "Python import",
        layer: Layer::Imports,
        owns: false,
        run: |c, budget| super::pyimports::declarations(c.inventory, budget, &c.owners),
    },
    // SM23: Swift type references inside one module.
    Adapter {
        versions: &[(super::swiftrefs::ADAPTER, super::swiftrefs::VERSION)],
        label: "Swift type reference",
        layer: Layer::Imports,
        owns: false,
        run: |c, budget| super::swiftrefs::declarations(c.inventory, budget, &c.owners),
    },
];

/// The full tier from its layers, leaving layers out while `problem` names a
/// reason the publication can't be published: imports and type references
/// first (the most numerous records), then code-level declarations, then
/// deployment declarations. P0.4: every adapter a layer that goes had
/// declarations or notes in gets an `analysis_budget` note, a status-line
/// sentence, so the map says it's partial and why whichever layer goes.
fn layered(
    structure: &Publication,
    deployment: super::packages::Declarations,
    code: Vec<super::packages::Declarations>,
    imports: Vec<super::packages::Declarations>,
    problem: &dyn Fn(&Publication) -> Option<String>,
) -> Publication {
    let present = |sets: &[super::packages::Declarations]| -> Vec<&'static str> {
        let mut ids: BTreeSet<&'static str> = BTreeSet::new();
        for set in sets {
            ids.extend(set.counts.keys().copied());
            ids.extend(set.notes.keys().copied());
        }
        ids.into_iter().collect()
    };
    let import_ids = present(&imports);
    let code_ids = present(&code);
    let deployment_ids = present(std::slice::from_ref(&deployment));
    let mut sets = vec![deployment.clone()];
    sets.extend(code.iter().cloned());
    sets.extend(imports);
    let full = extend(structure, sets, Vec::new());
    let Some(reason) = problem(&full) else {
        return full;
    };
    let left_out = |ids: &[&'static str], what: &str| -> Vec<(&'static str, String)> {
        ids.iter()
            .map(|id| {
                (
                    *id,
                    format!("{what} aren't shown because the map would be too large ({reason})."),
                )
            })
            .collect()
    };
    let mut omitted = left_out(&import_ids, "Imports");
    let mut sets = vec![deployment.clone()];
    sets.extend(code);
    let without_imports = extend(structure, sets, omitted.clone());
    if problem(&without_imports).is_none() {
        return without_imports;
    }
    omitted.extend(left_out(&code_ids, "Code-level declarations"));
    let without_code = extend(structure, vec![deployment], omitted.clone());
    if problem(&without_code).is_none() {
        return without_code;
    }
    omitted.extend(left_out(&deployment_ids, "Deployment declarations"));
    extend(structure, Vec::new(), omitted)
}

/// Appends one adapter's declarations to another set (distinct adapters, so
/// record IDs never collide; shared evidence is deduplicated by `extend`).
fn merge(into: &mut super::packages::Declarations, from: super::packages::Declarations) {
    into.entities.extend(from.entities);
    into.relations.extend(from.relations);
    into.evidence.extend(from.evidence);
    into.contexts.extend(from.contexts);
    into.occurrences.extend(from.occurrences);
    for (adapter, notes) in from.notes {
        into.notes.entry(adapter).or_default().extend(notes);
    }
    for (adapter, n) in from.omitted_notes {
        *into.omitted_notes.entry(adapter).or_default() += n;
    }
    into.counts.extend(from.counts);
    into.built_dockerfiles.extend(from.built_dockerfiles);
    into.image_dirs.extend(from.image_dirs);
}

/// Canonical note order: (code, message, path, subject_id), absent first; deduplicated.
fn sort_notes(notes: &mut Vec<Note>) {
    notes.sort_by(|a, b| {
        let key = |n: &Note| {
            (
                n.code.clone().into_bytes(),
                n.message.clone().into_bytes(),
                n.path.clone(),
                n.subject_id.clone(),
            )
        };
        key(a).cmp(&key(b))
    });
    notes.dedup();
}

/// The structure publication as the full tier, with each set of declarations
/// added under its adapters' coverage records, and an optional `(adapter,
/// reason)` note for what was left out.
/// The full tier's adapters and their versions.
fn full_tier_versions() -> impl Iterator<Item = (&'static str, u64)> {
    FULL_TIER
        .iter()
        .flat_map(|adapter| adapter.versions.iter().copied())
}

/// P0.13 review: this executable's identity, so any change to the analysis
/// code (including one that bumped no adapter version, or a dependency) makes
/// a new key. The Mach-O LC_UUID the linker derives from the code, else a hash
/// of the executable's bytes.
pub(crate) fn build_id() -> String {
    static ID: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    ID.get_or_init(|| {
        let Ok(path) = std::env::current_exe() else {
            return "unknown".into();
        };
        let Ok(mut file) = std::fs::File::open(&path) else {
            return "unknown".into();
        };
        let mut head = vec![0u8; 256 * 1024];
        let n = std::io::Read::read(&mut file, &mut head).unwrap_or(0);
        head.truncate(n);
        if let Some(uuid) = macho_uuid(&head) {
            return format!(
                "uuid:{}",
                uuid.iter().map(|b| format!("{b:02x}")).collect::<String>()
            );
        }
        match std::fs::read(&path) {
            Ok(bytes) => format!(
                "sha256:{:x}",
                <sha2::Sha256 as sha2::Digest>::digest(&bytes)
            ),
            Err(_) => "unknown".into(),
        }
    })
    .clone()
}

/// The LC_UUID of a thin 64-bit Mach-O image, or of a universal binary's first
/// slice, from its first bytes.
fn macho_uuid(bytes: &[u8]) -> Option<[u8; 16]> {
    let u32_le = |at: usize| Some(u32::from_le_bytes(bytes.get(at..at + 4)?.try_into().ok()?));
    let u32_be = |at: usize| Some(u32::from_be_bytes(bytes.get(at..at + 4)?.try_into().ok()?));
    if u32_be(0)? == 0xcafe_babe {
        // A universal binary: the first slice's offset (fat_arch: cpu, subtype, offset…).
        let offset = u32_be(16)? as usize;
        return macho_uuid(bytes.get(offset..)?);
    }
    if u32_le(0)? != 0xfeed_facf {
        return None;
    }
    let commands = u32_le(16)? as usize;
    let mut at = 32;
    for _ in 0..commands.min(4096) {
        let (command, size) = (u32_le(at)?, u32_le(at + 4)? as usize);
        if command == 0x1b && size >= 24 {
            return bytes.get(at + 8..at + 24)?.try_into().ok();
        }
        if size < 8 {
            return None;
        }
        at += size;
    }
    None
}

/// P0.13 review: the repository's own `info/attributes` (it marks vendored and
/// generated code, SM21) is part of what a map was made from: its bytes, or
/// its absence.
fn attributes_digest(common: &std::path::Path) -> String {
    let path = common.join("info").join("attributes");
    match std::fs::symlink_metadata(&path) {
        Ok(meta) if meta.is_file() && meta.len() <= 1024 * 1024 => match std::fs::read(&path) {
            Ok(bytes) => format!(
                "sha256:{:x}",
                <sha2::Sha256 as sha2::Digest>::digest(&bytes)
            ),
            Err(_) => "unreadable".into(),
        },
        Ok(_) => "other".into(),
        Err(_) => "absent".into(),
    }
}

/// What a check compares: the stamps and the repository's attributes file.
fn checked_digest(stamps: &str, attributes: &str) -> String {
    let text = format!("{stamps}\0{attributes}");
    format!(
        "sha256:{:x}",
        <sha2::Sha256 as sha2::Digest>::digest(text.as_bytes())
    )
}

/// P0.13: names everything that decides what a map holds besides the
/// repository (the schema, the profile, every adapter's version and the
/// runtime's): a map made under another key is analyzed again, never kept as
/// current.
pub fn analysis_key() -> String {
    let mut text = format!(
        "schema {SCHEMA_VERSION}; runtime {} build {}; profile {} {}; structure {}; xcode {}; swiftpm {}; catalog {}",
        env!("CARGO_PKG_VERSION"),
        build_id(),
        EVERYTHING_PROFILE.0,
        EVERYTHING_PROFILE.1,
        super::structure::VERSION,
        super::swift::XCODE_VERSION,
        super::swift::SWIFTPM_VERSION,
        super::catalog::VERSION,
    );
    for (adapter, version) in full_tier_versions() {
        text.push_str(&format!("; {adapter} {version}"));
    }
    format!(
        "sha256:{:x}",
        <sha2::Sha256 as sha2::Digest>::digest(text.as_bytes())
    )
}

fn extend(
    structure: &Publication,
    sets: Vec<super::packages::Declarations>,
    omitted: Vec<(&'static str, String)>,
) -> Publication {
    let mut p = structure.clone();
    p.tier = Tier::Full;
    let versions = full_tier_versions();
    let mut known: std::collections::BTreeSet<String> =
        p.evidence.iter().map(|e| e.id.clone()).collect();
    let mut technology = false;
    let mut notes: BTreeMap<&'static str, Vec<Note>> = BTreeMap::new();
    let mut counts: BTreeMap<&'static str, (u64, u64)> = BTreeMap::new();
    let mut overflow: BTreeMap<&'static str, u64> = BTreeMap::new();
    for set in sets {
        for (adapter, list) in set.notes {
            notes.entry(adapter).or_default().extend(list);
        }
        for (adapter, count) in set.counts {
            counts.insert(adapter, count);
        }
        for (adapter, n) in set.omitted_notes {
            *overflow.entry(adapter).or_default() += n;
        }
        technology |= set.entities.iter().any(|e| e.technology.is_some());
        for evidence in set.evidence {
            if known.insert(evidence.id.clone()) {
                p.evidence.push(evidence);
            }
        }
        p.entities.extend(set.entities);
        p.relations.extend(set.relations);
        p.contexts.extend(set.contexts);
        p.occurrences.extend(set.occurrences);
    }
    for (adapter, reason) in omitted {
        notes.entry(adapter).or_default().push(note(
            "analysis_budget",
            super::packages::text(&reason, 512, "Declarations are not shown."),
        ));
    }
    for (adapter, version) in versions {
        let list = notes.remove(adapter).unwrap_or_default();
        let count = counts.get(adapter).copied();
        if count.is_none() && list.is_empty() {
            continue;
        }
        let mut list = list;
        sort_notes(&mut list);
        let omitted_notes = list.len().saturating_sub(MAX_NOTES) as u64
            + overflow.get(adapter).copied().unwrap_or(0);
        list.truncate(MAX_NOTES);
        let (declared, related) = count.unwrap_or((0, 0));
        let mut record = Coverage {
            id: String::new(),
            entity_id: REPOSITORY_ID.into(),
            adapter: adapter.into(),
            status: if list.is_empty() {
                CoverageStatus::Supported
            } else {
                CoverageStatus::Partial
            },
            declarations: declared,
            relations: related,
            notes: list,
            omitted_notes,
        };
        record.id = canonical::coverage_id(&record);
        p.coverage.push(record);
        p.adapters.push(Versioned {
            id: adapter.into(),
            version,
        });
    }
    if technology {
        p.adapters.push(Versioned {
            id: "catalog".into(),
            version: super::catalog::VERSION,
        });
    }
    p.entities
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    p.relations
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    p.evidence
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    p.contexts
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    p.occurrences
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    p.coverage
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    p.adapters
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    p.semantic_revision = canonical::semantic_revision(&p);
    p.publication_id = canonical::publication_id(&p);
    p
}

pub const REPOSITORY_ID: &str = "structure:cmVwb3NpdG9yeQ";

/// The structure tier's declaration adapters. With `structure` itself they are
/// every adapter whose records the structure tier publishes, so the records
/// `count_files` saw (WB0 lists files by the same set).
pub const DECLARATION_ADAPTERS: [&str; 5] = ["npm", "python", "cargo", "swiftpm", "xcode"];

fn repository_name(name: &str) -> String {
    let candidate = redact(&sanitize_text(name.as_bytes(), 256));
    if check_text(&candidate, 1, 256, "name").is_ok() {
        candidate
    } else {
        "Repository".into()
    }
}

fn note(code: &str, message: String) -> Note {
    Note {
        code: code.into(),
        message,
        path: None,
        subject_id: None,
        evidence_ids: Vec::new(),
    }
}

/// The structure tier as of SM04: the repository entity and inventory coverage.
/// SM06 adds source groups and declarations.
/// The structure tier. If declarations make the publication invalid, exceed a
/// decode limit or the 48 MiB budget, it is published without them and says why;
/// the repository's folders are always shown.
pub fn structure_publication(
    input: &Input,
    inventory: &Inventory,
    limits: Limits,
) -> Result<Publication> {
    let full = assemble(input, inventory, limits, true, None)?;
    let problem = super::validate::validate(&full)
        .err()
        .map(|e| e.to_string())
        .or_else(|| super::validate::exceeds_limits(&full))
        .or_else(|| {
            let size = super::validate::encode_publication(&full).len();
            (size > PUBLICATION_BUDGET).then(|| format!("the publication would be {size} bytes"))
        });
    match problem {
        None => Ok(full),
        Some(reason) => assemble(input, inventory, limits, false, Some(reason)),
    }
}

/// The languages that make up a real share of the repository's code but whose
/// connections the map doesn't draw (P0.4), as a status-line sentence: at least
/// 3 files and a tenth of the code files (by `structure::code_language`), not
/// counting minified, vendored or generated code, most files first, at most 4
/// named. `None` when every such language is mapped.
fn unmapped_languages(inventory: &Inventory) -> Option<String> {
    let mut files: BTreeMap<&'static str, (usize, bool)> = BTreeMap::new();
    let mut code = 0usize;
    for entry in &inventory.entries {
        if !matches!(entry.kind, inventory::Kind::Regular { .. })
            || inventory.peripheral.contains(&entry.path)
        {
            continue;
        }
        if let Some((language, mapped)) = super::structure::code_language(&entry.path) {
            code += 1;
            files.entry(language).or_insert((0, mapped)).0 += 1;
        }
    }
    let mut unmapped: Vec<(usize, &str)> = files
        .into_iter()
        .filter(|(_, (n, mapped))| !mapped && *n >= 3 && n * 10 >= code)
        .map(|(language, (n, _))| (n, language))
        .collect();
    if unmapped.is_empty() {
        return None;
    }
    unmapped.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(b.1)));
    let mut names: Vec<String> = unmapped
        .iter()
        .take(4)
        .map(|(_, l)| (*l).to_owned())
        .collect();
    if unmapped.len() > 4 {
        let rest = unmapped.len() - 4;
        names.push(format!(
            "{rest} other language{}",
            if rest == 1 { "" } else { "s" }
        ));
    }
    Some(format!(
        "Connections between files in {} aren't mapped yet; the map shows their folders and packages.",
        list(&names)
    ))
}

/// Unread mapped files named in the structure coverage (SM21).
const UNREAD_PATHS_SHOWN: usize = 16;

/// Canonical bytes allowed per tier (PROTOCOL "Worker files").
pub const PUBLICATION_BUDGET: usize = 48 * 1024 * 1024;

fn assemble(
    input: &Input,
    inventory: &Inventory,
    limits: Limits,
    with_declarations: bool,
    omitted: Option<String>,
) -> Result<Publication> {
    let profile = Versioned {
        id: input.profile.id.clone(),
        version: input.profile.version,
    };
    let repository = Entity {
        id: REPOSITORY_ID.into(),
        kind: EntityKind::Repository,
        name: repository_name(&input.name),
        adapter: "structure".into(),
        owned_paths: vec![String::new()],
        proof: Vec::new(),
        evidence_count: 0,
        context_id: None,
        detail: None,
        reference: None,
        technology: None,
        unresolved: None,
        legacy_area_key: None,
        file_count: None,
        source_file_count: None,
    };
    let s = inventory.stats;
    let mut notes = vec![note(
        "ignore_rule_repository_local",
        "Only the repository's own ignore rules apply; global and system excludes are not used."
            .into(),
    )];
    let count = |n: usize, one: &str, many: &str| {
        format!("{} {}", thousands(n), if n == 1 { one } else { many })
    };
    let excluded: Vec<String> = [
        (s.symlinks, "symbolic link", "symbolic links"),
        (
            s.gitlinks,
            "submodule or nested repository",
            "submodules or nested repositories",
        ),
        (s.other, "special file", "special files"),
        // P0.14: tracked, but outside this sparse checkout, so not on disk.
        (
            s.sparse,
            "file outside the sparse checkout",
            "files outside the sparse checkout",
        ),
    ]
    .into_iter()
    .filter(|(n, ..)| *n > 0)
    .map(|(n, one, many)| count(n, one, many))
    .collect();
    if !excluded.is_empty() {
        notes.push(note(
            "excluded_input",
            format!("Not analyzed: {}.", list(&excluded)),
        ));
    }
    // P0.12: past the file limit, the capture keeps the files that rank first.
    if s.unlisted > 0 {
        notes.push(note(
            "analysis_budget",
            format!(
                "{} of the repository's {} files aren't on the map: it holds {} files, build files and source code first.",
                thousands(s.unlisted),
                thousands(s.listed),
                thousands(limits.max_files)
            ),
        ));
    }
    if s.oversized > 0 {
        notes.push(note(
            "oversized_input",
            format!(
                "{} larger than {} MiB {} not read.",
                count(s.oversized, "file", "files"),
                limits.max_hashed_file_bytes >> 20,
                if s.oversized == 1 { "is" } else { "are" }
            ),
        ));
    }
    // Unread regular files (SM21). Those whose content the map would use make it
    // partial, and the note says why: over the per-file limit, or past the total.
    // Minified, bundled, vendored and generated code and everything else are
    // counted apart (oversized ones have their own note).
    let (mut over_file, mut over_total, mut unread_other) = (0usize, 0usize, 0usize);
    let mut unread: Vec<(&[u8], bool)> = Vec::new();
    let mut first_large: Option<&[u8]> = None;
    for entry in &inventory.entries {
        let inventory::Kind::Regular {
            size, oversized, ..
        } = entry.kind
        else {
            continue;
        };
        if inventory.kept.contains_key(&entry.path) {
            continue;
        }
        if inventory::content_is_mapped(&entry.path) && !inventory.peripheral.contains(&entry.path)
        {
            let large = oversized || size > limits.max_kept_file_bytes;
            if large {
                over_file += 1;
                first_large.get_or_insert(&entry.path);
            } else {
                over_total += 1;
            }
            if unread.len() < UNREAD_PATHS_SHOWN {
                unread.push((&entry.path, large));
            }
        } else if !oversized {
            unread_other += 1;
        }
    }
    let (per_file, in_all) = (
        limits.max_kept_file_bytes >> 20,
        limits.max_kept_bytes >> 20,
    );
    let display = |path: &[u8]| String::from_utf8_lossy(path).into_owned();
    let mut partial = Vec::new();
    if over_file > 0 {
        partial.push(match (over_file, first_large) {
            (1, Some(path)) => format!(
                "1 file over {per_file} MiB wasn't read ({}).",
                display(path)
            ),
            (n, _) => format!("{} files over {per_file} MiB weren't read.", thousands(n)),
        });
    }
    if over_total > 0 {
        partial.push(format!(
            "{} because the analysis reads at most {in_all} MiB in all.",
            count(over_total, "file wasn't read", "files weren't read")
        ));
    }
    if !partial.is_empty() {
        // Status-line text: the app shows it after "Partial map:".
        notes.push(note(
            "analysis_budget",
            super::packages::text(
                &partial.join(" "),
                512,
                "Some source, manifest or YAML files weren't read.",
            ),
        ));
        for (path, large) in &unread {
            let why = if *large {
                format!("over {per_file} MiB")
            } else {
                format!("past the {in_all} MiB in all")
            };
            notes.push(Note {
                code: "unread_mapped_file".into(),
                message: super::packages::text(
                    &format!("Not read ({why}): {}", display(path)),
                    512,
                    "Not read.",
                ),
                path: Some(encode_path(path)),
                subject_id: None,
                evidence_ids: Vec::new(),
            });
        }
    }
    if unread_other > 0 {
        notes.push(note(
            "unread_other",
            format!(
                "{} not read; the map does not use their content (images, fonts, data, lockfiles, and minified, vendored or generated code, for example).",
                count(unread_other, "other file is", "other files are")
            ),
        ));
    }
    // P0.5: the structure adapter's own steps are guarded too; a panic leaves
    // that step's part out with an `adapter_failed` sentence (status-line text).
    match caught(&["structure:languages"], || unmapped_languages(inventory)) {
        Some(Some(sentence)) => notes.push(note("connections_unmapped", sentence)),
        Some(None) => {}
        None => notes.push(note(
            "adapter_failed",
            "Counting the code's languages stopped unexpectedly, so languages whose connections aren't mapped aren't named.".into(),
        )),
    }
    if inventory.attributes_unread {
        notes.push(note(
            "attributes_unread",
            "The repository's Git attributes couldn't be read, so code they mark as vendored or generated counts as the project's.".into(),
        ));
    }
    if !partial.is_empty() || unread_other > 0 {
        notes.push(note(
            "analysis_limits",
            format!(
                "The analysis reads at most {per_file} MiB per file and {in_all} MiB in all: build and deployment files first, then source code, then everything else (minified, vendored and generated code last), each in path order."
            ),
        ));
    }
    let paths: Vec<Vec<u8>> = inventory.entries.iter().map(|e| e.path.clone()).collect();
    let groups = match caught(&["structure:groups"], || {
        super::structure::source_groups(&input.project_id, REPOSITORY_ID, &paths)
    }) {
        Some(groups) => groups?,
        None => {
            notes.push(note(
                "adapter_failed",
                "Grouping files by folder stopped unexpectedly, so folders aren't shown.".into(),
            ));
            super::structure::SourceGroups {
                entities: Vec::new(),
                relations: Vec::new(),
                notes: Vec::new(),
            }
        }
    };
    // Declarations get what the source groups leave of the decode limits and the
    // byte budget, minus a margin for the envelope and coverage.
    let declarations = if with_declarations {
        let group_bytes: usize = groups
            .entities
            .iter()
            .map(|e| canonical::entity(e, true).bytes().len())
            .sum::<usize>()
            + groups
                .relations
                .iter()
                .map(|r| canonical::relation(r, true).bytes().len())
                .sum::<usize>()
            // The file counts set below (SM19).
            + groups.entities.len() * 64;
        let budget = super::packages::Budget {
            entities: MAX_ENTITIES.saturating_sub(groups.entities.len() + 1),
            relations: MAX_RELATIONS.saturating_sub(groups.relations.len()),
            bytes: PUBLICATION_BUDGET.saturating_sub(group_bytes + 1024 * 1024),
        };
        guarded(&DECLARATION_ADAPTERS, "package", || {
            super::packages::declarations(inventory, budget)
        })
    } else {
        Default::default()
    };
    if let Some(reason) = omitted {
        notes.push(note(
            "analysis_budget",
            super::packages::text(
                &format!(
                    "Package declarations aren't shown because the map would be too large ({reason})."
                ),
                512,
                "Package declarations are not shown.",
            ),
        ));
    }
    let (group_entities, group_relations) =
        (groups.entities.len() as u64, groups.relations.len() as u64);
    notes.extend(groups.notes);
    // Declarations (SM06.1+): records, each adapter's coverage and its version.
    // Packages take the folders they own; on a panic the folders stay under the
    // repository and the packages are left out.
    let mut declarations = declarations;
    let mut entities = groups.entities;
    entities.push(repository);
    let mut relations = groups.relations;
    let placed = caught(&["structure:packages"], || {
        let mut entities = entities.clone();
        entities.extend(declarations.entities.iter().cloned());
        let mut relations = relations.clone();
        relations.extend(declarations.relations.iter().cloned());
        super::packages::reparent_groups(&entities, &mut relations, REPOSITORY_ID);
        (entities, relations)
    });
    match placed {
        Some((placed_entities, placed_relations)) => {
            entities = placed_entities;
            relations = placed_relations;
        }
        None => {
            declarations = Default::default();
            notes.push(note(
                "adapter_failed",
                "Placing folders inside their packages stopped unexpectedly, so packages aren't shown.".into(),
            ));
        }
    }
    let regular: Vec<&[u8]> = inventory
        .entries
        .iter()
        .filter(|e| matches!(e.kind, inventory::Kind::Regular { .. }))
        .map(|e| e.path.as_slice())
        .collect();
    match caught(&["structure:counts"], || {
        let mut counted = entities.clone();
        super::structure::count_files(&mut counted, &relations, &regular);
        counted
    }) {
        Some(counted) => entities = counted,
        None => notes.push(note(
            "adapter_failed",
            "Counting each folder's files stopped unexpectedly, so file counts aren't shown."
                .into(),
        )),
    }
    // Canonical note order: (code, message, path, subject_id), absent first; at most 64.
    notes.sort_by(|a, b| {
        let key = |n: &Note| {
            (
                n.code.clone().into_bytes(),
                n.message.clone().into_bytes(),
                n.path.clone(),
                n.subject_id.clone(),
            )
        };
        key(a).cmp(&key(b))
    });
    notes.dedup();
    let omitted_notes = notes.len().saturating_sub(MAX_NOTES) as u64;
    notes.truncate(MAX_NOTES);
    let status = if notes.len() > 1 {
        CoverageStatus::Partial
    } else {
        CoverageStatus::Supported
    };
    let mut coverage = Coverage {
        id: String::new(),
        entity_id: REPOSITORY_ID.into(),
        adapter: "structure".into(),
        status,
        declarations: group_entities,
        relations: group_relations,
        notes,
        omitted_notes,
    };
    coverage.id = canonical::coverage_id(&coverage);
    let mut publication = Publication {
        extended: None,
        schema: SCHEMA.into(),
        schema_version: SCHEMA_VERSION,
        project_id: input.project_id.clone(),
        generation: input.generation,
        tier: Tier::Structure,
        profile: profile.clone(),
        input_fingerprint: inventory::fingerprint(inventory, &profile, limits),
        semantic_revision: String::new(),
        publication_id: String::new(),
        adapters: vec![
            Versioned {
                id: "atlas".into(),
                version: 1,
            },
            Versioned {
                id: "structure".into(),
                version: super::structure::VERSION,
            },
        ],
        entities: Vec::new(),
        relations: Vec::new(),
        evidence: Vec::new(),
        contexts: Vec::new(),
        coverage: vec![coverage],
        occurrences: Vec::new(),
    };
    for adapter in DECLARATION_ADAPTERS {
        let notes = declarations.notes.get(adapter).cloned().unwrap_or_default();
        let counts = declarations.counts.get(adapter).copied();
        if counts.is_none() && notes.is_empty() {
            continue;
        }
        let (declared, related) = counts.unwrap_or((0, 0));
        let mut notes = notes;
        notes.sort_by(|a, b| {
            let key = |n: &Note| {
                (
                    n.code.clone().into_bytes(),
                    n.message.clone().into_bytes(),
                    n.path.clone(),
                    n.subject_id.clone(),
                )
            };
            key(a).cmp(&key(b))
        });
        notes.dedup();
        let omitted = notes.len().saturating_sub(MAX_NOTES) as u64
            + declarations
                .omitted_notes
                .get(adapter)
                .copied()
                .unwrap_or(0);
        notes.truncate(MAX_NOTES);
        let mut record = Coverage {
            id: String::new(),
            entity_id: REPOSITORY_ID.into(),
            adapter: adapter.into(),
            status: if notes.is_empty() {
                CoverageStatus::Supported
            } else {
                CoverageStatus::Partial
            },
            declarations: declared,
            relations: related,
            notes,
            omitted_notes: omitted,
        };
        record.id = canonical::coverage_id(&record);
        publication.coverage.push(record);
        publication.adapters.push(Versioned {
            id: adapter.into(),
            version: match adapter {
                "xcode" => super::swift::XCODE_VERSION,
                "swiftpm" => super::swift::SWIFTPM_VERSION,
                _ => 1,
            },
        });
    }
    entities.sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    relations.sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    let mut evidence = declarations.evidence;
    evidence.sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    let mut contexts = declarations.contexts;
    contexts.sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    let mut occurrences = declarations.occurrences;
    occurrences.sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    publication
        .coverage
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    publication
        .adapters
        .sort_by(|a, b| a.id.as_bytes().cmp(b.id.as_bytes()));
    publication.entities = entities;
    publication.relations = relations;
    publication.evidence = evidence;
    publication.contexts = contexts;
    publication.occurrences = occurrences;
    publication.semantic_revision = canonical::semantic_revision(&publication);
    publication.publication_id = canonical::publication_id(&publication);
    Ok(publication)
}

#[cfg(test)]
mod tests {

    /// EN3d: every analyzer a publication can name has a name in the app's
    /// table (`names::ANALYZER_NAMES`, from which the app's is generated).
    #[test]
    fn every_published_analyzer_has_a_name() {
        let named: BTreeSet<&str> = super::super::names::ANALYZER_NAMES
            .iter()
            .map(|(id, _)| *id)
            .collect();
        let published = ["atlas", "structure", "catalog"]
            .into_iter()
            .chain(DECLARATION_ADAPTERS)
            .chain(full_tier_versions().map(|(id, _)| id));
        for id in published {
            assert!(named.contains(id), "{id} has no name");
        }
        let ids: Vec<&str> = super::super::names::ANALYZER_NAMES
            .iter()
            .map(|(id, _)| *id)
            .collect();
        let mut sorted = ids.clone();
        sorted.sort();
        sorted.dedup();
        assert_eq!(ids, sorted, "sorted and unique");
    }

    /// EN3 review: each layer's inputs are made once as it starts, so the
    /// table lists every layer's adapters together, in `layered`'s order;
    /// and every id is listed once.
    #[test]
    fn the_full_tier_table_lists_each_layer_together_and_each_id_once() {
        let layers: Vec<Layer> = FULL_TIER.iter().map(|a| a.layer).collect();
        let mut sorted = layers.clone();
        sorted.sort();
        assert_eq!(layers, sorted);
        let ids: Vec<&str> = full_tier_versions().map(|(id, _)| id).collect();
        let unique: BTreeSet<&str> = ids.iter().copied().collect();
        assert_eq!(ids.len(), unique.len(), "{ids:?}");
    }
    use super::*;
    use crate::architecture::inventory::{Kind, DEFAULT_LIMITS};
    use crate::architecture::validate;
    use std::collections::BTreeSet;
    use std::fs;
    use std::path::Path;
    use std::process::Command;

    fn git(root: &Path, args: &[&str]) -> String {
        let output = Command::new("/usr/bin/git")
            .arg("-C")
            .arg(root)
            .args(args)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8(output.stdout).unwrap().trim().to_owned()
    }

    fn fixture() -> (tempfile::TempDir, PathBuf) {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("repo");
        fs::create_dir(&root).unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        git(
            &root,
            &["config", "user.email", "atlas-tests@example.invalid"],
        );
        git(&root, &["config", "user.name", "Atlas Tests"]);
        fs::create_dir_all(root.join("src")).unwrap();
        fs::write(root.join("README.md"), "fixture\n").unwrap();
        fs::write(root.join("src/main.py"), "print('hi')\n").unwrap();
        fs::write(root.join("package.json"), "{\"name\": \"fixture\"}\n").unwrap();
        fs::write(
            root.join("compose.yml"),
            "services:\n  web:\n    image: nginx\n",
        )
        .unwrap();
        fs::write(root.join("logo.bin"), [0u8, 159, 146, 150, 255, 0, 1]).unwrap();
        fs::write(root.join(".gitignore"), "*.log\n").unwrap();
        fs::write(root.join("debug.log"), "ignored\n").unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "fixture"]);
        fs::create_dir_all(root.join("scratch")).unwrap();
        fs::write(root.join("scratch/todo.txt"), "untracked but not ignored\n").unwrap();
        let root = root.canonicalize().unwrap();
        (temp, root)
    }

    fn input(root: &Path) -> Input {
        let common = root.join(".git").canonicalize().unwrap();
        Input {
            project_id: "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44".into(),
            generation: 3,
            run_id: "11111111-2222-4333-8444-555555555555".into(),
            name: "fixture".into(),
            repository_identity: crate::repository_identity::Repository::capture(root, &common)
                .unwrap(),
            profile: ProfileInput {
                id: DEFAULT_PROFILE.0.into(),
                version: DEFAULT_PROFILE.1,
                limits: None,
            },
            output_dir: PathBuf::from("/nonexistent/output"),
            cache_dir: PathBuf::from("/nonexistent/cache"),
            deadline_ms: 60_000,
            expected: None,
        }
    }

    fn capture_with(
        root: &Path,
        limits: Limits,
        after_read: &mut dyn FnMut(),
    ) -> Result<Inventory> {
        let common = root.join(".git").canonicalize().unwrap();
        let git = inventory::reader(root, &common, Instant::now() + Duration::from_secs(60))?;
        inventory::capture(&git, &git.root, limits, after_read)
    }

    fn publish(root: &Path) -> (Vec<u8>, Inventory) {
        let inventory = capture_with(root, DEFAULT_LIMITS, &mut || {}).unwrap();
        let publication = structure_publication(&input(root), &inventory, DEFAULT_LIMITS).unwrap();
        validate::validate(&publication).unwrap();
        (validate::encode_publication(&publication), inventory)
    }

    fn paths(inventory: &Inventory) -> BTreeSet<String> {
        inventory
            .entries
            .iter()
            .map(|e| String::from_utf8_lossy(&e.path).into_owned())
            .collect()
    }

    #[test]
    fn identical_bytes_across_runs_mtimes_relocation_and_configured_excludes() {
        let (temp, root) = fixture();
        let (first, inventory) = publish(&root);
        assert!(paths(&inventory).contains("scratch/todo.txt"));
        assert!(
            !paths(&inventory).contains("debug.log"),
            "repository-local ignore rules apply"
        );
        assert_eq!(publish(&root).0, first);

        // Changed mtimes.
        let status = Command::new("/usr/bin/touch")
            .args(["-t", "200001010000"])
            .arg(root.join("README.md"))
            .arg(root.join("src/main.py"))
            .status()
            .unwrap();
        assert!(status.success());
        assert_eq!(publish(&root).0, first);

        // A relocated copy of the checkout.
        let moved = temp.path().join("elsewhere/repo");
        fs::create_dir_all(moved.parent().unwrap()).unwrap();
        assert!(Command::new("/bin/cp")
            .arg("-R")
            .arg(&root)
            .arg(&moved)
            .status()
            .unwrap()
            .success());
        assert_eq!(publish(&moved.canonicalize().unwrap()).0, first);

        // An excludes file from configuration (as a global one would be) changes nothing.
        let excludes = temp.path().join("excludes");
        fs::write(&excludes, "scratch/\nsrc/\n*.json\n").unwrap();
        git(
            &root,
            &["config", "core.excludesFile", excludes.to_str().unwrap()],
        );
        assert_eq!(publish(&root).0, first);
    }

    #[test]
    fn fingerprint_changes_with_edits_renames_deletes_and_ignore_rules() {
        let (_temp, root) = fixture();
        let profile = Versioned {
            id: "default".into(),
            version: 1,
        };
        let fingerprint =
            |root: &Path| inventory::fingerprint(&publish(root).1, &profile, DEFAULT_LIMITS);
        let mut seen = vec![fingerprint(&root)];
        fs::write(root.join("README.md"), "edited\n").unwrap();
        seen.push(fingerprint(&root));
        git(&root, &["mv", "src/main.py", "src/app.py"]);
        seen.push(fingerprint(&root));
        fs::remove_file(root.join("logo.bin")).unwrap();
        seen.push(fingerprint(&root));
        fs::write(root.join(".gitignore"), "*.log\nscratch/\n").unwrap();
        seen.push(fingerprint(&root));
        let distinct: BTreeSet<_> = seen.iter().collect();
        assert_eq!(distinct.len(), seen.len(), "{seen:?}");
    }

    #[test]
    fn links_gitlinks_binaries_oversized_and_unusual_names_are_classified() {
        let (temp, root) = fixture();
        std::os::unix::fs::symlink("README.md", root.join("inside-link")).unwrap();
        std::os::unix::fs::symlink(temp.path(), root.join("outside-link")).unwrap();
        let commit = git(&root, &["rev-parse", "HEAD"]);
        // An uninitialized submodule: a gitlink in the index over an empty directory.
        fs::create_dir_all(root.join("vendor/sub")).unwrap();
        git(
            &root,
            &[
                "update-index",
                "--add",
                "--cacheinfo",
                &format!("160000,{commit},vendor/sub"),
            ],
        );
        let nested = root.join("nested");
        fs::create_dir(&nested).unwrap();
        git(&nested, &["init", "-q"]);
        fs::write(nested.join("secret.txt"), "never read\n").unwrap();
        fs::write(root.join("cafe\u{301}.py"), "x = 1\n").unwrap();
        fs::write(root.join("line\nbreak.txt"), "odd name\n").unwrap();
        let big = vec![7u8; (DEFAULT_LIMITS.max_hashed_file_bytes + 1) as usize];
        fs::write(root.join("big.bin"), &big).unwrap();

        let (_, inventory) = publish(&root);
        let kind = |path: &str| {
            inventory
                .entries
                .iter()
                .find(|e| e.path == path.as_bytes())
                .map(|e| e.kind.clone())
        };
        assert_eq!(
            kind("inside-link"),
            Some(Kind::Symlink {
                target: b"README.md".to_vec()
            })
        );
        assert!(matches!(kind("outside-link"), Some(Kind::Symlink { .. })));
        assert_eq!(
            kind("vendor/sub"),
            Some(Kind::Gitlink {
                commit: Some(commit)
            })
        );
        assert_eq!(kind("nested"), Some(Kind::Gitlink { commit: None }));
        assert!(
            !paths(&inventory).iter().any(|p| p.starts_with("nested/")),
            "gitlinks are never entered"
        );
        // macOS Git precomposes Unicode names (`core.precomposeunicode`, set by
        // `git init`), so the NFD name written here is listed in NFC.
        let unicode = kind("cafe\u{301}.py").or_else(|| kind("caf\u{e9}.py"));
        assert!(matches!(unicode, Some(Kind::Regular { .. })));
        assert!(matches!(
            kind("line\nbreak.txt"),
            Some(Kind::Regular { .. })
        ));
        assert!(matches!(kind("logo.bin"), Some(Kind::Regular { .. })));
        assert!(matches!(
            kind("big.bin"),
            Some(Kind::Regular {
                oversized: true,
                ..
            })
        ));
        assert!(!inventory.kept.contains_key(b"big.bin".as_slice()));
        assert!(inventory.kept.contains_key(b"package.json".as_slice()));
        let stats = inventory.stats;
        assert_eq!((stats.symlinks, stats.gitlinks, stats.oversized), (2, 2, 1));
    }

    #[test]
    fn an_edit_during_capture_is_reported_as_changing() {
        let (_temp, root) = fixture();
        let changing = |result: Result<Inventory>| {
            result
                .err()
                .is_some_and(|e| e.downcast_ref::<inventory::Changing>().is_some())
        };
        let file = root.join("README.md");
        assert!(changing(capture_with(&root, DEFAULT_LIMITS, &mut || {
            fs::write(&file, "edited mid-capture\n").unwrap()
        })));
        let untracked = root.join("new.txt");
        assert!(changing(capture_with(&root, DEFAULT_LIMITS, &mut || {
            fs::write(&untracked, "appeared\n").unwrap()
        })));
        let staged = root.clone();
        assert!(changing(capture_with(&root, DEFAULT_LIMITS, &mut || {
            git(&staged, &["add", "new.txt"]);
        })));
        assert!(capture_with(&root, DEFAULT_LIMITS, &mut || {}).is_ok());
    }

    #[test]
    fn a_sparse_checkout_is_captured_with_its_skipped_files_counted() {
        // P0.14: files outside a sparse checkout aren't on disk; they were "a
        // listed path vanished" on every attempt, so the map never came.
        let (_temp, root) = fixture();
        fs::create_dir_all(root.join("docs")).unwrap();
        fs::write(root.join("docs/guide.md"), "guide\n").unwrap();
        fs::write(root.join("docs/more.md"), "more\n").unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "docs"]);
        git(&root, &["sparse-checkout", "set", "--cone", "src"]);
        assert!(!root.join("docs/guide.md").exists());
        let inventory =
            capture_with(&root, DEFAULT_LIMITS, &mut || {}).expect("a sparse checkout maps");
        let outside = String::from_utf8(
            Command::new("/usr/bin/git")
                .current_dir(&root)
                .args(["ls-files", "-t"])
                .output()
                .unwrap()
                .stdout,
        )
        .unwrap()
        .lines()
        .filter(|l| l.starts_with("S "))
        .count();
        assert!(outside >= 2);
        assert_eq!(inventory.stats.sparse, outside);
        assert!(!paths(&inventory).iter().any(|p| p.starts_with("docs/")));
        // The index digest is still that of `ls-files --stage -z`, as the
        // runtime's own check computes it.
        let out = Command::new("/usr/bin/git")
            .current_dir(&root)
            .args([
                "-c",
                "core.excludesFile=/dev/null",
                "ls-files",
                "--stage",
                "-z",
            ])
            .output()
            .unwrap();
        assert_eq!(
            inventory.index_sha256,
            format!("{:x}", <sha2::Sha256 as sha2::Digest>::digest(&out.stdout))
        );
        let publication = structure_publication(&input(&root), &inventory, DEFAULT_LIMITS).unwrap();
        let notes: Vec<_> = publication
            .coverage
            .iter()
            .find(|c| c.adapter == "structure")
            .unwrap()
            .notes
            .iter()
            .filter(|n| n.code == "excluded_input")
            .map(|n| n.message.clone())
            .collect();
        assert_eq!(notes.len(), 1);
        assert!(
            notes[0].starts_with("Not analyzed: ")
                && notes[0].ends_with(&format!("{outside} files outside the sparse checkout.")),
            "{notes:?}"
        );
    }

    #[test]
    fn a_sparse_checkout_larger_than_the_file_limit_maps() {
        // The confirmation's case: files outside a sparse checkout don't count
        // against the file limit, so a large sparse monorepo maps.
        let (_temp, root) = fixture();
        fs::create_dir_all(root.join("big")).unwrap();
        for n in 0..40 {
            fs::write(root.join(format!("big/{n}.txt")), "x\n").unwrap();
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "big"]);
        git(&root, &["sparse-checkout", "set", "--cone", "src"]);
        let on_disk = capture_with(&root, DEFAULT_LIMITS, &mut || {})
            .unwrap()
            .stats
            .files;
        let limits = Limits {
            max_files: on_disk + 2,
            ..DEFAULT_LIMITS
        };
        let inventory = capture_with(&root, limits, &mut || {})
            .expect("within the limit once sparse files are left out");
        assert!(inventory.stats.sparse >= 40);
        assert_eq!(inventory.stats.files, on_disk);
    }

    #[test]
    fn a_repository_over_the_file_limit_maps_its_first_ranked_files() {
        // P0.12: past `max_files` the capture keeps build files first, then
        // source code, then the rest by path; the coverage says how many are
        // left off; the bytes are stable; the quick check covers the count; and
        // past `LISTED_FACTOR` times the limit there's no map.
        let (_temp, root) = fixture();
        for n in 0..6 {
            fs::write(root.join(format!("notes-{n}.txt")), "x\n").unwrap();
        }
        let limits = Limits {
            max_files: 4,
            ..DEFAULT_LIMITS
        };
        let inventory = capture_with(&root, limits, &mut || {}).expect("a map past the limit");
        assert_eq!(
            paths(&inventory),
            [".gitignore", "compose.yml", "package.json", "src/main.py"]
                .map(String::from)
                .into(),
        );
        let listed = inventory.stats.listed;
        assert_eq!(
            listed, 13,
            "README, .gitignore, logo, 6 notes, scratch/todo and the three"
        );
        assert_eq!(inventory.stats.unlisted, listed - 4);
        let publication = |inventory: &Inventory| {
            let publication = structure_publication(&input(&root), inventory, limits).unwrap();
            validate::validate(&publication).unwrap();
            publication
        };
        let first = publication(&inventory);
        let budget: Vec<&str> = first
            .coverage
            .iter()
            .flat_map(|c| &c.notes)
            .filter(|n| n.code == "analysis_budget")
            .map(|n| n.message.as_str())
            .collect();
        assert_eq!(
            budget,
            ["9 of the repository's 13 files aren't on the map: it holds 4 files, build files and source code first."]
        );
        let again = capture_with(&root, limits, &mut || {}).unwrap();
        assert_eq!(
            validate::encode_publication(&publication(&again)),
            validate::encode_publication(&first)
        );
        let common = root.join(".git").canonicalize().unwrap();
        let git =
            inventory::reader(&root, &common, Instant::now() + Duration::from_secs(60)).unwrap();
        let quick = inventory::quick_stamps(&git, &git.root, limits).unwrap();
        assert_eq!(quick, inventory.stamps_sha256);
        // One more file left off changes nothing kept, but the count it shows.
        fs::write(root.join("notes-6.txt"), "x\n").unwrap();
        assert_ne!(
            inventory::quick_stamps(&git, &git.root, limits).unwrap(),
            quick
        );
        // The ceiling: 16 files listed for a 4-file limit, 17 too many.
        let four = Limits {
            max_files: 4,
            ..DEFAULT_LIMITS
        };
        assert_eq!(
            capture_with(&root, four, &mut || {}).unwrap().stats.listed,
            14
        );
        for n in 7..10 {
            fs::write(root.join(format!("notes-{n}.txt")), "x\n").unwrap();
        }
        let Err(error) = capture_with(&root, four, &mut || {}) else {
            panic!("past the ceiling, no map");
        };
        assert!(
            error.downcast_ref::<inventory::TooManyFiles>().is_some(),
            "{error}"
        );
    }

    #[test]
    fn the_analysis_key_names_this_build() {
        // P0.13 review: the linker's LC_UUID of the running executable (here the
        // test binary), so any rebuilt code makes a new key.
        let bytes = fs::read(std::env::current_exe().unwrap()).unwrap();
        assert!(macho_uuid(&bytes).is_some());
        assert!(build_id().starts_with("uuid:"));
        assert!(analysis_key().starts_with("sha256:"));
        assert_eq!(macho_uuid(b"not a Mach-O file at all, just text"), None);
        let temp = tempfile::tempdir().unwrap();
        assert_eq!(attributes_digest(temp.path()), "absent");
        fs::create_dir(temp.path().join("info")).unwrap();
        fs::write(
            temp.path().join("info/attributes"),
            "*.go linguist-vendored\n",
        )
        .unwrap();
        assert!(attributes_digest(temp.path()).starts_with("sha256:"));
    }

    #[test]
    fn the_quick_check_sees_what_a_capture_would() {
        // P0.13: the stamps digest a capture records equals the quick check's
        // (listing and stamps, no read); a write or a new untracked file moves
        // it, clutter doesn't.
        let (_temp, root) = fixture();
        let quick = |root: &Path| {
            let common = root.join(".git").canonicalize().unwrap();
            let git =
                inventory::reader(root, &common, Instant::now() + Duration::from_secs(60)).unwrap();
            inventory::quick_stamps(&git, &git.root, DEFAULT_LIMITS).unwrap()
        };
        let captured = capture_with(&root, DEFAULT_LIMITS, &mut || {})
            .unwrap()
            .stamps_sha256;
        assert_eq!(quick(&root), captured);
        fs::write(root.join(".DS_Store"), "finder").unwrap();
        assert_eq!(quick(&root), captured, "clutter");
        fs::write(root.join("README.md"), "edited\n").unwrap();
        let edited = quick(&root);
        assert_ne!(edited, captured, "an edit");
        assert_eq!(
            capture_with(&root, DEFAULT_LIMITS, &mut || {})
                .unwrap()
                .stamps_sha256,
            edited
        );
        fs::write(root.join("new.txt"), "new\n").unwrap();
        assert_ne!(quick(&root), edited, "a new untracked file");
    }

    #[test]
    fn a_skip_worktree_file_on_disk_is_mapped() {
        // The review's case: `update-index --skip-worktree` on a file kept
        // locally, no sparse checkout: still on disk, so still mapped.
        let (_temp, root) = fixture();
        git(&root, &["update-index", "--skip-worktree", "compose.yml"]);
        let inventory = capture_with(&root, DEFAULT_LIMITS, &mut || {}).unwrap();
        assert_eq!(inventory.stats.sparse, 0);
        assert!(paths(&inventory).contains("compose.yml"));
        assert!(inventory.kept.contains_key(b"compose.yml".as_slice()));
    }

    #[test]
    fn large_files_the_map_never_uses_are_not_read() {
        // P0.15: an image over 64 KiB left out of the read budget is digested by
        // its size without being opened (one nobody may read doesn't stop the
        // map); source code, a manifest and small files are still hashed by
        // content. Within the budget every file is read, as before.
        let (_temp, root) = fixture();
        let image = root.join("art.png");
        fs::write(&image, vec![7u8; 100 * 1024]).unwrap();
        fs::set_permissions(&image, std::os::unix::fs::PermissionsExt::from_mode(0o000)).unwrap();
        fs::write(root.join("big.py"), "x = 1\n".repeat(20_000)).unwrap();
        let inventory = capture_with(
            &root,
            Limits {
                max_kept_bytes: 1024,
                ..DEFAULT_LIMITS
            },
            &mut || {},
        )
        .expect("an unreadable image is never opened");
        fs::set_permissions(&image, std::os::unix::fs::PermissionsExt::from_mode(0o644)).unwrap();
        let digest = |path: &str| match inventory
            .entries
            .iter()
            .find(|e| e.path == path.as_bytes())
            .map(|e| &e.kind)
        {
            Some(Kind::Regular { digest, .. }) => *digest,
            other => panic!("{path}: {other:?}"),
        };
        let content = |path: &str| -> [u8; 32] {
            <sha2::Sha256 as sha2::Digest>::digest(fs::read(root.join(path)).unwrap()).into()
        };
        assert_ne!(digest("art.png"), content("art.png"), "by size");
        for path in ["big.py", "package.json", "logo.bin"] {
            assert_eq!(digest(path), content(path), "{path} by content");
        }
    }

    #[test]
    fn clutter_written_during_capture_is_not_a_change() {
        // P0.7: Finder rewriting a committed `.DS_Store`, and editors' swap and
        // backup files appearing, during a capture leave it intact and unlisted.
        let (_temp, root) = fixture();
        fs::write(root.join(".DS_Store"), "finder\n").unwrap();
        git(&root, &["add", ".DS_Store"]);
        git(&root, &["commit", "-qm", "finder"]);
        let at = root.clone();
        let inventory = capture_with(&root, DEFAULT_LIMITS, &mut || {
            fs::write(at.join(".DS_Store"), "finder again\n").unwrap();
            for name in [".README.md.swp", "README.md~", "Icon\r", "._README.md"] {
                fs::write(at.join(name), "clutter\n").unwrap();
            }
        })
        .expect("clutter is not a change");
        let listed = paths(&inventory);
        for name in [
            ".DS_Store",
            ".README.md.swp",
            "README.md~",
            "Icon\r",
            "._README.md",
        ] {
            assert!(!listed.contains(name), "{name} listed");
        }
        // A real edit still is a change.
        let file = root.join("README.md");
        assert!(
            capture_with(&root, DEFAULT_LIMITS, &mut || fs::write(&file, "edited\n")
                .unwrap())
            .err()
            .is_some_and(|e| e.downcast_ref::<inventory::Changing>().is_some())
        );
    }

    #[test]
    fn a_parent_replaced_by_a_symlink_is_a_stable_exclusion() {
        let (temp, root) = fixture();
        fs::create_dir_all(root.join("docs")).unwrap();
        fs::write(root.join("docs/a.txt"), "tracked\n").unwrap();
        git(&root, &["add", "docs/a.txt"]);
        git(&root, &["commit", "-qm", "docs"]);
        fs::rename(root.join("docs"), temp.path().join("moved-docs")).unwrap();
        std::os::unix::fs::symlink(temp.path().join("moved-docs"), root.join("docs")).unwrap();
        let (first, inventory) = publish(&root);
        let kind = |path: &str| {
            inventory
                .entries
                .iter()
                .find(|e| e.path == path.as_bytes())
                .map(|e| e.kind.clone())
        };
        assert_eq!(
            kind("docs/a.txt"),
            Some(Kind::Other),
            "never read through the link"
        );
        assert!(matches!(kind("docs"), Some(Kind::Symlink { .. })));
        assert!(!inventory.kept.contains_key(b"docs/a.txt".as_slice()));
        assert_eq!(publish(&root).0, first);
    }

    #[test]
    fn a_folder_replaced_during_capture_is_changing() {
        // MD1 keeps folders open between paths within a pass; the re-check must
        // still open them again and see the swap, for a link and for a folder
        // with the same names and content.
        for link in [true, false] {
            let (temp, root) = fixture();
            fs::create_dir_all(root.join("docs/deep")).unwrap();
            fs::write(root.join("docs/deep/a.txt"), "tracked\n").unwrap();
            fs::write(root.join("docs/deep/b.txt"), "tracked too\n").unwrap();
            git(&root, &["add", "docs"]);
            git(&root, &["commit", "-qm", "docs"]);
            let moved = temp.path().join("moved-docs");
            let swap_root = root.clone();
            let result = capture_with(&root, DEFAULT_LIMITS, &mut || {
                fs::rename(swap_root.join("docs"), &moved).unwrap();
                if link {
                    std::os::unix::fs::symlink(&moved, swap_root.join("docs")).unwrap();
                } else {
                    fs::create_dir_all(swap_root.join("docs/deep")).unwrap();
                    for name in ["a.txt", "b.txt"] {
                        fs::copy(
                            moved.join("deep").join(name),
                            swap_root.join("docs/deep").join(name),
                        )
                        .unwrap();
                    }
                }
            });
            assert!(
                result
                    .err()
                    .is_some_and(|e| e.downcast_ref::<inventory::Changing>().is_some()),
                "a folder replaced by {} is reported as changing",
                if link {
                    "a link"
                } else {
                    "a look-alike folder"
                }
            );
        }
    }

    #[test]
    fn reading_on_several_threads_gives_the_same_inventory() {
        let (_temp, root) = fixture();
        // Many read runs across nested folders, with empty, kept and long-line files.
        for i in 0..700 {
            let path = root.join(format!("pkg{}/src/g{}/m{i:03}.py", i % 3, i % 11));
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            let body = match i % 7 {
                0 => String::new(),
                1 => "x".repeat(3_000),
                _ => format!("value = {i}\n"),
            };
            fs::write(path, body).unwrap();
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "many"]);
        let common = root.join(".git").canonicalize().unwrap();
        let capture = |threads| {
            let git = inventory::reader(&root, &common, Instant::now() + Duration::from_secs(60))
                .unwrap();
            inventory::capture_threads(&git, &git.root, DEFAULT_LIMITS, &mut || {}, threads)
                .unwrap()
        };
        let profile = Versioned {
            id: DEFAULT_PROFILE.0.into(),
            version: DEFAULT_PROFILE.1,
        };
        let one = capture(1);
        assert!(
            one.peripheral.iter().any(|p| p.ends_with(b"m001.py")),
            "long lines are found"
        );
        assert!(one.kept.contains_key(b"pkg0/src/g0/m000.py".as_slice()));
        for threads in [2, 7] {
            let many = capture(threads);
            assert_eq!(many.entries, one.entries, "{threads} threads");
            assert_eq!(many.kept, one.kept, "{threads} threads");
            assert_eq!(many.peripheral, one.peripheral, "{threads} threads");
            assert_eq!(many.stats, one.stats, "{threads} threads");
            assert_eq!(
                inventory::fingerprint(&many, &profile, DEFAULT_LIMITS),
                inventory::fingerprint(&one, &profile, DEFAULT_LIMITS),
            );
        }
    }

    fn structure_notes(root: &Path) -> Vec<Note> {
        let inventory = capture_with(root, DEFAULT_LIMITS, &mut || {}).unwrap();
        let publication = structure_publication(&input(root), &inventory, DEFAULT_LIMITS).unwrap();
        validate::validate(&publication).unwrap();
        publication
            .coverage
            .iter()
            .find(|c| c.adapter == "structure")
            .unwrap()
            .notes
            .clone()
    }

    fn unmapped(notes: &[Note]) -> Option<String> {
        notes
            .iter()
            .find(|n| n.code == "connections_unmapped")
            .map(|n| n.message.clone())
    }

    #[test]
    fn languages_whose_connections_are_not_mapped_are_named() {
        // P0.4: a Go service beside the fixture's JavaScript is named; the
        // JavaScript (mapped) is not.
        let (_temp, root) = fixture();
        let write = |path: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, "package main\n").unwrap();
        };
        assert_eq!(
            unmapped(&structure_notes(&root)),
            None,
            "the fixture's code is mapped"
        );
        // Vendored code doesn't count.
        for i in 0..20 {
            write(&format!("vendor/lib/f{i}.go"));
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "vendored go"]);
        assert_eq!(
            unmapped(&structure_notes(&root)),
            None,
            "vendored Go isn't the project's"
        );
        // Plain headers (a Swift framework's umbrella headers, say) name no language.
        for i in 0..20 {
            write(&format!("Sources/Kit/include/Kit{i}.h"));
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "headers"]);
        assert_eq!(
            unmapped(&structure_notes(&root)),
            None,
            "headers follow their sources"
        );
        for i in 0..20 {
            write(&format!("svc/f{i}.go"));
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "go"]);
        assert_eq!(
            unmapped(&structure_notes(&root)).as_deref(),
            Some("Connections between files in Go aren't mapped yet; the map shows their folders and packages.")
        );
        // More than four languages: most files first, the rest counted.
        for (extension, n) in [("rs", 30), ("java", 25), ("rb", 22), ("php", 21)] {
            for i in 0..n {
                write(&format!("{extension}/f{i}.{extension}"));
            }
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "more"]);
        assert_eq!(
            unmapped(&structure_notes(&root)).as_deref(),
            Some("Connections between files in Rust, Java, Ruby, PHP and 1 other language aren't mapped yet; the map shows their folders and packages.")
        );
    }

    #[test]
    fn a_layer_left_out_for_size_notes_every_adapter_in_it() {
        // P0.4: imports, then code-level declarations go; each adapter that had
        // declarations in a layer that went says so; the kept layer doesn't.
        let (_temp, root) = fixture();
        let inventory = capture_with(&root, DEFAULT_LIMITS, &mut || {}).unwrap();
        let structure = structure_publication(&input(&root), &inventory, DEFAULT_LIMITS).unwrap();
        let set = |adapter: &'static str, declared: u64| {
            let mut set = super::super::packages::Declarations::default();
            set.counts.insert(adapter, (declared, 0));
            set
        };
        let (imports, code, deployment) = (
            super::super::webimports::ADAPTER,
            super::super::nextjs::ADAPTER,
            super::super::kubernetes::ADAPTER,
        );
        let too_big = |p: &Publication| {
            p.coverage
                .iter()
                .any(|c| (c.adapter == imports || c.adapter == code) && c.declarations > 0)
                .then(|| "the publication would be 60000000 bytes".to_string())
        };
        let full = layered(
            &structure,
            set(deployment, 1),
            vec![set(code, 2)],
            vec![set(imports, 3)],
            &too_big,
        );
        let notes = |adapter: &str| -> Vec<String> {
            full.coverage
                .iter()
                .find(|c| c.adapter == adapter)
                .map(|c| {
                    c.notes
                        .iter()
                        .filter(|n| n.code == "analysis_budget")
                        .map(|n| n.message.clone())
                        .collect()
                })
                .unwrap_or_default()
        };
        assert_eq!(
            notes(imports),
            ["Imports aren't shown because the map would be too large (the publication would be 60000000 bytes)."]
        );
        assert_eq!(
            notes(code),
            ["Code-level declarations aren't shown because the map would be too large (the publication would be 60000000 bytes)."]
        );
        assert!(notes(deployment).is_empty(), "the kept layer has no note");
        assert_eq!(
            full.coverage
                .iter()
                .find(|c| c.adapter == deployment)
                .map(|c| c.declarations),
            Some(1)
        );
    }

    #[test]
    fn a_panicking_adapter_costs_only_its_part_of_the_map() {
        // P0.5: the panic is caught; each of the adapter's coverage records gets
        // an `adapter_failed` note; an adapter that returns is untouched.
        let failed = guarded(&["express", "fastify"], "Express and Fastify", || {
            panic!("a bug in an adapter")
        });
        assert!(failed.entities.is_empty() && failed.relations.is_empty());
        for id in ["express", "fastify"] {
            let notes = &failed.notes[id];
            assert_eq!(notes.len(), 1);
            assert_eq!(notes[0].code, "adapter_failed");
            assert_eq!(
                notes[0].message,
                "The Express and Fastify analysis stopped unexpectedly, so its part of the map isn't shown."
            );
        }
        let mut fine = super::super::packages::Declarations::default();
        fine.counts.insert("compose", (2, 1));
        let kept = guarded(&["compose"], "Compose", || fine.clone());
        assert_eq!(kept.counts, fine.counts);
        assert!(kept.notes.is_empty());
    }

    #[test]
    fn unsafe_listed_paths_are_refused() {
        for bad in [
            &b"../outside"[..],
            b"/abs",
            b"a//b",
            b"./a",
            b"a/.GIT/x",
            b"",
        ] {
            assert!(
                !crate::architecture::text::is_safe_relative(bad),
                "{}",
                String::from_utf8_lossy(bad)
            );
        }
        assert!(crate::architecture::text::is_safe_relative(b"a/.gitignore"));
    }

    #[test]
    fn package_declarations_follow_the_oracle_conventions() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        // An aggregating root (overwrites the fixture's package.json).
        write(
            "package.json",
            r#"{"name": "mono", "private": true, "workspaces": ["packages/*", "apps/web", "missing/*"], "scripts": {"build": "turbo build"}}"#,
        );
        write(
            "packages/core/package.json",
            r#"{"name": "@m/core", "version": "1.2.0", "main": "index.js", "scripts": {"test": "jest"}}"#,
        );
        write(
            "packages/ui/package.json",
            r#"{"name": "@m/ui", "version": "0.1.0", "main": "index.js", "dependencies": {"@m/core": "^1.0.0"}, "devDependencies": {"@m/tools": "workspace:*"}}"#,
        );
        write(
            "packages/tools/package.json",
            r#"{"name": "@m/tools", "version": "0.0.1", "bin": {"m": "cli.js"}}"#,
        );
        write(
            "apps/web/package.json",
            r#"{"name": "web", "version": "0.0.0", "scripts": {"dev": "next dev"}, "dependencies": {"next": "14.0.0", "@m/ui": "0.1.0", "local": "file:../../vendor/local"}}"#,
        );
        write("vendor/local/package.json", r#"{"name": "local"}"#);
        write("node_modules/junk/package.json", r#"{"name": "junk"}"#);
        write(
            "pyproject.toml",
            "[tool.uv.workspace]\nmembers = [\"svc\"]\n",
        );
        write(
            "svc/pyproject.toml",
            "[project]\nname = \"svc\"\n[project.scripts]\nsvc = \"svc:main\"\n",
        );
        fs::write(root.join(".gitignore"), "*.log\nnode_modules/\n").unwrap();
        let (bytes, inventory) = publish(&root);
        let publication = crate::architecture::validate::decode_publication(&bytes).unwrap();
        let entity = |name: &str| {
            publication
                .entities
                .iter()
                .find(|e| e.name == name)
                .unwrap_or_else(|| panic!("{name}"))
        };
        assert!(
            publication
                .entities
                .iter()
                .all(|e| e.name != "mono" && e.name != "junk"),
            "aggregating roots and node_modules are not packages"
        );
        assert_eq!(entity("@m/core").kind, EntityKind::Library);
        assert_eq!(entity("@m/tools").kind, EntityKind::Application, "bin");
        assert_eq!(
            entity("web").kind,
            EntityKind::Application,
            "dev script + framework"
        );
        assert_eq!(
            entity("svc").kind,
            EntityKind::Application,
            "project.scripts"
        );
        // Root scripts are homed in the npm context; member scripts sit under their package.
        let build = entity("script build");
        assert!(build
            .context_id
            .as_deref()
            .is_some_and(|c| c.starts_with("npm:ws:")));
        assert_eq!(
            build.unresolved.as_deref(),
            Some("scripted_build_unresolved")
        );
        let contains = |source: &str, target: &str| {
            publication
                .relations
                .iter()
                .any(|r| r.family == Family::Contains && r.source == source && r.target == target)
        };
        assert!(contains(&entity("@m/core").id, &entity("script test").id));
        let references = |source: &str, target: &str| {
            publication.relations.iter().find(|r| {
                r.family == Family::References
                    && r.source == entity(source).id
                    && r.target == entity(target).id
            })
        };
        assert!(references("@m/ui", "@m/core").is_some_and(|r| r.conditions.is_empty()));
        assert!(references("@m/ui", "@m/tools")
            .is_some_and(|r| r.conditions.len() == 1 && r.conditions[0].subject == "dev"));
        assert!(references("web", "@m/ui").is_some() && references("web", "local").is_some());
        assert!(publication
            .occurrences
            .iter()
            .any(|o| o.entity_id == entity("@m/core").id && o.context_id.starts_with("npm:ws:")));
        assert!(publication
            .occurrences
            .iter()
            .any(|o| o.entity_id == entity("svc").id && o.context_id.starts_with("python:ws:")));
        assert!(
            publication
                .occurrences
                .iter()
                .all(|o| o.entity_id != entity("local").id),
            "not a workspace member"
        );
        let npm = publication
            .coverage
            .iter()
            .find(|c| c.adapter == "npm")
            .unwrap();
        assert!(npm
            .notes
            .iter()
            .any(|n| n.code == "workspace_glob_unmatched"));
        // Every declaration cites its source bytes.
        let evidence = |e: &Entity| {
            publication
                .evidence
                .iter()
                .find(|x| x.id == e.proof[0].evidence_id)
                .unwrap()
        };
        let cited = evidence(entity("@m/ui"));
        let source = &inventory.kept[b"packages/ui/package.json".as_slice()];
        assert_eq!(
            &source[cited.start as usize..cited.end as usize],
            br#""name": "@m/ui""#
        );
        assert_eq!(publish(&root).0, bytes, "deterministic");
    }

    #[test]
    fn cargo_declarations_follow_the_oracle_conventions() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        let manifest = r#"[package]
name = "app"
version = "0.1.0"
edition = "2021"

[[bin]]
name = "tool"
path = "cli/tool.rs"

[workspace]
members = ["crates/*"]
exclude = ["crates/skip"]

[workspace.dependencies]
shared = { path = "crates/shared" }

[dependencies]
core = { path = "crates/core" }
extra = { path = "crates/extra", optional = true }
shared = { workspace = true }
gated = { path = "crates/gated", optional = true }
registry = "1.0"

[target.'cfg(unix)'.dependencies]
unixy = { path = "crates/unixy" }

[dev-dependencies]
helper = { path = "tools/helper" }

[build-dependencies]
gen = { path = "crates/gen" }

[features]
fancy = ["dep:extra"]
both-a = ["dep:gated"]
both-b = ["dep:gated"]
"#;
        write("Cargo.toml", manifest);
        write("src/main.rs", "fn main() {}\n");
        write("src/bin/b1.rs", "fn main() {}\n");
        write("src/bin/b2/main.rs", "fn main() {}\n");
        write("cli/tool.rs", "fn main() {}\n");
        for name in ["extra", "shared", "gated", "unixy", "gen", "skip"] {
            write(
                &format!("crates/{name}/Cargo.toml"),
                &format!("[package]\nname = \"{name}\"\n"),
            );
        }
        write(
            "crates/core/Cargo.toml",
            "[package]\nname = \"core\"\n\n[dependencies]\noutside = { path = \"../../../x\" }\n",
        );
        write(
            "crates/nested/Cargo.toml",
            "[package]\nname = \"nested\"\n\n[workspace]\n",
        );
        write("tools/helper/Cargo.toml", "[package]\nname = \"helper\"\n");
        write("virt/Cargo.toml", "[workspace]\nmembers = [\"a\"]\n");
        write(
            "virt/a/Cargo.toml",
            "[package]\nname = \"va\"\nautobins = false\n",
        );
        write("virt/a/src/main.rs", "fn main() {}\n");
        write("bad/Cargo.toml", "[package\n");
        let (bytes, _) = publish(&root);
        let p = validate::decode_publication(&bytes).unwrap();
        let encode = |path: &str| crate::architecture::text::encode_path(path.as_bytes());
        let binaries: BTreeSet<&str> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Contains && r.adapter == "cargo")
            .map(|r| r.target.as_str())
            .collect();
        // A package (not a binary) by name.
        let entity = |name: &str| {
            let found: Vec<&Entity> = p
                .entities
                .iter()
                .filter(|e| {
                    e.adapter == "cargo" && e.name == name && !binaries.contains(e.id.as_str())
                })
                .collect();
            assert_eq!(found.len(), 1, "{name}");
            found[0]
        };
        let binary = |name: &str| {
            p.entities
                .iter()
                .find(|e| e.name == name && binaries.contains(e.id.as_str()))
                .unwrap_or_else(|| panic!("{name}"))
        };
        let context = |name: &str| {
            p.contexts
                .iter()
                .find(|c| c.kind == ContextKind::Cargo && c.name == name)
                .unwrap_or_else(|| panic!("{name}"))
        };
        let occurs = |entity: &Entity| -> Vec<&str> {
            p.occurrences
                .iter()
                .filter(|o| o.entity_id == entity.id)
                .map(|o| {
                    p.contexts
                        .iter()
                        .find(|c| c.id == o.context_id)
                        .unwrap()
                        .name
                        .as_str()
                })
                .collect()
        };
        // Kinds, binaries and containment.
        let app = entity("app");
        assert_eq!(
            app.owned_paths,
            vec![String::new()],
            "a root package owns the root"
        );
        let names: BTreeSet<&str> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Contains && r.source == app.id && r.adapter == "cargo")
            .map(|r| {
                p.entities
                    .iter()
                    .find(|e| e.id == r.target)
                    .unwrap()
                    .name
                    .as_str()
            })
            .collect();
        assert_eq!(names, BTreeSet::from(["tool", "app", "b1", "b2"]));
        assert_eq!(binaries.len(), 4, "only app has binaries");
        assert_eq!(binary("b2").owned_paths, vec![encode("src/bin/b2/main.rs")]);
        assert_eq!(entity("core").kind, EntityKind::Library);
        assert_eq!(entity("va").kind, EntityKind::Library, "autobins = false");
        // Workspaces: named by directory (root: by its package), nested roots apart.
        assert_eq!(context("app").inputs, vec![encode("Cargo.toml")]);
        for name in [
            "app", "core", "extra", "shared", "gated", "unixy", "gen", "helper",
        ] {
            assert_eq!(occurs(entity(name)), vec!["app"], "{name}");
        }
        assert!(occurs(entity("skip")).is_empty(), "excluded");
        assert_eq!(occurs(entity("nested")), vec!["nested"]);
        assert_eq!(occurs(entity("va")), vec!["virt"]);
        assert!(
            p.entities
                .iter()
                .all(|e| e.adapter != "cargo" || e.name != "virt"),
            "a virtual manifest is only a context"
        );
        // References and their conditions.
        let reference = |target: &str| -> Vec<String> {
            let target = entity(target);
            let found: Vec<&Relation> = p
                .relations
                .iter()
                .filter(|r| {
                    r.family == Family::References && r.source == app.id && r.target == target.id
                })
                .collect();
            assert_eq!(found.len(), 1, "{}", target.name);
            found[0]
                .conditions
                .iter()
                .map(|c| format!("{}:{}", c.kind.as_str(), c.subject))
                .collect()
        };
        assert!(reference("core").is_empty());
        assert!(reference("shared").is_empty(), "workspace inheritance");
        assert_eq!(reference("extra"), vec!["feature_enabled:app/fancy"]);
        assert_eq!(
            reference("gated"),
            vec!["expression:any of features app/both-a, app/both-b"]
        );
        assert_eq!(reference("unixy"), vec!["target_matches:cfg(unix)"]);
        assert_eq!(reference("helper"), vec!["build_scope:dev"]);
        assert_eq!(reference("gen"), vec!["build_scope:build"]);
        assert_eq!(
            p.relations
                .iter()
                .filter(|r| r.adapter == "cargo" && r.family == Family::References)
                .count(),
            7
        );
        // Citations are byte-exact.
        let cited = |proof: &[ProofStep]| {
            let e = p
                .evidence
                .iter()
                .find(|e| e.id == proof[0].evidence_id)
                .unwrap();
            manifest[e.start as usize..e.end as usize].to_owned()
        };
        let unixy = p
            .relations
            .iter()
            .find(|r| r.target == entity("unixy").id)
            .unwrap();
        assert_eq!(cited(&unixy.proof), r#"unixy = { path = "crates/unixy" }"#);
        assert_eq!(
            cited(&binary("tool").proof),
            "[[bin]]\nname = \"tool\"\npath = \"cli/tool.rs\""
        );
        assert_eq!(binary("tool").owned_paths, vec![encode("cli/tool.rs")]);
        let cargo = p.coverage.iter().find(|c| c.adapter == "cargo").unwrap();
        assert!(cargo
            .notes
            .iter()
            .any(|n| n.code == "unsupported_construct"));
        assert!(p.adapters.iter().any(|a| a.id == "cargo"));
    }

    #[test]
    fn hostile_cargo_manifests_stay_fast_and_valid() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        // Under the 1 MiB kept-file limit: thousands of binaries, optional path
        // dependencies and features, a 3,000-byte binary name, an escaping path,
        // a control character and a `dep:` used by many features.
        let mut manifest = String::from("[package]\nname = \"big\"\n\n");
        for i in 0..6_000 {
            manifest.push_str(&format!(
                "[[bin]]\nname = \"b{i}\"\npath = \"b/{i}.rs\"\n\n"
            ));
        }
        manifest.push_str(&format!(
            "[[bin]]\nname = \"{}\"\npath = \"../../escape.rs\"\n\n",
            "n".repeat(3000)
        ));
        manifest.push_str("[dependencies]\n");
        for i in 0..6_000 {
            manifest.push_str(&format!("d{i} = {{ path = \"p\", optional = true }}\n"));
        }
        manifest.push_str("\"weird\\u0001\" = { path = \"p\", optional = true }\n\n[features]\n");
        for i in 0..6_000 {
            manifest.push_str(&format!("f{i} = [\"dep:d{}\", \"dep:d0\"]\n", i));
        }
        assert!(manifest.len() < 1024 * 1024, "{}", manifest.len());
        write("Cargo.toml", &manifest);
        write("p/Cargo.toml", "[package]\nname = \"p\"\n");
        let started = Instant::now();
        let (bytes, _) = publish(&root);
        assert!(
            started.elapsed() < Duration::from_secs(60),
            "{:?}",
            started.elapsed()
        );
        let publication = validate::decode_publication(&bytes).unwrap();
        let cargo: Vec<&Entity> = publication
            .entities
            .iter()
            .filter(|e| e.adapter == "cargo")
            .collect();
        assert!(cargo
            .iter()
            .any(|e| e.name == "big" && e.kind == EntityKind::Application));
        assert!(
            cargo.len() > 6_000,
            "binaries are declared: {}",
            cargo.len()
        );
        // Every optional dependency points at the same package; one relation per distinct condition.
        let references = publication
            .relations
            .iter()
            .filter(|r| r.adapter == "cargo" && r.family == Family::References)
            .count();
        assert!(references > 1, "{references}");
    }

    #[test]
    fn cargo_conditions_stay_valid_and_follow_cargo_rules() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        write("p/Cargo.toml", "[package]\nname = \"p\"\n");
        write("web/package.json", r#"{"name": "web", "main": "i.js"}"#);
        // Subjects `feature_enabled` cannot hold: a slash in the key or feature, an empty name.
        write("slash/Cargo.toml", "[package]\nname = \"slash\"\n\n[dependencies]\n\"x/y\" = { path = \"../p\", optional = true }\n");
        write(
            "empty/Cargo.toml",
            "[package]\nname = \"\"\n\n[dependencies]\np = { path = \"../p\", optional = true }\n",
        );
        write("feat/Cargo.toml", "[package]\nname = \"feat\"\n\n[dependencies]\np = { path = \"../p\", optional = true }\n\n[features]\n\"a/b\" = [\"dep:p\"]\n");
        // `dep:` plus a `p/feature` entry: both features enable it.
        write("through/Cargo.toml", "[package]\nname = \"through\"\n\n[dependencies]\np = { path = \"../p\", optional = true }\n\n[features]\nx = [\"dep:p\"]\ny = [\"p/extra\"]\nz = [\"p?/weak\"]\n");
        // Edition 2015 with a declared binary: no implicit ones.
        write(
            "old/Cargo.toml",
            "[package]\nname = \"old\"\n\n[[bin]]\nname = \"tool\"\npath = \"tool.rs\"\n",
        );
        write("old/src/main.rs", "fn main() {}\n");
        // `exclude` is a path prefix.
        write(
            "ws/Cargo.toml",
            "[workspace]\nmembers = [\"app\"]\nexclude = [\"vendor\"]\n",
        );
        write("ws/app/Cargo.toml", "[package]\nname = \"wsapp\"\nedition = \"2021\"\n\n[dependencies]\nv = { path = \"../vendor/v\" }\n");
        write("ws/vendor/v/Cargo.toml", "[package]\nname = \"v\"\n");
        let (bytes, _) = publish(&root);
        let p = validate::decode_publication(&bytes).unwrap();
        assert!(
            p.entities
                .iter()
                .any(|e| e.adapter == "npm" && e.name == "web"),
            "other adapters keep their records"
        );
        let id = |adapter: &str, name: &str| {
            p.entities
                .iter()
                .find(|e| e.adapter == adapter && e.name == name)
                .map(|e| e.id.clone())
        };
        let conditions = |source: &str| -> Vec<String> {
            let source = p
                .entities
                .iter()
                .find(|e| {
                    e.adapter == "cargo"
                        && e.owned_paths
                            == vec![crate::architecture::text::encode_path(source.as_bytes())]
                })
                .unwrap();
            let r = p
                .relations
                .iter()
                .find(|r| r.family == Family::References && r.source == source.id)
                .unwrap();
            r.conditions
                .iter()
                .map(|c| format!("{}:{}", c.kind.as_str(), c.subject))
                .collect()
        };
        assert_eq!(conditions("slash"), vec!["expression:optional dependency"]);
        assert_eq!(conditions("empty"), vec!["expression:optional dependency"]);
        assert_eq!(conditions("feat"), vec!["expression:optional dependency"]);
        assert_eq!(
            conditions("through"),
            vec!["expression:any of features through/x, through/y"]
        );
        let binaries: Vec<&str> = p
            .relations
            .iter()
            .filter(|r| {
                r.family == Family::Contains
                    && r.adapter == "cargo"
                    && Some(&r.source) == id("cargo", "old").as_ref()
            })
            .map(|r| {
                p.entities
                    .iter()
                    .find(|e| e.id == r.target)
                    .unwrap()
                    .name
                    .as_str()
            })
            .collect();
        assert_eq!(binaries, vec!["tool"]);
        let v = id("cargo", "v").unwrap();
        assert!(
            !p.occurrences.iter().any(|o| o.entity_id == v),
            "excluded by its parent directory"
        );
        assert!(p
            .occurrences
            .iter()
            .any(|o| Some(&o.entity_id) == id("cargo", "wsapp").as_ref()));
    }

    #[test]
    fn hostile_cargo_manifests_at_the_kept_limit_stay_fast() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            assert!(body.len() < 1024 * 1024, "{path}: {}", body.len());
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        write("p/Cargo.toml", "[package]\nname = \"p\"\n");
        // One optional dependency repeated in 10,000 target tables, enabled by ~27,000 features.
        let mut a = String::from("[package]\nname = \"a\"\n\n");
        for i in 0..10_000 {
            a.push_str(&format!(
                "[target.a{i}.dependencies]\nd0 = {{ path = \"../p\", optional = true }}\n"
            ));
        }
        a.push_str("[features]\n");
        let mut i = 0;
        while a.len() < 1_000_000 {
            a.push_str(&format!("f{i} = [\"dep:d0\"]\n"));
            i += 1;
        }
        write("a/Cargo.toml", &a);
        // A long package name and many enabling features.
        let mut b = format!("[package]\nname = \"{}\"\n\n[dependencies]\nd = {{ path = \"../p\", optional = true }}\n\n[features]\n", "n".repeat(60_000));
        let mut i = 0;
        while b.len() < 1_000_000 {
            b.push_str(&format!("f{i} = [\"dep:d\"]\n"));
            i += 1;
        }
        write("b/Cargo.toml", &b);
        // A long target spec over many path dependencies.
        let mut c = format!(
            "[package]\nname = \"c\"\n\n[target.'{}'.dependencies]\n",
            "x".repeat(100_000)
        );
        let mut i = 0;
        while c.len() < 1_000_000 {
            c.push_str(&format!("k{i} = {{ path = \"../p\" }}\n"));
            i += 1;
        }
        write("c/Cargo.toml", &c);
        // A long target spec whose single-quoted keys must still be found in the index,
        // and a section with no header of its own (an inline table) under it.
        let mut d = format!(
            "[package]\nname = \"d\"\n\n[target.'{}'.dependencies]\n",
            "y".repeat(512 * 1024)
        );
        let mut i = 0;
        while d.len() < 1_000_000 {
            d.push_str(&format!("'d{i}' = {{ path = \"../p\" }}\n"));
            i += 1;
        }
        write("d/Cargo.toml", &d);
        let mut e = format!(
            "[package]\nname = \"e\"\n\n[target.'{}']\ndependencies = {{ ",
            "z".repeat(512 * 1024)
        );
        let mut i = 0;
        while e.len() < 1_000_000 {
            e.push_str(&format!("e{i} = {{ path = \"../p\" }}, "));
            i += 1;
        }
        e.push_str("}\n");
        write("e/Cargo.toml", &e);
        let started = Instant::now();
        let (bytes, _) = publish(&root);
        assert!(
            started.elapsed() < Duration::from_secs(30),
            "{:?}",
            started.elapsed()
        );
        let p = validate::decode_publication(&bytes).unwrap();
        let references = |name: &str| {
            let source = p
                .entities
                .iter()
                .find(|e| {
                    e.adapter == "cargo"
                        && e.owned_paths
                            == vec![crate::architecture::text::encode_path(name.as_bytes())]
                })
                .unwrap();
            p.relations
                .iter()
                .filter(|r| r.family == Family::References && r.source == source.id)
                .cloned()
                .collect::<Vec<_>>()
        };
        let a = references("a");
        assert!(
            !a.is_empty()
                && a.iter().all(|r| r
                    .conditions
                    .iter()
                    .any(|c| c.subject.starts_with("any of ") && c.subject.ends_with(" features")))
        );
        assert!(references("b").iter().all(|r| r
            .conditions
            .iter()
            .any(|c| c.kind == ConditionKind::Expression)));
        assert!(references("c").iter().all(|r| r
            .conditions
            .iter()
            .any(|c| c.subject == "target-specific dependency")));
    }

    #[test]
    fn swift_and_xcode_declarations_follow_the_oracle_conventions() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &[u8]| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        // Atlas's own project and packages.
        write(
            "atlas.xcodeproj/project.pbxproj",
            include_bytes!("../../../atlas.xcodeproj/project.pbxproj"),
        );
        let core: &[u8] = include_bytes!("../../../Core/Package.swift");
        write("Core/Package.swift", core);
        write(
            "Terminal/Package.swift",
            include_bytes!("../../../Terminal/Package.swift"),
        );
        write(
            "Terminal/vendor/SwiftTerm/Package.swift",
            include_bytes!("../../../Terminal/vendor/SwiftTerm/Package.swift"),
        );
        // A computed manifest, and an executable-only package.
        write("Computed/Package.swift", b"import PackageDescription\nlet name = \"X\"\nlet package = Package(name: name, targets: [.target(name: \"A\")])\n");
        write("Tool/Package.swift", b"import PackageDescription\nlet package = Package(name: \"Tool\", products: [.executable(name: \"tool\", targets: [\"Tool\"])], targets: [.executableTarget(name: \"Tool\")])\n");
        // A small project: an app, a test target depending on it, an unnamed script
        // phase, and a local package product named through `package`.
        write(
            "Demo/Demo.xcodeproj/project.pbxproj",
            br#"// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {};
	objectVersion = 77;
	objects = {
		P1 = {isa = PBXProject; mainGroup = G1; projectDirPath = ""; projectRoot = ""; targets = (T1, T2); packageReferences = (R1); };
		G1 = {isa = PBXGroup; children = (S1); sourceTree = "<group>"; };
		S1 = {isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; };
		T1 = {isa = PBXNativeTarget; name = DemoApp; productType = "com.apple.product-type.application"; buildPhases = (H1); fileSystemSynchronizedGroups = (S1); packageProductDependencies = (U1); dependencies = (); };
		T2 = {isa = PBXNativeTarget; name = DemoTests; productType = "com.apple.product-type.bundle.unit-test"; buildPhases = (); dependencies = (D1); };
		D1 = {isa = PBXTargetDependency; target = T1; };
		H1 = {isa = PBXShellScriptBuildPhase; shellScript = "make"; };
		R1 = {isa = XCLocalSwiftPackageReference; relativePath = ../Tool; };
		U1 = {isa = XCSwiftPackageProductDependency; package = R1; productName = tool; };
	};
	rootObject = P1;
}
"#,
        );
        let (bytes, _) = publish(&root);
        let p = validate::decode_publication(&bytes).unwrap();
        let encode = |path: &str| crate::architecture::text::encode_path(path.as_bytes());
        let one = |adapter: &str, kind: EntityKind, name: &str| {
            let found: Vec<&Entity> = p
                .entities
                .iter()
                .filter(|e| e.adapter == adapter && e.kind == kind && e.name == name)
                .collect();
            assert_eq!(found.len(), 1, "{adapter} {name}");
            found[0]
        };
        let parent = |e: &Entity| {
            p.relations
                .iter()
                .find(|r| r.family == Family::Contains && r.target == e.id)
                .map(|r| r.source.clone())
        };
        let references = |a: &Entity, b: &Entity| {
            p.relations
                .iter()
                .any(|r| r.family == Family::References && r.source == a.id && r.target == b.id)
        };
        // Xcode: the project is a context, the app occurs in it, phases are opaque.
        let project = p
            .contexts
            .iter()
            .find(|c| c.kind == ContextKind::Xcode && c.name == "atlas")
            .unwrap();
        assert_eq!(
            project.inputs,
            vec![encode("atlas.xcodeproj/project.pbxproj")]
        );
        let app = one("xcode", EntityKind::Application, "atlas");
        assert!(p
            .occurrences
            .iter()
            .any(|o| o.entity_id == app.id && o.context_id == project.id));
        for phase in [
            "Build and embed Atlas runtime",
            "Build and embed layout helper",
        ] {
            let step = one("xcode", EntityKind::BuildStep, phase);
            assert_eq!(
                step.unresolved.as_deref(),
                Some("scripted_build_unresolved")
            );
            assert_eq!(parent(step).as_deref(), Some(app.id.as_str()));
            assert!(
                step.detail
                    .as_deref()
                    .is_some_and(|d| d.starts_with("Declared outputs: ")),
                "{:?}",
                step.detail
            );
        }
        // SwiftPM: packages, targets as components, local references.
        let core_pkg = one("swiftpm", EntityKind::Library, "AtlasCore");
        let terminal = one("swiftpm", EntityKind::Library, "AtlasTerminal");
        let swiftterm = one("swiftpm", EntityKind::Library, "SwiftTerm");
        let core_target = one("swiftpm", EntityKind::Component, "AtlasCore");
        assert_eq!(parent(core_target).as_deref(), Some(core_pkg.id.as_str()));
        assert_eq!(
            core_target.owned_paths,
            vec![encode("Core/Sources/AtlasCore")]
        );
        assert_eq!(
            parent(one("swiftpm", EntityKind::Component, "AtlasCoreTests")).as_deref(),
            Some(core_pkg.id.as_str())
        );
        assert!(
            references(app, core_pkg) && references(app, terminal),
            "local package products"
        );
        assert!(references(terminal, core_pkg) && references(terminal, swiftterm));
        // The target citation is byte-exact.
        let evidence = p
            .evidence
            .iter()
            .find(|e| e.id == core_target.proof[0].evidence_id)
            .unwrap();
        assert_eq!(
            &core[evidence.start as usize..evidence.end as usize],
            b".target(name: \"AtlasCore\")"
        );
        // A computed manifest is declared by directory, with a note on it.
        let computed = one("swiftpm", EntityKind::Library, "Computed");
        let swiftpm = p.coverage.iter().find(|c| c.adapter == "swiftpm").unwrap();
        assert!(swiftpm.notes.iter().any(|n| n.code == "manifest_unresolved"
            && n.subject_id.as_deref() == Some(computed.id.as_str())));
        assert_eq!(
            parent(one("swiftpm", EntityKind::Component, "A")).as_deref(),
            Some(computed.id.as_str())
        );
        let tool = one("swiftpm", EntityKind::Application, "Tool");
        // The small project: kinds, ownership, dependencies and the default phase name.
        let demo = one("xcode", EntityKind::Application, "DemoApp");
        assert_eq!(demo.owned_paths, vec![encode("Demo/App")]);
        let tests = one("xcode", EntityKind::Component, "DemoTests");
        assert!(references(tests, demo), "target dependency");
        assert!(references(demo, tool), "product through `package`");
        assert_eq!(
            parent(one("xcode", EntityKind::BuildStep, "Run Script")).as_deref(),
            Some(demo.id.as_str())
        );
        assert!(
            p.adapters.iter().any(|a| a.id == "swiftpm")
                && p.adapters.iter().any(|a| a.id == "xcode")
        );
    }

    #[test]
    fn hostile_swift_and_xcode_inputs_stay_fast_and_valid() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &[u8]| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        write(
            "Bad/Bad.xcodeproj/project.pbxproj",
            b"{ objects = { A = {isa = ",
        );
        // A cyclic group, a 600 KB script and a target with no name.
        let script = "x".repeat(600 * 1024);
        write(
            "Cycle/Cycle.xcodeproj/project.pbxproj",
            format!("{{ objects = {{ P = {{isa = PBXProject; mainGroup = G; targets = (T, N); }}; G = {{isa = PBXGroup; children = (G); path = a; sourceTree = \"<group>\"; }}; T = {{isa = PBXNativeTarget; name = T; buildPhases = (H); }}; N = {{isa = PBXNativeTarget; }}; H = {{isa = PBXShellScriptBuildPhase; shellScript = \"{script}\"; }}; }}; rootObject = P; }}").as_bytes(),
        );
        // Many targets, a deep expression, and invalid UTF-8.
        let targets: Vec<String> = (0..5_000)
            .map(|i| format!(".target(name: \"T{i}\")"))
            .collect();
        write(
            "Many/Package.swift",
            format!(
                "import PackageDescription\nlet package = Package(name: \"Many\", targets: [{}])\n",
                targets.join(", ")
            )
            .as_bytes(),
        );
        write(
            "Deep/Package.swift",
            format!(
                "let package = Package(name: {}\"D\"{})\n",
                "(".repeat(5_000),
                ")".repeat(5_000)
            )
            .as_bytes(),
        );
        write("Binary/Package.swift", &[0xff, 0xfe, b'l', b'e', b't']);
        let started = Instant::now();
        let (bytes, _) = publish(&root);
        assert!(
            started.elapsed() < Duration::from_secs(60),
            "{:?}",
            started.elapsed()
        );
        let p = validate::decode_publication(&bytes).unwrap();
        assert!(
            p.entities
                .iter()
                .filter(|e| e.adapter == "swiftpm" && e.kind == EntityKind::Component)
                .count()
                >= 5_000
        );
        let xcode = p.coverage.iter().find(|c| c.adapter == "xcode").unwrap();
        assert!(xcode
            .notes
            .iter()
            .any(|n| n.code == "unsupported_construct"));
        assert!(p
            .entities
            .iter()
            .any(|e| e.adapter == "xcode" && e.name == "Run Script"));
        let swiftpm = p.coverage.iter().find(|c| c.adapter == "swiftpm").unwrap();
        assert!(
            swiftpm
                .notes
                .iter()
                .filter(|n| n.code == "manifest_unresolved")
                .count()
                >= 2
        );
    }

    #[test]
    fn xcode_duplicates_and_product_scans_stay_valid_and_fast() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            assert!(body.len() < 1024 * 1024, "{path}: {}", body.len());
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        write("web/package.json", r#"{"name": "web", "main": "i.js"}"#);
        let products: Vec<String> = (0..20)
            .map(|i| format!(".library(name: \"L{i}\", targets: [\"T\"])"))
            .collect();
        write("P/Package.swift", &format!("let package = Package(name: \"P\", products: [{}], targets: [.target(name: \"T\")])\n", products.join(", ")));
        // A target listed twice (as merges leave it) and a product used twice.
        write(
            "App/App.xcodeproj/project.pbxproj",
            "{ objects = { R = {isa = PBXProject; mainGroup = G; targets = (T1, T1); packageReferences = (L1, L2); }; G = {isa = PBXGroup; children = (); sourceTree = \"<group>\"; }; T1 = {isa = PBXNativeTarget; name = App; productType = \"com.apple.product-type.application\"; buildPhases = (H, H); packageProductDependencies = (U, U); }; H = {isa = PBXShellScriptBuildPhase; name = Gen; outputPaths = (a, b); }; L1 = {isa = XCLocalSwiftPackageReference; relativePath = ../P; }; L2 = {isa = XCLocalSwiftPackageReference; relativePath = ../P; }; U = {isa = XCSwiftPackageProductDependency; productName = L3; }; }; rootObject = R; }",
        );
        // 9,000 references to one package and a product dependency listed ~200,000 times.
        let references: Vec<String> = (0..9_000).map(|i| format!("R{i}")).collect();
        let mut scan = format!(
            "{{ objects = {{ P = {{isa = PBXProject; mainGroup = G; targets = (T); packageReferences = ({}); }}; G = {{isa = PBXGroup; children = (); sourceTree = \"<group>\"; }}; U = {{isa = XCSwiftPackageProductDependency; productName = zzz; }}; ",
            references.join(", ")
        );
        for r in &references {
            scan.push_str(&format!(
                "{r} = {{isa = XCLocalSwiftPackageReference; relativePath = ../P; }}; "
            ));
        }
        let uses = vec!["U"; (1_000_000 - scan.len() - 200) / 3];
        scan.push_str(&format!("T = {{isa = PBXNativeTarget; name = Scan; packageProductDependencies = ({}); }}; }}; rootObject = P; }}", uses.join(", ")));
        write("Scan/Scan.xcodeproj/project.pbxproj", &scan);
        let started = Instant::now();
        let (bytes, _) = publish(&root);
        assert!(
            started.elapsed() < Duration::from_secs(30),
            "{:?}",
            started.elapsed()
        );
        let p = validate::decode_publication(&bytes).unwrap();
        assert!(
            p.entities
                .iter()
                .any(|e| e.adapter == "npm" && e.name == "web"),
            "other adapters keep their records"
        );
        let app = p
            .entities
            .iter()
            .find(|e| e.adapter == "xcode" && e.name == "App")
            .unwrap();
        assert_eq!(
            p.occurrences
                .iter()
                .filter(|o| o.entity_id == app.id)
                .count(),
            1
        );
        assert!(
            p.entities
                .iter()
                .any(|e| e.adapter == "xcode" && e.name == "Scan"),
            "the scan project was read: {:?}",
            p.coverage
                .iter()
                .find(|c| c.adapter == "xcode")
                .map(|c| &c.notes)
        );
        assert_eq!(
            p.entities
                .iter()
                .filter(|e| e.adapter == "xcode" && e.name == "Gen")
                .count(),
            1
        );
        let package = p
            .entities
            .iter()
            .find(|e| e.adapter == "swiftpm" && e.name == "P")
            .unwrap();
        assert!(
            p.relations
                .iter()
                .any(|r| r.source == app.id && r.target == package.id),
            "two references to one directory are not ambiguous"
        );
    }

    /// A committed repository with `files`, and its full publication.
    fn full_tier(files: &[(&str, &[u8])]) -> Publication {
        tiers(files).1
    }

    /// FU1 (EN3a's review): a panic in any full-tier adapter costs only its
    /// part: an `adapter_failed` note on its coverage, a valid publication.
    #[test]
    fn every_full_tier_adapter_s_panic_costs_only_its_part() {
        let files: &[(&str, &[u8])] = &[
            ("package.json", br#"{"name": "web", "private": true}"#),
            ("src/app.js", b"import './util.js';\n"),
            ("src/util.js", b"export const util = 1;\n"),
        ];
        let ids: Vec<&str> = full_tier_versions().map(|(id, _)| id).collect();
        for id in &ids {
            TEST_PANIC.with(|hook| *hook.borrow_mut() = Some((*id).to_owned()));
            let full = full_tier(files);
            TEST_PANIC.with(|hook| *hook.borrow_mut() = None);
            let coverage = full
                .coverage
                .iter()
                .find(|c| c.adapter == *id)
                .unwrap_or_else(|| panic!("{id} has no coverage"));
            assert!(
                coverage.notes.iter().any(|n| n.code == "adapter_failed"),
                "{id}: {:?}",
                coverage.notes
            );
            // The structure's part stays.
            assert!(
                full.entities
                    .iter()
                    .any(|e| e.kind == EntityKind::Repository),
                "{id}"
            );
        }
    }

    /// EN3e: which Package.swift files are read is decided by their count and
    /// bytes, not the clock: past 2,000 the rest aren't, with a note. (One over
    /// 1 MiB is withheld: `swift.rs`'s test; this profile keeps no such file.)
    #[test]
    fn package_manifests_are_read_within_a_count_and_byte_budget() {
        let bodies: Vec<(String, Vec<u8>)> = (0..2_001)
            .map(|i| {
                (
                    format!("pkg{i:04}/Package.swift"),
                    format!("// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: \"p{i}\")\n").into_bytes(),
                )
            })
            .collect();
        let files: Vec<(&str, &[u8])> = bodies
            .iter()
            .map(|(p, b)| (p.as_str(), b.as_slice()))
            .collect();
        let (structure, _, _) = tiers(&files);
        let swiftpm = structure
            .coverage
            .iter()
            .find(|c| c.adapter == "swiftpm")
            .unwrap();
        assert!(
            swiftpm
                .notes
                .iter()
                .any(|n| n.code == "analysis_budget" && n.message.contains("2,000 manifests")),
            "{:?}",
            swiftpm.notes
        );
        let packages = structure
            .entities
            .iter()
            .filter(|e| e.adapter == "swiftpm" && e.id.starts_with("swiftpm:pkg:"))
            .count();
        assert_eq!(packages, 2_000);
    }

    /// A committed repository with `files`: its structure and full
    /// publications and the inventory's regular files.
    fn tiers(files: &[(&str, &[u8])]) -> (Publication, Publication, Vec<Vec<u8>>) {
        let (_temp, root) = fixture();
        for (path, body) in files {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        }
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "compose"]);
        let inventory = capture_with(&root, DEFAULT_LIMITS, &mut || {}).unwrap();
        let structure = structure_publication(&input(&root), &inventory, DEFAULT_LIMITS).unwrap();
        let full = full_publication(&inventory, &structure).unwrap();
        validate::validate(&full).unwrap();
        // Deterministic: the same capture gives the same bytes.
        let again = full_publication(&inventory, &structure).unwrap();
        assert_eq!(
            validate::encode_publication(&full),
            validate::encode_publication(&again)
        );
        assert_eq!(full.tier, Tier::Full);
        let regular = inventory
            .entries
            .iter()
            .filter(|e| matches!(e.kind, Kind::Regular { .. }))
            .map(|e| e.path.clone())
            .collect();
        (structure, full, regular)
    }

    fn context_named<'p>(
        p: &'p Publication,
        name: &str,
    ) -> &'p crate::architecture::model::Context {
        p.contexts
            .iter()
            .find(|c| c.name == name)
            .unwrap_or_else(|| {
                panic!(
                    "no context {name:?} in {:?}",
                    p.contexts.iter().map(|c| &c.name).collect::<Vec<_>>()
                )
            })
    }

    fn homed<'p>(
        p: &'p Publication,
        context: &crate::architecture::model::Context,
        name: &str,
    ) -> &'p Entity {
        p.entities
            .iter()
            .find(|e| e.context_id.as_deref() == Some(context.id.as_str()) && e.name == name)
            .unwrap_or_else(|| panic!("no {name} in {}", context.name))
    }

    fn compose_notes(p: &Publication) -> Vec<&Note> {
        p.coverage
            .iter()
            .filter(|c| c.adapter == "compose")
            .flat_map(|c| &c.notes)
            .collect()
    }

    #[test]
    fn compose_merges_overrides_and_resolves_only_shared_networks() {
        let base = b"services:\n  api:\n    image: ghcr.io/example/api:1\n    environment:\n      DATABASE_URL: postgres://app:${DB_PASSWORD:?missing}@db:5432/app\n      CACHE_HOST: cache\n      DB_PASSWORD: inline-secret-value\n      FALLBACK_HOST: ${FALLBACK:-db}\n    ports:\n      - \"9000:9000\"\n    networks: [back]\n    depends_on:\n      db:\n        condition: service_healthy\n  db:\n    image: docker.io/library/postgres:16\n    networks: [back]\n  cache:\n    image: redis:7\n    networks: [front]\n  worker:\n    image: example/worker\n    profiles: [jobs]\n    network_mode: host\n    environment:\n      - QUEUE_URL=amqp://db:5672\n";
        let over = b"services:\n  api:\n    environment:\n      CACHE_HOST: db\n    ports: !reset []\n  api2:\n    image: example/api2\n    ports:\n      - target: 8000\n        published: \"8080\"\n        protocol: udp\n    networks: [front, back]\n    environment:\n      - CACHE_URL=redis://cache:6379\n";
        let p = full_tier(&[
            ("compose.yml", base),
            ("compose.override.yml", over),
            (".env", b"DB_PASSWORD=env-file-secret\nDB_HOST=db\n"),
        ]);
        let bytes = String::from_utf8(validate::encode_publication(&p)).unwrap();
        for secret in ["inline-secret-value", "env-file-secret"] {
            assert!(!bytes.contains(secret), "{secret} leaked");
        }
        let default = context_named(&p, "compose.yml + compose.override.yml");
        assert!(default.is_default && default.profiles.is_empty());
        let jobs = context_named(&p, "compose.yml + compose.override.yml · profile jobs");
        assert_eq!(jobs.profiles, ["jobs"]);
        assert!(!jobs.is_default);
        // The profile's service is only in the profile context.
        assert!(p
            .entities
            .iter()
            .all(|e| e.name != "worker" || e.context_id.as_deref() == Some(jobs.id.as_str())));
        let db = homed(&p, default, "db");
        assert_eq!(db.kind, EntityKind::Datastore);
        assert_eq!(db.technology.as_ref().unwrap().basis.key, "postgres");
        let api = homed(&p, default, "api");
        assert_eq!(
            (api.kind, api.reference.as_deref()),
            (EntityKind::Application, Some("ghcr.io/example/api:1"))
        );
        let api2 = homed(&p, default, "api2");
        // `!reset` cleared api's ports; the long syntax keeps its protocol.
        let ingress: Vec<&str> = p
            .entities
            .iter()
            .filter(|e| {
                e.kind == EntityKind::Ingress
                    && e.context_id.as_deref() == Some(default.id.as_str())
            })
            .map(|e| e.name.as_str())
            .collect();
        assert_eq!(ingress, ["8080:8000/udp"]);
        let arrows = |family: Family| -> Vec<(String, String, Option<String>)> {
            let name = |id: &str| p.entities.iter().find(|e| e.id == id).unwrap().name.clone();
            let mut v: Vec<_> = p
                .relations
                .iter()
                .filter(|r| {
                    r.family == family && r.context_id.as_deref() == Some(default.id.as_str())
                })
                .map(|r| (name(&r.source), name(&r.target), r.label.clone()))
                .collect();
            v.sort();
            v
        };
        // The override's CACHE_HOST names db (shared network back); cache is only on
        // front, so api2 (front and back) reaches it but api never does; the
        // interpolated default `db` is never substituted.
        assert_eq!(
            arrows(Family::ConfiguredEndpoint),
            [
                ("api".into(), "db".into(), Some("CACHE_HOST".into())),
                ("api".into(), "db".into(), Some("DATABASE_URL".into())),
                ("api2".into(), "cache".into(), Some("CACHE_URL".into())),
            ]
        );
        assert_eq!(
            arrows(Family::StartsAfter),
            [("api".into(), "db".into(), Some("service_healthy".into()))]
        );
        let cache_host = p
            .relations
            .iter()
            .find(|r| r.label.as_deref() == Some("CACHE_HOST"))
            .unwrap();
        assert_eq!(
            cache_host.proof.len(),
            2,
            "the override and the replaced declaration"
        );
        let notes = compose_notes(&p);
        assert!(notes.iter().any(|n| n.code == "unresolved_destination"
            && n.message.contains("FALLBACK_HOST")
            && n.subject_id.as_deref() == Some(api.id.as_str())));
        // host networking is not resolved, in the profile context either.
        assert!(!p
            .relations
            .iter()
            .any(|r| r.label.as_deref() == Some("QUEUE_URL")));
        let _ = api2;
    }

    #[test]
    fn hostile_compose_files_withhold_only_their_own_claims() {
        let mut bomb = String::from("x-a: &a [l, l, l, l, l, l, l, l, l]\n");
        let mut previous = 'a';
        for name in ['b', 'c', 'd', 'e', 'f', 'g', 'h', 'i'] {
            bomb.push_str(&format!("x-{name}: &{name} [*{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}, *{previous}]\n"));
            previous = name;
        }
        bomb.push_str("services:\n  boom:\n    image: postgres\n");
        let mut huge = b"services:\n  big:\n    image: redis\n".to_vec();
        huge.extend(std::iter::repeat_n(b'#', 1024 * 1024 + 10));
        let p = full_tier(&[
            ("bomb/compose.yml", bomb.as_bytes()),
            ("templated/compose.yml", b"services:\n  web:\n    image: {{ .Values.image }}\n    ports: [\"80:80\"]\n"),
            ("huge/compose.yml", &huge),
            ("partial/compose.yml", b"services:\n  odd: just-a-string\n  web:\n    image: postgres:16\n    ports:\n      - [1, 2]\n      - \"5432:5432\"\n    profiles: [\"bad profile\"]\n  ok:\n    image: redis\n"),
            ("pair/docker-compose.yml", b"services:\n  db:\n    image: mysql:8\n"),
            ("pair/docker-compose.override.yml", b"services: [\n"),
            ("good/compose.yaml", b"services:\n  db:\n    image: mongo\n"),
            ("deploy/compose.yaml", b"services:\n  db:\n    image: mongo\n"),
        ]);
        let names: Vec<&str> = p
            .contexts
            .iter()
            .filter(|c| c.kind == ContextKind::Compose)
            .map(|c| c.name.as_str())
            .collect();
        // Unreadable files and a pair with an unreadable override give no context.
        assert!(
            !names.iter().any(|n| n.starts_with("bomb/")
                || n.starts_with("huge/")
                || n.starts_with("pair/")),
            "{names:?}"
        );
        // A template that still parses keeps its literal claims and withholds the image.
        let templated = context_named(&p, "templated/compose.yml");
        let web = homed(&p, templated, "web");
        assert!(web.technology.is_none() && web.reference.is_none());
        let partial = context_named(&p, "partial/compose.yml");
        // The scalar service and the bad ports entry are withheld, the rest stays;
        // a service with an invalid profile joins no context.
        assert_eq!(homed(&p, partial, "odd").kind, EntityKind::Application);
        assert!(p
            .entities
            .iter()
            .all(|e| e.name != "web" || e.context_id.as_deref() != Some(partial.id.as_str())));
        assert_eq!(
            homed(&p, partial, "ok").technology.as_ref().unwrap().id,
            "redis"
        );
        let notes = compose_notes(&p);
        for expected in [
            "bomb/compose.yml is not read: aliases",
            "The image of service web in templated/compose.yml is not a literal",
            "huge/compose.yml is not read",
            "pair/docker-compose.override.yml is not read",
            "A ports entry of service web",
            "has a profile that is not a valid name",
        ] {
            assert!(
                notes.iter().any(|n| n.message.contains(expected)),
                "{expected}: {notes:#?}"
            );
        }
        // Only the first default context in path order (the root's) is the default.
        let defaults: Vec<&str> = p
            .contexts
            .iter()
            .filter(|c| c.is_default)
            .map(|c| c.name.as_str())
            .collect();
        assert_eq!(defaults, ["compose.yml"]);
        assert!(context_named(&p, "good/compose.yaml").inputs.len() == 1);
    }

    #[test]
    fn ambiguous_aliases_and_self_references_draw_no_arrow() {
        let p = full_tier(&[(
            "compose.yml",
            b"services:\n  web:\n    image: example/web\n    container_name: frontend\n    environment:\n      CACHE_HOST: cache\n      SELF_URL: http://web:8080\n      OWN_HOST: frontend\n      API_URL: http://localhost:8000\n    networks: [back]\n  a:\n    image: redis\n    networks:\n      back:\n        aliases: [cache]\n  b:\n    image: redis\n    networks:\n      back:\n        aliases: [CACHE]\n",
        )]);
        assert!(!p
            .relations
            .iter()
            .any(|r| r.family == Family::ConfiguredEndpoint));
        let notes = compose_notes(&p);
        assert!(notes
            .iter()
            .any(|n| n.code == "ambiguous_host" && n.message.contains("CACHE_HOST")));
        assert!(
            !notes.iter().any(|n| n.message.contains("SELF_URL")
                || n.message.contains("OWN_HOST")
                || n.message.contains("API_URL")),
            "{notes:#?}"
        );
    }

    #[test]
    fn compose_lookup_order_default_claim_and_citations() {
        let source = "x-doc: |\n  éééé déjà vu ünïcödé\nservices:\n  api:\n    image: example/api\n    environment:\n      DB_HOST: db\n  db:\n    image: postgres\n";
        let p = full_tier(&[
            // The fixture's root compose.yml is replaced by an unreadable one.
            ("compose.yml", b"services: [\n"),
            ("sub/compose.yml", source.as_bytes()),
            (
                "sub/docker-compose.override.yml",
                b"services:\n  db:\n    ports: [\"5432:5432\"]\n",
            ),
            (
                "other/docker-compose.yaml",
                b"services:\n  a:\n    image: redis\n",
            ),
            (
                "other/docker-compose.yml",
                b"services:\n  b:\n    image: redis\n",
            ),
        ]);
        // The root claims the default even though its file is not read.
        assert!(p.contexts.iter().all(|c| !c.is_default));
        // Any override name pairs with the default file; docker-compose.yml wins.
        let sub = context_named(&p, "sub/compose.yml + sub/docker-compose.override.yml");
        assert_eq!(homed(&p, sub, "db").kind, EntityKind::Datastore);
        assert!(p
            .entities
            .iter()
            .any(|e| e.kind == EntityKind::Ingress
                && e.context_id.as_deref() == Some(sub.id.as_str())));
        let other = context_named(&p, "other/docker-compose.yml");
        homed(&p, other, "b");
        context_named(&p, "other/docker-compose.yaml");
        // Citations after a non-ASCII block scalar name the right line.
        let endpoint = p
            .relations
            .iter()
            .find(|r| {
                r.family == Family::ConfiguredEndpoint
                    && r.context_id.as_deref() == Some(sub.id.as_str())
            })
            .unwrap();
        let evidence = p
            .evidence
            .iter()
            .find(|e| e.id == endpoint.proof[0].evidence_id)
            .unwrap();
        assert_eq!(
            &source.as_bytes()[evidence.start as usize..evidence.end as usize],
            b"      DB_HOST: db"
        );
        let db = homed(&p, sub, "db");
        let first = p
            .evidence
            .iter()
            .find(|e| e.id == db.proof[0].evidence_id)
            .unwrap();
        assert_eq!(
            &source.as_bytes()[first.start as usize..first.end as usize],
            b"  db:"
        );
    }

    #[test]
    fn dockerfile_stages_packages_and_traefik_routes() {
        let compose = br#"services:
  proxy:
    image: traefik:v3
    command: ["--providers.docker", "--providers.docker.exposedByDefault=false"]
    volumes: ["/var/run/docker.sock:/var/run/docker.sock:ro"]
  web:
    build:
      context: .
      dockerfile: web/Dockerfile
      target: prod
    labels:
      traefik.enable: "true"
      traefik.http.routers.web.rule: Host(`example.test`)
  multi:
    image: example/multi
    labels:
      - traefik.enable=true
      - traefik.http.routers.m.rule=PathPrefix(`/m`)
      - traefik.http.services.a.loadbalancer.server.port=80
      - traefik.http.services.b.loadbalancer.server.port=81
  named:
    image: example/named
    labels:
      - traefik.enable=true
      - traefik.http.routers.n.rule=PathPrefix(`/n`)
      - traefik.http.routers.n.service=elsewhere
  internal:
    image: traefik:v3
    command: ["--providers.docker", "--providers.docker.constraints=Label(`tier`,`internal`)"]
    volumes: ["/var/run/docker.sock:/var/run/docker.sock"]
  hidden:
    image: example/hidden
    labels:
      - traefik.http.routers.h.rule=PathPrefix(`/h`)
  escape:
    build: ../outside
  missing:
    build:
      context: web
      dockerfile: Nope.dockerfile
  untargeted:
    build:
      context: .
      dockerfile: web/Dockerfile
      target: absent
"#;
        let dockerfile = b"FROM node:20 AS deps\nRUN npm ci\nFROM deps AS build\nCOPY web /src\nRUN npm run build\nFROM nginx AS prod\nCOPY web/conf /etc/nginx\nADD web /opt/web\nCOPY ../../web/conf /etc/up\nCOPY --from=build /src/dist /usr/share/nginx/html\nCOPY --from=build /src/extra /etc/nginx/extra\nCOPY --from=build /src/secret /etc/nginx/secret\nCOPY --from=build /src/added /opt/web/added\nCOPY --from=build /src/up /etc/up/z\nFROM prod AS test\nCOPY --from=build /src/tests /tests\n";
        let p = full_tier(&[
            ("compose.yml", compose),
            ("web/Dockerfile", dockerfile),
            ("web/conf/nginx.conf", b"events {}\n"),
            (".dockerignore", b"web/conf/secret\n"),
        ]);
        let default = context_named(&p, "compose.yml");
        let name = |id: &str| p.entities.iter().find(|e| e.id == id).unwrap().name.clone();
        let web = homed(&p, default, "web");
        // Stages the target reaches are components under the service; `test` is not reached.
        let mut stages: Vec<String> = p
            .occurrences
            .iter()
            .filter(|o| o.parent_entity_id.as_deref() == Some(web.id.as_str()))
            .map(|o| p.entities.iter().find(|e| e.id == o.entity_id).unwrap())
            .filter(|e| e.kind == EntityKind::Component)
            .map(|e| e.name.clone())
            .collect();
        stages.sort();
        assert_eq!(stages, ["build", "deps"]);
        let packages: Vec<(String, String, Option<String>, Option<String>)> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Packages)
            .map(|r| {
                (
                    name(&r.source),
                    name(&r.target),
                    r.label.clone(),
                    r.proof[0].claim.clone(),
                )
            })
            .collect();
        assert_eq!(packages.len(), 5);
        let claim = |label: &str| {
            packages
                .iter()
                .find(|p| p.2.as_deref() == Some(label))
                .unwrap()
                .3
                .clone()
                .unwrap()
        };
        assert!(packages
            .iter()
            .all(|(s, t, _, _)| s == "web" && t == "build"));
        assert_eq!(
            claim("/usr/share/nginx/html"),
            "copies stage build to /usr/share/nginx/html"
        );
        assert_eq!(
            claim("/etc/nginx/extra"),
            "copies stage build to /etc/nginx/extra, which is web/conf/extra in the source tree"
        );
        // `.dockerignore` excludes it, so it maps to no source path.
        assert_eq!(
            claim("/etc/nginx/secret"),
            "copies stage build to /etc/nginx/secret"
        );
        // ADD may unpack archives, so it is never mapped; `..` stays inside the context.
        assert_eq!(
            claim("/opt/web/added"),
            "copies stage build to /opt/web/added"
        );
        assert_eq!(
            claim("/etc/up/z"),
            "copies stage build to /etc/up/z, which is web/conf/z in the source tree"
        );
        let routes: Vec<(String, String, Option<String>)> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Routes)
            .map(|r| (name(&r.source), name(&r.target), r.label.clone()))
            .collect();
        assert_eq!(
            routes,
            [(
                "proxy".into(),
                "web".into(),
                Some("Host(`example.test`)".into())
            )]
        );
        let notes = compose_notes(&p);
        let has = |text: &str| notes.iter().any(|n| n.message.contains(text));
        for expected in [
            "Router m of multi does not name one Traefik service",
            "Router n of named does not name one Traefik service",
            "RUN in stage deps of web/Dockerfile is opaque",
            "RUN in stage build of web/Dockerfile is opaque",
            "The build of service escape is not a repository path",
            "Service missing builds web/Nope.dockerfile, which is not in the repository",
            "Service untargeted builds a stage that web/Dockerfile does not declare",
            "internal filters Docker containers with constraints",
        ] {
            assert!(has(expected), "{expected}: {notes:#?}");
        }
        assert!(
            !has("Router h"),
            "a service without traefik.enable is not exposed"
        );
    }

    #[test]
    fn notes_are_bounded_and_counted_across_profile_contexts() {
        // Every service has a router that cannot resolve, in 16 profile contexts.
        let mut compose = String::from("x-labels: &labels\n  traefik.http.services.a.loadbalancer.server.port: \"1\"\n  traefik.http.services.b.loadbalancer.server.port: \"2\"\n");
        compose.push_str("services:\n  proxy:\n    image: traefik\n    command: [--providers.docker]\n    volumes: [/var/run/docker.sock:/var/run/docker.sock]\n");
        for p in 0..16 {
            compose.push_str(&format!("  only{p}:\n    image: x\n    profiles: [p{p}]\n"));
        }
        for i in 0..300 {
            compose.push_str(&format!("  s{i}:\n    image: x\n    labels:\n      <<: *labels\n      traefik.http.routers.r{i}.rule: Path(`/{i}`)\n"));
        }
        let p = full_tier(&[("compose.yml", compose.as_bytes())]);
        let coverage = p.coverage.iter().find(|c| c.adapter == "compose").unwrap();
        assert_eq!(coverage.notes.len(), 64);
        // 300 unresolved routers, each noted once across the 17 contexts.
        assert!(
            coverage.omitted_notes >= 300 - 64,
            "{}",
            coverage.omitted_notes
        );
        assert!(coverage.omitted_notes < 600, "{}", coverage.omitted_notes);
    }

    #[test]
    fn long_segments_and_wide_ignore_rules_stay_bounded() {
        // A 3,900-byte segment is never mapped; 250-byte segments under 512
        // 256-byte rules spend the matching budget instead of minutes.
        let long = "a".repeat(3_900);
        let wide = vec!["b".repeat(250); 15].join("/");
        let mut dockerfile =
            format!("FROM base AS s\nRUN x\nFROM base\nCOPY . /\nWORKDIR /{long}\n");
        for i in 0..32 {
            dockerfile.push_str(&format!(
                "COPY --from=s /o x{i}\nCOPY --from=s /o /{wide}/y{i}\n"
            ));
        }
        let ignore: String = (0..512)
            .map(|i| format!("*{}c{i}\n", "a".repeat(250)))
            .collect();
        let started = Instant::now();
        let p = full_tier(&[
            ("compose.yml", b"services:\n  app:\n    build: .\n"),
            ("Dockerfile", dockerfile.as_bytes()),
            (".dockerignore", ignore.as_bytes()),
        ]);
        let elapsed = started.elapsed();
        assert!(elapsed < Duration::from_secs(60), "{elapsed:?}");
        // Labels are bounded to 256 bytes, so equal relations merge; the
        // packaging itself is still claimed.
        assert!(p.relations.iter().any(|r| r.family == Family::Packages));
        assert!(compose_notes(&p)
            .iter()
            .any(|n| n.message.contains("matching budget is spent")));
    }

    #[test]
    fn hostile_builds_and_labels_stay_fast() {
        // One flow-style line holding hundreds of services that share one build, and
        // a Dockerfile with every stage copying from every earlier one.
        let mut compose = String::from("{services: {");
        for i in 0..60 {
            compose.push_str(&format!(
                "s{i}: {{build: ., command: [--providers.docker], volumes: [/var/run/docker.sock:/var/run/docker.sock], labels: {{traefik.http.routers.r{i}.rule: x, traefik.http.routers.q{i}.rule: y}}}}, "
            ));
        }
        compose.push_str("}}\n");
        let mut dockerfile = String::new();
        for stage in 0..40 {
            dockerfile.push_str(&format!("FROM base AS s{stage}\nRUN x\n"));
            for earlier in 0..stage {
                dockerfile.push_str(&format!("COPY --from=s{earlier} /a /b{earlier}\n"));
            }
        }
        dockerfile.push_str("COPY . /app\n");
        // Deep packaged paths, and one very long segment, against many
        // .dockerignore rules stay bounded.
        let deep = vec!["d"; 1000].join("/");
        for stage in 0..32 {
            dockerfile.push_str(&format!("COPY --from=s{stage} /o /app/{deep}\n"));
        }
        let ignore: String = (0..512).map(|i| format!("**/x{i}/**\n")).collect();
        // About 20,000 records, inside the budget; the work is linear in them.
        let started = Instant::now();
        let p = full_tier(&[
            ("compose.yml", compose.as_bytes()),
            ("Dockerfile", dockerfile.as_bytes()),
            (".dockerignore", ignore.as_bytes()),
        ]);
        let elapsed = started.elapsed();
        assert!(elapsed < Duration::from_secs(60), "{elapsed:?}");
        assert!(compose_notes(&p)
            .iter()
            .any(|n| n.message.contains("More than 16 services enable")));
        assert!(p.relations.iter().any(|r| r.family == Family::Packages));
        assert!(p.relations.iter().any(|r| r.family == Family::Routes));
    }

    /// A small FastAPI service exercising the binding rules (SM11).
    fn fastapi_fixture(extra: &[(&str, &[u8])]) -> Publication {
        let mut files = fastapi_files();
        files.extend_from_slice(extra);
        full_tier(&files)
    }

    fn fastapi_files() -> Vec<(&'static str, &'static [u8])> {
        vec![
            ("backend/pyproject.toml", b"[project]\nname = \"app\"\nversion = \"0.1.0\"\n"),
            ("backend/app/__init__.py", b""),
            ("backend/app/api/__init__.py", b""),
            ("backend/app/api/routes/__init__.py", b""),
            ("backend/app/core/__init__.py", b""),
            (
                "backend/app/main.py",
                b"from pathlib import Path\nfrom fastapi import FastAPI as Api\nimport app.api.main as api_main\nfrom app.api.routes import unused_mod\nfrom app.core.config import settings\n\nSTATIC = Path(__file__).parent / \"static\"\napp = Api()\napp.include_router(api_main.api_router, prefix=settings.API_V1_STR)\napp.frontend(\"/\", directory=STATIC)\n\n\ndef factory():\n    inner = Api()\n    inner.include_router(api_main.other)\n    return inner\n\n\nmade = factory()\nmade.include_router(api_main.api_router)\n",
            ),
            (
                "backend/app/api/main.py",
                b"from fastapi import APIRouter\nfrom app.api.routes import users, items\nfrom app.core.config import settings\n\napi_router = APIRouter()\napi_router.include_router(users.router)\napi_router.include_router(items.router, prefix=compute())\nother = APIRouter(prefix=\"/o\")\nother = APIRouter(prefix=\"/o2\")\napi_router.include_router(other)\nif settings.MODE != \"prod\":\n    api_router.include_router(users.admin)\n",
            ),
            (
                "backend/app/api/shadow.py",
                b"from fastapi import APIRouter\nfrom app.api.routes import users\n\nr = APIRouter()\nr.include_router(users.router)\nusers = object()\nr.include_router(users.router)\n",
            ),
            (
                "backend/app/api/defaults.py",
                b"from fastapi import APIRouter\nfrom app.core.config import settings\n\nd = APIRouter()\nd2 = APIRouter()\nif settings.API_V1_STR == \"/v9\":\n    d.include_router(d2)\n",
            ),
            ("backend/app/api/routes/users.py", b"from fastapi import APIRouter\n\nrouter = APIRouter(prefix=\"/users\")\nadmin = APIRouter()\n"),
            ("backend/app/api/routes/items.py", b"from fastapi import APIRouter\n\nrouter = APIRouter(tags=[\"items\"])\n"),
            ("backend/app/api/routes/unused_mod.py", b"from fastapi import APIRouter\n\nrouter = APIRouter()\n"),
            (
                "backend/app/core/config.py",
                b"from pydantic import field_validator\nfrom pydantic_settings import BaseSettings, SettingsConfigDict\n\n\nclass Settings(BaseSettings):\n    model_config = SettingsConfigDict(env_prefix=\"APP_\")\n    API_V1_STR: str = \"/api/v1\"\n    MODE: str | None = None\n    DATABASE_URL: str\n\n    @field_validator(\"DATABASE_URL\", mode=\"after\")\n    @classmethod\n    def check(cls, v):\n        return v\n\n\nsettings = Settings()\n",
            ),
            ("backend/app/core/db.py", b"from sqlmodel import create_engine\nfrom app.core.config import settings\n\nengine = create_engine(str(settings.DATABASE_URL), pool_pre_ping=True)\n"),
            ("backend/Dockerfile", b"FROM node:20 AS web\nRUN npm run build\nFROM python:3.12\nWORKDIR /srv\nCOPY backend/app /srv/app\nCOPY --from=web /out /srv/app/static\nCMD [\"uvicorn\", \"app.main:app\"]\n"),
            (
                "compose.yml",
                b"services:\n  api:\n    build:\n      context: .\n      dockerfile: backend/Dockerfile\n    environment:\n      APP_DATABASE_URL: postgresql://db/app\n      APP_MODE: dev\n  db:\n    image: postgres:16\n",
            ),
        ]
    }

    /// WB0: on both tiers, every source group lists, by `entity_files`'
    /// membership, exactly the inventory files it counted, although the full
    /// tier adds records (an app, services) that own paths of their own.
    #[test]
    fn entity_files_membership_matches_file_counts_on_both_tiers() {
        let mut files = fastapi_files();
        files.push((
            "web/package.json",
            b"{\"name\": \"web\", \"version\": \"1.0.0\"}\n",
        ));
        files.push(("web/src/index.js", b"export const a = 1;\n"));
        files.push(("web/src/lib/b.js", b"export const b = 2;\n"));
        // A Cloudflare Worker owns its folder and a Durable Object its file:
        // full-tier records that win those paths over the folder's group.
        files.push((
            "wrangler.jsonc",
            b"{\"name\": \"game-api\", \"main\": \"worker/index.js\", \"durable_objects\": {\"bindings\": [{\"name\": \"ROOMS\", \"class_name\": \"GameRoom\"}]}}\n",
        ));
        files.push((
            "worker/index.js",
            b"export { GameRoom } from './room.js';\nexport default { fetch() {} };\n",
        ));
        files.push((
            "worker/room.js",
            b"export class GameRoom {\n  constructor(state) {}\n}\n",
        ));
        files.push(("worker/util.js", b"export const u = 1;\n"));
        let (structure, full, regular) = tiers(&files);
        assert!(full.entities.len() > structure.entities.len());
        let structure_ids: BTreeSet<&str> =
            structure.entities.iter().map(|e| e.id.as_str()).collect();
        let mut groups = 0;
        for p in [&structure, &full] {
            for (index, entity) in p.entities.iter().enumerate() {
                let mut members = crate::architecture::entity_files::Members::new(p, index);
                let listed = regular.iter().filter(|f| members.contains(f)).count() as u64;
                if entity.kind == EntityKind::SourceGroup {
                    groups += 1;
                    assert_eq!(
                        Some(listed),
                        entity.file_count,
                        "{} in {:?}",
                        entity.name,
                        p.tier
                    );
                }
                // Exactly the structure tier's records are matched by its set.
                if p.tier == Tier::Full {
                    assert_eq!(
                        structure_ids.contains(entity.id.as_str()),
                        entity.adapter == super::super::structure::ADAPTER
                            || DECLARATION_ADAPTERS.contains(&entity.adapter.as_str()),
                        "{}",
                        entity.id
                    );
                }
            }
        }
        assert!(groups >= 4, "{groups}");
        // Over every record instead, the Worker would take its folder's files.
        let all: Vec<&Entity> = full.entities.iter().collect();
        let everything = super::super::structure::Ownership::new(&all, &full.relations);
        let folder = full
            .entities
            .iter()
            .position(|e| e.kind == EntityKind::SourceGroup && e.name == "worker")
            .expect("the worker folder's group");
        let taken = regular
            .iter()
            .filter(|f| {
                everything
                    .owner_of(f)
                    .is_some_and(|owner| everything.chain(owner).contains(&folder))
            })
            .count() as u64;
        assert_eq!(full.entities[folder].file_count, Some(3));
        assert!(taken < 3, "{taken}");
    }

    #[test]
    fn fastapi_bindings_break_exactly_the_dependent_claims() {
        let p = fastapi_fixture(&[]);
        let name = |id: &str| p.entities.iter().find(|e| e.id == id).unwrap().name.clone();
        let registers: BTreeSet<(String, String, Option<String>)> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Registers)
            .map(|r| (name(&r.source), name(&r.target), r.label.clone()))
            .collect();
        let expect =
            |s: &str, t: &str, l: Option<&str>| (s.to_owned(), t.to_owned(), l.map(str::to_owned));
        assert_eq!(
            registers,
            BTreeSet::from([
                // Alias import and a settings default nothing provides.
                expect("app.main:app", "app.api.main:api_router", Some("/api/v1")),
                expect(
                    "app.api.main:api_router",
                    "app.api.routes.users:router",
                    Some("/users")
                ),
                // A non-literal prefix keeps the registration, not the label.
                expect(
                    "app.api.main:api_router",
                    "app.api.routes.items:router",
                    None
                ),
                // Reassignment: the second router is the one included.
                expect("app.api.main:api_router", "app.api.main:other", Some("/o2")),
                expect(
                    "app.api.main:api_router",
                    "app.api.routes.users:admin",
                    None
                ),
                // A condition on a field with a default is shown as text.
                expect("app.api.defaults:d", "app.api.defaults:d2", None),
                // Shadowing breaks only the call after the rebinding.
                expect(
                    "app.api.shadow:r",
                    "app.api.routes.users:router",
                    Some("/users")
                ),
            ])
        );
        // The earlier binding of `other` is its own object; the unused import adds nothing.
        assert!(p
            .entities
            .iter()
            .any(|e| e.name.starts_with("app.api.main:other@L")));
        assert!(p
            .entities
            .iter()
            .any(|e| e.name == "app.api.routes.unused_mod:router"));
        let conditional = p
            .relations
            .iter()
            .find(|r| {
                r.family == Family::Registers && name(&r.target) == "app.api.routes.users:admin"
            })
            .unwrap();
        assert_eq!(conditional.conditions.len(), 1);
        let c = &conditional.conditions[0];
        assert_eq!(
            (c.kind, c.subject.as_str(), c.value.as_deref(), c.negated),
            (
                ConditionKind::EnvironmentEquals,
                "APP_MODE",
                Some("prod"),
                true
            )
        );
        let defaulted = p
            .relations
            .iter()
            .find(|r| r.family == Family::Registers && name(&r.target) == "app.api.defaults:d2")
            .unwrap();
        assert_eq!(defaulted.conditions[0].kind, ConditionKind::Expression);
        // Serving through the image mapping to the stage that fills the directory.
        let serves: Vec<(String, String, Option<String>)> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Serves)
            .map(|r| (name(&r.source), name(&r.target), r.label.clone()))
            .collect();
        assert_eq!(
            serves,
            [(
                "app.main:app".to_owned(),
                "web".to_owned(),
                Some("/".to_owned())
            )]
        );
        // Settings bind to the service that runs the code; the engine to its setting.
        let binds: BTreeSet<(String, String, Option<String>)> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Binds)
            .map(|r| (name(&r.source), name(&r.target), r.label.clone()))
            .collect();
        assert_eq!(
            binds,
            BTreeSet::from([
                expect("DATABASE_URL", "api", Some("APP_DATABASE_URL")),
                expect("MODE", "api", Some("APP_MODE")),
                expect(
                    "app.core.db:engine",
                    "DATABASE_URL",
                    Some("APP_DATABASE_URL")
                ),
            ])
        );
        let notes: Vec<&Note> = p
            .coverage
            .iter()
            .filter(|c| c.adapter == "fastapi" || c.adapter == "binding")
            .flat_map(|c| &c.notes)
            .collect();
        let has = |text: &str| notes.iter().any(|n| n.message.contains(text));
        assert!(has("A validator may rewrite DATABASE_URL"), "{notes:#?}");
        assert!(
            has("include_router at line 7 of backend/app/api/shadow.py"),
            "{notes:#?}"
        );
        assert!(
            has("include_router at line 20 of backend/app/main.py"),
            "the dynamic factory: {notes:#?}"
        );
        assert!(has("is not known statically"), "{notes:#?}");
        // Nothing inside a function is read.
        assert!(!p.entities.iter().any(|e| e.name.contains("inner")));
    }

    #[test]
    fn hostile_python_stays_linear() {
        // Many top-level statements, each looking names up; deep nesting; a large
        // settings class shipped in an image with a large environment.
        let mut main = String::from("from fastapi import FastAPI, APIRouter\napp = FastAPI()\n");
        for i in 0..10_000 {
            main.push_str(&format!("r{i} = APIRouter()\napp.include_router(r{i})\n"));
        }
        // Past the syntax-node bound a module is not read, and says why.
        let huge = format!(
            "from fastapi import APIRouter\n{}",
            "a=b()\n".repeat(170_000)
        );
        let mut deep = String::from("from fastapi import APIRouter\nr = APIRouter()\n");
        for depth in 0..1_000 {
            deep.push_str(&format!("{}if x:\n", "    ".repeat(depth)));
        }
        deep.push_str(&format!("{}r.include_router(r)\n", "    ".repeat(1_000)));
        let mut settings =
            String::from("from pydantic_settings import BaseSettings\n\nclass S(BaseSettings):\n");
        for i in 0..5_000 {
            settings.push_str(&format!("    F{i}: str = \"v\"\n"));
        }
        settings.push_str("\nsettings = S()\n");
        let mut environment = String::from("services:\n  api:\n    build: .\n    environment:\n");
        for i in 0..512 {
            environment.push_str(&format!("      F{i}: x\n"));
        }
        let started = Instant::now();
        let p = full_tier(&[
            (
                "pyproject.toml",
                b"[project]\nname = \"app\"\nversion = \"1\"\n",
            ),
            ("app/__init__.py", b""),
            ("app/main.py", main.as_bytes()),
            ("app/deep.py", deep.as_bytes()),
            ("app/huge.py", huge.as_bytes()),
            ("app/config.py", settings.as_bytes()),
            (
                "Dockerfile",
                b"FROM python\nCOPY . /srv\nCMD [\"python\", \"-m\", \"app\"]\n",
            ),
            ("compose.yml", environment.as_bytes()),
        ]);
        let elapsed = started.elapsed();
        assert!(elapsed < Duration::from_secs(60), "{elapsed:?}");
        let binds = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Binds)
            .count();
        assert_eq!(binds, 512);
        assert!(
            p.relations
                .iter()
                .filter(|r| r.family == Family::Registers)
                .count()
                >= 10_000
        );
        assert!(p.coverage.iter().flat_map(|c| &c.notes).any(|n| n
            .message
            .contains("app/huge.py is not read: it has more than 200,000 syntax nodes")));
    }

    /// A root Python package `app` built into a service that runs it, plus `extra`.
    fn python_repo(compose: &str, extra: &[(&str, &[u8])]) -> Publication {
        let mut files: Vec<(&str, &[u8])> = vec![
            ("pyproject.toml", b"[project]\nname = \"app\"\nversion = \"1\"\n"),
            ("app/__init__.py", b""),
            ("Dockerfile", b"FROM python:3.12\nWORKDIR /srv\nCOPY . /srv\nCMD [\"uvicorn\", \"app.main:app\"]\n"),
            ("compose.yml", compose.as_bytes()),
        ];
        files.extend_from_slice(extra);
        full_tier(&files)
    }

    fn registers_of(p: &Publication) -> BTreeSet<(String, String, Option<String>)> {
        let name = |id: &str| p.entities.iter().find(|e| e.id == id).unwrap().name.clone();
        p.relations
            .iter()
            .filter(|r| r.family == Family::Registers)
            .map(|r| (name(&r.source), name(&r.target), r.label.clone()))
            .collect()
    }

    fn all_notes(p: &Publication) -> Vec<String> {
        p.coverage
            .iter()
            .flat_map(|c| &c.notes)
            .map(|n| n.message.clone())
            .collect()
    }

    #[test]
    fn long_chains_deep_targets_and_inheritance_stay_bounded() {
        let mut elifs = String::from(
            "from fastapi import APIRouter\nr = APIRouter()\nq = APIRouter()\nif x0:\n    a = 1\n",
        );
        for i in 1..20_000 {
            elifs.push_str(&format!("elif x{i}:\n    a = 1\n"));
        }
        elifs.push_str("else:\n    r.include_router(q)\n");
        let tuples = format!(
            "from fastapi import APIRouter\n{}a{} = 1\n",
            "(".repeat(30_000),
            ")".repeat(30_000)
        );
        let mut chain =
            String::from("from pydantic_settings import BaseSettings\n\nclass C0(BaseSettings):\n");
        for i in 0..4_000 {
            chain.push_str(&format!("    F{i}: str = \"v\"\n"));
        }
        for k in 1..1_000 {
            chain.push_str(&format!("\nclass C{k}(C{}):\n    pass\n", k - 1));
        }
        chain.push_str("\nsettings = C999()\n");
        let mut main = String::from("from pathlib import Path\nfrom fastapi import FastAPI\nD = Path(__file__).parent / \"static\"\napp = FastAPI()\n");
        for i in 0..2_000 {
            main.push_str(&format!("app.frontend(\"/x{i}\", directory=D)\n"));
        }
        let mut compose = String::from("services:\n");
        for i in 0..100 {
            compose.push_str(&format!("  s{i}:\n    build: .\n"));
        }
        let ignore: String = (0..512)
            .map(|i| format!("*{}c{i}\n", "a".repeat(120)))
            .collect();
        let started = Instant::now();
        let p = python_repo(
            &compose,
            &[
                ("app/elifs.py", elifs.as_bytes()),
                ("app/tuples.py", tuples.as_bytes()),
                ("app/chain.py", chain.as_bytes()),
                ("app/main.py", main.as_bytes()),
                (".dockerignore", ignore.as_bytes()),
            ],
        );
        let elapsed = started.elapsed();
        assert!(elapsed < Duration::from_secs(60), "{elapsed:?}");
        // Under more than 16 conditions nothing is claimed, and it says so.
        assert!(!registers_of(&p).iter().any(|(s, _, _)| s == "app.elifs:r"));
        assert!(all_notes(&p)
            .iter()
            .any(|n| n.contains("cannot be shown exactly")));
        // Each class's own fields only: 4,000 settings, not 4 million.
        assert_eq!(
            p.entities
                .iter()
                .filter(|e| e.kind == EntityKind::Setting)
                .count(),
            4_000
        );
    }

    #[test]
    fn many_serves_services_and_stacked_validators_stay_bounded() {
        let mut main = String::from("from pathlib import Path\nfrom fastapi import FastAPI\nD = Path(__file__).parent / \"static\"\napp = FastAPI()\n");
        for i in 0..3_000 {
            main.push_str(&format!("app.frontend(\"/\", directory=D / \"d{i}\")\n"));
        }
        let mut validators = String::from("from pydantic import model_validator\nfrom pydantic_settings import BaseSettings\n\n\nclass S(BaseSettings):\n    P: str = \"/p\"\n\n");
        for _ in 0..5_000 {
            validators.push_str("    @model_validator(mode=\"after\")\n");
        }
        validators.push_str("    def v(self):\n");
        for _ in 0..5_000 {
            validators.push_str("        setattr(self, \"P\", self.P)\n");
        }
        validators.push_str("        return self\n");
        let mut compose = String::from("services:\n");
        for i in 0..400 {
            compose.push_str(&format!("  s{i}:\n    build: .\n"));
        }
        let started = Instant::now();
        let p = python_repo(
            &compose,
            &[
                ("app/main.py", main.as_bytes()),
                ("app/settings.py", validators.as_bytes()),
            ],
        );
        let elapsed = started.elapsed();
        assert!(elapsed < Duration::from_secs(60), "{elapsed:?}");
        assert!(all_notes(&p)
            .iter()
            .any(|n| n.contains("A validator may rewrite P")));
    }

    #[test]
    fn rebindings_in_unread_blocks_make_names_unknown() {
        let main = b"from fastapi import FastAPI, APIRouter\napp = FastAPI()\nr1 = APIRouter(prefix=\"/old1\")\nwith ctx():\n    r1 = APIRouter(prefix=\"/new1\")\nr2 = APIRouter(prefix=\"/old2\")\nfor _ in range(1):\n    r2 = APIRouter(prefix=\"/new2\")\nr3 = APIRouter(prefix=\"/old3\")\ntry:\n    pass\nfinally:\n    r3 = APIRouter(prefix=\"/new3\")\nx = r4 = APIRouter(prefix=\"/four\")\nr6 = APIRouter(prefix=\"/old6\")\n\n\ndef f():\n    global r6\n    r6 = APIRouter(prefix=\"/new6\")\n\n\nf()\nr7 = APIRouter(prefix=\"/seven\")\n\n\n@app.get(\"/\")\ndef handler():\n    r7 = 1\n    return r7\n\n\napp.include_router(r1)\napp.include_router(r2)\napp.include_router(r3)\napp.include_router(r4)\napp.include_router(r6)\napp.include_router(r7)\n";
        let p = python_repo(
            "services:\n  api:\n    build: .\n",
            &[("app/main.py", main)],
        );
        let registers = registers_of(&p);
        // The chained target resolves, to the one object both names hold; a
        // function's local of the same name hides nothing.
        assert_eq!(
            registers,
            BTreeSet::from([
                (
                    "app.main:app".to_owned(),
                    "app.main:x".to_owned(),
                    Some("/four".to_owned())
                ),
                (
                    "app.main:app".to_owned(),
                    "app.main:r7".to_owned(),
                    Some("/seven".to_owned())
                ),
            ])
        );
        let notes = all_notes(&p);
        assert_eq!(
            notes
                .iter()
                .filter(|n| n.contains("the application or router is not resolved"))
                .count(),
            4,
            "{notes:#?}"
        );
    }

    #[test]
    fn settings_variables_stay_unknown_when_configured_dynamically() {
        let config = br#"from typing import Annotated
from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict
from fastapi import FastAPI, APIRouter


class A(BaseSettings, env_prefix="ENVA_"):
    P: str = "/a"


class B(BaseSettings):
    model_config = {"env_prefix": "B_"}
    P: str = "/b"


class C(BaseSettings):
    model_config = SettingsConfigDict(**common)
    P: str = "/c"


class D(BaseSettings):
    class Config:
        env_prefix = "D_"

    P: str = "/d"


class E(BaseSettings):
    P: Annotated[str, Field(validation_alias="OTHER")] = "/e"


class G(BaseSettings):
    P: str = "/g"

    @field_validator("P")
    @classmethod
    def v(cls, x):
        return x


class K(BaseSettings):
    P: str = "/k"


a = A()
b = B()
c = C()
d = D()
e = E()
g = G()
h = K(P="/h")
app = FastAPI()
for_each = [APIRouter() for _ in range(1)]
ra = APIRouter()
rb = APIRouter()
rc = APIRouter()
rd = APIRouter()
re = APIRouter()
rg = APIRouter()
rh = APIRouter()
app.include_router(ra, prefix=a.P)
app.include_router(rb, prefix=b.P)
app.include_router(rc, prefix=c.P)
app.include_router(rd, prefix=d.P)
app.include_router(re, prefix=e.P)
app.include_router(rg, prefix=g.P)
app.include_router(rh, prefix=h.P)
"#;
        let p = python_repo(
            "services:\n  api:\n    build: .\n    environment:\n      P: x\n      ENVA_P: x\n",
            &[("app/main.py", config)],
        );
        let registers = registers_of(&p);
        assert_eq!(registers.len(), 7, "{registers:#?}");
        assert!(
            registers.iter().all(|(_, _, label)| label.is_none()),
            "{registers:#?}"
        );
        // Opaque or aliased classes bind nothing; a validated field still binds by name.
        let binds: BTreeSet<String> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Binds)
            .map(|r| r.source.clone())
            .collect();
        let class_of = |id: &str| p.entities.iter().find(|e| e.id == id).unwrap().proof.len();
        assert!(!binds.is_empty());
        for id in &binds {
            let _ = class_of(id);
        }
        let bound: BTreeSet<String> = binds
            .iter()
            .map(|id| {
                crate::architecture::text::decode_path(id.rsplit('.').next().unwrap(), true)
                    .map(|b| String::from_utf8_lossy(&b).into_owned())
                    .unwrap_or_default()
            })
            .collect();
        assert!(
            bound
                .iter()
                .all(|b| b.contains(":G.P") || b.contains(":K.P")),
            "{bound:#?}"
        );
    }

    #[test]
    fn env_files_and_image_env_provide_variables() {
        let main = b"from pydantic_settings import BaseSettings\nfrom fastapi import FastAPI, APIRouter\n\n\nclass S(BaseSettings):\n    P: str = \"/p\"\n    Q: str = \"/q\"\n    R: str = \"/r\"\n\n\ns = S()\napp = FastAPI()\nrp = APIRouter()\nrq = APIRouter()\nrr = APIRouter()\napp.include_router(rp, prefix=s.P)\napp.include_router(rq, prefix=s.Q)\napp.include_router(rr, prefix=s.R)\n";
        let compose = "services:\n  api:\n    build: .\n    env_file: config/api.env\n";
        let p = python_repo(compose, &[
            ("app/main.py", main),
            ("config/api.env", b"P=/secret-from-env-file\n"),
            ("Dockerfile", b"FROM python:3.12\nENV Q=/from-image\nWORKDIR /srv\nCOPY . /srv\nCMD [\"uvicorn\", \"app.main:app\"]\n"),
        ]);
        let labels: BTreeMap<String, Option<String>> = registers_of(&p)
            .into_iter()
            .map(|(_, t, l)| (t, l))
            .collect();
        assert_eq!(labels["app.main:rp"], None, "env_file sets P");
        assert_eq!(labels["app.main:rq"], None, "the image's ENV sets Q");
        assert_eq!(labels["app.main:rr"].as_deref(), Some("/r"));
        assert!(!String::from_utf8(validate::encode_publication(&p))
            .unwrap()
            .contains("secret-from-env-file"));
        // An env_file that is not tracked could set anything.
        let p = python_repo(
            "services:\n  api:\n    build: .\n    env_file: .env.local\n",
            &[("app/main.py", main)],
        );
        assert!(registers_of(&p).iter().all(|(_, _, l)| l.is_none()));
    }

    #[test]
    fn sensitive_condition_literals_are_redacted() {
        let main = b"import os\nfrom pydantic_settings import BaseSettings\nfrom fastapi import FastAPI, APIRouter\n\n\nclass S(BaseSettings):\n    SECRET_KEY: str | None = None\n\n\ns = S()\napp = FastAPI()\nr = APIRouter()\nq = APIRouter()\nif s.SECRET_KEY == \"hunter2-ultra-secret-value\":\n    app.include_router(r)\nif os.environ.get(\"PAYMENT_TOKEN\") == \"tok_live_51Hsecret\":\n    app.include_router(q)\n";
        let p = python_repo(
            "services:\n  api:\n    build: .\n",
            &[("app/main.py", main)],
        );
        let bytes = String::from_utf8(validate::encode_publication(&p)).unwrap();
        assert!(
            !bytes.contains("hunter2-ultra-secret-value") && !bytes.contains("tok_live_51Hsecret")
        );
        let registers = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Registers)
            .count();
        assert_eq!(registers, 2);
        assert!(p
            .relations
            .iter()
            .filter(|r| r.family == Family::Registers)
            .all(|r| r
                .conditions
                .iter()
                .all(|c| c.kind == ConditionKind::Expression && c.subject.contains("<redacted>"))));
    }

    #[test]
    fn services_that_do_not_run_python_get_no_binds() {
        let main = b"from pydantic_settings import BaseSettings\n\n\nclass S(BaseSettings):\n    ENVIRONMENT: str = \"local\"\n\n\ns = S()\n";
        let compose = "services:\n  api:\n    build: .\n    environment:\n      ENVIRONMENT: production\n  web:\n    build:\n      context: .\n      dockerfile: Dockerfile.web\n    environment:\n      ENVIRONMENT: production\n";
        let p = python_repo(
            compose,
            &[
                ("app/main.py", main),
                (
                    "Dockerfile.web",
                    b"FROM node:20\nWORKDIR /web\nCOPY . .\nCMD [\"node\", \"server.js\"]\n",
                ),
            ],
        );
        let targets: BTreeSet<String> = p
            .relations
            .iter()
            .filter(|r| r.family == Family::Binds)
            .map(|r| {
                p.entities
                    .iter()
                    .find(|e| e.id == r.target)
                    .unwrap()
                    .name
                    .clone()
            })
            .collect();
        assert_eq!(targets, BTreeSet::from(["api".to_owned()]));
    }

    #[test]
    fn a_provided_setting_withholds_its_default_prefix() {
        let p = fastapi_fixture(&[(".env", b"APP_API_V1_STR=/secret-value\n")]);
        let bytes = String::from_utf8(validate::encode_publication(&p)).unwrap();
        assert!(
            !bytes.contains("/secret-value"),
            ".env values are never read"
        );
        let main = p
            .relations
            .iter()
            .find(|r| {
                r.family == Family::Registers
                    && p.entities
                        .iter()
                        .any(|e| e.id == r.source && e.name == "app.main:app")
            })
            .unwrap();
        assert_eq!(main.label, None);
    }

    #[test]
    fn a_spent_budget_drops_arrows_before_services() {
        let (_temp, root) = fixture();
        fs::write(
            root.join("compose.yml"),
            "services:\n  api:\n    image: example/api\n    environment:\n      DB_URL: postgres://db/app\n    depends_on: [db]\n  db:\n    image: postgres\n",
        )
        .unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-qm", "compose"]);
        let inventory = capture_with(&root, DEFAULT_LIMITS, &mut || {}).unwrap();
        let budget = crate::architecture::packages::Budget {
            entities: 2,
            relations: 0,
            bytes: 1 << 20,
        };
        let declared = crate::architecture::compose::declarations(&inventory, budget);
        let names: Vec<&str> = declared.entities.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(names, ["api", "db"]);
        assert!(declared.relations.is_empty());
        assert!(declared.notes["compose"]
            .iter()
            .any(|n| n.code == "analysis_budget"));
    }

    #[test]
    fn nested_package_roots_move_under_their_package() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        // `packages/element` is a package nested under the `packages` folder group.
        write(
            "packages/element/package.json",
            r#"{"name": "@x/element", "main": "index.js"}"#,
        );
        for i in 0..4 {
            write(
                &format!("packages/element/src/f{i}.ts"),
                "export const a = 1;\n",
            );
            write(&format!("packages/other/g{i}.ts"), "export const b = 1;\n");
        }
        let (bytes, _) = publish(&root);
        let p = validate::decode_publication(&bytes).unwrap();
        let package = p
            .entities
            .iter()
            .find(|e| e.adapter == "npm" && e.name == "@x/element")
            .unwrap();
        let container = |id: &str| {
            p.relations
                .iter()
                .find(|r| r.family == Family::Contains && r.target == id)
                .map(|r| r.source.clone())
        };
        let groups: Vec<&Entity> = p
            .entities
            .iter()
            .filter(|e| e.kind == EntityKind::SourceGroup)
            .collect();
        // Every group inside the package reaches it through its containers.
        let inside: Vec<&&Entity> = groups
            .iter()
            .filter(|g| {
                g.owned_paths.iter().all(|path| {
                    crate::architecture::text::decode_path(path, false)
                        .is_ok_and(|raw| raw.starts_with(b"packages/element"))
                })
            })
            .collect();
        assert!(
            !inside.is_empty(),
            "the fixture has groups inside the package"
        );
        for group in inside {
            let mut current = group.id.clone();
            let mut reached = false;
            for _ in 0..16 {
                match container(&current) {
                    Some(parent) if parent == package.id => {
                        reached = true;
                        break;
                    }
                    Some(parent) => current = parent,
                    None => break,
                }
            }
            assert!(
                reached,
                "group {} ({:?}) is not under the package",
                group.name, group.owned_paths
            );
        }
    }

    #[test]
    fn hostile_manifests_never_fail_the_structure_tier() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        // A script name past the identifier limit.
        write(
            "long/package.json",
            &format!(
                r#"{{"name": "long", "main": "i.js", "scripts": {{"{}": "x"}}}}"#,
                "s".repeat(3100)
            ),
        );
        // More workspace roots than contexts allowed.
        for i in 0..1001 {
            write(&format!("ws{i:04}/package.json"), r#"{"workspaces": []}"#);
        }
        // An exponential-backtracking glob.
        write(
            "glob/package.json",
            r#"{"private": true, "workspaces": ["*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b"]}"#,
        );
        write(
            &format!("glob/{}/package.json", "a".repeat(60)),
            r#"{"name": "aaa"}"#,
        );
        let started = Instant::now();
        let (bytes, _) = publish(&root);
        assert!(
            started.elapsed() < Duration::from_secs(60),
            "{:?}",
            started.elapsed()
        );
        let publication = crate::architecture::validate::decode_publication(&bytes).unwrap();
        assert!(publication.contexts.len() <= 500);
        let npm = publication
            .coverage
            .iter()
            .find(|c| c.adapter == "npm")
            .unwrap();
        assert!(npm.notes.iter().any(|n| n.code == "analysis_budget"));
        assert!(
            publication
                .entities
                .iter()
                .any(|e| e.id.starts_with("npm:h.")),
            "the long script keeps a hashed ID"
        );
    }

    #[test]
    fn workspace_membership_is_by_whole_path_segments_and_tooling_roots_stay_small() {
        let (_temp, root) = fixture();
        let write = |path: &str, body: &str| {
            let full = root.join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, body).unwrap();
        };
        write(
            "apps/package.json",
            r#"{"private": true, "workspaces": ["*"]}"#,
        );
        write("apps/web/package.json", r#"{"name": "web"}"#);
        write("apps-legacy/package.json", r#"{"name": "legacy"}"#);
        // A tooling-only root next to a Python project at the root.
        write(
            "package.json",
            r#"{"name": "tooling", "private": true, "devDependencies": {"eslint": "9"}, "scripts": {"lint": "eslint ."}}"#,
        );
        write("pyproject.toml", "[project]\nname = \"My_Lib\"\n[tool.uv.sources]\nother-lib = { workspace = true }\n[tool.uv.workspace]\nmembers = [\"other\"]\n");
        write("other/pyproject.toml", "[project]\nname = \"other_lib\"\n");
        write("src/app/main.py", "print()\n");
        let (bytes, _) = publish(&root);
        let publication = crate::architecture::validate::decode_publication(&bytes).unwrap();
        let entity = |name: &str| {
            publication
                .entities
                .iter()
                .find(|e| e.name == name)
                .unwrap_or_else(|| panic!("{name}"))
        };
        let legacy = entity("legacy");
        assert!(
            publication
                .occurrences
                .iter()
                .all(|o| o.entity_id != legacy.id),
            "apps-legacy is not in the apps workspace"
        );
        assert!(publication
            .occurrences
            .iter()
            .any(|o| o.entity_id == entity("web").id));
        let tooling = entity("tooling");
        assert_eq!(
            tooling.owned_paths,
            [crate::architecture::text::encode_path(b"package.json")],
            "a tooling-only root owns only itself"
        );
        assert!(publication
            .relations
            .iter()
            .all(|r| !(r.family == Family::Contains
                && r.source == tooling.id
                && r.target.starts_with("structure:"))));
        assert_eq!(entity("My_Lib").owned_paths, [String::new()]);
        assert!(
            publication
                .relations
                .iter()
                .any(|r| r.family == Family::References
                    && r.source == entity("My_Lib").id
                    && r.target == entity("other_lib").id),
            "PEP 503 names match"
        );
    }

    #[test]
    fn counts_in_notes_have_thousands_separators() {
        let cases = [
            (0, "0"),
            (999, "999"),
            (1_000, "1,000"),
            (16_389, "16,389"),
            (1_234_567, "1,234,567"),
        ];
        for (n, text) in cases {
            assert_eq!(thousands(n), text);
        }
    }

    #[test]
    fn only_project_code_makes_a_map_partial_and_the_note_says_why() {
        let (_temp, root) = fixture();
        let lines =
            |n: usize| "export const value = 1; // a line of ordinary source code\n".repeat(n);
        let mib = 1024 * 1024;
        for dir in ["vendor/lib", "gen", "assets", "src/web"] {
            fs::create_dir_all(root.join(dir)).unwrap();
        }
        // Vendored by folder, generated by the repository's attributes, minified
        // by line length: over 1 MiB, unread, and none of them the project's code.
        fs::write(root.join("vendor/lib/lib.js"), lines(mib * 3 / 2 / 56)).unwrap();
        fs::write(root.join("gen/schema.ts"), lines(mib * 3 / 2 / 56)).unwrap();
        fs::write(
            root.join(".gitattributes"),
            "gen/** linguist-generated\nsrc/web/keep.js -linguist-vendored\n",
        )
        .unwrap();
        fs::write(root.join("assets/app.js"), "x".repeat(mib * 3 / 2)).unwrap();
        fs::write(root.join("src/web/keep.js"), lines(10)).unwrap();
        // A local attributes file is not the repository's own (like a global one).
        fs::write(root.join("local-attributes"), "big.js linguist-vendored\n").unwrap();
        git(
            &root,
            &[
                "config",
                "core.attributesFile",
                root.join("local-attributes").to_str().unwrap(),
            ],
        );
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-q", "-m", "peripheral code"]);
        let notes = |root: &Path, limits: Limits| {
            let inventory = capture_with(root, limits, &mut || {}).unwrap();
            let publication = structure_publication(&input(root), &inventory, limits).unwrap();
            validate::validate(&publication).unwrap();
            let structure = publication
                .coverage
                .into_iter()
                .find(|c| c.adapter == "structure")
                .unwrap();
            (inventory.peripheral, structure.notes)
        };
        let (peripheral, found) = notes(&root, DEFAULT_LIMITS);
        let names: Vec<String> = peripheral
            .iter()
            .map(|p| String::from_utf8_lossy(p).into_owned())
            .collect();
        assert_eq!(
            names,
            ["assets/app.js", "gen/schema.ts", "vendor/lib/lib.js"]
        );
        assert!(
            !found.iter().any(|n| n.code == "analysis_budget"),
            "{found:?}"
        );
        let other = found.iter().find(|n| n.code == "unread_other").unwrap();
        assert!(
            other.message.starts_with("3 other files are not read"),
            "{}",
            other.message
        );

        // Project code over the per-file limit: named, with a note per file.
        fs::write(root.join("src/web/big.js"), lines(mib * 3 / 2 / 56)).unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-q", "-m", "big source"]);
        let (_, found) = notes(&root, DEFAULT_LIMITS);
        let budget = found.iter().find(|n| n.code == "analysis_budget").unwrap();
        assert_eq!(
            budget.message,
            "1 file over 1 MiB wasn't read (src/web/big.js)."
        );
        let file = found
            .iter()
            .find(|n| n.code == "unread_mapped_file")
            .unwrap();
        assert_eq!(
            file.path.as_deref(),
            Some(encode_path(b"src/web/big.js").as_str())
        );
        assert_eq!(file.message, "Not read (over 1 MiB): src/web/big.js");

        // Past the total: the other cause, in the same note.
        let limits = Limits {
            max_kept_bytes: mib as u64,
            ..DEFAULT_LIMITS
        };
        fs::write(root.join("src/web/half.js"), lines(mib * 3 / 4 / 56)).unwrap();
        fs::write(root.join("src/web/more.js"), lines(mib * 3 / 4 / 56)).unwrap();
        git(&root, &["add", "-A"]);
        git(&root, &["commit", "-q", "-m", "two halves"]);
        let (_, found) = notes(&root, limits);
        let budget = found.iter().find(|n| n.code == "analysis_budget").unwrap();
        assert_eq!(
            budget.message,
            "1 file over 1 MiB wasn't read (src/web/big.js). 1 file wasn't read because the analysis reads at most 1 MiB in all."
        );
        assert!(found.iter().any(|n| n.code == "unread_mapped_file"
            && n.message == "Not read (past the 1 MiB in all): src/web/more.js"));
    }

    #[test]
    fn the_analysis_budget_keeps_declarations_first_and_is_order_independent() {
        let (_temp, root) = fixture();
        let size = |path: &str| fs::metadata(root.join(path)).unwrap().len();
        // Room for the declarations only.
        let limits = Limits {
            max_kept_bytes: size("package.json") + size("compose.yml"),
            ..DEFAULT_LIMITS
        };
        let inventory = capture_with(&root, limits, &mut || {}).unwrap();
        let kept: Vec<_> = inventory
            .kept
            .keys()
            .map(|k| String::from_utf8_lossy(k).into_owned())
            .collect();
        assert_eq!(kept, ["compose.yml", "package.json"]);
        assert_eq!(inventory.stats.not_kept, inventory.stats.regular - 2);
        let publication = structure_publication(&input(&root), &inventory, limits).unwrap();
        let structure = publication
            .coverage
            .iter()
            .find(|c| c.adapter == "structure")
            .unwrap();
        assert!(structure.notes.iter().any(|n| n.code == "analysis_budget"));
    }

    #[test]
    fn publication_files_round_trip_and_reject_damage() {
        let (temp, root) = fixture();
        let (_, inventory) = publish(&root);
        let publication = structure_publication(&input(&root), &inventory, DEFAULT_LIMITS).unwrap();
        let dir = files::private_directory(&temp.path().join("out/publications")).unwrap();
        fs::write(temp.path().join("out/publications/.stale.tmp"), "x").unwrap();
        assert_eq!(files::sweep_temporaries(&dir).unwrap(), 1);
        let name = files::file_name(3, Tier::Structure);
        let sha = files::write(&dir, &name, &validate::encode_publication(&publication)).unwrap();
        let (read, checksum) = files::read(&dir, &name).unwrap();
        assert_eq!((read, checksum), (publication, sha));
        assert_eq!(files::latest_generation(&dir).unwrap(), Some(3));
        let path = temp.path().join("out/publications").join(&name);
        let mut bytes = fs::read(&path).unwrap();
        let last = bytes.len() - 1;
        bytes[last] ^= 1;
        fs::write(&path, &bytes).unwrap();
        assert!(files::read(&dir, &name).is_err());
        assert_eq!(
            files::parse_name("12.structure.json"),
            Some((12, Tier::Structure))
        );
        for bad in [
            "012.structure.json",
            "1.other.json",
            ".1.structure.json",
            "1.structure.json.tmp",
        ] {
            assert_eq!(files::parse_name(bad), None, "{bad}");
        }
        files::remove_generation(&dir, 3).unwrap();
        assert_eq!(files::latest_generation(&dir).unwrap(), None);
    }
}
