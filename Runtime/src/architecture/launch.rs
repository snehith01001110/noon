//! SM15: process launches from Swift (adapter `process_launch`, full tier).
//!
//! A `launches` relation needs every link of one chain in source:
//! 1. a constant binding of a literal auxiliary-executable lookup,
//!    `guard let x = Bundle.main.url(forAuxiliaryExecutable: "name")` or
//!    `let x = …`;
//! 2. later in the same statement list, with `x` never rebound there (or, SM26,
//!    through a deferred `let e` declared earlier and assigned `x` once, see
//!    `deferred_calls`), either
//!    - `p.executableURL = x` and `p.run()` on a local `let p = Process()`, or
//!    - `T(label: x, …)`, where `T` is declared exactly once among the
//!      repository's Swift sources and has exactly one initializer with that
//!      label, which sets `executableURL` of a `Process()` (a stored property or
//!      a local) from that parameter and runs it;
//! 3. the launched executable: exactly one declared Cargo binary named `name`
//!    (a binary's name is the executable it produces);
//! 4. the launching code: exactly one target that compiles the file, an Xcode
//!    target through its Sources phase or a synchronized folder, or a SwiftPM
//!    target by its folder.
//!
//! Anything else gets a note and no claim. Names never decide a role: the
//! literal is matched only against a declared executable's name.
use super::inventory::Inventory;
use super::model::*;
use super::packages::{Budget, Builder, Cite, Declarations, Placement};
use crate::swift_index::{args, children, string as literal, text as node_text};
use std::collections::{BTreeMap, BTreeSet};
use std::ops::ControlFlow;
use std::time::{Duration, Instant};
use tree_sitter::{Node, ParseOptions, Parser};

pub const ADAPTER: &str = "process_launch";
/// 2: the lookup may reach the call through a deferred `let` (SM26).
pub const VERSION: u64 = 2;
/// Source bytes parsed, nodes per file and lookups followed.
const MAX_PARSED: usize = 32 * 1024 * 1024;
const MAX_NODES: usize = 200_000;
const MAX_LOOKUPS: usize = 256;
/// Nodes walked following lookups, types scanned in the text, and target
/// membership entries, across the repository.
const MAX_WORK: usize = 4_000_000;
const MAX_MEMBERSHIP: usize = 500_000;
/// Safety limits far above normal use; the budgets above decide what is read.
const DEADLINE: Duration = Duration::from_secs(30);
const FILE_TIME: Duration = Duration::from_secs(5);

type Span = (usize, usize);
/// A cited line and what it shows.
type Step = (Vec<u8>, Span, String);
/// Each file's compiling targets, with the membership proof.
type Compilers = BTreeMap<Vec<u8>, Vec<(String, Vec<Step>)>>;

fn span(node: Node) -> Span {
    (node.start_byte(), node.end_byte())
}

/// `a.b.c` as its names (`self` included), or `None` for anything else.
fn dotted(node: Node, source: &[u8]) -> Option<Vec<String>> {
    match node.kind() {
        "simple_identifier" => Some(vec![node_text(node, source).to_owned()]),
        "self_expression" => Some(vec!["self".into()]),
        "navigation_expression" => {
            let mut head = dotted(node.child_by_field_name("target")?, source)?;
            let suffix = node.child_by_field_name("suffix")?;
            let name = suffix.child_by_field_name("suffix")?;
            if name.kind() != "simple_identifier" {
                return None;
            }
            head.push(node_text(name, source).to_owned());
            Some(head)
        }
        _ => None,
    }
}

/// The callee of a call, without `try`/`await` around the call.
fn call(node: Node) -> Option<Node> {
    let mut node = node;
    while matches!(node.kind(), "try_expression" | "await_expression") {
        node = node
            .child_by_field_name("expr")
            .or_else(|| children(node).into_iter().last())?;
    }
    (node.kind() == "call_expression").then_some(node)
}

fn callee<'t>(call: Node<'t>) -> Option<Node<'t>> {
    children(call)
        .into_iter()
        .find(|n| n.kind() != "call_suffix")
}

/// `Process()`: a new process with no arguments.
fn new_process(node: Node, source: &[u8]) -> bool {
    call(node).is_some_and(|c| {
        callee(c)
            .is_some_and(|f| f.kind() == "simple_identifier" && node_text(f, source) == "Process")
            && args(c, source).is_some_and(|a| a.is_empty())
    })
}

/// The name a `let` declaration binds, with its value.
fn let_binding<'t>(node: Node<'t>, source: &[u8]) -> Option<(String, Node<'t>)> {
    if node.kind() != "property_declaration" {
        return None;
    }
    let mutability = children(node)
        .into_iter()
        .find(|n| n.kind() == "value_binding_pattern")?;
    if node_text(mutability, source) != "let" {
        return None;
    }
    let name = node
        .child_by_field_name("name")?
        .child_by_field_name("bound_identifier")?;
    Some((
        node_text(name, source).to_owned(),
        node.child_by_field_name("value")?,
    ))
}

/// The literal of `Bundle.main.url(forAuxiliaryExecutable: "name")`.
fn auxiliary(node: Node, source: &[u8]) -> Option<String> {
    let c = call(node)?;
    if dotted(callee(c)?, source)? != ["Bundle", "main", "url"] {
        return None;
    }
    let arguments = args(c, source)?;
    let [(label, value)] = arguments.iter().collect::<Vec<_>>()[..] else {
        return None;
    };
    (label == "forAuxiliaryExecutable")
        .then(|| literal(*value, source))
        .flatten()
        .filter(|name| !name.is_empty())
}

/// Every node under `node`, depth first, within the node budget.
fn walk<'t>(node: Node<'t>, budget: &mut usize, mut each: impl FnMut(Node<'t>)) -> bool {
    let mut stack = vec![node];
    while let Some(n) = stack.pop() {
        if *budget == 0 {
            return false;
        }
        *budget -= 1;
        each(n);
        let mut cursor = n.walk();
        let mut kids: Vec<Node> = n.children(&mut cursor).collect();
        kids.reverse();
        stack.extend(kids);
    }
    true
}

