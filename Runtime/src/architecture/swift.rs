//! SM06.3: SwiftPM and Xcode declarations. Nothing is executed or built.
//!
//! - **SwiftPM:** `Package.swift` is read as a literal subset with the Swift
//!   grammar: `let package = Package(name:, products:, dependencies:, targets:)`.
//!   The package is a `library`, or an `application` when its products are all
//!   executables. Each target is a `component` under it, and `.package(path:)` is a
//!   `references`. Computed pieces are withheld with a note on the package.
//! - **Xcode:** `project.pbxproj` is read with the bounded OpenStep parser. The
//!   project is an `xcode` context. Targets are entities that occur in it:
//!   `application`, `library`, or a test `component`. Shell script phases are
//!   opaque `build_step` entities under their target, and local Swift package
//!   products and target dependencies are `references`.
//! - **Remote packages (SM23):** `.package(url:)` and Xcode's
//!   `XCRemoteSwiftPackageReference` are `external_endpoint` entities named after
//!   the repository, with the version requirement as their detail and the URL as
//!   their reference. `references` come from the targets that link their
//!   products (labelled with the product), or from the package when no target
//!   names one.

use super::model::*;
use super::packages::{b64, join, normalize, parent_dir, record_id, text, Builder, Cite};
use super::text::{encode_path, is_safe_relative};
use crate::swift_index::{args, children, string as literal, text as node_text};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use std::ops::ControlFlow;
use std::time::{Duration, Instant};
use tree_sitter::{Node, ParseOptions, Parser};

type Span = (usize, usize);

/// EN3e: what decides which `Package.swift` files are read: how many, and
/// their bytes (deterministic, so a busy Mac maps what an idle one does). A
/// manifest over `MAX_MANIFEST_BYTES` is withheld.
const MAX_MANIFESTS: usize = 2_000;
const MAX_MANIFESTS_BYTES: usize = 16 * 1024 * 1024;
const MAX_MANIFEST_BYTES: usize = 1024 * 1024;
const MANIFEST_TOO_LARGE: &str = "the manifest is larger than 1 MiB";
const _: () = assert!(
    MAX_MANIFEST_BYTES == 1 << 20,
    "MANIFEST_TOO_LARGE says 1 MiB"
);
/// Safety time limits far above normal use; the budgets above decide.
const PARSE_BUDGET: Duration = Duration::from_secs(60);
const PARSE_FILE: Duration = Duration::from_secs(5);

fn span(node: Node) -> Span {
    (node.start_byte(), node.end_byte())
}

fn callee<'s>(node: Node, source: &'s [u8]) -> &'s str {
    children(node)
        .first()
        .map(|n| node_text(*n, source))
        .unwrap_or("")
}

struct Target {
    name: String,
    callee: String,
    span: Span,
    path: Option<String>,
    /// Literal `.product(name:, package:)` dependencies.
    products: Vec<(String, String, Span)>,
}

/// A `.package(url:)` dependency.
struct Remote {
    url: String,
    requirement: Option<String>,
    span: Span,
}

/// SwiftPM's package identity: the URL's last path segment, without `.git`, in
/// lowercase.
fn package_identity(url: &str) -> String {
    let last = url.trim_end_matches('/').rsplit('/').next().unwrap_or(url);
    last.strip_suffix(".git")
        .unwrap_or(last)
        .to_ascii_lowercase()
}

/// The URL a remote package's ID is built from: redacted, so a token in the URL
/// never reaches an identifier (IDs aren't redacted text).
fn remote_key(url: &str) -> String {
    super::text::redact(&super::text::sanitize_text(url.as_bytes(), 1024))
}

/// The display name of a remote package: the URL's last segment without `.git`.
fn remote_name(url: &str) -> String {
    let last = url.trim_end_matches('/').rsplit('/').next().unwrap_or(url);
    text(last.strip_suffix(".git").unwrap_or(last), 256, "package")
}

struct Manifest {
    path: Vec<u8>,
    dir: Vec<u8>,
    name: Option<(String, Span)>,
    /// The `Package(…)` call, cited when the name is computed.
    call: Option<Span>,
    targets: Vec<Target>,
    /// `Some(true)` when products are declared and all are executables.
    executables: Option<bool>,
    /// Literal product names.
    products: BTreeSet<String>,
    /// `.package(path:)` directories and their spans.
    local: Vec<(Vec<u8>, Span)>,
    /// `.package(url:)` dependencies (SM23).
    remote: Vec<Remote>,
    /// Why parts of the manifest were withheld.
    withheld: Vec<&'static str>,
}

impl Manifest {
    fn kind(&self) -> EntityKind {
        let application = match self.executables {
            Some(all) => all,
            // Without products, SwiftPM offers executables only for executable targets.
            None => {
                let built: Vec<&Target> = self
                    .targets
                    .iter()
                    .filter(|t| t.callee != ".testTarget")
                    .collect();
                !built.is_empty() && built.iter().all(|t| t.callee == ".executableTarget")
            }
        };
        if application {
            EntityKind::Application
        } else {
            EntityKind::Library
        }
    }
}

fn swiftpm_package(dir: &[u8]) -> String {
    record_id("swiftpm", format!("pkg:{}", b64(dir)))
}

