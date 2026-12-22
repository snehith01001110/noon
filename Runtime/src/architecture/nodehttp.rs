//! SM14.2: Express and Fastify registration. In npm packages that depend on
//! `express` or `fastify`, module-level apps (`express()`, `Fastify()`), routers
//! (`Router()`, `express.Router()`) and the Fastify plugins they register become
//! `component`s named `<file>:<binding>`. Each mount is a `registers` relation from
//! the registrar to what it mounts, labelled with a literal prefix; a router's
//! own endpoints (`router.get('/tags', …)`) go into its detail, as FastAPI
//! routes do in SM11.
//!
//! A small evaluator follows top-level statements, relative imports (ESM and
//! CommonJS) and Fastify plugin bodies. What it cannot follow is withheld with a
//! note: computed prefixes (registered without a label), routers returned by
//! calls, dynamic imports and static roots. Nothing is executed.
use super::inventory::Inventory;
use super::model::*;
use super::packages::{b64, join, record_id, text, Budget, Builder, Cite, Declarations, Placement};
use super::text::{check_text, encode_path};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use tree_sitter::Node;

pub const EXPRESS: &str = "express";
pub const FASTIFY: &str = "fastify";
pub const VERSION: u64 = 1;
const EXTENSIONS: [&str; 8] = ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"];
const TRIGGERS: [&[u8]; 3] = [b"express", b"fastify", b"Router"];
const HTTP: [&str; 8] = [
    "get", "post", "put", "delete", "patch", "options", "head", "all",
];
/// Bounds: bytes and syntax nodes of one module; modules and evaluation steps for
/// the whole run (all packages share one program); plugin nesting; endpoints per
/// component.
const MAX_SOURCE: usize = 1024 * 1024;
const MAX_NODES: usize = 200_000;
const MAX_MODULES: usize = 4_000;
const MAX_STEPS: usize = 2_000_000;
const MAX_DEPTH: usize = 16;
/// Nesting of one module's expressions, across nested function bodies, and of
/// the evaluator's recursion: both keep the stack shallow.
const MAX_EXPR_DEPTH: usize = 64;
const MAX_EVAL_DEPTH: usize = 512;
/// Nested binding resolutions (import chains), so recursion stays shallow.
const MAX_BINDING_DEPTH: usize = 256;
const MAX_ENDPOINTS: usize = 4_096;

type Span = (usize, usize);

#[derive(Clone, Debug)]
enum Expr {
    Name(String),
    Str(String),
    Member(Box<Expr>, String),
    /// A call: callee, arguments, and the span of its `.method(` line.
    Call(Box<Expr>, Vec<Expr>, Span),
    Object(Vec<(String, Expr)>),
    Function(usize),
    DynamicImport,
    Other,
}

#[derive(Clone, Debug)]
enum Import {
    Default,
    Named(String),
    Namespace,
    /// `require(spec)` (the whole `module.exports`).
    Require,
}

#[derive(Clone, Debug)]
struct Binding {
    expr: Expr,
    /// The first line of the declaration.
    span: Span,
}

#[derive(Debug)]
struct Function {
    name: String,
    params: Vec<String>,
    body: Vec<Statement>,
    span: Span,
}

#[derive(Clone, Debug)]
enum Statement {
    Expr(Expr),
    /// `module.exports = …`, `exports.x = …`.
    Export(String, Expr, Span),
}

#[derive(Default, Debug)]
struct Module {
    imports: BTreeMap<String, (String, Import, Span)>,
    bindings: BTreeMap<String, Binding>,
    functions: Vec<Function>,
    statements: Vec<Statement>,
    /// Export name → local expression (`default` for the default export and for
    /// `module.exports`).
    exports: BTreeMap<String, Binding>,
}

// ---------------------------------------------------------------------------
// Reading: top-level statements, and function bodies one level deep.

struct Reader<'s> {
    source: &'s [u8],
    nodes: usize,
    /// Current expression nesting, counted across function bodies.
    depth: usize,
    functions: Vec<Function>,
}

fn first_line(source: &[u8], node: Node) -> Span {
    let start = node.start_byte();
    let end = node.end_byte().min(source.len());
    let line_end = source[start..end]
        .iter()
        .position(|b| *b == b'\n')
        .map_or(end, |p| start + p);
    (start, line_end)
}

impl<'s> Reader<'s> {
    fn text(&self, node: Node) -> String {
        String::from_utf8_lossy(&self.source[node.byte_range()]).into_owned()
    }

    fn string(&self, node: Node) -> Option<String> {
        match node.kind() {
            "string" => {
                let raw = &self.source[node.byte_range()];
                let inner = &raw[1..raw.len().saturating_sub(1)];
                (!inner.contains(&b'\\')).then(|| String::from_utf8_lossy(inner).into_owned())
            }
            "template_string" if node.named_child_count() == 0 => {
                let raw = &self.source[node.byte_range()];
                Some(String::from_utf8_lossy(&raw[1..raw.len().saturating_sub(1)]).into_owned())
            }
            _ => None,
        }
    }

    /// One expression, with a reader-wide depth bound that also spans nested
    /// function bodies (callbacks inside callbacks).
    fn expr(&mut self, node: Node, depth: usize) -> Expr {
        self.depth += 1;
        let out = if self.depth > MAX_EXPR_DEPTH {
            Expr::Other
        } else {
            self.expr_inner(node, depth)
        };
        self.depth -= 1;
        out
    }

    fn expr_inner(&mut self, node: Node, depth: usize) -> Expr {
        self.nodes += 1;
        if self.nodes > MAX_NODES {
            return Expr::Other;
        }
        match node.kind() {
            "identifier" => Expr::Name(self.text(node)),
            "string" | "template_string" => self.string(node).map_or(Expr::Other, Expr::Str),
            "member_expression" => {
                let (Some(object), Some(property)) = (
                    node.child_by_field_name("object"),
                    node.child_by_field_name("property"),
                ) else {
                    return Expr::Other;
                };
                Expr::Member(Box::new(self.expr(object, depth + 1)), self.text(property))
            }
            "call_expression" => {
                let Some(callee) = node.child_by_field_name("function") else {
                    return Expr::Other;
                };
                if callee.kind() == "import" {
                    return Expr::DynamicImport;
                }
                let args = node
                    .child_by_field_name("arguments")
                    .map(|a| {
                        let mut cursor = a.walk();
                        a.named_children(&mut cursor)
                            .filter(|c| c.kind() != "comment")
                            .collect::<Vec<_>>()
                    })
                    .unwrap_or_default();
                // The line of `.method(` in a chain, else of the call.
                let at = match callee.kind() {
                    "member_expression" => callee
                        .child_by_field_name("property")
                        .map_or(node.start_byte(), |p| p.start_byte()),
                    _ => node.start_byte(),
                };
                let end = node.end_byte().min(self.source.len());
                let line_end = self.source[at..end]
                    .iter()
                    .position(|b| *b == b'\n')
                    .map_or(end, |p| at + p);
                let callee = self.expr(callee, depth + 1);
                let args = args.into_iter().map(|a| self.expr(a, depth + 1)).collect();
                Expr::Call(Box::new(callee), args, (at, line_end))
            }
            "object" => {
                let mut cursor = node.walk();
                let mut out = Vec::new();
                for child in node.named_children(&mut cursor) {
                    match child.kind() {
                        "pair" => {
                            let key = child
                                .child_by_field_name("key")
                                .map(|k| self.string(k).unwrap_or_else(|| self.text(k)));
                            if let (Some(key), Some(value)) =
                                (key, child.child_by_field_name("value"))
                            {
                                let value = self.expr(value, depth + 1);
                                out.push((key, value));
                            }
                        }
                        "shorthand_property_identifier" => {
                            let name = self.text(child);
                            out.push((name.clone(), Expr::Name(name)));
                        }
                        _ => {}
                    }
                }
                Expr::Object(out)
            }
            "arrow_function" | "function_expression" | "function" => self.function(node, None),
            "await_expression"
            | "parenthesized_expression"
            | "as_expression"
            | "satisfies_expression"
            | "non_null_expression" => node
                .named_child(0)
                .map_or(Expr::Other, |c| self.expr(c, depth + 1)),
            _ => Expr::Other,
        }
    }

