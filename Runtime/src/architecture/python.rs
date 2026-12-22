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
/// 2: router details list their endpoints, and a route table feeds client
/// adapters (SM14.3).
pub const VERSION: u64 = 2;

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
    /// The condition as written (at most 256 bytes), for `expression` labels.
    text: String,
    /// Stands for conditions that cannot be represented (past the bound, or a
    /// block that is not read); a statement under it is never claimed.
    opaque: bool,
}

/// The conditions guarding a statement, shared by every statement of a block.
type Conds = Rc<Vec<Cond>>;

/// Conditions per statement; deeper `elif` chains are opaque.
const MAX_CONDS: usize = 16;
/// Route decorators read per app or router, routes in an app's table, and the
/// registration depth walked for it (SM14.3).
const MAX_ENDPOINTS: usize = 4_096;
const MAX_ROUTES: usize = 65_536;
const MAX_MOUNT_DEPTH: usize = 16;
/// Steps of the route-table walk across all applications.
const MAX_ROUTE_STEPS: usize = 200_000;
const HTTP_METHODS: [&str; 8] = [
    "get", "post", "put", "delete", "patch", "options", "head", "trace",
];

#[derive(Clone, Debug)]
struct Field {
    name: String,
    default: Option<Expr>,
    at: usize,
    /// The annotation or default renames the variable (`alias`, `validation_alias`).
    aliased: bool,
}

/// What a settings class's configuration says, when it is read statically.
#[derive(Clone, Debug, Default)]
struct Config {
    prefix: Option<String>,
    case_sensitive: Option<bool>,
    /// `env_file` paths; None when it is not a literal.
    env_files: Option<Vec<String>>,
    /// Class keywords, an inner `Config`, a non-call or splatted
    /// `model_config`, an `alias_generator` or a non-literal value: the
    /// variable names are unknown.
    opaque: bool,
    /// Whether `model_config` (or an inner `Config`) is declared at all.
    declared: bool,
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
    /// `from m import *` (or a binding too deep to read): names after it are unknown.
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
        /// (fields, the validator's line); `*` stands for every field.
        validators: Vec<(Vec<String>, usize)>,
        config: Config,
    },
    Expr(Expr),
    /// A decorator of a module-level definition (`@router.get("/items")`).
    Decorator(Expr),
}

#[derive(Clone, Debug)]
struct Stmt {
    at: usize,
    conds: Conds,
    kind: Kind,
}

