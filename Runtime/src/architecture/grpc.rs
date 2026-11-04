//! SM16.2: the Go gRPC chain (adapter `go_grpc`, full tier, code level).
//!
//! For each Kubernetes workload whose image is a Skaffold artifact (SM16.1),
//! the Go package at the artifact's context directory is read with
//! tree-sitter-go:
//! - **Servers:** `pkg.RegisterXServer(…)`, where `pkg` imports a local
//!   generated package whose `RegisterXServer` registers `X_ServiceDesc`, gives
//!   an `interface` named by that descriptor's `ServiceName`, homed in the
//!   workload's context under the workload, which `serves` it.
//! - **Field flow (package-scoped):** a field (struct type and name) is
//!   resolved only when it has exactly one write in the package. The address
//!   field must be `mustMapEnv(&x.F, "LITERAL")`-style (a local helper whose body
//!   is `*target = os.Getenv(key)`) or `x.F = os.Getenv("LITERAL")`. The
//!   connection field must be `mustConnGRPC(ctx, &x.C, x.F)`-style (a local
//!   helper whose body is `*conn, err = grpc.NewClient(addr, …)`), or a direct
//!   `x.C, err = grpc.NewClient(x.F, …)`. Any other write, a computed key or an
//!   unread helper withholds it.
//! - **Clients:** `pkg.NewXClient(r.C).Method(…)`, or a local `cl :=
//!   pkg.NewXClient(r.C)` bound once, then `cl.Method(…)` in the same function.
//! - **Calls:** the connection's address comes from env `LITERAL`. The
//!   workload's SM16.1 endpoint for `LITERAL` names a target workload, and that
//!   workload's code registers the same full service name. Then `calls` runs
//!   from the client workload to that interface, labelled with the methods,
//!   protocol `grpc`, in their context.
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::packages::{
    b64, parent_dir, record_id, text, Budget, Builder, Cite, Declarations, Placement, Step,
    WorkloadFact,
};
use std::collections::{BTreeMap, BTreeSet};
use std::ops::ControlFlow;
use std::time::{Duration, Instant};
use tree_sitter::{Node, ParseOptions, Parser};

pub const ADAPTER: &str = "go_grpc";
pub const VERSION: u64 = 1;
/// Bounds: Go files and bytes per package, bytes across all packages, nodes
/// per file, client calls kept per package.
const MAX_FILES: usize = 256;
const MAX_PACKAGE_BYTES: usize = 8 * 1024 * 1024;
const MAX_TOTAL_BYTES: usize = 32 * 1024 * 1024;
const MAX_NODES: usize = 400_000;
const MAX_CALLS: usize = 4_096;
const MAX_PROOF_CALLS: usize = 8;
/// Safety time limits far above normal use.
const DEADLINE: Duration = Duration::from_secs(30);
const FILE_TIME: Duration = Duration::from_secs(5);

fn node_text<'s>(n: Node, source: &'s [u8]) -> &'s str {
    std::str::from_utf8(&source[n.byte_range()]).unwrap_or("")
}

fn named(n: Node) -> Vec<Node> {
    let mut c = n.walk();
    n.named_children(&mut c).collect()
}

/// Every node below `n`, depth first, within a node budget.
fn each<'t>(n: Node<'t>, budget: &mut usize, mut f: impl FnMut(Node<'t>)) -> bool {
    let mut stack = vec![n];
    while let Some(n) = stack.pop() {
        if *budget == 0 {
            return false;
        }
        *budget -= 1;
        f(n);
        let mut c = n.walk();
        let mut kids: Vec<Node> = n.children(&mut c).collect();
        kids.reverse();
        stack.extend(kids);
    }
    true
}

/// An interpreted string literal's content, without escapes.
fn literal(n: Node, source: &[u8]) -> Option<String> {
    if n.kind() != "interpreted_string_literal" {
        return None;
    }
    let t = node_text(n, source);
    let inner = t.strip_prefix('"')?.strip_suffix('"')?;
    (!inner.contains('\\')).then(|| inner.to_owned())
}

