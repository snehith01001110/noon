//! SM22: the dependency lens for Python. The legacy graph's resolver
//! (`python_index`: static module-level imports to exact repository modules,
//! nearest package boundary, Hatch and setuptools roots) runs in its
//! architecture mode (no machine-speed time budgets). Each file belongs to its
//! owner by the publication's ownership rule (PROTOCOL "Ownership"), and one
//! `imports` relation joins two owners, proved by up to 16 import statements and
//! counting all of them. Imports inside functions, conditions or `try` blocks,
//! dynamic imports and what doesn't resolve are counted in notes.
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::packages::{Budget, Builder, Cite, Declarations, Placement};
use super::webimports::{owner_of, owners};
use std::collections::BTreeMap;
use std::time::{Duration, Instant};

pub const ADAPTER: &str = "python_imports";
/// 2: an `analysis_budget` note when a deterministic budget left imports out,
/// so the map says it's partial (P0.4).
pub const VERSION: u64 = 2;
/// Proof steps per relation, and notes kept.
const MAX_PROOF: usize = 16;
const MAX_NOTES: usize = 32;
/// Safety limits far above normal use; the worker's own deadline (120 s) bounds
/// the whole run.
const DEADLINE: Duration = Duration::from_secs(60);
const FILE_TIME: Duration = Duration::from_secs(5);

/// The map's words for the resolver's notes (Map coverage is read by users),
/// each naming what its count counts; other codes keep the resolver's sentence.
fn plain(code: &str) -> Option<&'static str> {
    Some(match code {
        // Counted per import statement.
        "python_unresolved_imports" => {
            "imports don't resolve to a module in this repository (installed or namespace packages, for example)."
        }
        "python_builtin_imports" => "imports of Python's built-in modules aren't repository dependencies.",
        "python_package_membership_unsupported" => {
            "imports name packages the project doesn't declare, so they are treated as installed dependencies."
        }
        "python_ambiguous_imports" => "imports could mean more than one module here, so none is chosen.",
        "python_relative_scope_unresolved" => "relative imports have no unique package, or leave their package.",
        "python_module_name_unsupported" => "imports have a module name the map can't read.",
        "python_from_bindings_unresolved" => {
            "from-imports name a package: the map links the package, not each name imported from it."
        }
        "python_star_bindings_unresolved" => {
            "star imports (from … import *) link their module, not the names they bring in."
        }
        "python_nested_imports_unsupported" => {
            "imports inside functions, classes, conditions or try blocks aren't drawn, because they may not run."
        }
        "python_package_scope_unavailable" => {
            "imports go through a package whose __init__.py the map can't follow (a star, conditional, dynamic or nested import, a changed import path, or a file that wasn't read), so they aren't followed."
        }
        // Counted per call.
        "python_dynamic_imports_unsupported" => "dynamic imports (importlib, __import__) aren't followed.",
        // Counted per Python file.
        "python_configuration_unavailable" => {
            "Python files are in a project whose packaging the map doesn't read (setup.py, setup.cfg, Poetry, a build backend other than Hatch or setuptools, or a pyproject.toml that couldn't be read), so their imports aren't followed."
        }
        "python_custom_paths_unsupported" => {
            "Python files work with Python's import machinery (sys.path, sys.modules, __path__ and the like), so their imports aren't followed."
        }
        "python_parse_errors" | "python_invalid_utf8" | "python_encoding_unsupported" | "python_legacy_syntax_unsupported" => {
            "Python files couldn't be parsed (syntax errors, Python 2 or an unsupported encoding)."
        }
        "python_time_budget" => {
            "Python files or imports weren't followed: a file was too large to parse (200,000 syntax nodes, or 5 s), or the analysis reached its 60 s safety limit."
        }
        // Counted per pyproject.toml.
        "python_configuration_unsupported" => {
            "pyproject.toml files declare packaging the map doesn't read (Poetry, a build backend other than Hatch or setuptools, or computed package settings)."
        }
        _ => return None,
    })
}

/// An import statement: the importing file, its location and the module.
type Statement = (Vec<u8>, crate::js_index::Location, String);
/// A byte range in a file, when the file's content is kept.
type Span = Option<(usize, usize)>;