struct Extractor<'s> {
    source: &'s [u8],
    nodes: usize,
    /// Nesting of blocks (`if`, `try`), bounded by [`MAX_DEPTH`].
    depth: usize,
    /// Names a function declares `global`: rebound when it runs, so unknown.
    globals: BTreeSet<String>,
    opaque: Conds,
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
            // Constants have their own node kinds.
            "none" => Expr::Name("None".into()),
            "true" => Expr::Name("True".into()),
            "false" => Expr::Name("False".into()),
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
                            // Splats (`*a`, `**k`) are kept as unknown positional values.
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
                Expr::Compare(
                    Box::new(self.expr(*operands[0], depth + 1)),
                    operators.join(" "),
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
    fn block(&mut self, node: tree_sitter::Node, conds: &Conds, out: &mut Vec<Stmt>) {
        if self.depth >= MAX_DEPTH {
            // Too deep to read: whatever it binds is unknown.
            self.hidden(node, out, false);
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
        let end = node.end_byte().min(node.start_byte() + 256);
        Cond {
            expr: self.expr(node, 0),
            negated,
            at: node.start_byte(),
            text: String::from_utf8_lossy(&self.source[node.start_byte()..end]).into_owned(),
            opaque: false,
        }
    }

    /// `conds` plus `extra`, or the opaque marker past [`MAX_CONDS`].
    fn guard(&self, conds: &Conds, extra: impl Iterator<Item = Cond>) -> Conds {
        let extra: Vec<Cond> = extra.take(MAX_CONDS + 1).collect();
        if conds.iter().any(|c| c.opaque) || conds.len() + extra.len() > MAX_CONDS {
            return self.opaque.clone();
        }
        Rc::new(conds.iter().cloned().chain(extra).collect())
    }

    /// Names bound anywhere inside a block that is not read (`with`, `for`,
    /// `while`, `match`, exception handlers, `else`/`finally`, and `global` in
    /// function bodies), recorded as unknown bindings so no later claim relies
    /// on an earlier value.
    fn hidden(&mut self, node: tree_sitter::Node, out: &mut Vec<Stmt>, in_function: bool) {
        let mut stack = vec![(node, in_function)];
        let mut names: Vec<String> = Vec::new();
        while let Some((current, in_function)) = stack.pop() {
            if !self.tick() {
                // Past the node bound everything after this point is unknown.
                out.push(Stmt {
                    at: node.start_byte(),
                    conds: self.opaque.clone(),
                    kind: Kind::Star,
                });
                return;
            }
            let kind = current.kind();
            if kind == "global_statement" {
                let mut cursor = current.walk();
                for name in current
                    .named_children(&mut cursor)
                    .filter(|n| n.kind() == "identifier")
                {
                    let name = self.text(name);
                    self.globals.insert(name);
                }
                continue;
            }
            if !in_function {
                match kind {
                    "assignment" | "augmented_assignment" | "for_statement" | "for_in_clause" => {
                        if let Some(left) = current.child_by_field_name("left") {
                            if !collect_names(left, self.source, &mut names, 0) {
                                out.push(Stmt {
                                    at: node.start_byte(),
                                    conds: self.opaque.clone(),
                                    kind: Kind::Star,
                                });
                            }
                        }
                    }
                    "named_expression" => {
                        if let Some(name) = current.child_by_field_name("name") {
                            names.push(self.text(name));
                        }
                    }
                    "as_pattern_target" | "delete_statement" => {
                        collect_names(current, self.source, &mut names, 0);
                    }
                    "aliased_import" => {
                        if let Some(alias) = current.child_by_field_name("alias") {
                            names.push(self.text(alias));
                        }
                    }
                    "import_statement" | "import_from_statement" => {
                        let mut cursor = current.walk();
                        let items: Vec<tree_sitter::Node> = current
                            .children_by_field_name("name", &mut cursor)
                            .collect();
                        for item in items.into_iter().filter(|i| i.kind() == "dotted_name") {
                            let text = self.text(item);
                            names.push(text.split('.').next().unwrap_or("").to_owned());
                        }
                    }
                    "function_definition" | "class_definition" => {
                        if let Some(name) = current.child_by_field_name("name") {
                            names.push(self.text(name));
                        }
                    }
                    _ => {}
                }
            }
            let entering_function = matches!(kind, "function_definition" | "lambda");
            let mut cursor = current.walk();
            let children: Vec<tree_sitter::Node> = current.named_children(&mut cursor).collect();
            for child in children.into_iter().rev() {
                stack.push((
                    child,
                    in_function || entering_function || kind == "class_definition",
                ));
            }
        }
        for target in names {
            out.push(Stmt {
                at: node.start_byte(),
                conds: self.opaque.clone(),
                kind: Kind::Assign {
                    target,
                    value: Expr::Other,
                },
            });
        }
    }

    fn statement(&mut self, node: tree_sitter::Node, conds: &Conds, out: &mut Vec<Stmt>) {
        let at = node.start_byte();
        let push = |out: &mut Vec<Stmt>, kind: Kind| {
            out.push(Stmt {
                at,
                conds: conds.clone(),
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
                    "assignment" => self.assignment(inner, conds, out),
                    "augmented_assignment" => {
                        let mut names = Vec::new();
                        if let Some(left) = inner.child_by_field_name("left") {
                            collect_names(left, self.source, &mut names, 0);
                        }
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
                    "call" => {
                        let call = self.expr(inner, 0);
                        push(out, Kind::Expr(call));
                        // A walrus inside the call binds names too.
                        self.walrus(inner, out);
                    }
                    _ => self.walrus(inner, out),
                }
            }
            "if_statement" => {
                let Some(condition) = node.child_by_field_name("condition") else {
                    return;
                };
                let first = self.condition(condition, false);
                self.walrus(condition, out);
                let mut previous = vec![first.clone()];
                let guarded = self.guard(conds, std::iter::once(first));
                if let Some(body) = node.child_by_field_name("consequence") {
                    self.block(body, &guarded, out);
                }
                let mut cursor = node.walk();
                let alternatives: Vec<tree_sitter::Node> = node
                    .children_by_field_name("alternative", &mut cursor)
                    .collect();
                for alternative in alternatives {
                    let negations = previous.iter().map(|c| Cond {
                        negated: !c.negated,
                        ..c.clone()
                    });
                    match alternative.kind() {
                        "elif_clause" => {
                            let Some(condition) = alternative.child_by_field_name("condition")
                            else {
                                continue;
                            };
                            let cond = self.condition(condition, false);
                            let guarded =
                                self.guard(conds, negations.chain(std::iter::once(cond.clone())));
                            // Past the bound the chain is opaque; stop growing it.
                            if previous.len() <= MAX_CONDS {
                                previous.push(cond);
                            }
                            if let Some(body) = alternative.child_by_field_name("consequence") {
                                self.block(body, &guarded, out);
                            }
                        }
                        "else_clause" => {
                            let guarded = self.guard(conds, negations);
                            if let Some(body) = alternative.child_by_field_name("body") {
                                self.block(body, &guarded, out);
                            }
                        }
                        _ => {}
                    }
                }
            }
            "try_statement" => {
                // The body runs unless it raises; handlers, `else` and `finally`
                // may or may not run, so what they bind is unknown.
                let mut cursor = node.walk();
                let children: Vec<tree_sitter::Node> = node.named_children(&mut cursor).collect();
                for child in children {
                    if node.child_by_field_name("body") == Some(child) {
                        self.block(child, conds, out);
                    } else {
                        self.hidden(child, out, false);
                    }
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
                if let Some(body) = node.child_by_field_name("body") {
                    // Only `global` declarations inside matter at module level.
                    self.hidden(body, out, true);
                }
            }
            "class_definition" => self.class(node, conds, out),
            "decorated_definition" => {
                // Route decorators (SM14.3) come before the definition they register.
                let mut cursor = node.walk();
                let decorators: Vec<tree_sitter::Node> = node
                    .named_children(&mut cursor)
                    .filter(|c| c.kind() == "decorator")
                    .collect();
                for decorator in decorators {
                    if let Some(expression) = decorator.named_child(0) {
                        let expr = self.expr(expression, 0);
                        out.push(Stmt {
                            at: decorator.start_byte(),
                            conds: conds.clone(),
                            kind: Kind::Decorator(expr),
                        });
                    }
                }
                if let Some(definition) = node.child_by_field_name("definition") {
                    self.statement(definition, conds, out);
                }
            }
            "with_statement" | "for_statement" | "while_statement" | "match_statement"
            | "delete_statement" | "global_statement" | "nonlocal_statement" => {
                self.hidden(node, out, false)
            }
            _ => self.walrus(node, out),
        }
    }

    /// `x = y = value`: every target holds the same object (the first target's).
    fn assignment(&mut self, node: tree_sitter::Node, conds: &Conds, out: &mut Vec<Stmt>) {
        let at = node.start_byte();
        let mut targets = Vec::new();
        let mut current = node;
        let value = loop {
            let (Some(left), Some(right)) = (
                current.child_by_field_name("left"),
                current.child_by_field_name("right"),
            ) else {
                // A bare annotation (`x: int`) binds nothing at module level.
                if targets.is_empty() {
                    return;
                }
                break None;
            };
            targets.push(left);
            if right.kind() == "assignment" && targets.len() < 64 {
                current = right;
                continue;
            }
            self.walrus(right, out);
            break Some(right);
        };
        let value = value.map_or(Expr::Other, |v| self.expr(v, 0));
        let mut first: Option<String> = None;
        for target in targets {
            if target.kind() == "identifier" {
                let name = self.text(target);
                let bound = match &first {
                    None => value.clone(),
                    Some(first) => Expr::Name(first.clone()),
                };
                out.push(Stmt {
                    at,
                    conds: conds.clone(),
                    kind: Kind::Assign {
                        target: name.clone(),
                        value: bound,
                    },
                });
                first.get_or_insert(name);
            } else {
                // Tuple, attribute or subscript targets: the names they bind are unknown.
                let mut names = Vec::new();
                if !collect_names(target, self.source, &mut names, 0) {
                    out.push(Stmt {
                        at,
                        conds: self.opaque.clone(),
                        kind: Kind::Star,
                    });
                }
                for name in names {
                    out.push(Stmt {
                        at,
                        conds: conds.clone(),
                        kind: Kind::Assign {
                            target: name,
                            value: Expr::Other,
                        },
                    });
                }
            }
        }
    }

    /// Walrus targets (`(x := …)`) inside an expression bind module names.
    fn walrus(&mut self, node: tree_sitter::Node, out: &mut Vec<Stmt>) {
        let mut stack = vec![node];
        while let Some(current) = stack.pop() {
            if !self.tick() {
                return;
            }
            if current.kind() == "named_expression" {
                if let Some(name) = current.child_by_field_name("name") {
                    let target = self.text(name);
                    out.push(Stmt {
                        at: node.start_byte(),
                        conds: self.opaque.clone(),
                        kind: Kind::Assign {
                            target,
                            value: Expr::Other,
                        },
                    });
                }
            }
            if matches!(
                current.kind(),
                "lambda" | "function_definition" | "class_definition"
            ) {
                continue;
            }
            let mut cursor = current.walk();
            stack.extend(current.named_children(&mut cursor));
        }
    }

    fn class(&mut self, node: tree_sitter::Node, conds: &Conds, out: &mut Vec<Stmt>) {
        let Some(name) = node.child_by_field_name("name") else {
            return;
        };
        let name = self.text(name);
        let mut bases = Vec::new();
        let mut config = Config::default();
        if let Some(list) = node.child_by_field_name("superclasses") {
            let mut cursor = list.walk();
            let items: Vec<tree_sitter::Node> = list.named_children(&mut cursor).collect();
            for item in items {
                match item.kind() {
                    // Class keywords configure pydantic models too.
                    "keyword_argument" => config.opaque = true,
                    "comment" => {}
                    _ => bases.push(self.expr(item, 0)),
                }
            }
        }
        let mut fields = Vec::new();
        let mut validators = Vec::new();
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
                        let annotation = inner.child_by_field_name("type");
                        if target == "model_config" {
                            config.declared = true;
                            match right.map(|r| self.expr(r, 0)) {
                                Some(Expr::Call(_, args, kwargs)) if args.is_empty() => {
                                    self.configure(&mut config, kwargs)
                                }
                                _ => config.opaque = true,
                            }
                        } else if annotation.is_some() && !target.starts_with('_') {
                            let default = right.map(|r| self.expr(r, 0));
                            let annotation_text =
                                annotation.map(|a| self.text(a)).unwrap_or_default();
                            let aliased = annotation_text.contains("alias")
                                || matches!(&default, Some(Expr::Call(_, _, kwargs)) if kwargs.iter().any(|(k, _)| k.contains("alias") || k == "env"));
                            fields.push(Field {
                                name: target,
                                default,
                                at: item.start_byte(),
                                aliased,
                            });
                        }
                    }
                    "class_definition" => {
                        // A v1 inner `class Config` configures the variables.
                        if item
                            .child_by_field_name("name")
                            .map(|n| self.text(n))
                            .as_deref()
                            == Some("Config")
                        {
                            config.declared = true;
                            config.opaque = true;
                        }
                    }
                    "decorated_definition" => self.validator(item, &mut validators),
                    _ => {}
                }
            }
        }
        out.push(Stmt {
            at: node.start_byte(),
            conds: conds.clone(),
            kind: Kind::Class {
                name,
                bases,
                fields,
                validators,
                config,
            },
        });
    }

    /// Reads `SettingsConfigDict(...)` keywords; anything not literal is opaque.
    fn configure(&self, config: &mut Config, kwargs: Vec<(String, Expr)>) {
        for (key, value) in kwargs {
            match (key.as_str(), value) {
                ("env_prefix", Expr::Str(s)) => config.prefix = Some(s),
                ("case_sensitive", Expr::Name(n)) if n == "True" || n == "False" => {
                    config.case_sensitive = Some(n == "True")
                }
                ("env_file", Expr::Str(s)) => config.env_files = Some(vec![s]),
                ("env_file", Expr::Name(n)) if n == "None" => config.env_files = Some(Vec::new()),
                (
                    "env_prefix"
                    | "case_sensitive"
                    | "env_file"
                    | "alias_generator"
                    | "env_nested_delimiter"
                    | "populate_by_name",
                    _,
                ) => config.opaque = true,
                _ => {}
            }
        }
        if config.env_files.is_none() {
            config.env_files = Some(Vec::new());
        }
    }

    /// `@field_validator("A", "B")` rewrites those fields. A `@model_validator`
    /// in `after` mode rewrites the fields it assigns on `self`; any other model
    /// or root validator may rewrite every field (`*`).
    fn validator(&mut self, item: tree_sitter::Node, validators: &mut Vec<(Vec<String>, usize)>) {
        // What an `after` model validator assigns is read once per definition.
        let mut assigned: Option<Option<Vec<String>>> = None;
        let mut cursor = item.walk();
        let decorators: Vec<tree_sitter::Node> = item
            .named_children(&mut cursor)
            .filter(|c| c.kind() == "decorator")
            .collect();
        for decorator in decorators {
            let mut cursor = decorator.walk();
            let Some(expression) = decorator.named_children(&mut cursor).next() else {
                continue;
            };
            let (callee, args, kwargs) = match self.expr(expression, 0) {
                Expr::Call(function, args, kwargs) => (*function, args, kwargs),
                other => (other, Vec::new(), Vec::new()),
            };
            let callee = match callee {
                Expr::Name(n) | Expr::Attr(_, n) => n,
                _ => continue,
            };
            match callee.as_str() {
                "field_validator" | "validator" => {
                    let names = args
                        .into_iter()
                        .map(|a| match a {
                            Expr::Str(s) => s,
                            _ => "*".to_owned(),
                        })
                        .collect();
                    validators.push((names, decorator.start_byte()));
                }
                "model_validator" => {
                    let after = kwargs
                        .iter()
                        .any(|(k, v)| k == "mode" && *v == Expr::Str("after".into()));
                    let fields = if after {
                        assigned
                            .get_or_insert_with(|| self.self_assignments(item))
                            .clone()
                    } else {
                        None
                    };
                    validators.push((
                        fields.unwrap_or_else(|| vec!["*".to_owned()]),
                        decorator.start_byte(),
                    ));
                }
                "root_validator" => validators.push((vec!["*".to_owned()], decorator.start_byte())),
                _ => {}
            }
        }
    }

    /// Fields an `after` model validator assigns (`self.F = …`), or None when it
    /// does anything this cannot follow (`setattr`, `__dict__`).
    fn self_assignments(&mut self, item: tree_sitter::Node) -> Option<Vec<String>> {
        let definition = item.child_by_field_name("definition")?;
        let body = definition.child_by_field_name("body")?;
        let text = &self.source[body.start_byte()..body.end_byte()];
        let mentions = |word: &[u8]| text.windows(word.len()).any(|w| w == word);
        if mentions(b"setattr") || mentions(b"__dict__") || mentions(b"model_copy") {
            return None;
        }
        let mut out = BTreeSet::new();
        let mut stack = vec![body];
        while let Some(current) = stack.pop() {
            if !self.tick() {
                return None;
            }
            if matches!(current.kind(), "assignment" | "augmented_assignment") {
                if let Some(left) = current
                    .child_by_field_name("left")
                    .filter(|l| l.kind() == "attribute")
                {
                    let object = left.child_by_field_name("object").map(|o| self.text(o));
                    let attribute = left.child_by_field_name("attribute").map(|a| self.text(a));
                    match (object.as_deref(), attribute) {
                        (Some("self"), Some(attribute)) => {
                            out.insert(attribute);
                        }
                        _ => return None,
                    }
                }
            }
            let mut cursor = current.walk();
            stack.extend(current.named_children(&mut cursor));
        }
        Some(out.into_iter().collect())
    }
}