/// Reads the literal subset of one `Package.swift`.
fn read_manifest(path: &[u8], source: &[u8], deadline: Instant) -> Manifest {
    let mut m = Manifest {
        path: path.to_vec(),
        dir: parent_dir(path),
        name: None,
        call: None,
        targets: Vec::new(),
        executables: None,
        products: BTreeSet::new(),
        local: Vec::new(),
        remote: Vec::new(),
        withheld: Vec::new(),
    };
    if source.len() > MAX_MANIFEST_BYTES {
        m.withheld.push(MANIFEST_TOO_LARGE);
        return m;
    }
    if std::str::from_utf8(source).is_err() {
        m.withheld.push("the manifest is not UTF-8");
        return m;
    }
    let mut parser = Parser::new();
    if parser
        .set_language(&tree_sitter_swift::LANGUAGE.into())
        .is_err()
    {
        m.withheld.push("the Swift grammar is unavailable");
        return m;
    }
    let file_deadline = deadline.min(Instant::now() + PARSE_FILE);
    let mut cancelled = false;
    let mut cancel = |_: &tree_sitter::ParseState| {
        if Instant::now() >= file_deadline {
            cancelled = true;
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    let mut input = |offset: usize, _: tree_sitter::Point| &source[offset..];
    let tree = parser.parse_with_options(
        &mut input,
        None,
        Some(ParseOptions::new().progress_callback(&mut cancel)),
    );
    let Some(tree) = tree.filter(|t| !t.root_node().has_error() && !cancelled) else {
        m.withheld
            .push("the manifest could not be parsed in time or has syntax errors");
        return m;
    };
    let root = tree.root_node();
    let mut declaration = None;
    for node in children(root) {
        match node.kind() {
            "import_declaration" | "comment" | "multiline_comment" => {}
            "property_declaration"
                if declaration.is_none()
                    && node
                        .child_by_field_name("name")
                        .is_some_and(|n| node_text(n, source) == "package")
                    && node_text(node, source)
                        .trim_start()
                        .starts_with("let package") =>
            {
                declaration = Some(node)
            }
            _ => m
                .withheld
                .push("other top-level code may change the package"),
        }
    }
    let Some(call) = declaration
        .and_then(|d| d.child_by_field_name("value"))
        .filter(|c| c.kind() == "call_expression" && callee(*c, source) == "Package")
    else {
        m.withheld
            .push("the package is not a literal `let package = Package(…)`");
        return m;
    };
    m.call = Some(span(call));
    let Some(arguments) = args(call, source) else {
        m.withheld.push("the package arguments are not all labeled");
        return m;
    };
    match arguments
        .get("name")
        .and_then(|n| literal(*n, source).map(|s| (s, span(*n))))
    {
        Some(name) if !name.0.is_empty() => m.name = Some(name),
        _ => m.withheld.push("the package name is computed"),
    }
    if let Some(products) = arguments.get("products") {
        if products.kind() != "array_literal" {
            m.withheld.push("products are computed");
        } else {
            let kinds: Vec<&str> = children(*products)
                .into_iter()
                .map(|p| callee(p, source))
                .collect();
            for product in children(*products) {
                if let Some(name) = args(product, source)
                    .and_then(|a| a.get("name").copied())
                    .and_then(|n| literal(n, source))
                {
                    m.products.insert(name);
                }
            }
            if kinds
                .iter()
                .any(|k| !matches!(*k, ".library" | ".executable" | ".plugin"))
            {
                m.withheld.push("a product is computed");
            }
            m.executables = Some(!kinds.is_empty() && kinds.iter().all(|k| *k == ".executable"));
        }
    }
    if let Some(dependencies) = arguments.get("dependencies") {
        if dependencies.kind() != "array_literal" {
            m.withheld.push("dependencies are computed");
        } else {
            for dependency in children(*dependencies) {
                if callee(dependency, source) != ".package" {
                    m.withheld.push("a dependency is computed");
                    continue;
                }
                let arguments = args(dependency, source);
                if let Some(url) = arguments
                    .as_ref()
                    .and_then(|a| a.get("url"))
                    .and_then(|n| literal(*n, source))
                {
                    let requirement = arguments.as_ref().and_then(|a| {
                        [
                            ("from", "from"),
                            ("exact", "exactly"),
                            ("branch", "branch"),
                            ("revision", "revision"),
                        ]
                        .into_iter()
                        .find_map(|(label, words)| {
                            a.get(label)
                                .and_then(|n| literal(*n, source))
                                .map(|v| format!("{words} {v}"))
                        })
                    });
                    m.remote.push(Remote {
                        url,
                        requirement,
                        span: span(dependency),
                    });
                    continue;
                }
                let Some(path) = arguments.as_ref().and_then(|a| a.get("path").copied()) else {
                    continue;
                };
                match literal(path, source).and_then(|p| normalize(&join(&m.dir, p.as_bytes()))) {
                    Some(dir) => m.local.push((dir, span(dependency))),
                    None => m
                        .withheld
                        .push("a local dependency path is computed or leaves the repository"),
                }
            }
        }
    }
    match arguments.get("targets") {
        Some(targets) if targets.kind() == "array_literal" => {
            let mut names = BTreeSet::new();
            for target in children(*targets) {
                let kind = callee(target, source);
                let a = args(target, source);
                let name = a
                    .as_ref()
                    .and_then(|a| a.get("name"))
                    .and_then(|n| literal(*n, source));
                match (kind, name) {
                    (
                        ".target" | ".executableTarget" | ".testTarget" | ".systemLibrary"
                        | ".binaryTarget" | ".plugin" | ".macro",
                        Some(name),
                    ) if !name.is_empty() => {
                        if names.insert(name.clone()) {
                            let path = a
                                .as_ref()
                                .and_then(|a| a.get("path"))
                                .and_then(|n| literal(*n, source));
                            // `.product(name:, package:)` dependencies, when literal.
                            let mut products = Vec::new();
                            if let Some(list) = a
                                .as_ref()
                                .and_then(|a| a.get("dependencies"))
                                .filter(|n| n.kind() == "array_literal")
                            {
                                for item in children(*list) {
                                    if callee(item, source) != ".product" {
                                        continue;
                                    }
                                    let product = args(item, source).and_then(|p| {
                                        Some((
                                            literal(*p.get("name")?, source)?,
                                            literal(*p.get("package")?, source)?,
                                        ))
                                    });
                                    if let Some((product, package)) = product {
                                        products.push((product, package, span(item)));
                                    }
                                }
                            }
                            m.targets.push(Target {
                                name,
                                callee: kind.to_owned(),
                                span: span(target),
                                path,
                                products,
                            });
                        }
                    }
                    _ => m.withheld.push("a target is computed"),
                }
            }
        }
        Some(_) => m.withheld.push("targets are computed"),
        None => {}
    }
    m.withheld.sort_unstable();
    m.withheld.dedup();
    m
}

/// The directory a target owns: its literal `path`, or SwiftPM's default.
fn target_root(dir: &[u8], target: &Target) -> Option<Vec<u8>> {
    let relative = match (&target.path, target.callee.as_str()) {
        (Some(path), _) => path.clone(),
        (None, ".testTarget") => format!("Tests/{}", target.name),
        (None, ".plugin") => format!("Plugins/{}", target.name),
        (None, ".binaryTarget") => return None,
        (None, _) => format!("Sources/{}", target.name),
    };
    let root = normalize(&join(dir, relative.as_bytes()))?;
    (super::text::owns(dir, &root) && is_safe_relative(&root)).then_some(root)
}

pub(super) struct SwiftPm {
    manifests: BTreeMap<Vec<u8>, Manifest>,
}

impl SwiftPm {
    pub(super) fn present(&self) -> bool {
        !self.manifests.is_empty()
    }

    pub(super) fn read(b: &mut Builder) -> SwiftPm {
        let deadline = Instant::now() + PARSE_BUDGET;
        let mut manifests = BTreeMap::new();
        let (mut read, mut bytes_read) = (0usize, 0usize);
        for (path, bytes) in &b.inventory.kept {
            if path.rsplit(|c| *c == b'/').next() != Some(b"Package.swift") {
                continue;
            }
            if read == MAX_MANIFESTS
                || bytes_read + bytes.len().min(MAX_MANIFEST_BYTES) > MAX_MANIFESTS_BYTES
            {
                b.note(
                    "swiftpm",
                    "analysis_budget",
                    format!(
                        "Further Package.swift files are not read: the budget ({} manifests, {} MiB) is spent.",
                        super::text::thousands(MAX_MANIFESTS),
                        MAX_MANIFESTS_BYTES >> 20
                    ),
                    Some(path),
                );
                break;
            }
            read += 1;
            bytes_read += bytes.len().min(MAX_MANIFEST_BYTES);
            if Instant::now() >= deadline {
                b.note(
                    "swiftpm",
                    "analysis_budget",
                    "Further Package.swift files are not read: the parsing time budget is spent."
                        .into(),
                    Some(path),
                );
                break;
            }
            let manifest = read_manifest(path, bytes, deadline);
            manifests.insert(manifest.dir.clone(), manifest);
        }
        SwiftPm { manifests }
    }

    pub(super) fn packages(&self, b: &mut Builder) {
        for (dir, m) in &self.manifests {
            let id = swiftpm_package(dir);
            let name = match &m.name {
                Some((name, _)) => text(name, 256, "package"),
                None => text(
                    &String::from_utf8_lossy(if dir.is_empty() {
                        b"Package.swift"
                    } else {
                        dir
                    }),
                    256,
                    "package",
                ),
            };
            let cite: Cite = (&m.path, m.name.as_ref().map(|(_, s)| *s).or(m.call));
            if b.entity(
                "swiftpm",
                id.clone(),
                m.kind(),
                name,
                vec![encode_path(dir)],
                cite,
                None,
                None,
            ) && !m.withheld.is_empty()
            {
                let reasons = m.withheld.join("; ");
                b.note_about(
                    "swiftpm",
                    "manifest_unresolved",
                    format!("Package.swift was not executed and parts are withheld: {reasons}."),
                    Some(&m.path),
                    &id,
                );
            }
        }
    }

    pub(super) fn targets(&self, b: &mut Builder) {
        for (dir, m) in &self.manifests {
            let package = swiftpm_package(dir);
            if !b.entity_ids.contains(&package) {
                continue;
            }
            for target in &m.targets {
                let id = record_id(
                    "swiftpm",
                    format!(
                        "target:{}:{}",
                        b64(dir),
                        URL_SAFE_NO_PAD.encode(target.name.as_bytes())
                    ),
                );
                let owned = target_root(dir, target)
                    .map(|root| vec![encode_path(&root)])
                    .unwrap_or_default();
                if b.entity(
                    "swiftpm",
                    id.clone(),
                    EntityKind::Component,
                    text(&target.name, 256, "target"),
                    owned,
                    (&m.path, Some(target.span)),
                    None,
                    None,
                ) {
                    b.relation("swiftpm", Family::Contains, &package, &id, None, Vec::new());
                }
            }
        }
    }

    /// SM23: `.package(url:)` dependencies, and the targets that link them.
    pub(super) fn remote(&self, b: &mut Builder) {
        for (dir, m) in &self.manifests {
            let package = swiftpm_package(dir);
            if !b.entity_ids.contains(&package) {
                continue;
            }
            for remote in &m.remote {
                let id = record_id(
                    "swiftpm",
                    format!("package:{}", b64(remote_key(&remote.url).as_bytes())),
                );
                let existed = b.entity_ids.contains(&id);
                if !b.entity(
                    "swiftpm",
                    id.clone(),
                    EntityKind::ExternalEndpoint,
                    remote_name(&remote.url),
                    Vec::new(),
                    (&m.path, Some(remote.span)),
                    None,
                    None,
                ) {
                    continue;
                }
                // One URL in several manifests is one entity; the first manifest's
                // requirement (the one its proof cites) is its detail.
                if !existed {
                    let detail = match &remote.requirement {
                        Some(requirement) => format!("Swift package · {requirement}"),
                        None => "Swift package".to_owned(),
                    };
                    b.detail(&id, &detail);
                    let reference = text(&remote.url, 256, "");
                    if !reference.is_empty() {
                        b.update(&id, |e| e.reference = Some(reference));
                    }
                }
                let identity = package_identity(&remote.url);
                let mut linked = false;
                for target in &m.targets {
                    let source = record_id(
                        "swiftpm",
                        format!(
                            "target:{}:{}",
                            b64(dir),
                            URL_SAFE_NO_PAD.encode(target.name.as_bytes())
                        ),
                    );
                    for (product, package_name, product_span) in &target.products {
                        if package_name.to_ascii_lowercase() == identity
                            && b.entity_ids.contains(&source)
                        {
                            linked |= b.relation_with(
                                "swiftpm",
                                Family::References,
                                &source,
                                &id,
                                vec![((&m.path, Some(*product_span)), None)],
                                super::packages::Placement {
                                    context: None,
                                    label: Some(text(product, 256, "product")),
                                    protocol: None,
                                },
                                Vec::new(),
                            );
                        }
                    }
                }
                if !linked {
                    b.relation(
                        "swiftpm",
                        Family::References,
                        &package,
                        &id,
                        Some((&m.path, Some(remote.span))),
                        Vec::new(),
                    );
                }
            }
        }
    }

    /// `.package(path:)` to a package whose manifest is in the repository.
    pub(super) fn references(&self, b: &mut Builder) {
        for (dir, m) in &self.manifests {
            for (target, span) in &m.local {
                if target != dir && self.manifests.contains_key(target) {
                    b.relation(
                        "swiftpm",
                        Family::References,
                        &swiftpm_package(dir),
                        &swiftpm_package(target),
                        Some((&m.path, Some(*span))),
                        Vec::new(),
                    );
                }
            }
        }
    }
}

struct Project {
    path: Vec<u8>,
    /// The directory holding the `.xcodeproj`, where project paths start.
    root: Vec<u8>,
    plist: Value,
    spans: BTreeMap<String, Span>,
    locations: BTreeMap<String, Option<Vec<u8>>>,
}

impl Project {
    fn object(&self, id: &str) -> &Value {
        &self.plist["objects"][id]
    }
    fn list(value: &Value) -> impl Iterator<Item = &str> {
        value
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
    }
    fn cite(&self, id: &str) -> Cite<'_> {
        (&self.path, self.spans.get(id).copied())
    }
    /// The project's targets, each once (merged projects repeat list entries).
    fn targets(&self) -> Vec<&str> {
        let root = self.plist["rootObject"].as_str().unwrap_or("");
        Self::unique(&self.object(root)["targets"])
    }
    /// A list's string entries, each once, in order.
    fn unique(value: &Value) -> Vec<&str> {
        let mut seen = BTreeSet::new();
        Self::list(value).filter(|id| seen.insert(*id)).collect()
    }
    /// A target's synchronized folders, as repository-relative paths.
    fn synchronized(&self, target_id: &str) -> Vec<Vec<u8>> {
        Self::list(&self.object(target_id)["fileSystemSynchronizedGroups"])
            .filter_map(|group| self.locations.get(group).cloned().flatten())
            .collect()
    }
    /// AM3: per native target, the folders its Sources phase compiles from that no
    /// other target of this project does. A folder is the first path segment below
    /// the project's root (files directly in the root, and project or workspace
    /// bundles, give none). A folder another target also compiles from, or that
    /// holds, equals or lies in a synchronized folder, belongs to nobody. Empty when
    /// the project sets its own directory (no locations); `None` past the work budget.
    fn derived_folders(&self, budget: usize) -> Option<BTreeMap<&str, BTreeSet<Vec<u8>>>> {
        let mut compiled: BTreeMap<&str, BTreeSet<Vec<u8>>> = BTreeMap::new();
        if self.locations.is_empty() {
            return Some(compiled);
        }
        let mut work = 0usize;
        let mut charge = || {
            work += 1;
            work <= budget
        };
        for target_id in self.targets() {
            let target = self.object(target_id);
            if target["isa"] != "PBXNativeTarget" {
                continue;
            }
            let folders = compiled.entry(target_id).or_default();
            for phase_id in Self::unique(&target["buildPhases"]) {
                if !charge() {
                    return None;
                }
                let phase = self.object(phase_id);
                if phase["isa"] != "PBXSourcesBuildPhase" {
                    continue;
                }
                for file_id in Self::unique(&phase["files"]) {
                    if !charge() {
                        return None;
                    }
                    let Some(reference) = self.object(file_id)["fileRef"].as_str() else {
                        continue;
                    };
                    let object = self.object(reference);
                    if object["isa"] == "PBXVariantGroup" {
                        // A localized file has no path of its own (its location is its
                        // group's folder): its variants' files say where it is.
                        for child in Self::unique(&object["children"]) {
                            if !charge() {
                                return None;
                            }
                            if let Some(Some(file)) = self.locations.get(child) {
                                folders.extend(self.top_folder(file));
                            }
                        }
                    } else if let Some(Some(file)) = self.locations.get(reference) {
                        folders.extend(self.top_folder(file));
                    }
                }
            }
        }
        let synchronized: Vec<Vec<u8>> = self
            .targets()
            .into_iter()
            .flat_map(|t| self.synchronized(t))
            .collect();
        let mut users: BTreeMap<&[u8], usize> = BTreeMap::new();
        for folder in compiled.values().flatten() {
            *users.entry(folder.as_slice()).or_default() += 1;
        }
        let exclusive = |folder: &Vec<u8>| {
            users.get(folder.as_slice()) == Some(&1)
                && !synchronized
                    .iter()
                    .any(|s| super::text::owns(s, folder) || super::text::owns(folder, s))
        };
        Some(
            compiled
                .iter()
                .map(|(target, folders)| {
                    (
                        *target,
                        folders.iter().filter(|f| exclusive(f)).cloned().collect(),
                    )
                })
                .collect(),
        )
    }
    /// The repository-relative folder of `file`'s first segment below the project's root.
    fn top_folder(&self, file: &[u8]) -> Option<Vec<u8>> {
        let rest = if self.root.is_empty() {
            file
        } else {
            file.strip_prefix(self.root.as_slice())?
                .strip_prefix(b"/")?
        };
        let segment = &rest[..rest.iter().position(|c| *c == b'/')?];
        (!segment.is_empty()
            && !segment.ends_with(b".xcodeproj")
            && !segment.ends_with(b".xcworkspace"))
        .then(|| join(&self.root, segment))
    }
}

/// The `xcode` adapter's version: 2 from AM3, where targets own the folders their
/// Sources phase alone compiles from.
pub(super) const XCODE_VERSION: u64 = 2;
/// The SwiftPM manifest reader's version. 2 (EN3e): manifests are read within
/// a count and byte budget, not the clock, and one over 1 MiB is withheld.
pub(super) const SWIFTPM_VERSION: u64 = 2;

/// Work allowed per project to read which folders its targets compile from (AM3),
/// as for the launch chain's file membership.
const SOURCES_BUDGET: usize = 500_000;

fn xcode_context(project: &[u8]) -> String {
    record_id("xcode", format!("project:{}", b64(project)))
}

pub(super) fn xcode_target(project: &[u8], target: &str) -> String {
    record_id(
        "xcode",
        format!(
            "target:{}:{}",
            b64(project),
            URL_SAFE_NO_PAD.encode(target.as_bytes())
        ),
    )
}

/// An Xcode package requirement in words: "exactly 2.14.2", "up to next major
/// from 1.0.0", "branch main".
fn requirement(value: &Value) -> String {
    let field = |key: &str| value[key].as_str().map(|v| text(v, 64, "?"));
    match (
        value["kind"].as_str(),
        field("version"),
        field("minimumVersion"),
        field("maximumVersion"),
    ) {
        (Some("exactVersion"), Some(v), _, _) => format!("exactly {v}"),
        (Some("upToNextMajorVersion"), _, Some(v), _) => format!("up to next major from {v}"),
        (Some("upToNextMinorVersion"), _, Some(v), _) => format!("up to next minor from {v}"),
        (Some("versionRange"), _, Some(low), Some(high)) => format!("from {low} to before {high}"),
        (Some("branch"), ..) => {
            field("branch").map_or("a branch".into(), |b| format!("branch {b}"))
        }
        (Some("revision"), ..) => {
            field("revision").map_or("a revision".into(), |r| format!("revision {r}"))
        }
        _ => "version not read".into(),
    }
}

/// Kind of a native target from its product type; unknown types are libraries.
fn target_kind(product_type: &str) -> EntityKind {
    let t = product_type
        .strip_prefix("com.apple.product-type.")
        .unwrap_or(product_type);
    if t.starts_with("bundle.unit-test") || t.starts_with("bundle.ui-testing") {
        EntityKind::Component
    } else if t.starts_with("application")
        || t == "tool"
        || t.contains("extension")
        || t.starts_with("xpc-service")
        || t.starts_with("watchkit")
    {
        EntityKind::Application
    } else {
        EntityKind::Library
    }
}

pub(super) struct Xcode {
    projects: Vec<Project>,
    /// Work allowed per project to read the folders its targets compile from.
    sources_budget: usize,
}

impl Xcode {
    pub(super) fn present(&self) -> bool {
        !self.projects.is_empty()
    }

    pub(super) fn read(b: &mut Builder) -> Xcode {
        let mut projects = Vec::new();
        for (path, bytes) in &b.inventory.kept {
            let parts: Vec<&[u8]> = path.rsplit(|c| *c == b'/').take(2).collect();
            if parts.first() != Some(&&b"project.pbxproj"[..])
                || !parts.get(1).is_some_and(|p| p.ends_with(b".xcodeproj"))
            {
                continue;
            }
            match crate::swift_modules::pbxproj(bytes) {
                Ok((plist, spans)) => {
                    let container = parent_dir(path);
                    let root = parent_dir(&container);
                    let locations = crate::swift_modules::locations(&plist, &root);
                    projects.push(Project {
                        path: path.clone(),
                        root,
                        plist,
                        spans,
                        locations,
                    });
                }
                Err(error) => b.note(
                    "xcode",
                    "unsupported_construct",
                    format!("This Xcode project could not be read: {error}."),
                    Some(path),
                ),
            }
        }
        Xcode {
            projects,
            sources_budget: SOURCES_BUDGET,
        }
    }

    pub(super) fn targets(&self, b: &mut Builder) {
        for project in &self.projects {
            let container = parent_dir(&project.path);
            let name = container
                .rsplit(|c| *c == b'/')
                .next()
                .unwrap_or(&container);
            let name = String::from_utf8_lossy(name.strip_suffix(b".xcodeproj").unwrap_or(name))
                .into_owned();
            let context = xcode_context(&project.path);
            let created = b.context(
                "xcode",
                Context {
                    id: context.clone(),
                    kind: ContextKind::Xcode,
                    name: text(&name, 256, "project"),
                    adapter: "xcode".into(),
                    inputs: vec![encode_path(&project.path)],
                    is_default: false,
                    profiles: Vec::new(),
                    parent_id: None,
                    instantiated_by: None,
                },
            );
            if !created {
                continue;
            }
            let derived = project.derived_folders(self.sources_budget);
            if derived.is_none() {
                b.note(
                    "xcode",
                    "analysis_budget",
                    "The folders this project's targets compile from are not read: the project is too large."
                        .into(),
                    Some(&project.path),
                );
            }
            for target_id in project.targets() {
                let target = project.object(target_id);
                let Some(target_name) = target["name"].as_str() else {
                    continue;
                };
                let kind = match target["isa"].as_str() {
                    Some("PBXNativeTarget") => {
                        target_kind(target["productType"].as_str().unwrap_or(""))
                    }
                    Some("PBXAggregateTarget" | "PBXLegacyTarget") => EntityKind::BuildStep,
                    _ => continue,
                };
                // Synchronized folders are the target's sources, and so are the
                // folders its Sources phase alone compiles from (AM3), for an app or
                // library: a test bundle isn't a system, so its folder keeps its own
                // card instead of passing to the repository's.
                let system = matches!(kind, EntityKind::Application | EntityKind::Library);
                let mut paths: Vec<Vec<u8>> = project
                    .synchronized(target_id)
                    .into_iter()
                    .chain(
                        derived
                            .as_ref()
                            .filter(|_| system)
                            .and_then(|d| d.get(target_id))
                            .into_iter()
                            .flatten()
                            .cloned(),
                    )
                    .filter(|path| !path.is_empty() && is_safe_relative(path))
                    .collect::<BTreeSet<_>>()
                    .into_iter()
                    .collect();
                let truncated = paths.len().saturating_sub(MAX_OWNED_PATHS);
                paths.truncate(MAX_OWNED_PATHS);
                let owned: Vec<String> = paths.iter().map(|path| encode_path(path)).collect();
                let unresolved =
                    (kind == EntityKind::BuildStep).then_some("scripted_build_unresolved");
                let owned = if kind == EntityKind::BuildStep {
                    Vec::new()
                } else {
                    owned
                };
                let id = xcode_target(&project.path, target_id);
                if b.entity(
                    "xcode",
                    id.clone(),
                    kind,
                    text(target_name, 256, "target"),
                    owned,
                    project.cite(target_id),
                    None,
                    unresolved,
                ) {
                    b.occurrence(&id, &context);
                    // The note names the entity, so only once it was accepted.
                    if truncated > 0 {
                        b.note_about(
                            "xcode",
                            "owned_paths_truncated",
                            format!(
                                "{truncated} folders of this target are owned by an enclosing group or the repository instead."
                            ),
                            Some(&project.path),
                            &id,
                        );
                    }
                }
            }
        }
    }

    /// Shell script phases, as opaque build steps under their target.
    pub(super) fn phases(&self, b: &mut Builder) {
        for project in &self.projects {
            for target_id in project.targets() {
                let owner = xcode_target(&project.path, target_id);
                if !b.entity_ids.contains(&owner) {
                    continue;
                }
                for phase_id in Project::unique(&project.object(target_id)["buildPhases"]) {
                    let phase = project.object(phase_id);
                    if phase["isa"] != "PBXShellScriptBuildPhase" {
                        continue;
                    }
                    let name = phase["name"]
                        .as_str()
                        .filter(|n| !n.is_empty())
                        .unwrap_or("Run Script");
                    let id = record_id(
                        "xcode",
                        format!(
                            "phase:{}:{}:{}",
                            b64(&project.path),
                            URL_SAFE_NO_PAD.encode(target_id.as_bytes()),
                            URL_SAFE_NO_PAD.encode(phase_id.as_bytes())
                        ),
                    );
                    if b.entity(
                        "xcode",
                        id.clone(),
                        EntityKind::BuildStep,
                        text(name, 256, "script phase"),
                        Vec::new(),
                        project.cite(phase_id),
                        None,
                        Some("scripted_build_unresolved"),
                    ) {
                        // Only what fits the 256-byte detail is read.
                        let mut detail = String::new();
                        for output in Project::list(&phase["outputPaths"]) {
                            detail.push_str(if detail.is_empty() {
                                "Declared outputs: "
                            } else {
                                ", "
                            });
                            let cut = (0..=output.len().min(300))
                                .rev()
                                .find(|i| output.is_char_boundary(*i))
                                .unwrap_or(0);
                            detail.push_str(&output[..cut]);
                            if detail.len() > 256 {
                                break;
                            }
                        }
                        if !detail.is_empty() {
                            b.detail(&id, &detail);
                        }
                        b.relation("xcode", Family::Contains, &owner, &id, None, Vec::new());
                        // SM15: the embedding a script performs stays unresolved, with why.
                        b.note_about(
                            "xcode",
                            "scripted_build_unresolved",
                            "This phase runs a script Noon does not analyze, so what it builds or embeds at its declared outputs is unresolved.".into(),
                            Some(&project.path),
                            &id,
                        );
                    }
                }
            }
        }
    }

    /// Local Swift package products a target uses, and target dependencies.
    pub(super) fn references(&self, b: &mut Builder, swiftpm: &SwiftPm) {
        for project in &self.projects {
            // A project whose context the cap refused has no targets (`targets`
            // skipped it), and nothing may occur in a context that isn't declared.
            let context = xcode_context(&project.path);
            if !b.out.contexts.iter().any(|c| c.id == context) {
                continue;
            }
            let root = project.plist["rootObject"].as_str().unwrap_or("");
            let local: BTreeMap<&str, Vec<u8>> =
                Project::list(&project.object(root)["packageReferences"])
                    .filter(|id| project.object(id)["isa"] == "XCLocalSwiftPackageReference")
                    .filter_map(|id| {
                        let path = project.object(id)["relativePath"].as_str()?;
                        Some((id, normalize(&join(&project.root, path.as_bytes()))?))
                    })
                    .collect();
            // Xcode omits `package` for local packages: the product name then picks
            // the one local package directory that declares it (`None`: ambiguous).
            let mut by_product: BTreeMap<&str, Option<&Vec<u8>>> = BTreeMap::new();
            for dir in local.values().collect::<BTreeSet<_>>() {
                for product in swiftpm
                    .manifests
                    .get(dir)
                    .into_iter()
                    .flat_map(|m| &m.products)
                {
                    by_product
                        .entry(product.as_str())
                        .and_modify(|found| {
                            if *found != Some(dir) {
                                *found = None;
                            }
                        })
                        .or_insert(Some(dir));
                }
            }
            // SM23: remote packages, keyed by URL.
            let mut remote: BTreeMap<&str, String> = BTreeMap::new();
            for reference_id in Project::list(&project.object(root)["packageReferences"]) {
                let reference = project.object(reference_id);
                if reference["isa"] != "XCRemoteSwiftPackageReference" {
                    continue;
                }
                let Some(url) = reference["repositoryURL"].as_str() else {
                    continue;
                };
                let id = record_id(
                    "xcode",
                    format!("package:{}", b64(remote_key(url).as_bytes())),
                );
                let existed = b.entity_ids.contains(&id);
                if !b.entity(
                    "xcode",
                    id.clone(),
                    EntityKind::ExternalEndpoint,
                    remote_name(url),
                    Vec::new(),
                    project.cite(reference_id),
                    None,
                    None,
                ) {
                    continue;
                }
                if !existed {
                    b.detail(
                        &id,
                        &format!("Swift package · {}", requirement(&reference["requirement"])),
                    );
                    let shown = text(url, 256, "");
                    if !shown.is_empty() {
                        b.update(&id, |e| e.reference = Some(shown));
                    }
                }
                // In the views of the projects that use it, not every context's.
                b.occurrence(&id, &xcode_context(&project.path));
                remote.insert(reference_id, id);
            }
            for target_id in project.targets() {
                let source = xcode_target(&project.path, target_id);
                let target = project.object(target_id);
                for dependency_id in Project::unique(&target["packageProductDependencies"]) {
                    let dependency = project.object(dependency_id);
                    if let Some(package) =
                        dependency["package"].as_str().and_then(|p| remote.get(p))
                    {
                        let product = dependency["productName"].as_str().unwrap_or("product");
                        b.relation_with(
                            "xcode",
                            Family::References,
                            &source,
                            package,
                            vec![(project.cite(dependency_id), None)],
                            super::packages::Placement {
                                context: None,
                                label: Some(text(product, 256, "product")),
                                protocol: None,
                            },
                            Vec::new(),
                        );
                        continue;
                    }
                    let dir = match dependency["package"].as_str() {
                        Some(package) => local.get(package),
                        None => dependency["productName"]
                            .as_str()
                            .and_then(|product| by_product.get(product).copied().flatten()),
                    };
                    let Some(dir) = dir else {
                        continue;
                    };
                    if swiftpm.manifests.contains_key(dir) {
                        b.relation(
                            "xcode",
                            Family::References,
                            &source,
                            &swiftpm_package(dir),
                            Some(project.cite(dependency_id)),
                            Vec::new(),
                        );
                    }
                }
                for dependency_id in Project::unique(&target["dependencies"]) {
                    let Some(other) = project.object(dependency_id)["target"].as_str() else {
                        continue;
                    };
                    if other != target_id {
                        b.relation(
                            "xcode",
                            Family::References,
                            &source,
                            &xcode_target(&project.path, other),
                            Some(project.cite(dependency_id)),
                            Vec::new(),
                        );
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod remote_tests {
    use super::*;

    #[test]
    fn a_manifest_over_a_mebibyte_is_withheld() {
        let source = format!(
            "// swift-tools-version:5.9\n{}",
            " ".repeat(MAX_MANIFEST_BYTES)
        );
        let m = read_manifest(
            b"Package.swift",
            source.as_bytes(),
            Instant::now() + PARSE_BUDGET,
        );
        assert_eq!(m.withheld, [MANIFEST_TOO_LARGE]);
    }

    #[test]
    fn remote_packages_have_an_identity_a_name_and_a_requirement_in_words() {
        assert_eq!(
            package_identity("https://github.com/example/Charts.git"),
            "charts"
        );
        assert_eq!(
            package_identity("https://github.com/example/swift-collections/"),
            "swift-collections"
        );
        assert_eq!(
            remote_name("https://github.com/getsentry/sentry-cocoa"),
            "sentry-cocoa"
        );
        // A token in the URL never reaches the identifier.
        let key = remote_key("https://user:ghp_SECRETTOKEN123@github.com/org/Charts.git");
        assert!(!key.contains("SECRETTOKEN"), "{key}");
        let words = |v: serde_json::Value| requirement(&v);
        assert_eq!(
            words(serde_json::json!({"kind": "exactVersion", "version": "2.14.2"})),
            "exactly 2.14.2"
        );
        assert_eq!(
            words(serde_json::json!({"kind": "upToNextMajorVersion", "minimumVersion": "1.0.0"})),
            "up to next major from 1.0.0"
        );
        assert_eq!(
            words(
                serde_json::json!({"kind": "versionRange", "minimumVersion": "1.0.0", "maximumVersion": "2.0.0"})
            ),
            "from 1.0.0 to before 2.0.0"
        );
        assert_eq!(
            words(serde_json::json!({"kind": "branch", "branch": "main"})),
            "branch main"
        );
        assert_eq!(
            words(serde_json::json!({"kind": "somethingNew"})),
            "version not read"
        );
    }
}

#[cfg(test)]
mod classic_tests {
    use super::*;
    use crate::architecture::inventory::{Entry, Inventory, Kind, Stats};

    fn inventory(path: &[u8], pbx: &str) -> Inventory {
        Inventory {
            entries: vec![Entry {
                path: path.to_vec(),
                kind: Kind::Regular {
                    digest: [0; 32],
                    size: pbx.len() as u64,
                    executable: false,
                    oversized: false,
                },
            }],
            kept: [(path.to_vec(), pbx.as_bytes().to_vec())]
                .into_iter()
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        }
    }

    /// Each target's owned paths, decoded, by name; and the notes' codes.
    fn owned(budget: Option<usize>) -> (BTreeMap<String, Vec<String>>, Vec<String>) {
        let inventory = inventory(b"ios/Demo.xcodeproj/project.pbxproj", CLASSIC);
        let mut b = Builder::new(
            &inventory,
            super::super::packages::Budget {
                entities: 40_000,
                relations: 80_000,
                bytes: 32 * 1024 * 1024,
            },
        );
        let mut xcode = Xcode::read(&mut b);
        if let Some(budget) = budget {
            xcode.sources_budget = budget;
        }
        xcode.targets(&mut b);
        let decode = |p: &String| {
            String::from_utf8(super::super::text::decode_path(p, true).unwrap()).unwrap()
        };
        let owned = b
            .out
            .entities
            .iter()
            .filter(|e| e.adapter == "xcode")
            .map(|e| (e.name.clone(), e.owned_paths.iter().map(decode).collect()))
            .collect();
        let notes = b
            .out
            .notes
            .values()
            .flatten()
            .map(|n| n.code.clone())
            .collect();
        (owned, notes)
    }

    #[test]
    fn a_classic_target_owns_the_folders_only_it_compiles_from() {
        let (owned, notes) = owned(None);
        // App compiles App/A, App/B, Shared/S, main.swift and Ext/E; AppTests
        // compiles AppTests/T and Shared/S; Ext is a synchronized folder.
        assert_eq!(
            owned["App"],
            ["ios/App"],
            "Shared is compiled by two targets, Ext is synchronized, main.swift is in the root"
        );
        // A test bundle isn't a system: its folder stays a folder. It still makes
        // Shared ambiguous for App.
        assert!(owned["AppTests"].is_empty());
        assert_eq!(owned["Ext"], ["ios/Ext"]);
        assert!(owned.values().flatten().all(|p| !p.contains(".xcodeproj")));
        assert!(!notes.contains(&"analysis_budget".to_string()));
    }

    #[test]
    fn a_localized_file_two_targets_compile_makes_its_folder_ambiguous() {
        // Widget compiles `Widget/W.swift` and the localized `Intents.intentdefinition`
        // in `App/` (a variant group without a path of its own), as App does.
        let inventory = inventory(b"Demo.xcodeproj/project.pbxproj", LOCALIZED);
        let mut b = Builder::new(
            &inventory,
            super::super::packages::Budget {
                entities: 40_000,
                relations: 80_000,
                bytes: 32 * 1024 * 1024,
            },
        );
        Xcode::read(&mut b).targets(&mut b);
        let owned = |name: &str| {
            b.out
                .entities
                .iter()
                .find(|e| e.adapter == "xcode" && e.name == name)
                .unwrap()
                .owned_paths
                .clone()
        };
        assert!(owned("App").is_empty(), "{:?}", owned("App"));
        assert_eq!(owned("Widget"), [encode_path(b"Widget")]);
    }

    const LOCALIZED: &str = r#"// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {
		DD0000000000000000000001 = {isa = PBXGroup; children = (DD0000000000000000000002, DD0000000000000000000003); sourceTree = "<group>"; };
		DD0000000000000000000002 = {isa = PBXGroup; children = (DD0000000000000000000011, DD0000000000000000000012); path = App; sourceTree = "<group>"; };
		DD0000000000000000000003 = {isa = PBXGroup; children = (DD0000000000000000000013); path = Widget; sourceTree = "<group>"; };
		DD0000000000000000000011 = {isa = PBXFileReference; path = A.swift; sourceTree = "<group>"; };
		DD0000000000000000000012 = {isa = PBXVariantGroup; children = (DD0000000000000000000014); name = Intents.intentdefinition; sourceTree = "<group>"; };
		DD0000000000000000000014 = {isa = PBXFileReference; name = Base; path = Base.lproj/Intents.intentdefinition; sourceTree = "<group>"; };
		DD0000000000000000000013 = {isa = PBXFileReference; path = W.swift; sourceTree = "<group>"; };
		DD0000000000000000000021 = {isa = PBXBuildFile; fileRef = DD0000000000000000000011; };
		DD0000000000000000000022 = {isa = PBXBuildFile; fileRef = DD0000000000000000000012; };
		DD0000000000000000000023 = {isa = PBXBuildFile; fileRef = DD0000000000000000000013; };
		DD0000000000000000000024 = {isa = PBXBuildFile; fileRef = DD0000000000000000000012; };
		DD0000000000000000000031 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (DD0000000000000000000021, DD0000000000000000000022); runOnlyForDeploymentPostprocessing = 0; };
		DD0000000000000000000032 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (DD0000000000000000000023, DD0000000000000000000024); runOnlyForDeploymentPostprocessing = 0; };
		DD0000000000000000000041 = {isa = PBXNativeTarget; buildPhases = (DD0000000000000000000031); name = App; productName = App; productType = "com.apple.product-type.application"; };
		DD0000000000000000000042 = {isa = PBXNativeTarget; buildPhases = (DD0000000000000000000032); name = Widget; productName = Widget; productType = "com.apple.product-type.framework"; };
		DD0000000000000000000051 = {isa = PBXProject; mainGroup = DD0000000000000000000001; projectDirPath = ""; projectRoot = ""; targets = (DD0000000000000000000041, DD0000000000000000000042); };
	};
	rootObject = DD0000000000000000000051;
}
"#;

    #[test]
    fn past_the_budget_a_target_keeps_only_its_synchronized_folders() {
        let (owned, notes) = owned(Some(3));
        assert!(owned["App"].is_empty() && owned["AppTests"].is_empty());
        assert_eq!(owned["Ext"], ["ios/Ext"]);
        assert!(notes.contains(&"analysis_budget".to_string()), "{notes:?}");
    }

    const CLASSIC: &str = r#"// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {
		CC0000000000000000000001 = {isa = PBXGroup; children = (CC0000000000000000000002, CC0000000000000000000003, CC0000000000000000000004, CC0000000000000000000015, CC0000000000000000000016, CC0000000000000000000017); sourceTree = "<group>"; };
		CC0000000000000000000002 = {isa = PBXGroup; children = (CC0000000000000000000011, CC0000000000000000000012); path = App; sourceTree = "<group>"; };
		CC0000000000000000000003 = {isa = PBXGroup; children = (CC0000000000000000000013); path = Shared; sourceTree = "<group>"; };
		CC0000000000000000000004 = {isa = PBXGroup; children = (CC0000000000000000000014); path = AppTests; sourceTree = "<group>"; };
		CC0000000000000000000011 = {isa = PBXFileReference; path = A.swift; sourceTree = "<group>"; };
		CC0000000000000000000012 = {isa = PBXFileReference; path = B.swift; sourceTree = "<group>"; };
		CC0000000000000000000013 = {isa = PBXFileReference; path = S.swift; sourceTree = "<group>"; };
		CC0000000000000000000014 = {isa = PBXFileReference; path = T.swift; sourceTree = "<group>"; };
		CC0000000000000000000015 = {isa = PBXFileReference; path = main.swift; sourceTree = "<group>"; };
		CC0000000000000000000016 = {isa = PBXFileReference; path = Ext/E.swift; sourceTree = "<group>"; };
		CC0000000000000000000017 = {isa = PBXFileSystemSynchronizedRootGroup; path = Ext; sourceTree = "<group>"; };
		CC0000000000000000000021 = {isa = PBXBuildFile; fileRef = CC0000000000000000000011; };
		CC0000000000000000000022 = {isa = PBXBuildFile; fileRef = CC0000000000000000000012; };
		CC0000000000000000000023 = {isa = PBXBuildFile; fileRef = CC0000000000000000000013; };
		CC0000000000000000000024 = {isa = PBXBuildFile; fileRef = CC0000000000000000000015; };
		CC0000000000000000000025 = {isa = PBXBuildFile; fileRef = CC0000000000000000000016; };
		CC0000000000000000000026 = {isa = PBXBuildFile; fileRef = CC0000000000000000000014; };
		CC0000000000000000000027 = {isa = PBXBuildFile; fileRef = CC0000000000000000000013; };
		CC0000000000000000000031 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (CC0000000000000000000021, CC0000000000000000000022, CC0000000000000000000023, CC0000000000000000000024, CC0000000000000000000025); runOnlyForDeploymentPostprocessing = 0; };
		CC0000000000000000000032 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (CC0000000000000000000026, CC0000000000000000000027); runOnlyForDeploymentPostprocessing = 0; };
		CC0000000000000000000041 = {isa = PBXNativeTarget; buildPhases = (CC0000000000000000000031); name = App; productName = App; productType = "com.apple.product-type.application"; };
		CC0000000000000000000042 = {isa = PBXNativeTarget; buildPhases = (CC0000000000000000000032); name = AppTests; productName = AppTests; productType = "com.apple.product-type.bundle.unit-test"; };
		CC0000000000000000000043 = {isa = PBXNativeTarget; buildPhases = (); fileSystemSynchronizedGroups = (CC0000000000000000000017); name = Ext; productName = Ext; productType = "com.apple.product-type.app-extension"; };
		CC0000000000000000000051 = {isa = PBXProject; mainGroup = CC0000000000000000000001; projectDirPath = ""; projectRoot = ""; targets = (CC0000000000000000000041, CC0000000000000000000042, CC0000000000000000000043); };
	};
	rootObject = CC0000000000000000000051;
}
"#;
}

