//! SM14.1: Next.js routes. A package whose `package.json` depends on `next`
//! registers its file-system routes: app-router pages and route handlers
//! (`app/**/page.*`, `app/**/route.*`) and pages-router pages and API routes
//! (`pages/**`). Each route is a `component` named by its URL pattern that owns
//! its file; the package `registers` it with that pattern as the label.
//!
//! Only what the files declare is claimed. Route groups `(x)` leave the path;
//! private folders `_x`, parallel-slot content `@x` and special files are not
//! routes; intercepting routes and paths that cannot be a label are withheld
//! with a note. Handler methods come from the file's own top-level export
//! statements (comments and strings are skipped); a star re-export, an
//! unfinished export list or a file too long to scan marks the list as possibly
//! incomplete. A `next.config` that names `basePath` or `i18n` makes every path
//! relative to something unknown, so registrations lose their label; one that
//! names `pageExtensions`, or that was not read at all, leaves which files are
//! routes unknown, so none are claimed. A middleware file only gets a note: what
//! it rewrites or redirects is withheld, and the routes stay.
use super::inventory::{Entry, Inventory, Kind};
use super::model::*;
use super::packages::{b64, join, record_id, Budget, Builder, Cite, Declarations, Placement};
use super::text::{check_text, encode_path};
use serde_json::Value;
use std::collections::BTreeMap;

pub const ADAPTER: &str = "nextjs";
pub const VERSION: u64 = 1;
/// Next.js's default page extensions.
const EXTENSIONS: [&str; 4] = ["tsx", "ts", "jsx", "js"];
const METHODS: [&str; 7] = ["GET", "HEAD", "POST", "PUT", "DELETE", "PATCH", "OPTIONS"];
pub const CONFIGS: [&str; 5] = [
    "next.config.js",
    "next.config.mjs",
    "next.config.cjs",
    "next.config.ts",
    "next.config.mts",
];
const MIDDLEWARE: [&str; 4] = [
    "middleware.ts",
    "middleware.js",
    "middleware.mjs",
    "middleware.tsx",
];
/// Routes per app, bytes of one file scanned, citations per route, and the
/// lines an `export { … }` list may span.
const MAX_ROUTES: usize = 4096;
const MAX_SCAN: usize = 512 * 1024;
const MAX_CITES: usize = 16;
const MAX_LIST_LINES: usize = 64;
/// Inventory entries scanned across all apps.
const MAX_WORK: u64 = 20_000_000;

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Shape {
    Page,
    Handler,
    Api,
}

struct Route {
    pattern: String,
    file: Vec<u8>,
    shape: Shape,
}

/// Exported handler methods and the spans of the lines declaring them.
struct Exports {
    methods: Vec<&'static str>,
    /// A star re-export, an unfinished export list or a truncated scan: other
    /// methods may be exported.
    incomplete: bool,
    spans: Vec<(usize, usize)>,
}

