//! SM14.4: the dependency lens for JavaScript and TypeScript. The existing web
//! resolution (`js_index` parsing and `web_resolve`: relative paths, tsconfig
//! `paths`, workspace exports, CommonJS `require`, HTML module scripts) resolves
//! the repository's imports to files, in its architecture mode (solution-style
//! configurations, no machine-speed time budgets). Each file belongs to its owner
//! by the publication's ownership rule (PROTOCOL "Ownership"), and one `imports`
//! relation joins two owners, proved by up to 16 import statements and counting
//! all of them. Stylesheets, assets and module URLs are resources, not
//! dependencies, and are left out; what does not resolve is counted in notes.
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::packages::{Budget, Builder, Cite, Declarations, Placement};
use std::collections::BTreeMap;
use std::time::{Duration, Instant};

pub const ADAPTER: &str = "web_imports";
/// 2: an `analysis_budget` note when a deterministic budget left imports out,
/// so the map says it's partial (P0.4).
pub const VERSION: u64 = 2;
/// Import kinds that are code dependencies (`js_index` edge kinds).
pub(crate) const CODE: [&str; 5] = [
    "import",
    "type_import",
    "commonjs_require",
    "html_script",
    // SM24: `import("./literal.js")`.
    "dynamic_import",
];
/// Proof steps per relation, and notes kept.
const MAX_PROOF: usize = 16;
const MAX_NOTES: usize = 32;
/// Time limits far above normal use, so the analyzer's byte, record, node and
/// resolution budgets (deterministic) decide what is read, not the machine's
/// speed. The worker's own deadline (120 s) bounds the whole run.
const DEADLINE: Duration = Duration::from_secs(60);
const FILE_TIME: Duration = Duration::from_secs(5);

/// An import statement: the importing file, its location and the specifier.
type Statement = (Vec<u8>, crate::js_index::Location, String);
/// A byte range in a file, when the file's content is kept.
type Span = Option<(usize, usize)>;

fn rank(kind: EntityKind) -> u8 {
    match kind {
        EntityKind::Repository => 0,
        EntityKind::SourceGroup => 1,
        _ => 2,
    }
}

/// The owner of each owned path: on the same path, any other kind beats
/// `source_group`, which beats `repository`; then the byte-smallest ID.
pub(super) fn owners(entities: &[Entity]) -> BTreeMap<Vec<u8>, &Entity> {
    let mut out: BTreeMap<Vec<u8>, &Entity> = BTreeMap::new();
    for entity in entities {
        for owned in &entity.owned_paths {
            let Ok(path) = super::text::decode_path(owned, true) else {
                continue;
            };
            let better = match out.get(&path) {
                None => true,
                Some(current) => {
                    (rank(entity.kind), std::cmp::Reverse(entity.id.as_bytes()))
                        > (rank(current.kind), std::cmp::Reverse(current.id.as_bytes()))
                }
            };
            if better {
                out.insert(path, entity);
            }
        }
    }
    out
}

/// The owner of `path`: the longest owned path that is the path itself or one of
/// its directories, then the repository root.
pub(super) fn owner_of<'e>(
    owners: &BTreeMap<Vec<u8>, &'e Entity>,
    path: &[u8],
) -> Option<&'e Entity> {
    if let Some(e) = owners.get(path) {
        return Some(e);
    }
    let mut end = path.len();
    while let Some(slash) = path[..end].iter().rposition(|b| *b == b'/') {
        if let Some(e) = owners.get(&path[..slash]) {
            return Some(e);
        }
        end = slash;
    }
    owners.get(&b""[..]).copied()
}

/// Whether an HTML document loads a module script (`<script type="module">`).
pub(super) fn module_page(source: &[u8]) -> bool {
    let lower = source.to_ascii_lowercase();
    let has = |needle: &[u8]| lower.windows(needle.len()).any(|w| w == needle);
    has(b"<script") && (has(b"type=\"module\"") || has(b"type='module'") || has(b"type=module"))
}

/// The first `<script` line of a page, for its citation.
fn script_line(source: &[u8]) -> Option<(usize, usize)> {
    let lower = source.to_ascii_lowercase();
    let at = lower.windows(7).position(|w| w == b"<script")?;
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
    let begin = start
        + source[start..at]
            .iter()
            .take_while(|b| b.is_ascii_whitespace())
            .count();
    (end > begin).then_some((begin, end))
}