fn parse(source: &[u8], deadline: Instant) -> Option<tree_sitter::Tree> {
    std::str::from_utf8(source).ok()?;
    let mut parser = Parser::new();
    parser.set_language(&tree_sitter_go::LANGUAGE.into()).ok()?;
    let file_deadline = deadline.min(Instant::now() + FILE_TIME);
    let mut cancel = |_: &tree_sitter::ParseState| {
        if Instant::now() >= file_deadline {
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
    )?;
    (!tree.root_node().has_error()).then_some(tree)
}

/// Newline offsets of a file, for line lookups in O(log n).
fn newlines(source: &[u8]) -> Vec<usize> {
    source
        .iter()
        .enumerate()
        .filter(|(_, b)| **b == b'\n')
        .map(|(i, _)| i)
        .collect()
}

/// The line holding a node, without its leading whitespace.
fn line_at(path: &[u8], source: &[u8], lines: &[usize], n: Node, claim: String) -> Step {
    let at = n.start_byte();
    let k = lines.partition_point(|&nl| nl < at);
    let start = if k == 0 { 0 } else { lines[k - 1] + 1 };
    let end = lines.get(k).copied().unwrap_or(source.len());
    let start = start
        + source[start..at.max(start)]
            .iter()
            .take_while(|b| b.is_ascii_whitespace())
            .count();
    (path.to_vec(), (end > start).then_some((start, end)), claim)
}

/// A generated gRPC package: client constructors and server registrations by
/// short service name, and each short name's full `ServiceName`.
#[derive(Default)]
struct Generated {
    package: String,
    clients: BTreeSet<String>,
    registers: BTreeSet<String>,
    services: BTreeMap<String, (String, Step)>,
}

fn generated(
    inventory: &Inventory,
    dir: &[u8],
    deadline: Instant,
    work: &mut usize,
) -> Option<Generated> {
    let mut out = Generated::default();
    for path in go_files(inventory, dir) {
        let source = &inventory.kept[&path];
        *work = work.checked_sub(source.len())?;
        let tree = parse(source, deadline)?;
        let root = tree.root_node();
        let lines = newlines(source);
        for top in named(root) {
            match top.kind() {
                "package_clause" => {
                    let name = named(top)
                        .first()
                        .map(|n| node_text(*n, source).to_owned())?;
                    if !out.package.is_empty() && out.package != name {
                        return None;
                    }
                    out.package = name;
                }
                "function_declaration" => {
                    let name = node_text(top.child_by_field_name("name")?, source);
                    if let Some(x) = name
                        .strip_prefix("New")
                        .and_then(|n| n.strip_suffix("Client"))
                    {
                        out.clients.insert(x.to_owned());
                    }
                    if let Some(x) = name
                        .strip_prefix("Register")
                        .and_then(|n| n.strip_suffix("Server"))
                    {
                        // Its body must register `X_ServiceDesc`.
                        let body = top
                            .child_by_field_name("body")
                            .map(|b| node_text(b, source))
                            .unwrap_or("");
                        if body.contains(&format!("RegisterService(&{x}_ServiceDesc,")) {
                            out.registers.insert(x.to_owned());
                        }
                    }
                }
                "var_declaration" => {
                    for spec in named(top).into_iter().filter(|n| n.kind() == "var_spec") {
                        let Some(name) = spec.child_by_field_name("name") else {
                            continue;
                        };
                        let Some(x) = node_text(name, source).strip_suffix("_ServiceDesc") else {
                            continue;
                        };
                        let value = spec
                            .child_by_field_name("value")
                            .and_then(|v| named(v).into_iter().next());
                        let Some(value) = value.filter(|v| v.kind() == "composite_literal") else {
                            continue;
                        };
                        let body = value.child_by_field_name("body");
                        for element in body.map(named).unwrap_or_default() {
                            let parts = named(element);
                            if let [key, val] = parts.as_slice() {
                                let key_text = node_text(*key, source);
                                let val_node = named(*val).into_iter().next().unwrap_or(*val);
                                if key_text == "ServiceName" {
                                    if let Some(full) = literal(val_node, source) {
                                        out.services.insert(
                                            x.to_owned(),
                                            (
                                                full,
                                                line_at(
                                                    &path,
                                                    source,
                                                    &lines,
                                                    val_node,
                                                    "the generated gRPC service".into(),
                                                ),
                                            ),
                                        );
                                    }
                                }
                            }
                        }
                    }
                }
                _ => {}
            }
        }
    }
    (!out.package.is_empty()).then_some(out)
}

/// Go files of a package directory (not tests), in path order.
fn go_files(inventory: &Inventory, dir: &[u8]) -> Vec<Vec<u8>> {
    let prefix = if dir.is_empty() {
        Vec::new()
    } else {
        [dir, b"/"].concat()
    };
    inventory
        .kept
        .range(prefix.clone()..)
        .map(|(k, _)| k)
        .take_while(|k| k.starts_with(&prefix))
        .filter(|k| {
            !k[prefix.len()..].contains(&b'/') && k.ends_with(b".go") && !k.ends_with(b"_test.go")
        })
        .take(MAX_FILES + 1)
        .cloned()
        .collect()
}

/// The directory a module-local import path names, through the nearest
/// `go.mod` at or above `dir`.
fn import_dir(inventory: &Inventory, dir: &[u8], import: &str) -> Option<Vec<u8>> {
    let mut current = dir.to_vec();
    loop {
        let gomod = super::packages::join(&current, b"go.mod");
        if let Some(text) = inventory.kept.get(&gomod) {
            let text = std::str::from_utf8(text).ok()?;
            let module = text
                .lines()
                .find_map(|l| l.trim().strip_prefix("module "))?
                .trim()
                .trim_matches('"');
            let rest = import.strip_prefix(module)?.strip_prefix('/')?;
            if rest
                .split('/')
                .any(|p| p.is_empty() || p == "." || p == "..")
            {
                return None;
            }
            return Some(super::packages::join(&current, rest.as_bytes()));
        }
        if current.is_empty() {
            return None;
        }
        current = parent_dir(&current);
    }
}

/// A write of a struct field.
#[derive(Clone, Debug, PartialEq)]
enum Write {
    Env(String),
    Conn(String),
    Other,
}

/// A client use: the connection field, the generated package directory and
/// short service name, the method, and the lines.
struct ClientCall {
    field: String,
    generated: Vec<u8>,
    service: String,
    method: String,
    steps: Vec<Step>,
}

#[derive(Default)]
struct Package {
    /// Writes of each field, by field name across every struct and file of the
    /// package (a name shared by two structs counts the writes of both).
    writes: BTreeMap<String, Vec<(Write, Step)>>,
    calls: Vec<ClientCall>,
    /// Registrations: generated package directory, short name, the line.
    registers: Vec<(Vec<u8>, String, Step)>,
    /// Why field flow cannot be trusted in this package, if it cannot: a file
    /// not read, a pointer write, reflection, or a spent budget.
    withheld: Option<String>,
}

/// Summaries of local helper functions.
#[derive(Clone, Copy)]
enum Helper {
    /// `(target *string, key string)`: `*target = os.Getenv(key)`.
    Env { target: usize, key: usize },
    /// `(…, conn **grpc.ClientConn, addr string)`: `*conn, err = grpc.NewClient(addr, …)`.
    Conn { conn: usize, addr: usize },
}

fn params(f: Node, source: &[u8]) -> Vec<String> {
    let Some(list) = f.child_by_field_name("parameters") else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for p in named(list) {
        let names: Vec<String> = named(p)
            .into_iter()
            .filter(|n| n.kind() == "identifier")
            .map(|n| node_text(n, source).to_owned())
            .collect();
        if names.is_empty() {
            out.push(String::new());
        }
        out.extend(names);
    }
    out
}

/// `function(args…)` with the argument identifiers (empty for other forms).
fn call_of(n: Node, source: &[u8], functions: &[&str]) -> Option<Vec<String>> {
    if n.kind() != "call_expression" {
        return None;
    }
    let f = node_text(n.child_by_field_name("function")?, source);
    if !functions.contains(&f) {
        return None;
    }
    Some(
        n.child_by_field_name("arguments")
            .map(named)
            .unwrap_or_default()
            .iter()
            .map(|a| {
                if a.kind() == "identifier" {
                    node_text(*a, source).to_owned()
                } else {
                    String::new()
                }
            })
            .collect(),
    )
}

/// Without enclosing parentheses.
fn bare(mut n: Node) -> Node {
    while n.kind() == "parenthesized_expression" {
        match named(n).into_iter().next() {
            Some(inner) => n = inner,
            None => break,
        }
    }
    n
}

/// `*name` (through parentheses): the identifier dereferenced.
fn deref<'s>(n: Node, source: &'s [u8]) -> Option<&'s str> {
    let n = bare(n);
    if n.kind() != "unary_expression" || !node_text(n, source).trim_start().starts_with('*') {
        return None;
    }
    let operand = bare(n.child_by_field_name("operand")?);
    (operand.kind() == "identifier").then(|| node_text(operand, source))
}

/// `&expr` (through parentheses): the operand.
fn address_of<'t>(n: Node<'t>, source: &[u8]) -> Option<Node<'t>> {
    let n = bare(n);
    (n.kind() == "unary_expression" && node_text(n, source).trim_start().starts_with('&'))
        .then(|| n.child_by_field_name("operand").map(bare))
        .flatten()
}

/// The left-hand elements of an assignment-like node.
fn left_of(n: Node) -> Vec<Node> {
    match n.kind() {
        "assignment_statement" | "short_var_declaration" => {
            n.child_by_field_name("left").map(named).unwrap_or_default()
        }
        "inc_statement" | "dec_statement" => named(n).into_iter().take(1).collect(),
        "range_clause" => n.child_by_field_name("left").map(named).unwrap_or_default(),
        "var_spec" => named(n)
            .into_iter()
            .filter(|c| c.kind() == "identifier")
            .collect(),
        _ => Vec::new(),
    }
}