/// Line starts as Python counts them (universal newlines): after LF, after CRLF,
/// and after a lone CR.
fn line_starts(source: &[u8]) -> Vec<usize> {
    let mut starts = vec![0];
    for (i, b) in source.iter().enumerate() {
        if *b == b'\n' || (*b == b'\r' && source.get(i + 1) != Some(&b'\n')) {
            starts.push(i + 1);
        }
    }
    starts
}

/// The byte span of the line holding the import at 1-based `line` and byte
/// `column`, without leading whitespace or the terminator.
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

/// Builds `imports` between the owners of the repository's Python modules.
/// `known` holds every entity of the publication so far.
pub fn declarations(inventory: &Inventory, budget: Budget, known: &[Entity]) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known {
        b.know(&entity.id);
    }
    if !inventory.entries.iter().any(|e| e.path.ends_with(b".py")) {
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
        crate::python_index::Analyzer::for_architecture(Instant::now() + DEADLINE, FILE_TIME);
    for entry in &inventory.entries {
        if !matches!(entry.kind, Kind::Regular { .. })
            || !crate::python_index::supported(&entry.path)
        {
            continue;
        }
        // Only content that was read: the structure coverage counts the rest,
        // and an unread module still resolves as an import target (its file is
        // listed), while a package whose initializer wasn't read withholds
        // resolution through it.
        let Some(source) = inventory.kept.get(&entry.path) else {
            continue;
        };
        let _ = analyzer.observe(
            &entry.path,
            "regular",
            Some(source),
            None,
            Some(source.len()),
        );
    }
    // Membership: every file's owner (total, because the repository owns "").
    let owners = owners(known);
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
    let analysis = analyzer.finish(project, &files, &membership);
    // Owner pairs, with every import statement between them.
    let mut pairs: BTreeMap<(String, String), Vec<Statement>> = BTreeMap::new();
    for edge in &analysis.edges {
        if edge.source_area_id == edge.target_area_id {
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
        statements.dedup_by(|a, b| a.0 == b.0 && a.1.line == b.1.line && a.1.column == b.1.column);
        let total = statements.len() as u64;
        let mut cites: Vec<(Vec<u8>, Span, String)> = Vec::new();
        for (path, at, module) in statements.iter().take(MAX_PROOF) {
            let span = inventory.kept.get(path).and_then(|s| {
                let starts = starts.entry(path.clone()).or_insert_with(|| line_starts(s));
                span(starts, s, at.line, at.column)
            });
            cites.push((path.clone(), span, module.clone()));
        }
        let proof: Vec<(Cite, Option<String>)> = cites
            .iter()
            .map(|(path, span, module)| {
                let claim = super::packages::text(&format!("imports {module}"), 256, "imports");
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
    super::webimports::note_import_limits(
        &mut b,
        ADAPTER,
        &analysis,
        &inventory.peripheral,
        &[
            "python_file_budget",
            "python_scan_budget",
            "python_record_budget",
            "python_evidence_budget",
            "python_configuration_budget",
        ],
        &["Python"],
        "Python imports",
    );
    for diagnostic in analysis
        .diagnostics
        .iter()
        .filter(|d| d.count > 0 && d.code != "python_analysis_unavailable")
        .take(MAX_NOTES)
    {
        let message =
            plain(&diagnostic.code).map_or_else(|| diagnostic.message.clone(), str::to_owned);
        b.note(
            ADAPTER,
            &diagnostic.code,
            format!("{} × {}", diagnostic.count, message),
            None,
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
    use crate::architecture::inventory::Stats;

    fn group(id: &str, path: &str) -> Entity {
        Entity {
            id: id.into(),
            kind: EntityKind::SourceGroup,
            name: path.into(),
            adapter: "structure".into(),
            owned_paths: vec![super::super::text::encode_path(path.as_bytes())],
            proof: Vec::new(),
            evidence_count: 0,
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

    fn inventory(files: &[(&str, &str)]) -> Inventory {
        Inventory {
            entries: files
                .iter()
                .map(|(path, text)| super::super::inventory::Entry {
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

    #[test]
    fn imports_join_owners_with_their_statements_and_count_the_rest() {
        let files = [
            ("pkg/__init__.py", ""),
            ("pkg/core.py", "class Core:\n    pass\n"),
            ("pkg/api/__init__.py", ""),
            ("pkg/api/routes.py", "import os\r\n  # comment\r\nfrom pkg.core import Core\r\nfrom ..core import Core\n"),
            ("pkg/api/lazy.py", "def load():\n    import pkg.core\n"),
            ("tests/test_core.py", "import pkg.core\n"),
        ];
        let inventory = inventory(&files);
        let known = [
            group("structure:root", ""),
            group("structure:api", "pkg/api"),
            group("structure:pkg", "pkg"),
            group("structure:tests", "tests"),
        ];
        let out = declarations(&inventory, ROOMY, &known);
        let pairs: Vec<(&str, &str, u64)> = out
            .relations
            .iter()
            .map(|r| (r.source.as_str(), r.target.as_str(), r.evidence_count))
            .collect();
        assert_eq!(
            pairs,
            [
                ("structure:api", "structure:pkg", 2),
                ("structure:tests", "structure:pkg", 1)
            ]
        );
        // Each proof cites the import's line, without the CRLF terminator.
        let api = &out.relations[0];
        let cited: Vec<(u64, u64)> = api
            .proof
            .iter()
            .map(|step| {
                let e = out
                    .evidence
                    .iter()
                    .find(|e| e.id == step.evidence_id)
                    .unwrap();
                (e.start, e.end)
            })
            .collect();
        let source = files[3].1.as_bytes();
        let texts: Vec<&[u8]> = cited
            .iter()
            .map(|(a, b)| &source[*a as usize..*b as usize])
            .collect();
        assert_eq!(
            texts,
            [
                b"from pkg.core import Core".as_slice(),
                b"from ..core import Core"
            ]
        );
        // The function-level import is a note in plain words, not a relation.
        let notes: Vec<&Note> = out.notes.values().flatten().collect();
        let nested = notes
            .iter()
            .find(|n| n.code == "python_nested_imports_unsupported")
            .unwrap();
        assert!(
            nested.message.starts_with("1 × imports inside functions"),
            "{}",
            nested.message
        );
        assert!(notes.iter().any(|n| n.code == "python_builtin_imports"));
    }

    #[test]
    fn notes_name_their_cause_and_unit() {
        // Poetry packaging isn't read: no relation, and the note counts files.
        let files = [
            ("pyproject.toml", "[tool.poetry]\nname = \"x\"\n\n[build-system]\nbuild-backend = \"poetry.core.masonry.api\"\n"),
            ("x/__init__.py", ""),
            ("x/a.py", "from x import b\n"),
            ("x/b.py", ""),
        ];
        let known = [group("structure:root", ""), group("structure:x", "x")];
        let out = declarations(&inventory(&files), ROOMY, &known);
        assert!(out.relations.is_empty());
        let notes: Vec<&Note> = out.notes.values().flatten().collect();
        let unavailable = notes
            .iter()
            .find(|n| n.code == "python_configuration_unavailable")
            .unwrap();
        assert!(
            unavailable
                .message
                .starts_with("3 × Python files are in a project whose packaging"),
            "{}",
            unavailable.message
        );
        assert!(unavailable.message.contains("Poetry"));
        // A star import in a package initializer withholds imports through it.
        let files = [
            ("p/__init__.py", "from .a import *\n"),
            ("p/a.py", ""),
            ("q/use.py", "from p.a import thing\n"),
        ];
        let known = [
            group("structure:root", ""),
            group("structure:p", "p"),
            group("structure:q", "q"),
        ];
        let out = declarations(&inventory(&files), ROOMY, &known);
        assert!(out.relations.is_empty());
        let scope = out
            .notes
            .values()
            .flatten()
            .find(|n| n.code == "python_package_scope_unavailable")
            .unwrap();
        assert!(scope.message.contains("__init__.py"), "{}", scope.message);
    }

    #[test]
    fn the_same_input_gives_the_same_records() {
        let files = [
            ("a/x.py", "from b import y\n"),
            ("b/__init__.py", ""),
            ("b/y.py", ""),
        ];
        let known = [
            group("structure:root", ""),
            group("structure:a", "a"),
            group("structure:b", "b"),
        ];
        let first = declarations(&inventory(&files), ROOMY, &known);
        let mut reversed = files;
        reversed.reverse();
        let second = declarations(&inventory(&reversed), ROOMY, &known);
        assert_eq!(first.relations, second.relations);
        assert_eq!(first.relations.len(), 1);
    }
}