/// The byte span of the line holding the import at 1-based `line` and UTF-8
/// byte `column` (the analyzer's location, with JavaScript line terminators:
/// LF, CR, CRLF, U+2028, U+2029), without leading whitespace or the terminator.
fn span(starts: &[usize], source: &[u8], line: usize, column: usize) -> Option<(usize, usize)> {
    let start = *starts.get(line.checked_sub(1)?)?;
    let next = starts.get(line).copied().unwrap_or(source.len());
    let at = start + column.checked_sub(1)?;
    if at >= next {
        return None;
    }
    let text = &source[start..next];
    let terminator = if text.ends_with(b"\r\n") {
        2
    } else if text.ends_with(b"\n") || text.ends_with(b"\r") {
        1
    } else if text.ends_with("\u{2028}".as_bytes()) || text.ends_with("\u{2029}".as_bytes()) {
        3
    } else {
        0
    };
    let end = (next - terminator).max(at + 1);
    let begin = start
        + source[start..at]
            .iter()
            .take_while(|b| b.is_ascii_whitespace())
            .count();
    Some((begin, end))
}

/// Builds `imports` between the owners of the repository's JavaScript and
/// TypeScript sources. `known` holds every entity of the publication so far.
/// P0.4: one `analysis_budget` sentence, which makes the map read "Partial
/// map", when one of an import analyzer's deterministic budgets (sizes and
/// counts in `deterministic`) left out imports the user cares about: it cut a
/// file that is the project's own source in one of `languages` (by
/// `structure::code_language`; not JSON, CSS or HTML, and not minified,
/// vendored or generated code, which never make a map partial, SM21), or it
/// cut without naming a file, or its per-file records were lost when the
/// recorder overflowed: both show as the code's count exceeding what the
/// per-file records hold, since every cut adds to the count whether or not
/// its file is recorded. Time limits are safety limits that vary with the machine (until
/// EN3 replaces them), so they leave their own note only. The detailed notes
/// follow, one per budget.
pub(super) fn note_import_limits(
    b: &mut Builder,
    adapter: &'static str,
    analysis: &crate::js_index::Analysis,
    peripheral: &std::collections::BTreeSet<Vec<u8>>,
    deterministic: &[&str],
    languages: &[&str],
    what: &str,
) {
    let observed = &analysis.observations;
    let own = |path: &[u8]| {
        !peripheral.contains(path)
            && super::structure::code_language(path).is_some_and(|(l, _)| languages.contains(&l))
    };
    let limited = analysis
        .diagnostics
        .iter()
        .filter(|d| d.count > 0 && deterministic.contains(&d.code.as_str()))
        .any(|d| {
            let mut on_paths = 0usize;
            let mut cut_own = false;
            for (path, codes) in &observed.paths {
                if let Some(n) = codes.get(&d.code) {
                    on_paths += n;
                    cut_own |= own(path);
                }
            }
            cut_own || d.count > on_paths
        });
    if limited {
        b.note(
            adapter,
            "analysis_budget",
            format!("Some {what} aren't shown because the analysis reached its limits; Map coverage lists them."),
            None,
        );
    }
}