/// Whether an identifier is a binding: a bound identifier (`let`, and every
/// clause of `guard let`, `if let` and `while let`, which follows its
/// `let`/`var`), any name in a pattern (tuples, `case let`, `for`), a closure
/// or function parameter, or a capture-list name.
fn binding(n: Node) -> bool {
    n.kind() == "simple_identifier"
        && (n
            .prev_sibling()
            .is_some_and(|p| p.kind() == "value_binding_pattern")
            || n.parent().is_some_and(|p| {
                p.child_by_field_name("bound_identifier") == Some(n)
                    || matches!(p.kind(), "pattern" | "lambda_parameter" | "parameter")
                    || (p.kind() == "capture_list_item" && children(p).first() == Some(&n))
            }))
}

/// How many times `name` is bound under `node`, or `None` when the budget ran
/// out first (a binding may have been missed).
fn bindings(node: Node, source: &[u8], name: &str, budget: &mut usize) -> Option<usize> {
    let mut found = 0;
    let complete = walk(node, budget, |n| {
        if binding(n) && node_text(n, source) == name {
            found += 1;
        }
    });
    complete.then_some(found)
}

/// Whether `node` may bind `name`: it does, or the walk was cut short.
fn rebinds(node: Node, source: &[u8], name: &str, budget: &mut usize) -> bool {
    bindings(node, source, name, budget) != Some(0)
}

/// An initializer that launches a process from one of its parameters.
struct Launcher {
    /// Labels of all parameters (`None` for `_`), to match the call's labels.
    labels: Vec<Option<String>>,
    /// The launching parameter's label.
    label: String,
    steps: Vec<Step>,
}

/// A literal lookup and how its value is used.
struct Lookup {
    file: Vec<u8>,
    name: String,
    lookup: Step,
    /// `T(label: x, …)` calls: type, all labels, the label `x` is passed
    /// under, and the steps from the lookup to the call's line (an assignment
    /// to a deferred `let` first, SM26).
    calls: Vec<(String, Vec<String>, String, Vec<Step>)>,
    /// Direct local launches: the `executableURL` and `run()` lines.
    direct: Vec<Vec<Step>>,
}

#[derive(Default)]
struct Facts {
    /// Error-free type declarations (class, struct, actor, enum) and
    /// extensions, by name.
    declared: BTreeMap<String, usize>,
    extended: BTreeMap<String, usize>,
    /// Initializers by type name, whether or not they launch.
    inits: BTreeMap<String, Vec<Vec<Option<String>>>>,
    launchers: BTreeMap<String, Vec<Launcher>>,
    lookups: Vec<Lookup>,
    /// Files not read, by reason.
    skipped: BTreeMap<&'static str, usize>,
    /// Nodes walked following lookups.
    work: usize,
}

/// How often each name follows a declaring keyword in the text: as a type,
/// typealias, protocol, function or variable (`declared`), or an `extension`.
/// One linear pass over every Swift file; comments and strings count too,
/// which can only withhold a claim.
#[derive(Default)]
struct TypeIndex {
    declared: BTreeMap<Vec<u8>, usize>,
    extended: BTreeMap<Vec<u8>, usize>,
}

/// Longest type name followed through the text.
const MAX_TYPE_NAME: usize = 256;

impl TypeIndex {
    fn build(sources: &[&[u8]]) -> TypeIndex {
        let word = |b: u8| b.is_ascii_alphanumeric() || b == b'_';
        let mut index = TypeIndex::default();
        for source in sources {
            let mut previous: &[u8] = b"";
            let mut i = 0;
            while i < source.len() {
                if !word(source[i]) {
                    // Whitespace keeps the previous word; anything else ends it.
                    if !source[i].is_ascii_whitespace() {
                        previous = b"";
                    }
                    i += 1;
                    continue;
                }
                let start = i;
                while i < source.len() && word(source[i]) {
                    i += 1;
                }
                let token = &source[start..i];
                if token.len() <= MAX_TYPE_NAME {
                    match previous {
                        b"class" | b"struct" | b"actor" | b"enum" | b"protocol" | b"typealias"
                        | b"func" | b"let" | b"var" => {
                            *index.declared.entry(token.to_vec()).or_default() += 1;
                        }
                        b"extension" => *index.extended.entry(token.to_vec()).or_default() += 1,
                        _ => {}
                    }
                }
                previous = token;
            }
        }
        index
    }

    fn counts(&self, name: &str) -> Option<(usize, usize)> {
        (name.len() <= MAX_TYPE_NAME).then(|| {
            (
                self.declared.get(name.as_bytes()).copied().unwrap_or(0),
                self.extended.get(name.as_bytes()).copied().unwrap_or(0),
            )
        })
    }
}

fn line(source: &[u8], at: Span) -> Span {
    let start = source[..at.0]
        .iter()
        .rposition(|b| *b == b'\n')
        .map_or(0, |i| i + 1);
    let end = source[at.0..]
        .iter()
        .position(|b| *b == b'\n')
        .map_or(source.len(), |i| at.0 + i);
    let start = start
        + source[start..at.0]
            .iter()
            .take_while(|b| b.is_ascii_whitespace())
            .count();
    (start, end.max(start + 1).min(source.len()))
}

fn step(path: &[u8], source: &[u8], node: Node, claim: String) -> Step {
    (path.to_vec(), line(source, span(node)), claim)
}

/// The type a declaration names, and whether it is an extension.
fn type_declaration(node: Node, source: &[u8]) -> Option<(String, bool)> {
    if node.kind() != "class_declaration" {
        return None;
    }
    let kind = node.child_by_field_name("declaration_kind")?;
    let name = node.child_by_field_name("name")?;
    let name = match name.kind() {
        "type_identifier" => node_text(name, source).to_owned(),
        "user_type" => node_text(children(name).into_iter().last()?, source).to_owned(),
        _ => return None,
    };
    Some((name, node_text(kind, source) == "extension"))
}