#[cfg(test)]
mod context_cap_tests {
    use super::*;
    use crate::architecture::inventory::{Entry, Inventory, Kind, Stats};

    #[test]
    fn a_project_whose_context_the_cap_refused_declares_no_remote_packages() {
        let path = b"Demo/Demo.xcodeproj/project.pbxproj".to_vec();
        let inventory = Inventory {
            entries: vec![Entry {
                path: path.clone(),
                kind: Kind::Regular {
                    digest: [0; 32],
                    size: PBX.len() as u64,
                    executable: false,
                    oversized: false,
                },
            }],
            kept: [(path, PBX.as_bytes().to_vec())].into_iter().collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        };
        let budget = super::super::packages::Budget {
            entities: 40_000,
            relations: 80_000,
            bytes: 32 * 1024 * 1024,
        };
        for full in [false, true] {
            let mut b = Builder::new(&inventory, budget);
            if full {
                // Earlier adapters (npm, Python, Cargo) have used every context.
                for i in 0..super::super::packages::MAX_DECLARED_CONTEXTS {
                    b.context(
                        "npm",
                        Context {
                            id: record_id("npm", format!("ws:{i}")),
                            kind: ContextKind::Npm,
                            name: format!("w{i}"),
                            adapter: "npm".into(),
                            inputs: Vec::new(),
                            is_default: false,
                            profiles: Vec::new(),
                            parent_id: None,
                            instantiated_by: None,
                        },
                    );
                }
            }
            let swiftpm = SwiftPm::read(&mut b);
            let xcode = Xcode::read(&mut b);
            xcode.targets(&mut b);
            xcode.references(&mut b, &swiftpm);
            let remote = b
                .out
                .entities
                .iter()
                .any(|e| e.kind == EntityKind::ExternalEndpoint);
            let contexts: std::collections::BTreeSet<&str> =
                b.out.contexts.iter().map(|c| c.id.as_str()).collect();
            assert!(
                b.out
                    .occurrences
                    .iter()
                    .all(|o| contexts.contains(o.context_id.as_str())),
                "every occurrence is in a declared context"
            );
            assert_eq!(
                remote, !full,
                "the remote package exists only with its project's context"
            );
        }
    }

