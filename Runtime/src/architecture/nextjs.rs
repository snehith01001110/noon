//! SM14.1: Next.js routes. A package whose `package.json` depends on `next`
//! registers its file-system routes: app-router pages and route handlers
//! (`app/**/page.*`, `app/**/route.*`) and pages-router pages and API routes
//! (`pages/**`). Each route is a `component` named by its URL pattern that owns
//! its file; the package `registers` it with that pattern as the label.
//!
//! Only what the files declare is claimed. Route groups `(x)` leave the path;
//! private folders `_x`, parallel-slot content `@x` and special files are not
//! routes; intercepting routes are withheld with a note. Handler methods come
//! from the file's own export statements; a star re-export declares none. A
//! `next.config` that names `basePath` or `i18n` makes every path relative to
//! something unknown, so registrations lose their label; one that names
//! `pageExtensions` changes which files are routes, so none are claimed. A
//! middleware file only gets a note: what it rewrites or redirects is withheld,
//! and the routes stay.
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::packages::{b64, join, record_id, text, Budget, Builder, Cite, Declarations, Placement};
use super::text::encode_path;
use serde_json::Value;
use std::collections::BTreeMap;

pub const ADAPTER: &str = "nextjs";
pub const VERSION: u64 = 1;
/// Next.js's default page extensions.
const EXTENSIONS: [&str; 4] = ["tsx", "ts", "jsx", "js"];
const METHODS: [&str; 7] = ["GET", "HEAD", "POST", "PUT", "DELETE", "PATCH", "OPTIONS"];
const CONFIGS: [&str; 5] = [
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
/// Routes per app, and the bytes of one file scanned for exports.
const MAX_ROUTES: usize = 4096;
const MAX_SCAN: usize = 512 * 1024;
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

/// Exported handler methods and the byte spans of the lines declaring them.
struct Exports {
    methods: Vec<&'static str>,
    star: bool,
    spans: Vec<(usize, usize)>,
}

fn lines(source: &[u8]) -> impl Iterator<Item = (usize, &[u8])> {
    let mut at = 0;
    source[..source.len().min(MAX_SCAN)]
        .split(|b| *b == b'\n')
        .map(move |line| {
            let start = at;
            at += line.len() + 1;
            (start, line)
        })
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

/// The methods a route handler exports, from its top-level export lines.
fn exports(source: &[u8]) -> Exports {
    let mut out = Exports {
        methods: Vec::new(),
        star: false,
        spans: Vec::new(),
    };
    for (start, line) in lines(source) {
        let trimmed = line.trim_ascii();
        let Some(rest) = trimmed.strip_prefix(b"export ") else {
            continue;
        };
        let span = (start, start + line.trim_ascii_end().len());
        let rest = rest.trim_ascii_start();
        let mut found = Vec::new();
        if rest.starts_with(b"*") {
            out.star = true;
            out.spans.push(span);
            continue;
        }
        if let Some(body) = rest.strip_prefix(b"{") {
            let body = &body[..body.iter().position(|b| *b == b'}').unwrap_or(body.len())];
            for item in body.split(|b| *b == b',') {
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
        } else {
            let rest = rest
                .strip_prefix(b"async ")
                .map(<[u8]>::trim_ascii_start)
                .unwrap_or(rest);
            for keyword in [&b"function "[..], b"const ", b"let ", b"var "] {
                if let Some(name) = rest.strip_prefix(keyword) {
                    found.extend(method(identifier(name.trim_ascii_start())));
                }
            }
        }
        if !found.is_empty() {
            for m in found {
                if !out.methods.contains(&m) {
                    out.methods.push(m);
                }
            }
            out.spans.push(span);
        }
    }
    out.methods
        .sort_by_key(|m| METHODS.iter().position(|x| x == m));
    out
}

/// The span of the line that declares a page: its default export, else its first
/// export, else its first line.
fn declaring_line(source: &[u8]) -> Option<(usize, usize)> {
    let mut first_export = None;
    let mut first_line = None;
    for (start, line) in lines(source) {
        let trimmed = line.trim_ascii();
        let span = (start, start + line.trim_ascii_end().len());
        if first_line.is_none() && !trimmed.is_empty() {
            first_line = Some(span);
        }
        if trimmed.starts_with(b"export default") {
            return Some(span);
        }
        if first_export.is_none() && trimmed.starts_with(b"export ") {
            first_export = Some(span);
        }
    }
    first_export.or(first_line)
}

/// The first line of `source` naming `word` as an identifier.
fn mentions(source: &[u8], word: &[u8]) -> Option<(usize, usize)> {
    lines(source)
        .find(|(_, line)| {
            line.windows(word.len()).enumerate().any(|(i, w)| {
                w == word
                    && (i == 0 || !(line[i - 1].is_ascii_alphanumeric() || line[i - 1] == b'_'))
                    && line
                        .get(i + word.len())
                        .is_none_or(|b| !(b.is_ascii_alphanumeric() || *b == b'_'))
            })
        })
        .map(|(start, line)| (start, start + line.trim_ascii_end().len()))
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
    let shape = if dirs.first() == Some(&&b"api"[..]) {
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
    let mut apps: Vec<(Vec<u8>, String)> = known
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
        .filter(|(dir, _)| depends_on_next(inventory, dir))
        .collect();
    apps.sort();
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
        app(&mut b, &dir, &package);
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

fn app(b: &mut Builder, dir: &[u8], package: &str) {
    let inventory = b.inventory;
    let prefix: Vec<u8> = if dir.is_empty() {
        Vec::new()
    } else {
        [dir, b"/"].concat()
    };
    let files: Vec<&[u8]> = inventory
        .entries
        .iter()
        .filter(|e| matches!(e.kind, Kind::Regular { .. }))
        .filter_map(|e| e.path.strip_prefix(prefix.as_slice()))
        .filter(|rel| !rel.split(|b| *b == b'/').any(|p| p == b"node_modules"))
        .collect();
    let rooted = files
        .iter()
        .any(|f| f.starts_with(b"app/") || f.starts_with(b"pages/"));
    let (app_dir, pages_dir): (&[u8], &[u8]) = if rooted {
        (b"app/", b"pages/")
    } else {
        (b"src/app/", b"src/pages/")
    };

    // Configuration that changes paths or route files.
    let mut unprefixed = None;
    for name in CONFIGS {
        let path = join(dir, name.as_bytes());
        if !b.has_file(&path) {
            continue;
        }
        let Some(source) = inventory.kept.get(&path) else {
            unprefixed.get_or_insert((path.clone(), None, "was not read"));
            continue;
        };
        if mentions(source, b"pageExtensions").is_some() {
            b.note_about(
                ADAPTER,
                "route_files_unresolved",
                format!("{name} sets pageExtensions, so which files are routes is not claimed."),
                Some(&path),
                package,
            );
            return;
        }
        for word in [&b"basePath"[..], b"i18n"] {
            if let Some(span) = mentions(source, word) {
                unprefixed.get_or_insert((path.clone(), Some(span), "names basePath or i18n"));
            }
        }
    }
    if let Some((path, _, why)) = &unprefixed {
        let name = String::from_utf8_lossy(path.rsplit(|b| *b == b'/').next().unwrap_or(path))
            .into_owned();
        b.note_about(
            ADAPTER,
            "route_prefix_unresolved",
            format!("{name} {why}, so route paths may carry a prefix; registrations have no path label."),
            Some(path),
            package,
        );
    }
    for root in [&b""[..], b"src/"] {
        for name in MIDDLEWARE {
            let path = join(dir, &[root, name.as_bytes()].concat());
            if b.has_file(&path) {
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
                route.file = join(dir, rel);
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
                let methods = found
                    .as_ref()
                    .map(|e| e.methods.join(", "))
                    .filter(|m| !m.is_empty());
                let spans = found.map(|e| e.spans).unwrap_or_default();
                let spans = if spans.is_empty() {
                    source.and_then(declaring_line).into_iter().collect()
                } else {
                    spans
                };
                let detail = match methods {
                    Some(methods) => format!("Next.js route handler · {methods}"),
                    None => "Next.js route handler · methods not declared".into(),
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
                .map(|s| (route.file.as_slice(), Some(*s)))
                .collect()
        };
        let id = record_id(
            ADAPTER,
            format!("route:{}:{}", b64(dir), b64(route.pattern.as_bytes())),
        );
        let name = text(&route.pattern, 256, "/");
        if !b.entity(
            ADAPTER,
            id.clone(),
            EntityKind::Component,
            name,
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
    fn handler_methods_come_from_export_lines() {
        let e = exports(b"export const runtime = \"edge\"\nexport async function GET(req) {}\nexport const POST = async () => {}\n// export function PUT() {}\nexport { a as DELETE, b as helper, PATCH }\n");
        assert_eq!(e.methods, vec!["GET", "POST", "DELETE", "PATCH"]);
        assert!(!e.star && e.spans.len() == 3);
        let star = exports(b"export * from \"../items/route\"\n");
        assert!(star.star && star.methods.is_empty());
        let none = exports(b"const GET = 1\nexport default handler\n");
        assert!(none.methods.is_empty() && !none.star);
    }

    #[test]
    fn config_words_are_identifiers() {
        assert!(mentions(b"const c = { basePath: '/x' }", b"basePath").is_some());
        assert!(mentions(b"const myBasePath = 1", b"basePath").is_none());
        assert!(mentions(b"const basePathname = 1", b"basePath").is_none());
    }
}