/// The lines of `source` (within [`MAX_SCAN`]) that start in top-level code, not
/// inside a block comment, a string, a template literal or a template
/// expression. A small lexer; regular-expression literals are not recognized.
fn code_lines(source: &[u8]) -> Vec<(usize, &[u8])> {
    let source = &source[..source.len().min(MAX_SCAN)];
    #[derive(PartialEq)]
    enum State {
        Code,
        Block,
        Template,
    }
    let mut state = State::Code;
    // Brace depth inside each open `${ … }`; non-empty means not top level.
    let mut expressions: Vec<usize> = Vec::new();
    let mut out = Vec::new();
    let mut line_start = 0;
    let mut top = true;
    let mut i = 0;
    while i < source.len() {
        let b = source[i];
        if b == b'\n' {
            if top {
                out.push((line_start, &source[line_start..i]));
            }
            line_start = i + 1;
            top = state == State::Code && expressions.is_empty();
            i += 1;
            continue;
        }
        match state {
            State::Block => {
                if source[i..].starts_with(b"*/") {
                    state = State::Code;
                    i += 1;
                }
            }
            State::Template => {
                if b == b'\\' {
                    i += 1;
                } else if b == b'`' {
                    state = State::Code;
                } else if source[i..].starts_with(b"${") {
                    expressions.push(0);
                    state = State::Code;
                    i += 1;
                }
            }
            State::Code => {
                if source[i..].starts_with(b"//") {
                    while i < source.len() && source[i] != b'\n' {
                        i += 1;
                    }
                    continue;
                } else if source[i..].starts_with(b"/*") {
                    state = State::Block;
                    i += 1;
                } else if b == b'\'' || b == b'"' {
                    i += 1;
                    while i < source.len() && source[i] != b && source[i] != b'\n' {
                        if source[i] == b'\\' {
                            i += 1;
                        }
                        i += 1;
                    }
                    if i < source.len() && source[i] == b'\n' {
                        continue;
                    }
                } else if b == b'`' {
                    state = State::Template;
                } else if b == b'{' {
                    if let Some(depth) = expressions.last_mut() {
                        *depth += 1;
                    }
                } else if b == b'}' {
                    match expressions.last_mut() {
                        Some(0) => {
                            expressions.pop();
                            state = State::Template;
                        }
                        Some(depth) => *depth -= 1,
                        None => {}
                    }
                }
            }
        }
        i += 1;
    }
    if top && line_start < source.len() {
        out.push((line_start, &source[line_start..]));
    }
    out
}

fn identifier(bytes: &[u8]) -> &[u8] {
    let end = bytes
        .iter()
        .position(|b| !(b.is_ascii_alphanumeric() || *b == b'_' || *b == b'$'))
        .unwrap_or(bytes.len());
    &bytes[..end]
}

fn method(name: &[u8]) -> Option<&'static str> {
    METHODS.iter().copied().find(|m| m.as_bytes() == name)
}

fn span_of(start: usize, line: &[u8]) -> (usize, usize) {
    (start, start + line.trim_ascii_end().len())
}

/// The methods a route handler exports, from its top-level `export` lines (at
/// column 0, outside comments and strings).
fn exports(source: &[u8]) -> Exports {
    let mut out = Exports {
        methods: Vec::new(),
        incomplete: source.len() > MAX_SCAN,
        spans: Vec::new(),
    };
    let lines = code_lines(source);
    let add = |out: &mut Exports, found: Vec<&'static str>, span| {
        if found.is_empty() {
            return;
        }
        for m in found {
            if !out.methods.contains(&m) {
                out.methods.push(m);
            }
        }
        if out.spans.len() < MAX_CITES {
            out.spans.push(span);
        }
    };
    for (index, (start, line)) in lines.iter().enumerate() {
        let Some(rest) = line.strip_prefix(b"export") else {
            continue;
        };
        if !rest
            .first()
            .is_some_and(|b| b.is_ascii_whitespace() || *b == b'{' || *b == b'*')
        {
            continue;
        }
        let rest = rest.trim_ascii_start();
        let span = span_of(*start, line);
        if rest.starts_with(b"*") {
            out.incomplete = true;
            if out.spans.len() < MAX_CITES {
                out.spans.push(span);
            }
            continue;
        }
        if let Some(body) = rest.strip_prefix(b"{") {
            // The list may continue on the following lines, up to its `}`.
            let mut list = body.to_vec();
            let mut closed = body.contains(&b'}');
            for (_, next) in lines.iter().skip(index + 1).take(MAX_LIST_LINES) {
                if closed {
                    break;
                }
                list.push(b',');
                list.extend_from_slice(next);
                closed = next.contains(&b'}');
            }
            if !closed {
                out.incomplete = true;
            }
            let list = &list[..list.iter().position(|b| *b == b'}').unwrap_or(list.len())];
            let mut found = Vec::new();
            for item in list.split(|b| *b == b',') {
                let words: Vec<&[u8]> = item
                    .split(|b| b.is_ascii_whitespace())
                    .filter(|w| !w.is_empty())
                    .collect();
                let exported = match words.as_slice() {
                    [name] => *name,
                    [_, as_, name] if *as_ == b"as" => *name,
                    _ => continue,
                };
                found.extend(method(exported));
            }
            add(&mut out, found, span);
            continue;
        }
        let rest = rest
            .strip_prefix(b"async ")
            .map(<[u8]>::trim_ascii_start)
            .unwrap_or(rest);
        let mut found = Vec::new();
        for keyword in [&b"function "[..], b"const ", b"let ", b"var "] {
            if let Some(name) = rest.strip_prefix(keyword) {
                found.extend(method(identifier(name.trim_ascii_start())));
            }
        }
        add(&mut out, found, span);
    }
    out.methods
        .sort_by_key(|m| METHODS.iter().position(|x| x == m));
    out
}