/// A helper's summary, from its syntax tree.
/// - Env: `*target` is written once, with `os.Getenv(key)` or a local bound
///   once from it; `target` and `key` are never reassigned or addressed.
/// - Conn: `*conn, err = grpc.NewClient(addr, …)` (or `Dial`, or
///   `DialContext(ctx, addr, …)`) is `*conn`'s only write; `conn` and `addr`
///   are never reassigned or addressed.
fn helper(f: Node, source: &[u8]) -> Option<Helper> {
    let params = params(f, source);
    let body = f.child_by_field_name("body")?;
    let mut writes: Vec<(Vec<Node>, Vec<Node>)> = Vec::new();
    let mut addressed: BTreeSet<String> = BTreeSet::new();
    let mut budget = 20_000;
    each(body, &mut budget, |n| {
        let left = left_of(n);
        if !left.is_empty() {
            let right = n
                .child_by_field_name("right")
                .or_else(|| n.child_by_field_name("value"))
                .map(named)
                .unwrap_or_default();
            writes.push((left, right));
        }
        if let Some(operand) = address_of(n, source) {
            if operand.kind() == "identifier" {
                addressed.insert(node_text(operand, source).to_owned());
            }
        }
    });
    if budget == 0 {
        return None;
    }
    // Writes of a plain name, and of `*name`.
    let plain = |name: &str| {
        writes
            .iter()
            .filter(|(l, _)| {
                l.iter()
                    .any(|x| bare(*x).kind() == "identifier" && node_text(bare(*x), source) == name)
            })
            .count()
    };
    let derefs = |name: &str| -> Vec<&(Vec<Node>, Vec<Node>)> {
        writes
            .iter()
            .filter(|(l, _)| l.iter().any(|x| deref(*x, source) == Some(name)))
            .collect()
    };
    let untouched = |name: &str| plain(name) == 0 && !addressed.contains(name);
    let index = |name: &str| params.iter().position(|p| p == name && !p.is_empty());
    for (ti, target) in params.iter().enumerate().filter(|(_, p)| !p.is_empty()) {
        if !untouched(target) {
            continue;
        }
        let [(left, right)] = derefs(target)[..] else {
            continue;
        };
        if let ([_], [value]) = (left.as_slice(), right.as_slice()) {
            // Env: the value is os.Getenv(key), or a local bound once from it.
            let call = if value.kind() == "identifier" {
                let v = node_text(*value, source);
                let bindings: Vec<&(Vec<Node>, Vec<Node>)> = writes
                    .iter()
                    .filter(|(l, _)| {
                        l.iter()
                            .any(|x| x.kind() == "identifier" && node_text(*x, source) == v)
                    })
                    .collect();
                match bindings[..] {
                    [(l, r)] if l.len() == 1 && !addressed.contains(v) => r.first().copied(),
                    _ => None,
                }
            } else {
                Some(*value)
            };
            if let Some([key]) = call
                .and_then(|c| call_of(c, source, &["os.Getenv"]))
                .as_deref()
            {
                if let Some(ki) = index(key).filter(|_| untouched(key)) {
                    return Some(Helper::Env {
                        target: ti,
                        key: ki,
                    });
                }
            }
        }
        // Conn: `*conn, err = grpc.NewClient(addr, …)`.
        if left.len() == 2 && deref(left[0], source) == Some(target.as_str()) {
            if let [value] = right.as_slice() {
                let addr = call_of(*value, source, &["grpc.NewClient", "grpc.Dial"])
                    .and_then(|a| a.first().cloned())
                    .or_else(|| {
                        call_of(*value, source, &["grpc.DialContext"])
                            .and_then(|a| a.get(1).cloned())
                    });
                if let Some(ai) = addr.as_deref().filter(|a| untouched(a)).and_then(index) {
                    return Some(Helper::Conn { conn: ti, addr: ai });
                }
            }
        }
    }
    None
}

/// `x.F`, any operand: the field name.
fn field_name(n: Node, source: &[u8]) -> Option<String> {
    let n = bare(n);
    (n.kind() == "selector_expression")
        .then(|| {
            n.child_by_field_name("field")
                .map(|f| node_text(f, source).to_owned())
        })
        .flatten()
}

