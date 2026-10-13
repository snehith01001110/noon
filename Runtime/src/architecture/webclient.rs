//! SM14.3: same-origin calls from generated OpenAPI clients. A module whose
//! header says a known generator wrote it (`@hey-api/openapi-ts`,
//! `openapi-typescript-codegen`, `orval`) declares operations as object
//! literals with a literal `url` (and a `method`, or the HTTP verb of the call
//! taking the object). The package's one base-URL configuration
//! (`client.setConfig({ baseURL })`, `OpenAPI.BASE = …`) decides where they go:
//!
//! - `import.meta.env.NAME` is read as Vite does at build time: a variable set in
//!   the build stage's environment (an `ARG` with a default, before its last
//!   `RUN`) wins over `.env` files, whose values are never read;
//! - `A ?? B` and `A || B` are evaluated with that;
//! - an empty or root-relative result is same-origin: the calls go to the server
//!   that `serves` the stage building the package, and each is matched against
//!   that server's route table (SM11 FastAPI routes).
//!
//! Each called component gets one `calls` relation from the package, labelled
//! with the operations' common path and carrying the route's conditions. Base
//! URLs that are external, computed or ambiguous withhold the calls with a note.
use super::compose::{BuiltStage, ServiceImage};
use super::dockerfile::ArgDefault;
use super::inventory::Inventory;
use super::model::*;
use super::packages::{text, Budget, Builder, Cite, Declarations, HttpRoute, Placement};
use std::collections::{BTreeMap, BTreeSet};
use tree_sitter::Node;

pub const ADAPTER: &str = "openapi_client";
pub const VERSION: u64 = 1;
const MARKERS: [&[u8]; 3] = [
    b"@hey-api/openapi-ts",
    b"openapi-typescript-codegen",
    b"orval",
];
const EXTENSIONS: [&str; 8] = ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"];
const VERBS: [&str; 7] = ["get", "post", "put", "delete", "patch", "options", "head"];
/// Bounds: bytes and syntax nodes of one module, operations per package, proof
/// steps per relation.
const MAX_SOURCE: usize = 2 * 1024 * 1024;
const MAX_NODES: usize = 400_000;
const MAX_OPERATIONS: usize = 4_096;
const MAX_PROOF: usize = 12;

type Span = (usize, usize);
/// The `ARG` line a value came from.
type ArgCite = Option<(Vec<u8>, Option<Span>)>;

