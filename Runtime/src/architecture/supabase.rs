//! SM25: Supabase projects. A `supabase` folder that holds `config.toml`,
//! `functions/<name>/index.ts` or `migrations/*.sql` is a `supabase` context.
//! In it:
//! - a "Supabase" `application` (named by `config.toml`'s `project_id`) owns the
//!   folder;
//! - each edge function (`functions/<name>/` with an `index` script; names
//!   starting with `_` or `.` are shared code, not functions) is a `component`
//!   under it, owning its folder;
//! - the migrations declare a Postgres `datastore` under it, owning
//!   `migrations/`, whose detail names the tables the migrations create (in
//!   order, after their drops and renames).
//!
//! A function `reads`/`writes` the datastore only through a proven binding,
//! and only for literal statements on tables the migrations create:
//! - postgres.js (`npm:postgres`): a tagged template on a client created from
//!   `Deno.env.get("SUPABASE_DB_URL")`, which Supabase gives every function for
//!   its own database. The client may be reached through constants, local
//!   functions that return it, parameters every call site fills with it, and
//!   `sql.begin` transactions.
//! - supabase-js: `.from("table")` then `select` (read) or
//!   `insert`/`upsert`/`update`/`delete` (write) on a client created by
//!   `createClient(Deno.env.get("SUPABASE_URL"), …)`.
//!
//! Anything else (a computed table, an unproven client, `unsafe`, `rpc`, a
//! table the migrations don't create) is a note. Names never decide a binding;
//! nothing is run.
use super::inventory::Inventory;
use super::model::*;
use super::packages::{b64, join, record_id, text, Budget, Builder, Declarations, Placement};
use super::text::encode_path;
use std::collections::{BTreeMap, BTreeSet};
use tree_sitter::Node;

pub const ADAPTER: &str = "supabase";
pub const VERSION: u64 = 1;
const MAX_PROJECTS: usize = 16;
const MAX_FUNCTIONS: usize = 256;
const MAX_TABLES: usize = 2_048;
/// One script's bytes and syntax nodes; resolution steps and depth per script.
const MAX_SOURCE: usize = 1024 * 1024;
const MAX_NODES: usize = 200_000;
const MAX_STEPS: usize = 2_000_000;
/// Resolution work for the whole run, across every function's scripts.
const MAX_RUN_STEPS: usize = 50_000_000;
const MAX_DEPTH: usize = 12;
/// Statements cited per relation (all are counted).
const MAX_PROOF: usize = 16;
/// SQL tokens read per statement, and per migration file.
const MAX_TOKENS: usize = 20_000;
const MAX_MIGRATION_TOKENS: usize = 2_000_000;
const SCRIPTS: [&str; 6] = ["ts", "mts", "tsx", "js", "mjs", "jsx"];
const FUNCTION_KINDS: [&str; 7] = [
    "function_declaration",
    "function_expression",
    "function",
    "arrow_function",
    "method_definition",
    "generator_function_declaration",
    "generator_function",
];

fn components(path: &[u8]) -> Vec<&[u8]> {
    path.split(|b| *b == b'/').collect()
}

fn extension(path: &[u8]) -> Option<&str> {
    let name = path.rsplit(|b| *b == b'/').next()?;
    let dot = name.iter().rposition(|b| *b == b'.')?;
    std::str::from_utf8(&name[dot + 1..]).ok()
}

/// The `supabase` folder a path belongs to, when the path has a Supabase shape
/// under it: `config.toml`, `functions/<name>/<file>` or `migrations/<x>.sql`.
fn project_of(path: &[u8]) -> Option<Vec<u8>> {
    let parts = components(path);
    if parts
        .iter()
        .any(|p| matches!(*p, b"node_modules" | b"vendor" | b"third_party"))
    {
        return None;
    }
    let at = parts.iter().position(|p| *p == b"supabase")?;
    let rest = &parts[at + 1..];
    let shaped = match rest {
        [b"config.toml"] => true,
        [b"functions", _, _, ..] => true,
        [b"migrations", file] => file.ends_with(b".sql"),
        _ => false,
    };
    shaped.then(|| parts[..=at].join(&b'/'))
}

/// The line holding byte `at`.
fn line_at(source: &[u8], at: usize) -> Option<(usize, usize)> {
    let at = at.min(source.len());
    let start = source[..at]
        .iter()
        .rposition(|b| *b == b'\n')
        .map_or(0, |i| i + 1);
    let end = source[at..]
        .iter()
        .position(|b| *b == b'\n')
        .map_or(source.len(), |i| at + i);
    let end = if source[..end].ends_with(b"\r") {
        end - 1
    } else {
        end
    };
    (end > start).then_some((start, end))
}

// ---------------------------------------------------------------------------
// SQL: comments, strings and dollar-quoted bodies are blanked, then tokens.

#[derive(Clone, Debug, PartialEq, Eq)]
enum Token {
    /// An unquoted word, lowercased.
    Word(String),
    /// A quoted identifier, as written.
    Quoted(String),
    /// A `${…}` substitution of a tagged template.
    Hole,
    Punct(u8),
}

/// SQL text as at most `limit` tokens (and whether it was cut there). U+0001
/// marks a substitution.
fn tokens(sql: &str, limit: usize) -> (Vec<Token>, bool) {
    let bytes = sql.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if out.len() >= limit {
            return (out, true);
        }
        let c = bytes[i];
        match c {
            b'-' if bytes.get(i + 1) == Some(&b'-') => {
                while i < bytes.len() && bytes[i] != b'\n' {
                    i += 1;
                }
            }
            b'/' if bytes.get(i + 1) == Some(&b'*') => {
                // PostgreSQL comments nest.
                let mut depth = 0usize;
                while i < bytes.len() {
                    if bytes[i..].starts_with(b"/*") {
                        depth += 1;
                        i += 2;
                    } else if bytes[i..].starts_with(b"*/") {
                        depth -= 1;
                        i += 2;
                        if depth == 0 {
                            break;
                        }
                    } else {
                        i += 1;
                    }
                }
            }
            b'\'' => {
                // `E'…'` takes backslash escapes.
                let escapes = i > 0
                    && matches!(bytes[i - 1], b'E' | b'e')
                    && (i < 2 || !(bytes[i - 2].is_ascii_alphanumeric() || bytes[i - 2] == b'_'));
                if escapes {
                    out.pop_if(|t| matches!(t, Token::Word(w) if w == "e"));
                }
                i += 1;
                while i < bytes.len() {
                    if escapes && bytes[i] == b'\\' {
                        i += 2;
                        continue;
                    }
                    if bytes[i] == b'\'' {
                        if bytes.get(i + 1) == Some(&b'\'') {
                            i += 2;
                            continue;
                        }
                        break;
                    }
                    i += 1;
                }
                i += 1;
            }
            b'$' => {
                // A dollar-quoted body: `$$ … $$` or `$tag$ … $tag$`.
                let tag_end = bytes[i + 1..]
                    .iter()
                    .position(|b| !(b.is_ascii_alphanumeric() || *b == b'_'))
                    .map(|p| i + 1 + p);
                match tag_end {
                    Some(end) if bytes[end] == b'$' => {
                        let tag = &bytes[i..=end];
                        i = bytes[end + 1..]
                            .windows(tag.len())
                            .position(|w| w == tag)
                            .map_or(bytes.len(), |p| end + 1 + p + tag.len());
                    }
                    _ => i += 1,
                }
            }
            b'"' => {
                let end = bytes[i + 1..]
                    .iter()
                    .position(|b| *b == b'"')
                    .map_or(bytes.len(), |p| i + 1 + p);
                out.push(Token::Quoted(
                    String::from_utf8_lossy(&bytes[i + 1..end.min(bytes.len())]).into_owned(),
                ));
                i = end + 1;
            }
            0x01 => {
                out.push(Token::Hole);
                i += 1;
            }
            c if c.is_ascii_alphabetic() || c == b'_' => {
                let end = bytes[i..]
                    .iter()
                    .position(|b| !(b.is_ascii_alphanumeric() || *b == b'_' || *b == b'$'))
                    .map_or(bytes.len(), |p| i + p);
                out.push(Token::Word(sql[i..end].to_ascii_lowercase()));
                i = end;
            }
            b'.' | b'(' | b')' | b',' | b';' | b'*' => {
                out.push(Token::Punct(c));
                i += 1;
            }
            _ => i += 1,
        }
    }
    (out, false)
}

fn word(tokens: &[Token], at: usize, w: &str) -> bool {
    matches!(tokens.get(at), Some(Token::Word(x)) if x == w)
}

/// A relation name at `at`: `name` or `schema.name`, with `public.` dropped.
/// Returns the name, the index after it, and whether a substitution stands in
/// for it (a computed name).
fn name_at(tokens: &[Token], at: usize) -> (Option<String>, usize, bool) {
    let part = |t: Option<&Token>| match t {
        Some(Token::Word(w)) => Some(w.clone()),
        Some(Token::Quoted(q)) => Some(q.clone()),
        _ => None,
    };
    if matches!(tokens.get(at), Some(Token::Hole)) {
        return (None, at + 1, true);
    }
    let Some(first) = part(tokens.get(at)) else {
        return (None, at, false);
    };
    if tokens.get(at + 1) == Some(&Token::Punct(b'.')) {
        if matches!(tokens.get(at + 2), Some(Token::Hole)) {
            return (None, at + 3, true);
        }
        if let Some(second) = part(tokens.get(at + 2)) {
            let name = if first == "public" {
                second
            } else {
                format!("{first}.{second}")
            };
            return (Some(name), at + 3, false);
        }
    }
    (Some(first), at + 1, false)
}