/// The span of the line that declares a page: its default export, else its first
/// export, else its first line, all in top-level code.
fn declaring_line(source: &[u8]) -> Option<(usize, usize)> {
    let mut first_export = None;
    let mut first_line = None;
    for (start, line) in code_lines(source) {
        let span = span_of(start, line);
        if first_line.is_none() && !line.trim_ascii().is_empty() {
            first_line = Some(span);
        }
        if line.starts_with(b"export default") {
            return Some(span);
        }
        if first_export.is_none() && line.starts_with(b"export ") {
            first_export = Some(span);
        }
    }
    first_export.or(first_line)
}

/// Whether `source` names `word` as an identifier anywhere (comments included:
/// a config is judged conservatively).
fn mentions(source: &[u8], word: &[u8]) -> bool {
    source.windows(word.len()).enumerate().any(|(i, w)| {
        w == word
            && (i == 0 || !(source[i - 1].is_ascii_alphanumeric() || source[i - 1] == b'_'))
            && source
                .get(i + word.len())
                .is_none_or(|b| !(b.is_ascii_alphanumeric() || *b == b'_'))
    })
}

fn depends_on_next(inventory: &Inventory, dir: &[u8]) -> bool {
    let Some(source) = inventory.kept.get(&join(dir, b"package.json")) else {
        return false;
    };
    let Ok(json) = serde_json::from_slice::<Value>(source) else {
        return false;
    };
    ["dependencies", "devDependencies"].iter().any(|section| {
        json.get(section)
            .and_then(|d| d.get("next"))
            .is_some_and(Value::is_string)
    })
}

fn split_ext(name: &[u8]) -> Option<(&[u8], &str)> {
    let dot = name.iter().rposition(|b| *b == b'.')?;
    let ext = std::str::from_utf8(&name[dot + 1..]).ok()?;
    EXTENSIONS.contains(&ext).then_some((&name[..dot], ext))
}

fn pattern(segments: &[&[u8]]) -> Option<String> {
    let path = segments.join(&b'/');
    let path = std::str::from_utf8(&path).ok()?;
    Some(format!("/{path}"))
}

enum Found {
    Route(Route),
    Intercepting,
    None,
}

/// An app-router file (`rel` inside the app directory).
fn app_route(rel: &[u8]) -> Found {
    let parts: Vec<&[u8]> = rel.split(|b| *b == b'/').collect();
    let (name, dirs) = parts.split_last().expect("split yields one part");
    let Some((stem, _)) = split_ext(name) else {
        return Found::None;
    };
    let shape = match stem {
        b"page" => Shape::Page,
        b"route" => Shape::Handler,
        _ => return Found::None,
    };
    if dirs
        .iter()
        .any(|d| d.starts_with(b"(.)") || d.starts_with(b"(..)") || d.starts_with(b"(...)"))
    {
        return Found::Intercepting;
    }
    if dirs
        .iter()
        .any(|d| d.starts_with(b"_") || d.starts_with(b"@"))
    {
        return Found::None;
    }
    let segments: Vec<&[u8]> = dirs
        .iter()
        .copied()
        .filter(|d| !(d.starts_with(b"(") && d.ends_with(b")")))
        .collect();
    match pattern(&segments) {
        Some(pattern) => Found::Route(Route {
            pattern,
            file: Vec::new(),
            shape,
        }),
        None => Found::None,
    }
}