    /// A function's parameters and its body's top-level statements.
    fn function(&mut self, node: Node, name: Option<String>) -> Expr {
        // A function expression's own name (`function v1(f) {}`) when it has one.
        let name = name.or_else(|| node.child_by_field_name("name").map(|n| self.text(n)));
        let mut params = Vec::new();
        if let Some(list) = node.child_by_field_name("parameters") {
            let mut cursor = list.walk();
            for p in list.named_children(&mut cursor) {
                let id = if p.kind() == "identifier" {
                    Some(p)
                } else {
                    p.child_by_field_name("pattern")
                        .or_else(|| p.child_by_field_name("left"))
                };
                params.push(
                    id.filter(|i| i.kind() == "identifier")
                        .map_or_else(String::new, |i| self.text(i)),
                );
            }
        } else if let Some(p) = node.child_by_field_name("parameter") {
            params.push(self.text(p));
        }
        let mut body = Vec::new();
        if let Some(block) = node
            .child_by_field_name("body")
            .filter(|b| b.kind() == "statement_block")
        {
            let mut cursor = block.walk();
            for statement in block.named_children(&mut cursor) {
                if statement.kind() == "expression_statement" {
                    if let Some(e) = statement.named_child(0) {
                        let e = self.expr(e, 1);
                        body.push(Statement::Expr(e));
                    }
                }
            }
        }
        let span = first_line(self.source, node);
        self.functions.push(Function {
            name: name.unwrap_or_default(),
            params,
            body,
            span,
        });
        Expr::Function(self.functions.len() - 1)
    }