/// An initializer's parameters: (label, internal name).
fn parameters(init: Node, source: &[u8]) -> Vec<(Option<String>, String)> {
    children(init)
        .into_iter()
        .filter(|n| n.kind() == "parameter")
        .filter_map(|p| {
            let names: Vec<String> = children(p)
                .into_iter()
                .take_while(|n| n.kind() == "simple_identifier")
                .map(|n| node_text(n, source).to_owned())
                .collect();
            match names.as_slice() {
                [one] => Some((Some(one.clone()), one.clone())),
                [label, internal] => {
                    Some(((label != "_").then(|| label.clone()), internal.clone()))
                }
                _ => None,
            }
        })
        .collect()
}

/// The parameter of `init` whose value a `Process()` runs, with the lines.
/// A receiver is `self.p` (the stored property `p`) or `p` (a local
/// `let p = Process()` when the body binds `p` exactly once there, else the
/// property). It must have exactly one `executableURL` assignment, from a
/// parameter the body never rebinds, and a `run()`.
fn launches_from(
    path: &[u8],
    source: &[u8],
    init: Node,
    processes: &BTreeMap<String, Span>,
    budget: &mut usize,
) -> Vec<(String, Vec<Step>)> {
    let params = parameters(init, source);
    let Some(body) = init.child_by_field_name("body") else {
        return Vec::new();
    };
    let mut locals: BTreeMap<String, Node> = BTreeMap::new();
    let mut assigned: Vec<(Vec<String>, Node, Node)> = Vec::new();
    let mut runs: Vec<(Vec<String>, Node)> = Vec::new();
    let ok = walk(body, budget, |n| {
        if let Some((name, value)) = let_binding(n, source) {
            if new_process(value, source) {
                locals.insert(name, n);
            }
        }
        if n.kind() == "assignment" {
            let target = n
                .child_by_field_name("target")
                .and_then(|t| children(t).into_iter().next())
                .and_then(|t| dotted(t, source));
            if let (Some(target), Some(result)) = (target, n.child_by_field_name("result")) {
                if target.last().map(String::as_str) == Some("executableURL") {
                    assigned.push((target[..target.len() - 1].to_vec(), result, n));
                }
            }
        }
        if let Some(c) = call(n).filter(|_| n.kind() == "call_expression") {
            if let Some(path) = callee(c).and_then(|f| dotted(f, source)) {
                if let Some((method, receiver)) = path.split_last() {
                    if matches!(method.as_str(), "run" | "launch")
                        && args(c, source).is_some_and(|a| a.is_empty())
                    {
                        runs.push((receiver.to_vec(), n));
                    }
                }
            }
        }
    });
    if !ok {
        return Vec::new();
    }
    // What a receiver path names: ("local", p) or ("property", p).
    let mut counted: BTreeMap<String, Option<usize>> = BTreeMap::new();
    let mut count = |name: &str, budget: &mut usize| -> Option<usize> {
        *counted
            .entry(name.to_owned())
            .or_insert_with(|| bindings(body, source, name, budget))
    };
    let mut resolve = |receiver: &[String], budget: &mut usize| -> Option<(bool, String)> {
        match receiver {
            [this, p] if this == "self" => processes.contains_key(p).then(|| (false, p.clone())),
            [p] => match count(p, budget)? {
                0 => processes.contains_key(p).then(|| (false, p.clone())),
                1 if locals.contains_key(p) => Some((true, p.clone())),
                _ => None,
            },
            _ => None,
        }
    };
    let mut targets: BTreeMap<(bool, String), Vec<(Node, Node)>> = BTreeMap::new();
    for (receiver, result, at) in &assigned {
        match resolve(receiver, budget) {
            Some(key) => targets.entry(key).or_default().push((*result, *at)),
            // An assignment to a receiver that cannot be told apart withholds all.
            None => return Vec::new(),
        }
    }
    let mut ran: BTreeMap<(bool, String), Node> = BTreeMap::new();
    for (receiver, at) in &runs {
        if let Some(key) = resolve(receiver, budget) {
            ran.entry(key).or_insert(*at);
        }
    }
    let mut out = Vec::new();
    for ((local, receiver), list) in targets {
        // Exactly one assignment: a second one could replace the executable.
        let [(result, at)] = list[..] else {
            continue;
        };
        let Some(run) = ran.get(&(local, receiver.clone())) else {
            continue;
        };
        if result.kind() != "simple_identifier" {
            continue;
        }
        let value = node_text(result, source);
        let Some((Some(label), _)) = params.iter().find(|(_, internal)| internal == value) else {
            continue;
        };
        if count(value, budget) != Some(0) {
            continue;
        }
        let process = if local {
            step(
                path,
                source,
                locals[&receiver],
                format!("{receiver} is a new Process"),
            )
        } else {
            (
                path.to_vec(),
                line(source, processes[&receiver]),
                format!("{receiver} is a new Process"),
            )
        };
        out.push((
            label.clone(),
            vec![
                step(
                    path,
                    source,
                    init,
                    format!("init({label}:) receives the executable"),
                ),
                process,
                step(path, source, at, format!("sets {receiver}.executableURL")),
                step(path, source, *run, format!("runs {receiver}")),
            ],
        ));
    }
    out
}

/// Code that runs a body: a closure or a function. A deferred local is
/// declared in the same one as its assignment.
const BODIES: [&str; 7] = [
    "lambda_literal",
    "function_declaration",
    "init_declaration",
    "deinit_declaration",
    "computed_property",
    "subscript_declaration",
    "source_file",
];

