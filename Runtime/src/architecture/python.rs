//! SM11: a bounded, deterministic Python binding layer and the FastAPI,
//! pydantic-settings and SQLAlchemy rules over it.
//!
//! Only module top-level statements are read, including those inside top-level
//! `if` blocks (which become conditions) and `try` bodies. A name resolves to its
//! binding before the use site, so reassignment and shadowing break exactly the
//! claims that depend on them; a binding inside a conditional block is unknown.
//! Imports, aliases and submodules resolve within the repository's Python
//! packages; anything else is an external qualified name. Nothing is executed,
//! and no work depends on wall-clock time.

use super::compose::ServiceImage;
use super::inventory::Inventory;
use super::model::*;
use super::packages::{b64, record_id, text, Budget, Builder, Cite, Declarations, Placement};
use std::collections::{BTreeMap, BTreeSet};
use std::rc::Rc;

pub const FASTAPI: &str = "fastapi";
pub const BINDING: &str = "binding";
pub const VERSION: u64 = 1;

/// Files read for bindings, nodes walked per file, expression depth, and
/// evaluation hops per value.
const MAX_MODULES: usize = 2_000;
const MAX_NODES: usize = 200_000;
const MAX_DEPTH: usize = 48;
const MAX_HOPS: usize = 64;
/// A file is read for rules only when it mentions one of these.
const TRIGGERS: [&[u8]; 6] = [
    b"include_router",
    b"APIRouter",
    b"FastAPI",
    b"BaseSettings",
    b"create_engine",
    b".frontend(",
];

// ---------------------------------------------------------------------------
// Syntax: an owned form of the statements the rules read.

#[derive(Clone, Debug, PartialEq)]
enum Expr {
    Name(String),
    Attr(Box<Expr>, String),
    Call(Box<Expr>, Vec<Expr>, Vec<(String, Expr)>),
    Str(String),
    Div(Box<Expr>, Box<Expr>),
    Compare(Box<Expr>, String, Box<Expr>),
    Not(Box<Expr>),
    Other,
}

#[derive(Clone, Debug)]
struct Cond {
    expr: Expr,
    negated: bool,
    at: usize,
    text: String,
}

#[derive(Clone, Debug)]
struct Field {
    name: String,
    default: Option<Expr>,
    at: usize,
}

#[derive(Clone, Debug)]
enum Kind {
    /// `import a.b.c` binds `a` (root) or `import a.b as x` binds `x` to `a.b`.
    Import {
        module: String,
        bound: String,
        root: bool,
    },
    /// `from <dots><module> import name as bound`.
    From {
        level: usize,
        module: String,
        name: String,
        bound: String,
    },
    /// `from m import *`: names after it are unknown.
    Star,
    Assign {
        target: String,
        value: Expr,
    },
    Def {
        name: String,
    },
    Class {
        name: String,
        bases: Vec<Expr>,
        fields: Vec<Field>,
        /// (fields, the validator's line).
        validators: Vec<(Vec<String>, usize)>,
        config: Vec<(String, Expr)>,
    },
    Expr(Expr),
}

#[derive(Clone, Debug)]
struct Stmt {
    at: usize,
    conds: Vec<Cond>,
    kind: Kind,
}

struct Extractor<'s> {
    source: &'s [u8],
    nodes: usize,
    /// Nesting of blocks (`if`, `try`), bounded by [`MAX_DEPTH`].
    depth: usize,
}

impl<'s> Extractor<'s> {
    fn text(&self, node: tree_sitter::Node) -> String {
        String::from_utf8_lossy(&self.source[node.start_byte()..node.end_byte()]).into_owned()
    }

    fn tick(&mut self) -> bool {
        self.nodes += 1;
        self.nodes <= MAX_NODES
    }

    fn expr(&mut self, node: tree_sitter::Node, depth: usize) -> Expr {
        if depth > MAX_DEPTH || !self.tick() {
            return Expr::Other;
        }
        match node.kind() {
            "identifier" => Expr::Name(self.text(node)),
            "attribute" => match (
                node.child_by_field_name("object"),
                node.child_by_field_name("attribute"),
            ) {
                (Some(object), Some(name)) => {
                    Expr::Attr(Box::new(self.expr(object, depth + 1)), self.text(name))
                }
                _ => Expr::Other,
            },
            "call" => {
                let Some(function) = node.child_by_field_name("function") else {
                    return Expr::Other;
                };
                let function = self.expr(function, depth + 1);
                let mut args = Vec::new();
                let mut kwargs = Vec::new();
                if let Some(list) = node.child_by_field_name("arguments") {
                    let mut cursor = list.walk();
                    for child in list.named_children(&mut cursor) {
                        if !self.tick() {
                            return Expr::Other;
                        }
                        if child.kind() == "keyword_argument" {
                            if let (Some(name), Some(value)) = (
                                child.child_by_field_name("name"),
                                child.child_by_field_name("value"),
                            ) {
                                let name = self.text(name);
                                kwargs.push((name, self.expr(value, depth + 1)));
                            }
                        } else if child.kind() != "comment" {
                            args.push(self.expr(child, depth + 1));
                        }
                    }
                }
                Expr::Call(Box::new(function), args, kwargs)
            }
            "string" => self.string(node),
            "concatenated_string" => {
                let mut out = String::new();
                let mut cursor = node.walk();
                for part in node.named_children(&mut cursor) {
                    match self.string(part) {
                        Expr::Str(s) => out.push_str(&s),
                        _ => return Expr::Other,
                    }
                }
                Expr::Str(out)
            }
            "binary_operator" => {
                let operator = node.child_by_field_name("operator").map(|o| self.text(o));
                match (
                    operator.as_deref(),
                    node.child_by_field_name("left"),
                    node.child_by_field_name("right"),
                ) {
                    (Some("/"), Some(left), Some(right)) => Expr::Div(
                        Box::new(self.expr(left, depth + 1)),
                        Box::new(self.expr(right, depth + 1)),
                    ),
                    _ => Expr::Other,
                }
            }
            "comparison_operator" => {
                let mut cursor = node.walk();
                let children: Vec<tree_sitter::Node> = node.children(&mut cursor).collect();
                let operands: Vec<&tree_sitter::Node> =
                    children.iter().filter(|c| c.is_named()).collect();
                let operators: Vec<String> = children
                    .iter()
                    .filter(|c| !c.is_named())
                    .map(|c| self.text(*c))
                    .collect();
                if operands.len() != 2 {
                    return Expr::Other;
                }
                let operator = operators.join(" ");
                Expr::Compare(
                    Box::new(self.expr(*operands[0], depth + 1)),
                    operator,
                    Box::new(self.expr(*operands[1], depth + 1)),
                )
            }
            "not_operator" => match node.child_by_field_name("argument") {
                Some(argument) => Expr::Not(Box::new(self.expr(argument, depth + 1))),
                None => Expr::Other,
            },
            "parenthesized_expression" => {
                let mut cursor = node.walk();
                let inner = node
                    .named_children(&mut cursor)
                    .find(|c| c.kind() != "comment");
                inner.map_or(Expr::Other, |inner| self.expr(inner, depth + 1))
            }
            _ => Expr::Other,
        }
    }

    /// A plain string literal; f-strings and bytes are not literals.
    fn string(&mut self, node: tree_sitter::Node) -> Expr {
        if node.kind() != "string" {
            return Expr::Other;
        }
        let mut out = String::new();
        let mut cursor = node.walk();
        for child in node.children(&mut cursor) {
            match child.kind() {
                "string_start" => {
                    let prefix = self.text(child).to_ascii_lowercase();
                    if prefix.contains('f') || prefix.contains('b') {
                        return Expr::Other;
                    }
                }
                "string_end" => {}
                "string_content" => out.push_str(&self.text(child)),
                "escape_sequence" => match self.text(child).as_str() {
                    "\\\\" => out.push('\\'),
                    "\\\"" => out.push('"'),
                    "\\'" => out.push('\''),
                    "\\n" => out.push('\n'),
                    "\\t" => out.push('\t'),
                    _ => return Expr::Other,
                },
                _ => return Expr::Other,
            }
        }
        Expr::Str(out)
    }