/// A pages-router file (`rel` inside the pages directory).
fn pages_route(rel: &[u8]) -> Found {
    let parts: Vec<&[u8]> = rel.split(|b| *b == b'/').collect();
    let (name, dirs) = parts.split_last().expect("split yields one part");
    let Some((stem, ext)) = split_ext(name) else {
        return Found::None;
    };
    // Type declarations (`x.d.ts`) are not pages; other dots are part of the path.
    let declaration = ext == "ts" && stem.ends_with(b".d");
    if declaration || stem.starts_with(b"_") || dirs.iter().any(|d| d.starts_with(b"_")) {
        return Found::None;
    }
    if dirs.is_empty() && (stem == b"404" || stem == b"500") {
        return Found::None;
    }
    let mut segments: Vec<&[u8]> = dirs.to_vec();
    if stem != b"index" {
        segments.push(stem);
    }
    let shape = if segments.first() == Some(&&b"api"[..]) {
        Shape::Api
    } else {
        Shape::Page
    };
    match pattern(&segments) {
        Some(pattern) => Found::Route(Route {
            pattern,
            file: Vec::new(),
            shape,
        }),
        None => Found::None,
    }
}

/// Builds the Next.js routes of the repository's npm packages. `known` holds the
/// structure entities (the packages).
pub fn declarations(inventory: &Inventory, budget: Budget, known: &[Entity]) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known {
        b.know(&entity.id);
    }
    let packages: Vec<(Vec<u8>, String)> = known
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
    let mut apps: Vec<&(Vec<u8>, String)> = packages
        .iter()
        .filter(|(dir, _)| depends_on_next(inventory, dir))
        .collect();
    apps.sort();
    // Configuration and middleware entries of any kind (a link counts as present).
    let special: BTreeMap<&[u8], &Entry> = inventory
        .entries
        .iter()
        .filter(|e| {
            let name = e.path.rsplit(|b| *b == b'/').next().unwrap_or(&e.path);
            CONFIGS
                .iter()
                .chain(MIDDLEWARE.iter())
                .any(|n| n.as_bytes() == name)
        })
        .map(|e| (e.path.as_slice(), e))
        .collect();
    let present = !apps.is_empty();
    // Each app scans the inventory once; the total is bounded, so many apps
    // cannot multiply the work.
    let mut work: u64 = 0;
    for (dir, package) in apps {
        work += inventory.entries.len() as u64;
        if work > MAX_WORK {
            b.note(
                ADAPTER,
                "analysis_budget",
                "Some Next.js apps are not analyzed: the route-scanning budget is spent.".into(),
                None,
            );
            break;
        }
        // Packages nested inside this one own their files: never this app's routes.
        let nested: Vec<&[u8]> = packages
            .iter()
            .map(|(d, _)| d.as_slice())
            .filter(|d| {
                d.len() > dir.len()
                    && (dir.is_empty() || d.starts_with(&[dir.as_slice(), b"/"].concat()))
            })
            .collect();
        app(&mut b, dir, package, &nested, &special);
    }
    if present || b.out.notes.contains_key(ADAPTER) {
        let entities = b
            .out
            .entities
            .iter()
            .filter(|e| e.adapter == ADAPTER)
            .count() as u64;
        let relations = b
            .out
            .relations
            .iter()
            .filter(|r| r.adapter == ADAPTER)
            .count() as u64;
        b.out.counts.insert(ADAPTER, (entities, relations));
    }
    b.out
}

fn file_name(path: &[u8]) -> String {
    String::from_utf8_lossy(path.rsplit(|b| *b == b'/').next().unwrap_or(path)).into_owned()
}