/// Words that can't be a relation name after `from`/`join`.
const NOT_NAMES: [&str; 8] = [
    "select",
    "lateral",
    "only",
    "unnest",
    "values",
    "generate_series",
    "jsonb_to_recordset",
    "json_to_recordset",
];

/// A statement's relation references: (name, write) pairs, and whether a
/// substitution stands where a name would (a computed table).
fn references(sql: &str) -> (Vec<(String, bool)>, bool) {
    let (t, _) = tokens(sql, MAX_TOKENS);
    // Common table expressions are not tables.
    let mut ctes: BTreeSet<String> = BTreeSet::new();
    for i in 0..t.len() {
        if word(&t, i, "as") && t.get(i + 1) == Some(&Token::Punct(b'('))
            || word(&t, i, "as") && (word(&t, i + 1, "materialized") || word(&t, i + 1, "not"))
        {
            // `name as (`, `name (cols) as (`
            let mut j = i;
            if j > 0 && t[j - 1] == Token::Punct(b')') {
                // Skip a column list back to its `(`.
                let mut depth = 0usize;
                let stop = j.saturating_sub(256);
                while j > stop {
                    j -= 1;
                    match t[j] {
                        Token::Punct(b')') => depth += 1,
                        Token::Punct(b'(') => {
                            depth -= 1;
                            if depth == 0 {
                                break;
                            }
                        }
                        _ => {}
                    }
                }
            }
            if let Some(Token::Word(w) | Token::Quoted(w)) = j.checked_sub(1).and_then(|k| t.get(k))
            {
                let before = j.checked_sub(2).and_then(|k| t.get(k));
                if matches!(before, Some(Token::Word(x)) if x == "with" || x == "recursive")
                    || before == Some(&Token::Punct(b','))
                {
                    ctes.insert(w.clone());
                }
            }
        }
    }
    let mut found = Vec::new();
    let mut computed = false;
    let mut i = 0;
    while i < t.len() {
        let (at, write) = if word(&t, i, "insert") && word(&t, i + 1, "into")
            || word(&t, i, "merge") && word(&t, i + 1, "into")
            || word(&t, i, "delete") && word(&t, i + 1, "from")
        {
            (i + 2, true)
        } else if word(&t, i, "update")
            && !(i > 0
                && (word(&t, i - 1, "do")
                    || word(&t, i - 1, "for")
                    || word(&t, i - 1, "key")
                    || word(&t, i - 1, "no")))
        {
            (i + 1 + usize::from(word(&t, i + 1, "only")), true)
        } else if word(&t, i, "truncate") {
            (i + 1 + usize::from(word(&t, i + 1, "table")), true)
        } else if (word(&t, i, "from") || word(&t, i, "join") || word(&t, i, "using"))
            // `extract(epoch from x)`, `substring(s from 2)`, `is distinct from x`
            && !(i >= 2
                && t[i - 2] == Token::Punct(b'(')
                && matches!(&t[i - 1], Token::Word(w) if !matches!(w.as_str(), "select" | "distinct" | "all")))
            && !(i >= 1 && word(&t, i - 1, "distinct"))
        {
            (i + 1 + usize::from(word(&t, i + 1, "only")), false)
        } else {
            i += 1;
            continue;
        };
        if matches!(t.get(at), Some(Token::Word(w)) if NOT_NAMES.contains(&w.as_str())) {
            i = at;
            continue;
        }
        let (name, next, hole) = name_at(&t, at);
        computed |= hole;
        if let Some(name) = name.filter(|n| !ctes.contains(n)) {
            // A function call (`from jsonb_each(x)`) is not a relation; a write's
            // `(` opens its column list (`insert into t (a, b)`).
            if write || t.get(next) != Some(&Token::Punct(b'(')) {
                found.push((name, write));
            }
        }
        i = next.max(i + 1);
    }
    (found, computed)
}

/// The tables (and views) migrations create, in order, after drops and renames.
#[derive(Default)]
struct Schema {
    /// Creation order → table, and table → its order.
    order: BTreeMap<u64, String>,
    index: BTreeMap<String, u64>,
    next: u64,
    views: BTreeSet<String>,
    /// A migration was longer than the tokens read.
    cut: bool,
}

impl Schema {
    fn tables(&self) -> Vec<&str> {
        self.order.values().map(String::as_str).collect()
    }

    fn create(&mut self, name: String) {
        if !self.index.contains_key(&name) && self.index.len() < MAX_TABLES {
            self.order.insert(self.next, name.clone());
            self.index.insert(name, self.next);
            self.next += 1;
        }
    }

    fn drop_table(&mut self, name: &str) {
        if let Some(at) = self.index.remove(name) {
            self.order.remove(&at);
        }
    }

    fn rename(&mut self, old: &str, new: String) {
        if self.index.contains_key(&new) {
            return;
        }
        if let Some(at) = self.index.remove(old) {
            self.order.insert(at, new.clone());
            self.index.insert(new, at);
        }
    }

    fn apply(&mut self, sql: &str) {
        let (t, cut) = tokens(sql, MAX_MIGRATION_TOKENS);
        self.cut |= cut;
        let mut i = 0;
        while i < t.len() {
            if word(&t, i, "create") {
                let mut j = i + 1;
                if word(&t, j, "or") && word(&t, j + 1, "replace") {
                    j += 2;
                }
                let mut temporary = false;
                while let Some(Token::Word(w)) = t.get(j) {
                    match w.as_str() {
                        "global" | "local" => j += 1,
                        "temp" | "temporary" => {
                            temporary = true;
                            j += 1
                        }
                        "unlogged" | "recursive" | "materialized" => j += 1,
                        _ => break,
                    }
                }
                let view = word(&t, j, "view");
                if word(&t, j, "table") || view {
                    j += 1;
                    if word(&t, j, "if") && word(&t, j + 1, "not") && word(&t, j + 2, "exists") {
                        j += 3;
                    }
                    let (name, next, _) = name_at(&t, j);
                    if let Some(name) = name.filter(|_| !temporary) {
                        if view {
                            self.views.insert(name);
                        } else {
                            self.create(name);
                        }
                    }
                    i = next.max(i + 1);
                    continue;
                }
            } else if word(&t, i, "drop") && (word(&t, i + 1, "table") || word(&t, i + 1, "view")) {
                let mut j = i + 2;
                if word(&t, j, "if") && word(&t, j + 1, "exists") {
                    j += 2;
                }
                loop {
                    let (name, next, _) = name_at(&t, j);
                    if let Some(name) = name {
                        self.drop_table(&name);
                        self.views.remove(&name);
                    }
                    if t.get(next) == Some(&Token::Punct(b',')) {
                        j = next + 1;
                    } else {
                        i = next.max(i + 1);
                        break;
                    }
                }
                continue;
            } else if word(&t, i, "alter") && word(&t, i + 1, "table") {
                let mut j = i + 2;
                if word(&t, j, "if") && word(&t, j + 1, "exists") {
                    j += 2;
                }
                if word(&t, j, "only") {
                    j += 1;
                }
                let (name, next, _) = name_at(&t, j);
                if let (Some(old), true, true) =
                    (name, word(&t, next, "rename"), word(&t, next + 1, "to"))
                {
                    let (new, after, _) = name_at(&t, next + 2);
                    if let Some(new) = new {
                        let new = match old.split_once('.') {
                            Some((schema, _)) if !new.contains('.') => format!("{schema}.{new}"),
                            _ => new,
                        };
                        self.rename(&old, new);
                    }
                    i = after.max(i + 1);
                    continue;
                }
            }
            i += 1;
        }
    }

    fn knows(&self, name: &str) -> bool {
        self.views.contains(name) || self.index.contains_key(name)
    }
}

// ---------------------------------------------------------------------------
// Bindings in one script.

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum Want {
    /// `Deno.env.get("SUPABASE_DB_URL")`.
    DbUrl,
    /// `Deno.env.get("SUPABASE_URL")`.
    ApiUrl,
    /// A postgres.js client on the project's database.
    Postgres,
    /// A supabase-js client of the project.
    Client,
}

#[derive(Clone, Copy)]
enum Decl<'t> {
    Var(Option<Node<'t>>),
    Param {
        function: Node<'t>,
        index: usize,
        default: Option<Node<'t>>,
    },
    Function(Node<'t>),
    /// A module-level import binding.
    Import,
    /// Declared in a form the resolver doesn't follow (a pattern, `var`, a loop).
    Unknown,
}

struct Script<'t> {
    source: &'t [u8],
    /// Resolution work done, and the most this script may do.
    steps: std::cell::Cell<usize>,
    limit: usize,
    /// postgres.js's default import, and supabase-js's `createClient`, by local name.
    postgres: Option<String>,
    create_client: Option<String>,
    /// Names assigned or declared with `var` anywhere: their bindings aren't followed.
    rebound: BTreeSet<String>,
    /// Every identifier (and shorthand property, which also uses a binding), by
    /// name, for call-site searches.
    identifiers: BTreeMap<String, Vec<Node<'t>>>,
    calls: Vec<Node<'t>>,
    /// Each scope's declarations, indexed once (a name declared twice is
    /// `Unknown`), so a lookup costs the scope's depth, not its size.
    scopes: std::cell::RefCell<
        std::collections::HashMap<usize, std::rc::Rc<BTreeMap<String, Decl<'t>>>>,
    >,
    /// Resolved values: (declaration kind, node, index, want) → result.
    memo: std::collections::HashMap<(u8, usize, usize, Want), bool>,
}