/// Identifiers a binding target names; false when the target nests too deeply
/// to read (the caller then treats every later name as unknown).
fn collect_names(
    node: tree_sitter::Node,
    source: &[u8],
    out: &mut Vec<String>,
    depth: usize,
) -> bool {
    if depth > MAX_DEPTH {
        return false;
    }
    match node.kind() {
        "identifier" => {
            if out.len() < 256 {
                out.push(
                    String::from_utf8_lossy(&source[node.start_byte()..node.end_byte()])
                        .into_owned(),
                );
            }
            true
        }
        "pattern_list"
        | "tuple_pattern"
        | "list_pattern"
        | "parenthesized_expression"
        | "as_pattern_target"
        | "delete_statement"
        | "expression_list"
        | "list_splat_pattern"
        | "list"
        | "tuple" => {
            let mut cursor = node.walk();
            let children: Vec<tree_sitter::Node> = node.named_children(&mut cursor).collect();
            children
                .into_iter()
                .all(|child| collect_names(child, source, out, depth + 1))
        }
        _ => true,
    }
}

/// The top-level statements of a module and the names its functions declare
/// `global`, or why it is not read.
fn statements(source: &[u8]) -> Result<(Vec<Stmt>, BTreeSet<String>), &'static str> {
    if source.len() > 1024 * 1024 {
        return Err("it is larger than 1 MiB");
    }
    let mut parser = tree_sitter::Parser::new();
    parser
        .set_language(&tree_sitter_python::LANGUAGE.into())
        .map_err(|_| "the Python grammar is unavailable")?;
    let tree = atlas_syntax::stall::parse_whole(&mut parser, source).ok_or("it does not parse")?;
    let root = tree.root_node();
    if root.has_error() {
        return Err("it does not parse");
    }
    let opaque = Rc::new(vec![Cond {
        expr: Expr::Other,
        negated: false,
        at: 0,
        text: String::new(),
        opaque: true,
    }]);
    let mut extractor = Extractor {
        source,
        nodes: 0,
        depth: 0,
        globals: BTreeSet::new(),
        opaque,
    };
    let mut out = Vec::new();
    let unconditional: Conds = Rc::new(Vec::new());
    extractor.block(root, &unconditional, &mut out);
    if extractor.nodes > MAX_NODES {
        return Err("it has more than 200,000 syntax nodes");
    }
    Ok((out, extractor.globals))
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
    /// Names a function declares `global`: unknown everywhere.
    globals: BTreeSet<String>,
}