struct Operation {
    method: String,
    url: String,
    file: Vec<u8>,
    span: Span,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Base {
    Literal(String),
    Env(String),
    Either(Box<Base>, Box<Base>, bool),
    Unknown,
}

/// What a base URL evaluates to: `Some(value)`, unset, or unknown.
#[derive(Clone, Debug, PartialEq, Eq)]
enum Value {
    Set(String),
    Unset,
    Unknown,
}

fn language(path: &[u8]) -> Option<tree_sitter::Language> {
    let ext = std::str::from_utf8(path.rsplit(|b| *b == b'.').next()?).ok()?;
    if !EXTENSIONS.contains(&ext) {
        return None;
    }
    Some(match ext {
        "ts" | "mts" | "cts" => tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
        "tsx" => tree_sitter_typescript::LANGUAGE_TSX.into(),
        _ => tree_sitter_javascript::LANGUAGE.into(),
    })
}

fn parse(path: &[u8], source: &[u8]) -> Option<tree_sitter::Tree> {
    if source.len() > MAX_SOURCE {
        return None;
    }
    let mut parser = tree_sitter::Parser::new();
    parser.set_language(&language(path)?).ok()?;
    parser.parse(source, None)
}

/// Every node of `root`, iteratively, at most [`MAX_NODES`].
fn nodes(root: Node) -> Vec<Node> {
    let mut out = Vec::new();
    let mut stack = vec![root];
    while let Some(node) = stack.pop() {
        if out.len() >= MAX_NODES {
            break;
        }
        out.push(node);
        let mut cursor = node.walk();
        let children: Vec<Node> = node.named_children(&mut cursor).collect();
        stack.extend(children.into_iter().rev());
    }
    out
}

fn literal(source: &[u8], node: Node) -> Option<String> {
    let raw = &source[node.byte_range()];
    match node.kind() {
        "string" if raw.len() >= 2 && !raw.contains(&b'\\') => {
            Some(String::from_utf8_lossy(&raw[1..raw.len() - 1]).into_owned())
        }
        "template_string" if node.named_child_count() == 0 && raw.len() >= 2 => {
            Some(String::from_utf8_lossy(&raw[1..raw.len() - 1]).into_owned())
        }
        _ => None,
    }
}

fn key(source: &[u8], pair: Node) -> Option<String> {
    let k = pair.child_by_field_name("key")?;
    literal(source, k)
        .or_else(|| Some(String::from_utf8_lossy(&source[k.byte_range()]).into_owned()))
}

fn line_span(source: &[u8], at: usize) -> Span {
    let start = source[..at]
        .iter()
        .rposition(|b| *b == b'\n')
        .map_or(0, |p| p + 1);
    let end = source[at..]
        .iter()
        .position(|b| *b == b'\n')
        .map_or(source.len(), |p| at + p);
    let trimmed = start
        + source[start..end]
            .iter()
            .take_while(|b| b.is_ascii_whitespace())
            .count();
    (trimmed, end)
}

/// The operations of one generated module.
fn operations(path: &[u8], source: &[u8], out: &mut Vec<Operation>) {
    let Some(tree) = parse(path, source) else {
        return;
    };
    for node in nodes(tree.root_node()) {
        if node.kind() != "object" || out.len() >= MAX_OPERATIONS {
            continue;
        }
        let mut cursor = node.walk();
        let pairs: Vec<Node> = node
            .named_children(&mut cursor)
            .filter(|c| c.kind() == "pair")
            .collect();
        let mut url = None;
        let mut method = None;
        for pair in &pairs {
            let value = pair.child_by_field_name("value");
            match key(source, *pair).as_deref() {
                Some("url") => {
                    url = value
                        .and_then(|v| literal(source, v))
                        .map(|u| (u, pair.start_byte()))
                }
                Some("method") => {
                    method = value
                        .and_then(|v| literal(source, v))
                        .map(|m| m.to_ascii_uppercase())
                }
                _ => {}
            }
        }
        let Some((url, at)) = url else { continue };
        // Otherwise the verb of the call that takes this object (`client.get({ url })`).
        let method = method.or_else(|| {
            let call = node
                .parent()
                .filter(|p| p.kind() == "arguments")?
                .parent()?;
            let callee = call
                .child_by_field_name("function")
                .filter(|f| f.kind() == "member_expression")?;
            let property = callee.child_by_field_name("property")?;
            let verb = String::from_utf8_lossy(&source[property.byte_range()]).into_owned();
            VERBS
                .contains(&verb.as_str())
                .then(|| verb.to_ascii_uppercase())
        });
        let Some(method) = method else { continue };
        if url.starts_with('/') && !url.starts_with("//") && url.len() <= 2048 {
            out.push(Operation {
                method,
                url,
                file: path.to_vec(),
                span: line_span(source, at),
            });
        }
    }
}

fn base(source: &[u8], node: Node, depth: usize) -> Base {
    if depth > 16 {
        return Base::Unknown;
    }
    let text = |n: Node| String::from_utf8_lossy(&source[n.byte_range()]).into_owned();
    match node.kind() {
        "string" | "template_string" => literal(source, node).map_or(Base::Unknown, Base::Literal),
        "parenthesized_expression" | "as_expression" | "non_null_expression" => node
            .named_child(0)
            .map_or(Base::Unknown, |c| base(source, c, depth + 1)),
        "member_expression" => {
            let whole = text(node);
            match whole.strip_prefix("import.meta.env.") {
                Some(name) if name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_') => {
                    Base::Env(name.to_owned())
                }
                _ => Base::Unknown,
            }
        }
        "binary_expression" => {
            let operator = node.child_by_field_name("operator").map(text);
            let (Some(left), Some(right)) = (
                node.child_by_field_name("left"),
                node.child_by_field_name("right"),
            ) else {
                return Base::Unknown;
            };
            match operator.as_deref() {
                Some("??") => Base::Either(
                    Box::new(base(source, left, depth + 1)),
                    Box::new(base(source, right, depth + 1)),
                    false,
                ),
                Some("||") => Base::Either(
                    Box::new(base(source, left, depth + 1)),
                    Box::new(base(source, right, depth + 1)),
                    true,
                ),
                _ => Base::Unknown,
            }
        }
        _ => Base::Unknown,
    }
}