/// Scopes the resolver indexes: blocks, functions, and the declaring parts of
/// loops and `catch`.
fn scope_kind(kind: &str) -> bool {
    FUNCTION_KINDS.contains(&kind)
        || matches!(
            kind,
            "statement_block"
                | "program"
                | "switch_body"
                | "for_statement"
                | "for_in_statement"
                | "catch_clause"
        )
}

fn named<'t>(node: Node<'t>) -> Vec<Node<'t>> {
    let mut cursor = node.walk();
    node.named_children(&mut cursor)
        .filter(|n| n.kind() != "comment")
        .collect()
}

impl<'t> Script<'t> {
    fn text(&self, node: Node) -> &'t str {
        std::str::from_utf8(&self.source[node.byte_range()]).unwrap_or("")
    }

    fn string(&self, node: Node) -> Option<&'t str> {
        if node.kind() != "string" {
            return None;
        }
        let text = self.text(node);
        let inner = text.get(1..text.len().checked_sub(1)?)?;
        (!inner.contains('\\')).then_some(inner)
    }

    fn tick(&self, depth: usize) -> bool {
        self.charge(1) && depth <= MAX_DEPTH
    }

    /// Charges resolution work; false once the script's work is spent.
    fn charge(&self, work: usize) -> bool {
        self.steps.set(self.steps.get().saturating_add(work));
        self.steps.get() <= self.limit
    }

    /// The declaration of `name` that a use at `at` sees: the nearest enclosing
    /// scope that declares it.
    fn declaration(&self, at: Node<'t>, name: &str) -> Option<Decl<'t>> {
        let mut scope = at.parent();
        while let Some(node) = scope {
            if !self.charge(1) {
                return Some(Decl::Unknown);
            }
            if scope_kind(node.kind()) {
                match self.index(node) {
                    Some(index) => {
                        if let Some(found) = index.get(name) {
                            return Some(*found);
                        }
                    }
                    None => return Some(Decl::Unknown),
                }
            }
            scope = node.parent();
        }
        None
    }

    /// A scope's declarations, built once and charged by its size; None when the
    /// work ran out.
    fn index(&self, node: Node<'t>) -> Option<std::rc::Rc<BTreeMap<String, Decl<'t>>>> {
        if let Some(index) = self.scopes.borrow().get(&node.id()) {
            return Some(index.clone());
        }
        let mut index: BTreeMap<String, Decl<'t>> = BTreeMap::new();
        let add = |index: &mut BTreeMap<String, Decl<'t>>, name: String, decl: Decl<'t>| {
            match index.get(&name) {
                // Declared twice in one scope: not followed.
                Some(_) => {
                    index.insert(name, Decl::Unknown);
                }
                None => {
                    index.insert(name, decl);
                }
            }
        };
        let kind = node.kind();
        if FUNCTION_KINDS.contains(&kind) {
            // A function or generator expression's own name is in its scope.
            if !matches!(
                kind,
                "method_definition" | "function_declaration" | "generator_function_declaration"
            ) {
                if let Some(own) = node.child_by_field_name("name") {
                    add(&mut index, self.text(own).to_owned(), Decl::Function(node));
                }
            }
            let params: Vec<Node> = match node.child_by_field_name("parameters") {
                Some(list) => named(list),
                None => node.child_by_field_name("parameter").into_iter().collect(),
            };
            if !self.charge(params.len()) {
                return None;
            }
            for (position, param) in params.iter().enumerate() {
                let (pattern, default) = match param.kind() {
                    "required_parameter" | "optional_parameter" => (
                        param.child_by_field_name("pattern"),
                        param.child_by_field_name("value"),
                    ),
                    "assignment_pattern" => (
                        param.child_by_field_name("left"),
                        param.child_by_field_name("right"),
                    ),
                    _ => (Some(*param), None),
                };
                let Some(pattern) = pattern else { continue };
                if pattern.kind() == "identifier" {
                    add(
                        &mut index,
                        self.text(pattern).to_owned(),
                        Decl::Param {
                            function: node,
                            index: position,
                            default,
                        },
                    );
                } else {
                    for name in self.pattern_names(pattern)? {
                        add(&mut index, name, Decl::Unknown);
                    }
                }
            }
        } else if matches!(kind, "for_statement" | "for_in_statement" | "catch_clause") {
            for part in ["initializer", "left", "parameter"]
                .iter()
                .filter_map(|f| node.child_by_field_name(f))
            {
                for name in self.pattern_names(part)? {
                    add(&mut index, name, Decl::Unknown);
                }
            }
        } else {
            // Statements: a block's, or every case's of a `switch` (one scope).
            let mut statements = Vec::new();
            for child in named(node) {
                if matches!(child.kind(), "switch_case" | "switch_default") {
                    let value = child.child_by_field_name("value").map(|v| v.id());
                    statements.extend(named(child).into_iter().filter(|n| Some(n.id()) != value));
                } else {
                    statements.push(child);
                }
            }
            if !self.charge(statements.len()) {
                return None;
            }
            for statement in statements {
                let statement = if statement.kind() == "export_statement" {
                    match statement.child_by_field_name("declaration") {
                        Some(d) => d,
                        None => continue,
                    }
                } else {
                    statement
                };
                match statement.kind() {
                    "lexical_declaration" | "variable_declaration" => {
                        let declarators: Vec<Node> = named(statement)
                            .into_iter()
                            .filter(|d| d.kind() == "variable_declarator")
                            .collect();
                        if !self.charge(declarators.len()) {
                            return None;
                        }
                        for declarator in declarators {
                            let Some(target) = declarator.child_by_field_name("name") else {
                                continue;
                            };
                            if target.kind() == "identifier" {
                                add(
                                    &mut index,
                                    self.text(target).to_owned(),
                                    Decl::Var(declarator.child_by_field_name("value")),
                                );
                            } else {
                                for name in self.pattern_names(target)? {
                                    add(&mut index, name, Decl::Unknown);
                                }
                            }
                        }
                    }
                    "function_declaration" | "generator_function_declaration" => {
                        if let Some(name) = statement.child_by_field_name("name") {
                            add(
                                &mut index,
                                self.text(name).to_owned(),
                                Decl::Function(statement),
                            );
                        }
                    }
                    "class_declaration" => {
                        if let Some(name) = statement.child_by_field_name("name") {
                            add(&mut index, self.text(name).to_owned(), Decl::Unknown);
                        }
                    }
                    "import_statement" => {
                        if let Some(clause) = named(statement)
                            .into_iter()
                            .find(|n| n.kind() == "import_clause")
                        {
                            for name in self.pattern_names(clause)? {
                                add(&mut index, name, Decl::Import);
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
        let index = std::rc::Rc::new(index);
        self.scopes.borrow_mut().insert(node.id(), index.clone());
        Some(index)
    }

    /// The names a pattern binds (identifiers at any depth, shorthand properties);
    /// None when the work ran out.
    fn pattern_names(&self, node: Node) -> Option<Vec<String>> {
        let mut names = Vec::new();
        let mut stack = vec![node];
        while let Some(n) = stack.pop() {
            if !self.charge(1) {
                return None;
            }
            if matches!(
                n.kind(),
                "identifier" | "shorthand_property_identifier_pattern"
            ) {
                names.push(self.text(n).to_owned());
            }
            // An object pattern's keys aren't bindings, its values are.
            if n.kind() == "pair_pattern" {
                if let Some(value) = n.child_by_field_name("value") {
                    stack.push(value);
                }
                continue;
            }
            stack.extend(named(n));
        }
        Some(names)
    }

    /// Whether `node`'s value is what `want` asks for.
    fn is(&mut self, node: Node<'t>, want: Want, depth: usize) -> bool {
        if !self.tick(depth) {
            return false;
        }
        match node.kind() {
            "parenthesized_expression"
            | "non_null_expression"
            | "as_expression"
            | "satisfies_expression"
            | "await_expression"
            | "type_assertion" => match named(node).first() {
                Some(inner) => self.is(*inner, want, depth + 1),
                None => false,
            },
            "binary_expression" if matches!(want, Want::DbUrl | Want::ApiUrl) => {
                let operator = node.child_by_field_name("operator").map(|o| self.text(o));
                let (Some(left), Some(right)) = (
                    node.child_by_field_name("left"),
                    node.child_by_field_name("right"),
                ) else {
                    return false;
                };
                // `?? ""`: an unset variable gives no other database.
                matches!(operator, Some("??" | "||"))
                    && right.kind() == "string"
                    && self.string(right) == Some("")
                    && self.is(left, want, depth + 1)
            }
            "identifier" => {
                let name = self.text(node);
                if self.rebound.contains(name) {
                    return false;
                }
                let decl = self.declaration(node, name);
                let key = match decl {
                    Some(Decl::Var(Some(value))) => (0u8, value.id(), 0, want),
                    Some(Decl::Param {
                        function, index, ..
                    }) => (1u8, function.id(), index, want),
                    _ => return false,
                };
                if let Some(known) = self.memo.get(&key) {
                    return *known;
                }
                // A cycle (`const a = b, b = a`) resolves to false.
                self.memo.insert(key, false);
                let result = match decl {
                    Some(Decl::Var(Some(value))) => self.is(value, want, depth + 1),
                    Some(Decl::Param {
                        function,
                        index,
                        default,
                    }) => self.param(function, index, default, want, depth + 1),
                    _ => false,
                };
                // A false from spent work isn't remembered as a finding.
                if result || self.steps.get() <= self.limit {
                    self.memo.insert(key, result);
                } else {
                    self.memo.remove(&key);
                }
                result
            }
            "call_expression" => {
                let (Some(callee), Some(arguments)) = (
                    node.child_by_field_name("function"),
                    node.child_by_field_name("arguments"),
                ) else {
                    return false;
                };
                if arguments.kind() != "arguments" {
                    return false;
                }
                let args = named(arguments);
                match want {
                    Want::DbUrl | Want::ApiUrl => {
                        let key = if want == Want::DbUrl {
                            "SUPABASE_DB_URL"
                        } else {
                            "SUPABASE_URL"
                        };
                        self.env_get(callee, &args) == Some(key)
                            || self.returns(callee, want, depth)
                    }
                    Want::Postgres | Want::Client => {
                        let import = if want == Want::Postgres {
                            &self.postgres
                        } else {
                            &self.create_client
                        };
                        if callee.kind() == "identifier"
                            && import.as_deref() == Some(self.text(callee))
                        {
                            let name = self.text(callee).to_owned();
                            let imported =
                                matches!(self.declaration(callee, &name), Some(Decl::Import));
                            let url = if want == Want::Postgres {
                                Want::DbUrl
                            } else {
                                Want::ApiUrl
                            };
                            // Options may point the client elsewhere: only a literal
                            // object without connection keys keeps the URL's database.
                            let options_ok = want != Want::Postgres
                                || args
                                    .get(1)
                                    .is_none_or(|options| self.keeps_database(*options));
                            return imported
                                && args.len() <= 2
                                && options_ok
                                && args.first().is_some_and(|a| self.is(*a, url, depth + 1));
                        }
                        // `sql.reserve()` is a connection of the same client.
                        if want == Want::Postgres && callee.kind() == "member_expression" {
                            let property =
                                callee.child_by_field_name("property").map(|p| self.text(p));
                            if property == Some("reserve") {
                                return callee
                                    .child_by_field_name("object")
                                    .is_some_and(|o| self.is(o, want, depth + 1));
                            }
                        }
                        self.returns(callee, want, depth)
                    }
                }
            }
            _ => false,
        }
    }

    /// A literal options object that doesn't change where postgres.js connects.
    fn keeps_database(&self, options: Node<'t>) -> bool {
        if options.kind() != "object" {
            return false;
        }
        named(options).into_iter().all(|member| {
            let key = match member.kind() {
                "pair" => member
                    .child_by_field_name("key")
                    .map(|k| self.string(k).unwrap_or_else(|| self.text(k)).to_owned()),
                "shorthand_property_identifier" => Some(self.text(member).to_owned()),
                _ => None,
            };
            key.is_some_and(|key| {
                !matches!(
                    key.as_str(),
                    "host" | "hostname" | "port" | "path" | "database" | "db" | "socket"
                )
            })
        })
    }

    /// `Deno.env.get("<literal>")`: the literal.
    fn env_get(&self, callee: Node<'t>, args: &[Node<'t>]) -> Option<&'t str> {
        if callee.kind() != "member_expression" || args.len() != 1 {
            return None;
        }
        let property = callee.child_by_field_name("property")?;
        let env = callee.child_by_field_name("object")?;
        if self.text(property) != "get" || env.kind() != "member_expression" {
            return None;
        }
        let deno = env.child_by_field_name("object")?;
        let field = env.child_by_field_name("property")?;
        let global = deno.kind() == "identifier"
            && self.text(deno) == "Deno"
            && self.declaration(deno, "Deno").is_none();
        (global && self.text(field) == "env")
            .then(|| self.string(args[0]))
            .flatten()
    }

    /// A call of a local function whose every return gives `want`.
    fn returns(&mut self, callee: Node<'t>, want: Want, depth: usize) -> bool {
        if callee.kind() != "identifier" {
            return false;
        }
        let name = self.text(callee);
        if self.rebound.contains(name) {
            return false;
        }
        let function = match self.declaration(callee, name) {
            Some(Decl::Function(f)) => f,
            Some(Decl::Var(Some(v))) if FUNCTION_KINDS.contains(&v.kind()) => v,
            _ => return false,
        };
        let Some(body) = function.child_by_field_name("body") else {
            return false;
        };
        if body.kind() != "statement_block" {
            return self.is(body, want, depth + 1);
        }
        // Every `return` of the function's own body (not of nested functions).
        let mut results = Vec::new();
        let mut stack = vec![body];
        while let Some(n) = stack.pop() {
            if !self.tick(depth) {
                return false;
            }
            for child in named(n) {
                if FUNCTION_KINDS.contains(&child.kind()) || child.kind() == "class_declaration" {
                    continue;
                }
                if child.kind() == "return_statement" {
                    results.push(named(child).first().copied());
                } else {
                    stack.push(child);
                }
            }
        }
        !results.is_empty()
            && results
                .into_iter()
                .all(|r| r.is_some_and(|value| self.is(value, want, depth + 1)))
    }

    /// A parameter is `want` when the function is a `sql.begin` callback (a
    /// transaction of that client), or when the function is named, not exported,
    /// only ever called, and every call gives `want` there.
    fn param(
        &mut self,
        function: Node<'t>,
        index: usize,
        default: Option<Node<'t>>,
        want: Want,
        depth: usize,
    ) -> bool {
        if let Some(arguments) = function.parent().filter(|p| p.kind() == "arguments") {
            let call = arguments.parent().filter(|c| c.kind() == "call_expression");
            let callee = call.and_then(|c| c.child_by_field_name("function"));
            if let Some(callee) = callee.filter(|c| c.kind() == "member_expression") {
                let property = callee.child_by_field_name("property").map(|p| self.text(p));
                let object = callee.child_by_field_name("object");
                return want == Want::Postgres
                    && index == 0
                    && property == Some("begin")
                    && object.is_some_and(|o| self.is(o, want, depth + 1));
            }
            return false;
        }
        let (name, declared) = match function.kind() {
            "function_declaration" => (function.child_by_field_name("name"), function.parent()),
            _ => {
                let declarator = function
                    .parent()
                    .filter(|p| p.kind() == "variable_declarator");
                (
                    declarator.and_then(|d| d.child_by_field_name("name")),
                    declarator.and_then(|d| d.parent()),
                )
            }
        };
        let Some(name) = name.filter(|n| n.kind() == "identifier") else {
            return false;
        };
        let name = self.text(name);
        // An exported function has callers elsewhere.
        if declared.is_some_and(|d| {
            d.kind() == "export_statement"
                || d.parent().is_some_and(|p| p.kind() == "export_statement")
        }) || self.rebound.contains(name)
        {
            return false;
        }
        let count = self.identifiers.get(name).map_or(0, Vec::len);
        let mut calls = 0;
        for position in 0..count {
            if !self.tick(depth) {
                return false;
            }
            let used = self.identifiers[name][position];
            let Some(parent) = used.parent() else {
                return false;
            };
            // The declaration's own name.
            if parent.id() == function.id()
                || parent.kind() == "variable_declarator"
                    && parent
                        .child_by_field_name("value")
                        .is_some_and(|v| v.id() == function.id())
            {
                continue;
            }
            let same = match self.declaration(used, name) {
                Some(Decl::Function(f)) => f.id() == function.id(),
                Some(Decl::Var(Some(v))) => v.id() == function.id(),
                _ => false,
            };
            if !same {
                continue;
            }
            let is_callee = parent.kind() == "call_expression"
                && parent
                    .child_by_field_name("function")
                    .is_some_and(|f| f.id() == used.id());
            if !is_callee {
                return false;
            }
            let Some(arguments) = parent
                .child_by_field_name("arguments")
                .filter(|a| a.kind() == "arguments")
            else {
                return false;
            };
            let args = named(arguments);
            let given = match args.get(index) {
                Some(arg) if arg.kind() != "spread_element" => self.is(*arg, want, depth + 1),
                Some(_) => false,
                None => default.is_some_and(|d| self.is(d, want, depth + 1)),
            };
            if !given
                || args
                    .iter()
                    .take(index)
                    .any(|a| a.kind() == "spread_element")
            {
                return false;
            }
            calls += 1;
        }
        calls > 0
    }
}

/// What one function's scripts do to the datastore.
/// A cited line: (path, span).
type Cited = (Vec<u8>, Option<(usize, usize)>);

#[derive(Default)]
struct Access {
    /// The tables read and written, with the statements' cites.
    reads: BTreeSet<String>,
    writes: BTreeSet<String>,
    /// Each statement's cite and its own tables.
    read_cites: Vec<(Cited, String)>,
    write_cites: Vec<(Cited, String)>,
    read_count: u64,
    write_count: u64,
    computed: u64,
    undeclared: u64,
    unproven: u64,
    opaque: u64,
    unread: u64,
    /// Scripts whose resolution work ran out (their claims are still proven).
    over_budget: u64,
}

/// Reads one script's database use into `access`, spending at most `budget`
/// of the run's resolution work (what it spent is subtracted).
fn script(path: &[u8], source: &[u8], schema: &Schema, access: &mut Access, budget: &mut usize) {
    if source.len() > MAX_SOURCE {
        access.unread += 1;
        return;
    }
    if *budget == 0 {
        access.over_budget += 1;
        return;
    }
    let language: tree_sitter::Language = match extension(path) {
        Some("ts" | "mts") => tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
        Some("tsx") => tree_sitter_typescript::LANGUAGE_TSX.into(),
        _ => tree_sitter_javascript::LANGUAGE.into(),
    };
    let mut parser = tree_sitter::Parser::new();
    if parser.set_language(&language).is_err() {
        return;
    }
    let Some(tree) = atlas_syntax::stall::parse_whole(&mut parser, source) else {
        access.unread += 1;
        return;
    };
    let mut s = Script {
        source,
        steps: std::cell::Cell::new(0),
        limit: MAX_STEPS.min(*budget),
        postgres: None,
        create_client: None,
        rebound: BTreeSet::new(),
        identifiers: BTreeMap::new(),
        calls: Vec::new(),
        scopes: Default::default(),
        memo: Default::default(),
    };
    // One pass: imports, identifiers, calls, assignments and `var`s.
    let mut cursor = tree.walk();
    let mut nodes = 0usize;
    loop {
        let node = cursor.node();
        nodes += 1;
        if nodes > MAX_NODES {
            access.unread += 1;
            return;
        }
        match node.kind() {
            // `{ run }` uses the binding `run` too.
            "identifier" | "shorthand_property_identifier" => s
                .identifiers
                .entry(s.text(node).to_owned())
                .or_default()
                .push(node),
            "call_expression" => s.calls.push(node),
            "assignment_expression" | "augmented_assignment_expression" => {
                // `x = …`, and destructuring: `[x] = …`, `({ x } = …)`.
                if let Some(left) = node.child_by_field_name("left") {
                    for name in s.pattern_names(left).unwrap_or_default() {
                        s.rebound.insert(name);
                    }
                }
            }
            // `for (x of …)` without a declaration assigns `x`; so does `var`.
            "for_in_statement"
                if node
                    .child_by_field_name("kind")
                    .is_none_or(|k| s.text(k) == "var") =>
            {
                if let Some(left) = node.child_by_field_name("left") {
                    for name in s.pattern_names(left).unwrap_or_default() {
                        s.rebound.insert(name);
                    }
                }
            }
            "update_expression" => {
                if let Some(arg) = node
                    .child_by_field_name("argument")
                    .filter(|l| l.kind() == "identifier")
                {
                    s.rebound.insert(s.text(arg).to_owned());
                }
            }
            "variable_declaration" => {
                for declarator in named(node) {
                    if let Some(n) = declarator
                        .child_by_field_name("name")
                        .filter(|n| n.kind() == "identifier")
                    {
                        s.rebound.insert(s.text(n).to_owned());
                    }
                }
            }
            "import_statement" if node.parent().is_some_and(|p| p.kind() == "program") => {
                let spec = node
                    .child_by_field_name("source")
                    .and_then(|n| s.string(n))
                    .unwrap_or("");
                let clause = named(node)
                    .into_iter()
                    .find(|n| n.kind() == "import_clause");
                let postgres = spec == "npm:postgres" || spec.starts_with("npm:postgres@");
                let client = [
                    "npm:@supabase/supabase-js",
                    "jsr:@supabase/supabase-js",
                    "https://esm.sh/@supabase/supabase-js",
                ]
                .iter()
                .any(|p| {
                    spec == *p
                        || spec
                            .strip_prefix(p)
                            .is_some_and(|rest| rest.starts_with('@'))
                });
                if let Some(clause) = clause {
                    for part in named(clause) {
                        match part.kind() {
                            "identifier" if postgres => s.postgres = Some(s.text(part).to_owned()),
                            "named_imports" if client => {
                                for specifier in named(part) {
                                    let imported =
                                        specifier.child_by_field_name("name").map(|n| s.text(n));
                                    let local = specifier
                                        .child_by_field_name("alias")
                                        .or(specifier.child_by_field_name("name"));
                                    if imported == Some("createClient") {
                                        s.create_client = local.map(|l| s.text(l).to_owned());
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                }
            }
            _ => {}
        }
        if cursor.goto_first_child() {
            continue;
        }
        loop {
            if cursor.goto_next_sibling() {
                break;
            }
            if !cursor.goto_parent() {
                break;
            }
        }
        if cursor.node().id() == tree.root_node().id() {
            break;
        }
    }
    if s.postgres.is_none() && s.create_client.is_none() {
        return;
    }
    let calls = s.calls.clone();
    for call in calls {
        // Out of work: the rest isn't analyzed (and isn't called unproven).
        if s.steps.get() > s.limit {
            break;
        }
        let (Some(callee), Some(arguments)) = (
            call.child_by_field_name("function"),
            call.child_by_field_name("arguments"),
        ) else {
            continue;
        };
        let cite = (path.to_vec(), line_at(source, call.start_byte()));
        if arguments.kind() == "template_string" {
            if s.postgres.is_none() {
                continue;
            }
            if !s.is(callee, Want::Postgres, 0) {
                // Only a local name is a client that might have been: `String.raw`
                // and an imported tag (`html`) are other templates. A false from
                // spent work isn't a finding.
                let local = callee.kind() == "identifier"
                    && !matches!(s.declaration(callee, s.text(callee)), Some(Decl::Import));
                if local && s.steps.get() <= s.limit {
                    access.unproven += 1;
                }
                continue;
            }
            // The statement, with each substitution as one placeholder.
            let mut sql = String::new();
            let mut at = arguments.start_byte() + 1;
            for part in named(arguments)
                .into_iter()
                .filter(|n| n.kind() == "template_substitution")
            {
                sql.push_str(&String::from_utf8_lossy(&source[at..part.start_byte()]));
                sql.push(' ');
                sql.push('\u{1}');
                sql.push(' ');
                at = part.end_byte();
            }
            sql.push_str(&String::from_utf8_lossy(
                &source[at..arguments.end_byte().saturating_sub(1).max(at)],
            ));
            let (found, computed) = references(&sql);
            if computed {
                access.computed += 1;
            }
            let known: Vec<&(String, bool)> =
                found.iter().filter(|(n, _)| schema.knows(n)).collect();
            if known.is_empty() {
                if !computed {
                    access.undeclared += 1;
                }
                continue;
            }
            let (mut read, mut write) = (BTreeSet::new(), BTreeSet::new());
            for (name, w) in known {
                if *w {
                    access.writes.insert(name.clone());
                    write.insert(name.as_str());
                } else {
                    access.reads.insert(name.clone());
                    read.insert(name.as_str());
                }
            }
            // Each statement's proof names its own tables.
            if !read.is_empty() {
                access.read_count += 1;
                if access.read_cites.len() < MAX_PROOF {
                    let tables: Vec<&str> = read.into_iter().collect();
                    access
                        .read_cites
                        .push((cite.clone(), listing(&tables, 200)));
                }
            }
            if !write.is_empty() {
                access.write_count += 1;
                if access.write_cites.len() < MAX_PROOF {
                    let tables: Vec<&str> = write.into_iter().collect();
                    access.write_cites.push((cite, listing(&tables, 200)));
                }
            }
            continue;
        }
        if callee.kind() != "member_expression" {
            continue;
        }
        let property = callee.child_by_field_name("property").map(|p| s.text(p));
        let Some(object) = callee.child_by_field_name("object") else {
            continue;
        };
        match property {
            Some("unsafe" | "file") if s.postgres.is_some() => {
                if s.is(object, Want::Postgres, 0) {
                    access.opaque += 1;
                }
            }
            Some("rpc") if s.create_client.is_some() => {
                if s.is(object, Want::Client, 0) {
                    access.opaque += 1;
                }
            }
            Some("from") if s.create_client.is_some() => {
                if !s.is(object, Want::Client, 0) {
                    continue;
                }
                let args = named(arguments);
                let Some(table) = args
                    .first()
                    .and_then(|a| s.string(*a))
                    .filter(|_| args.len() == 1)
                else {
                    access.computed += 1;
                    continue;
                };
                let table = table.strip_prefix("public.").unwrap_or(table).to_owned();
                // The operation: `.from("t").select(…)`, `.insert(…)`, …
                let operation = call
                    .parent()
                    .filter(|p| p.kind() == "member_expression")
                    .and_then(|m| m.child_by_field_name("property"))
                    .map(|p| s.text(p));
                let write = match operation {
                    Some("select") => false,
                    Some("insert" | "upsert" | "update" | "delete") => true,
                    _ => {
                        access.opaque += 1;
                        continue;
                    }
                };
                if !schema.knows(&table) {
                    access.undeclared += 1;
                    continue;
                }
                let (set, cites, count) = if write {
                    (
                        &mut access.writes,
                        &mut access.write_cites,
                        &mut access.write_count,
                    )
                } else {
                    (
                        &mut access.reads,
                        &mut access.read_cites,
                        &mut access.read_count,
                    )
                };
                set.insert(table.clone());
                *count += 1;
                if cites.len() < MAX_PROOF {
                    cites.push((cite, table));
                }
            }
            _ => {}
        }
    }
    let spent = s.steps.get();
    *budget = budget.saturating_sub(spent.min(s.limit));
    if spent > s.limit {
        access.over_budget += 1;
    }
}

/// A count with its noun: "1 statement", "3 statements".
fn count(n: u64, noun: &str) -> String {
    if n == 1 {
        format!("1 {noun}")
    } else {
        format!("{n} {noun}s")
    }
}

/// "a, b, c" while it fits, then "…".
fn listing(names: &[&str], room: usize) -> String {
    let mut out = String::new();
    for (i, name) in names.iter().enumerate() {
        let piece = if i == 0 {
            name.to_string()
        } else {
            format!(", {name}")
        };
        if out.len() + piece.len() > room {
            out.push_str(", …");
            break;
        }
        out.push_str(&piece);
    }
    out
}

pub fn declarations(inventory: &Inventory, budget: Budget) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    let mut declared = 0u64;
    let mut related = 0u64;
    let mut run_budget = MAX_RUN_STEPS;
    // Projects and their files, from the sorted inventory.
    let mut projects: BTreeMap<Vec<u8>, Vec<Vec<u8>>> = BTreeMap::new();
    for entry in &inventory.entries {
        if let Some(dir) = project_of(&entry.path) {
            projects.entry(dir).or_default().push(entry.path.clone());
        }
    }
    if projects.len() > MAX_PROJECTS {
        b.note(
            ADAPTER,
            "analysis_budget",
            format!("Only the first {MAX_PROJECTS} Supabase projects are shown."),
            None,
        );
    }
    for (dir, files) in projects.into_iter().take(MAX_PROJECTS) {
        let config_path = join(&dir, b"config.toml");
        let config = inventory.kept.get(&config_path);
        let has_config = files.contains(&config_path);
        let project_id = config
            .and_then(|c| std::str::from_utf8(c).ok())
            .and_then(|c| c.parse().ok())
            .and_then(|v: atlas_syntax::toml_io::Value| {
                v.get("project_id")
                    .and_then(|p| p.as_str())
                    .map(str::to_owned)
            })
            .filter(|p| !p.is_empty() && !p.contains(['$', '{']));
        if has_config && config.is_none() {
            b.note(
                ADAPTER,
                "excluded_input",
                "This Supabase configuration wasn't read, so the project's name isn't known."
                    .into(),
                Some(&config_path),
            );
        }
        let name = project_id.clone().unwrap_or_else(|| "Supabase".to_owned());
        // Migrations, in path (timestamp) order.
        let migrations_dir = join(&dir, b"migrations");
        let migrations: Vec<&Vec<u8>> = files
            .iter()
            .filter(|f| f.starts_with(&migrations_dir) && f.ends_with(b".sql"))
            .collect();
        let mut schema = Schema::default();
        let mut unread_migrations = 0u64;
        for path in &migrations {
            match inventory
                .kept
                .get(*path)
                .map(|s| String::from_utf8_lossy(s))
            {
                Some(sql) => schema.apply(&sql),
                None => unread_migrations += 1,
            }
        }
        // Functions: `functions/<name>/` with an `index` script.
        let functions_dir = join(&dir, b"functions");
        let mut functions: BTreeMap<Vec<u8>, Vec<&Vec<u8>>> = BTreeMap::new();
        for path in &files {
            let Some(rest) = path
                .strip_prefix(functions_dir.as_slice())
                .and_then(|r| r.strip_prefix(b"/"))
            else {
                continue;
            };
            let Some(slash) = rest.iter().position(|b| *b == b'/') else {
                continue;
            };
            let function = &rest[..slash];
            if function.starts_with(b"_") || function.starts_with(b".") {
                continue;
            }
            functions
                .entry(join(&functions_dir, function))
                .or_default()
                .push(path);
        }
        functions.retain(|folder, scripts| {
            scripts.iter().any(|p| {
                p.strip_prefix(folder.as_slice())
                    .and_then(|r| r.strip_prefix(b"/index."))
                    .is_some_and(|ext| SCRIPTS.iter().any(|e| ext == e.as_bytes()))
            })
        });
        if functions.is_empty() && migrations.is_empty() && !has_config {
            continue;
        }
        let context = record_id(ADAPTER, format!("project:{}", b64(&dir)));
        let input = if has_config {
            config_path.clone()
        } else {
            dir.clone()
        };
        if !b.context(
            ADAPTER,
            Context {
                id: context.clone(),
                kind: ContextKind::Supabase,
                name: text(&name, 256, "Supabase"),
                adapter: ADAPTER.into(),
                inputs: vec![encode_path(&input)],
                is_default: false,
                profiles: Vec::new(),
                parent_id: None,
                instantiated_by: None,
            },
        ) {
            continue;
        }
        // The application's declaration: config.toml's `project_id`, or the
        // first function or migration.
        let first = functions
            .keys()
            .next()
            .and_then(|f| {
                functions[f]
                    .iter()
                    .find(|p| {
                        p.strip_prefix(f.as_slice())
                            .is_some_and(|r| r.starts_with(b"/index."))
                    })
                    .copied()
            })
            .or(migrations.first().copied())
            .cloned();
        let cite: (Vec<u8>, Option<(usize, usize)>) = match (config, &first) {
            (Some(source), _) if project_id.is_some() => {
                let at = source
                    .windows(10)
                    .position(|w| w == b"project_id")
                    .unwrap_or(0);
                (config_path.clone(), line_at(source, at))
            }
            (_, Some(path)) => (
                path.clone(),
                inventory.kept.get(path).and_then(|s| line_at(s, 0)),
            ),
            _ => (config_path.clone(), None),
        };
        let app = record_id(ADAPTER, format!("app:{}", b64(&dir)));
        if !b.entity(
            ADAPTER,
            app.clone(),
            EntityKind::Application,
            text(&name, 256, "Supabase"),
            vec![encode_path(&dir)],
            (&cite.0, cite.1),
            Some(context.clone()),
            None,
        ) {
            continue;
        }
        declared += 1;
        b.occurrence(&app, &context);
        b.detail(
            &app,
            &format!(
                "Supabase project · {} · {}",
                count(functions.len() as u64, "edge function"),
                count(migrations.len() as u64, "migration")
            ),
        );
        // The database.
        let database =
            (!migrations.is_empty()).then(|| record_id(ADAPTER, format!("database:{}", b64(&dir))));
        if let Some(database) = &database {
            let first = migrations[0];
            let source = inventory.kept.get(first);
            if b.entity(
                ADAPTER,
                database.clone(),
                EntityKind::Datastore,
                "Postgres".into(),
                vec![encode_path(&migrations_dir)],
                (first, source.and_then(|s| line_at(s, 0))),
                Some(context.clone()),
                None,
            ) {
                declared += 1;
                let tables = schema.tables();
                let detail = if tables.is_empty() {
                    "Postgres · no tables found in the migrations".to_owned()
                } else {
                    let head = format!("Postgres · {}: ", count(tables.len() as u64, "table"));
                    format!("{head}{}", listing(&tables, 250 - head.len()))
                };
                b.detail(database, &detail);
                if b.relation(ADAPTER, Family::Contains, &app, database, None, Vec::new()) {
                    related += 1;
                }
                b.occurrence_under(database, &context, Some(&app));
                if schema.cut {
                    b.note_about(
                        ADAPTER,
                        "analysis_budget",
                        format!("A migration is longer than the {MAX_MIGRATION_TOKENS} SQL tokens read, so the table list may be incomplete."),
                        Some(&migrations_dir),
                        database,
                    );
                }
                if unread_migrations > 0 {
                    b.note_about(
                        ADAPTER,
                        "excluded_input",
                        format!(
                            "{} weren't read, so the table list may be incomplete.",
                            count(unread_migrations, "migration")
                        ),
                        Some(&migrations_dir),
                        database,
                    );
                }
            }
        }
        for (shown, (folder, scripts)) in functions.iter().enumerate() {
            if shown >= MAX_FUNCTIONS {
                b.note_about(
                    ADAPTER,
                    "analysis_budget",
                    format!("Only the first {MAX_FUNCTIONS} edge functions are shown."),
                    Some(&functions_dir),
                    &app,
                );
                break;
            }
            let function_name =
                String::from_utf8_lossy(folder.rsplit(|b| *b == b'/').next().unwrap_or(folder))
                    .into_owned();
            let index = scripts
                .iter()
                .find(|p| {
                    p.strip_prefix(folder.as_slice())
                        .is_some_and(|r| r.starts_with(b"/index."))
                })
                .copied()
                .expect("retained above");
            let id = record_id(ADAPTER, format!("function:{}", b64(folder)));
            if !b.entity(
                ADAPTER,
                id.clone(),
                EntityKind::Component,
                text(&function_name, 256, "function"),
                vec![encode_path(folder)],
                (index, inventory.kept.get(index).and_then(|s| line_at(s, 0))),
                Some(context.clone()),
                None,
            ) {
                continue;
            }
            declared += 1;
            b.detail(&id, "Supabase Edge Function");
            if b.relation(ADAPTER, Family::Contains, &app, &id, None, Vec::new()) {
                related += 1;
            }
            b.occurrence_under(&id, &context, Some(&app));
            let Some(database) = &database else { continue };
            let mut access = Access::default();
            for path in scripts {
                let tested = path.rsplit(|b| *b == b'/').next().is_some_and(|name| {
                    let name = String::from_utf8_lossy(name);
                    SCRIPTS.iter().any(|e| {
                        name.ends_with(&format!("_test.{e}"))
                            || name.ends_with(&format!(".test.{e}"))
                    })
                });
                if tested || !SCRIPTS.iter().any(|e| extension(path) == Some(e)) {
                    continue;
                }
                match inventory.kept.get(*path) {
                    Some(source) => script(path, source, &schema, &mut access, &mut run_budget),
                    None => access.unread += 1,
                }
            }
            for (family, tables, cites, n) in [
                (
                    Family::Reads,
                    &access.reads,
                    &access.read_cites,
                    access.read_count,
                ),
                (
                    Family::Writes,
                    &access.writes,
                    &access.write_cites,
                    access.write_count,
                ),
            ] {
                if tables.is_empty() {
                    continue;
                }
                let names: Vec<&str> = tables.iter().map(String::as_str).collect();
                let claim = if family == Family::Reads {
                    "reads"
                } else {
                    "writes"
                };
                let proof = cites
                    .iter()
                    .map(|((p, span), tables)| {
                        ((p.as_slice(), *span), Some(format!("{claim} {tables}")))
                    })
                    .collect();
                if b.relation_with(
                    ADAPTER,
                    family,
                    &id,
                    database,
                    proof,
                    Placement {
                        context: Some(context.clone()),
                        label: Some(text(&listing(&names, 120), 256, "tables")),
                        protocol: None,
                    },
                    Vec::new(),
                ) {
                    related += 1;
                    if let Some(r) = b
                        .out
                        .relations
                        .iter_mut()
                        .rev()
                        .find(|r| r.adapter == ADAPTER && r.source == id && r.family == family)
                    {
                        r.evidence_count = r.evidence_count.max(n);
                    }
                }
            }
            let mut gaps = Vec::new();
            for (n, noun, singular, plural, rest) in [
                (
                    access.computed,
                    "statement",
                    "names",
                    "name",
                    "a computed table",
                ),
                (
                    access.undeclared,
                    "statement",
                    "names",
                    "name",
                    "no table the migrations create",
                ),
                (
                    access.unproven,
                    "tagged template",
                    "runs",
                    "run",
                    "on a client not proven to be this project's database",
                ),
                (
                    access.opaque,
                    "call",
                    "uses",
                    "use",
                    "unsafe, file, rpc or an unrecognized operation",
                ),
                (access.unread, "script", "wasn't", "weren't", "read"),
                (
                    access.over_budget,
                    "script",
                    "wasn't",
                    "weren't",
                    "fully analyzed (the analysis budget ran out)",
                ),
            ] {
                if n > 0 {
                    gaps.push(format!(
                        "{} {} {rest}",
                        count(n, noun),
                        if n == 1 { singular } else { plural }
                    ));
                }
            }
            if !gaps.is_empty() {
                b.note_about(
                    ADAPTER,
                    "unresolved_reference",
                    format!(
                        "Some of {function_name}'s database use isn't linked: {}.",
                        gaps.join("; ")
                    ),
                    Some(folder),
                    &id,
                );
            }
        }
    }
    if declared > 0 || b.out.notes.contains_key(ADAPTER) {
        b.out.counts.insert(ADAPTER, (declared, related));
    }
    b.out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::architecture::inventory::{Entry, Kind, Stats};

    fn inventory(files: &[(&str, &str)]) -> Inventory {
        let mut files = files.to_vec();
        files.sort();
        Inventory {
            entries: files
                .iter()
                .map(|(path, text)| Entry {
                    path: path.as_bytes().to_vec(),
                    kind: Kind::Regular {
                        digest: [0; 32],
                        size: text.len() as u64,
                        executable: false,
                        oversized: false,
                    },
                })
                .collect(),
            kept: files
                .iter()
                .map(|(path, text)| (path.as_bytes().to_vec(), text.as_bytes().to_vec()))
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        }
    }

    const ROOMY: Budget = Budget {
        entities: 40_000,
        relations: 80_000,
        bytes: 32 * 1024 * 1024,
    };

    fn refs(sql: &str) -> (Vec<(String, bool)>, bool) {
        references(sql)
    }

    #[test]
    fn sql_references_skip_ctes_functions_and_upsert_clauses() {
        let (found, computed) = refs(
            "with recent as (select * from events where at > now()), counts (n) as (select count(*) from recent)
             select v.id, extract(epoch from v.created_at) from public.venues v
             join recent r on r.venue_id = v.id, jsonb_each(v.meta) as m
             where v.id = \u{1} for update",
        );
        assert_eq!(found, [("events".into(), false), ("venues".into(), false)]);
        assert!(!computed);
        let (found, _) = refs("insert into venue_cache (id) values (\u{1}) on conflict (id) do update set id = excluded.id returning id");
        assert_eq!(found, [("venue_cache".into(), true)]);
        // Nested comments and escape strings hide nothing after them.
        let (found, _) = refs("select 1 /* a /* from hidden */ still */ from kept; select E'it\\'s from x' from shown");
        assert_eq!(found, [("kept".into(), false), ("shown".into(), false)]);
        let (found, _) = refs("update \"Venues\" set x = 1 from events e where e.id = 1; delete from events where id = 2");
        assert_eq!(
            found,
            [
                ("Venues".into(), true),
                ("events".into(), false),
                ("events".into(), true)
            ]
        );
        let (found, computed) =
            refs("select * from \u{1} where x = 'from secrets' -- from comments\n");
        assert!(found.is_empty());
        assert!(computed);
    }

    #[test]
    fn migrations_give_tables_after_drops_and_renames() {
        let mut schema = Schema::default();
        schema.apply("create table if not exists public.venues (id uuid);\ncreate temp table scratch (x int);\n-- create table commented (x int);\ncreate table \"Events\" (id int);\ncreate function f() returns void as $$ begin create table inner_t (x int); end $$ language plpgsql;\ncreate unlogged table cache (k text);\ncreate view venue_names as select name from venues;");
        schema.apply("alter table if exists cache rename to venue_cache; drop table if exists \"Events\", nothing;");
        assert_eq!(schema.tables(), ["venues", "venue_cache"]);
        assert!(schema.knows("venue_names"));
    }

    const MIGRATION: &str = "create table public.venues (id uuid primary key);\ncreate table public.events (id uuid, venue_id uuid);\n";

    #[test]
    fn functions_read_and_write_the_database_through_proven_clients() {
        let progress = r#"import postgres from "npm:postgres@3.4.7";
const databaseUrl = Deno.env.get("SUPABASE_DB_URL");
if (!databaseUrl) throw new Error("missing");
const sql = postgres(databaseUrl, { prepare: false });
Deno.serve(async (req) => {
  const id = new URL(req.url).searchParams.get("id");
  const rows = await sql`select v.id from venues v join events e on e.venue_id = v.id where v.id = ${id}`;
  return Response.json(rows);
});
"#;
        let live = r#"import postgres from "npm:postgres@3.4.7";
import type { Sql } from "npm:postgres@3.4.7";
function databaseClient(databaseUrl: string): Sql {
  return postgres(databaseUrl, { max: 1 });
}
Deno.serve(async () => {
  const sql = databaseClient(Deno.env.get("SUPABASE_DB_URL")!);
  await sql`insert into events (id) values (${1}) on conflict (id) do update set id = excluded.id`;
  await sql.begin(async (tx) => {
    await tx`update venues set id = ${2}`;
  });
  return new Response("ok");
});
"#;
        let conflict = r#"import postgres from "npm:postgres@3.4.7";
async function review(database) {
  return await database`select * from venues`;
}
const client = postgres(Deno.env.get("SUPABASE_DB_URL") ?? "");
Deno.serve(async () => Response.json(await review(client)));
"#;
        let unproven = r#"import postgres from "npm:postgres@3.4.7";
const sql = postgres(Deno.env.get("ANALYTICS_DB_URL")!);
const main = postgres(Deno.env.get("SUPABASE_DB_URL")!);
function shadow(other) {
  const main = other;
  return main`select * from venues`;
}
export function exported(db) {
  return db`select * from events`;
}
for (const main of [sql]) {
  main`select * from venues`;
}
Deno.serve(async () => {
  await sql`select * from venues`;
  await main`select * from ${main(table)}`;
  await main`select * from audit_log`;
  return Response.json(shadow(sql));
});
"#;
        let client = r#"import { createClient } from "jsr:@supabase/supabase-js@2";
const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!);
Deno.serve(async () => {
  await supabase.from("venues").select("*");
  await supabase.from("events").insert({ id: 1 });
  await supabase.storage.from("media").upload("a", new Blob());
  await supabase.rpc("refresh");
  const table = "venues";
  await supabase.from(table).select();
  return new Response("ok");
});
"#;
        let files = [
            ("supabase/migrations/20240101000000_init.sql", MIGRATION),
            ("supabase/functions/progress/index.ts", progress),
            ("supabase/functions/live/index.ts", live),
            ("supabase/functions/live/index_test.ts", "import postgres from \"npm:postgres\";\nconst sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nsql`delete from venues`;\n"),
            ("supabase/functions/conflict/index.ts", conflict),
            ("supabase/functions/unproven/index.ts", unproven),
            ("supabase/functions/client/index.ts", client),
            ("supabase/functions/export/index.ts", "import { SignJWT } from \"npm:jose@6.1.0\";\nDeno.serve(() => new Response(\"ok\"));\n"),
            ("supabase/functions/_shared/db.ts", "export const x = 1;\n"),
        ];
        let out = declarations(&inventory(&files), ROOMY);
        assert_eq!(out.contexts.len(), 1);
        assert_eq!(out.contexts[0].kind, ContextKind::Supabase);
        let name = |id: &str| {
            out.entities
                .iter()
                .find(|e| e.id == id)
                .map(|e| e.name.clone())
                .unwrap()
        };
        let app = out
            .entities
            .iter()
            .find(|e| e.kind == EntityKind::Application)
            .unwrap();
        assert_eq!(app.name, "Supabase");
        assert_eq!(
            app.detail.as_deref(),
            Some("Supabase project · 6 edge functions · 1 migration")
        );
        let database = out
            .entities
            .iter()
            .find(|e| e.kind == EntityKind::Datastore)
            .unwrap();
        assert_eq!(
            database.detail.as_deref(),
            Some("Postgres · 2 tables: venues, events")
        );
        let functions: Vec<String> = out
            .entities
            .iter()
            .filter(|e| e.kind == EntityKind::Component)
            .map(|e| e.name.clone())
            .collect();
        assert_eq!(
            functions,
            ["client", "conflict", "export", "live", "progress", "unproven"]
        );
        let mut links: Vec<(String, Family, Option<String>, u64)> = out
            .relations
            .iter()
            .filter(|r| matches!(r.family, Family::Reads | Family::Writes))
            .map(|r| (name(&r.source), r.family, r.label.clone(), r.evidence_count))
            .collect();
        links.sort_by(|a, b| (&a.0, a.1).cmp(&(&b.0, b.1)));
        assert_eq!(
            links,
            [
                ("client".into(), Family::Reads, Some("venues".into()), 1),
                ("client".into(), Family::Writes, Some("events".into()), 1),
                ("conflict".into(), Family::Reads, Some("venues".into()), 1),
                (
                    "live".into(),
                    Family::Writes,
                    Some("events, venues".into()),
                    2
                ),
                (
                    "progress".into(),
                    Family::Reads,
                    Some("events, venues".into()),
                    1
                ),
            ]
        );
        let notes: Vec<&str> = out.notes[ADAPTER]
            .iter()
            .map(|n| n.message.as_str())
            .collect();
        assert!(notes.contains(&"Some of client's database use isn't linked: 1 statement names a computed table; 1 call uses unsafe, file, rpc or an unrecognized operation."), "{notes:?}");
        assert!(notes.contains(&"Some of unproven's database use isn't linked: 1 statement names a computed table; 1 statement names no table the migrations create; 4 tagged templates run on a client not proven to be this project's database."), "{notes:?}");
        // Every relation's ends exist, and the shared folder isn't a function.
        assert!(!functions.contains(&"_shared".to_owned()));
    }

    #[test]
    fn hostile_scripts_and_migrations_stay_bounded() {
        let mut migration = String::from("create table keep (id int);\n");
        for i in 0..100_000 {
            migration.push_str(&format!("create table t{i} (x int); drop table t{i};\n"));
        }
        let mut index = String::from("import postgres from \"npm:postgres\";\nconst sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\n");
        for i in 0..20_000 {
            index.push_str(&format!("const v{i} = {i};\n"));
        }
        for _ in 0..2_000 {
            index.push_str("sql`select * from keep`;\n");
        }
        let files = [
            ("supabase/migrations/1_init.sql", migration.as_str()),
            ("supabase/functions/heavy/index.ts", index.as_str()),
        ];
        let started = std::time::Instant::now();
        let out = declarations(&inventory(&files), ROOMY);
        let elapsed = started.elapsed();
        assert!(elapsed < std::time::Duration::from_secs(20), "{elapsed:?}");
        let database = out
            .entities
            .iter()
            .find(|e| e.kind == EntityKind::Datastore)
            .unwrap();
        assert_eq!(database.detail.as_deref(), Some("Postgres · 1 table: keep"));
        // Scopes are indexed once, so every template resolves.
        let reads: Vec<&Relation> = out
            .relations
            .iter()
            .filter(|r| r.family == Family::Reads)
            .collect();
        assert_eq!(reads.len(), 1);
        assert_eq!(reads[0].evidence_count, 2_000);
        assert!(
            !out.notes.contains_key(ADAPTER),
            "{:?}",
            out.notes.get(ADAPTER)
        );
    }

    #[test]
    fn scopes_with_tens_of_thousands_of_names_stay_fast() {
        // The review's shapes, under the 200,000-node bound (above it a script
        // isn't read): 10,000 declarators beside the client and 10,000 templates
        // in one function; and 30,000 parameters.
        let mut declarators = String::from("import postgres from \"npm:postgres\";\nconst ");
        for i in 0..10_000 {
            declarators.push_str(&format!("a{i}=0,"));
        }
        declarators
            .push_str("sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nfunction f() {\n");
        for _ in 0..10_000 {
            declarators.push_str("  sql`select * from keep`;\n");
        }
        declarators.push_str("}\n");
        let mut parameters = String::from("import postgres from \"npm:postgres\";\nconst sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nfunction g(");
        for i in 0..30_000 {
            parameters.push_str(&format!("p{i}, "));
        }
        parameters.push_str("last) {\n");
        for _ in 0..2_000 {
            parameters.push_str("  sql`select * from keep`;\n");
        }
        parameters.push_str("}\n");
        let files = [
            (
                "supabase/migrations/1_init.sql",
                "create table keep (id int);\n",
            ),
            ("supabase/functions/many/index.ts", declarators.as_str()),
            ("supabase/functions/params/index.ts", parameters.as_str()),
        ];
        let started = std::time::Instant::now();
        let out = declarations(&inventory(&files), ROOMY);
        let elapsed = started.elapsed();
        assert!(elapsed < std::time::Duration::from_secs(20), "{elapsed:?}");
        let reads = out
            .relations
            .iter()
            .filter(|r| r.family == Family::Reads)
            .count();
        assert_eq!(reads, 2, "{:?}", out.notes.get(ADAPTER));
    }

    #[test]
    fn shadowed_rebound_and_escaping_names_are_not_followed() {
        let head = "import postgres from \"npm:postgres\";\n";
        let shapes = [
            ("switch", "const sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nfunction h(kind, other) {\n  switch (kind) {\n    case 1:\n      const sql = other;\n      sql`insert into orders values (1)`;\n      break;\n  }\n}\n"),
            ("generator", "const sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nconst gen = function* (sql) {\n  yield sql`insert into users values (1)`;\n};\n"),
            ("array", "let sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\n[sql] = [globalThis.other];\nsql`insert into audit values (1)`;\n"),
            ("object", "let sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\n({ sql } = globalThis.other);\nsql`insert into orders values (1)`;\n"),
            ("loop", "let sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nfor (sql of globalThis.clients) {}\nsql`insert into users values (1)`;\n"),
            ("escape", "const client = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nfunction run(db) {\n  return db`insert into users values (1)`;\n}\nexport default { run };\nrun(client);\n"),
        ];
        let mut files: Vec<(String, String)> = vec![(
            "supabase/migrations/1_init.sql".into(),
            "create table orders (id int);\ncreate table users (id int);\ncreate table audit (id int);\n".into(),
        )];
        for (name, body) in shapes {
            files.push((
                format!("supabase/functions/{name}/index.ts"),
                format!("{head}{body}"),
            ));
        }
        let refs: Vec<(&str, &str)> = files
            .iter()
            .map(|(a, b)| (a.as_str(), b.as_str()))
            .collect();
        let out = declarations(&inventory(&refs), ROOMY);
        let linked: Vec<&str> = out
            .relations
            .iter()
            .filter(|r| matches!(r.family, Family::Reads | Family::Writes))
            .filter_map(|r| {
                out.entities
                    .iter()
                    .find(|e| e.id == r.source)
                    .map(|e| e.name.as_str())
            })
            .collect();
        assert!(linked.is_empty(), "{linked:?}");
        // Without the shadowing, the same client is followed.
        let plain = format!("{head}const sql = postgres(Deno.env.get(\"SUPABASE_DB_URL\")!);\nsql`insert into orders values (1)`;\n");
        let out = declarations(
            &inventory(&[
                (
                    "supabase/migrations/1_init.sql",
                    "create table orders (id int);\n",
                ),
                ("supabase/functions/plain/index.ts", &plain),
            ]),
            ROOMY,
        );
        assert_eq!(
            out.relations
                .iter()
                .filter(|r| r.family == Family::Writes)
                .count(),
            1
        );
    }
}