/// The local an assignment gives `bound` to: `e = bound`, or `(…, e, …) =
/// (…, bound, …)` with `bound` once, at `e`'s position.
fn assigned_local(node: Node, source: &[u8], bound: &str) -> Option<String> {
    if node.kind() != "assignment"
        || !children_all(node)
            .iter()
            .any(|n| n.kind() == "=" && node_text(*n, source) == "=")
    {
        return None;
    }
    let target = children(node.child_by_field_name("target")?)
        .into_iter()
        .next()?;
    let result = node.child_by_field_name("result")?;
    let is_bound = |n: Node| n.kind() == "simple_identifier" && node_text(n, source) == bound;
    match (target.kind(), result.kind()) {
        ("simple_identifier", _) if is_bound(result) => Some(node_text(target, source).to_owned()),
        ("tuple_expression", "tuple_expression") => {
            let (left, right) = (tuple_values(target)?, tuple_values(result)?);
            if left.len() != right.len() {
                return None;
            }
            let at: Vec<usize> = (0..right.len()).filter(|i| is_bound(right[*i])).collect();
            let [i] = at[..] else { return None };
            (left[i].kind() == "simple_identifier").then(|| node_text(left[i], source).to_owned())
        }
        _ => None,
    }
}

/// A tuple's elements (its `value` fields, so comments don't shift positions);
/// labelled tuples are not followed.
fn tuple_values(tuple: Node) -> Option<Vec<Node>> {
    if tuple.child_by_field_name("name").is_some() {
        return None;
    }
    let mut cursor = tuple.walk();
    Some(tuple.children_by_field_name("value", &mut cursor).collect())
}

/// Enclosing levels the deferred-`let` climbs may take; deeper nesting is
/// refused (each climb's steps are charged too).
const MAX_LEVELS: usize = 64;

/// Charges one unit of work; false once the budget is spent.
fn spend(budget: &mut usize) -> bool {
    if *budget == 0 {
        return false;
    }
    *budget -= 1;
    true
}

/// Every child, named or not.
fn children_all(node: Node) -> Vec<Node> {
    let mut cursor = node.walk();
    node.children(&mut cursor).collect()
}

/// The nearest declaration of `local` before `from`, in the statement lists
/// enclosing it within its body: the declaration and its statement list, when
/// it is a deferred `let` (no initializer).
fn deferred_declaration<'t>(
    from: Node<'t>,
    local: &str,
    source: &[u8],
    budget: &mut usize,
) -> Option<(Node<'t>, Node<'t>)> {
    let mut child = from;
    let mut levels = 0;
    while let Some(parent) = child.parent() {
        levels += 1;
        if levels > MAX_LEVELS || !spend(budget) || BODIES.contains(&parent.kind()) {
            return None;
        }
        if parent.kind() == "statements" {
            let mut found = Vec::new();
            let mut previous = child.prev_named_sibling();
            while let Some(p) = previous {
                if !spend(budget) {
                    return None;
                }
                let declares = match p.kind() {
                    "property_declaration" => {
                        p.children_by_field_name("name", &mut p.walk()).any(|n| {
                            n.child_by_field_name("bound_identifier")
                                .is_some_and(|b| node_text(b, source) == local)
                        })
                    }
                    // `guard let local = …` binds it for what follows.
                    "guard_statement" => children(p)
                        .iter()
                        .any(|n| binding(*n) && node_text(*n, source) == local),
                    _ => false,
                };
                if declares {
                    found.push(p);
                }
                previous = p.prev_named_sibling();
            }
            match found[..] {
                [] => {}
                [declaration] => {
                    let immutable = children(declaration)
                        .into_iter()
                        .find(|n| n.kind() == "value_binding_pattern")
                        .is_some_and(|n| node_text(n, source) == "let");
                    let deferred = declaration.kind() == "property_declaration"
                        && declaration.child_by_field_name("value").is_none()
                        && !declaration.has_error();
                    return (immutable && deferred).then_some((declaration, parent));
                }
                _ => return None,
            }
        }
        child = parent;
    }
    None
}

/// What runs after `node` on its path, up to and including the statement list
/// `list`: the later statements of each enclosing list. The climb stops (with
/// what it has) where the path leaves: after a level whose later statements
/// hold a `return`, `throw`, `break` or `continue`, and at a `guard`'s `else`,
/// which must exit. None when a body boundary comes first (the assignment is in
/// a closure), past 64 levels, or when the work runs out.
fn after<'t>(node: Node<'t>, list: Node<'t>, budget: &mut usize) -> Option<Vec<Node<'t>>> {
    let mut out = Vec::new();
    let mut child = node;
    let mut levels = 0;
    loop {
        let parent = child.parent()?;
        levels += 1;
        if levels > MAX_LEVELS || !spend(budget) {
            return None;
        }
        if parent.kind() == "statements" {
            let mut exits = false;
            let mut next = child.next_named_sibling();
            while let Some(n) = next {
                if !spend(budget) {
                    return None;
                }
                exits |= n.kind() == "control_transfer_statement";
                out.push(n);
                next = n.next_named_sibling();
            }
            if parent == list || exits {
                return Some(out);
            }
        }
        if parent.kind() == "guard_statement" {
            return Some(out);
        }
        if BODIES.contains(&parent.kind()) {
            return None;
        }
        child = parent;
    }
}