impl Module {
    fn line(&self, at: usize) -> usize {
        self.lines.partition_point(|start| *start <= at)
    }

    /// The last statement before `site` that binds `name`, unless a star
    /// import comes after it (then the name is unknown: Some(None)).
    fn binder(&self, name: &str, site: usize) -> Option<Option<usize>> {
        if self.globals.contains(name) {
            return Some(None);
        }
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

/// Settings inheritance read per class (deeper chains are not settings).
const MAX_INHERITANCE: usize = 16;

#[derive(Debug)]
struct Settings {
    module: String,
    name: String,
    path: Vec<u8>,
    at: usize,
    /// Fields this class declares; inherited ones live on `parent`.
    own: Vec<Field>,
    parent: Option<Rc<Settings>>,
    depth: usize,
    /// Field → the lines of validators that rewrite it (`*`: every field).
    validators: BTreeMap<String, Vec<usize>>,
    /// The effective variable prefix; None when it is not known statically.
    prefix: Option<String>,
    case_sensitive: bool,
    /// The effective `env_file` paths; None when they are not literals.
    env_files: Option<Vec<String>>,
}

impl Settings {
    /// A field visible in this class, and the class that declares it.
    fn field(&self, name: &str) -> Option<(&Settings, &Field)> {
        let mut class = Some(self);
        while let Some(current) = class {
            if let Some(field) = current.own.iter().rev().find(|f| f.name == name) {
                return Some((current, field));
            }
            class = current.parent.as_deref();
        }
        None
    }

    /// Whether a validator anywhere in the chain may rewrite `name`.
    fn validated(&self, name: &str) -> bool {
        let mut class = Some(self);
        while let Some(current) = class {
            if current.validators.contains_key(name) || current.validators.contains_key("*") {
                return true;
            }
            class = current.parent.as_deref();
        }
        false
    }

    /// The environment variable a field reads, when it is known statically.
    fn env(&self, field: &Field) -> Option<String> {
        if field.aliased {
            return None;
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

/// The entity of field `name` as seen from `class` (declared there or inherited).
fn field_id(class: &Settings, name: &str) -> Option<String> {
    class.field(name).map(|(declaring, _)| declaring.id(name))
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
        let module = parsed.ok().map(|(stmts, globals)| {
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
                globals,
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
            Expr::Call(function, args, kwargs) => {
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
                    Val::SettingsClass(c) if args.is_empty() && kwargs.is_empty() => {
                        Val::Instance(c)
                    }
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
        let mut parent: Option<Rc<Settings>> = None;
        let mut settings = false;
        let mut several = false;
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
                    several |= parent.is_some();
                    parent = Some(c);
                }
                _ => {}
            }
        }
        let depth = parent.as_ref().map_or(0, |p| p.depth + 1);
        if !settings || depth > MAX_INHERITANCE {
            return None;
        }
        let mut rewritten: BTreeMap<String, Vec<usize>> = BTreeMap::new();
        for (names, at) in validators {
            for field in names {
                rewritten.entry(field.clone()).or_default().push(*at);
            }
        }
        // Several settings bases merge configuration in MRO order, which is not
        // followed: the variable names are then unknown.
        let opaque =
            config.opaque || several || parent.as_ref().is_some_and(|p| p.prefix.is_none());
        let prefix = if opaque {
            None
        } else {
            match &config.prefix {
                Some(prefix) => Some(prefix.clone()),
                None => parent
                    .as_ref()
                    .map_or(Some(String::new()), |p| p.prefix.clone()),
            }
        };
        let case_sensitive = config
            .case_sensitive
            .unwrap_or_else(|| parent.as_ref().is_some_and(|p| p.case_sensitive));
        let env_files = match (&config.env_files, parent.as_ref().map(|p| &p.env_files)) {
            (_, Some(None)) => None,
            (None, _) if config.declared => None,
            (Some(own), inherited) if !own.is_empty() || inherited.is_none() => Some(own.clone()),
            (_, Some(Some(inherited))) => Some(inherited.clone()),
            (_, None) => Some(Vec::new()),
        };
        let class = Rc::new(Settings {
            module: module.name.clone(),
            name: name.clone(),
            path: module.path.clone(),
            at: module.stmts[index].at,
            own: fields.clone(),
            parent,
            depth,
            validators: rewritten,
            prefix,
            case_sensitive,
            env_files,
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

/// Registration edges: (registrar, registered, full mount prefix when known,
/// conditions). Endpoints: per object, (method, path, module, statement).
type Edges = [(String, String, Option<String>, Vec<Condition>)];
type Endpoints = BTreeMap<String, Vec<(String, Option<String>, Rc<Module>, usize)>>;

/// The routes each FastAPI application answers (SM14.3): its own endpoints and
/// those of routers reached through registrations whose prefixes are known, with
/// the registrations' conditions. A path that is not a literal is left out.
fn route_table(
    objects: &BTreeMap<String, Rc<Obj>>,
    edges: &Edges,
    endpoints: &Endpoints,
    cites: &mut Cites,
) -> (Vec<super::packages::HttpRoute>, bool) {
    // Registrations by registrar, so each step reads only its own.
    let mut by_registrar: BTreeMap<&str, Vec<usize>> = BTreeMap::new();
    for (i, (from, ..)) in edges.iter().enumerate() {
        by_registrar.entry(from.as_str()).or_default().push(i);
    }
    let mut out = Vec::new();
    let mut steps = 0usize;
    let mut spent = false;
    for app in objects.values().filter(|o| o.kind == ObjKind::App) {
        // (object, prefix, conditions, the registration path so far)
        let mut stack: Vec<(String, String, Vec<Condition>, Vec<String>)> = vec![(
            app.name.clone(),
            String::new(),
            Vec::new(),
            vec![app.name.clone()],
        )];
        while let Some((name, prefix, conds, path)) = stack.pop() {
            steps += 1;
            if steps > MAX_ROUTE_STEPS || out.len() >= MAX_ROUTES {
                spent = true;
                break;
            }
            let Some(object) = objects.get(&name) else {
                continue;
            };
            for (method, route, module, stmt) in endpoints.get(&name).into_iter().flatten() {
                let Some(route) = route else { continue };
                let (file, span) = cites.cite(&module.path, module.stmts[*stmt].at);
                out.push(super::packages::HttpRoute {
                    server: object_id(app),
                    component: object_id(object),
                    method: method.clone(),
                    path: format!("{prefix}{route}"),
                    conditions: conds.clone(),
                    cite: (file, span),
                });
            }
            if path.len() > MAX_MOUNT_DEPTH {
                continue;
            }
            for &i in by_registrar.get(name.as_str()).into_iter().flatten().rev() {
                let (_, to, label, c) = &edges[i];
                // A router already on this path would mount itself again: a cycle.
                let Some(label) = label.as_ref().filter(|_| !path.contains(to)) else {
                    continue;
                };
                let mut next = conds.clone();
                next.extend(c.iter().cloned());
                let mut through = path.clone();
                through.push(to.clone());
                stack.push((to.clone(), format!("{prefix}{label}"), next, through));
            }
        }
    }
    (out, spent)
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

/// An image path and the COPY that maps it there.
type Mapped = (String, (Vec<u8>, Option<(usize, usize)>));

/// `.dockerignore` matching work for image paths across the whole adapter.
const IMAGE_WORK: u64 = 2_000_000_000;

/// What makes two images map paths the same way.
type BuildKey<'a> = (
    &'a [u8],
    &'a [(Vec<u8>, String, bool, (Vec<u8>, Option<(usize, usize)>))],
    &'a [String],
);

/// (Serve, service) pairs visited for `serves`; past it the rest are noted.
const MAX_SERVE_PAIRS: usize = 1_000_000;

/// Image paths of repository paths, memoized per build (services built the same
/// way share it) and charged to one shared matching budget.
struct ImagePaths<'a> {
    images: &'a [ServiceImage],
    /// Each image's build: the first image with the same context, copies and
    /// ignore rules.
    build_of: Vec<usize>,
    /// Build → the images built that way.
    members: BTreeMap<usize, Vec<usize>>,
    known: BTreeMap<(usize, Vec<u8>), Option<Mapped>>,
    work: u64,
    spent: bool,
}

impl<'a> ImagePaths<'a> {
    fn new(images: &'a [ServiceImage]) -> Self {
        // A build is identified by its context, copies and ignore rules.
        let mut first: std::collections::HashMap<BuildKey, usize> =
            std::collections::HashMap::new();
        let mut build_of = Vec::with_capacity(images.len());
        let mut members: BTreeMap<usize, Vec<usize>> = BTreeMap::new();
        for (k, image) in images.iter().enumerate() {
            let build = *first
                .entry((
                    image.context.as_slice(),
                    image.copies.as_slice(),
                    image.ignore.as_slice(),
                ))
                .or_insert(k);
            build_of.push(build);
            members.entry(build).or_default().push(k);
        }
        ImagePaths {
            images,
            build_of,
            members,
            known: BTreeMap::new(),
            work: 0,
            spent: false,
        }
    }

    fn get(&mut self, image: usize, path: &[u8]) -> Option<Mapped> {
        let build = self.build_of[image];
        let key = (build, path.to_vec());
        if let Some(known) = self.known.get(&key) {
            return known.clone();
        }
        let work = &mut self.work;
        let mut refused = false;
        let found = self.images[build]
            .image_path(path, &mut |units| {
                *work = work.saturating_add(units);
                refused |= *work > IMAGE_WORK;
                !refused
            })
            .map(|(p, cite)| (p, cite.clone()));
        self.spent |= refused;
        self.known.insert(key, found.clone());
        found
    }

    /// The images whose build holds `path`.
    fn carrying(&mut self, path: &[u8]) -> Vec<usize> {
        let builds: Vec<usize> = self.members.keys().copied().collect();
        let mut out = Vec::new();
        for build in builds {
            if self.get(build, path).is_some() {
                out.extend(self.members[&build].iter().copied());
            }
        }
        out.sort_unstable();
        out
    }
}

/// A condition's source text with string literals blanked when it mentions a
/// sensitive name, so no compared secret reaches the publication.
fn condition_text(text: &str) -> String {
    let sensitive = text
        .split(|c: char| !(c.is_ascii_alphanumeric() || c == '_'))
        .any(|word| !word.is_empty() && super::text::is_sensitive_key(word));
    if !sensitive {
        return text.to_owned();
    }
    let mut out = String::new();
    let mut quote: Option<char> = None;
    for c in text.chars() {
        match quote {
            Some(q) if c == q => {
                out.push_str("<redacted>");
                out.push(c);
                quote = None;
            }
            Some(_) => {}
            None => {
                out.push(c);
                if c == '"' || c == '\'' {
                    quote = Some(c);
                }
            }
        }
    }
    if quote.is_some() {
        out.push_str("<redacted>");
    }
    out
}

fn sensitive(name: &str) -> bool {
    super::text::is_sensitive_key(name)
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
    if owners.is_empty() {
        return b.out;
    }
    owners.sort_by(|a, b| b.0.len().cmp(&a.0.len()).then_with(|| a.1.cmp(&b.1)));
    let mut roots: Vec<Vec<u8>> = Vec::new();
    for (dir, _) in &owners {
        roots.push(dir.clone());
        roots.push(super::packages::join(dir, b"src"));
    }
    let owner_of = |path: &[u8]| -> Option<(Vec<u8>, String)> {
        owners
            .iter()
            .find(|(dir, _)| dir.is_empty() || path.starts_with(&[dir.as_slice(), b"/"].concat()))
            .cloned()
    };
    let mut program = Program::new(inventory, &roots);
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
    // Route decorators per app or router object: (method, path, module, statement).
    let mut endpoints: Endpoints = BTreeMap::new();
    for (name, path) in &seeds {
        let Some(module) = program.load(path, name) else {
            let reason = program
                .failures
                .get(path)
                .copied()
                .unwrap_or("the module budget is spent");
            b.note(
                FASTAPI,
                "unsupported_construct",
                format!("{} is not read: {reason}.", String::from_utf8_lossy(path)),
                Some(path),
            );
            continue;
        };
        for index in 0..module.stmts.len() {
            let mut hops = 0;
            let unconditional = module.stmts[index].conds.is_empty();
            match &module.stmts[index].kind {
                Kind::Assign { .. } if unconditional => {
                    if let Val::Object(object) = program.assigned(&module, index, &mut hops) {
                        objects.entry(object.name.clone()).or_insert(object);
                    }
                }
                Kind::Class { .. } if unconditional => {
                    if let Some(class) = program.settings_class(&module, index, &mut hops) {
                        classes.push(class);
                    }
                }
                Kind::Decorator(Expr::Call(function, args, kwargs)) if unconditional => {
                    let Expr::Attr(receiver, method) = function.as_ref() else {
                        continue;
                    };
                    if !HTTP_METHODS.contains(&method.as_str()) {
                        continue;
                    }
                    let Val::Object(object) = program.eval(&module, receiver, index, &mut hops)
                    else {
                        continue;
                    };
                    if !matches!(object.kind, ObjKind::App | ObjKind::Router) {
                        continue;
                    }
                    let path = match args
                        .first()
                        .or_else(|| kwargs.iter().find(|(k, _)| k == "path").map(|(_, v)| v))
                    {
                        Some(Expr::Str(s)) => Some(s.clone()),
                        _ => None,
                    };
                    let list = endpoints.entry(object.name.clone()).or_default();
                    if list.len() < MAX_ENDPOINTS {
                        list.push((method.to_ascii_uppercase(), path, module.clone(), index));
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
                                match args.get(1).or_else(|| keyword("app")) {
                                    Some(Expr::Call(callee, inner_args, inner_kwargs)) => {
                                        let static_files =
                                            program.eval(&module, callee, index, &mut hops);
                                        if !matches!(&static_files, Val::External(q) if q.ends_with("staticfiles.StaticFiles"))
                                        {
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
    let mut paths = ImagePaths::new(images);
    // Entities: objects, then each settings class's own fields, under their package.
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
            let base = match object.kind {
                ObjKind::App => "FastAPI application",
                ObjKind::Router => "FastAPI router",
                ObjKind::Engine => "Database engine",
            };
            // Endpoints in the detail, as Express routers show theirs (SM14.3).
            let detail = match endpoints.get(&object.name) {
                Some(list) if !list.is_empty() => {
                    let mut methods: Vec<&str> = Vec::new();
                    for (m, ..) in list {
                        if !methods.contains(&m.as_str()) {
                            methods.push(m);
                        }
                    }
                    let n = list.len();
                    let routes = if n == 1 {
                        "1 route".to_owned()
                    } else {
                        format!("{n} routes")
                    };
                    format!("{base} · {routes} ({})", methods.join(", "))
                }
                _ => base.to_owned(),
            };
            b.detail(&id, &detail);
            if let Some((_, owner)) = owner_of(&object.path) {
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
        for field in class.own.iter().rev() {
            if !names.insert(field.name.clone()) {
                continue;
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
            if let Some((_, owner)) = owner_of(&class.path) {
                b.relation(
                    BINDING,
                    Family::Contains,
                    &owner,
                    &id,
                    Some((&path, span)),
                    Vec::new(),
                );
            }
            if class.validated(&field.name) {
                b.note_about(
                    BINDING,
                    "unanalyzed_transformation",
                    format!("A validator may rewrite {} before it is used; nothing is claimed through the rewritten value.", field.name),
                    Some(&class.path),
                    &id,
                );
            }
        }
    }
    // Which images carry each settings module, and which run Python.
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
    let mut carriers: BTreeMap<Vec<u8>, Vec<usize>> = BTreeMap::new();
    for class in &classes {
        if !carriers.contains_key(&class.path) {
            let carried = paths.carrying(&class.path);
            carriers.insert(class.path.clone(), carried);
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
    // Tracked env files (names only), by directory.
    let mut env_dirs: std::collections::HashMap<Vec<u8>, BTreeSet<String>> =
        std::collections::HashMap::new();
    // A tracked `.env` whose content was not kept may set any variable.
    let unread_env_dirs: BTreeSet<Vec<u8>> = inventory
        .entries
        .iter()
        .filter(|e| e.path.rsplit(|c| *c == b'/').next() == Some(b".env"))
        .filter(|e| !inventory.kept.contains_key(&e.path))
        .map(|e| parent(&e.path))
        .collect();
    for (path, source) in &inventory.kept {
        if path.rsplit(|c| *c == b'/').next() == Some(b".env") {
            env_dirs.entry(parent(path)).or_default().extend(
                super::compose::env_file_names(source)
                    .into_iter()
                    .map(|n| n.to_ascii_lowercase()),
            );
        }
    }
    // Whether anything outside the code may set a field's variable: a carrying
    // service (its environment, env files or image ENV), the class's own
    // `env_file`, or a tracked `.env` above the module. Unknown counts as set.
    let provided = |class: &Settings, env: &str| -> bool {
        let lower = env.to_ascii_lowercase();
        let carried = carriers.get(&class.path).map(Vec::as_slice).unwrap_or(&[]);
        for &k in carried {
            let image = &images[k];
            if image.env_unknown
                || !declared_in(&image_names[k], class, env).is_empty()
                || image.env_names.iter().any(|n| n.eq_ignore_ascii_case(env))
            {
                return true;
            }
        }
        match &class.env_files {
            None => return true,
            Some(files) => {
                let package = owner_of(&class.path)
                    .map(|(dir, _)| dir)
                    .unwrap_or_default();
                for file in files {
                    let candidates: Vec<Vec<u8>> = [package.clone(), parent(&class.path)]
                        .iter()
                        .filter_map(|base| join_path(base, file))
                        .collect();
                    let tracked: Vec<&Vec<u8>> = candidates
                        .iter()
                        .filter(|c| inventory.kept.contains_key(*c))
                        .collect();
                    if tracked.is_empty() {
                        return true;
                    }
                    if tracked.iter().any(|c| {
                        inventory.kept.get(*c).is_some_and(|source| {
                            super::compose::env_file_names(source)
                                .iter()
                                .any(|n| n.eq_ignore_ascii_case(env))
                        })
                    }) {
                        return true;
                    }
                }
            }
        }
        let mut dir = parent(&class.path);
        loop {
            if unread_env_dirs.contains(&dir)
                || env_dirs
                    .get(&dir)
                    .is_some_and(|names| names.contains(&lower))
            {
                return true;
            }
            if dir.is_empty() {
                return false;
            }
            dir = parent(&dir);
        }
    };
    // registers; each kept edge also feeds the route table (SM14.3):
    // (registrar, registered, the full mount prefix when known, conditions).
    let mut edges: Vec<(String, String, Option<String>, Vec<Condition>)> = Vec::new();
    for include in &includes {
        let at = include.module.stmts[include.stmt].at;
        let (path, span) = cites.cite(&include.module.path, at);
        let line = include.module.line(at);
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
            Source::Field(class, field) => match class.field(field) {
                // A default is the value only when nothing can set or rewrite it.
                Some((declaring, f)) => match (&f.default, class.env(f)) {
                    (Some(Expr::Str(default)), Some(env))
                        if !class.validated(field)
                            && !sensitive(&env)
                            && !sensitive(field)
                            && !provided(class, &env) =>
                    {
                        proof.push((
                            cites.cite(&declaring.path, f.at),
                            Some(format!("{field} defaults to {default}; no deployment, env file or .env sets {env}")),
                        ));
                        Prefix::Literal(default.clone())
                    }
                    _ => Prefix::Unknown,
                },
                None => Prefix::Unknown,
            },
        };
        let label = match (&included, &router.prefix) {
            (Prefix::Unknown, _) | (_, Prefix::Unknown) => {
                b.note_about(
                    FASTAPI,
                    "unresolved_destination",
                    format!("The prefix of the router included at line {line} of {file} is not known statically."),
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
                format!("The conditions around include_router at line {line} of {file} cannot be shown exactly; it is not claimed."),
                Some(&include.module.path),
            );
            continue;
        };
        let proof_refs: Vec<(Cite, Option<String>)> = proof
            .iter()
            .map(|((p, s), c)| ((p.as_slice(), *s), c.clone()))
            .collect();
        let unknown_prefix =
            matches!(included, Prefix::Unknown) || router.prefix == Prefix::Unknown;
        edges.push((
            receiver.name.clone(),
            router.name.clone(),
            (!unknown_prefix).then(|| label.clone().unwrap_or_default()),
            conditions.clone(),
        ));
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
    let (routes, spent) = route_table(&objects, &edges, &endpoints, &mut cites);
    b.out.routes_partial |= spent;
    if spent {
        b.note(
            FASTAPI,
            "analysis_budget",
            "Some routes are not listed: the registrations are too many or too deeply nested to walk.".into(),
            None,
        );
    }
    b.out.routes.extend(routes);
    // serves: a served directory filled by a stage of an image that runs the app.
    let mut pairs = 0usize;
    let mut served = BTreeSet::new();
    for serve in &serves {
        let (Val::Object(app), Val::Path(directory)) = (&serve.app, &serve.directory) else {
            continue;
        };
        if app.kind != ObjKind::App
            || !served.insert((app.name.clone(), directory.clone(), serve.url.clone()))
        {
            continue;
        }
        let (call_path, call_span) =
            cites.cite(&serve.module.path, serve.module.stmts[serve.stmt].at);
        let mut guard_proof: Vec<Step> = Vec::new();
        let Some(guards) = conditions(
            &mut program,
            &serve.module,
            serve.stmt,
            &mut cites,
            &mut guard_proof,
        ) else {
            let line = serve.module.line(serve.module.stmts[serve.stmt].at);
            b.note(
                FASTAPI,
                "unsupported_construct",
                format!(
                    "The conditions around the served directory at line {line} of {} cannot be shown exactly; it is not claimed.",
                    String::from_utf8_lossy(&serve.module.path)
                ),
                Some(&serve.module.path),
            );
            continue;
        };
        let carrying = paths.carrying(&app.path);
        for k in carrying {
            let image = &images[k];
            pairs += 1;
            if pairs > MAX_SERVE_PAIRS {
                break;
            }
            if !image.runs_python {
                continue;
            }
            let Some((image_path, copy_cite)) = paths.get(k, directory) else {
                continue;
            };
            let filled = image.packaged.iter().find(|(destination, _, _)| {
                image_path == *destination
                    || image_path.starts_with(&format!("{}/", destination.trim_end_matches('/')))
            });
            let Some((destination, stage, stage_cite)) = filled else {
                continue;
            };
            let shown = String::from_utf8_lossy(directory).into_owned();
            let mut proof: Vec<Step> = vec![(
                (call_path.clone(), call_span),
                Some(format!("serves {shown}")),
            )];
            if let Some(site) = serve.directory_site {
                proof.push((
                    cites.cite(&serve.module.path, serve.module.stmts[site].at),
                    Some(format!("the directory is {shown}")),
                ));
            }
            proof.push((
                copy_cite,
                Some(format!("{shown} is {image_path} in the image")),
            ));
            proof.push((
                stage_cite.clone(),
                Some(format!("a stage fills {destination}")),
            ));
            proof.extend(guard_proof.iter().cloned());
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
                guards.clone(),
            );
        }
    }
    // binds: a class's own fields to the services that run the code and set them.
    for class in &classes {
        let carried: Vec<usize> = carriers
            .get(&class.path)
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .filter(|k| images[*k].runs_python)
            .collect();
        if carried.is_empty() {
            continue;
        }
        for field in &class.own {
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
                    let mut proof: Vec<Step> = vec![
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
        let Some((declaring, f)) = class.field(field) else {
            continue;
        };
        let Some(target) = field_id(class, field) else {
            continue;
        };
        let label = class.env(f).unwrap_or_else(|| field.clone());
        let proof = [
            (
                cites.cite(&object.path, object.at),
                Some(format!("the engine reads {field}")),
            ),
            (
                cites.cite(&declaring.path, f.at),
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
            &target,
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
    if pairs > MAX_SERVE_PAIRS {
        b.note(
            FASTAPI,
            "analysis_budget",
            "Some served directories are not analyzed: too many served directories and services."
                .into(),
            None,
        );
    }
    if paths.spent {
        b.note(FASTAPI, "analysis_budget", "Some code paths are not mapped into images: the .dockerignore matching budget is spent.".into(), None);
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

/// The conditions guarding statement `index`. `settings.F == "v"` (or `!=`)
/// is `environment_equals` on F's variable only when F has no default (or
/// `None`) and no validator, so an unset variable cannot satisfy it; anything
/// else is shown as text (literals blanked near sensitive names). None when
/// they cannot be shown exactly: opaque, contradictory, or more than 16.
fn conditions(
    program: &mut Program,
    module: &Rc<Module>,
    index: usize,
    cites: &mut Cites,
    proof: &mut Vec<Step>,
) -> Option<Vec<Condition>> {
    let guards = module.stmts[index].conds.clone();
    if guards.iter().any(|c| c.opaque) || guards.len() > MAX_CONDS {
        return None;
    }
    let mut out: Vec<Condition> = Vec::new();
    for cond in guards.iter() {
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
                        .filter(|(_, f)| {
                            f.default.is_none() || f.default == Some(Expr::Name("None".into()))
                        })
                        .filter(|_| !class.validated(&name))
                        .and_then(|(_, f)| class.env(f))
                        .filter(|env| {
                            env.len() <= 128
                                && identifier(env)
                                && !sensitive(env)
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
            subject: text(&condition_text(&cond.text), 256, "condition"),
            value: None,
            negated: cond.negated,
        }));
    }
    out.sort_by_key(|c| super::canonical::condition(c).bytes());
    out.dedup();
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
    Some(out)
}
