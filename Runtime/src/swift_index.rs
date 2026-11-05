//! Conservative Swift syntax references, scoped by statically observed target membership.
use crate::{
    graph::{hash_field, identity, Diagnostic},
    js_index::{Analysis, Edge, Evidence, Location},
    swift_modules,
};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    ops::ControlFlow,
    sync::Arc,
    time::{Duration, Instant},
};
use tree_sitter::{Node, ParseOptions, Parser};

pub const SETTINGS: &str =
    "swift-grammar-0.7.3/explicit-type-v4/static-spm-pbx-v3/semantic-import-v2/1MiB-32MiB-50000/3s-100ms/nodes-200000";
pub const SCOPE: &str = "Swift syntax: explicit nominal type annotations/inheritance/extensions, resolved only to a unique visible top-level declaration within a statically observed SwiftPM/Xcode target or an explicitly imported local SwiftPM dependency. Comments/strings, inferred calls, member resolution, macros, conditional references, nested/shadowed/ambiguous names and unknown target membership do not establish edges. Unparsed files block candidate names conservatively; unavailable source or generated-name scopes withhold target resolution. Syntax evidence is not compiler semantic verification. External SDK/package imports remain unresolved. Existing compiler indexes are opt-in; repository builds/scripts are never run automatically.";
#[derive(Default, Clone, Serialize, Deserialize)]
pub struct Module {
    pub key: String,
    pub name: String,
    pub roots: Vec<Vec<u8>>,
    pub files: Vec<Vec<u8>>,
    pub excludes: Vec<Vec<u8>>,
    pub dependencies: Vec<String>,
    pub qualified_name: Option<String>,
}
#[derive(Clone, Serialize, Deserialize)]
struct Declaration {
    name: String,
    location: Location,
    private: bool,
    exported: bool,
}
#[derive(Clone, Serialize, Deserialize)]
struct Reference {
    name: String,
    location: Location,
    offset: usize,
    in_member_scope: bool,
}
#[derive(Default, Clone, Serialize, Deserialize)]
pub struct Parsed {
    declarations: Vec<Declaration>,
    references: Vec<Reference>,
    imports: Vec<String>,
    blocked: BTreeSet<String>,
    unsafe_scope: bool,
    uncertain_names: Option<BTreeSet<String>>,
    unknown_member_attribute: bool,
    pub modules: Vec<Module>,
    diagnostics: BTreeMap<String, usize>,
}
impl Parsed {
    pub fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
    }
    /// LM5c: the parse as another file's resolution reads it (its
    /// declarations, blocked and uncertain names, flags and modules), without
    /// its own type references.
    pub(crate) fn context(mut self) -> Self {
        self.references.clear();
        self
    }
}
fn basename(raw: &[u8]) -> &[u8] {
    raw.rsplit(|b| *b == b'/').next().unwrap_or(raw)
}
pub(crate) fn manifest(raw: &[u8]) -> bool {
    basename(raw) == b"Package.swift"
        || (basename(raw).starts_with(b"Package@swift-") && raw.ends_with(b".swift"))
}
fn parent(raw: &[u8]) -> &[u8] {
    raw.iter()
        .rposition(|b| *b == b'/')
        .map_or(b"", |i| &raw[..i])
}
// Only language/standard-actor attributes with known non-generating behavior are
// accepted without compiler expansion. Unknown attached attributes can be macros.
fn known_attribute(node: Node<'_>, source: &[u8]) -> bool {
    let name = text(node, source)
        .trim_start_matches('@')
        .split(|c: char| c == '(' || c.is_whitespace())
        .next()
        .unwrap_or("");
    matches!(
        name,
        "main"
            | "MainActor"
            | "Swift.MainActor"
            | "available"
            | "Sendable"
            | "escaping"
            | "autoclosure"
            | "convention"
            | "objc"
            | "objcMembers"
            | "nonobjc"
            | "NSManaged"
            | "IBOutlet"
            | "IBAction"
            | "IBDesignable"
            | "IBInspectable"
            | "inline"
            | "inlinable"
            | "usableFromInline"
            | "discardableResult"
            | "frozen"
            | "unknown"
            | "warn_unqualified_access"
            | "preconcurrency"
            | "unchecked"
            | "retroactive"
            | "propertyWrapper"
            | "resultBuilder"
            | "globalActor"
            | "dynamicCallable"
            | "dynamicMemberLookup"
            | "_cdecl"
            | "_silgen_name"
            | "_transparent"
            | "_alwaysEmitIntoClient"
            | "_disfavoredOverload"
    )
}
fn member_scope(node: Node<'_>) -> (bool, bool) {
    let mut current = node.parent();
    let mut member = false;
    let mut uncertain = false;
    let mut depth = 0;
    while let Some(n) = current {
        depth += 1;
        if depth > 128 {
            return (true, true);
        }
        if matches!(n.kind(), "class_body" | "enum_class_body" | "protocol_body") {
            member = true;
            if let Some(declaration) = n.parent() {
                uncertain |= declaration
                    .child_by_field_name("name")
                    .is_some_and(|name| name.kind() != "type_identifier")
                    || children(declaration)
                        .iter()
                        .any(|child| child.kind() == "inheritance_specifier");
            }
        }
        current = n.parent();
    }
    (member, uncertain)
}
pub fn supported(raw: &[u8]) -> bool {
    raw.ends_with(b".swift") || raw.ends_with(b".xcodeproj/project.pbxproj")
}
pub(crate) fn text<'a>(node: Node<'_>, source: &'a [u8]) -> &'a str {
    std::str::from_utf8(&source[node.byte_range()]).unwrap_or("")
}
pub(crate) fn children(node: Node<'_>) -> Vec<Node<'_>> {
    let mut cursor = node.walk();
    node.named_children(&mut cursor).collect()
}
fn location(node: Node<'_>) -> Location {
    let p = node.start_position();
    Location {
        line: p.row + 1,
        column: p.column + 1,
    }
}
pub(crate) fn string(node: Node<'_>, source: &[u8]) -> Option<String> {
    if node.kind() != "line_string_literal" {
        return None;
    }
    let value = text(node, source);
    if value.contains('\\') || value.contains('\n') {
        return None;
    }
    Some(value.strip_prefix('"')?.strip_suffix('"')?.into())
}
pub(crate) fn args<'a>(node: Node<'a>, source: &[u8]) -> Option<BTreeMap<String, Node<'a>>> {
    let suffix = children(node)
        .into_iter()
        .find(|n| n.kind() == "call_suffix")?;
    let values = children(suffix)
        .into_iter()
        .find(|n| n.kind() == "value_arguments")?;
    let mut result = BTreeMap::new();
    for arg in children(values) {
        let name = text(arg.child_by_field_name("name")?, source).to_string();
        let value = arg.child_by_field_name("value")?;
        if result.insert(name, value).is_some() {
            return None;
        }
    }
    Some(result)
}
fn strings(node: Node<'_>, source: &[u8]) -> Option<Vec<String>> {
    if node.kind() != "array_literal" {
        return None;
    }
    children(node)
        .into_iter()
        .map(|n| string(n, source))
        .collect()
}
/// `lenient`: target dependencies that aren't plain names (`.product(…)`,
/// `.target(name:)`) leave the manifest readable with no dependencies, for the
/// map's same-module mode, which never uses them (SM23).
fn package(raw: &[u8], root: Node<'_>, source: &[u8], lenient: bool) -> Option<Vec<Module>> {
    if children(root).iter().any(|n| {
        !matches!(
            n.kind(),
            "import_declaration" | "property_declaration" | "comment" | "multiline_comment"
        )
    }) {
        return None;
    }
    let declarations: Vec<_> = children(root)
        .into_iter()
        .filter(|n| {
            n.kind() == "property_declaration"
                && n.child_by_field_name("name")
                    .is_some_and(|n| text(n, source) == "package")
        })
        .collect();
    if declarations.len() != 1
        || !text(declarations[0], source)
            .trim_start()
            .starts_with("let package")
        || children(root)
            .iter()
            .filter(|n| n.kind() == "property_declaration")
            .count()
            != 1
    {
        return None;
    }
    let call = declarations[0].child_by_field_name("value")?;
    if call.kind() != "call_expression"
        || children(call)
            .first()
            .is_none_or(|n| text(*n, source) != "Package")
    {
        return None;
    }
    let arguments = args(call, source)?;
    let targets = *arguments.get("targets")?;
    if targets.kind() != "array_literal" {
        return None;
    }
    let parts: Vec<_> = raw.split(|b| *b == b'/').collect();
    let base = parts[..parts.len() - 1].join(&b'/');
    let mut result = vec![];
    let mut names = BTreeSet::new();
    for target in children(targets) {
        let callee = children(target)
            .first()
            .map(|n| text(*n, source))
            .unwrap_or("");
        if !matches!(callee, ".target" | ".executableTarget" | ".testTarget") {
            return None;
        }
        let a = args(target, source)?;
        let name = string(*a.get("name")?, source)?;
        if name.is_empty() || !names.insert(name.clone()) {
            return None;
        }
        // Settings/plugins may change definitions/membership or generate source: no guessing.
        if a.keys().any(|key| {
            !matches!(
                key.as_str(),
                "name"
                    | "dependencies"
                    | "path"
                    | "exclude"
                    | "sources"
                    | "resources"
                    | "publicHeadersPath"
            )
        }) {
            return None;
        }
        let path = match a.get("path") {
            Some(n) => string(*n, source)?,
            None => format!(
                "{}/{}",
                if callee == ".testTarget" {
                    "Tests"
                } else {
                    "Sources"
                },
                name
            ),
        };
        let root = swift_modules::relative(&base, &path)?;
        if !swift_modules::contains(&base, &root) {
            return None;
        }
        let mut module = Module {
            key: name.clone(),
            name,
            dependencies: match a.get("dependencies") {
                Some(n) if lenient => strings(*n, source).unwrap_or_default(),
                Some(n) => strings(*n, source)?,
                None => vec![],
            },
            ..Module::default()
        };
        if module
            .name
            .bytes()
            .enumerate()
            .all(|(i, b)| b == b'_' || b.is_ascii_alphabetic() || (i > 0 && b.is_ascii_digit()))
        {
            module.qualified_name = Some(module.name.clone());
        }
        module.roots = match a.get("sources") {
            Some(n) => strings(*n, source)?
                .iter()
                .map(|p| {
                    swift_modules::relative(&root, p).filter(|p| swift_modules::contains(&root, p))
                })
                .collect::<Option<_>>()?,
            None => vec![root.clone()],
        };
        module.excludes = match a.get("exclude") {
            Some(n) => strings(*n, source)?
                .iter()
                .map(|p| {
                    swift_modules::relative(&root, p).filter(|p| swift_modules::contains(&root, p))
                })
                .collect::<Option<_>>()?,
            None => vec![],
        };
        result.push(module);
    }
    Some(result)
}
// A failed parser may omit declarations. Every identifier-shaped byte token in that
// file becomes a potential declaration name, including comments/strings (conservative).
// Macro syntax cannot bound generated names and therefore withholds the entire module.
fn uncertain_names(source: &[u8], root: Node<'_>) -> Option<BTreeSet<String>> {
    let mut code = source.to_vec();
    let mut stack = vec![root];
    let mut visited = 0;
    while let Some(node) = stack.pop() {
        visited += 1;
        if visited > 200_000 {
            return None;
        }
        // Member/peer expansions inside a type cannot add top-level nominal names.
        // This file contributes no references on a parse error, and other files'
        // extension/inherited member lookups are withheld separately.
        if node.kind() == "attribute"
            && (known_attribute(node, source) || member_scope(node).0)
            && !node.has_error()
        {
            code[node.byte_range()].fill(b' ');
            continue;
        }
        if matches!(
            node.kind(),
            "comment"
                | "multiline_comment"
                | "line_string_literal"
                | "multi_line_string_literal"
                | "raw_string_literal"
        ) && !node.has_error()
        {
            code[node.byte_range()].fill(b' ');
        } else {
            stack.extend(children(node));
        }
    }
    // A malformed attached macro can generate names absent from the source text.
    if code.contains(&b'@') {
        return None;
    }
    // Conditional branches can introduce only names appearing in source. Generated
    // macro names cannot be bounded by these tokens and withhold the entire target.
    for (offset, byte) in code.iter().enumerate().filter(|(_, byte)| **byte == b'#') {
        let _ = byte;
        let suffix = &code[offset + 1..];
        if ![b"if".as_slice(), b"elseif", b"else", b"endif"]
            .iter()
            .any(|word| {
                suffix.starts_with(word)
                    && suffix
                        .get(word.len())
                        .is_none_or(|b| !b.is_ascii_alphanumeric() && *b != b'_')
            })
        {
            return None;
        }
    }
    let mut names = BTreeSet::new();
    for token in source.split(|b| b.is_ascii() && !b.is_ascii_alphanumeric() && *b != b'_') {
        if token.is_empty() {
            continue;
        }
        names.insert(std::str::from_utf8(token).ok()?.into());
        if names.len() > 50_000 {
            return None;
        }
    }
    Some(names)
}
fn parse(
    raw: &[u8],
    source: &[u8],
    deadline: Instant,
    file_time: Duration,
    lenient: bool,
) -> Result<Parsed> {
    if raw.ends_with(b".pbxproj") {
        return Ok(swift_modules::xcode(raw, source).unwrap_or_else(|_| {
            let mut p = Parsed::default();
            p.diagnostic("swift_xcode_membership_unsupported");
            p
        }));
    }
    let mut p = Parsed::default();
    if std::str::from_utf8(source).is_err() {
        p.unsafe_scope = true;
        p.diagnostic("swift_invalid_utf8");
        return Ok(p);
    }
    let mut parser = Parser::new();
    parser.set_language(&tree_sitter_swift::LANGUAGE.into())?;
    let file_deadline = deadline.min(Instant::now() + file_time);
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
    let Some(tree) = parser.parse_with_options(
        &mut input,
        None,
        Some(ParseOptions::new().progress_callback(&mut cancel)),
    ) else {
        p.unsafe_scope = true;
        p.diagnostic("swift_time_budget");
        return Ok(p);
    };
    if tree.root_node().has_error() || cancelled {
        p.unsafe_scope = true;
        p.diagnostic("swift_parse_errors");
        p.uncertain_names = uncertain_names(source, tree.root_node());
        return Ok(p);
    }
    let mut stack = vec![tree.root_node()];
    let mut count = 0;
    let mut conditional_references = false;
    let mut unknown_global_attribute = false;
    while let Some(node) = stack.pop() {
        count += 1;
        if count > 200_000 || Instant::now() >= file_deadline {
            p.unsafe_scope = true;
            p.diagnostic("swift_traversal_budget");
            p.declarations.clear();
            p.references.clear();
            return Ok(p);
        }
        match node.kind() {
            "comment"
            | "multiline_comment"
            | "line_string_literal"
            | "multi_line_string_literal"
            | "raw_string_literal"
            | "regex_literal" => continue,
            "attribute" if !known_attribute(node, source) => {
                if member_scope(node).0 {
                    p.unknown_member_attribute = true;
                } else {
                    unknown_global_attribute = true;
                    p.unsafe_scope = true;
                }
                p.diagnostic("swift_attached_attribute_unknown");
            }
            "associatedtype_declaration" => {
                if let Some(name) = node.child_by_field_name("name") {
                    p.blocked
                        .insert(text(name, source).trim_matches('`').into());
                }
            }
            "directive" | "macro_invocation" | "macro_declaration" => {
                // Nested directives cannot introduce top-level nominal declarations.
                // Withhold this file's references while retaining unconditional top-level declarations.
                if node.kind() != "directive"
                    || node.parent().is_none_or(|n| n.kind() == "source_file")
                {
                    p.unsafe_scope = true;
                }
                conditional_references = true;
                p.diagnostic("swift_conditional_or_macro_scope");
            }
            "class_declaration" | "protocol_declaration" | "typealias_declaration" => {
                if let Some(name) = node.child_by_field_name("name") {
                    let value = text(name, source).trim_matches('`').to_string();
                    if name.kind() == "type_identifier"
                        && node.parent().is_some_and(|n| n.kind() == "source_file")
                    {
                        let private = children(node)
                            .into_iter()
                            .filter(|n| n.kind() == "modifiers")
                            .any(|n| {
                                text(n, source)
                                    .split_whitespace()
                                    .any(|s| matches!(s, "private" | "fileprivate"))
                            });
                        p.declarations.push(Declaration {
                            name: value,
                            location: location(name),
                            private,
                            exported: children(node)
                                .into_iter()
                                .filter(|n| n.kind() == "modifiers")
                                .any(|n| {
                                    text(n, source)
                                        .split_whitespace()
                                        .any(|s| matches!(s, "public" | "open"))
                                }),
                        });
                    } else if name.kind() == "type_identifier" {
                        p.blocked.insert(value);
                    }
                }
            }
            "type_parameter" => {
                if let Some(n) = children(node).first() {
                    p.blocked.insert(text(*n, source).trim_matches('`').into());
                }
            }
            "user_type" => {
                let (in_member_scope, needs_inherited_lookup) = member_scope(node);
                if needs_inherited_lookup {
                    p.diagnostic("swift_member_lookup_unsupported");
                    continue;
                }
                let names: Vec<_> = children(node)
                    .into_iter()
                    .filter(|n| n.kind() == "type_identifier")
                    .map(|n| text(n, source).trim_matches('`'))
                    .collect();
                if !names.is_empty() {
                    p.references.push(Reference {
                        name: names.join("."),
                        location: location(node),
                        offset: node.start_byte(),
                        in_member_scope,
                    });
                }
            }
            "import_declaration" => {
                if let Some(n) = children(node)
                    .into_iter()
                    .find(|n| n.kind() == "identifier")
                {
                    p.imports.push(text(n, source).into());
                }
            }
            _ => {}
        }
        let mut next = children(node);
        next.reverse();
        stack.extend(next);
        if p.declarations.len() + p.references.len() > 50_000 {
            p.unsafe_scope = true;
            p.diagnostic("swift_record_budget");
            p.declarations.clear();
            p.references.clear();
            return Ok(p);
        }
    }
    if conditional_references {
        p.references.clear();
        if p.unsafe_scope {
            p.uncertain_names = uncertain_names(source, tree.root_node());
        }
    }
    if unknown_global_attribute {
        p.uncertain_names = None;
        p.references.clear();
    }
    if p.unknown_member_attribute {
        p.references.retain(|r| !r.in_member_scope);
    }
    if manifest(raw) {
        match package(raw, tree.root_node(), source, lenient) {
            Some(modules) if !p.unsafe_scope && basename(raw) == b"Package.swift" => {
                p.modules = modules
            }
            _ => p.diagnostic("swift_package_membership_unsupported"),
        };
        p.declarations.clear();
        p.references.clear();
    }
    Ok(p)
}
pub struct Analyzer {
    deadline: Instant,
    /// Parse time per file: 100 ms for the legacy graph (SM23: generous for the map).
    file_time: Duration,
    /// SM23: resolve only to declarations in the referencing file's own module,
    /// never through an imported local package.
    same_module: bool,
    remaining: usize,
    parsed: BTreeMap<Vec<u8>, Arc<Parsed>>,
    skipped: BTreeSet<Vec<u8>>,
    diagnostics: BTreeMap<String, usize>,
    candidates: usize,
    observations: crate::graph_coverage::Observations,
}
impl Analyzer {
    pub fn new(deadline: Instant) -> Self {
        Self {
            deadline: deadline.min(Instant::now() + Duration::from_secs(3)),
            file_time: Duration::from_millis(100),
            same_module: false,
            remaining: 32 * 1024 * 1024,
            parsed: BTreeMap::new(),
            skipped: BTreeSet::new(),
            diagnostics: BTreeMap::new(),
            observations: Default::default(),
            candidates: 0,
        }
    }
    /// The systems map's mode (SM23): the caller's deadline and per-file time are
    /// safety limits, so the deterministic budgets decide what is read; and
    /// references resolve within their own module only (references between
    /// modules are the manifests' `references`).
    pub fn for_architecture(deadline: Instant, file_time: Duration) -> Self {
        Self {
            deadline,
            file_time,
            same_module: true,
            ..Self::new(deadline)
        }
    }
    fn diagnostic(&mut self, code: &str) {
        *self.diagnostics.entry(code.into()).or_default() += 1;
    }
    fn diagnostic_at(&mut self, raw: &[u8], code: &str) {
        self.diagnostic(code);
        self.observations.record(raw, code, 1);
    }