    /// Top-level statements of a block, with the conditions that guard them.
    fn block(&mut self, node: tree_sitter::Node, conds: &[Cond], out: &mut Vec<Stmt>) {
        if self.depth >= MAX_DEPTH {
            return;
        }
        self.depth += 1;
        let mut cursor = node.walk();
        let children: Vec<tree_sitter::Node> = node.named_children(&mut cursor).collect();
        for child in children {
            if !self.tick() {
                break;
            }
            self.statement(child, conds, out);
        }
        self.depth -= 1;
    }

    fn condition(&mut self, node: tree_sitter::Node, negated: bool) -> Cond {
        Cond {
            expr: self.expr(node, 0),
            negated,
            at: node.start_byte(),
            text: {
                // Shown as a condition label (at most 256 bytes).
                let end = node.end_byte().min(node.start_byte() + 256);
                String::from_utf8_lossy(&self.source[node.start_byte()..end]).into_owned()
            },
        }
    }

    fn statement(&mut self, node: tree_sitter::Node, conds: &[Cond], out: &mut Vec<Stmt>) {
        let at = node.start_byte();
        let push = |out: &mut Vec<Stmt>, kind: Kind| {
            out.push(Stmt {
                at,
                conds: conds.to_vec(),
                kind,
            })
        };
        match node.kind() {
            "import_statement" => {
                let mut cursor = node.walk();
                let names: Vec<tree_sitter::Node> =
                    node.children_by_field_name("name", &mut cursor).collect();
                for item in names {
                    match item.kind() {
                        "dotted_name" => {
                            let module = self.text(item);
                            let bound = module.split('.').next().unwrap_or("").to_owned();
                            push(
                                out,
                                Kind::Import {
                                    module,
                                    bound,
                                    root: true,
                                },
                            );
                        }
                        "aliased_import" => {
                            if let (Some(name), Some(alias)) = (
                                item.child_by_field_name("name"),
                                item.child_by_field_name("alias"),
                            ) {
                                let (module, bound) = (self.text(name), self.text(alias));
                                push(
                                    out,
                                    Kind::Import {
                                        module,
                                        bound,
                                        root: false,
                                    },
                                );
                            }
                        }
                        _ => {}
                    }
                }
            }
            "import_from_statement" => {
                let Some(module_node) = node.child_by_field_name("module_name") else {
                    return;
                };
                let (level, module) = if module_node.kind() == "relative_import" {
                    let text = self.text(module_node);
                    let level = text.chars().take_while(|c| *c == '.').count();
                    (level, text[level..].trim().to_owned())
                } else {
                    (0, self.text(module_node))
                };
                let mut cursor = node.walk();
                if node
                    .named_children(&mut cursor)
                    .any(|c| c.kind() == "wildcard_import")
                {
                    push(out, Kind::Star);
                    return;
                }
                let mut cursor = node.walk();
                let names: Vec<tree_sitter::Node> =
                    node.children_by_field_name("name", &mut cursor).collect();
                for item in names {
                    let (name, bound) = match item.kind() {
                        "dotted_name" => {
                            let name = self.text(item);
                            (name.clone(), name)
                        }
                        "aliased_import" => match (
                            item.child_by_field_name("name"),
                            item.child_by_field_name("alias"),
                        ) {
                            (Some(name), Some(alias)) => (self.text(name), self.text(alias)),
                            _ => continue,
                        },
                        _ => continue,
                    };
                    push(
                        out,
                        Kind::From {
                            level,
                            module: module.clone(),
                            name,
                            bound,
                        },
                    );
                }
            }
            "expression_statement" => {
                let mut cursor = node.walk();
                let Some(inner) = node.named_children(&mut cursor).next() else {
                    return;
                };
                match inner.kind() {
                    "assignment" => {
                        let (Some(left), Some(right)) = (
                            inner.child_by_field_name("left"),
                            inner.child_by_field_name("right"),
                        ) else {
                            // A bare annotation (`x: int`) binds nothing at module level.
                            return;
                        };
                        if left.kind() == "identifier" {
                            let target = self.text(left);
                            let value = self.expr(right, 0);
                            push(out, Kind::Assign { target, value });
                        } else {
                            // Tuple or attribute targets: the names they bind are unknown.
                            let mut names = Vec::new();
                            collect_names(left, self.source, &mut names);
                            for target in names {
                                push(
                                    out,
                                    Kind::Assign {
                                        target,
                                        value: Expr::Other,
                                    },
                                );
                            }
                        }
                    }
                    "augmented_assignment" => {
                        if let Some(left) = inner
                            .child_by_field_name("left")
                            .filter(|l| l.kind() == "identifier")
                        {
                            push(
                                out,
                                Kind::Assign {
                                    target: self.text(left),
                                    value: Expr::Other,
                                },
                            );
                        }
                    }
                    "call" => {
                        let call = self.expr(inner, 0);
                        push(out, Kind::Expr(call));
                    }
                    _ => {}
                }
            }
            "if_statement" => {
                let Some(condition) = node.child_by_field_name("condition") else {
                    return;
                };
                let first = self.condition(condition, false);
                let mut previous = vec![first.clone()];
                let mut guarded = conds.to_vec();
                guarded.push(first);
                if let Some(body) = node.child_by_field_name("consequence") {
                    self.block(body, &guarded, out);
                }
                let mut cursor = node.walk();
                let alternatives: Vec<tree_sitter::Node> = node
                    .children_by_field_name("alternative", &mut cursor)
                    .collect();
                for alternative in alternatives {
                    let mut guarded: Vec<Cond> = conds.to_vec();
                    guarded.extend(previous.iter().map(|c| Cond {
                        negated: !c.negated,
                        ..c.clone()
                    }));
                    match alternative.kind() {
                        "elif_clause" => {
                            let Some(condition) = alternative.child_by_field_name("condition")
                            else {
                                continue;
                            };
                            let cond = self.condition(condition, false);
                            guarded.push(cond.clone());
                            previous.push(cond);
                            if let Some(body) = alternative.child_by_field_name("consequence") {
                                self.block(body, &guarded, out);
                            }
                        }
                        "else_clause" => {
                            if let Some(body) = alternative.child_by_field_name("body") {
                                self.block(body, &guarded, out);
                            }
                        }
                        _ => {}
                    }
                }
            }
            "try_statement" => {
                if let Some(body) = node.child_by_field_name("body") {
                    self.block(body, conds, out);
                }
            }
            "function_definition" => {
                if let Some(name) = node.child_by_field_name("name") {
                    push(
                        out,
                        Kind::Def {
                            name: self.text(name),
                        },
                    );
                }
            }
            "class_definition" => self.class(node, conds, out),
            "decorated_definition" => {
                if let Some(definition) = node.child_by_field_name("definition") {
                    self.statement(definition, conds, out);
                }
            }
            _ => {}
        }
    }