/// Base-URL configurations of one module: `X.setConfig({ baseURL })` (also
/// `baseUrl`) and `OpenAPI.BASE = …`, with the span of their line.
fn configurations(path: &[u8], source: &[u8], out: &mut Vec<(Base, Vec<u8>, Span)>) {
    let Some(tree) = parse(path, source) else {
        return;
    };
    for node in nodes(tree.root_node()) {
        match node.kind() {
            "call_expression" => {
                let Some(callee) = node
                    .child_by_field_name("function")
                    .filter(|f| f.kind() == "member_expression")
                else {
                    continue;
                };
                let is_config = callee
                    .child_by_field_name("property")
                    .is_some_and(|p| &source[p.byte_range()] == b"setConfig");
                let object = node
                    .child_by_field_name("arguments")
                    .and_then(|a| a.named_child(0))
                    .filter(|o| o.kind() == "object");
                let (true, Some(object)) = (is_config, object) else {
                    continue;
                };
                let mut cursor = object.walk();
                for pair in object
                    .named_children(&mut cursor)
                    .filter(|c| c.kind() == "pair")
                {
                    if matches!(key(source, pair).as_deref(), Some("baseURL" | "baseUrl")) {
                        if let Some(value) = pair.child_by_field_name("value") {
                            out.push((
                                base(source, value, 0),
                                path.to_vec(),
                                line_span(source, pair.start_byte()),
                            ));
                        }
                    }
                }
            }
            "assignment_expression" => {
                let left = node
                    .child_by_field_name("left")
                    .map(|l| &source[l.byte_range()]);
                if left == Some(b"OpenAPI.BASE") {
                    if let Some(right) = node.child_by_field_name("right") {
                        out.push((
                            base(source, right, 0),
                            path.to_vec(),
                            line_span(source, node.start_byte()),
                        ));
                    }
                }
            }
            _ => {}
        }
    }
}

/// The build-time value of `NAME` in `stage`, as Vite sees it: the stage's
/// environment wins over `.env` files (never read). Also the `ARG` cite.
fn env_value(
    inventory: &Inventory,
    package: &[u8],
    stage: &BuiltStage,
    name: &str,
) -> (Value, ArgCite) {
    if stage.build_args_unknown || stage.build_args.contains(name) {
        return (Value::Unknown, None);
    }
    let declared = stage
        .args
        .iter()
        .rev()
        .find(|(a, _)| a.name == name && stage.last_run.is_some_and(|run| a.at < run));
    match declared {
        Some((arg, cite)) => match &arg.default {
            ArgDefault::Relative(v) => (Value::Set(v.clone()), Some(cite.clone())),
            ArgDefault::Opaque => (Value::Unknown, Some(cite.clone())),
            ArgDefault::Unset => (env_files(inventory, package), Some(cite.clone())),
        },
        None => (env_files(inventory, package), None),
    }
}

/// Without a build environment value, Vite reads `.env` files, whose values are
/// never read here: unknown when one exists, else unset.
fn env_files(inventory: &Inventory, package: &[u8]) -> Value {
    let prefix: Vec<u8> = if package.is_empty() {
        Vec::new()
    } else {
        [package, b"/"].concat()
    };
    let any = [
        &b".env"[..],
        b".env.production",
        b".env.local",
        b".env.production.local",
    ]
    .iter()
    .any(|name| {
        inventory
            .entries
            .iter()
            .any(|e| e.path == [prefix.as_slice(), name].concat())
    });
    if any {
        Value::Unknown
    } else {
        Value::Unset
    }
}