    fn declarators(&mut self, node: Node, module: &mut Module) {
        let span = first_line(self.source, node);
        let mut cursor = node.walk();
        for declarator in node.named_children(&mut cursor) {
            if declarator.kind() != "variable_declarator" {
                continue;
            }
            let (Some(name), Some(value)) = (
                declarator.child_by_field_name("name"),
                declarator.child_by_field_name("value"),
            ) else {
                continue;
            };
            // `var app = module.exports = express()`: the binding is also exported.
            let mut value = value;
            let mut exported: Vec<String> = Vec::new();
            while value.kind() == "assignment_expression" {
                let (Some(left), Some(right)) = (
                    value.child_by_field_name("left"),
                    value.child_by_field_name("right"),
                ) else {
                    break;
                };
                match export_name(&self.text(left)) {
                    Some(n) => exported.push(n),
                    None => break,
                }
                value = right;
            }
            let value_expr = if matches!(
                value.kind(),
                "arrow_function" | "function_expression" | "function"
            ) {
                self.function(value, Some(self.text(name)))
            } else {
                self.expr(value, 0)
            };
            match name.kind() {
                "identifier" => {
                    // `const x = require('m')`
                    if let Some(spec) = require_spec(&value_expr) {
                        module
                            .imports
                            .insert(self.text(name), (spec, Import::Require, span));
                    } else {
                        module.bindings.insert(
                            self.text(name),
                            Binding {
                                expr: value_expr,
                                span,
                            },
                        );
                    }
                    for export in exported {
                        let local = Expr::Name(self.text(name));
                        module.exports.insert(export, Binding { expr: local, span });
                    }
                }
                "object_pattern" => {
                    // `const { a, b: c } = require('m')`
                    let Some(spec) = require_spec(&value_expr) else {
                        continue;
                    };
                    let mut c = name.walk();
                    for p in name.named_children(&mut c) {
                        match p.kind() {
                            "shorthand_property_identifier_pattern" => {
                                let n = self.text(p);
                                module
                                    .imports
                                    .insert(n.clone(), (spec.clone(), Import::Named(n), span));
                            }
                            "pair_pattern" => {
                                if let (Some(k), Some(v)) =
                                    (p.child_by_field_name("key"), p.child_by_field_name("value"))
                                {
                                    if v.kind() == "identifier" {
                                        module.imports.insert(
                                            self.text(v),
                                            (spec.clone(), Import::Named(self.text(k)), span),
                                        );
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                }
                _ => {}
            }
        }
    }

    fn program(&mut self, root: Node) -> Module {
        let mut module = Module::default();
        let mut cursor = root.walk();
        for node in root.named_children(&mut cursor) {
            self.nodes += 1;
            if self.nodes > MAX_NODES {
                break;
            }
            match node.kind() {
                "import_statement" => self.import(node, &mut module),
                "lexical_declaration" | "variable_declaration" => {
                    self.declarators(node, &mut module)
                }
                "function_declaration" | "generator_function_declaration" => {
                    if let Some(name) = node.child_by_field_name("name") {
                        let name = self.text(name);
                        let f = self.function(node, Some(name.clone()));
                        module.bindings.insert(
                            name,
                            Binding {
                                expr: f,
                                span: first_line(self.source, node),
                            },
                        );
                    }
                }
                "expression_statement" => {
                    if let Some(e) = node.named_child(0) {
                        self.statement(e, &mut module);
                    }
                }
                "export_statement" => self.export(node, &mut module),
                _ => {}
            }
        }
        module.functions = std::mem::take(&mut self.functions);
        module
    }

    fn statement(&mut self, e: Node, module: &mut Module) {
        if e.kind() == "assignment_expression" {
            if let (Some(left), Some(right)) = (
                e.child_by_field_name("left"),
                e.child_by_field_name("right"),
            ) {
                let name = export_name(&self.text(left));
                if let Some(name) = name {
                    let span = first_line(self.source, e);
                    let value = if matches!(
                        right.kind(),
                        "arrow_function" | "function_expression" | "function"
                    ) {
                        self.function(right, None)
                    } else {
                        self.expr(right, 0)
                    };
                    module
                        .statements
                        .push(Statement::Export(name.clone(), value.clone(), span));
                    module.exports.insert(name, Binding { expr: value, span });
                    return;
                }
            }
        }
        let e = self.expr(e, 0);
        module.statements.push(Statement::Expr(e));
    }

    fn import(&mut self, node: Node, module: &mut Module) {
        let Some(spec) = node
            .child_by_field_name("source")
            .and_then(|s| self.string(s))
        else {
            return;
        };
        let span = first_line(self.source, node);
        let mut cursor = node.walk();
        for clause in node.named_children(&mut cursor) {
            if clause.kind() != "import_clause" {
                continue;
            }
            let mut c = clause.walk();
            for part in clause.named_children(&mut c) {
                match part.kind() {
                    "identifier" => {
                        module
                            .imports
                            .insert(self.text(part), (spec.clone(), Import::Default, span));
                    }
                    "namespace_import" => {
                        if let Some(id) = part.named_child(0) {
                            module
                                .imports
                                .insert(self.text(id), (spec.clone(), Import::Namespace, span));
                        }
                    }
                    "named_imports" => {
                        let mut s = part.walk();
                        for specifier in part.named_children(&mut s) {
                            if specifier.kind() != "import_specifier" {
                                continue;
                            }
                            let Some(name) = specifier.child_by_field_name("name") else {
                                continue;
                            };
                            let local = specifier.child_by_field_name("alias").unwrap_or(name);
                            module.imports.insert(
                                self.text(local),
                                (spec.clone(), Import::Named(self.text(name)), span),
                            );
                        }
                    }
                    _ => {}
                }
            }
        }
    }

    fn export(&mut self, node: Node, module: &mut Module) {
        let span = first_line(self.source, node);
        let default = {
            let mut cursor = node.walk();
            let found = node.children(&mut cursor).any(|c| c.kind() == "default");
            found
        };
        if let Some(declaration) = node.child_by_field_name("declaration") {
            match declaration.kind() {
                "lexical_declaration" | "variable_declaration" => {
                    self.declarators(declaration, module);
                    let mut cursor = declaration.walk();
                    for d in declaration.named_children(&mut cursor) {
                        if let Some(n) = d
                            .child_by_field_name("name")
                            .filter(|n| n.kind() == "identifier")
                        {
                            let name = self.text(n);
                            module.exports.insert(
                                name.clone(),
                                Binding {
                                    expr: Expr::Name(name),
                                    span,
                                },
                            );
                        }
                    }
                }
                "function_declaration" | "generator_function_declaration" => {
                    let name = declaration
                        .child_by_field_name("name")
                        .map(|n| self.text(n));
                    let f = self.function(declaration, name.clone());
                    if let Some(name) = &name {
                        module.bindings.insert(
                            name.clone(),
                            Binding {
                                expr: f.clone(),
                                span,
                            },
                        );
                    }
                    let key = if default {
                        "default".to_owned()
                    } else {
                        name.unwrap_or_default()
                    };
                    module.exports.insert(key, Binding { expr: f, span });
                }
                _ => {}
            }
            return;
        }
        if let Some(value) = node.child_by_field_name("value") {
            let value = if matches!(
                value.kind(),
                "arrow_function" | "function_expression" | "function"
            ) {
                self.function(value, None)
            } else {
                self.expr(value, 0)
            };
            module
                .exports
                .insert("default".into(), Binding { expr: value, span });
            return;
        }
        // `export { a, b as c }` (local names only; re-exports `from` are not followed).
        if node.child_by_field_name("source").is_some() {
            return;
        }
        let mut cursor = node.walk();
        for clause in node.named_children(&mut cursor) {
            if clause.kind() != "export_clause" {
                continue;
            }
            let mut c = clause.walk();
            for specifier in clause.named_children(&mut c) {
                let Some(name) = specifier.child_by_field_name("name") else {
                    continue;
                };
                let exported = specifier.child_by_field_name("alias").unwrap_or(name);
                let local = self.text(name);
                module.exports.insert(
                    self.text(exported),
                    Binding {
                        expr: Expr::Name(local),
                        span,
                    },
                );
            }
        }
    }
}

/// The export an assignment target names: `module.exports` is `default`.
fn export_name(target: &str) -> Option<String> {
    if target == "module.exports" {
        return Some("default".to_owned());
    }
    target
        .strip_prefix("exports.")
        .or_else(|| target.strip_prefix("module.exports."))
        .map(str::to_owned)
}

fn require_spec(e: &Expr) -> Option<String> {
    match e {
        Expr::Call(callee, args, _) => match (callee.as_ref(), args.as_slice()) {
            (Expr::Name(n), [Expr::Str(spec)]) if n == "require" => Some(spec.clone()),
            _ => None,
        },
        _ => None,
    }
}

fn parse(path: &[u8], source: &[u8]) -> Option<Module> {
    if source.len() > MAX_SOURCE {
        return None;
    }
    let ext = std::str::from_utf8(path.rsplit(|b| *b == b'.').next()?).ok()?;
    let language: tree_sitter::Language = match ext {
        "ts" | "mts" | "cts" => tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
        "tsx" => tree_sitter_typescript::LANGUAGE_TSX.into(),
        _ => tree_sitter_javascript::LANGUAGE.into(),
    };
    let mut parser = tree_sitter::Parser::new();
    parser.set_language(&language).ok()?;
    let tree = atlas_syntax::stall::parse_whole(&mut parser, source)?;
    let mut reader = Reader {
        source,
        nodes: 0,
        depth: 0,
        functions: Vec::new(),
    };
    let module = reader.program(tree.root_node());
    (reader.nodes <= MAX_NODES).then_some(module)
}

// ---------------------------------------------------------------------------
// Evaluation.

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
enum Role {
    ExpressApp,
    Router,
    FastifyApp,
    Plugin,
}

impl Role {
    fn adapter(self) -> &'static str {
        match self {
            Role::ExpressApp | Role::Router => EXPRESS,
            Role::FastifyApp | Role::Plugin => FASTIFY,
        }
    }
    fn label(self) -> &'static str {
        match self {
            Role::ExpressApp => "Express app",
            Role::Router => "Express router",
            Role::FastifyApp => "Fastify instance",
            Role::Plugin => "Fastify plugin",
        }
    }
}

#[derive(Clone, Debug)]
enum Val {
    ExpressFactory,
    ExpressNamespace,
    RouterFactory,
    FastifyFactory,
    PluginWrapper,
    Static,
    Component(usize),
    Route(usize, String),
    Function(Vec<u8>, usize),
    Module(Vec<u8>),
    Str(String),
    Object(Vec<u8>, Vec<(String, Expr)>),
    /// A call of repository code whose result is not followed.
    LocalResult,
    DynamicImport,
    /// `fp(plugin)`: fastify-plugin breaks encapsulation, so a prefix is ignored.
    Wrapped(Box<Val>),
    Unknown,
}

struct Component {
    role: Role,
    module: Vec<u8>,
    binding: String,
    span: Span,
    endpoints: Vec<(&'static str, Option<String>)>,
}

struct Registration {
    registrar: usize,
    registered: usize,
    label: Option<String>,
    proof: Vec<(Vec<u8>, Span)>,
}

struct Problem {
    subject: usize,
    code: &'static str,
    message: String,
    path: Vec<u8>,
}

struct Program<'a> {
    inventory: &'a Inventory,
    modules: BTreeMap<Vec<u8>, Option<Module>>,
    values: BTreeMap<(Vec<u8>, String), Val>,
    active: BTreeSet<(Vec<u8>, String)>,
    components: Vec<Component>,
    keys: BTreeMap<(Vec<u8>, String, Role), usize>,
    plugins_read: BTreeSet<usize>,
    registrations: Vec<Registration>,
    problems: Vec<Problem>,
    steps: usize,
    spent: bool,
    /// Current binding-resolution and plugin nesting.
    depth: usize,
    plugin_depth: usize,
    deep: bool,
    eval_depth: usize,
}

fn dir_of(path: &[u8]) -> &[u8] {
    path.iter()
        .rposition(|b| *b == b'/')
        .map_or(&b""[..], |i| &path[..i])
}

/// `spec` relative to `from`, normalized, or None if it leaves the repository.
fn relative(from: &[u8], spec: &str) -> Option<Vec<u8>> {
    let mut parts: Vec<&[u8]> = dir_of(from)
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
    Some(parts.join(&b'/'))
}

impl<'a> Program<'a> {
    fn tick(&mut self) -> bool {
        self.steps += 1;
        if self.steps > MAX_STEPS {
            self.spent = true;
        }
        !self.spent
    }

    fn module(&mut self, path: &[u8]) -> Option<&Module> {
        if !self.modules.contains_key(path) {
            if self.modules.len() >= MAX_MODULES {
                self.spent = true;
                return None;
            }
            let parsed = self.inventory.kept.get(path).and_then(|s| parse(path, s));
            self.modules.insert(path.to_vec(), parsed);
        }
        self.modules.get(path).and_then(Option::as_ref)
    }

    /// The repository module a relative specifier names, trying extensions and
    /// `index` files like Node and TypeScript resolution.
    fn resolve(&self, from: &[u8], spec: &str) -> Option<Vec<u8>> {
        if !(spec.starts_with("./") || spec.starts_with("../")) {
            return None;
        }
        let base = relative(from, spec)?;
        let mut candidates = vec![base.clone()];
        let stem = base
            .strip_suffix(b".js")
            .or_else(|| base.strip_suffix(b".mjs"))
            .or_else(|| base.strip_suffix(b".cjs"));
        for ext in EXTENSIONS {
            candidates.push([base.as_slice(), b".", ext.as_bytes()].concat());
            if let Some(stem) = stem {
                candidates.push([stem, b".", ext.as_bytes()].concat());
            }
        }
        for ext in EXTENSIONS {
            candidates.push([base.as_slice(), b"/index.", ext.as_bytes()].concat());
        }
        candidates
            .into_iter()
            .find(|c| self.inventory.kept.contains_key(c) && is_source(c))
    }

    fn component(&mut self, role: Role, module: &[u8], binding: &str, span: Span) -> Val {
        let key = (module.to_vec(), binding.to_owned(), role);
        if let Some(i) = self.keys.get(&key) {
            return Val::Component(*i);
        }
        self.components.push(Component {
            role,
            module: module.to_vec(),
            binding: binding.to_owned(),
            span,
            endpoints: Vec::new(),
        });
        let i = self.components.len() - 1;
        self.keys.insert(key, i);
        Val::Component(i)
    }

    fn problem(&mut self, subject: usize, code: &'static str, message: &str, path: &[u8]) {
        if self.problems.len() < 4_096 {
            self.problems.push(Problem {
                subject,
                code,
                message: message.into(),
                path: path.to_vec(),
            });
        }
    }

    /// The value an imported name has.
    fn imported(&mut self, from: &[u8], spec: &str, import: &Import) -> Val {
        match (spec, import) {
            ("express", Import::Default | Import::Require) => return Val::ExpressFactory,
            ("express", Import::Namespace) => return Val::ExpressNamespace,
            ("express", Import::Named(n)) if n == "Router" => return Val::RouterFactory,
            ("fastify", Import::Default | Import::Require) => return Val::FastifyFactory,
            ("fastify", Import::Named(n)) if n == "fastify" || n == "default" => {
                return Val::FastifyFactory
            }
            ("fastify-plugin", Import::Default | Import::Require) => return Val::PluginWrapper,
            _ => {}
        }
        let Some(target) = self.resolve(from, spec) else {
            return Val::Unknown;
        };
        match import {
            Import::Namespace => Val::Module(target),
            Import::Default | Import::Require => self.export(&target, "default"),
            Import::Named(name) => {
                let named = self.export(&target, name);
                if !matches!(named, Val::Unknown) {
                    return named;
                }
                // `module.exports = { name }` read through a named import or a
                // destructured require.
                match self.export(&target, "default") {
                    Val::Object(module, props) => {
                        match props
                            .iter()
                            .find(|(k, _)| k == name)
                            .map(|(_, e)| e.clone())
                        {
                            Some(e) => self.eval(&module, &e, None),
                            None => Val::Unknown,
                        }
                    }
                    _ => Val::Unknown,
                }
            }
        }
    }

    fn export(&mut self, module: &[u8], name: &str) -> Val {
        let Some(binding) = self
            .module(module)
            .and_then(|m| m.exports.get(name))
            .cloned()
        else {
            return Val::Unknown;
        };
        // An anonymous default export is named `default`; a named one by its binding.
        let label = match &binding.expr {
            Expr::Name(local) => local.clone(),
            _ => name.to_owned(),
        };
        self.binding_value(module, &label, Some(binding))
    }

    fn binding_value(&mut self, module: &[u8], name: &str, given: Option<Binding>) -> Val {
        let key = (module.to_vec(), name.to_owned());
        if let Some(v) = self.values.get(&key) {
            return v.clone();
        }
        if !self.tick() || self.depth >= MAX_BINDING_DEPTH || !self.active.insert(key.clone()) {
            // Too deep an import chain stops that resolution only.
            if self.depth >= MAX_BINDING_DEPTH {
                self.deep = true;
            }
            return Val::Unknown;
        }
        self.depth += 1;
        let found = given
            .filter(|b| !matches!(&b.expr, Expr::Name(n) if n == name))
            .or_else(|| {
                self.module(module)
                    .and_then(|m| m.bindings.get(name))
                    .cloned()
            });
        let value = match found {
            Some(binding) => self.eval_named(module, &binding.expr, name, binding.span),
            None => {
                let import = self
                    .module(module)
                    .and_then(|m| m.imports.get(name))
                    .cloned();
                match import {
                    Some((spec, import, _)) => self.imported(module, &spec, &import),
                    None => Val::Unknown,
                }
            }
        };
        self.depth -= 1;
        self.active.remove(&key);
        self.values.insert(key, value.clone());
        value
    }

    fn name(&mut self, module: &[u8], name: &str) -> Val {
        self.binding_value(module, name, None)
    }

    /// Evaluates the value of a binding named `name` (a factory call there
    /// creates the component `<module>:<name>`).
    fn eval_named(&mut self, module: &[u8], e: &Expr, name: &str, span: Span) -> Val {
        self.eval(module, e, Some((name, span)))
    }

    fn eval(&mut self, module: &[u8], e: &Expr, site: Option<(&str, Span)>) -> Val {
        if self.eval_depth >= MAX_EVAL_DEPTH {
            self.deep = true;
            return Val::Unknown;
        }
        self.eval_depth += 1;
        let value = self.eval_inner(module, e, site);
        self.eval_depth -= 1;
        value
    }

    /// A member of an already evaluated value.
    fn member_of(&mut self, receiver: Val, property: &str) -> Val {
        match (receiver, property) {
            (Val::ExpressFactory | Val::ExpressNamespace, "Router") => Val::RouterFactory,
            (Val::ExpressFactory | Val::ExpressNamespace, "static") => Val::Static,
            (Val::Module(target), name) => self.export(&target, name),
            (Val::Object(m, props), name) => {
                match props
                    .iter()
                    .find(|(k, _)| k == name)
                    .map(|(_, e)| e.clone())
                {
                    Some(e) => self.eval(&m, &e, None),
                    None => Val::Unknown,
                }
            }
            _ => Val::Unknown,
        }
    }

    fn eval_inner(&mut self, module: &[u8], e: &Expr, site: Option<(&str, Span)>) -> Val {
        if !self.tick() {
            return Val::Unknown;
        }
        match e {
            Expr::Name(n) => self.name(module, n),
            Expr::Str(s) => Val::Str(s.clone()),
            Expr::Object(props) => Val::Object(module.to_vec(), props.clone()),
            Expr::Function(i) => Val::Function(module.to_vec(), *i),
            Expr::DynamicImport => Val::DynamicImport,
            Expr::Member(object, property) => {
                let receiver = self.eval(module, object, None);
                self.member_of(receiver, property)
            }
            Expr::Call(callee, args, at) => self.call(module, callee, args, *at, site),
            Expr::Other => Val::Unknown,
        }
    }

    fn call(
        &mut self,
        module: &[u8],
        callee: &Expr,
        args: &[Expr],
        at: Span,
        site: Option<(&str, Span)>,
    ) -> Val {
        // An inline `require('./x')`, unless `require` is rebound in the module.
        if let (Expr::Name(n), [Expr::Str(spec)]) = (callee, args) {
            let rebound = self.module(module).is_some_and(|m| {
                m.bindings.contains_key("require") || m.imports.contains_key("require")
            });
            if n == "require" && !rebound {
                return self.imported(module, spec, &Import::Require);
            }
        }
        let (binding, span) = match site {
            Some((name, span)) => (name.to_owned(), span),
            None => (
                format!("line {}", line_of(self.inventory, module, at.0)),
                at,
            ),
        };
        // Method calls on components. A chain's value is its receiver, so the
        // innermost factory call takes this binding's name.
        // The receiver is evaluated once; the callee is its member.
        let callee_value = if let Expr::Member(object, method) = callee {
            let receiver = self.eval(module, object, site);
            match &receiver {
                Val::Component(c) => return self.method(module, *c, method, args, at),
                Val::Route(c, path) => {
                    let (c, path) = (*c, path.clone());
                    if let Some(m) = HTTP.iter().copied().find(|m| m == method) {
                        self.endpoint(c, m, Some(path.clone()));
                    }
                    return Val::Route(c, path);
                }
                Val::ExpressFactory | Val::ExpressNamespace if method == "Router" => {
                    return self.component(Role::Router, module, &binding, span);
                }
                Val::ExpressFactory | Val::ExpressNamespace if method == "static" => {
                    return Val::Static;
                }
                _ => {}
            }
            self.member_of(receiver, method)
        } else {
            self.eval(module, callee, None)
        };
        match callee_value {
            Val::ExpressFactory | Val::ExpressNamespace => {
                self.component(Role::ExpressApp, module, &binding, span)
            }
            Val::RouterFactory => self.component(Role::Router, module, &binding, span),
            Val::FastifyFactory => self.component(Role::FastifyApp, module, &binding, span),
            Val::PluginWrapper => match args.first() {
                Some(a) => Val::Wrapped(Box::new(self.eval(module, a, site))),
                None => Val::Unknown,
            },
            Val::Function(..) => Val::LocalResult,
            Val::Static => Val::Static,
            _ => Val::Unknown,
        }
    }

    fn endpoint(&mut self, c: usize, method: &'static str, path: Option<String>) {
        let endpoints = &mut self.components[c].endpoints;
        if endpoints.len() < MAX_ENDPOINTS {
            endpoints.push((method, path));
        }
    }

    fn method(&mut self, module: &[u8], c: usize, method: &str, args: &[Expr], at: Span) -> Val {
        let role = self.components[c].role;
        if let Some(m) = HTTP.iter().copied().find(|m| *m == method) {
            // A route needs a handler: Express's one-argument `app.get(name)`
            // reads a setting.
            if args.len() < 2 {
                return Val::Unknown;
            }
            let path = match args.first().map(|a| self.eval(module, a, None)) {
                Some(Val::Str(s)) => Some(s),
                _ => None,
            };
            self.endpoint(c, m, path);
            return Val::Component(c);
        }
        match (role, method) {
            (Role::ExpressApp | Role::Router, "route") => {
                match args.first().map(|a| self.eval(module, a, None)) {
                    Some(Val::Str(path)) => Val::Route(c, path),
                    _ => Val::Unknown,
                }
            }
            (Role::ExpressApp | Role::Router, "use") => {
                let values: Vec<Val> = args.iter().map(|a| self.eval(module, a, None)).collect();
                let (prefix, mounted) = match values.first() {
                    Some(Val::Str(s)) => (Some(Ok(s.clone())), &values[1..]),
                    Some(Val::Component(_) | Val::Static | Val::LocalResult) | None => {
                        (None, &values[..])
                    }
                    // A first argument that is neither a path nor a router: a
                    // computed path when more arguments follow.
                    Some(_) if values.len() > 1 => (Some(Err(())), &values[1..]),
                    Some(_) => (None, &values[..]),
                };
                for value in mounted.iter().cloned() {
                    self.mount(module, c, value, prefix.clone(), at);
                }
                Val::Component(c)
            }
            (Role::FastifyApp | Role::Plugin, "register") => {
                let Some(plugin) = args.first() else {
                    return Val::Component(c);
                };
                let value = self.eval(module, plugin, None);
                let prefix = match args.get(1).map(|o| self.eval(module, o, None)) {
                    Some(Val::Object(m, props)) => match props
                        .iter()
                        .find(|(k, _)| k == "prefix")
                        .map(|(_, e)| e.clone())
                    {
                        Some(e) => match self.eval(&m, &e, None) {
                            Val::Str(s) => Some(Ok(s)),
                            _ => Some(Err(())),
                        },
                        None => None,
                    },
                    Some(Val::Unknown) => Some(Err(())),
                    _ => None,
                };
                self.mount(module, c, value, prefix, at);
                Val::Component(c)
            }
            _ => Val::Component(c),
        }
    }

    /// Registers `value` on `registrar` (with an optional literal or computed prefix).
    fn mount(
        &mut self,
        module: &[u8],
        registrar: usize,
        value: Val,
        prefix: Option<Result<String, ()>>,
        at: Span,
    ) {
        let role = self.components[registrar].role;
        // fastify-plugin breaks encapsulation: Fastify ignores a prefix for it.
        let (value, prefix) = match value {
            Val::Wrapped(inner) => (*inner, None),
            other => (other, prefix),
        };
        let registered = match value {
            Val::Component(r) => Some(r),
            Val::Function(m, i) if matches!(role, Role::FastifyApp | Role::Plugin) => {
                Some(self.plugin(&m, i))
            }
            Val::Static => {
                self.problem(registrar, "static_root_unresolved", "A static folder depends on the running process's directory; it is not claimed.", module);
                None
            }
            Val::LocalResult => {
                self.problem(
                    registrar,
                    "registration_unresolved",
                    "A router returned by a call is not followed.",
                    module,
                );
                None
            }
            Val::DynamicImport => {
                self.problem(
                    registrar,
                    "registration_unresolved",
                    "A dynamic import is not followed.",
                    module,
                );
                None
            }
            _ => None,
        };
        let Some(registered) = registered else { return };
        if registered == registrar {
            return;
        }
        let label = match prefix {
            Some(Ok(s)) if check_text(&s, 1, 256, "label").is_ok() => Some(s),
            Some(_) => {
                self.problem(registrar, "route_prefix_unresolved", "A mount prefix is computed (or the first argument is middleware) or cannot be a label; the mount is registered without one.", module);
                None
            }
            None => None,
        };
        self.registrations.push(Registration {
            registrar,
            registered,
            label,
            proof: vec![(module.to_vec(), at)],
        });
    }

    /// The plugin component for function `i` of `module`, reading its body once.
    fn plugin(&mut self, module: &[u8], i: usize) -> usize {
        // A named function by its name; an anonymous one by its line, so two
        // inline plugins never merge.
        let inventory = self.inventory;
        let (name, span) = match self.module(module).and_then(|m| m.functions.get(i)) {
            Some(f) if !f.name.is_empty() => (f.name.clone(), f.span),
            Some(f) => (
                format!("line {}", line_of(inventory, module, f.span.0)),
                f.span,
            ),
            None => ("default".to_owned(), (0, 0)),
        };
        let Val::Component(c) = self.component(Role::Plugin, module, &name, span) else {
            unreachable!()
        };
        if self.plugin_depth >= MAX_DEPTH {
            self.problem(
                c,
                "registration_unresolved",
                "Plugins nested this deeply are not followed.",
                module,
            );
            return c;
        }
        if self.plugins_read.insert(c) && self.plugins_read.len() <= MAX_MODULES {
            self.plugin_depth += 1;
            let body: Option<(String, Vec<Statement>)> = self
                .module(module)
                .and_then(|m| m.functions.get(i))
                .map(|f| {
                    (
                        f.params.first().cloned().unwrap_or_default(),
                        f.body.clone(),
                    )
                });
            if let Some((param, body)) = body.filter(|(p, _)| !p.is_empty()) {
                // The first parameter is this plugin's instance; whatever the name
                // meant before (an outer plugin's instance) comes back afterwards.
                let key = (module.to_vec(), param);
                let previous = self.values.insert(key.clone(), Val::Component(c));
                for statement in body {
                    if let Statement::Expr(e) = statement {
                        self.eval(module, &e, None);
                    }
                }
                match previous {
                    Some(value) => self.values.insert(key, value),
                    None => self.values.remove(&key),
                };
            }
            self.plugin_depth -= 1;
        }
        c
    }
}

fn line_of(inventory: &Inventory, path: &[u8], at: usize) -> usize {
    inventory.kept.get(path).map_or(1, |s| {
        s[..at.min(s.len())].iter().filter(|b| **b == b'\n').count() + 1
    })
}

fn is_source(path: &[u8]) -> bool {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    if name.ends_with(b".d.ts") || name.ends_with(b".d.mts") || name.ends_with(b".d.cts") {
        return false;
    }
    let ext = name.rsplit(|b| *b == b'.').next().unwrap_or(b"");
    EXTENSIONS.iter().any(|e| e.as_bytes() == ext)
}

fn frameworks(inventory: &Inventory, dir: &[u8]) -> (bool, bool) {
    let Some(json) = inventory
        .kept
        .get(&join(dir, b"package.json"))
        .and_then(|s| serde_json::from_slice::<Value>(s).ok())
    else {
        return (false, false);
    };
    let has = |name: &str| {
        ["dependencies", "devDependencies"].iter().any(|s| {
            json.get(s)
                .and_then(|d| d.get(name))
                .is_some_and(Value::is_string)
        })
    };
    (has("express"), has("fastify"))
}

/// The deepest package directory holding `path`, by walking its ancestors.
fn owner<'p>(path: &[u8], dirs: &'p BTreeMap<Vec<u8>, String>) -> Option<&'p String> {
    let mut end = path.len();
    while let Some(slash) = path[..end].iter().rposition(|b| *b == b'/') {
        if let Some(id) = dirs.get(&path[..slash]) {
            return Some(id);
        }
        end = slash;
    }
    dirs.get(&b""[..])
}

/// Builds the Express and Fastify registrations of the repository's npm packages:
/// one program for the whole repository, so a module reached from several
/// packages is read once and its components have one container (the deepest
/// package that holds the module).
pub fn declarations(inventory: &Inventory, budget: Budget, known: &[Entity]) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known {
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
    let mut present: BTreeSet<&'static str> = BTreeSet::new();
    let mut servers: BTreeSet<&String> = BTreeSet::new();
    for (dir, id) in &packages {
        let (express, fastify) = frameworks(inventory, dir);
        if express {
            present.insert(EXPRESS);
        }
        if fastify {
            present.insert(FASTIFY);
        }
        if express || fastify {
            servers.insert(id);
        }
    }
    if servers.is_empty() {
        return b.out;
    }
    // Seeds: the source files of Express and Fastify packages (their deepest
    // package), outside node_modules, that mention the frameworks.
    let seeds: Vec<&[u8]> = inventory
        .kept
        .iter()
        .filter(|(path, _)| is_source(path))
        .filter(|(path, _)| !path.split(|b| *b == b'/').any(|p| p == b"node_modules"))
        .filter(|(path, _)| owner(path, &packages).is_some_and(|id| servers.contains(id)))
        .filter(|(_, source)| {
            TRIGGERS
                .iter()
                .any(|t| source.windows(t.len()).any(|w| w == *t))
        })
        .map(|(path, _)| path.as_slice())
        .collect();
    let mut program = Program {
        inventory,
        modules: BTreeMap::new(),
        values: BTreeMap::new(),
        active: BTreeSet::new(),
        components: Vec::new(),
        keys: BTreeMap::new(),
        plugins_read: BTreeSet::new(),
        registrations: Vec::new(),
        problems: Vec::new(),
        steps: 0,
        spent: false,
        depth: 0,
        plugin_depth: 0,
        deep: false,
        eval_depth: 0,
    };
    // Module-level bindings and statements, in path order (`kept` is sorted).
    for path in seeds {
        let Some(module) = program.module(path) else {
            continue;
        };
        let names: Vec<String> = module.bindings.keys().cloned().collect();
        let statements = module.statements.clone();
        for name in names {
            program.name(path, &name);
        }
        for statement in statements {
            match statement {
                Statement::Expr(e) => {
                    program.eval(path, &e, None);
                }
                Statement::Export(name, e, span) => {
                    let key = (path.to_vec(), name.clone());
                    if !program.values.contains_key(&key) {
                        let v = program.eval(path, &e, Some((name.as_str(), span)));
                        program.values.insert(key, v);
                    }
                }
            }
        }
        // Default exports that are factory chains (`export default Router().use(…)`).
        if let Some(binding) = program
            .module(path)
            .and_then(|m| m.exports.get("default"))
            .cloned()
        {
            if !matches!(binding.expr, Expr::Name(_)) {
                program.export(path, "default");
            }
        }
    }
    if program.spent {
        b.note(
            EXPRESS,
            "analysis_budget",
            "Some Express or Fastify modules are not analyzed: the evaluation budget is spent."
                .into(),
            None,
        );
    }
    if program.deep {
        b.note(
            EXPRESS,
            "analysis_budget",
            "Some imports or expressions are nested too deeply to follow.".into(),
            None,
        );
    }
    records(&mut b, &program, &packages);
    for adapter in present {
        let entities = b
            .out
            .entities
            .iter()
            .filter(|e| e.adapter == adapter)
            .count() as u64;
        let relations = b
            .out
            .relations
            .iter()
            .filter(|r| r.adapter == adapter)
            .count() as u64;
        b.out.counts.insert(adapter, (entities, relations));
    }
    b.out
}

fn records(b: &mut Builder, program: &Program, packages: &BTreeMap<Vec<u8>, String>) {
    // Records.
    let ids: Vec<String> = program
        .components
        .iter()
        .map(|c| {
            record_id(
                c.role.adapter(),
                format!(
                    "{}:{}:{}",
                    c.role.label().replace(' ', "_").to_ascii_lowercase(),
                    b64(&c.module),
                    b64(c.binding.as_bytes())
                ),
            )
        })
        .collect();
    let mut accepted = vec![false; program.components.len()];
    for (i, c) in program.components.iter().enumerate() {
        let name = text(
            &format!("{}:{}", String::from_utf8_lossy(&c.module), c.binding),
            256,
            "component",
        );
        let cite: Cite = (c.module.as_slice(), Some(c.span));
        if !b.entity(
            c.role.adapter(),
            ids[i].clone(),
            EntityKind::Component,
            name,
            vec![encode_path(&c.module)],
            cite,
            None,
            None,
        ) {
            break;
        }
        accepted[i] = true;
        let mut methods: Vec<&str> = Vec::new();
        for (m, _) in &c.endpoints {
            let m = if *m == "all" { "ALL" } else { m };
            if !methods.iter().any(|x| x.eq_ignore_ascii_case(m)) {
                methods.push(m);
            }
        }
        let methods: Vec<String> = methods.iter().map(|m| m.to_ascii_uppercase()).collect();
        let detail = match c.endpoints.len() {
            0 => c.role.label().to_owned(),
            1 => format!("{} · 1 route ({})", c.role.label(), methods.join(", ")),
            n => format!("{} · {n} routes ({})", c.role.label(), methods.join(", ")),
        };
        b.detail(&ids[i], &detail);
        if let Some(container) = owner(&c.module, packages) {
            b.relation(
                c.role.adapter(),
                Family::Contains,
                container,
                &ids[i],
                None,
                Vec::new(),
            );
        }
    }
    for r in &program.registrations {
        if !(accepted[r.registrar] && accepted[r.registered]) {
            continue;
        }
        let adapter = program.components[r.registrar].role.adapter();
        b.relation_with(
            adapter,
            Family::Registers,
            &ids[r.registrar],
            &ids[r.registered],
            r.proof
                .iter()
                .map(|(p, s)| ((p.as_slice(), Some(*s)), None))
                .collect(),
            Placement {
                label: r.label.clone(),
                ..Placement::default()
            },
            Vec::new(),
        );
    }
    for p in &program.problems {
        if accepted[p.subject] {
            let adapter = program.components[p.subject].role.adapter();
            b.note_about(
                adapter,
                p.code,
                p.message.clone(),
                Some(&p.path),
                &ids[p.subject],
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_imports_bindings_and_chains() {
        let m = parse(
            b"a/routes.ts",
            b"import { Router } from 'express';\nimport tags from './tag/tag.controller';\nconst api = Router()\n  .use(tags);\nexport default Router().use('/api', api);\n",
        )
        .unwrap();
        assert!(
            matches!(m.imports.get("Router"), Some((s, Import::Named(n), _)) if s == "express" && n == "Router")
        );
        assert!(m.bindings.contains_key("api"));
        assert!(m.exports.contains_key("default"));
        let cjs = parse(b"s.js", b"const express = require('express');\nconst { admin } = require('./admin');\nmodule.exports = { admin };\n").unwrap();
        assert!(matches!(
            cjs.imports.get("express"),
            Some((_, Import::Require, _))
        ));
        assert!(matches!(cjs.imports.get("admin"), Some((_, Import::Named(n), _)) if n == "admin"));
        assert!(matches!(
            cjs.exports.get("default").map(|b| &b.expr),
            Some(Expr::Object(_))
        ));
    }

    #[test]
    fn deep_import_and_plugin_chains_stay_bounded() {
        use crate::architecture::inventory::{Entry, Kind, Stats};
        let mut files: Vec<(String, String)> = vec![(
            "package.json".into(),
            "{\"dependencies\": {\"express\": \"4\", \"fastify\": \"4\"}}".into(),
        )];
        // 3,000 modules re-exporting a router, and 3,000 plugins each registering the next.
        files.push((
            "m0.js".into(),
            "const { Router } = require('express');\nmodule.exports = Router();\n".into(),
        ));
        for i in 1..3000 {
            files.push((
                format!("m{i}.js"),
                format!("module.exports = require('./m{}');\n", i - 1),
            ));
        }
        files.push(("app.js".into(), "const express = require('express');\nconst app = express();\napp.use(require('./m2999'));\nconst Fastify = require('fastify');\nconst f = Fastify();\nf.register(require('./p0'));\n".into()));
        for i in 0..3000 {
            files.push((format!("p{i}.js"), format!("module.exports = async function p{i}(fastify) {{\n  fastify.register(require('./p{}'));\n}};\n", i + 1)));
        }
        let entries = files
            .iter()
            .map(|(p, t)| Entry {
                path: p.as_bytes().to_vec(),
                kind: Kind::Regular {
                    digest: [7; 32],
                    size: t.len() as u64,
                    executable: false,
                    oversized: false,
                },
            })
            .collect();
        let inv = Inventory {
            entries,
            kept: files
                .iter()
                .map(|(p, t)| (p.as_bytes().to_vec(), t.as_bytes().to_vec()))
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        };
        let package = Entity {
            id: "npm:pkg.".into(),
            kind: EntityKind::Application,
            name: "p".into(),
            adapter: "npm".into(),
            owned_paths: vec![encode_path(b"")],
            proof: Vec::new(),
            evidence_count: 1,
            context_id: None,
            detail: None,
            reference: None,
            technology: None,
            unresolved: None,
            legacy_area_key: None,
            file_count: None,
            source_file_count: None,
        };
        let start = std::time::Instant::now();
        let out = declarations(
            &inv,
            Budget {
                entities: 100_000,
                relations: 100_000,
                bytes: 64 << 20,
            },
            &[package],
        );
        assert!(start.elapsed().as_secs() < 30);
        let plugins = out
            .entities
            .iter()
            .filter(|e| e.adapter == FASTIFY && e.name.starts_with('p'))
            .count();
        assert!(plugins > 1 && plugins <= MAX_DEPTH + 1, "{plugins} plugins");
        let notes: Vec<&str> = out
            .notes
            .values()
            .flatten()
            .map(|n| n.code.as_str())
            .collect();
        assert!(
            notes.contains(&"registration_unresolved") && notes.contains(&"analysis_budget"),
            "{notes:?}"
        );
    }

    use crate::architecture::inventory::{Entry, Kind, Stats};

    /// Publishes `files` with an npm package entity per directory in `packages`.
    fn run(files: &[(&str, String)], packages: &[&str]) -> Declarations {
        let entries = files
            .iter()
            .map(|(p, t)| Entry {
                path: p.as_bytes().to_vec(),
                kind: Kind::Regular {
                    digest: [7; 32],
                    size: t.len() as u64,
                    executable: false,
                    oversized: false,
                },
            })
            .collect();
        let inventory = Inventory {
            entries,
            kept: files
                .iter()
                .map(|(p, t)| (p.as_bytes().to_vec(), t.as_bytes().to_vec()))
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        };
        let known: Vec<Entity> = packages
            .iter()
            .map(|dir| Entity {
                id: format!("npm:pkg.{}", b64(dir.as_bytes())),
                kind: EntityKind::Application,
                name: (*dir).into(),
                adapter: "npm".into(),
                owned_paths: vec![encode_path(dir.as_bytes())],
                proof: Vec::new(),
                evidence_count: 1,
                context_id: None,
                detail: None,
                reference: None,
                technology: None,
                unresolved: None,
                legacy_area_key: None,
                file_count: None,
                source_file_count: None,
            })
            .collect();
        declarations(
            &inventory,
            Budget {
                entities: 100_000,
                relations: 100_000,
                bytes: 64 << 20,
            },
            &known,
        )
    }

    const PKG: &str = "{\"dependencies\": {\"express\": \"4\", \"fastify\": \"4\"}}";

    fn names(out: &Declarations) -> Vec<String> {
        let mut n: Vec<String> = out.entities.iter().map(|e| e.name.clone()).collect();
        n.sort();
        n
    }

    fn registrations(out: &Declarations) -> Vec<(String, String, Option<String>)> {
        let name = |id: &str| {
            out.entities
                .iter()
                .find(|e| e.id == id)
                .map_or(id.to_owned(), |e| e.name.clone())
        };
        let mut r: Vec<_> = out
            .relations
            .iter()
            .filter(|r| r.family == Family::Registers)
            .map(|r| (name(&r.source), name(&r.target), r.label.clone()))
            .collect();
        r.sort();
        r
    }

    #[test]
    fn deeply_nested_callbacks_do_not_overflow() {
        let nested = format!(
            "const express = require('express');\nconst app = express();\n{}{}\n",
            "f(()=>{".repeat(20_000),
            "})".repeat(20_000)
        );
        let out = run(&[("package.json", PKG.into()), ("app.js", nested)], &[""]);
        assert_eq!(names(&out), vec!["app.js:app".to_string()]);
    }

    #[test]
    fn nested_plugins_restore_their_shared_parameter_name() {
        let app = "const Fastify = require('fastify');\nconst fastify = Fastify();\nasync function b(fastify) { fastify.get('/b', h); }\nasync function c(fastify) { fastify.get('/c', h); }\nasync function a(fastify) {\n  fastify.register(b);\n  fastify.register(c, { prefix: '/c' });\n}\nfastify.register(a, { prefix: '/a' });\n";
        let out = run(
            &[("package.json", PKG.into()), ("app.js", app.into())],
            &[""],
        );
        assert_eq!(
            registrations(&out),
            vec![
                ("app.js:a".into(), "app.js:b".into(), None),
                ("app.js:a".into(), "app.js:c".into(), Some("/c".into())),
                (
                    "app.js:fastify".into(),
                    "app.js:a".into(),
                    Some("/a".into())
                ),
            ]
        );
    }

    #[test]
    fn inline_plugins_stay_separate_and_settings_reads_are_not_routes() {
        let app = "const Fastify = require('fastify');\nconst f = Fastify();\nf.register(async (i) => { i.get('/a', h); }, { prefix: '/v1' });\nf.register(async (i) => { i.get('/b', h); i.post('/b', h); }, { prefix: '/v2' });\nconst express = require('express');\nconst app = express();\nconst port = app.get('port');\napp.get('/', h);\n";
        let out = run(
            &[("package.json", PKG.into()), ("app.js", app.into())],
            &[""],
        );
        let detail = |n: &str| {
            out.entities
                .iter()
                .find(|e| e.name == n)
                .and_then(|e| e.detail.clone())
        };
        assert_eq!(
            detail("app.js:line 3").as_deref(),
            Some("Fastify plugin · 1 route (GET)")
        );
        assert_eq!(
            detail("app.js:line 4").as_deref(),
            Some("Fastify plugin · 2 routes (GET, POST)")
        );
        assert_eq!(
            detail("app.js:app").as_deref(),
            Some("Express app · 1 route (GET)")
        );
    }

    #[test]
    fn long_chains_evaluate_linearly() {
        let chain = format!(
            "const program = require('commander');\nprogram{}.parse();\n// express\n",
            ".option('x', 'y')".repeat(60)
        );
        let server = "const express = require('express');\nconst users = require('./routes/users');\nconst app = express();\napp.use('/users', users);\n";
        let users = "const { Router } = require('express');\nconst r = Router();\nr.get('/', h);\nmodule.exports = r;\n";
        let start = std::time::Instant::now();
        let out = run(
            &[
                ("package.json", PKG.into()),
                ("a_cli.js", chain),
                ("b_server.js", server.into()),
                ("routes/users.js", users.into()),
            ],
            &[""],
        );
        assert!(start.elapsed().as_secs() < 5);
        assert_eq!(
            registrations(&out),
            vec![(
                "b_server.js:app".into(),
                "routes/users.js:r".into(),
                Some("/users".into())
            )]
        );
        assert!(out
            .notes
            .values()
            .flatten()
            .all(|n| n.code != "analysis_budget"));
    }

    #[test]
    fn a_module_shared_by_two_packages_has_one_container() {
        let router = "const { Router } = require('express');\nconst router = Router();\nrouter.get('/x', h);\nmodule.exports = router;\n";
        let root = "const express = require('express');\nconst api = require('./packages/api/router');\nconst app = express();\napp.use('/api', api);\n";
        let other = "const express = require('express');\nconst shared = require('../api/router');\nconst app = express();\napp.use(shared);\n";
        let out = run(
            &[
                ("package.json", PKG.into()),
                ("server.js", root.into()),
                ("packages/api/package.json", PKG.into()),
                ("packages/api/router.js", router.into()),
                ("packages/web/package.json", PKG.into()),
                ("packages/web/server.js", other.into()),
            ],
            &["", "packages/api", "packages/web"],
        );
        let router_id = &out
            .entities
            .iter()
            .find(|e| e.name == "packages/api/router.js:router")
            .unwrap()
            .id;
        let containers: Vec<&String> = out
            .relations
            .iter()
            .filter(|r| r.family == Family::Contains && &r.target == router_id)
            .map(|r| &r.source)
            .collect();
        assert_eq!(
            containers,
            vec![&format!("npm:pkg.{}", b64(b"packages/api"))]
        );
        assert_eq!(registrations(&out).len(), 2);
    }

    #[test]
    fn an_assignment_chain_both_binds_and_exports() {
        let app = "var express = require('express');\nvar app = module.exports = express();\napp.get('/', h);\n";
        let main = "const app = require('./app');\nconst { Router } = require('express');\nconst r = Router();\napp.use('/r', r);\n";
        let out = run(
            &[
                ("package.json", PKG.into()),
                ("app.js", app.into()),
                ("main.js", main.into()),
            ],
            &[""],
        );
        assert_eq!(
            registrations(&out),
            vec![("app.js:app".into(), "main.js:r".into(), Some("/r".into()))]
        );
    }

    #[test]
    fn relative_specifiers_resolve_inside_the_repository() {
        assert_eq!(
            relative(b"src/main.ts", "./app/routes/routes"),
            Some(b"src/app/routes/routes".to_vec())
        );
        assert_eq!(relative(b"src/a/b.ts", "../c"), Some(b"src/c".to_vec()));
        assert_eq!(relative(b"x.ts", "../../escape"), None);
    }
}