/// SM26: `bound`, looked up at `statement`, assigned once (directly or at one
/// tuple position) into a local declared earlier in the enclosing body with a
/// deferred `let`, then passed under a label to `T(…)` in code that runs after
/// the assignment: loops and closures included, as long as the local is never
/// rebound after its declaration.
fn deferred_calls(
    path: &[u8],
    source: &[u8],
    statement: Node,
    later: &[Node],
    bound: &str,
    budget: &mut usize,
) -> Vec<(String, Vec<String>, String, Vec<Step>)> {
    let mut assignments: Vec<(String, Node)> = Vec::new();
    for sibling in later {
        walk(*sibling, budget, |n| {
            if let Some(local) = assigned_local(n, source, bound) {
                assignments.push((local, n));
            }
        });
    }
    let [(local, assignment)] = &assignments[..] else {
        return Vec::new();
    };
    let (local, assignment) = (local.clone(), *assignment);
    let Some((declaration, list)) = deferred_declaration(statement, &local, source, budget) else {
        return Vec::new();
    };
    // Never rebound after its declaration (a shadowing binding, or a walk cut short).
    let mut rest = Vec::new();
    let mut next = declaration.next_named_sibling();
    while let Some(n) = next {
        rest.push(n);
        next = n.next_named_sibling();
    }
    if rest.iter().any(|n| rebinds(*n, source, &local, budget)) {
        return Vec::new();
    }
    let Some(region) = after(assignment, list, budget) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for n in region {
        walk(n, budget, |n| {
            let Some(c) = call(n).filter(|_| n.kind() == "call_expression") else {
                return;
            };
            let Some(f) = callee(c).filter(|f| f.kind() == "simple_identifier") else {
                return;
            };
            let Some(a) = args(c, source) else { return };
            let passed: Vec<&String> = a
                .iter()
                .filter(|(_, v)| v.kind() == "simple_identifier" && node_text(**v, source) == local)
                .map(|(label, _)| label)
                .collect();
            if let [label] = passed[..] {
                let callee_name = node_text(f, source).to_owned();
                out.push((
                    callee_name.clone(),
                    a.keys().cloned().collect(),
                    label.clone(),
                    vec![
                        step(path, source, assignment, format!("assigns it to {local}")),
                        step(
                            path,
                            source,
                            declaration,
                            format!("{local} is a local declared with let, assigned once"),
                        ),
                        step(
                            path,
                            source,
                            c,
                            format!("passes {local} to {callee_name}({label}:)"),
                        ),
                    ],
                ));
            }
        });
    }
    out
}

/// Reads one Swift file's declarations, launchers and lookups.
fn read(path: &[u8], source: &[u8], deadline: Instant, facts: &mut Facts) {
    let Ok(_) = std::str::from_utf8(source) else {
        *facts.skipped.entry("not UTF-8").or_default() += 1;
        return;
    };
    let mut parser = Parser::new();
    if parser
        .set_language(&tree_sitter_swift::LANGUAGE.into())
        .is_err()
    {
        return;
    }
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
    );
    // A file with a syntax error is still read: only error-free declarations
    // and statement lists are used, and type uniqueness is checked on the text.
    let Some(tree) = tree else {
        *facts.skipped.entry("not parsed in time").or_default() += 1;
        return;
    };
    let mut budget = MAX_NODES;
    let mut types: Vec<Node> = Vec::new();
    let mut found: Vec<Node> = Vec::new();
    let complete = walk(tree.root_node(), &mut budget, |n| {
        if n.kind() == "class_declaration" {
            types.push(n);
        }
        if n.kind() == "call_expression" {
            found.push(n);
        }
    });
    if !complete {
        *facts.skipped.entry("over the node budget").or_default() += 1;
        return;
    }
    for t in types {
        let Some((name, extension)) = type_declaration(t, source) else {
            continue;
        };
        if t.has_error() {
            continue;
        }
        if extension {
            *facts.extended.entry(name.clone()).or_default() += 1;
        } else {
            *facts.declared.entry(name.clone()).or_default() += 1;
        }
        let Some(body) = t.child_by_field_name("body") else {
            continue;
        };
        let members = children(body);
        let processes: BTreeMap<String, Span> = members
            .iter()
            .filter_map(|m| {
                let_binding(*m, source)
                    .filter(|(_, v)| new_process(*v, source))
                    .map(|(n, _)| (n, span(*m)))
            })
            .collect();
        for init in members.iter().filter(|m| m.kind() == "init_declaration") {
            let labels: Vec<Option<String>> = parameters(*init, source)
                .into_iter()
                .map(|(l, _)| l)
                .collect();
            facts
                .inits
                .entry(name.clone())
                .or_default()
                .push(labels.clone());
            for (label, steps) in launches_from(path, source, *init, &processes, &mut budget) {
                facts
                    .launchers
                    .entry(name.clone())
                    .or_default()
                    .push(Launcher {
                        labels: labels.clone(),
                        label,
                        steps,
                    });
            }
        }
    }
    for c in found {
        if facts.lookups.len() >= MAX_LOOKUPS {
            break;
        }
        let Some(name) = auxiliary(c, source) else {
            continue;
        };
        // The binding: `guard let x = <lookup>` or `let x = <lookup>`. In a guard
        // with several bindings, it is the `let x =` right before this call.
        let Some(parent) = c.parent() else { continue };
        let (bound, statement) = match parent.kind() {
            "guard_statement" => {
                let equals = c.prev_sibling().filter(|n| n.kind() == "=");
                let name = equals.and_then(|e| e.prev_sibling()).filter(|n| {
                    parent.child_by_field_name("bound_identifier").is_some() && binding(*n)
                });
                let pattern = name.and_then(|n| n.prev_sibling());
                match (name, pattern) {
                    (Some(b), Some(p))
                        if p.kind() == "value_binding_pattern" && node_text(p, source) == "let" =>
                    {
                        (node_text(b, source).to_owned(), parent)
                    }
                    _ => continue,
                }
            }
            "property_declaration" => match let_binding(parent, source) {
                Some((b, v)) if v == c => (b, parent),
                _ => continue,
            },
            _ => continue,
        };
        // The statements that follow the binding must all be read.
        if statement.parent().is_none_or(|p| p.has_error()) {
            continue;
        }
        let mut lookup = Lookup {
            file: path.to_vec(),
            name: name.clone(),
            lookup: step(
                path,
                source,
                c,
                format!("looks up the auxiliary executable \"{name}\""),
            ),
            calls: Vec::new(),
            direct: Vec::new(),
        };
        let later: Vec<Node> = {
            let mut out = Vec::new();
            let mut next = statement.next_named_sibling();
            while let Some(n) = next {
                out.push(n);
                next = n.next_named_sibling();
            }
            out
        };
        let mut shadowed = false;
        let mut locals: BTreeSet<String> = BTreeSet::new();
        let mut assigned: Vec<(String, Node, bool)> = Vec::new();
        let mut runs: BTreeMap<String, Node> = BTreeMap::new();
        let mut b = MAX_WORK.saturating_sub(facts.work);
        let allowed = b;
        for sibling in &later {
            // An exhausted budget counts as a rebinding: the lookup is not followed.
            if rebinds(*sibling, source, &bound, &mut b) {
                shadowed = true;
                break;
            }
            if let Some((local, value)) = let_binding(*sibling, source) {
                if new_process(value, source) {
                    locals.insert(local);
                }
            }
            walk(*sibling, &mut b, |n| {
                if let Some(c) = call(n).filter(|_| n.kind() == "call_expression") {
                    let Some(f) = callee(c) else { return };
                    if f.kind() == "simple_identifier" {
                        if let Some(a) = args(c, source) {
                            let passed: Vec<&String> = a
                                .iter()
                                .filter(|(_, v)| {
                                    v.kind() == "simple_identifier"
                                        && node_text(**v, source) == bound
                                })
                                .map(|(label, _)| label)
                                .collect();
                            if let [label] = passed[..] {
                                let callee_name = node_text(f, source).to_owned();
                                let claim = format!("passes it to {callee_name}({label}:)");
                                lookup.calls.push((
                                    callee_name,
                                    a.keys().cloned().collect(),
                                    label.clone(),
                                    vec![step(path, source, c, claim)],
                                ));
                            }
                        }
                    } else if let Some([receiver, method]) = dotted(f, source).as_deref() {
                        if matches!(method.as_str(), "run" | "launch") {
                            runs.entry(receiver.clone()).or_insert(n);
                        }
                    }
                }
                if n.kind() == "assignment" {
                    let target = n
                        .child_by_field_name("target")
                        .and_then(|t| children(t).into_iter().next())
                        .and_then(|t| dotted(t, source));
                    if let (Some([receiver, field]), Some(result)) =
                        (target.as_deref(), n.child_by_field_name("result"))
                    {
                        if field == "executableURL" {
                            let ours = result.kind() == "simple_identifier"
                                && node_text(result, source) == bound;
                            assigned.push((receiver.clone(), n, ours));
                        }
                    }
                }
            });
        }
        // SM26: the constant assigned, once, into a deferred `let` declared earlier
        // in the enclosing body, and that local passed on after the assignment.
        if !shadowed {
            for call in deferred_calls(path, source, statement, &later, &bound, &mut b) {
                lookup.calls.push(call);
            }
        }
        facts.work += allowed - b;
        if b == 0 {
            *facts
                .skipped
                .entry("lookups past the work budget")
                .or_default() += 1;
        }
        if shadowed {
            continue;
        }
        for (receiver, at, ours) in &assigned {
            // The receiver is the one local `Process()`, bound once in these
            // statements, and this is its only `executableURL` assignment.
            let only = assigned.iter().filter(|(r, _, _)| r == receiver).count() == 1;
            let mut once = MAX_WORK.saturating_sub(facts.work);
            let before = once;
            let bound_once = later
                .iter()
                .map(|n| bindings(*n, source, receiver, &mut once))
                .try_fold(0, |sum, n| n.map(|n| sum + n))
                == Some(1);
            facts.work += before - once;
            if let (true, true, true, true, Some(run)) = (
                *ours,
                only,
                bound_once,
                locals.contains(receiver),
                runs.get(receiver),
            ) {
                lookup.direct.push(vec![
                    step(path, source, *at, format!("sets {receiver}.executableURL")),
                    step(path, source, *run, format!("runs {receiver}")),
                ]);
            }
        }
        facts.lookups.push(lookup);
    }
}