    pub fn observe(
        &mut self,
        raw: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Parsed>> {
        if !supported(raw) {
            return Ok(None);
        }
        self.candidates += usize::from(raw.ends_with(b".swift") && !manifest(raw));
        let reason = if kind != "regular" {
            Some("swift_nonregular_files")
        } else if length.is_none() {
            Some("swift_file_budget")
        } else if length.unwrap() > self.remaining {
            Some("swift_scan_budget")
        } else if Instant::now() >= self.deadline {
            Some("swift_time_budget")
        } else {
            None
        };
        if let Some(code) = reason {
            self.skipped.insert(raw.to_vec());
            self.diagnostic_at(raw, code);
            return Ok(None);
        }
        self.remaining -= length.unwrap();
        let p = if let Some(p) = retained {
            p
        } else if let Some(source) = source {
            parse(raw, source, self.deadline, self.file_time, self.same_module)?
        } else {
            self.skipped.insert(raw.to_vec());
            self.diagnostic_at(raw, "swift_analysis_unavailable");
            return Ok(None);
        };
        for (code, count) in &p.diagnostics {
            self.observations.record(raw, code, *count);
            *self.diagnostics.entry(code.clone()).or_default() += count;
        }
        self.parsed.insert(raw.to_vec(), Arc::new(p.clone()));
        Ok(Some(p))
    }
    pub fn finish(
        mut self,
        project: &str,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> Analysis {
        let mut owners = BTreeMap::<Vec<u8>, Vec<String>>::new();
        let mut modules = BTreeMap::<String, (&Module, Vec<u8>)>::new();
        let mut scope_work = 0;
        let versioned_roots: BTreeSet<_> = files
            .keys()
            .filter(|raw| manifest(raw) && basename(raw) != b"Package.swift")
            .map(|raw| parent(raw).to_vec())
            .collect();
        let mut counts = self.diagnostics.clone();
        for (manifest, p) in &self.parsed {
            if basename(manifest) == b"Package.swift" && versioned_roots.contains(parent(manifest))
            {
                *counts
                    .entry("swift_package_membership_unsupported".into())
                    .or_default() += 1;
                continue;
            }
            for module in &p.modules {
                if modules.len() >= 500
                    || module.files.len() > 2000
                    || module.roots.len() > 128
                    || module.excludes.len() > 128
                    || module.dependencies.len() > 128
                {
                    return scope_unavailable("swift_scope_budget", self.observations);
                }
                let id = identity(
                    "swift-module",
                    project,
                    &[manifest.as_slice(), b":", module.key.as_bytes()].concat(),
                );
                let explicit: BTreeSet<_> = module.files.iter().collect();
                for raw in files.keys() {
                    scope_work += 1;
                    if scope_work > 2_000_000 || Instant::now() >= self.deadline {
                        return scope_unavailable("swift_scope_budget", self.observations);
                    }
                    if raw.ends_with(b".swift")
                        && !self::manifest(raw)
                        && (explicit.contains(raw)
                            || module
                                .roots
                                .iter()
                                .any(|root| swift_modules::contains(root, raw)))
                        && !module
                            .excludes
                            .iter()
                            .any(|root| swift_modules::contains(root, raw))
                    {
                        owners.entry(raw.clone()).or_default().push(id.clone());
                    }
                }
                modules.insert(id, (module, manifest.clone()));
            }
        }
        let mut ambiguous_modules = BTreeSet::new();
        for ids in owners.values().filter(|ids| ids.len() != 1) {
            ambiguous_modules.extend(ids.iter().cloned());
        }
        let owner: BTreeMap<_, _> = owners
            .into_iter()
            .filter_map(|(path, ids)| {
                if ids.len() == 1 {
                    Some((path, ids[0].clone()))
                } else {
                    None
                }
            })
            .collect();
        let mut unsafe_modules: BTreeSet<_> = owner
            .iter()
            .filter(|(path, _)| {
                self.skipped.contains(*path)
                    || self
                        .parsed
                        .get(*path)
                        .is_none_or(|p| p.unsafe_scope && p.uncertain_names.is_none())
            })
            .map(|(_, id)| id.clone())
            .collect();
        unsafe_modules.extend(ambiguous_modules);
        let mut uncertain_by_module = BTreeMap::<String, BTreeSet<String>>::new();
        for (path, p) in &self.parsed {
            if let (Some(id), Some(names)) = (owner.get(path), &p.uncertain_names) {
                uncertain_by_module
                    .entry(id.clone())
                    .or_default()
                    .extend(names.iter().cloned());
            }
        }
        let mut blocked_by_module = BTreeMap::<String, BTreeSet<String>>::new();
        for (raw, p) in &self.parsed {
            if let Some(id) = owner.get(raw) {
                blocked_by_module
                    .entry(id.clone())
                    .or_default()
                    .extend(p.blocked.iter().cloned());
            }
        }
        let mut declarations = BTreeMap::<(String, String), Vec<(Vec<u8>, Declaration)>>::new();
        for (raw, p) in &self.parsed {
            if let Some(module) = owner.get(raw) {
                for d in &p.declarations {
                    declarations
                        .entry((module.clone(), d.name.clone()))
                        .or_default()
                        .push((raw.clone(), d.clone()));
                }
            }
        }
        let mut evidence = BTreeMap::<String, Vec<Evidence>>::new();
        let mut endpoints = BTreeMap::new();
        let mut attempted = 0;
        let mut bytes = 0;
        'sources: for (raw, p) in &self.parsed {
            if manifest(raw) || !raw.ends_with(b".swift") {
                continue;
            }
            let Some(source_module) = owner.get(raw) else {
                *counts
                    .entry("swift_unknown_target_membership".into())
                    .or_default() += 1;
                self.observations
                    .record(raw, "swift_unknown_target_membership", 1);
                continue;
            };
            if unsafe_modules.contains(source_module) {
                *counts
                    .entry("swift_incomplete_module_scope".into())
                    .or_default() += 1;
                self.observations
                    .record(raw, "swift_incomplete_module_scope", 1);
                continue;
            }
            let (source_info, manifest) = &modules[source_module];
            for r in &p.references {
                attempted += 1;
                if attempted > 50_000 || Instant::now() >= self.deadline {
                    *counts.entry("swift_resolution_budget".into()).or_default() += 1;
                    self.observations.record(raw, "swift_resolution_budget", 1);
                    break 'sources;
                }
                let pieces: Vec<_> = r.name.split('.').collect();
                if pieces.len() > 2 {
                    continue;
                }
                let name = pieces.last().unwrap().to_string();
                if pieces.iter().any(|part| p.blocked.contains(*part))
                    || (pieces.len() == 2
                        && declarations
                            .contains_key(&(source_module.clone(), pieces[0].to_string())))
                {
                    *counts.entry("swift_shadowed_types".into()).or_default() += 1;
                    self.observations.record(raw, "swift_shadowed_types", 1);
                    continue;
                }
                let mut accessible = vec![source_module.clone()];
                for (id, (module, other_manifest)) in &modules {
                    if !self.same_module
                        && other_manifest == manifest
                        && source_info.dependencies.contains(&module.name)
                        && p.imports.contains(&module.name)
                    {
                        accessible.push(id.clone());
                    }
                }
                if pieces.len() == 1
                    && accessible.iter().any(|id| {
                        blocked_by_module
                            .get(id)
                            .is_some_and(|names| names.contains(&name))
                    })
                {
                    *counts.entry("swift_shadowed_types".into()).or_default() += 1;
                    self.observations.record(raw, "swift_shadowed_types", 1);
                    continue;
                }
                if accessible.iter().any(|id| {
                    unsafe_modules.contains(id)
                        || uncertain_by_module
                            .get(id)
                            .is_some_and(|names| names.contains(&name))
                }) {
                    *counts
                        .entry("swift_incomplete_module_scope".into())
                        .or_default() += 1;
                    self.observations
                        .record(raw, "swift_incomplete_module_scope", 1);
                    continue;
                }
                let mut found = vec![];
                for id in accessible {
                    if pieces.len() == 2
                        && modules[&id].0.qualified_name.as_deref() != Some(pieces[0])
                    {
                        continue;
                    }
                    if unsafe_modules.contains(&id) {
                        continue;
                    }
                    if let Some(ds) = declarations.get(&(id.clone(), name.clone())) {
                        for (target, d) in ds {
                            if (!d.private || target == raw) && (id == *source_module || d.exported)
                            {
                                found.push((target, d, id.clone()));
                            }
                        }
                    }
                }
                if found.len() != 1 {
                    if !found.is_empty() {
                        *counts.entry("swift_ambiguous_types".into()).or_default() += 1;
                        self.observations.record(raw, "swift_ambiguous_types", 1);
                    } else {
                        *counts.entry("swift_unresolved_types".into()).or_default() += 1;
                        self.observations.record(raw, "swift_unresolved_types", 1);
                    }
                    continue;
                }
                let (target, d, target_module) = &found[0];
                let source_area = membership[raw].clone();
                let target_area = membership[*target].clone();
                let mut hash = Sha256::new();
                for field in [
                    b"swift-type-v1".as_slice(),
                    source_area.as_bytes(),
                    target_area.as_bytes(),
                ] {
                    hash_field(&mut hash, field);
                }
                let edge_id = format!("edge:{project}:{:x}", hash.finalize());
                let mut hash = Sha256::new();
                for field in [
                    b"swift-type-v1".as_slice(),
                    project.as_bytes(),
                    raw,
                    target.as_slice(),
                    r.name.as_bytes(),
                    &(r.offset as u64).to_be_bytes(),
                ] {
                    hash_field(&mut hash, field);
                }
                let item = Evidence {
                    id: format!("evidence:{project}:{:x}", hash.finalize()),
                    source_file_id: identity("file", project, raw),
                    source_location: r.location.clone(),
                    import_specifier: r.name.clone(),
                    target_file_id: identity("file", project, target),
                    resolver_kind: "swift_unique_explicit_type".into(),
                    target_location: Some(d.location.clone()),
                    module_evidence_file_id: Some(identity("file", project, manifest)),
                    target_module: Some(modules[target_module].0.name.clone()),
                    symbol_usr: None,
                    configuration_file_ids: None,
                    specifier_suffix: None,
                };
                let size = serde_json::to_vec(&item).unwrap().len();
                if bytes + size > 16 * 1024 * 1024 {
                    *counts.entry("swift_evidence_budget".into()).or_default() += 1;
                    self.observations.record(raw, "swift_evidence_budget", 1);
                    continue;
                }
                bytes += size;
                evidence.entry(edge_id.clone()).or_default().push(item);
                endpoints.insert(edge_id, (source_area, target_area));
            }
        }
        if self.candidates > 0 {
            *counts
                .entry("swift_semantic_unavailable".into())
                .or_default() += 1;
        }
        let edges = evidence
            .iter()
            .map(|(id, items)| {
                let (source, target) = &endpoints[id];
                Edge {
                    id: id.clone(),
                    source_area_id: source.clone(),
                    target_area_id: target.clone(),
                    kind: "swift_type_reference",
                    evidence_count: items.len(),
                    evidence_sample: items.iter().take(3).cloned().collect(),
                }
            })
            .collect();
        Analysis {
            observations: self.observations,
            coverage: if self.candidates == 0 {
                "inventory_only"
            } else {
                "partial"
            },
            diagnostics: counts
                .into_iter()
                .map(|(code, count)| diagnostic(&code, count))
                .collect(),
            edges,
            evidence,
        }
    }
}
fn scope_unavailable(code: &str, observations: crate::graph_coverage::Observations) -> Analysis {
    Analysis {
        observations,
        coverage: "partial",
        diagnostics: vec![diagnostic(code, 1)],
        edges: vec![],
        evidence: BTreeMap::new(),
    }
}
pub fn diagnostic(code: &str, count: usize) -> Diagnostic {
    let message=match code {
        "swift_attached_attribute_unknown"=>"An attached attribute may generate declarations. Unknown top-level attributes withhold target resolution; unknown member attributes withhold that file's member references.",
        "swift_member_lookup_unsupported"=>"Type references inside extensions or inherited type bodies require member lookup; syntax analysis withholds them.",
        "swift_semantic_unavailable"=>"Swift relationships are syntax evidence. No existing IndexStoreDB compiler snapshot is attached; builds and scripts are not run automatically.",
        "swift_package_membership_unsupported"=>"SwiftPM target membership uses dynamic or unsupported manifest syntax; Package.swift was not executed.",
        "swift_xcode_membership_unsupported"=>"Xcode target membership has unsupported paths, exceptions or conditional entries; those entries do not establish module scope.",
        "swift_unknown_target_membership"=>"Swift source has absent or ambiguous target membership; matching names do not establish relationships.",
        "swift_incomplete_module_scope"=>"A target contains unavailable source or a type name that may occur in unparsed source; affected syntax relationships are withheld.",
        "swift_conditional_or_macro_scope"=>"Conditional compilation or macros require compiler evidence; this file does not establish syntax scope.",
        "swift_shadowed_types"|"swift_ambiguous_types"=>"A Swift type name is shadowed or has multiple visible declarations; no target is guessed.",
        "swift_unresolved_types"=>"An explicit Swift type is external, nested or unresolved in the supported local target scope.",
        "swift_parse_errors"|"swift_invalid_utf8"=>"Invalid or unsupported Swift syntax/encoding contributes no references or declarations.",
        "swift_nonregular_files"=>"Swift symlinks/gitlinks are never parsed or followed.",
        _=>"Swift syntax analysis exceeded a bounded file/scan/time/record limit or is unavailable; source inventory remains present.",
    };
    Diagnostic {
        code: code.into(),
        count,
        message: message.into(),
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn coverage_retains_source_failure_when_scope_resolution_exhausts_budget() {
        let mut analyzer = Analyzer::new(Instant::now() + Duration::from_secs(2));
        let manifest = b"import PackageDescription\nlet package = Package(name: \"Demo\", targets: [.target(name: \"Demo\")])";
        analyzer
            .observe(
                b"Package.swift",
                "regular",
                Some(manifest),
                None,
                Some(manifest.len()),
            )
            .unwrap();
        analyzer
            .observe(
                b"Sources/Demo/bad.swift",
                "regular",
                Some(b"\xff"),
                None,
                Some(1),
            )
            .unwrap();
        analyzer.deadline = Instant::now() - Duration::from_millis(1);
        let files = BTreeMap::from([
            (b"Package.swift".to_vec(), "regular"),
            (b"Sources/Demo/bad.swift".to_vec(), "regular"),
        ]);
        let membership = files
            .keys()
            .map(|raw| (raw.clone(), "area".into()))
            .collect();
        let analysis = analyzer.finish("p", &files, &membership);
        assert!(analysis
            .diagnostics
            .iter()
            .any(|d| d.code == "swift_scope_budget"));
        assert!(analysis
            .observations
            .paths
            .get(b"Sources/Demo/bad.swift".as_slice())
            .is_some_and(|issues| issues.contains_key("swift_invalid_utf8")));
    }
    #[test]
    fn syntax_ignores_comment_string_and_inferred_call_and_tracks_explicit_types() {
        let p = parse(
            b"Sources/App/a.swift",
            b"struct Foo {}\n// let a: Decoy\nlet text = \"Foo\"\nlet a: Foo = Foo()\n",
            Instant::now() + Duration::from_secs(1),
            Duration::from_millis(100),
            false,
        )
        .unwrap();
        assert_eq!(p.declarations.len(), 1);
        assert_eq!(p.references.len(), 1);
        assert_eq!(p.references[0].name, "Foo");
        assert!(!p.unsafe_scope);
    }
    #[test]
    fn static_package_target_paths_are_not_evaluated() {
        let p=parse(b"Package.swift",b"import PackageDescription\nlet package = Package(name: \"Example\", targets: [.target(name: \"Store\"), .target(name: \"UI\", dependencies: [\"Store\"], path: \"Custom\")])",Instant::now()+Duration::from_secs(1),Duration::from_millis(100),false).unwrap();
        assert_eq!(p.modules.len(), 2);
        assert_eq!(p.modules[0].roots, vec![b"Sources/Store".to_vec()]);
        assert_eq!(p.modules[1].roots, vec![b"Custom".to_vec()]);
    }
}
