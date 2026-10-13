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

/// Total time for parsing manifests, and per manifest.
const PARSE_BUDGET: Duration = Duration::from_secs(10);
const PARSE_FILE: Duration = Duration::from_secs(1);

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
        withheld: Vec::new(),
    };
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
                let Some(path) = args(dependency, source).and_then(|a| a.get("path").copied())
                else {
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
                            m.targets.push(Target {
                                name,
                                callee: kind.to_owned(),
                                span: span(target),
                                path,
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
        for (path, bytes) in &b.inventory.kept {
            if path.rsplit(|c| *c == b'/').next() != Some(b"Package.swift") {
                continue;
            }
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
}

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
        Xcode { projects }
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
                // Synchronized folders are the target's sources.
                let owned: Vec<String> = Project::list(&target["fileSystemSynchronizedGroups"])
                    .filter_map(|group| project.locations.get(group).cloned().flatten())
                    .filter(|path| !path.is_empty() && is_safe_relative(path))
                    .collect::<BTreeSet<_>>()
                    .into_iter()
                    .map(|path| encode_path(&path))
                    .collect();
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
                            "This phase runs a script Atlas does not analyze, so what it builds or embeds at its declared outputs is unresolved.".into(),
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
            for target_id in project.targets() {
                let source = xcode_target(&project.path, target_id);
                let target = project.object(target_id);
                for dependency_id in Project::unique(&target["packageProductDependencies"]) {
                    let dependency = project.object(dependency_id);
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
