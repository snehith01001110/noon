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

/// The line holding a node.
fn line_of(path: &[u8], source: &[u8], n: Node, claim: String) -> Step {
    let at = n.start_byte();
    let start = source[..at]
        .iter()
        .rposition(|b| *b == b'\n')
        .map_or(0, |i| i + 1);
    let end = source[at..]
        .iter()
        .position(|b| *b == b'\n')
        .map_or(source.len(), |i| at + i);
    let start = start
        + source[start..at]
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
                                                line_of(
                                                    &path,
                                                    source,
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

/// A client use: the struct type and connection field, the generated package
/// directory and short service name, the method, and the lines.
struct ClientCall {
    owner: String,
    field: String,
    generated: Vec<u8>,
    service: String,
    method: String,
    steps: Vec<Step>,
}

#[derive(Default)]
struct Package {
    /// Writes of each (struct type, field), with each write's line.
    writes: BTreeMap<(String, String), Vec<(Write, Step)>>,
    calls: Vec<ClientCall>,
    /// Registrations: generated package directory, short name, the line.
    registers: Vec<(Vec<u8>, String, Step)>,
    complete: bool,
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

/// Whether `n` is the call `function(args…)` with exactly these identifier
/// arguments at the given positions (others may be anything).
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

/// A helper's summary, from its syntax tree: the target parameter has exactly
/// one write in the body, and its value is exactly the recognized source.
/// - Env: `*target = os.Getenv(key)`, or `*target = v` with `v := os.Getenv(key)`
///   the only binding of `v`.
/// - Conn: `*conn, err = grpc.NewClient(addr, …)` (or `Dial`, or
///   `DialContext(ctx, addr, …)`).
fn helper(f: Node, source: &[u8]) -> Option<Helper> {
    let params = params(f, source);
    let body = f.child_by_field_name("body")?;
    // Every assignment in the body: (left texts, right nodes).
    let mut assignments: Vec<(Vec<String>, Vec<Node>)> = Vec::new();
    let mut budget = 20_000;
    each(body, &mut budget, |n| {
        if matches!(n.kind(), "assignment_statement" | "short_var_declaration") {
            let left = n.child_by_field_name("left").map(named).unwrap_or_default();
            let right = n
                .child_by_field_name("right")
                .map(named)
                .unwrap_or_default();
            assignments.push((
                left.iter()
                    .map(|l| node_text(*l, source).to_owned())
                    .collect(),
                right,
            ));
        }
    });
    if budget == 0 {
        return None;
    }
    let writes = |target: &str| -> Vec<&(Vec<String>, Vec<Node>)> {
        assignments
            .iter()
            .filter(|(left, _)| left.iter().any(|l| l == target))
            .collect()
    };
    let index = |name: &str| params.iter().position(|p| p == name && !p.is_empty());
    for (ti, target) in params.iter().enumerate().filter(|(_, p)| !p.is_empty()) {
        let star = format!("*{target}");
        let [(left, right)] = writes(&star)[..] else {
            continue;
        };
        // Env: one left, one right.
        if let ([_], [value]) = (left.as_slice(), right.as_slice()) {
            let source_call = if value.kind() == "identifier" {
                let v = node_text(*value, source);
                match writes(v)[..] {
                    [(_, r)] => r.first().copied(),
                    _ => None,
                }
            } else {
                Some(*value)
            };
            if let Some(args) = source_call.and_then(|c| call_of(c, source, &["os.Getenv"])) {
                if let [key] = args.as_slice() {
                    if let Some(ki) = index(key) {
                        return Some(Helper::Env {
                            target: ti,
                            key: ki,
                        });
                    }
                }
            }
        }
        // Conn: `*conn, err = grpc.NewClient(addr, …)`.
        if left.first() == Some(&star) && left.len() == 2 {
            if let [value] = right.as_slice() {
                let addr = call_of(*value, source, &["grpc.NewClient", "grpc.Dial"])
                    .and_then(|a| a.first().cloned())
                    .or_else(|| {
                        call_of(*value, source, &["grpc.DialContext"])
                            .and_then(|a| a.get(1).cloned())
                    });
                if let Some(ai) = addr.as_deref().and_then(index) {
                    return Some(Helper::Conn { conn: ti, addr: ai });
                }
            }
        }
    }
    None
}

/// The struct type a selector's operand has, in a function: its receiver, or
/// a local `x := new(T)`, `x := &T{…}` or `var x T`.
fn types_in(
    f: Node,
    source: &[u8],
    structs: &BTreeSet<String>,
    budget: &mut usize,
) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    if let Some(receiver) = f.child_by_field_name("receiver") {
        for p in named(receiver) {
            let name = p
                .child_by_field_name("name")
                .map(|n| node_text(n, source).to_owned());
            let ty = p
                .child_by_field_name("type")
                .map(|t| node_text(t, source).trim_start_matches('*').to_owned());
            if let (Some(n), Some(t)) = (name, ty) {
                if structs.contains(&t) {
                    out.insert(n, t);
                }
            }
        }
    }
    let mut ambiguous = BTreeSet::new();
    each(f, budget, |n| {
        if n.kind() == "short_var_declaration" {
            let left = n.child_by_field_name("left").map(named).unwrap_or_default();
            let right = n
                .child_by_field_name("right")
                .map(named)
                .unwrap_or_default();
            if let ([l], [r]) = (left.as_slice(), right.as_slice()) {
                let t = node_text(*r, source);
                let ty = t
                    .strip_prefix("new(")
                    .and_then(|x| x.strip_suffix(')'))
                    .or_else(|| t.strip_prefix('&').and_then(|x| x.split('{').next()))
                    .map(str::trim);
                let name = node_text(*l, source).to_owned();
                match ty.filter(|ty| structs.contains(*ty)) {
                    Some(ty) if !out.contains_key(&name) => {
                        out.insert(name, ty.to_owned());
                    }
                    _ => {
                        if out.contains_key(&name) {
                            ambiguous.insert(name);
                        }
                    }
                }
            }
        }
    });
    for name in ambiguous {
        out.remove(&name);
    }
    out
}

/// `x.F` as (type of x, F).
fn field_of(n: Node, source: &[u8], types: &BTreeMap<String, String>) -> Option<(String, String)> {
    if n.kind() != "selector_expression" {
        return None;
    }
    let operand = n.child_by_field_name("operand")?;
    let field = n.child_by_field_name("field")?;
    if operand.kind() != "identifier" {
        return None;
    }
    Some((
        types.get(node_text(operand, source))?.clone(),
        node_text(field, source).to_owned(),
    ))
}

fn analyze(
    inventory: &Inventory,
    dir: &[u8],
    deadline: Instant,
    work: &mut usize,
) -> Option<Package> {
    let files = go_files(inventory, dir);
    if files.is_empty() || files.len() > MAX_FILES {
        return None;
    }
    let bytes: usize = files.iter().map(|f| inventory.kept[f].len()).sum();
    if bytes > MAX_PACKAGE_BYTES {
        return None;
    }
    *work = work.checked_sub(bytes)?;
    let trees: Vec<(Vec<u8>, tree_sitter::Tree)> = files
        .iter()
        .map(|f| parse(&inventory.kept[f], deadline).map(|t| (f.clone(), t)))
        .collect::<Option<_>>()?;
    let mut package_name: Option<String> = None;
    let mut structs: BTreeSet<String> = BTreeSet::new();
    let mut helpers: BTreeMap<String, Helper> = BTreeMap::new();
    for (path, tree) in &trees {
        let source = &inventory.kept[path];
        for top in named(tree.root_node()) {
            match top.kind() {
                "package_clause" => {
                    let name = named(top)
                        .first()
                        .map(|n| node_text(*n, source).to_owned())?;
                    if package_name.get_or_insert(name.clone()) != &name {
                        return None;
                    }
                }
                "type_declaration" => {
                    for spec in named(top).into_iter().filter(|n| n.kind() == "type_spec") {
                        if spec
                            .child_by_field_name("type")
                            .is_some_and(|t| t.kind() == "struct_type")
                        {
                            if let Some(name) = spec.child_by_field_name("name") {
                                structs.insert(node_text(name, source).to_owned());
                            }
                        }
                    }
                }
                "function_declaration" => {
                    if let (Some(name), Some(summary)) =
                        (top.child_by_field_name("name"), helper(top, source))
                    {
                        helpers.insert(node_text(name, source).to_owned(), summary);
                    }
                }
                _ => {}
            }
        }
    }
    let mut out = Package {
        complete: true,
        ..Package::default()
    };
    let mut budget = MAX_NODES;
    for (path, tree) in &trees {
        let source = &inventory.kept[path];
        // Imports: alias → local generated package directory.
        let mut imports: BTreeMap<String, Vec<u8>> = BTreeMap::new();
        for top in named(tree.root_node())
            .into_iter()
            .filter(|n| n.kind() == "import_declaration")
        {
            let mut specs = Vec::new();
            each(top, &mut budget, |n| {
                if n.kind() == "import_spec" {
                    specs.push(n);
                }
            });
            for spec in specs {
                let Some(import) = spec
                    .child_by_field_name("path")
                    .and_then(|p| named(p).into_iter().next())
                    .map(|p| node_text(p, source).to_owned())
                else {
                    continue;
                };
                let Some(target) = import_dir(inventory, dir, &import) else {
                    continue;
                };
                // Only aliased imports are followed: an unaliased one is named by
                // the imported package's own clause.
                if let Some(n) = spec.child_by_field_name("name") {
                    imports.insert(node_text(n, source).to_owned(), target);
                }
            }
        }
        for f in named(tree.root_node())
            .into_iter()
            .filter(|n| matches!(n.kind(), "function_declaration" | "method_declaration"))
        {
            let types = types_in(f, source, &structs, &mut budget);
            let mut locals: BTreeMap<String, (Vec<u8>, String, String, String, Step)> =
                BTreeMap::new();
            let mut local_bindings: BTreeMap<String, usize> = BTreeMap::new();
            let mut nodes: Vec<Node> = Vec::new();
            if !each(f, &mut budget, |n| nodes.push(n)) {
                out.complete = false;
                return Some(out);
            }
            for n in &nodes {
                // Bindings of identifiers, to know a local client is bound once.
                if matches!(
                    n.kind(),
                    "short_var_declaration" | "assignment_statement" | "var_spec" | "range_clause"
                ) {
                    let left = n
                        .child_by_field_name("left")
                        .or_else(|| n.child_by_field_name("name"));
                    for l in left
                        .map(|l| {
                            if l.kind() == "expression_list" {
                                named(l)
                            } else {
                                vec![l]
                            }
                        })
                        .unwrap_or_default()
                    {
                        if l.kind() == "identifier" {
                            *local_bindings
                                .entry(node_text(l, source).to_owned())
                                .or_default() += 1;
                        }
                    }
                }
                // Assignments to fields.
                if matches!(n.kind(), "assignment_statement" | "short_var_declaration") {
                    let left = n.child_by_field_name("left").map(named).unwrap_or_default();
                    let right = n
                        .child_by_field_name("right")
                        .map(named)
                        .unwrap_or_default();
                    for (i, l) in left.iter().enumerate() {
                        let Some(key) = field_of(*l, source, &types) else {
                            continue;
                        };
                        let write = match right.first().filter(|_| right.len() == 1) {
                            Some(r) if i == 0 && r.kind() == "call_expression" => {
                                let callee = r
                                    .child_by_field_name("function")
                                    .map(|c| node_text(c, source))
                                    .unwrap_or("");
                                let args = r
                                    .child_by_field_name("arguments")
                                    .map(named)
                                    .unwrap_or_default();
                                match callee {
                                    "os.Getenv" if left.len() == 1 => args
                                        .first()
                                        .and_then(|a| literal(*a, source))
                                        .map_or(Write::Other, Write::Env),
                                    "grpc.NewClient" | "grpc.Dial" => args
                                        .first()
                                        .and_then(|a| field_of(*a, source, &types))
                                        .filter(|(t, _)| *t == key.0)
                                        .map_or(Write::Other, |(_, f)| Write::Conn(f)),
                                    _ => Write::Other,
                                }
                            }
                            _ => Write::Other,
                        };
                        out.writes
                            .entry(key)
                            .or_default()
                            .push((write, line_of(path, source, *n, "writes the field".into())));
                    }
                }
                // Composite literals of a struct type write their keyed fields.
                if n.kind() == "composite_literal" {
                    if let Some(ty) = n
                        .child_by_field_name("type")
                        .map(|t| node_text(t, source).to_owned())
                        .filter(|t| structs.contains(t))
                    {
                        for element in n.child_by_field_name("body").map(named).unwrap_or_default()
                        {
                            if let Some(key) = named(element).first() {
                                let field = node_text(*key, source).to_owned();
                                out.writes.entry((ty.clone(), field)).or_default().push((
                                    Write::Other,
                                    line_of(path, source, *n, "writes the field".into()),
                                ));
                            }
                        }
                    }
                }
                // `&x.F` passed to a call: a helper write, or an unknown one.
                if n.kind() == "call_expression" {
                    let callee = n.child_by_field_name("function");
                    let args = n
                        .child_by_field_name("arguments")
                        .map(named)
                        .unwrap_or_default();
                    let callee_name = callee.map(|c| node_text(c, source)).unwrap_or("");
                    let summary = helpers.get(callee_name).copied();
                    for (i, a) in args.iter().enumerate() {
                        if a.kind() != "unary_expression" || !node_text(*a, source).starts_with('&')
                        {
                            continue;
                        }
                        let Some(key) = a
                            .child_by_field_name("operand")
                            .and_then(|o| field_of(o, source, &types))
                        else {
                            continue;
                        };
                        let write = match summary {
                            Some(Helper::Env { target, key: k }) if target == i => args
                                .get(k)
                                .and_then(|v| literal(*v, source))
                                .map_or(Write::Other, Write::Env),
                            Some(Helper::Conn { conn, addr }) if conn == i => args
                                .get(addr)
                                .and_then(|v| field_of(*v, source, &types))
                                .filter(|(t, _)| *t == key.0)
                                .map_or(Write::Other, |(_, f)| Write::Conn(f)),
                            _ => Write::Other,
                        };
                        out.writes.entry(key).or_default().push((
                            write,
                            line_of(path, source, *n, format!("{callee_name} writes the field")),
                        ));
                    }
                    // Generated constructors and registrations: `alias.NewXClient(r.C)`.
                    if let Some(c) = callee.filter(|c| c.kind() == "selector_expression") {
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
                        if let Some(x) = name
                            .strip_prefix("Register")
                            .and_then(|n| n.strip_suffix("Server"))
                        {
                            out.registers.push((
                                target.clone(),
                                x.to_owned(),
                                line_of(path, source, *n, format!("registers {x}")),
                            ));
                        }
                        if let Some(x) = name
                            .strip_prefix("New")
                            .and_then(|n| n.strip_suffix("Client"))
                        {
                            let Some((owner, field)) = args
                                .first()
                                .filter(|_| args.len() == 1)
                                .and_then(|a| field_of(*a, source, &types))
                            else {
                                continue;
                            };
                            let made =
                                line_of(path, source, *n, format!("a {x} client on {field}"));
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
                                    owner,
                                    field,
                                    generated: target,
                                    service: x.to_owned(),
                                    method: method.clone(),
                                    steps: vec![
                                        made,
                                        line_of(path, source, at, format!("calls {method}")),
                                    ],
                                });
                                continue;
                            }
                            // Local: `cl := ….NewXClient(r.C)`.
                            let local = n
                                .parent()
                                .filter(|p| p.kind() == "expression_list")
                                .and_then(|p| p.parent())
                                .filter(|s| s.kind() == "short_var_declaration");
                            if let Some(decl) = local {
                                let left = decl
                                    .child_by_field_name("left")
                                    .map(named)
                                    .unwrap_or_default();
                                if let [l] = left.as_slice() {
                                    locals.insert(
                                        node_text(*l, source).to_owned(),
                                        (target, x.to_owned(), owner, field, made),
                                    );
                                }
                            }
                        }
                    }
                }
            }
            // Methods called on a local client bound once in the function.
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
                let operand = c
                    .child_by_field_name("operand")
                    .map(|o| node_text(o, source).to_owned())
                    .unwrap_or_default();
                let Some((target, x, owner, field, made)) = locals.get(&operand) else {
                    continue;
                };
                if local_bindings.get(&operand) != Some(&1) {
                    continue;
                }
                let method = c
                    .child_by_field_name("field")
                    .map(|f| node_text(f, source).to_owned())
                    .unwrap_or_default();
                out.calls.push(ClientCall {
                    owner: owner.clone(),
                    field: field.clone(),
                    generated: target.clone(),
                    service: x.clone(),
                    method: method.clone(),
                    steps: vec![
                        made.clone(),
                        line_of(path, source, *n, format!("calls {method}")),
                    ],
                });
            }
            if out.calls.len() > MAX_CALLS {
                out.complete = false;
                return Some(out);
            }
        }
    }
    Some(out)
}