fn evaluate(base: &Base, env: &mut dyn FnMut(&str) -> Value) -> Value {
    match base {
        Base::Literal(s) => Value::Set(s.clone()),
        Base::Env(name) => env(name),
        Base::Either(a, b, falsy) => match evaluate(a, env) {
            Value::Set(s) if !(*falsy && s.is_empty()) => Value::Set(s),
            Value::Set(_) | Value::Unset => evaluate(b, env),
            Value::Unknown => Value::Unknown,
        },
        Base::Unknown => Value::Unknown,
    }
}

/// Whether a route pattern and a call URL name the same path: equal segments,
/// with `{param}` on either side matching any one segment.
fn matches(pattern: &str, url: &str) -> bool {
    let path = url.split(['?', '#']).next().unwrap_or(url);
    let a: Vec<&str> = pattern.split('/').collect();
    let b: Vec<&str> = path.split('/').collect();
    let param = |s: &str| s.starts_with('{') && s.ends_with('}') && s.len() > 2;
    a.len() == b.len()
        && a.iter()
            .zip(&b)
            .all(|(x, y)| x == y || param(x) || param(y))
}

fn common_prefix(urls: &[&str]) -> String {
    let Some(first) = urls.first() else {
        return "/".into();
    };
    let mut end = first.len();
    for url in &urls[1..] {
        end = end.min(
            first
                .bytes()
                .zip(url.bytes())
                .take_while(|(a, b)| a == b)
                .count(),
        );
    }
    let prefix = &first[..end];
    match prefix.rfind('/') {
        Some(i) => prefix[..=i].to_owned(),
        None => "/".into(),
    }
}

/// A repository module a specifier names from `from`: relative (`./x`, `../x`)
/// or root-absolute in the package (`/src/x`, as Vite serves the root), trying
/// extensions and `index` files.
fn resolve(inventory: &Inventory, package: &[u8], from: &[u8], spec: &str) -> Option<Vec<u8>> {
    let base: Vec<u8> = if let Some(rooted) = spec.strip_prefix('/') {
        if package.is_empty() {
            rooted.as_bytes().to_vec()
        } else {
            [package, b"/", rooted.as_bytes()].concat()
        }
    } else if spec.starts_with("./") || spec.starts_with("../") {
        let dir = from
            .iter()
            .rposition(|b| *b == b'/')
            .map_or(&b""[..], |i| &from[..i]);
        let mut parts: Vec<&[u8]> = dir
            .split(|b| *b == b'/')
            .filter(|p| !p.is_empty())
            .collect();
        for part in spec.as_bytes().split(|b| *b == b'/') {
            match part {
                b"" | b"." => {}
                b".." => {
                    parts.pop()?;
                }
                p => parts.push(p),
            }
        }
        parts.join(&b'/')
    } else {
        return None;
    };
    let mut candidates = vec![base.clone()];
    for ext in EXTENSIONS {
        candidates.push([base.as_slice(), b".", ext.as_bytes()].concat());
    }
    for ext in EXTENSIONS {
        candidates.push([base.as_slice(), b"/index.", ext.as_bytes()].concat());
    }
    candidates
        .into_iter()
        .find(|c| inventory.kept.contains_key(c) && is_source(c))
}