/// Kept files under the directory `dir`, by range.
fn under<'i>(inventory: &'i Inventory, dir: &[u8]) -> impl Iterator<Item = &'i Vec<u8>> {
    let prefix = [dir, b"/"].concat();
    inventory
        .kept
        .range(prefix.clone()..)
        .map(|(k, _)| k)
        .take_while(move |k| k.starts_with(&prefix))
}

/// A file whose compiling targets cannot be told: a synchronized folder with
/// exceptions or explicit file types, or a SwiftPM manifest with `exclude` or
/// `sources`. It withholds any launch from the file.
const UNCERTAIN: &str = "?";

/// Whether a synchronized folder may not compile every file under it: not a
/// plain root group, or with exceptions, explicit file types or explicit
/// folders. Empty ones count as none: Xcode writes `explicitFileTypes = {};
/// explicitFolders = ();` when it re-saves a project.
fn synchronized_excepted(g: &serde_json::Value) -> bool {
    let present = |v: &serde_json::Value| match v {
        serde_json::Value::Null => false,
        serde_json::Value::Array(a) => !a.is_empty(),
        serde_json::Value::Object(o) => !o.is_empty(),
        _ => true,
    };
    g["isa"] != "PBXFileSystemSynchronizedRootGroup"
        || present(&g["exceptions"])
        || present(&g["explicitFileTypes"])
        || present(&g["explicitFolders"])
}