/// The one resolved write of a field.
fn resolved<'p>(package: &'p Package, key: &(String, String)) -> Option<&'p (Write, Step)> {
    match package.writes.get(key).map(Vec::as_slice) {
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
                if !p.complete {
                    b.note(
                        ADAPTER,
                        "analysis_budget",
                        "This Go package is not fully read: it is too large.".into(),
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
        for call in &p.calls {
            let Some(Some(g)) = gen.get(&call.generated) else {
                continue;
            };
            if !g.clients.contains(&call.service) {
                continue;
            }
            let Some((full, _)) = g.services.get(&call.service) else {
                continue;
            };
            let conn = resolved(p, &(call.owner.clone(), call.field.clone()));
            let Some((Write::Conn(addr_field), conn_step)) = conn else {
                unresolved.insert(format!(
                    "{full}: its connection field has no single resolved write"
                ));
                continue;
            };
            let Some((Write::Env(env), env_step)) =
                resolved(p, &(call.owner.clone(), addr_field.clone()))
            else {
                unresolved.insert(format!("{full}: its address field has no single env write"));
                continue;
            };
            let Some((_, target, endpoint_steps)) =
                w.endpoints.iter().find(|(name, _, _)| name == env)
            else {
                unresolved.insert(format!("{full}: {env} names no workload in this context"));
                continue;
            };
            let Some(interface) = interfaces.get(&(target.clone(), full.clone())) else {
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
                .chain(endpoint_steps.iter().take(3))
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