fn analyze(
    inventory: &Inventory,
    dir: &[u8],
    deadline: Instant,
    work: &mut usize,
) -> Option<Package> {
    let files = go_files(inventory, dir);
    if files.is_empty() {
        return None;
    }
    let mut out = Package::default();
    let withhold = |out: &mut Package, why: &str| {
        if out.withheld.is_none() {
            out.withheld = Some(why.to_owned());
        }
    };
    // Every non-test Go file of the directory must be read.
    let prefix = if dir.is_empty() {
        Vec::new()
    } else {
        [dir, b"/"].concat()
    };
    let unread = inventory.entries.iter().any(|e| {
        e.path.starts_with(&prefix)
            && !e.path[prefix.len()..].contains(&b'/')
            && e.path.ends_with(b".go")
            && !e.path.ends_with(b"_test.go")
            && !inventory.kept.contains_key(&e.path)
    });
    if unread {
        withhold(&mut out, "a Go file of the package is not read");
    }
    let bytes: usize = files.iter().map(|f| inventory.kept[f].len()).sum();
    if files.len() > MAX_FILES || bytes > MAX_PACKAGE_BYTES || bytes > *work {
        withhold(&mut out, "the package is too large to read");
        return Some(out);
    }
    *work -= bytes;
    let mut trees: Vec<(Vec<u8>, tree_sitter::Tree, Vec<usize>)> = Vec::new();
    for f in &files {
        match parse(&inventory.kept[f], deadline) {
            Some(t) => trees.push((f.clone(), t, newlines(&inventory.kept[f]))),
            None => withhold(&mut out, "a Go file of the package could not be parsed"),
        }
    }
    let mut package_name: Option<String> = None;
    // Each package struct's fields, with the field's type name when it may be a
    // package struct (by value or pointer; resolved after all types are known).
    let mut raw_fields: BTreeMap<String, Vec<(String, String)>> = BTreeMap::new();
    let mut helpers: BTreeMap<String, Helper> = BTreeMap::new();
    let mut helper_bodies: Vec<(Vec<u8>, usize, usize)> = Vec::new();
    for (path, tree, _) in &trees {
        let source = &inventory.kept[path];
        for top in named(tree.root_node()) {
            match top.kind() {
                "package_clause" => {
                    let name = named(top)
                        .first()
                        .map(|n| node_text(*n, source).to_owned())
                        .unwrap_or_default();
                    if package_name.get_or_insert(name.clone()) != &name {
                        withhold(&mut out, "its files declare different packages");
                    }
                }
                "type_declaration" => {
                    for spec in named(top).into_iter().filter(|n| n.kind() == "type_spec") {
                        let Some(t) = spec
                            .child_by_field_name("type")
                            .filter(|t| t.kind() == "struct_type")
                        else {
                            continue;
                        };
                        let Some(name) = spec.child_by_field_name("name") else {
                            continue;
                        };
                        let mut list = Vec::new();
                        let mut b = 50_000;
                        each(t, &mut b, |n| {
                            if n.kind() != "field_declaration" {
                                return;
                            }
                            let ty = n
                                .child_by_field_name("type")
                                .map(|t| node_text(t, source).trim_start_matches('*').to_owned())
                                .unwrap_or_default();
                            let names: Vec<String> = named(n)
                                .into_iter()
                                .filter(|c| c.kind() == "field_identifier")
                                .map(|c| node_text(c, source).to_owned())
                                .collect();
                            if names.is_empty() {
                                // An embedded field is named by its type.
                                let embedded = ty.rsplit('.').next().unwrap_or(&ty).to_owned();
                                list.push((embedded, ty));
                            } else {
                                list.extend(names.into_iter().map(|f| (f, ty.clone())));
                            }
                        });
                        raw_fields.insert(node_text(name, source).to_owned(), list);
                    }
                }
                "import_declaration" => {
                    if node_text(top, source).contains("\"reflect\"")
                        || node_text(top, source).contains("\"unsafe\"")
                    {
                        withhold(&mut out, "it imports reflect or unsafe");
                    }
                }
                "function_declaration" => {
                    if let (Some(name), Some(summary)) =
                        (top.child_by_field_name("name"), helper(top, source))
                    {
                        helpers.insert(node_text(name, source).to_owned(), summary);
                        if let Some(body) = top.child_by_field_name("body") {
                            helper_bodies.push((path.clone(), body.start_byte(), body.end_byte()));
                        }
                    }
                }
                _ => {}
            }
        }
    }
    // Fields, with the package struct each holds (by value or pointer).
    let fields: BTreeMap<String, Vec<(String, Option<String>)>> = raw_fields
        .iter()
        .map(|(s, list)| {
            let typed = list
                .iter()
                .map(|(f, t)| (f.clone(), raw_fields.contains_key(t).then(|| t.clone())))
                .collect();
            (s.clone(), typed)
        })
        .collect();
    // The package structs held by fields of each name (by value or pointer).
    let mut held: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    for list in fields.values() {
        for (f, nested) in list {
            if let Some(t) = nested {
                held.entry(f.clone()).or_default().insert(t.clone());
            }
        }
    }
    // Identifiers declared with a package struct type (by name, package-wide).
    let mut typed_names: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    for (path, tree, _) in &trees {
        let source = &inventory.kept[path];
        let mut b = MAX_NODES;
        each(tree.root_node(), &mut b, |n| {
            if !matches!(n.kind(), "var_spec" | "parameter_declaration") {
                return;
            }
            let ty = n
                .child_by_field_name("type")
                .map(|t| node_text(t, source).trim_start_matches('*').to_owned())
                .unwrap_or_default();
            if !fields.contains_key(&ty) {
                return;
            }
            for c in named(n).into_iter().filter(|c| c.kind() == "identifier") {
                typed_names
                    .entry(node_text(c, source).to_owned())
                    .or_default()
                    .insert(ty.clone());
            }
        });
    }
    if Instant::now() >= deadline {
        withhold(&mut out, "the analysis ran out of time");
    }
    let in_helper = |path: &[u8], at: usize| {
        helper_bodies
            .iter()
            .any(|(p, s, e)| p == path && *s <= at && at < *e)
    };
    let mut budget = MAX_NODES;
    // Struct types whose whole value is replaced somewhere; names reassigned;
    // fields selected through each name; one example line for the marks.
    let mut replaced: BTreeSet<String> = BTreeSet::new();
    let mut reassigned: BTreeSet<String> = BTreeSet::new();
    let mut selected: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    let mut example: Option<Step> = None;
    for (path, tree, lines) in &trees {
        let source = &inventory.kept[path];
        let step = |n: Node, claim: String| line_at(path, source, lines, n, claim);
        // Imports: alias → local generated package directory (aliased only).
        let mut imports: BTreeMap<String, Vec<u8>> = BTreeMap::new();
        let mut nodes: Vec<Node> = Vec::new();
        if !each(tree.root_node(), &mut budget, |n| nodes.push(n)) {
            withhold(&mut out, "the package is too large to read");
            return Some(out);
        }
        for n in nodes.iter().filter(|n| n.kind() == "import_spec") {
            let Some(import) = n
                .child_by_field_name("path")
                .and_then(|p| named(p).into_iter().next())
                .map(|p| node_text(p, source).to_owned())
            else {
                continue;
            };
            if let (Some(alias), Some(target)) = (
                n.child_by_field_name("name"),
                import_dir(inventory, dir, &import),
            ) {
                imports.insert(node_text(alias, source).to_owned(), target);
            }
        }
        // `&x.F` arguments a helper call consumes.
        let mut consumed: BTreeSet<usize> = BTreeSet::new();
        for n in &nodes {
            // Helper calls.
            if n.kind() == "call_expression" {
                let callee = n
                    .child_by_field_name("function")
                    .map(|c| node_text(c, source))
                    .unwrap_or("");
                let args = n
                    .child_by_field_name("arguments")
                    .map(named)
                    .unwrap_or_default();
                if let Some(summary) = helpers.get(callee) {
                    let (target, value) = match *summary {
                        Helper::Env { target, key } => (target, key),
                        Helper::Conn { conn, addr } => (conn, addr),
                    };
                    if let Some(arg) = args.get(target) {
                        if let Some(field) =
                            address_of(*arg, source).and_then(|o| field_name(o, source))
                        {
                            consumed.insert(arg.start_byte());
                            let write = match (*summary, args.get(value)) {
                                (Helper::Env { .. }, Some(v)) => {
                                    literal(*v, source).map_or(Write::Other, Write::Env)
                                }
                                (Helper::Conn { .. }, Some(v)) => {
                                    field_name(*v, source).map_or(Write::Other, Write::Conn)
                                }
                                _ => Write::Other,
                            };
                            record(&mut out.writes, field, write, || {
                                step(*n, format!("{callee} writes the field"))
                            });
                        }
                    }
                }
            }
        }
        for n in &nodes {
            // Assignment-like writes.
            let left = left_of(*n);
            if !left.is_empty() && !in_helper(path, n.start_byte()) {
                let right = n
                    .child_by_field_name("right")
                    .map(named)
                    .unwrap_or_default();
                for (i, l) in left.iter().enumerate() {
                    if deref(*l, source).is_some()
                        || (bare(*l).kind() == "unary_expression"
                            && node_text(*l, source).trim_start().starts_with('*'))
                    {
                        withhold(&mut out, "it writes through a pointer");
                        continue;
                    }
                    if bare(*l).kind() == "identifier" {
                        // Replacing a variable (an assignment, a range target, or a
                        // redeclaring `:=`) writes every field selected through its
                        // name anywhere, and all fields of its struct types.
                        let name = node_text(bare(*l), source);
                        let redeclares = n.kind() != "short_var_declaration" || left.len() > 1;
                        if redeclares {
                            reassigned.insert(name.to_owned());
                            if example.is_none() {
                                example = Some(step(*n, "a variable is replaced".into()));
                            }
                        }
                        let mut types: BTreeSet<String> = if redeclares {
                            typed_names.get(name).cloned().unwrap_or_default()
                        } else {
                            BTreeSet::new()
                        };
                        if n.kind() == "assignment_statement" {
                            if let Some(r) = right.get(i) {
                                let t = node_text(*r, source);
                                let ty = t
                                    .strip_prefix("new(")
                                    .and_then(|x| x.strip_suffix(')'))
                                    .or_else(|| t.trim_start_matches('&').split('{').next())
                                    .map(str::trim)
                                    .unwrap_or("");
                                if fields.contains_key(ty) {
                                    types.insert(ty.to_owned());
                                }
                            }
                        }
                        if !types.is_empty() && example.is_none() {
                            example = Some(step(*n, "a struct value is replaced".into()));
                        }
                        replaced.extend(types);
                        continue;
                    }
                    let Some(field) = field_name(*l, source) else {
                        continue;
                    };
                    if let Some(types) = held.get(&field) {
                        replaced.extend(types.iter().cloned());
                        if example.is_none() {
                            example = Some(step(*n, "a struct field is replaced".into()));
                        }
                    }
                    let write = match right.as_slice() {
                        [r] if i == 0 && n.kind() != "range_clause" => {
                            let callee = r
                                .child_by_field_name("function")
                                .map(|c| node_text(c, source))
                                .unwrap_or("");
                            let args = r
                                .child_by_field_name("arguments")
                                .map(named)
                                .unwrap_or_default();
                            match (r.kind(), callee) {
                                ("call_expression", "os.Getenv") if left.len() == 1 => args
                                    .first()
                                    .and_then(|a| literal(*a, source))
                                    .map_or(Write::Other, Write::Env),
                                ("call_expression", "grpc.NewClient" | "grpc.Dial") => args
                                    .first()
                                    .and_then(|a| field_name(*a, source))
                                    .map_or(Write::Other, Write::Conn),
                                ("call_expression", "grpc.DialContext") => args
                                    .get(1)
                                    .and_then(|a| field_name(*a, source))
                                    .map_or(Write::Other, Write::Conn),
                                _ => Write::Other,
                            }
                        }
                        _ => Write::Other,
                    };
                    record(&mut out.writes, field, write, || {
                        step(*n, "writes the field".into())
                    });
                }
            }
            // Composite literals of a package struct: keyed fields, or all of them.
            if n.kind() == "composite_literal" {
                let ty = n
                    .child_by_field_name("type")
                    .map(|t| node_text(t, source).to_owned())
                    .unwrap_or_default();
                if fields.contains_key(&ty) {
                    let elements = n.child_by_field_name("body").map(named).unwrap_or_default();
                    let keyed = elements.iter().all(|e| e.kind() == "keyed_element");
                    if keyed {
                        for e in &elements {
                            let Some(key) =
                                named(*e).first().map(|k| node_text(*k, source).to_owned())
                            else {
                                continue;
                            };
                            if let Some(types) = held.get(&key) {
                                replaced.extend(types.iter().cloned());
                            }
                            record(&mut out.writes, key, Write::Other, || {
                                step(*n, "a literal writes the field".into())
                            });
                        }
                    } else {
                        replaced.insert(ty.clone());
                    }
                    if example.is_none() {
                        example = Some(step(*n, "a literal writes the struct".into()));
                    }
                }
            }
            // `&x.F` anywhere else may be written through.
            if n.kind() == "unary_expression" && !consumed.contains(&n.start_byte()) {
                if let Some(field) = address_of(*n, source).and_then(|o| field_name(o, source)) {
                    if let Some(types) = held.get(&field) {
                        replaced.extend(types.iter().cloned());
                    }
                    record(&mut out.writes, field, Write::Other, || {
                        step(*n, "its address is taken".into())
                    });
                }
            }
            // Fields selected through each name (`x.F`, `x.c.F`), not method calls.
            if n.kind() == "selector_expression" {
                let method = n.parent().is_some_and(|p| {
                    p.kind() == "call_expression" && p.child_by_field_name("function") == Some(*n)
                });
                let mut root = *n;
                while root.kind() == "selector_expression" {
                    match root.child_by_field_name("operand") {
                        Some(o) => root = bare(o),
                        None => break,
                    }
                }
                if root.kind() == "identifier" && !method {
                    if let Some(field) = n.child_by_field_name("field") {
                        selected
                            .entry(node_text(root, source).to_owned())
                            .or_default()
                            .insert(node_text(field, source).to_owned());
                    }
                }
            }
        }
        // Registrations and clients.
        let mut scopes: BTreeMap<(usize, usize), ScopeInfo> = BTreeMap::new();
        for n in &nodes {
            if n.kind() != "call_expression" {
                continue;
            }
            let Some(c) = n
                .child_by_field_name("function")
                .filter(|c| c.kind() == "selector_expression")
            else {
                continue;
            };
            let alias = c
                .child_by_field_name("operand")
                .map(|o| node_text(o, source).to_owned())
                .unwrap_or_default();
            let name = c
                .child_by_field_name("field")
                .map(|f| node_text(f, source).to_owned())
                .unwrap_or_default();
            let Some(target) = imports.get(&alias).cloned() else {
                continue;
            };
            let args = n
                .child_by_field_name("arguments")
                .map(named)
                .unwrap_or_default();
            if let Some(x) = name
                .strip_prefix("Register")
                .and_then(|n| n.strip_suffix("Server"))
            {
                out.registers.push((
                    target.clone(),
                    x.to_owned(),
                    step(*n, format!("registers {x}")),
                ));
            }
            let Some(x) = name
                .strip_prefix("New")
                .and_then(|n| n.strip_suffix("Client"))
            else {
                continue;
            };
            let Some(field) = args
                .first()
                .filter(|_| args.len() == 1)
                .and_then(|a| field_name(*a, source))
            else {
                continue;
            };
            let made = step(*n, format!("a {x} client on {field}"));
            // Chained: `….NewXClient(r.C).Method(…)`.
            let chained = n
                .parent()
                .filter(|p| {
                    p.kind() == "selector_expression"
                        && p.child_by_field_name("operand") == Some(*n)
                })
                .and_then(|p| {
                    p.parent()
                        .filter(|g| g.kind() == "call_expression")
                        .map(|g| (p, g))
                });
            if let Some((sel, call)) = chained {
                let method = sel
                    .child_by_field_name("field")
                    .map(|f| node_text(f, source).to_owned())
                    .unwrap_or_default();
                let at = sel.child_by_field_name("field").unwrap_or(call);
                out.calls.push(ClientCall {
                    field,
                    generated: target,
                    service: x.to_owned(),
                    method: method.clone(),
                    steps: vec![made, step(at, format!("calls {method}"))],
                });
                continue;
            }
            // Local: `cl := ….NewXClient(r.C)`, `cl` bound once in its function.
            let Some(decl) = n
                .parent()
                .filter(|p| p.kind() == "expression_list")
                .and_then(|p| p.parent())
                .filter(|s| s.kind() == "short_var_declaration")
            else {
                continue;
            };
            let left = decl
                .child_by_field_name("left")
                .map(named)
                .unwrap_or_default();
            let [l] = left.as_slice() else { continue };
            let local = node_text(*l, source).to_owned();
            let mut scope = decl.parent();
            while let Some(sp) = scope {
                if matches!(
                    sp.kind(),
                    "function_declaration" | "method_declaration" | "func_literal"
                ) {
                    break;
                }
                scope = sp.parent();
            }
            let Some(scope) = scope else { continue };
            // Each scope's bindings and method uses, computed once and charged.
            let key = (scope.start_byte(), scope.end_byte());
            if let std::collections::btree_map::Entry::Vacant(slot) = scopes.entry(key) {
                let mut info = ScopeInfo::default();
                let complete = each(scope, &mut budget, |m| {
                    for x in left_of(m) {
                        if bare(x).kind() == "identifier" {
                            *info
                                .bindings
                                .entry(node_text(bare(x), source).to_owned())
                                .or_default() += 1;
                        }
                    }
                    if m.kind() == "parameter_declaration" {
                        for x in named(m).into_iter().filter(|x| x.kind() == "identifier") {
                            *info
                                .bindings
                                .entry(node_text(x, source).to_owned())
                                .or_default() += 1;
                        }
                    }
                    if let Some(o) = address_of(m, source).filter(|o| o.kind() == "identifier") {
                        *info
                            .bindings
                            .entry(node_text(o, source).to_owned())
                            .or_default() += 1;
                    }
                    if m.kind() == "call_expression" {
                        let operand = m
                            .child_by_field_name("function")
                            .filter(|f| f.kind() == "selector_expression")
                            .and_then(|f| f.child_by_field_name("operand"))
                            .filter(|o| o.kind() == "identifier");
                        if let Some(o) = operand {
                            info.uses
                                .entry(node_text(o, source).to_owned())
                                .or_default()
                                .push(m);
                        }
                    }
                });
                if !complete {
                    withhold(&mut out, "the package is too large to read");
                    return Some(out);
                }
                slot.insert(info);
            }
            let info = &scopes[&key];
            if info.bindings.get(&local) != Some(&1) {
                continue;
            }
            for u in info.uses.get(&local).cloned().unwrap_or_default() {
                let method = u
                    .child_by_field_name("function")
                    .and_then(|f| f.child_by_field_name("field"))
                    .map(|f| node_text(f, source).to_owned())
                    .unwrap_or_default();
                out.calls.push(ClientCall {
                    field: field.clone(),
                    generated: target.clone(),
                    service: x.to_owned(),
                    method: method.clone(),
                    steps: vec![made.clone(), step(u, format!("calls {method}"))],
                });
            }
        }
        if out.calls.len() > MAX_CALLS {
            withhold(&mut out, "it has too many client calls");
            out.calls.truncate(MAX_CALLS);
        }
    }
    // Expand once: reassigned names write the fields selected through them;
    // replaced struct values write every field they hold, transitively.
    if let Some(example) = example {
        for name in &reassigned {
            for f in selected.get(name).into_iter().flatten() {
                poison(&mut out.writes, f, &example);
                if let Some(types) = held.get(f) {
                    replaced.extend(types.iter().cloned());
                }
            }
        }
        let mut seen: BTreeSet<String> = BTreeSet::new();
        let mut stack: Vec<String> = replaced.into_iter().collect();
        while let Some(t) = stack.pop() {
            if !seen.insert(t.clone()) {
                continue;
            }
            for (f, nested) in fields.get(&t).into_iter().flatten() {
                poison(&mut out.writes, f, &example);
                if let Some(n) = nested {
                    stack.push(n.clone());
                }
            }
        }
    }
    Some(out)
}