/// Which target compiles each file: Xcode Sources phases and synchronized
/// folders, and SwiftPM target folders. Each entry carries its proof.
fn compilers(
    inventory: &Inventory,
    known: &[Entity],
    evidence: &BTreeMap<&str, &Evidence>,
) -> Option<Compilers> {
    let mut out: Compilers = BTreeMap::new();
    let ids: BTreeSet<&str> = known.iter().map(|e| e.id.as_str()).collect();
    // Every iteration counts toward the cap. Past it nothing is returned: a
    // partial map could make a file look compiled by one target when it is
    // compiled by two.
    let mut work = 0usize;
    let mut charge = || {
        work += 1;
        work <= MAX_MEMBERSHIP
    };
    let unique = |value: &serde_json::Value| -> Vec<String> {
        let mut seen = BTreeSet::new();
        value
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str())
            .filter(|id| seen.insert(*id))
            .map(str::to_owned)
            .collect()
    };
    for (path, bytes) in &inventory.kept {
        let parts: Vec<&[u8]> = path.rsplit(|c| *c == b'/').take(2).collect();
        if parts.first() != Some(&&b"project.pbxproj"[..])
            || !parts.get(1).is_some_and(|p| p.ends_with(b".xcodeproj"))
        {
            continue;
        }
        let Ok((plist, spans)) = crate::swift_modules::pbxproj(bytes) else {
            continue;
        };
        let container = super::packages::parent_dir(path);
        let root = super::packages::parent_dir(&container);
        let locations = crate::swift_modules::locations(&plist, &root);
        let objects = &plist["objects"];
        let project = &objects[plist["rootObject"].as_str().unwrap_or("")];
        let cite = |id: &str, claim: String| -> Option<Step> {
            spans
                .get(id)
                .map(|s| (path.clone(), line(bytes, *s), claim))
        };
        for target_id in unique(&project["targets"]) {
            if !charge() {
                return None;
            }
            let entity = super::swift::xcode_target(path, &target_id);
            if !ids.contains(entity.as_str()) {
                continue;
            }
            let target = &objects[target_id.as_str()];
            let name = target["name"].as_str().unwrap_or("the target");
            for phase_id in unique(&target["buildPhases"]) {
                if !charge() {
                    return None;
                }
                let phase = &objects[phase_id.as_str()];
                if phase["isa"] != "PBXSourcesBuildPhase" {
                    continue;
                }
                for file_id in unique(&phase["files"]) {
                    if !charge() {
                        return None;
                    }
                    let Some(reference) = objects[file_id.as_str()]["fileRef"].as_str() else {
                        continue;
                    };
                    let Some(Some(file)) = locations.get(reference) else {
                        continue;
                    };
                    let steps = [
                        cite(reference, "the file reference".into()),
                        cite(&file_id, "its build file".into()),
                        cite(&phase_id, format!("compiled by {name}")),
                    ]
                    .into_iter()
                    .flatten()
                    .collect();
                    out.entry(file.clone())
                        .or_default()
                        .push((entity.clone(), steps));
                }
            }
            for group in unique(&target["fileSystemSynchronizedGroups"]) {
                if !charge() {
                    return None;
                }
                let g = &objects[group.as_str()];
                let Some(Some(dir)) = locations.get(group.as_str()) else {
                    continue;
                };
                let excepted = synchronized_excepted(g);
                let steps: Vec<Step> = cite(&group, "a synchronized folder of the target".into())
                    .into_iter()
                    .collect();
                for file in under(inventory, dir) {
                    if !charge() {
                        return None;
                    }
                    let id = if excepted { UNCERTAIN } else { entity.as_str() };
                    out.entry(file.clone())
                        .or_default()
                        .push((id.to_owned(), steps.clone()));
                }
            }
        }
    }
    // Each manifest is scanned once, however many targets it declares.
    let mut manifests: BTreeMap<Vec<u8>, bool> = BTreeMap::new();
    for e in known
        .iter()
        .filter(|e| e.adapter == "swiftpm" && e.kind == EntityKind::Component)
    {
        let proof: Vec<Step> = e
            .proof
            .iter()
            .take(1)
            .filter_map(|p| evidence.get(p.evidence_id.as_str()))
            .filter_map(|ev| {
                let path = super::text::decode_path(&ev.path, false).ok()?;
                Some((
                    path,
                    (ev.start as usize, ev.end as usize),
                    format!("compiled by the SwiftPM target {}", e.name),
                ))
            })
            .collect();
        for owned in &e.owned_paths {
            let Ok(dir) = super::text::decode_path(owned, false) else {
                continue;
            };
            let uncertain = manifest_filters(inventory, &dir, &mut manifests);
            for file in under(inventory, &dir) {
                if !charge() {
                    return None;
                }
                let id = if uncertain { UNCERTAIN } else { e.id.as_str() };
                out.entry(file.clone())
                    .or_default()
                    .push((id.to_owned(), proof.clone()));
            }
        }
    }
    Some(out)
}

/// Whether the SwiftPM manifest nearest above `dir` may narrow a target's
/// files: it names `exclude` or `sources`, or versioned manifests exist beside
/// it. Without a readable manifest, the folder is uncertain too.
fn manifest_filters(
    inventory: &Inventory,
    dir: &[u8],
    cache: &mut BTreeMap<Vec<u8>, bool>,
) -> bool {
    let mut current = dir.to_vec();
    loop {
        let manifest = super::packages::join(&current, b"Package.swift");
        if let Some(known) = cache.get(&manifest) {
            return *known;
        }
        if let Some(text) = inventory.kept.get(&manifest) {
            let words = |w: &[u8]| {
                text.windows(w.len()).enumerate().any(|(i, x)| {
                    x == w
                        && (i == 0 || !text[i - 1].is_ascii_alphanumeric())
                        && text
                            .get(i + w.len())
                            .is_none_or(|b| !b.is_ascii_alphanumeric())
                })
            };
            let prefix = super::packages::join(&current, b"Package@swift-");
            let versioned = inventory
                .kept
                .range(prefix.clone()..)
                .next()
                .is_some_and(|(k, _)| k.starts_with(&prefix));
            let filters = words(b"exclude") || words(b"sources") || versioned;
            cache.insert(manifest, filters);
            return filters;
        }
        if current.is_empty() {
            return true;
        }
        current = super::packages::parent_dir(&current);
    }
}