pub fn declarations(inventory: &Inventory, budget: Budget, known: &[Entity]) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known {
        b.know(&entity.id);
    }
    if !inventory
        .entries
        .iter()
        .any(|e| crate::js_index::supported(&e.path))
    {
        return b.out;
    }
    let files: BTreeMap<Vec<u8>, &'static str> = inventory
        .entries
        .iter()
        .map(|e| {
            let kind = match e.kind {
                Kind::Regular { .. } => "regular",
                Kind::Symlink { .. } => "symlink",
                Kind::Gitlink { .. } => "gitlink",
                Kind::Other => "other",
            };
            (e.path.clone(), kind)
        })
        .collect();
    let mut analyzer =
        crate::js_index::Analyzer::for_architecture(Instant::now() + DEADLINE, FILE_TIME);
    // Web sources over the per-file limit, which the file-budget note names (SM21).
    let mut too_large: Vec<&[u8]> = Vec::new();
    for entry in &inventory.entries {
        let Kind::Regular { digest, size, .. } = &entry.kind else {
            continue;
        };
        if !crate::js_index::supported(&entry.path) {
            continue;
        }
        let source = inventory.kept.get(&entry.path).map(Vec::as_slice);
        // Unread but within the per-file limit: the repository's analysis budget
        // left it out, which the 1 MiB file-budget note must not claim.
        if source.is_none() && *size <= super::inventory::DEFAULT_LIMITS.max_kept_file_bytes {
            analyzer.observe_unread(&entry.path);
            continue;
        }
        if source.is_none() {
            too_large.push(&entry.path);
        }
        let _ = analyzer.observe_cached(
            &entry.path,
            "regular",
            digest,
            source,
            None,
            source.map(<[u8]>::len),
        );
    }
    // SM24: a page that loads module scripts is a component of whatever owns it,
    // owning its file, so its script imports start from the page.
    let base = owners(known);
    let mut pages: Vec<Entity> = Vec::new();
    for (path, source) in &inventory.kept {
        if !(path.ends_with(b".html") || path.ends_with(b".htm")) || !module_page(source) {
            continue;
        }
        let Some(container) = owner_of(&base, path).map(|e| (e.id.clone(), e.kind)) else {
            continue;
        };
        let id =
            super::packages::record_id(ADAPTER, format!("page:{}", super::packages::b64(path)));
        let name = String::from_utf8_lossy(path.rsplit(|b| *b == b'/').next().unwrap_or(path))
            .into_owned();
        let cite = script_line(source);
        if b.entity(
            ADAPTER,
            id.clone(),
            EntityKind::Component,
            super::packages::text(&name, 256, "page"),
            vec![super::text::encode_path(path)],
            (path.as_slice(), cite),
            None,
            None,
        ) {
            b.detail(&id, "Web page");
            // The repository holds only folder groups; a page there has no container.
            if container.1 != EntityKind::Repository {
                b.relation(
                    ADAPTER,
                    Family::Contains,
                    &container.0,
                    &id,
                    None,
                    Vec::new(),
                );
            }
            if let Some(entity) = b.out.entities.iter().find(|e| e.id == id) {
                pages.push(entity.clone());
            }
        }
    }
    // Membership: every file's owner (total, because the repository owns "").
    let with_pages: Vec<Entity> = known.iter().chain(pages.iter()).cloned().collect();
    let owners = owners(&with_pages);
    let project = "architecture";
    let mut membership: BTreeMap<Vec<u8>, String> = BTreeMap::new();
    let mut by_file_id: BTreeMap<String, Vec<u8>> = BTreeMap::new();
    for path in files.keys() {
        if let Some(owner) = owner_of(&owners, path) {
            membership.insert(path.clone(), owner.id.clone());
        }
        by_file_id.insert(
            atlas_syntax::common::identity("file", project, path),
            path.clone(),
        );
    }
    if membership.len() != files.len() {
        return b.out;
    }
    let analysis = analyzer.finish_membership(project, &files, &membership);
    // Owner pairs, with every import statement between them.
    let mut pairs: BTreeMap<(String, String), Vec<Statement>> = BTreeMap::new();
    for edge in &analysis.edges {
        if !CODE.contains(&edge.kind) || edge.source_area_id == edge.target_area_id {
            continue;
        }
        let evidence = analysis
            .evidence
            .get(&edge.id)
            .map_or(&edge.evidence_sample[..], Vec::as_slice);
        let list = pairs
            .entry((edge.source_area_id.clone(), edge.target_area_id.clone()))
            .or_default();
        for item in evidence {
            if let Some(path) = by_file_id.get(&item.source_file_id) {
                list.push((
                    path.clone(),
                    item.source_location.clone(),
                    item.import_specifier.clone(),
                ));
            }
        }
    }
    let mut starts: BTreeMap<Vec<u8>, Vec<usize>> = BTreeMap::new();
    for ((source, target), mut statements) in pairs {
        if statements.is_empty() {
            continue;
        }
        statements.sort_by(|a, b| (&a.0, a.1.line, a.1.column).cmp(&(&b.0, b.1.line, b.1.column)));
        let total = statements.len() as u64;
        let mut cites: Vec<(Vec<u8>, Span, String)> = Vec::new();
        for (path, at, specifier) in statements.iter().take(MAX_PROOF) {
            let span = inventory.kept.get(path).and_then(|s| {
                let starts = starts
                    .entry(path.clone())
                    .or_insert_with(|| crate::js_index::line_starts(s));
                span(starts, s, at.line, at.column)
            });
            cites.push((path.clone(), span, specifier.clone()));
        }
        let proof: Vec<(Cite, Option<String>)> = cites
            .iter()
            .map(|(path, span, specifier)| {
                let claim = super::packages::text(&format!("imports {specifier}"), 256, "imports");
                ((path.as_slice(), *span), Some(claim))
            })
            .collect();
        let added = b.relation_with(
            ADAPTER,
            Family::Imports,
            &source,
            &target,
            proof,
            Placement::default(),
            Vec::new(),
        );
        if added {
            // The proof lists at most 16 statements; the count covers them all.
            if let Some(r) = b
                .out
                .relations
                .iter_mut()
                .rev()
                .find(|r| r.adapter == ADAPTER && r.source == source && r.target == target)
            {
                r.evidence_count = r.evidence_count.max(total);
            }
        }
    }
    note_import_limits(
        &mut b,
        ADAPTER,
        &analysis,
        &inventory.peripheral,
        &[
            "javascript_file_budget",
            "javascript_scan_budget",
            "javascript_node_budget",
            "dependency_record_budget",
            "dependency_evidence_budget",
            "dependency_overview_budget",
        ],
        &["JavaScript", "TypeScript"],
        "web imports",
    );
    for diagnostic in analysis
        .diagnostics
        .iter()
        .filter(|d| d.count > 0 && d.code != "dependency_analysis_unavailable")
        .take(MAX_NOTES)
    {
        // This analyzer's time limits are safety limits, not the graph's budgets.
        let message = match diagnostic.code.as_str() {
            "javascript_time_budget" => "Web parsing reached its safety time limit (60 s per scan, 5 s per file).".to_owned(),
            // SM24: literal dynamic imports are followed in the map.
            "dynamic_imports_unsupported" => {
                "dynamic imports with a computed target (a template with ${…}, or a variable) aren't followed.".to_owned()
            }
            _ => diagnostic.message.clone(),
        };
        let named = diagnostic.code == "javascript_file_budget" && !too_large.is_empty();
        let message = if named {
            // Name the files (SM21): up to three, then how many more.
            let shown: Vec<String> = too_large
                .iter()
                .take(3)
                .map(|p| String::from_utf8_lossy(p).into_owned())
                .collect();
            let more = too_large.len().saturating_sub(shown.len());
            let more = if more > 0 {
                format!(" and {more} more")
            } else {
                String::new()
            };
            let (files, verb) = if diagnostic.count == 1 {
                ("web source", "isn't")
            } else {
                ("web sources", "aren't")
            };
            format!(
                "{} × {files} over 1 MiB {verb} parsed: {}{more}.",
                diagnostic.count,
                shown.join(", ")
            )
        } else {
            format!("{} × {}", diagnostic.count, message)
        };
        b.note(
            ADAPTER,
            &diagnostic.code,
            message,
            named.then(|| too_large[0]),
        );
    }
    let relations = b
        .out
        .relations
        .iter()
        .filter(|r| r.adapter == ADAPTER)
        .count() as u64;
    b.out.counts.insert(ADAPTER, (0, relations));
    b.out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entity(id: &str, kind: EntityKind, path: &str) -> Entity {
        Entity {
            id: id.into(),
            kind,
            name: id.into(),
            adapter: "x".into(),
            owned_paths: vec![super::super::text::encode_path(path.as_bytes())],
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

    #[test]
    fn the_longest_owned_path_wins_and_packages_beat_groups_on_the_same_path() {
        let all = [
            entity("structure:repo", EntityKind::Repository, ""),
            entity("npm:pkg", EntityKind::Library, "packages/a"),
            entity("structure:g.a", EntityKind::SourceGroup, "packages/a"),
            entity("structure:g.src", EntityKind::SourceGroup, "packages/a/src"),
            entity(
                "express:r",
                EntityKind::Component,
                "packages/a/src/routes.ts",
            ),
        ];
        let owners = owners(&all);
        let of = |p: &str| owner_of(&owners, p.as_bytes()).map(|e| e.id.as_str());
        assert_eq!(of("packages/a/index.ts"), Some("npm:pkg"));
        assert_eq!(of("packages/a/src/x/y.ts"), Some("structure:g.src"));
        assert_eq!(of("packages/a/src/routes.ts"), Some("express:r"));
        assert_eq!(of("packages/ab/x.ts"), Some("structure:repo"));
        assert_eq!(of("README.md"), Some("structure:repo"));
    }

    #[test]
    fn unread_sources_name_the_budget_that_left_them_out() {
        use crate::architecture::inventory::{Entry, Stats};
        let regular = |path: &str, size: u64| Entry {
            path: path.as_bytes().to_vec(),
            kind: Kind::Regular {
                digest: [1; 32],
                size,
                executable: false,
                oversized: false,
            },
        };
        let inventory = Inventory {
            entries: vec![
                regular("a.ts", 20),
                regular("b.ts", 2_000),
                regular("big.ts", 2 << 20),
            ],
            kept: [(b"a.ts".to_vec(), b"import b from './b'\n".to_vec())]
                .into_iter()
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        };
        let known = [entity("structure:repo", EntityKind::Repository, "")];
        let out = declarations(
            &inventory,
            Budget {
                entities: 100,
                relations: 100,
                bytes: 1 << 20,
            },
            &known,
        );
        let codes: Vec<&str> = out
            .notes
            .values()
            .flatten()
            .map(|n| n.code.as_str())
            .collect();
        let message = |code: &str| {
            out.notes
                .values()
                .flatten()
                .find(|n| n.code == code)
                .map(|n| n.message.clone())
                .unwrap_or_default()
        };
        assert!(
            message("javascript_analysis_budget").starts_with("1 ×"),
            "{codes:?}"
        );
        assert!(
            message("javascript_file_budget") == "1 × web source over 1 MiB isn't parsed: big.ts.",
            "{codes:?}"
        );
        // P0.4: a deterministic budget that left imports out makes the map partial.
        assert_eq!(
            message("analysis_budget"),
            "Some web imports aren't shown because the analysis reached its limits; Map coverage lists them.",
            "{codes:?}"
        );
    }

    #[test]
    fn only_the_projects_own_cut_sources_make_the_map_partial() {
        // P0.4: the review's cases. A scan budget spent on JSON, or a vendored
        // bundle over a node budget, says nothing about the project's imports.
        let inventory = Inventory {
            entries: Vec::new(),
            kept: Default::default(),
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Default::default(),
            peripheral: [b"static/vendor/big.min.js".to_vec()].into_iter().collect(),
            attributes_unread: false,
        };
        let budget = Budget {
            entities: 10,
            relations: 10,
            bytes: 1 << 20,
        };
        // (code, count, the files it cut) per diagnostic; `incomplete` overflows
        // the per-file records.
        let noted = |cuts: &[(&str, usize, &[&str])], incomplete: bool| {
            let mut observations = atlas_syntax::common::Observations::default();
            for (code, _, paths) in cuts {
                for path in *paths {
                    observations.record(path.as_bytes(), code, 1);
                }
            }
            observations.incomplete = incomplete;
            let analysis = crate::js_index::Analysis {
                observations,
                coverage: "partial",
                diagnostics: cuts
                    .iter()
                    .map(|(code, count, _)| crate::js_index::diagnostic(code, *count))
                    .collect(),
                edges: Vec::new(),
                evidence: Default::default(),
            };
            let mut b = Builder::new(&inventory, budget);
            note_import_limits(
                &mut b,
                ADAPTER,
                &analysis,
                &inventory.peripheral,
                &[
                    "javascript_scan_budget",
                    "javascript_node_budget",
                    "dependency_record_budget",
                ],
                &["JavaScript", "TypeScript"],
                "web imports",
            );
            b.out
                .notes
                .values()
                .flatten()
                .any(|n| n.code == "analysis_budget")
        };
        assert!(noted(
            &[("javascript_scan_budget", 2, &["data/a.json", "src/app.ts"])],
            false
        ));
        assert!(!noted(
            &[("javascript_scan_budget", 2, &["data/a.json", "data/b.json"])],
            false
        ));
        assert!(!noted(
            &[("javascript_node_budget", 1, &["static/vendor/big.min.js"])],
            false
        ));
        // A cut without a file (records spent while resolving) counts.
        assert!(noted(
            &[("dependency_record_budget", 3, &["src/app.ts"][..0])],
            false
        ));
        // A time limit varies with the machine: its own note only.
        assert!(!noted(
            &[("javascript_time_budget", 2, &["src/app.ts"])],
            false
        ));
        // Records lost to an overflowing recorder still count: the code's count
        // exceeds what the per-file records hold.
        assert!(noted(
            &[("javascript_scan_budget", 5000, &["data/a.json"])],
            true
        ));
        // An overflowing recorder alone doesn't: a fully recorded cut of data
        // stays complete (the review's `bigvendored` probe).
        assert!(!noted(
            &[("javascript_node_budget", 1, &["static/vendor/big.min.js"])],
            true
        ));
        assert!(!noted(&[("javascript_scan_budget", 0, &[])], false));
    }

    #[test]
    fn spans_cover_the_import_line_with_javascript_line_terminators() {
        let source = "import a from './a'\r  import b from './b'\u{2028}x".as_bytes();
        let starts = crate::js_index::line_starts(source);
        // Line 2, the specifier's quote at column 17.
        let (begin, end) = span(&starts, source, 2, 17).unwrap();
        assert_eq!(&source[begin..end], b"import b from './b'");
        assert_eq!(span(&starts, source, 2, 99), None);
        assert_eq!(span(&starts, source, 9, 1), None);
    }
}