    const PBX: &str = "// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 77;\n\tobjects = {\n\n/* Begin PBXFileSystemSynchronizedRootGroup section */\n\t\tAA0000000000000000000002 /* App */ = {\n\t\t\tisa = PBXFileSystemSynchronizedRootGroup;\n\t\t\tpath = App;\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n/* End PBXFileSystemSynchronizedRootGroup section */\n\n/* Begin PBXGroup section */\n\t\tAA0000000000000000000001 = {\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n\t\t\t\tAA0000000000000000000002 /* App */,\n\t\t\t);\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n/* End PBXGroup section */\n\n/* Begin PBXNativeTarget section */\n\t\tAA0000000000000000000010 /* App */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildPhases = (\n\t\t\t);\n\t\t\tdependencies = (\n\t\t\t);\n\t\t\tfileSystemSynchronizedGroups = (\n\t\t\t\tAA0000000000000000000002 /* App */,\n\t\t\t);\n\t\t\tname = App;\n\t\t\tpackageProductDependencies = (\n\t\t\t\tAA0000000000000000000031 /* Sparkline */,\n\t\t\t);\n\t\t\tproductName = App;\n\t\t\tproductType = \"com.apple.product-type.application\";\n\t\t};\n/* End PBXNativeTarget section */\n\n/* Begin PBXProject section */\n\t\tAA0000000000000000000020 /* Project object */ = {\n\t\t\tisa = PBXProject;\n\t\t\tmainGroup = AA0000000000000000000001;\n\t\t\tpackageReferences = (\n\t\t\t\tAA0000000000000000000030 /* XCRemoteSwiftPackageReference \"Sparkline\" */,\n\t\t\t);\n\t\t\tprojectDirPath = \"\";\n\t\t\tprojectRoot = \"\";\n\t\t\ttargets = (\n\t\t\t\tAA0000000000000000000010 /* App */,\n\t\t\t);\n\t\t};\n/* End PBXProject section */\n\n/* Begin XCRemoteSwiftPackageReference section */\n\t\tAA0000000000000000000030 /* XCRemoteSwiftPackageReference \"Sparkline\" */ = {\n\t\t\tisa = XCRemoteSwiftPackageReference;\n\t\t\trepositoryURL = \"https://github.com/example/Sparkline\";\n\t\t\trequirement = {\n\t\t\t\tkind = upToNextMajorVersion;\n\t\t\t\tminimumVersion = 2.0.0;\n\t\t\t};\n\t\t};\n/* End XCRemoteSwiftPackageReference section */\n\n/* Begin XCSwiftPackageProductDependency section */\n\t\tAA0000000000000000000031 /* Sparkline */ = {\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t\tpackage = AA0000000000000000000030 /* XCRemoteSwiftPackageReference \"Sparkline\" */;\n\t\t\tproductName = Sparkline;\n\t\t};\n/* End XCSwiftPackageProductDependency section */\n\t};\n\trootObject = AA0000000000000000000020 /* Project object */;\n}\n";
}