/// `launches` relations from Swift sources. `structure` is the structure-tier
/// publication (declared executables and targets, with their evidence).
pub fn declarations(
    inventory: &Inventory,
    budget: Budget,
    structure: &Publication,
) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    let known = &structure.entities;
    for e in known {
        b.know(&e.id);
    }
    let swift: Vec<&Vec<u8>> = inventory
        .kept
        .keys()
        .filter(|p| p.ends_with(b".swift") && !crate::swift_index::manifest(p))
        .collect();
    if swift.is_empty() {
        return b.out;
    }
    let deadline = Instant::now() + DEADLINE;
    let mut facts = Facts::default();
    let mut parsed = 0usize;
    for path in &swift {
        let source = &inventory.kept[*path];
        parsed += source.len();
        if parsed > MAX_PARSED || Instant::now() >= deadline {
            *facts.skipped.entry("over the parsing budget").or_default() += 1;
            continue;
        }
        // Every file is read: a type must be declared once in all of them.
        read(path, source, deadline, &mut facts);
    }
    if facts.lookups.is_empty() {
        return b.out;
    }
    let executables: BTreeMap<&str, Vec<&Entity>> = known
        .iter()
        .filter(|e| {
            e.adapter == "cargo"
                && e.id.starts_with("cargo:bin:")
                && e.kind == EntityKind::Application
        })
        .fold(BTreeMap::new(), |mut m, e| {
            m.entry(e.name.as_str()).or_default().push(e);
            m
        });
    let evidence: BTreeMap<&str, &Evidence> = structure
        .evidence
        .iter()
        .map(|e| (e.id.as_str(), e))
        .collect();
    let Some(compilers) = compilers(inventory, known, &evidence) else {
        b.note(
            ADAPTER,
            "analysis_budget",
            "Target membership is too large to read; launches are not claimed.".into(),
            None,
        );
        return b.out;
    };
    // Types are counted in the text of every Swift file; one not kept could
    // hide a second declaration, so then no initializer chain is followed.
    let unkept = inventory
        .entries
        .iter()
        .any(|e| e.path.ends_with(b".swift") && !inventory.kept.contains_key(&e.path));
    let index = (!unkept && facts.lookups.iter().any(|l| !l.calls.is_empty())).then(|| {
        let texts: Vec<&[u8]> = swift
            .iter()
            .map(|p| inventory.kept[*p].as_slice())
            .collect();
        TypeIndex::build(&texts)
    });
    let mut relations: BTreeMap<(String, String), Vec<Step>> = BTreeMap::new();
    for lookup in &facts.lookups {
        let mut chains: Vec<Vec<Step>> = lookup.direct.clone();
        for (type_name, labels, passed, call_steps) in &lookup.calls {
            // Declared once, and every declaration and extension was read.
            let parsed = (
                facts.declared.get(type_name).copied().unwrap_or(0),
                facts.extended.get(type_name).copied().unwrap_or(0),
            );
            if parsed.0 != 1 || index.as_ref().and_then(|i| i.counts(type_name)) != Some(parsed) {
                continue;
            }
            let inits = facts.inits.get(type_name).map(Vec::as_slice).unwrap_or(&[]);
            let matching: Vec<&Vec<Option<String>>> = inits
                .iter()
                .filter(|l| {
                    let named: BTreeSet<&str> = l.iter().flatten().map(String::as_str).collect();
                    l.iter().all(Option::is_some)
                        && named == labels.iter().map(String::as_str).collect()
                })
                .collect();
            if matching.len() != 1 {
                continue;
            }
            for launcher in facts.launchers.get(type_name).into_iter().flatten() {
                if &launcher.label == passed && &launcher.labels == matching[0] {
                    let mut chain = call_steps.clone();
                    chain.extend(launcher.steps.iter().cloned());
                    chains.push(chain);
                }
            }
        }
        if chains.is_empty() {
            b.note(
                ADAPTER,
                "launch_unresolved",
                format!("The auxiliary executable \"{}\" is looked up, but no launch of it is followed in source.", text(&lookup.name)),
                Some(&lookup.file),
            );
            continue;
        }
        let targets = executables
            .get(lookup.name.as_str())
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        let [target] = targets else {
            b.note(
                ADAPTER,
                "launch_target_unresolved",
                format!(
                    "The launched executable \"{}\" is {} declared Cargo binary; the launch is not claimed.",
                    text(&lookup.name),
                    if targets.is_empty() { "no" } else { "more than one" }
                ),
                Some(&lookup.file),
            );
            continue;
        };
        let sources = compilers
            .get(&lookup.file)
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        let distinct: BTreeSet<&str> = sources.iter().map(|(id, _)| id.as_str()).collect();
        let distinct: BTreeSet<&str> = if distinct.contains(UNCERTAIN) {
            BTreeSet::new()
        } else {
            distinct
        };
        let [source] = distinct.into_iter().collect::<Vec<_>>()[..] else {
            b.note(
                ADAPTER,
                "launch_source_unresolved",
                "The file that launches it is compiled by no analyzed target, or by several; the launch is not claimed.".into(),
                Some(&lookup.file),
            );
            continue;
        };
        let mut steps = vec![lookup.lookup.clone()];
        for chain in chains.iter().take(4) {
            steps.extend(chain.iter().cloned());
        }
        if let Some((_, membership)) = sources.iter().find(|(id, _)| id == source) {
            steps.extend(membership.iter().cloned());
        }
        for step in target.proof.iter().take(2) {
            if let Some(e) = evidence.get(step.evidence_id.as_str()) {
                if let Ok(path) = super::text::decode_path(&e.path, false) {
                    steps.push((
                        path,
                        (e.start as usize, e.end as usize),
                        format!("declares the executable {}", target.name),
                    ));
                }
            }
        }
        relations
            .entry((source.to_owned(), target.id.clone()))
            .or_default()
            .extend(steps);
    }
    let mut count = 0;
    for ((source, target), steps) in relations {
        let mut seen = BTreeSet::new();
        let proof: Vec<(Cite, Option<String>)> = steps
            .iter()
            .filter(|(path, at, _)| seen.insert((path.clone(), *at)))
            .map(|(path, at, claim)| ((path.as_slice(), Some(*at)), Some(claim.clone())))
            .collect();
        if b.relation_with(
            ADAPTER,
            Family::Launches,
            &source,
            &target,
            proof,
            Placement::default(),
            Vec::new(),
        ) {
            count += 1;
        }
    }
    for (reason, files) in &facts.skipped {
        b.note(
            ADAPTER,
            "analysis_budget",
            format!("{files} Swift file(s) not read: {reason}."),
            None,
        );
    }
    b.out.counts.insert(ADAPTER, (0, count));
    b.out
}

fn text(s: &str) -> String {
    super::packages::text(s, 128, "executable")
}

#[cfg(test)]
#[path = "launch_tests.rs"]
mod tests;