/// A function's identifier bindings and the calls made on each identifier.
#[derive(Default)]
struct ScopeInfo<'t> {
    bindings: BTreeMap<String, usize>,
    uses: BTreeMap<String, Vec<Node<'t>>>,
}

/// Keeps at most two writes of a field: one resolves it, two never do.
fn record(
    writes: &mut BTreeMap<String, Vec<(Write, Step)>>,
    field: String,
    write: Write,
    step: impl FnOnce() -> Step,
) {
    let list = writes.entry(field).or_default();
    if list.len() < 2 {
        list.push((write, step()));
    }
}

/// Marks a field as written more than once.
fn poison(writes: &mut BTreeMap<String, Vec<(Write, Step)>>, field: &str, step: &Step) {
    let list = writes.entry(field.to_owned()).or_default();
    while list.len() < 2 {
        list.push((Write::Other, step.clone()));
    }
}

/// The one resolved write of a field.
fn resolved<'p>(package: &'p Package, field: &str) -> Option<&'p (Write, Step)> {
    match package.writes.get(field).map(Vec::as_slice) {
        Some([one]) => Some(one),
        _ => None,
    }
}

/// gRPC interfaces, `serves` and `calls` from the Go code of Kubernetes workloads.
pub fn declarations(
    inventory: &Inventory,
    budget: Budget,
    known: &[Entity],
    workloads: &[WorkloadFact],
) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for e in known {
        b.know(&e.id);
    }
    let with_source: Vec<&WorkloadFact> = workloads.iter().filter(|w| w.source.is_some()).collect();
    if with_source.is_empty()
        || !inventory
            .entries
            .iter()
            .any(|e| e.path.ends_with(b".go") && matches!(e.kind, Kind::Regular { .. }))
    {
        return b.out;
    }
    let deadline = Instant::now() + DEADLINE;
    let mut work = MAX_TOTAL_BYTES;
    let mut packages: BTreeMap<Vec<u8>, Option<Package>> = BTreeMap::new();
    let mut gen: BTreeMap<Vec<u8>, Option<Generated>> = BTreeMap::new();
    for w in &with_source {
        let dir = w.source.clone().unwrap_or_default();
        if let std::collections::btree_map::Entry::Vacant(slot) = packages.entry(dir.clone()) {
            let p = analyze(inventory, &dir, deadline, &mut work);
            if let Some(p) = &p {
                for target in p
                    .registers
                    .iter()
                    .map(|r| r.0.clone())
                    .chain(p.calls.iter().map(|c| c.generated.clone()))
                {
                    if let std::collections::btree_map::Entry::Vacant(slot) =
                        gen.entry(target.clone())
                    {
                        slot.insert(generated(inventory, &target, deadline, &mut work));
                    }
                }
                if let Some(why) = &p.withheld {
                    b.note(
                        ADAPTER,
                        "call_unresolved",
                        format!("Calls from this Go package are not claimed: {why}."),
                        Some(&dir),
                    );
                }
            }
            slot.insert(p);
        }
    }
    // Registered services, per workload: full name → (lines).
    let mut interfaces: BTreeMap<(String, String), String> = BTreeMap::new();
    let mut entities = 0u64;
    let mut relations = 0u64;
    for w in &with_source {
        let Some(Some(p)) = packages.get(w.source.as_ref().unwrap()) else {
            continue;
        };
        let mut seen = BTreeSet::new();
        for (target, x, step) in &p.registers {
            let Some(Some(g)) = gen.get(target) else {
                continue;
            };
            if !g.registers.contains(x) {
                continue;
            }
            let Some((full, desc)) = g.services.get(x) else {
                continue;
            };
            if !seen.insert(full.clone()) {
                continue;
            }
            let id = record_id(
                ADAPTER,
                format!("{}.{}", b64(w.entity.as_bytes()), b64(full.as_bytes())),
            );
            let cite: Cite = (step.0.as_slice(), step.1);
            if !b.entity(
                ADAPTER,
                id.clone(),
                EntityKind::Interface,
                text(full, 256, "service"),
                Vec::new(),
                cite,
                Some(w.context.clone()),
                None,
            ) {
                continue;
            }
            entities += 1;
            b.add_proof(&id, (desc.0.as_slice(), desc.1), Some(desc.2.clone()));
            b.update(&id, |e| e.detail = Some("gRPC service".into()));
            b.occurrence_under(&id, &w.context, Some(&w.entity));
            b.relation(
                ADAPTER,
                Family::Contains,
                &w.entity,
                &id,
                Some(cite),
                Vec::new(),
            );
            let mut proof: Vec<(Cite, Option<String>)> = vec![
                (cite, Some(step.2.clone())),
                ((desc.0.as_slice(), desc.1), Some(desc.2.clone())),
            ];
            proof.extend(
                w.source_proof
                    .iter()
                    .map(|s| ((s.0.as_slice(), s.1), Some(s.2.clone()))),
            );
            if b.relation_with(
                ADAPTER,
                Family::Serves,
                &w.entity,
                &id,
                proof,
                Placement {
                    context: Some(w.context.clone()),
                    label: None,
                    protocol: Some("grpc".into()),
                },
                Vec::new(),
            ) {
                relations += 1;
            }
            interfaces.insert((w.entity.clone(), full.clone()), id);
        }
    }
    // Calls: client field flow → env literal → SM16.1 endpoint → registered interface.
    for w in &with_source {
        let Some(Some(p)) = packages.get(w.source.as_ref().unwrap()) else {
            continue;
        };
        let mut grouped: BTreeMap<String, (BTreeSet<String>, Vec<Step>)> = BTreeMap::new();
        let mut unresolved: BTreeSet<String> = BTreeSet::new();
        // A package whose writes were not all read claims no calls.
        let calls: &[ClientCall] = if p.withheld.is_some() { &[] } else { &p.calls };
        for call in calls {
            let Some(Some(g)) = gen.get(&call.generated) else {
                continue;
            };
            if !g.clients.contains(&call.service) {
                continue;
            }
            let Some((full, _)) = g.services.get(&call.service) else {
                continue;
            };
            let conn = resolved(p, &call.field);
            let Some((Write::Conn(addr_field), conn_step)) = conn else {
                unresolved.insert(format!(
                    "{full}: its connection field has no single resolved write"
                ));
                continue;
            };
            let Some((Write::Env(env), env_step)) = resolved(p, addr_field) else {
                unresolved.insert(format!("{full}: its address field has no single env write"));
                continue;
            };
            // Only the env of the container that runs the artifact counts.
            let Some(endpoint) = w.endpoints.iter().find(|e| {
                &e.env == env && e.container.is_some() && e.container == w.source_container
            }) else {
                unresolved.insert(format!("{full}: {env} names no workload in this context"));
                continue;
            };
            let Some(interface) = interfaces.get(&(endpoint.target.clone(), full.clone())) else {
                unresolved.insert(format!(
                    "{full}: the workload {env} names registers no analyzed server for it"
                ));
                continue;
            };
            let entry = grouped.entry(interface.clone()).or_default();
            entry.0.insert(call.method.clone());
            if entry.1.len() < MAX_PROOF_CALLS * 2 {
                entry.1.extend(call.steps.iter().cloned());
            }
            for s in [conn_step, env_step]
                .into_iter()
                .chain(endpoint.steps.iter())
            {
                if !entry.1.contains(s) {
                    entry.1.push(s.clone());
                }
            }
        }
        for message in unresolved.iter().take(32) {
            b.note_about(
                ADAPTER,
                "call_unresolved",
                format!("A gRPC call is not claimed: {}.", text(message, 400, "")),
                None,
                &w.entity,
            );
        }
        for (interface, (methods, mut steps)) in grouped {
            steps.truncate(48);
            let proof: Vec<(Cite, Option<String>)> = steps
                .iter()
                .map(|s| ((s.0.as_slice(), s.1), Some(s.2.clone())))
                .collect();
            let label = methods.into_iter().collect::<Vec<_>>().join(", ");
            if b.relation_with(
                ADAPTER,
                Family::Calls,
                &w.entity,
                &interface,
                proof,
                Placement {
                    context: Some(w.context.clone()),
                    label: Some(text(&label, 256, "call")),
                    protocol: Some("grpc".into()),
                },
                Vec::new(),
            ) {
                relations += 1;
            }
        }
    }
    b.out.counts.insert(ADAPTER, (entities, relations));
    b.out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn summary(code: &str) -> Option<Helper> {
        let source = format!("package main\n{code}\n");
        let tree = parse(source.as_bytes(), Instant::now() + Duration::from_secs(5)).unwrap();
        let f = named(tree.root_node())
            .into_iter()
            .find(|n| n.kind() == "function_declaration")
            .unwrap();
        helper(f, source.as_bytes())
    }

    use crate::architecture::inventory::{Entry, Stats};

    const BASE: &str = "package main\nimport (\n\tpb \"example.com/web/genproto\"\n\t\"os\"\n)\ntype server struct {\n\tadAddr string\n\tadConn *grpc.ClientConn\n}\nfunc main() {\n\ts := new(server)\n\tmustMapEnv(&s.adAddr, \"AD_ADDR\")\n\tmustConnGRPC(ctx, &s.adConn, s.adAddr)\n\tpb.NewAdClient(s.adConn).Get()\n}\nfunc mustMapEnv(target *string, key string) { *target = os.Getenv(key) }\nfunc mustConnGRPC(ctx context.Context, conn **grpc.ClientConn, addr string) {\n\tvar err error\n\t*conn, err = grpc.NewClient(addr)\n}\n";

    /// A package's analysis with `extra` appended to `main.go`; `unkept` lists
    /// package files present but not read.
    fn package(extra: &str, unkept: &[&str]) -> Package {
        let main = format!("{BASE}{extra}");
        let kept: Vec<(&str, String)> = vec![
            ("web/go.mod", "module example.com/web\n".into()),
            ("web/main.go", main),
        ];
        let mut entries: Vec<Entry> = kept
            .iter()
            .map(|(p, t)| Entry {
                path: p.as_bytes().to_vec(),
                kind: Kind::Regular {
                    digest: [1; 32],
                    size: t.len() as u64,
                    executable: false,
                    oversized: false,
                },
            })
            .collect();
        entries.extend(unkept.iter().map(|p| Entry {
            path: p.as_bytes().to_vec(),
            kind: Kind::Regular {
                digest: [2; 32],
                size: 2 << 20,
                executable: false,
                oversized: false,
            },
        }));
        let inventory = Inventory {
            entries,
            kept: kept
                .into_iter()
                .map(|(p, t)| (p.as_bytes().to_vec(), t.into_bytes()))
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        };
        analyze(
            &inventory,
            b"web",
            Instant::now() + Duration::from_secs(10),
            &mut usize::MAX.clone(),
        )
        .unwrap()
    }

    fn resolves(p: &Package) -> bool {
        p.withheld.is_none()
            && matches!(resolved(p, "adConn"), Some((Write::Conn(f), _)) if f == "adAddr")
            && matches!(resolved(p, "adAddr"), Some((Write::Env(e), _)) if e == "AD_ADDR")
    }

    #[test]
    fn every_write_of_a_field_counts_wherever_it_is() {
        assert!(resolves(&package("", &[])), "the base resolves");
        let cases = [
            ("a parameter", "func re(t *server) { t.adConn = nil }\n"),
            (
                "an alias",
                "func re2(s *server) { srv := s; srv.adConn = nil }\n",
            ),
            (
                "a positional literal",
                "func re3() { _ = server{\"x\", nil} }\n",
            ),
            (
                "a package-level closure",
                "var hook = func(t *server) { t.adAddr = \"x\" }\n",
            ),
            (
                "a range target",
                "func re4(s *server, cs []*grpc.ClientConn) { for _, s.adConn = range cs {} }\n",
            ),
            (
                "an address taken",
                "func re5(s *server) { keep(&s.adConn) }\n",
            ),
        ];
        for (what, extra) in cases {
            assert!(!resolves(&package(extra, &[])), "{what}");
        }
        // A pointer write, reflection or an unread file withholds the package.
        assert!(
            package("func re6(s *server) { p := &s.adConn; *p = nil }\n", &[])
                .withheld
                .is_some()
        );
        assert!(package("import \"reflect\"\n", &[]).withheld.is_some());
        assert!(package("", &["web/zz.go"]).withheld.is_some());
        assert!(
            package("", &["web/zz_test.go", "web/sub/x.go"])
                .withheld
                .is_none(),
            "tests and subpackages are other packages"
        );
    }

    /// Analyzes one `main.go` (with `go.mod`) and says whether `adConn` resolves.
    fn nested(main: &str) -> bool {
        let kept: Vec<(&str, String)> = vec![
            ("web/go.mod", "module example.com/web\n".into()),
            ("web/main.go", main.into()),
        ];
        let inventory = Inventory {
            entries: kept
                .iter()
                .map(|(p, t)| Entry {
                    path: p.as_bytes().to_vec(),
                    kind: Kind::Regular {
                        digest: [1; 32],
                        size: t.len() as u64,
                        executable: false,
                        oversized: false,
                    },
                })
                .collect(),
            kept: kept
                .into_iter()
                .map(|(p, t)| (p.as_bytes().to_vec(), t.into_bytes()))
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        };
        let p = analyze(
            &inventory,
            b"web",
            Instant::now() + Duration::from_secs(10),
            &mut usize::MAX.clone(),
        )
        .unwrap();
        p.withheld.is_none() && matches!(resolved(&p, "adConn"), Some((Write::Conn(_), _)))
    }

    const NESTED: &str = "package main\ntype clients struct {\n\tadAddr string\n\tadConn *grpc.ClientConn\n}\ntype server struct {\n\tc clients\n}\nfunc main() {\n\ts := new(server)\n\tmustMapEnv(&s.c.adAddr, \"AD_ADDR\")\n\tmustConnGRPC(ctx, &s.c.adConn, s.c.adAddr)\n}\nfunc mustMapEnv(target *string, key string) { *target = os.Getenv(key) }\nfunc mustConnGRPC(ctx context.Context, conn **grpc.ClientConn, addr string) {\n\tvar err error\n\t*conn, err = grpc.NewClient(addr)\n}\n";

    #[test]
    fn replacing_a_struct_value_writes_every_field_it_holds() {
        assert!(nested(NESTED), "a nested field written once resolves");
        let cases = [
            ("a zero value", "func r(s *server) { s.c = clients{} }\n"),
            ("a copy", "func r(s, o *server) { s.c = o.c }\n"),
            (
                "a replaced variable",
                "func r(z server, o server) { z = o }\n",
            ),
            (
                "a new value",
                "func r(s *server) { var t *server\n t = &server{} }\n",
            ),
            (
                "an embedded struct",
                "type outer struct { clients }\nfunc r(o *outer) { o.clients = clients{} }\n",
            ),
        ];
        for (what, extra) in cases {
            assert!(!nested(&format!("{NESTED}{extra}")), "{what}");
        }
        // A `:=` variable replaced by a function result, its type unknown.
        let local = NESTED
            .replace(
                "s := new(server)\n\tmustMapEnv(&s.c.adAddr",
                "c := clients{}\n\tmustMapEnv(&c.adAddr",
            )
            .replace(
                "mustConnGRPC(ctx, &s.c.adConn, s.c.adAddr)",
                "mustConnGRPC(ctx, &c.adConn, c.adAddr)",
            );
        assert!(nested(&local), "a local struct written once resolves");
        assert!(!nested(&format!("{local}func fresh() clients {{ return clients{{}} }}\nfunc r() {{ c := clients{{}}\n c = fresh() }}\n")), "a function result");
        assert!(
            !nested(&format!(
                "{local}func r(cs []clients) {{ var c clients\n for _, c = range cs {{}} }}\n"
            )),
            "a range target"
        );
    }

    #[test]
    fn replacing_a_large_struct_often_stays_small() {
        let fields: String = (0..3_000).map(|i| format!("\tf{i} int\n")).collect();
        let assigns: String = (0..3_000).map(|_| "\tz = o\n").collect();
        let extra =
            format!("type big struct {{\n{fields}}}\nfunc r(z big, o big) {{\n{assigns}}}\n");
        let started = Instant::now();
        let p = package(&extra, &[]);
        assert!(
            started.elapsed() < Duration::from_secs(20),
            "{:?}",
            started.elapsed()
        );
        assert!(
            p.writes.values().all(|w| w.len() <= 2),
            "writes are bounded per field"
        );
        assert!(resolves(&p), "an unrelated struct leaves the base resolved");
    }

    #[test]
    fn many_local_clients_are_read_in_linear_time() {
        let mut extra = String::from("func (s *server) many() {\n");
        for i in 0..10_000 {
            extra.push_str(&format!("\tc{i} := pb.NewAdClient(s.adConn)\n"));
        }
        extra.push_str("}\n");
        let started = Instant::now();
        let _ = package(&extra, &[]);
        assert!(
            started.elapsed() < Duration::from_secs(20),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn helpers_whose_inputs_are_rewritten_are_not_summarized() {
        assert!(summary("func c(conn **grpc.ClientConn, addr string) { if o := os.Getenv(\"O\"); o != \"\" { addr = o }\n *conn, err = grpc.NewClient(addr) }").is_none());
        assert!(summary("func m(target *string, key string) { key = \"LEGACY_\" + key\n *target = os.Getenv(key) }").is_none());
        assert!(summary(
            "func m(target *string, key string) { *target = os.Getenv(key)\n *(target) = \"x\" }"
        )
        .is_none());
        assert!(summary(
            "func m(target *string, key string) { other(&key)\n *target = os.Getenv(key) }"
        )
        .is_none());
    }

    #[test]
    fn only_the_two_helper_forms_are_summarized() {
        let env = summary("func m(target *string, key string) {\n\tv := os.Getenv(key)\n\tif v == \"\" { panic(key) }\n\t*target = v\n}");
        assert!(matches!(env, Some(Helper::Env { target: 0, key: 1 })));
        let direct = summary("func m(key string, target *string) { *target = os.Getenv(key) }");
        assert!(matches!(direct, Some(Helper::Env { target: 1, key: 0 })));
        let conn = summary("func c(ctx context.Context, conn **grpc.ClientConn, addr string) {\n\tvar err error\n\t*conn, err = grpc.NewClient(addr,\n\t\tgrpc.WithInsecure())\n}");
        assert!(matches!(conn, Some(Helper::Conn { conn: 1, addr: 2 })));
        // A rewritten value, a second write or another source is not summarized.
        assert!(summary(
            "func m(target *string, key string) { *target = os.Getenv(key) + \":80\" }"
        )
        .is_none());
        assert!(summary("func m(target *string, key string) { v := os.Getenv(key)\n *target = v\n *target = \"x\" }").is_none());
        assert!(summary("func m(target *string, key string) { *target = lookup(key) }").is_none());
        assert!(summary(
            "func c(conn **grpc.ClientConn, addr string) { *conn, err = grpc.NewClient(other) }"
        )
        .is_none());
    }
}