    fn class(&mut self, node: tree_sitter::Node, conds: &[Cond], out: &mut Vec<Stmt>) {
        let Some(name) = node.child_by_field_name("name") else {
            return;
        };
        let name = self.text(name);
        let mut bases = Vec::new();
        if let Some(list) = node.child_by_field_name("superclasses") {
            let mut cursor = list.walk();
            let items: Vec<tree_sitter::Node> = list.named_children(&mut cursor).collect();
            for item in items {
                if item.kind() != "keyword_argument" && item.kind() != "comment" {
                    bases.push(self.expr(item, 0));
                }
            }
        }
        let mut fields = Vec::new();
        let mut validators = Vec::new();
        let mut config = Vec::new();
        if let Some(body) = node.child_by_field_name("body") {
            let mut cursor = body.walk();
            let items: Vec<tree_sitter::Node> = body.named_children(&mut cursor).collect();
            for item in items {
                if !self.tick() {
                    break;
                }
                match item.kind() {
                    "expression_statement" => {
                        let mut cursor = item.walk();
                        let Some(inner) = item.named_children(&mut cursor).next() else {
                            continue;
                        };
                        if inner.kind() != "assignment" {
                            continue;
                        }
                        let Some(left) = inner
                            .child_by_field_name("left")
                            .filter(|l| l.kind() == "identifier")
                        else {
                            continue;
                        };
                        let target = self.text(left);
                        let right = inner.child_by_field_name("right");
                        if target == "model_config" {
                            if let Some(Expr::Call(_, _, kwargs)) = right.map(|r| self.expr(r, 0)) {
                                config = kwargs;
                            }
                        } else if inner.child_by_field_name("type").is_some()
                            && !target.starts_with('_')
                        {
                            let default = right.map(|r| self.expr(r, 0));
                            fields.push(Field {
                                name: target,
                                default,
                                at: item.start_byte(),
                            });
                        }
                    }
                    "decorated_definition" => {
                        let mut cursor = item.walk();
                        let decorators: Vec<tree_sitter::Node> = item
                            .named_children(&mut cursor)
                            .filter(|c| c.kind() == "decorator")
                            .collect();
                        for decorator in decorators {
                            let mut cursor = decorator.walk();
                            let Some(call) = decorator.named_children(&mut cursor).next() else {
                                continue;
                            };
                            if let Expr::Call(function, args, _) = self.expr(call, 0) {
                                let callee = match *function {
                                    Expr::Name(n) => n,
                                    Expr::Attr(_, n) => n,
                                    _ => continue,
                                };
                                if callee == "field_validator" || callee == "validator" {
                                    let names = args
                                        .into_iter()
                                        .filter_map(|a| match a {
                                            Expr::Str(s) => Some(s),
                                            _ => None,
                                        })
                                        .collect();
                                    validators.push((names, decorator.start_byte()));
                                }
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
        out.push(Stmt {
            at: node.start_byte(),
            conds: conds.to_vec(),
            kind: Kind::Class {
                name,
                bases,
                fields,
                validators,
                config,
            },
        });
    }
}

fn collect_names(node: tree_sitter::Node, source: &[u8], out: &mut Vec<String>) {
    if node.kind() == "identifier" {
        out.push(String::from_utf8_lossy(&source[node.start_byte()..node.end_byte()]).into_owned());
        return;
    }
    if matches!(
        node.kind(),
        "pattern_list" | "tuple_pattern" | "list_pattern" | "parenthesized_expression"
    ) && out.len() < 64
    {
        let mut cursor = node.walk();
        let children: Vec<tree_sitter::Node> = node.named_children(&mut cursor).collect();
        for child in children {
            collect_names(child, source, out);
        }
    }
}

/// The top-level statements of a module, or None when it does not parse.
fn statements(source: &[u8]) -> Result<Vec<Stmt>, &'static str> {
    if source.len() > 1024 * 1024 {
        return Err("it is larger than 1 MiB");
    }
    let mut parser = tree_sitter::Parser::new();
    parser
        .set_language(&tree_sitter_python::LANGUAGE.into())
        .map_err(|_| "the Python grammar is unavailable")?;
    let tree = parser.parse(source, None).ok_or("it does not parse")?;
    let root = tree.root_node();
    if root.has_error() {
        return Err("it does not parse");
    }
    let mut extractor = Extractor {
        source,
        nodes: 0,
        depth: 0,
    };
    let mut out = Vec::new();
    extractor.block(root, &[], &mut out);
    if extractor.nodes > MAX_NODES {
        return Err("it has more than 200,000 syntax nodes");
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// Program: repository modules and their values.

struct Module {
    path: Vec<u8>,
    name: String,
    /// The package relative imports start from.
    package: String,
    stmts: Vec<Stmt>,
    /// Byte offsets of line starts, for object names that need a line.
    lines: Vec<usize>,
    /// Name → the statements that bind it, in order; and star imports.
    binders: std::collections::HashMap<String, Vec<usize>>,
    stars: Vec<usize>,
}

impl Module {
    fn line(&self, at: usize) -> usize {
        self.lines.partition_point(|start| *start <= at)
    }

    /// The last statement before `site` that binds `name`, unless a star
    /// import comes after it (then the name is unknown: Some(None)).
    fn binder(&self, name: &str, site: usize) -> Option<Option<usize>> {
        let last = self.binders.get(name).and_then(|list| {
            let n = list.partition_point(|i| *i < site);
            n.checked_sub(1).map(|k| list[k])
        });
        let star = {
            let n = self.stars.partition_point(|i| *i < site);
            n.checked_sub(1).map(|k| self.stars[k])
        };
        match (last, star) {
            (Some(l), Some(s)) if s > l => Some(None),
            (None, Some(_)) => Some(None),
            (Some(l), _) => Some(Some(l)),
            (None, None) => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ObjKind {
    App,
    Router,
    Engine,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Prefix {
    None,
    Literal(String),
    Unknown,
}

#[derive(Debug)]
struct Obj {
    kind: ObjKind,
    /// `module:name` (with `@L<line>` for an earlier rebinding of the name).
    name: String,
    path: Vec<u8>,
    at: usize,
    prefix: Prefix,
    /// The settings field an engine's URL comes from.
    setting: Option<(Rc<Settings>, String)>,
}

#[derive(Debug)]
struct Settings {
    module: String,
    name: String,
    path: Vec<u8>,
    at: usize,
    fields: Vec<Field>,
    /// Field → the validators that rewrite it.
    validators: BTreeMap<String, Vec<usize>>,
    /// The environment-name prefix; None when it is not a literal.
    prefix: Option<String>,
    case_sensitive: bool,
}

impl Settings {
    fn field(&self, name: &str) -> Option<&Field> {
        self.fields.iter().rev().find(|f| f.name == name)
    }

    /// The environment variable a field reads, when it is known statically.
    fn env(&self, field: &Field) -> Option<String> {
        if let Some(Expr::Call(_, _, kwargs)) = &field.default {
            if kwargs
                .iter()
                .any(|(k, _)| matches!(k.as_str(), "alias" | "validation_alias" | "env"))
            {
                return None;
            }
        }
        Some(format!("{}{}", self.prefix.as_ref()?, field.name))
    }

    fn id(&self, field: &str) -> String {
        record_id(
            BINDING,
            format!(
                "setting.{}",
                b64(format!("{}:{}.{field}", self.module, self.name).as_bytes())
            ),
        )
    }
}

#[derive(Clone, Debug)]
enum Val {
    Module(String),
    External(String),
    Object(Rc<Obj>),
    SettingsClass(Rc<Settings>),
    Instance(Rc<Settings>),
    Field(Rc<Settings>, String),
    Str(String),
    File(Vec<u8>),
    Path(Vec<u8>),
    Unknown,
}

struct Program<'i> {
    inventory: &'i Inventory,
    /// Dotted module name → file path (None when two roots claim the name).
    files: BTreeMap<String, Option<Vec<u8>>>,
    packages: BTreeSet<String>,
    parsed: BTreeMap<Vec<u8>, Option<Rc<Module>>>,
    objects: BTreeMap<(Vec<u8>, usize), Option<Rc<Obj>>>,
    /// Why a module was not read.
    failures: BTreeMap<Vec<u8>, &'static str>,
    classes: BTreeMap<(Vec<u8>, usize), Option<Rc<Settings>>>,
    budget_spent: bool,
}

fn identifier(s: &str) -> bool {
    let mut chars = s.chars();
    chars
        .next()
        .is_some_and(|c| c.is_ascii_alphabetic() || c == '_')
        && chars.all(|c| c.is_ascii_alphanumeric() || c == '_')
}

fn parent(path: &[u8]) -> Vec<u8> {
    path.iter()
        .rposition(|b| *b == b'/')
        .map(|i| path[..i].to_vec())
        .unwrap_or_default()
}

/// `base / relative` inside the repository, or None when it leaves it.
fn join_path(base: &[u8], relative: &str) -> Option<Vec<u8>> {
    if relative.starts_with('/') || relative.contains('\0') {
        return None;
    }
    let mut parts: Vec<&[u8]> = base
        .split(|b| *b == b'/')
        .filter(|p| !p.is_empty())
        .collect();
    for part in relative.as_bytes().split(|b| *b == b'/') {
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

impl<'i> Program<'i> {
    /// Indexes every Python file under the packages' roots (the package
    /// directory and its `src/`) by dotted module name.
    fn new(inventory: &'i Inventory, roots: &[Vec<u8>]) -> Program<'i> {
        let mut files: BTreeMap<String, Option<Vec<u8>>> = BTreeMap::new();
        let mut packages = BTreeSet::new();
        for path in inventory.kept.keys() {
            if !path.ends_with(b".py") {
                continue;
            }
            for root in roots {
                let relative = if root.is_empty() {
                    Some(path.as_slice())
                } else {
                    path.strip_prefix(root.as_slice())
                        .and_then(|r| r.strip_prefix(b"/"))
                };
                let Some(relative) = relative else { continue };
                let Ok(relative) = std::str::from_utf8(relative) else {
                    continue;
                };
                let mut parts: Vec<&str> = relative.trim_end_matches(".py").split('/').collect();
                if parts.last() == Some(&"__init__") {
                    parts.pop();
                }
                if parts.is_empty() || !parts.iter().all(|p| identifier(p)) {
                    continue;
                }
                for end in 1..parts.len() {
                    packages.insert(parts[..end].join("."));
                }
                if relative.ends_with("__init__.py") {
                    packages.insert(parts.join("."));
                }
                let name = parts.join(".");
                match files.get(&name) {
                    Some(Some(existing)) if existing != path => {
                        files.insert(name, None);
                    }
                    Some(_) => {}
                    None => {
                        files.insert(name, Some(path.clone()));
                    }
                }
            }
        }
        Program {
            inventory,
            files,
            packages,
            parsed: BTreeMap::new(),
            objects: BTreeMap::new(),
            failures: BTreeMap::new(),
            classes: BTreeMap::new(),
            budget_spent: false,
        }
    }

    fn exists(&self, name: &str) -> bool {
        self.packages.contains(name) || matches!(self.files.get(name), Some(Some(_)))
    }

    /// A repository module by dotted name, parsed on first use.
    fn module(&mut self, name: &str) -> Option<Rc<Module>> {
        let path = self.files.get(name)?.clone()?;
        self.load(&path, name)
    }

    fn load(&mut self, path: &[u8], name: &str) -> Option<Rc<Module>> {
        if let Some(known) = self.parsed.get(path) {
            return known.clone();
        }
        if self.parsed.len() >= MAX_MODULES {
            self.budget_spent = true;
            return None;
        }
        let source = self.inventory.kept.get(path)?;
        let parsed = statements(source);
        if let Err(reason) = parsed {
            self.failures.insert(path.to_vec(), reason);
        }
        let module = parsed.ok().map(|stmts| {
            let mut lines = vec![0];
            lines.extend(
                source
                    .iter()
                    .enumerate()
                    .filter(|(_, b)| **b == b'\n')
                    .map(|(i, _)| i + 1),
            );
            let is_init = path.ends_with(b"__init__.py");
            let package = if is_init {
                name.to_owned()
            } else {
                name.rsplit_once('.')
                    .map(|(p, _)| p.to_owned())
                    .unwrap_or_default()
            };
            let mut binders: std::collections::HashMap<String, Vec<usize>> =
                std::collections::HashMap::new();
            let mut stars = Vec::new();
            for (index, stmt) in stmts.iter().enumerate() {
                if matches!(stmt.kind, Kind::Star) {
                    stars.push(index);
                } else if let Some(bound) = bound_name(&stmt.kind) {
                    binders.entry(bound.to_owned()).or_default().push(index);
                }
            }
            Rc::new(Module {
                path: path.to_vec(),
                name: name.to_owned(),
                package,
                stmts,
                lines,
                binders,
                stars,
            })
        });
        self.parsed.insert(path.to_vec(), module.clone());
        module
    }

    /// The absolute name a `from` import names, relative to `module`.
    fn absolute(&self, module: &Module, level: usize, name: &str) -> Option<String> {
        if level == 0 {
            return Some(name.to_owned());
        }
        let mut base: Vec<&str> = module
            .package
            .split('.')
            .filter(|p| !p.is_empty())
            .collect();
        for _ in 1..level {
            base.pop()?;
        }
        if !name.is_empty() {
            base.push(name);
        }
        Some(base.join("."))
    }

    /// A name a module exports: its final top-level binding, else a submodule.
    fn export(&mut self, module_name: &str, name: &str, hops: &mut usize) -> Val {
        if let Some(module) = self.module(module_name) {
            let value = self.lookup(&module, name, module.stmts.len(), hops);
            if !matches!(value, Val::Unknown) || self.binds(&module, name) {
                return value;
            }
        }
        let sub = format!("{module_name}.{name}");
        if self.exists(&sub) {
            Val::Module(sub)
        } else {
            Val::Unknown
        }
    }

    fn binds(&self, module: &Module, name: &str) -> bool {
        module.binders.contains_key(name)
    }

    /// The value `name` holds just before statement `site` of `module`.
    fn lookup(&mut self, module: &Rc<Module>, name: &str, site: usize, hops: &mut usize) -> Val {
        *hops += 1;
        if *hops > MAX_HOPS {
            return Val::Unknown;
        }
        if let Some(found) = module.binder(name, site.min(module.stmts.len())) {
            let Some(index) = found else {
                return Val::Unknown;
            };
            let stmt = &module.stmts[index];
            if !stmt.conds.is_empty() {
                return Val::Unknown;
            }
            return match &stmt.kind {
                Kind::Import {
                    module: imported,
                    root,
                    ..
                } => {
                    let target = if *root {
                        imported.split('.').next().unwrap_or("").to_owned()
                    } else {
                        imported.clone()
                    };
                    if self.exists(&target) {
                        Val::Module(target)
                    } else {
                        Val::External(target)
                    }
                }
                Kind::From {
                    level,
                    module: from,
                    name: imported,
                    ..
                } => {
                    let Some(base) = self.absolute(module, *level, from) else {
                        return Val::Unknown;
                    };
                    if self.exists(&base) {
                        self.export(&base, imported, hops)
                    } else if *level == 0 {
                        Val::External(format!("{base}.{imported}"))
                    } else {
                        Val::Unknown
                    }
                }
                Kind::Assign { .. } => self.assigned(module, index, hops),
                Kind::Class { .. } => self
                    .settings_class(module, index, hops)
                    .map_or(Val::Unknown, Val::SettingsClass),
                _ => Val::Unknown,
            };
        }
        match name {
            "__file__" => Val::File(module.path.clone()),
            "str" => Val::External("builtins.str".into()),
            _ => Val::Unknown,
        }
    }

    fn eval(&mut self, module: &Rc<Module>, expr: &Expr, site: usize, hops: &mut usize) -> Val {
        *hops += 1;
        if *hops > MAX_HOPS {
            return Val::Unknown;
        }
        match expr {
            Expr::Name(name) => self.lookup(module, name, site, hops),
            Expr::Attr(object, attribute) => match self.eval(module, object, site, hops) {
                Val::Module(m) => self.export(&m, attribute, hops),
                Val::External(q) => Val::External(format!("{q}.{attribute}")),
                Val::Instance(c) if c.field(attribute).is_some() => {
                    Val::Field(c, attribute.clone())
                }
                Val::Path(p) if attribute == "parent" => Val::Path(parent(&p)),
                _ => Val::Unknown,
            },
            Expr::Call(function, args, _) => {
                if let Expr::Attr(object, method) = function.as_ref() {
                    if matches!(method.as_str(), "resolve" | "absolute") {
                        if let Val::Path(p) = self.eval(module, object, site, hops) {
                            return Val::Path(p);
                        }
                    }
                }
                match self.eval(module, function, site, hops) {
                    Val::External(q)
                        if matches!(
                            q.as_str(),
                            "pathlib.Path" | "pathlib.PurePath" | "pathlib.PosixPath"
                        ) =>
                    {
                        match args.first().map(|a| self.eval(module, a, site, hops)) {
                            Some(Val::File(p)) => Val::Path(p),
                            _ => Val::Unknown,
                        }
                    }
                    Val::External(q) if q == "builtins.str" => match args.first() {
                        Some(arg) => self.eval(module, arg, site, hops),
                        None => Val::Unknown,
                    },
                    Val::SettingsClass(c) => Val::Instance(c),
                    _ => Val::Unknown,
                }
            }
            Expr::Str(s) => Val::Str(s.clone()),
            Expr::Div(left, right) => match (self.eval(module, left, site, hops), right.as_ref()) {
                (Val::Path(p), Expr::Str(s)) => join_path(&p, s).map_or(Val::Unknown, Val::Path),
                _ => Val::Unknown,
            },
            _ => Val::Unknown,
        }
    }

    /// The value statement `index` (an assignment) gives its target. A
    /// constructor call makes an object named after the target.
    fn assigned(&mut self, module: &Rc<Module>, index: usize, hops: &mut usize) -> Val {
        let key = (module.path.clone(), index);
        if let Some(known) = self.objects.get(&key) {
            return known
                .clone()
                .map_or_else(|| self.plain(module, index, hops), Val::Object);
        }
        let Kind::Assign { target, value } = &module.stmts[index].kind else {
            return Val::Unknown;
        };
        let mut object = None;
        if let Expr::Call(function, args, kwargs) = value {
            let callee = self.eval(module, function, index, hops);
            let kind = match &callee {
                Val::External(q) => match q.as_str() {
                    "fastapi.FastAPI" | "fastapi.applications.FastAPI" => Some(ObjKind::App),
                    "fastapi.APIRouter" | "fastapi.routing.APIRouter" => Some(ObjKind::Router),
                    "sqlalchemy.create_engine"
                    | "sqlmodel.create_engine"
                    | "sqlalchemy.ext.asyncio.create_async_engine" => Some(ObjKind::Engine),
                    _ => None,
                },
                _ => None,
            };
            if let Some(kind) = kind {
                let prefix = match kwargs.iter().find(|(k, _)| k == "prefix") {
                    None => Prefix::None,
                    Some((_, Expr::Str(s))) => Prefix::Literal(s.clone()),
                    Some(_) => Prefix::Unknown,
                };
                let setting = if kind == ObjKind::Engine {
                    let url = args
                        .first()
                        .or_else(|| kwargs.iter().find(|(k, _)| k == "url").map(|(_, v)| v));
                    match url.map(|u| self.eval(module, u, index, hops)) {
                        Some(Val::Field(c, f)) => Some((c, f)),
                        _ => None,
                    }
                } else {
                    None
                };
                // An earlier rebinding of the same name keeps its own identity.
                let later = module
                    .binders
                    .get(target)
                    .and_then(|list| list.last())
                    .is_some_and(|last| *last > index);
                let name = if later {
                    format!(
                        "{}:{target}@L{}",
                        module.name,
                        module.line(module.stmts[index].at)
                    )
                } else {
                    format!("{}:{target}", module.name)
                };
                object = Some(Rc::new(Obj {
                    kind,
                    name,
                    path: module.path.clone(),
                    at: module.stmts[index].at,
                    prefix,
                    setting,
                }));
            }
        }
        self.objects.insert(key, object.clone());
        match object {
            Some(object) => Val::Object(object),
            None => self.plain(module, index, hops),
        }
    }

    /// An assignment's value when it constructs nothing (aliases, paths, settings).
    fn plain(&mut self, module: &Rc<Module>, index: usize, hops: &mut usize) -> Val {
        let Kind::Assign { value, .. } = &module.stmts[index].kind else {
            return Val::Unknown;
        };
        let value = value.clone();
        self.eval(module, &value, index, hops)
    }

    /// The settings class statement `index` declares, if it derives from
    /// `BaseSettings` (directly or through another settings class).
    fn settings_class(
        &mut self,
        module: &Rc<Module>,
        index: usize,
        hops: &mut usize,
    ) -> Option<Rc<Settings>> {
        let key = (module.path.clone(), index);
        if let Some(known) = self.classes.get(&key) {
            return known.clone();
        }
        self.classes.insert(key.clone(), None); // guards recursive bases
        let Kind::Class {
            name,
            bases,
            fields,
            validators,
            config,
        } = &module.stmts[index].kind
        else {
            return None;
        };
        let mut inherited: Option<Rc<Settings>> = None;
        let mut settings = false;
        for base in bases {
            match self.eval(module, base, index, hops) {
                Val::External(q)
                    if matches!(
                        q.as_str(),
                        "pydantic_settings.BaseSettings" | "pydantic.BaseSettings"
                    ) =>
                {
                    settings = true
                }
                Val::SettingsClass(c) => {
                    settings = true;
                    inherited = Some(c);
                }
                _ => {}
            }
        }
        if !settings {
            return None;
        }
        let mut all_fields: Vec<Field> = inherited
            .as_ref()
            .map(|c| c.fields.clone())
            .unwrap_or_default();
        all_fields.extend(fields.iter().cloned());
        let mut rewritten: BTreeMap<String, Vec<usize>> = inherited
            .as_ref()
            .map(|c| c.validators.clone())
            .unwrap_or_default();
        for (names, at) in validators {
            for field in names {
                rewritten.entry(field.clone()).or_default().push(*at);
            }
        }
        let prefix = match config.iter().find(|(k, _)| k == "env_prefix") {
            Some((_, Expr::Str(s))) => Some(s.clone()),
            Some(_) => None,
            None => inherited
                .as_ref()
                .map_or(Some(String::new()), |c| c.prefix.clone()),
        };
        let case_sensitive = match config.iter().find(|(k, _)| k == "case_sensitive") {
            Some((_, Expr::Name(n))) => n == "True",
            _ => inherited.as_ref().is_some_and(|c| c.case_sensitive),
        };
        let class = Rc::new(Settings {
            module: module.name.clone(),
            name: name.clone(),
            path: module.path.clone(),
            at: module.stmts[index].at,
            fields: all_fields,
            validators: rewritten,
            prefix,
            case_sensitive,
        });
        self.classes.insert(key, Some(class.clone()));
        Some(class)
    }
}

fn bound_name(kind: &Kind) -> Option<&str> {
    match kind {
        Kind::Import { bound, .. } | Kind::From { bound, .. } => Some(bound),
        Kind::Assign { target, .. } => Some(target),
        Kind::Def { name } | Kind::Class { name, .. } => Some(name),
        _ => None,
    }
}

// ---------------------------------------------------------------------------
// Rules: FastAPI registration and serving, settings and their bindings.

/// A proof step that owns its path: (cite, claim).
type Step = ((Vec<u8>, Option<(usize, usize)>), Option<String>);

/// Where a router prefix comes from.
enum Source {
    None,
    Literal(String),
    Field(Rc<Settings>, String),
    Unknown,
}

struct Include {
    module: Rc<Module>,
    stmt: usize,
    receiver: Val,
    router: Val,
    prefix: Source,
}

struct Serve {
    module: Rc<Module>,
    stmt: usize,
    app: Val,
    url: Option<String>,
    directory: Val,
    /// The statement that binds the directory name, when it is a name.
    directory_site: Option<usize>,
}

/// Line spans of cited files, through cached newline indexes.
struct Cites<'i> {
    inventory: &'i Inventory,
    newlines: BTreeMap<Vec<u8>, Vec<usize>>,
}

impl Cites<'_> {
    fn span(&mut self, path: &[u8], at: usize) -> Option<(usize, usize)> {
        let source = self.inventory.kept.get(path)?;
        let newlines = self.newlines.entry(path.to_vec()).or_insert_with(|| {
            source
                .iter()
                .enumerate()
                .filter(|(_, b)| **b == b'\n')
                .map(|(i, _)| i)
                .collect()
        });
        let at = at.min(source.len());
        let index = newlines.partition_point(|p| *p < at);
        let start = if index == 0 {
            0
        } else {
            newlines[index - 1] + 1
        };
        let mut end = newlines.get(index).copied().unwrap_or(source.len());
        if end > start && source[end - 1] == b'\r' {
            end -= 1;
        }
        (start < end).then_some((start, end))
    }

    fn cite(&mut self, path: &[u8], at: usize) -> (Vec<u8>, Option<(usize, usize)>) {
        (path.to_vec(), self.span(path, at))
    }
}

fn object_id(object: &Obj) -> String {
    match object.kind {
        ObjKind::App | ObjKind::Router => record_id(FASTAPI, b64(object.name.as_bytes())),
        ObjKind::Engine => record_id(BINDING, format!("engine.{}", b64(object.name.as_bytes()))),
    }
}

fn adapter_of(object: &Obj) -> &'static str {
    match object.kind {
        ObjKind::App | ObjKind::Router => FASTAPI,
        ObjKind::Engine => BINDING,
    }
}

/// Variable names a tracked `.env` declares (`NAME=` or `export NAME=`); values
/// are never read.
fn env_file_names(source: &[u8]) -> BTreeSet<String> {
    String::from_utf8_lossy(source)
        .lines()
        .filter_map(|line| {
            let line = line.trim_start();
            let line = line.strip_prefix("export ").unwrap_or(line);
            let (name, _) = line.split_once('=')?;
            let name = name.trim();
            identifier(name).then(|| name.to_owned())
        })
        .take(4096)
        .collect()
}

/// Builds the FastAPI and settings declarations of the repository's Python
/// packages. `known` holds the structure and Compose entities; `images` the
/// analyzed Compose images.
pub fn declarations(
    inventory: &Inventory,
    budget: Budget,
    known: &[Entity],
    images: &[ServiceImage],
) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known {
        b.know(&entity.id);
    }
    // Python packages own their modules; their directories (and `src/`) are roots.
    let mut owners: Vec<(Vec<u8>, String)> = known
        .iter()
        .filter(|e| {
            e.adapter == "python" && matches!(e.kind, EntityKind::Application | EntityKind::Library)
        })
        .filter_map(|e| {
            let dir = super::text::decode_path(e.owned_paths.first()?, true).ok()?;
            Some((dir, e.id.clone()))
        })
        .collect();
    owners.sort_by(|a, b| b.0.len().cmp(&a.0.len()).then_with(|| a.1.cmp(&b.1)));
    let mut roots: Vec<Vec<u8>> = Vec::new();
    for (dir, _) in &owners {
        roots.push(dir.clone());
        roots.push(super::packages::join(dir, b"src"));
    }
    if owners.is_empty() {
        return b.out;
    }
    let owner_of = |path: &[u8]| -> Option<String> {
        owners
            .iter()
            .find(|(dir, _)| dir.is_empty() || path.starts_with(&[dir.as_slice(), b"/"].concat()))
            .map(|(_, id)| id.clone())
    };
    let mut program = Program::new(inventory, &roots);
    // Seeds: modules that mention a rule's names.
    let seeds: Vec<(String, Vec<u8>)> = program
        .files
        .iter()
        .filter_map(|(name, path)| Some((name.clone(), path.clone()?)))
        .filter(|(_, path)| {
            inventory.kept.get(path).is_some_and(|source| {
                TRIGGERS
                    .iter()
                    .any(|t| source.windows(t.len()).any(|w| w == *t))
            })
        })
        .collect();
    let mut objects: BTreeMap<String, Rc<Obj>> = BTreeMap::new();
    let mut classes: Vec<Rc<Settings>> = Vec::new();
    let mut includes: Vec<Include> = Vec::new();
    let mut serves: Vec<Serve> = Vec::new();
    for (name, path) in &seeds {
        let Some(module) = program.load(path, name) else {
            b.note(
                FASTAPI,
                "unsupported_construct",
                format!(
                    "{} is not read: {}.",
                    String::from_utf8_lossy(path),
                    program
                        .failures
                        .get(path)
                        .copied()
                        .unwrap_or("the module budget is spent")
                ),
                Some(path),
            );
            continue;
        };
        for index in 0..module.stmts.len() {
            let mut hops = 0;
            match &module.stmts[index].kind {
                Kind::Assign { .. } if module.stmts[index].conds.is_empty() => {
                    if let Val::Object(object) = program.assigned(&module, index, &mut hops) {
                        objects.entry(object.name.clone()).or_insert(object);
                    }
                }
                Kind::Class { .. } if module.stmts[index].conds.is_empty() => {
                    if let Some(class) = program.settings_class(&module, index, &mut hops) {
                        classes.push(class);
                    }
                }
                Kind::Expr(Expr::Call(function, args, kwargs)) => {
                    let Expr::Attr(receiver, method) = function.as_ref() else {
                        continue;
                    };
                    let keyword = |key: &str| kwargs.iter().find(|(k, _)| k == key).map(|(_, v)| v);
                    match method.as_str() {
                        "include_router" => {
                            let Some(router) = args.first().or_else(|| keyword("router")) else {
                                continue;
                            };
                            let receiver = program.eval(&module, receiver, index, &mut hops);
                            let router = program.eval(&module, router, index, &mut hops);
                            let prefix = match keyword("prefix") {
                                None => Source::None,
                                Some(Expr::Str(s)) => Source::Literal(s.clone()),
                                Some(expr) => match program.eval(&module, expr, index, &mut hops) {
                                    Val::Field(c, f) => Source::Field(c, f),
                                    Val::Str(s) => Source::Literal(s),
                                    _ => Source::Unknown,
                                },
                            };
                            includes.push(Include {
                                module: module.clone(),
                                stmt: index,
                                receiver,
                                router,
                                prefix,
                            });
                        }
                        "frontend" | "mount" => {
                            let url = match args.first().or_else(|| keyword("path")) {
                                Some(Expr::Str(s)) => Some(s.clone()),
                                _ => None,
                            };
                            let directory_expr = if method == "frontend" {
                                keyword("directory").or_else(|| args.get(1)).cloned()
                            } else {
                                // app.mount(path, StaticFiles(directory=...))
                                match args.get(1).or_else(|| keyword("app")) {
                                    Some(Expr::Call(callee, inner_args, inner_kwargs)) => {
                                        let static_files =
                                            program.eval(&module, callee, index, &mut hops);
                                        let is_static = matches!(&static_files, Val::External(q) if q.ends_with("staticfiles.StaticFiles"));
                                        if !is_static {
                                            continue;
                                        }
                                        inner_kwargs
                                            .iter()
                                            .find(|(k, _)| k == "directory")
                                            .map(|(_, v)| v.clone())
                                            .or_else(|| inner_args.first().cloned())
                                    }
                                    _ => continue,
                                }
                            };
                            let Some(directory_expr) = directory_expr else {
                                continue;
                            };
                            let directory_site = match &directory_expr {
                                Expr::Name(n) => module.binder(n, index).flatten(),
                                _ => None,
                            };
                            let app = program.eval(&module, receiver, index, &mut hops);
                            let directory =
                                program.eval(&module, &directory_expr, index, &mut hops);
                            serves.push(Serve {
                                module: module.clone(),
                                stmt: index,
                                app,
                                url,
                                directory,
                                directory_site,
                            });
                        }
                        _ => {}
                    }
                }
                _ => {}
            }
        }
    }
    // Objects reached only through imports are entities too.
    for include in &includes {
        for value in [&include.receiver, &include.router] {
            if let Val::Object(object) = value {
                objects
                    .entry(object.name.clone())
                    .or_insert_with(|| object.clone());
            }
        }
    }
    let mut cites = Cites {
        inventory,
        newlines: BTreeMap::new(),
    };
    // Entities: objects, then settings fields, each under its package.
    for object in objects.values() {
        let id = object_id(object);
        let adapter = adapter_of(object);
        let (path, span) = cites.cite(&object.path, object.at);
        if b.entity(
            adapter,
            id.clone(),
            EntityKind::Component,
            text(&object.name, 256, "object"),
            Vec::new(),
            (&path, span),
            None,
            None,
        ) {
            let detail = match object.kind {
                ObjKind::App => "FastAPI application",
                ObjKind::Router => "FastAPI router",
                ObjKind::Engine => "Database engine",
            };
            b.detail(&id, detail);
            if let Some(owner) = owner_of(&object.path) {
                b.relation(
                    adapter,
                    Family::Contains,
                    &owner,
                    &id,
                    Some((&path, span)),
                    Vec::new(),
                );
            }
        }
    }
    let mut seen_classes = BTreeSet::new();
    classes.retain(|c| seen_classes.insert((c.path.clone(), c.at)));
    for class in &classes {
        let (class_path, class_span) = cites.cite(&class.path, class.at);
        let mut names = BTreeSet::new();
        for field in class.fields.iter().rev() {
            if !names.insert(field.name.clone()) {
                continue; // overridden by a subclass field
            }
            let id = class.id(&field.name);
            let (path, span) = cites.cite(&class.path, field.at);
            if !b.entity(
                BINDING,
                id.clone(),
                EntityKind::Setting,
                text(&field.name, 256, "setting"),
                Vec::new(),
                (&path, span),
                None,
                None,
            ) {
                continue;
            }
            b.add_proof(
                &id,
                (&class_path, class_span),
                Some(format!("field of settings class {}", class.name)),
            );
            b.detail(&id, &format!("Settings field of {}", class.name));
            if let Some(owner) = owner_of(&class.path) {
                b.relation(
                    BINDING,
                    Family::Contains,
                    &owner,
                    &id,
                    Some((&path, span)),
                    Vec::new(),
                );
            }
            if class.validators.contains_key(&field.name) {
                b.note_about(
                    BINDING,
                    "unanalyzed_transformation",
                    format!("A validator rewrites {} before it is used; nothing is claimed through the rewritten value.", field.name),
                    Some(&class.path),
                    &id,
                );
            }
        }
    }
    // Which environment names a deployment or a tracked `.env` provides,
    // indexed once: per image (lowercase name → declared names) and per `.env`
    // directory.
    let image_names: Vec<std::collections::HashMap<String, Vec<String>>> = images
        .iter()
        .map(|image| {
            let mut names: std::collections::HashMap<String, Vec<String>> =
                std::collections::HashMap::new();
            for declared in image.environment.keys() {
                names
                    .entry(declared.to_ascii_lowercase())
                    .or_default()
                    .push(declared.clone());
            }
            names
        })
        .collect();
    let mut env_dirs: std::collections::HashMap<
        Vec<u8>,
        std::collections::HashMap<String, Vec<String>>,
    > = std::collections::HashMap::new();
    for (path, source) in &inventory.kept {
        if path.rsplit(|c| *c == b'/').next() == Some(b".env") {
            let names = env_dirs.entry(parent(path)).or_default();
            for name in env_file_names(source) {
                names
                    .entry(name.to_ascii_lowercase())
                    .or_default()
                    .push(name);
            }
        }
    }
    let declared_in = |names: &std::collections::HashMap<String, Vec<String>>,
                       class: &Settings,
                       env: &str|
     -> Vec<String> {
        names
            .get(&env.to_ascii_lowercase())
            .map(|list| {
                list.iter()
                    .filter(|d| !class.case_sensitive || d.as_str() == env)
                    .cloned()
                    .collect()
            })
            .unwrap_or_default()
    };
    // The images that carry each settings module.
    let mut carriers: BTreeMap<Vec<u8>, Vec<usize>> = BTreeMap::new();
    for class in &classes {
        carriers.entry(class.path.clone()).or_insert_with(|| {
            images
                .iter()
                .enumerate()
                .filter(|(_, image)| image.image_path(&class.path).is_some())
                .map(|(k, _)| k)
                .collect()
        });
    }
    let provided = |class: &Settings, env: &str| -> bool {
        let carried = carriers.get(&class.path).map(Vec::as_slice).unwrap_or(&[]);
        if carried
            .iter()
            .any(|k| !declared_in(&image_names[*k], class, env).is_empty())
        {
            return true;
        }
        // A tracked `.env` in the module's directory or any ancestor.
        let mut dir = parent(&class.path);
        loop {
            if env_dirs
                .get(&dir)
                .is_some_and(|names| !declared_in(names, class, env).is_empty())
            {
                return true;
            }
            if dir.is_empty() {
                return false;
            }
            dir = parent(&dir);
        }
    };
    // registers
    for include in &includes {
        let (path, span) = cites.cite(&include.module.path, include.module.stmts[include.stmt].at);
        let line = include.module.line(include.module.stmts[include.stmt].at);
        let file = String::from_utf8_lossy(&include.module.path).into_owned();
        let (Val::Object(receiver), Val::Object(router)) = (&include.receiver, &include.router)
        else {
            b.note(
                FASTAPI,
                "unresolved_reference",
                format!("include_router at line {line} of {file}: the application or router is not resolved statically."),
                Some(&include.module.path),
            );
            continue;
        };
        if router.kind != ObjKind::Router || receiver.kind == ObjKind::Engine {
            continue;
        }
        let mut proof: Vec<Step> = vec![((path, span), Some("include_router".into()))];
        let included = match &include.prefix {
            Source::None => Prefix::None,
            Source::Literal(s) => Prefix::Literal(s.clone()),
            Source::Unknown => Prefix::Unknown,
            Source::Field(class, field) => {
                match class.field(field) {
                    Some(f) => match (&f.default, class.env(f)) {
                        (Some(Expr::Str(default)), Some(env)) if !provided(class, &env) => {
                            proof.push((cites.cite(&class.path, f.at), Some(format!("{field} defaults to {default}; no deployment or .env sets {env}"))));
                            Prefix::Literal(default.clone())
                        }
                        _ => Prefix::Unknown,
                    },
                    None => Prefix::Unknown,
                }
            }
        };
        let label = match (&included, &router.prefix) {
            (Prefix::Unknown, _) | (_, Prefix::Unknown) => {
                b.note_about(
                    FASTAPI,
                    "unresolved_destination",
                    format!("The prefix of the router included at line {line} of {file} is not a literal."),
                    Some(&include.module.path),
                    &object_id(router),
                );
                None
            }
            (a, r) => {
                let mut label = String::new();
                for part in [a, r] {
                    if let Prefix::Literal(s) = part {
                        label.push_str(s);
                    }
                }
                Some(label)
                    .filter(|l| !l.is_empty())
                    .map(|l| text(&l, 256, "/"))
            }
        };
        let Some(conditions) = conditions(
            &mut program,
            &include.module,
            include.stmt,
            &mut cites,
            &mut proof,
        ) else {
            b.note(
                FASTAPI,
                "unsupported_construct",
                format!("The conditions around include_router at line {line} of {file} contradict each other."),
                Some(&include.module.path),
            );
            continue;
        };
        let proof_refs: Vec<(Cite, Option<String>)> = proof
            .iter()
            .map(|((p, s), c)| ((p.as_slice(), *s), c.clone()))
            .collect();
        b.relation_with(
            FASTAPI,
            Family::Registers,
            &object_id(receiver),
            &object_id(router),
            proof_refs,
            Placement {
                context: None,
                label,
                protocol: None,
            },
            conditions,
        );
    }
    // serves: a served directory filled by a stage of an image that holds the app.
    for serve in &serves {
        let (Val::Object(app), Val::Path(directory)) = (&serve.app, &serve.directory) else {
            continue;
        };
        if app.kind != ObjKind::App {
            continue;
        }
        let (call_path, call_span) =
            cites.cite(&serve.module.path, serve.module.stmts[serve.stmt].at);
        for image in images {
            if image.image_path(&app.path).is_none() {
                continue;
            }
            let Some((image_path, copy_cite)) = image.image_path(directory) else {
                continue;
            };
            let filled = image.packaged.iter().find(|(destination, _, _)| {
                image_path == *destination
                    || image_path.starts_with(&format!("{}/", destination.trim_end_matches('/')))
            });
            let Some((destination, stage, stage_cite)) = filled else {
                continue;
            };
            let mut proof: Vec<Step> = vec![(
                (call_path.clone(), call_span),
                Some(format!("serves {}", String::from_utf8_lossy(directory))),
            )];
            if let Some(site) = serve.directory_site {
                proof.push((
                    cites.cite(&serve.module.path, serve.module.stmts[site].at),
                    Some(format!(
                        "the directory is {}",
                        String::from_utf8_lossy(directory)
                    )),
                ));
            }
            proof.push((
                copy_cite.clone(),
                Some(format!(
                    "{} is {image_path} in the image",
                    String::from_utf8_lossy(directory)
                )),
            ));
            proof.push((
                stage_cite.clone(),
                Some(format!("a stage fills {destination}")),
            ));
            let proof_refs: Vec<(Cite, Option<String>)> = proof
                .iter()
                .map(|((p, s), c)| ((p.as_slice(), *s), c.clone()))
                .collect();
            b.relation_with(
                FASTAPI,
                Family::Serves,
                &object_id(app),
                stage,
                proof_refs,
                Placement {
                    context: Some(image.context_id.clone()),
                    label: serve.url.as_ref().map(|u| text(u, 256, "/")),
                    protocol: None,
                },
                Vec::new(),
            );
        }
    }
    // binds: settings fields to the deployments that provide them, engines to fields.
    for class in &classes {
        let carried = carriers.get(&class.path).cloned().unwrap_or_default();
        if carried.is_empty() {
            continue;
        }
        for field in &class.fields {
            let Some(env) = class.env(field) else {
                continue;
            };
            let id = class.id(&field.name);
            for &k in &carried {
                let image = &images[k];
                for declared in declared_in(&image_names[k], class, &env) {
                    let Some((winning, replaced)) = image.environment.get(&declared) else {
                        continue;
                    };
                    let mut proof = vec![
                        (
                            cites.cite(&class.path, field.at),
                            Some(format!("settings field {}", field.name)),
                        ),
                        (
                            winning.clone(),
                            Some(format!("{declared} is set for service {}", image.service)),
                        ),
                    ];
                    if let Some(replaced) = replaced {
                        proof.push((
                            replaced.clone(),
                            Some("replaced in the merged context".into()),
                        ));
                    }
                    let proof_refs: Vec<(Cite, Option<String>)> = proof
                        .iter()
                        .map(|((p, s), c)| ((p.as_slice(), *s), c.clone()))
                        .collect();
                    b.relation_with(
                        BINDING,
                        Family::Binds,
                        &id,
                        &image.service_id,
                        proof_refs,
                        Placement {
                            context: Some(image.context_id.clone()),
                            label: Some(text(&declared, 256, "variable")),
                            protocol: None,
                        },
                        Vec::new(),
                    );
                }
            }
        }
    }
    for object in objects.values() {
        let Some((class, field)) = &object.setting else {
            continue;
        };
        let Some(f) = class.field(field) else {
            continue;
        };
        let label = class.env(f).unwrap_or_else(|| field.clone());
        let proof = [
            (
                cites.cite(&object.path, object.at),
                Some(format!("the engine reads {field}")),
            ),
            (
                cites.cite(&class.path, f.at),
                Some(format!("settings field {field}")),
            ),
        ];
        let proof_refs: Vec<(Cite, Option<String>)> = proof
            .iter()
            .map(|((p, s), c)| ((p.as_slice(), *s), c.clone()))
            .collect();
        b.relation_with(
            BINDING,
            Family::Binds,
            &object_id(object),
            &class.id(field),
            proof_refs,
            Placement {
                context: None,
                label: Some(text(&label, 256, "setting")),
                protocol: None,
            },
            Vec::new(),
        );
    }
    if program.budget_spent {
        b.note(
            FASTAPI,
            "analysis_budget",
            format!(
                "More than {MAX_MODULES} Python modules would be read; the rest are not analyzed."
            ),
            None,
        );
    }
    for adapter in [FASTAPI, BINDING] {
        let declared = b
            .out
            .entities
            .iter()
            .filter(|e| e.adapter == adapter)
            .count() as u64;
        let related = b
            .out
            .relations
            .iter()
            .filter(|r| r.adapter == adapter)
            .count() as u64;
        if declared + related > 0 || b.out.notes.contains_key(adapter) {
            b.out.counts.insert(adapter, (declared, related));
        }
    }
    b.out
}

/// The conditions guarding statement `index`: `settings.F == "v"` (or `!=`) is
/// `environment_equals` on F's variable; anything else is shown as text. None
/// when they contradict each other.
fn conditions(
    program: &mut Program,
    module: &Rc<Module>,
    index: usize,
    cites: &mut Cites,
    proof: &mut Vec<Step>,
) -> Option<Vec<Condition>> {
    let mut out: Vec<Condition> = Vec::new();
    for cond in &module.stmts[index].conds {
        proof.push((cites.cite(&module.path, cond.at), Some("condition".into())));
        let mut hops = 0;
        let compared = match &cond.expr {
            Expr::Compare(left, operator, right) if operator == "==" || operator == "!=" => {
                let (field, value) = match (left.as_ref(), right.as_ref()) {
                    (other, Expr::Str(v)) | (Expr::Str(v), other) => (
                        program.eval(module, other, index, &mut hops),
                        Some(v.clone()),
                    ),
                    _ => (Val::Unknown, None),
                };
                match (field, value) {
                    (Val::Field(class, name), Some(value)) => class
                        .field(&name)
                        .and_then(|f| class.env(f))
                        .filter(|env| {
                            env.len() <= 128
                                && identifier(env)
                                && !super::text::is_sensitive_key(env)
                                && value.len() <= 256
                        })
                        .map(|env| Condition {
                            kind: ConditionKind::EnvironmentEquals,
                            subject: env,
                            value: Some(value),
                            negated: cond.negated ^ (operator == "!="),
                        }),
                    _ => None,
                }
            }
            _ => None,
        };
        out.push(compared.unwrap_or_else(|| Condition {
            kind: ConditionKind::Expression,
            subject: text(&cond.text, 256, "condition"),
            value: None,
            negated: cond.negated,
        }));
    }
    out.sort_by_key(|c| super::canonical::condition(c).bytes());
    out.dedup();
    // A condition with its exact negation, or one variable equal to two values.
    for (i, a) in out.iter().enumerate() {
        for b in &out[i + 1..] {
            let negation = a.kind == b.kind
                && a.subject == b.subject
                && a.value == b.value
                && a.negated != b.negated;
            let two_values = a.kind == ConditionKind::EnvironmentEquals
                && b.kind == ConditionKind::EnvironmentEquals
                && a.subject == b.subject
                && !a.negated
                && !b.negated
                && a.value != b.value;
            if negation || two_values {
                return None;
            }
        }
    }
    if out.len() > 16 {
        out.truncate(16);
    }
    Some(out)
}