fn app(
    b: &mut Builder,
    dir: &[u8],
    package: &str,
    nested: &[&[u8]],
    special: &BTreeMap<&[u8], &Entry>,
) {
    let inventory = b.inventory;
    let prefix: Vec<u8> = if dir.is_empty() {
        Vec::new()
    } else {
        [dir, b"/"].concat()
    };
    let inside = |path: &[u8], d: &[u8]| path.starts_with(d) && path.get(d.len()) == Some(&b'/');
    let files: Vec<&[u8]> = inventory
        .entries
        .iter()
        // The cheap prefix check first: the nested-package check is per package.
        .filter(|e| matches!(e.kind, Kind::Regular { .. }) && e.path.starts_with(prefix.as_slice()))
        .filter(|e| !nested.iter().any(|d| inside(&e.path, d)))
        .filter_map(|e| e.path.strip_prefix(prefix.as_slice()))
        .filter(|rel| !rel.split(|b| *b == b'/').any(|p| p == b"node_modules"))
        .collect();
    // Next.js picks `app` and `pages` separately: the root folder, else `src/`.
    let app_dir: &[u8] = if files.iter().any(|f| f.starts_with(b"app/")) {
        b"app/"
    } else {
        b"src/app/"
    };
    let pages_dir: &[u8] = if files.iter().any(|f| f.starts_with(b"pages/")) {
        b"pages/"
    } else {
        b"src/pages/"
    };

    // Configuration that changes paths or route files.
    let mut unprefixed = None;
    for name in CONFIGS {
        let path = join(dir, name.as_bytes());
        let Some(entry) = special.get(path.as_slice()) else {
            continue;
        };
        let source = matches!(entry.kind, Kind::Regular { .. })
            .then(|| inventory.kept.get(&path))
            .flatten();
        let Some(source) = source else {
            b.note_about(
                ADAPTER,
                "route_files_unresolved",
                format!("{name} was not read (a link, too large, or not kept), so which files are routes is not claimed."),
                Some(&path),
                package,
            );
            return;
        };
        if mentions(source, b"pageExtensions") {
            b.note_about(
                ADAPTER,
                "route_files_unresolved",
                format!("{name} names pageExtensions, so which files are routes is not claimed."),
                Some(&path),
                package,
            );
            return;
        }
        if mentions(source, b"basePath") || mentions(source, b"i18n") {
            unprefixed.get_or_insert(path);
        }
    }
    if let Some(path) = &unprefixed {
        b.note_about(
            ADAPTER,
            "route_prefix_unresolved",
            format!(
                "{} names basePath or i18n, so route paths may carry a prefix; registrations have no path label.",
                file_name(path)
            ),
            Some(path),
            package,
        );
    }
    for root in [&b""[..], b"src/"] {
        for name in MIDDLEWARE {
            let path = join(dir, &[root, name.as_bytes()].concat());
            if special.contains_key(path.as_slice()) {
                b.note_about(
                    ADAPTER,
                    "middleware_unanalyzed",
                    "Middleware rewrites and redirects by its own logic; its effect on routes is not claimed.".into(),
                    Some(&path),
                    package,
                );
            }
        }
    }

    // Routes, by pattern; the first file (in path order) of a pattern wins.
    let mut routes: BTreeMap<String, Route> = BTreeMap::new();
    let mut sorted = files.clone();
    sorted.sort();
    for rel in sorted {
        let found = if let Some(inner) = rel.strip_prefix(app_dir) {
            app_route(inner)
        } else if let Some(inner) = rel.strip_prefix(pages_dir) {
            pages_route(inner)
        } else {
            continue;
        };
        match found {
            Found::Route(mut route) => {
                route.file = join(dir, rel);
                // The path is the label and the name: it must be valid text.
                if check_text(&route.pattern, 1, 256, "label").is_err() {
                    b.note_about(
                        ADAPTER,
                        "route_path_unrepresentable",
                        "A route path is too long or has characters a label cannot hold; the route is not claimed.".into(),
                        Some(&route.file),
                        package,
                    );
                    continue;
                }
                if routes.len() >= MAX_ROUTES {
                    b.note_about(
                        ADAPTER,
                        "analysis_budget",
                        format!("Only the first {MAX_ROUTES} routes are shown."),
                        None,
                        package,
                    );
                    break;
                }
                routes.entry(route.pattern.clone()).or_insert(route);
            }
            Found::Intercepting => b.note_about(
                ADAPTER,
                "intercepting_route_unresolved",
                "An intercepting route depends on navigation state; it is not claimed.".into(),
                Some(&join(dir, rel)),
                package,
            ),
            Found::None => {}
        }
    }

    for route in routes.into_values() {
        let source = inventory.kept.get(&route.file).map(Vec::as_slice);
        let (spans, detail) = match route.shape {
            Shape::Handler => {
                let found = source.map(exports);
                let spans = found.as_ref().map(|e| e.spans.clone()).unwrap_or_default();
                let spans = if spans.is_empty() {
                    source.and_then(declaring_line).into_iter().collect()
                } else {
                    spans
                };
                let detail = match &found {
                    Some(e) if !e.methods.is_empty() && !e.incomplete => {
                        format!("Next.js route handler · {}", e.methods.join(", "))
                    }
                    Some(e) if !e.methods.is_empty() => format!(
                        "Next.js route handler · {}; other methods may be re-exported",
                        e.methods.join(", ")
                    ),
                    _ => "Next.js route handler · methods not declared".into(),
                };
                (spans, detail)
            }
            Shape::Page => (
                source.and_then(declaring_line).into_iter().collect(),
                "Next.js page".into(),
            ),
            Shape::Api => (
                source.and_then(declaring_line).into_iter().collect(),
                "Next.js API route (pages router) · methods not declared".into(),
            ),
        };
        let detail = if unprefixed.is_some() {
            format!("{detail} · path inside an unresolved prefix")
        } else {
            detail
        };
        let cites: Vec<Cite> = if spans.is_empty() {
            vec![(route.file.as_slice(), None)]
        } else {
            spans
                .iter()
                .take(MAX_CITES)
                .map(|s| (route.file.as_slice(), Some(*s)))
                .collect()
        };
        let id = record_id(
            ADAPTER,
            format!("route:{}:{}", b64(dir), b64(route.pattern.as_bytes())),
        );
        if !b.entity(
            ADAPTER,
            id.clone(),
            EntityKind::Component,
            route.pattern.clone(),
            vec![encode_path(&route.file)],
            cites[0],
            None,
            None,
        ) {
            return;
        }
        for cite in &cites[1..] {
            b.add_proof(&id, *cite, None);
        }
        b.detail(&id, &detail);
        b.relation(ADAPTER, Family::Contains, package, &id, None, Vec::new());
        let label = unprefixed.is_none().then(|| route.pattern.clone());
        b.relation_with(
            ADAPTER,
            Family::Registers,
            package,
            &id,
            cites.iter().map(|c| (*c, None)).collect(),
            Placement {
                label,
                ..Placement::default()
            },
            Vec::new(),
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn app_router_paths() {
        let route = |rel: &str| match app_route(rel.as_bytes()) {
            Found::Route(r) => Some((r.pattern, r.shape == Shape::Handler)),
            Found::Intercepting => Some(("intercepting".into(), false)),
            Found::None => None,
        };
        assert_eq!(route("page.tsx"), Some(("/".into(), false)));
        assert_eq!(
            route("(marketing)/blog/[...slug]/page.tsx"),
            Some(("/blog/[...slug]".into(), false))
        );
        assert_eq!(
            route("api/posts/[postId]/route.ts"),
            Some(("/api/posts/[postId]".into(), true))
        );
        assert_eq!(
            route("docs/[[...slug]]/page.mdx"),
            None,
            "mdx needs pageExtensions"
        );
        assert_eq!(route("api/auth/[...nextauth]/_route.ts"), None);
        assert_eq!(route("_lib/route.ts"), None);
        assert_eq!(route("dashboard/@stats/page.tsx"), None);
        assert_eq!(
            route("@modal/(.)products/[id]/page.tsx"),
            Some(("intercepting".into(), false))
        );
        assert_eq!(route("dashboard/layout.tsx"), None);
        assert_eq!(route("dashboard/loading.tsx"), None);
    }

    #[test]
    fn pages_router_paths() {
        let route = |rel: &str| match pages_route(rel.as_bytes()) {
            Found::Route(r) => Some((r.pattern, r.shape == Shape::Api)),
            _ => None,
        };
        assert_eq!(route("index.tsx"), Some(("/".into(), false)));
        assert_eq!(route("blog/index.tsx"), Some(("/blog".into(), false)));
        assert_eq!(
            route("api/auth/[...nextauth].ts"),
            Some(("/api/auth/[...nextauth]".into(), true))
        );
        assert_eq!(route("api.ts"), Some(("/api".into(), true)));
        assert_eq!(route("feed.xml.ts"), Some(("/feed.xml".into(), false)));
        for special in [
            "_app.tsx",
            "_document.tsx",
            "_error.tsx",
            "404.tsx",
            "types.d.ts",
            "_lib/x.ts",
        ] {
            assert_eq!(route(special), None, "{special}");
        }
    }

    #[test]
    fn handler_methods_come_from_top_level_export_lines() {
        let e = exports(b"export const runtime = \"edge\"\nexport async function GET(req) {}\nexport const POST = async () => {}\n// export function PUT() {}\nexport { a as DELETE, b as helper, PATCH }\n");
        assert_eq!(e.methods, vec!["GET", "POST", "DELETE", "PATCH"]);
        assert!(!e.incomplete && e.spans.len() == 3);
        // Comments, strings and templates never declare methods.
        let hidden = exports(b"/*\nexport async function DELETE() {}\n*/\nconst s = `\nexport async function PUT() {}\n`\nconst t = `${ `\nexport function HEAD() {}\n` }`\n  export function OPTIONS() {}\nexport async function GET() {}\n");
        assert_eq!(hidden.methods, vec!["GET"]);
        // A star re-export or an unfinished list leaves the set open.
        let star = exports(b"export * from \"../base\"\nexport async function POST() {}\n");
        assert!(star.incomplete && star.methods == vec!["POST"]);
        let list = exports(b"function h() {}\nexport {\n  h as GET,\n  h as POST,\n}\n");
        assert!(!list.incomplete && list.methods == vec!["GET", "POST"]);
        let open = exports(b"export {\n  h as GET,\n");
        assert!(open.incomplete && open.methods == vec!["GET"]);
        let none = exports(b"const GET = 1\nexport default handler\n");
        assert!(none.methods.is_empty() && !none.incomplete);
        // Citations stay bounded however many export lines there are.
        let many = exports(&b"export * from \"x\"\n".repeat(10_000));
        assert!(many.incomplete && many.spans.len() == MAX_CITES);
    }

    use crate::architecture::inventory::Stats;

    /// An inventory of regular files with content, plus links (path, target).
    fn inventory(files: &[(&str, &str)], links: &[&str]) -> Inventory {
        let mut entries: Vec<Entry> = files
            .iter()
            .map(|(path, text)| Entry {
                path: path.as_bytes().to_vec(),
                kind: Kind::Regular {
                    digest: [7; 32],
                    size: text.len() as u64,
                    executable: false,
                    oversized: false,
                },
            })
            .chain(links.iter().map(|path| Entry {
                path: path.as_bytes().to_vec(),
                kind: Kind::Symlink {
                    target: b"elsewhere".to_vec(),
                },
            }))
            .collect();
        entries.sort_by(|a, b| a.path.cmp(&b.path));
        Inventory {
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
        }
    }

    fn package(dir: &str) -> Entity {
        Entity {
            id: format!("npm:pkg.{}", b64(dir.as_bytes())),
            kind: EntityKind::Application,
            name: dir.into(),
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
        }
    }

    const NEXT: &str = "{\"dependencies\": {\"next\": \"14.2.0\"}}";
    const ROOMY: Budget = Budget {
        entities: 10_000,
        relations: 10_000,
        bytes: 64 * 1024 * 1024,
    };

    fn routes(inv: &Inventory, known: &[Entity]) -> (Vec<String>, Vec<String>) {
        let out = declarations(inv, ROOMY, known);
        let mut names: Vec<String> = out.entities.iter().map(|e| e.name.clone()).collect();
        names.sort();
        let codes = out
            .notes
            .get(ADAPTER)
            .map(|n| n.iter().map(|n| n.code.clone()).collect())
            .unwrap_or_default();
        (names, codes)
    }

    #[test]
    fn unread_or_linked_configs_claim_no_routes() {
        let page = ("web/app/page.tsx", "export default function Home() {}\n");
        let known = [package("web")];
        // A symlinked config is not read: no routes, one note.
        let linked = inventory(&[("web/package.json", NEXT), page], &["web/next.config.js"]);
        assert_eq!(
            routes(&linked, &known),
            (vec![], vec!["route_files_unresolved".into()])
        );
        // A regular config that was not kept is not read either.
        let mut unkept = inventory(
            &[
                ("web/package.json", NEXT),
                page,
                ("web/next.config.mjs", "export default {}"),
            ],
            &[],
        );
        unkept.kept.remove(b"web/next.config.mjs".as_slice());
        assert_eq!(
            routes(&unkept, &known),
            (vec![], vec!["route_files_unresolved".into()])
        );
        // pageExtensions in the config: none either.
        let extensions = inventory(
            &[
                ("web/package.json", NEXT),
                page,
                (
                    "web/next.config.js",
                    "module.exports = { pageExtensions: ['page.tsx'] }",
                ),
            ],
            &[],
        );
        assert_eq!(
            routes(&extensions, &known),
            (vec![], vec!["route_files_unresolved".into()])
        );
        // A linked middleware still gets its note.
        let middleware = inventory(&[("web/package.json", NEXT), page], &["web/middleware.ts"]);
        assert_eq!(
            routes(&middleware, &known),
            (vec!["/".into()], vec!["middleware_unanalyzed".into()])
        );
    }

    #[test]
    fn unrepresentable_paths_and_nested_apps_are_never_claimed() {
        let long = format!("web/app/{}/page.tsx", "x".repeat(300));
        let inv = inventory(
            &[
                ("web/package.json", NEXT),
                ("web/app/page.tsx", "export default function Home() {}\n"),
                (long.as_str(), "export default function Long() {}\n"),
                (
                    "web/app/docs /page.tsx",
                    "export default function Docs() {}\n",
                ),
                // A nested Next.js package inside the outer app's router.
                ("web/app/inner/package.json", NEXT),
                (
                    "web/app/inner/app/page.tsx",
                    "export default function Inner() {}\n",
                ),
            ],
            &[],
        );
        let (names, codes) = routes(&inv, &[package("web"), package("web/app/inner")]);
        // `/` twice: the outer app's and the inner app's own root; never `/inner/app`.
        assert_eq!(names, vec!["/".to_string(), "/".into()]);
        assert_eq!(
            codes
                .iter()
                .filter(|c| *c == "route_path_unrepresentable")
                .count(),
            2
        );
    }

    #[test]
    fn app_and_pages_pick_their_src_folders_separately() {
        let inv = inventory(
            &[
                ("package.json", NEXT),
                ("pages/about.tsx", "export default function About() {}\n"),
                ("src/app/page.tsx", "export default function Home() {}\n"),
            ],
            &[],
        );
        assert_eq!(
            routes(&inv, &[package("")]).0,
            vec!["/".to_string(), "/about".into()]
        );
    }

    #[test]
    fn config_words_are_identifiers() {
        assert!(mentions(b"const c = { basePath: '/x' }", b"basePath"));
        assert!(!mentions(b"const myBasePath = 1", b"basePath"));
        assert!(!mentions(b"const basePathname = 1", b"basePath"));
    }
}