/// The modules a Vite build bundles: those statically reachable from the module
/// scripts of the package's `index.html`. None when there is no such entry.
fn bundled(inventory: &Inventory, package: &[u8]) -> Option<BTreeSet<Vec<u8>>> {
    let html_path = if package.is_empty() {
        b"index.html".to_vec()
    } else {
        [package, b"/index.html"].concat()
    };
    let html = inventory.kept.get(&html_path)?;
    let html = String::from_utf8_lossy(html);
    let mut queue: Vec<Vec<u8>> = Vec::new();
    for tag in html.split("<script").skip(1).take(64) {
        let tag = tag.split('>').next().unwrap_or("");
        if !tag.contains("module") {
            continue;
        }
        if let Some(src) = tag.split("src=").nth(1) {
            let src = src.trim_start_matches(['"', '\'']);
            let src = src.split(['"', '\'', ' ']).next().unwrap_or("");
            if let Some(path) = resolve(inventory, package, &html_path, src) {
                queue.push(path);
            }
        }
    }
    if queue.is_empty() {
        return None;
    }
    let mut seen: BTreeSet<Vec<u8>> = BTreeSet::new();
    while let Some(path) = queue.pop() {
        if seen.len() >= 8_000 || !seen.insert(path.clone()) {
            continue;
        }
        let Some(source) = inventory.kept.get(&path) else {
            continue;
        };
        let Some(tree) = parse(&path, source) else {
            continue;
        };
        for node in nodes(tree.root_node()) {
            let spec = match node.kind() {
                "import_statement" | "export_statement" => node.child_by_field_name("source"),
                "call_expression" => {
                    let callee = node.child_by_field_name("function");
                    let dynamic = callee.is_some_and(|c| {
                        c.kind() == "import" || &source[c.byte_range()] == b"require"
                    });
                    if dynamic {
                        node.child_by_field_name("arguments")
                            .and_then(|a| a.named_child(0))
                    } else {
                        None
                    }
                }
                _ => None,
            };
            if let Some(spec) = spec.and_then(|s| literal(source, s)) {
                if let Some(target) = resolve(inventory, package, &path, &spec) {
                    if !seen.contains(&target) {
                        queue.push(target);
                    }
                }
            }
        }
    }
    Some(seen)
}

fn is_source(path: &[u8]) -> bool {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    !name.ends_with(b".d.ts") && language(path).is_some()
}

/// Builds the calls of generated clients. `known` holds every earlier entity;
/// `images` the analyzed builds; `server` the FastAPI declarations (routes and
/// `serves`).
pub fn declarations(
    inventory: &Inventory,
    budget: Budget,
    known: &[Entity],
    images: &[ServiceImage],
    server: &Declarations,
) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known.iter().chain(server.entities.iter()) {
        b.know(&entity.id);
    }
    let packages: BTreeMap<Vec<u8>, String> = known
        .iter()
        .filter(|e| {
            e.adapter == "npm" && matches!(e.kind, EntityKind::Application | EntityKind::Library)
        })
        .filter_map(|e| {
            Some((
                super::text::decode_path(e.owned_paths.first()?, true).ok()?,
                e.id.clone(),
            ))
        })
        .collect();
    let inside = |path: &[u8], dir: &[u8]| {
        dir.is_empty() || (path.starts_with(dir) && path.get(dir.len()) == Some(&b'/'))
    };
    // The deepest package of a file.
    let owner = |path: &[u8]| -> Option<&Vec<u8>> {
        packages
            .keys()
            .filter(|d| inside(path, d))
            .max_by_key(|d| d.len())
    };
    // Served stages: stage entity → (server, mount label, the serves relation's first proof).
    let served: BTreeMap<&str, Vec<&str>> = server
        .relations
        .iter()
        .filter(|r| r.family == Family::Serves)
        .fold(BTreeMap::new(), |mut m, r| {
            m.entry(r.target.as_str())
                .or_default()
                .push(r.source.as_str());
            m
        });
    let mut present = false;
    for (dir, package) in &packages {
        let files: Vec<&Vec<u8>> = inventory
            .kept
            .keys()
            .filter(|p| inside(p, dir) && is_source(p) && owner(p) == Some(dir))
            .filter(|p| !p.split(|b| *b == b'/').any(|s| s == b"node_modules"))
            .collect();
        let generated: BTreeSet<&Vec<u8>> = files
            .iter()
            .copied()
            .filter(|p| {
                let head = &inventory.kept[*p][..inventory.kept[*p].len().min(512)];
                MARKERS
                    .iter()
                    .any(|m| head.windows(m.len()).any(|w| w == *m))
            })
            .collect();
        if generated.is_empty() {
            continue;
        }
        present = true;
        let mut ops = Vec::new();
        for path in &generated {
            operations(path, &inventory.kept[*path], &mut ops);
        }
        if ops.is_empty() {
            continue;
        }
        // The configuration the built app runs: in modules the build bundles
        // (a Vite entry's reachable modules), else anywhere in the package.
        let bundle = bundled(inventory, dir);
        let mut configs = Vec::new();
        for path in files
            .iter()
            .filter(|p| !generated.contains(*p))
            .filter(|p| bundle.as_ref().is_none_or(|set| set.contains(**p)))
        {
            let source = &inventory.kept[*path];
            if [&b"setConfig"[..], b"OpenAPI.BASE"]
                .iter()
                .any(|t| source.windows(t.len()).any(|w| w == *t))
            {
                configurations(path, source, &mut configs);
            }
        }
        let [(config, config_file, config_span)] = configs.as_slice() else {
            b.note_about(
                ADAPTER,
                "base_url_unresolved",
                if configs.is_empty() {
                    "The generated client's base URL is not configured where it can be read; its calls are not claimed.".into()
                } else {
                    "The generated client's base URL is configured in several places; its calls are not claimed.".into()
                },
                None,
                package,
            );
            continue;
        };
        // The stage building this package, and the server serving that stage.
        let stages: Vec<&BuiltStage> = images
            .iter()
            .flat_map(|i| i.stages.iter())
            .filter(|s| s.sources.iter().any(|src| src == dir || inside(dir, src)))
            .collect();
        let mut seen = BTreeSet::new();
        let candidates: Vec<(&BuiltStage, &str)> = stages
            .iter()
            .filter(|s| seen.insert(s.entity.clone()))
            .flat_map(|s| {
                served
                    .get(s.entity.as_str())
                    .into_iter()
                    .flatten()
                    .map(move |server| (*s, *server))
            })
            .collect();
        let [(stage, server_id)] = candidates.as_slice() else {
            b.note_about(
                ADAPTER,
                "base_url_unresolved",
                if candidates.is_empty() {
                    "No analyzed server serves this package's build, so where its calls go is not claimed.".into()
                } else {
                    "Several servers serve this package's build; its calls are not claimed.".into()
                },
                None,
                package,
            );
            continue;
        };
        let mut arg_cite = None;
        let value = evaluate(config, &mut |name: &str| {
            let (value, cite) = env_value(inventory, dir, stage, name);
            arg_cite = arg_cite.take().or(cite);
            value
        });
        let base_path = match value {
            Value::Set(s) if s.is_empty() || (s.starts_with('/') && !s.starts_with("//")) => {
                s.trim_end_matches('/').to_owned()
            }
            Value::Set(_) => {
                b.note_about(
                    ADAPTER,
                    "base_url_unresolved",
                    "The generated client calls another origin at build time; its destination is not claimed.".into(),
                    Some(config_file),
                    package,
                );
                continue;
            }
            Value::Unset | Value::Unknown => {
                b.note_about(
                    ADAPTER,
                    "base_url_unresolved",
                    "The generated client's base URL depends on values not read (an env file, a build argument, or computed code); its calls are not claimed.".into(),
                    Some(config_file),
                    package,
                );
                continue;
            }
        };
        let routes: Vec<&HttpRoute> = server
            .routes
            .iter()
            .filter(|r| r.server == *server_id)
            .collect();
        // Operations grouped by the component they reach.
        let mut called: BTreeMap<(String, String), Vec<&Operation>> = BTreeMap::new();
        let mut conditions_of: BTreeMap<(String, String), Vec<Condition>> = BTreeMap::new();
        // The first matched route's declaration, as the callee's side of the proof.
        let mut route_of: BTreeMap<(String, String), &HttpRoute> = BTreeMap::new();
        let mut unmatched = 0usize;
        for op in &ops {
            let url = format!("{base_path}{}", op.url);
            let hits: Vec<&&HttpRoute> = routes
                .iter()
                .filter(|r| r.method == op.method && matches(&r.path, &url))
                .collect();
            let components: BTreeSet<&str> = hits.iter().map(|r| r.component.as_str()).collect();
            match (components.len(), hits.first()) {
                (1, Some(route)) => {
                    let key = (
                        route.component.clone(),
                        String::from_utf8_lossy(
                            &super::canonical::conditions(&route.conditions).bytes(),
                        )
                        .into_owned(),
                    );
                    conditions_of
                        .entry(key.clone())
                        .or_insert_with(|| route.conditions.clone());
                    route_of.entry(key.clone()).or_insert(route);
                    called.entry(key).or_default().push(op);
                }
                _ => unmatched += 1,
            }
        }
        if unmatched > 0 {
            b.note_about(
                ADAPTER,
                "call_unmatched",
                format!("{unmatched} generated client operations match no single route of the server; they are not claimed."),
                None,
                package,
            );
        }
        for (key, list) in called {
            let urls: Vec<&str> = list.iter().map(|o| o.url.as_str()).collect();
            let label = text(&common_prefix(&urls), 256, "/");
            let mut proof: Vec<(Cite, Option<String>)> = list
                .iter()
                .take(MAX_PROOF)
                .map(|o| {
                    (
                        (o.file.as_slice(), Some(o.span)),
                        Some(format!("{} {}", o.method, o.url)),
                    )
                })
                .collect();
            if let Some(route) = route_of.get(&key) {
                proof.push((
                    (route.cite.0.as_slice(), route.cite.1),
                    Some(format!(
                        "the server's route {} {}",
                        route.method, route.path
                    )),
                ));
            }
            proof.push((
                (config_file.as_slice(), Some(*config_span)),
                Some("the base URL".into()),
            ));
            if let Some((file, span)) = &arg_cite {
                proof.push((
                    (file.as_slice(), *span),
                    Some("set in the build stage".into()),
                ));
            }
            b.relation_with(
                ADAPTER,
                Family::Calls,
                package,
                &key.0,
                proof,
                Placement {
                    label: Some(label),
                    protocol: Some("http".into()),
                    ..Placement::default()
                },
                conditions_of.remove(&key).unwrap_or_default(),
            );
        }
    }
    if present || b.out.notes.contains_key(ADAPTER) {
        let relations = b
            .out
            .relations
            .iter()
            .filter(|r| r.adapter == ADAPTER)
            .count() as u64;
        b.out.counts.insert(ADAPTER, (0, relations));
    }
    b.out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_match_with_parameters_on_either_side() {
        assert!(matches("/api/v1/items/{id}", "/api/v1/items/{item_id}"));
        assert!(matches("/api/v1/items/", "/api/v1/items/"));
        assert!(!matches("/api/v1/items/", "/api/v1/items"));
        assert!(!matches("/api/v1/users/me", "/api/v1/users/me/password"));
        assert!(matches("/api/v1/users/{user_id}", "/api/v1/users/me"));
        assert_eq!(
            common_prefix(&["/api/v1/items/", "/api/v1/items/{id}"]),
            "/api/v1/items/"
        );
        assert_eq!(
            common_prefix(&["/api/v1/login/x", "/api/v1/reset-password/"]),
            "/api/v1/"
        );
    }

    #[test]
    fn base_urls_follow_nullish_and_falsy_fallbacks() {
        let either = |a: Base, b: Base, falsy| Base::Either(Box::new(a), Box::new(b), falsy);
        let env = |v: Value| move |_: &str| v.clone();
        let nullish = either(Base::Env("X".into()), Base::Literal(String::new()), false);
        assert_eq!(
            evaluate(&nullish, &mut env(Value::Set(String::new()))),
            Value::Set(String::new())
        );
        assert_eq!(
            evaluate(&nullish, &mut env(Value::Unset)),
            Value::Set(String::new())
        );
        assert_eq!(evaluate(&nullish, &mut env(Value::Unknown)), Value::Unknown);
        let falsy = either(Base::Env("X".into()), Base::Literal("/api".into()), true);
        assert_eq!(
            evaluate(&falsy, &mut env(Value::Set(String::new()))),
            Value::Set("/api".into())
        );
    }
}
