//! SM23: how the folders of one Swift module depend on each other. Inside a
//! module, Swift has no imports between files; what ties a file to the code it
//! uses are type references. The legacy graph's resolver (`swift_index`:
//! explicit nominal type annotations, inheritance and extensions, resolved only
//! to a unique visible top-level declaration of a statically observed SwiftPM or
//! Xcode target, synchronized folders included) runs in its architecture mode:
//! no machine-speed time budgets, and resolution within the referencing file's
//! own module only (between modules, the manifests' `references` stand).
//!
//! Each file belongs to its owner by the publication's ownership rule, and one
//! `references` relation joins two owners. Its proof cites, for up to 16
//! references, the reference and the declaration it resolves to; the count
//! covers them all. What is shadowed, ambiguous, external or withheld is
//! counted in notes.
use super::inventory::{Inventory, Kind};
use super::model::*;
use super::packages::{Budget, Builder, Cite, Declarations, Placement};
use super::webimports::{owner_of, owners};
use std::collections::BTreeMap;
use std::time::{Duration, Instant};

pub const ADAPTER: &str = "swift_references";
/// 2: an `analysis_budget` note when a deterministic budget left imports out,
/// so the map says it's partial (P0.4).
pub const VERSION: u64 = 2;
/// References cited per relation (each with its declaration), and notes kept.
const MAX_PROOF: usize = 16;
const MAX_NOTES: usize = 32;
/// Safety limits far above normal use; the worker's own deadline (120 s) bounds
/// the whole run.
const DEADLINE: Duration = Duration::from_secs(60);
const FILE_TIME: Duration = Duration::from_secs(5);

/// A reference: the referencing file, its location, the type name, and the
/// declaring file and location.
type Statement = (
    Vec<u8>,
    crate::js_index::Location,
    String,
    Vec<u8>,
    crate::js_index::Location,
);
/// A byte range in a file, when the file's content is kept.
type Span = Option<(usize, usize)>;

/// Line starts as tree-sitter counts rows: after each LF.
fn line_starts(source: &[u8]) -> Vec<usize> {
    std::iter::once(0)
        .chain(
            source
                .iter()
                .enumerate()
                .filter(|(_, b)| **b == b'\n')
                .map(|(i, _)| i + 1),
        )
        .collect()
}

/// The byte span of the line at 1-based `line` holding byte `column`, without
/// leading whitespace or the terminator (a CR before the LF included).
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
    } else {
        usize::from(text.ends_with(b"\n"))
    };
    let end = (next - terminator).max(at + 1);
    let begin = start
        + source[start..at]
            .iter()
            .take_while(|b| b.is_ascii_whitespace())
            .count();
    Some((begin, end))
}

/// The map's words for the resolver's notes; other codes keep its sentence.
fn plain(code: &str) -> Option<&'static str> {
    Some(match code {
        "swift_unresolved_types" => {
            "type references name types outside this module (SDK or packages), nested types, or nothing found here."
        }
        "swift_shadowed_types" | "swift_ambiguous_types" => {
            "type references could mean more than one declaration, so none is chosen."
        }
        "swift_incomplete_module_scope" => {
            "type references are in a module with a file that wasn't read, or a name that may be declared there, so they aren't followed."
        }
        "swift_conditional_or_macro_scope" => {
            "files use conditional compilation or macros, which need the compiler, so their references aren't followed."
        }
        "swift_member_lookup_unsupported" => {
            "type references inside extensions or inherited type bodies need member lookup and aren't followed."
        }
        "swift_attached_attribute_unknown" => {
            "declarations carry attributes that may generate code (macros), so references to them aren't followed."
        }
        "swift_unknown_target_membership" => {
            "Swift files belong to no target, or to more than one, so their references aren't followed."
        }
        "swift_xcode_membership_unsupported" | "swift_package_membership_unsupported" => {
            "targets have membership the map can't read exactly (computed manifests, exceptions or conditions)."
        }
        "swift_semantic_unavailable" => {
            "These links come from Swift syntax, not the compiler; nothing is built or run."
        }
        "swift_parse_errors" | "swift_invalid_utf8" => "Swift files couldn't be parsed.",
        _ => return None,
    })
}

/// Builds `references` between the owners of one module's Swift files. `known`
/// holds every entity of the publication so far.
pub fn declarations(inventory: &Inventory, budget: Budget, known: &[Entity]) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    for entity in known {
        b.know(&entity.id);
    }
    if !inventory
        .entries
        .iter()
        .any(|e| e.path.ends_with(b".swift"))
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
        crate::swift_index::Analyzer::for_architecture(Instant::now() + DEADLINE, FILE_TIME);
    for entry in &inventory.entries {
        if !crate::swift_index::supported(&entry.path) {
            continue;
        }
        // Content that wasn't read (or isn't a regular file) is reported as
        // unavailable, which withholds its module's resolution conservatively.
        let source = match entry.kind {
            Kind::Regular { .. } => inventory.kept.get(&entry.path).map(Vec::as_slice),
            _ => None,
        };
        let kind = if matches!(entry.kind, Kind::Regular { .. }) {
            "regular"
        } else {
            "other"
        };
        let length = source.map(<[u8]>::len).or(Some(0));
        let _ = analyzer.observe(&entry.path, kind, source, None, length);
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
    // Owner pairs, with every reference between them.
    let mut pairs: BTreeMap<(String, String), Vec<Statement>> = BTreeMap::new();
    for edge in &analysis.edges {
        if edge.kind != "swift_type_reference" || edge.source_area_id == edge.target_area_id {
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
            if let (Some(path), Some(target), Some(declared)) = (
                by_file_id.get(&item.source_file_id),
                by_file_id.get(&item.target_file_id),
                item.target_location.as_ref(),
            ) {
                list.push((
                    path.clone(),
                    item.source_location.clone(),
                    item.import_specifier.clone(),
                    target.clone(),
                    declared.clone(),
                ));
            }
        }
    }
    let mut starts: BTreeMap<Vec<u8>, Vec<usize>> = BTreeMap::new();
    let mut line_span = |path: &Vec<u8>, at: &crate::js_index::Location| -> Span {
        let source = inventory.kept.get(path)?;
        let starts = starts
            .entry(path.clone())
            .or_insert_with(|| line_starts(source));
        span(starts, source, at.line, at.column)
    };
    for ((source, target), mut statements) in pairs {
        if statements.is_empty() {
            continue;
        }
        statements.sort_by(|a, b| (&a.0, a.1.line, a.1.column).cmp(&(&b.0, b.1.line, b.1.column)));
        statements.dedup_by(|a, b| a.0 == b.0 && a.1.line == b.1.line && a.1.column == b.1.column);
        // Every site: each reference and each declaration it resolves to.
        let sites: std::collections::BTreeSet<(&[u8], usize)> = statements
            .iter()
            .flat_map(|(path, at, _, declaring, declared)| {
                [
                    (path.as_slice(), at.line),
                    (declaring.as_slice(), declared.line),
                ]
            })
            .collect();
        let total = sites.len() as u64;
        let mut cites: Vec<(Vec<u8>, Span, String)> = Vec::new();
        for (path, at, name, declaring, declared) in statements.iter().take(MAX_PROOF) {
            cites.push((
                path.clone(),
                line_span(path, at),
                format!("uses type {name}"),
            ));
            cites.push((
                declaring.clone(),
                line_span(declaring, declared),
                format!("declares {name}"),
            ));
        }
        let proof: Vec<(Cite, Option<String>)> = cites
            .iter()
            .map(|(path, span, claim)| {
                (
                    (path.as_slice(), *span),
                    Some(super::packages::text(claim, 256, "type reference")),
                )
            })
            .collect();
        let added = b.relation_with(
            ADAPTER,
            Family::References,
            &source,
            &target,
            proof,
            Placement::default(),
            Vec::new(),
        );
        if added {
            // The proof cites at most 16 references; the count covers every site.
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
    // `swift_scope_budget` is left out: it is spent by work or by time.
    super::webimports::note_import_limits(
        &mut b,
        ADAPTER,
        &analysis,
        &inventory.peripheral,
        &[
            "swift_file_budget",
            "swift_scan_budget",
            "swift_record_budget",
        ],
        &["Swift"],
        "Swift type references",
    );
    for diagnostic in analysis
        .diagnostics
        .iter()
        .filter(|d| d.count > 0 && d.code != "swift_analysis_unavailable")
        .take(MAX_NOTES)
    {
        let message = if diagnostic.code == "swift_time_budget" {
            "Swift parsing reached its safety time limit (60 s per scan, 5 s per file).".to_owned()
        } else {
            plain(&diagnostic.code).map_or_else(|| diagnostic.message.clone(), str::to_owned)
        };
        let message = if diagnostic.code == "swift_semantic_unavailable" {
            message
        } else {
            format!("{} × {}", diagnostic.count, message)
        };
        b.note(ADAPTER, &diagnostic.code, message, None);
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

    fn group(id: &str, kind: EntityKind, path: &str) -> Entity {
        Entity {
            id: id.into(),
            kind,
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

    const APP: &[(&str, &str)] = &[
            ("Demo/App/Engine/Cache.swift", "struct Cache {\n    let size: Int\n}\n"),
            ("Demo/App/Engine/Queue.swift", "struct Queue {\n    let depth: Int\n}\n"),
            ("Demo/App/Engine/Runner.swift", "final class Runner {\n    var store: Store?\n}\n"),
            ("Demo/App/Engine/Worker.swift", "final class Worker {\n    let runner: Runner\n    init(runner: Runner) { self.runner = runner }\n}\n"),
            ("Demo/App/Model/Clock.swift", "struct Clock {\n    let start: Date\n}\n"),
            ("Demo/App/Model/Item.swift", "struct Item {\n    let title: String\n}\n"),
            ("Demo/App/Model/Settings.swift", "struct Settings {\n    let cache: Cache\n}\n"),
            ("Demo/App/Model/Store.swift", "struct Store {\n    var items: [Item] = []\n}\n"),
            ("Demo/App/Views/Cache.swift", "struct Cache {\n    let rows: Int\n}\n"),
            ("Demo/App/Views/Header.swift", "struct Header {\n    let title: String\n}\n"),
            ("Demo/App/Views/ListView.swift", "struct ListView {\n    let store: Store\n}\n"),
            ("Demo/App/Views/Row.swift", "struct Row {\n    let item: Item\n}\n"),
            ("Demo/Demo.xcodeproj/project.pbxproj", "// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 77;\n\tobjects = {\n\n/* Begin PBXFileSystemSynchronizedRootGroup section */\n\t\tAA0000000000000000000002 /* App */ = {\n\t\t\tisa = PBXFileSystemSynchronizedRootGroup;\n\t\t\tpath = App;\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n/* End PBXFileSystemSynchronizedRootGroup section */\n\n/* Begin PBXGroup section */\n\t\tAA0000000000000000000001 = {\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n\t\t\t\tAA0000000000000000000002 /* App */,\n\t\t\t);\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n/* End PBXGroup section */\n\n/* Begin PBXNativeTarget section */\n\t\tAA0000000000000000000010 /* App */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildPhases = (\n\t\t\t);\n\t\t\tdependencies = (\n\t\t\t);\n\t\t\tfileSystemSynchronizedGroups = (\n\t\t\t\tAA0000000000000000000002 /* App */,\n\t\t\t);\n\t\t\tname = App;\n\t\t\tpackageProductDependencies = (\n\t\t\t\tAA0000000000000000000031 /* Sparkline */,\n\t\t\t);\n\t\t\tproductName = App;\n\t\t\tproductType = \"com.apple.product-type.application\";\n\t\t};\n/* End PBXNativeTarget section */\n\n/* Begin PBXProject section */\n\t\tAA0000000000000000000020 /* Project object */ = {\n\t\t\tisa = PBXProject;\n\t\t\tmainGroup = AA0000000000000000000001;\n\t\t\tpackageReferences = (\n\t\t\t\tAA0000000000000000000030 /* XCRemoteSwiftPackageReference \"Sparkline\" */,\n\t\t\t);\n\t\t\tprojectDirPath = \"\";\n\t\t\tprojectRoot = \"\";\n\t\t\ttargets = (\n\t\t\t\tAA0000000000000000000010 /* App */,\n\t\t\t);\n\t\t};\n/* End PBXProject section */\n\n/* Begin XCRemoteSwiftPackageReference section */\n\t\tAA0000000000000000000030 /* XCRemoteSwiftPackageReference \"Sparkline\" */ = {\n\t\t\tisa = XCRemoteSwiftPackageReference;\n\t\t\trepositoryURL = \"https://github.com/example/Sparkline\";\n\t\t\trequirement = {\n\t\t\t\tkind = upToNextMajorVersion;\n\t\t\t\tminimumVersion = 2.0.0;\n\t\t\t};\n\t\t};\n/* End XCRemoteSwiftPackageReference section */\n\n/* Begin XCSwiftPackageProductDependency section */\n\t\tAA0000000000000000000031 /* Sparkline */ = {\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t\tpackage = AA0000000000000000000030 /* XCRemoteSwiftPackageReference \"Sparkline\" */;\n\t\t\tproductName = Sparkline;\n\t\t};\n/* End XCSwiftPackageProductDependency section */\n\t};\n\trootObject = AA0000000000000000000020 /* Project object */;\n}\n"),
    ];

    #[test]
    fn folders_of_one_target_reference_each_other() {
        let known = [
            group("structure:root", EntityKind::Repository, ""),
            group("xcode:app", EntityKind::Application, "Demo/App"),
            group("structure:model", EntityKind::SourceGroup, "Demo/App/Model"),
            group("structure:views", EntityKind::SourceGroup, "Demo/App/Views"),
            group(
                "structure:engine",
                EntityKind::SourceGroup,
                "Demo/App/Engine",
            ),
        ];
        let out = declarations(&inventory(APP), ROOMY, &known);
        let pairs: Vec<(&str, &str)> = out
            .relations
            .iter()
            .map(|r| (r.source.as_str(), r.target.as_str()))
            .collect();
        // Model's Cache is ambiguous (Views and Engine), so Model links nothing.
        assert_eq!(
            pairs,
            [
                ("structure:engine", "structure:model"),
                ("structure:views", "structure:model")
            ]
        );
        let views = &out.relations[1];
        let cited: Vec<(String, Option<&str>)> = views
            .proof
            .iter()
            .map(|step| {
                let e = out
                    .evidence
                    .iter()
                    .find(|e| e.id == step.evidence_id)
                    .unwrap();
                let path = super::super::text::decode_path(&e.path, false).unwrap();
                let text = APP
                    .iter()
                    .find(|(p, _)| p.as_bytes() == path.as_slice())
                    .unwrap()
                    .1;
                (
                    text[e.start as usize..e.end as usize].to_owned(),
                    step.claim.as_deref(),
                )
            })
            .collect();
        assert_eq!(
            cited,
            [
                ("let store: Store".to_owned(), Some("uses type Store")),
                ("struct Store {".to_owned(), Some("declares Store")),
                ("let item: Item".to_owned(), Some("uses type Item")),
                ("struct Item {".to_owned(), Some("declares Item")),
            ]
        );
        assert_eq!(
            views.evidence_count, 4,
            "two references and two declarations"
        );
        let codes: Vec<&str> = out
            .notes
            .values()
            .flatten()
            .map(|n| n.code.as_str())
            .collect();
        assert!(
            codes.contains(&"swift_ambiguous_types") && codes.contains(&"swift_unresolved_types")
        );
    }

    #[test]
    fn a_package_whose_targets_link_products_is_still_read() {
        // `.product(…)` dependencies made the legacy manifest reader give up; the
        // map never uses dependencies, so it reads the targets anyway.
        let files: &[(&str, &str)] = &[
            (
                "Package.swift",
                "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"P\", dependencies: [.package(url: \"https://example.invalid/Charts.git\", from: \"1.0.0\")], targets: [.executableTarget(name: \"App\", dependencies: [.product(name: \"Charts\", package: \"charts\")])])\n",
            ),
            ("Sources/App/Model/Item.swift", "struct Item {}\n"),
            ("Sources/App/Views/Row.swift", "struct Row {\n    let item: Item\n}\n"),
        ];
        let known = [
            group("structure:root", EntityKind::Repository, ""),
            group("swiftpm:app", EntityKind::Component, "Sources/App"),
            group(
                "structure:model",
                EntityKind::SourceGroup,
                "Sources/App/Model",
            ),
            group(
                "structure:views",
                EntityKind::SourceGroup,
                "Sources/App/Views",
            ),
        ];
        let out = declarations(&inventory(files), ROOMY, &known);
        let pairs: Vec<(&str, &str)> = out
            .relations
            .iter()
            .map(|r| (r.source.as_str(), r.target.as_str()))
            .collect();
        assert_eq!(pairs, [("structure:views", "structure:model")]);
    }

    #[test]
    fn references_between_modules_are_left_to_the_manifests() {
        // Two SwiftPM targets, App depending on Core: a type App uses from Core is
        // resolved by the legacy graph, but the map keeps to one module.
        let files: &[(&str, &str)] = &[
            (
                "Package.swift",
                "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"P\", targets: [.target(name: \"Core\"), .target(name: \"App\", dependencies: [\"Core\"])])\n",
            ),
            ("Sources/Core/Model.swift", "public struct Model {}\n"),
            ("Sources/App/Use.swift", "import Core\nstruct Use {\n    let model: Model\n}\n"),
        ];
        let known = [
            group("structure:root", EntityKind::Repository, ""),
            group("swiftpm:core", EntityKind::Component, "Sources/Core"),
            group("swiftpm:app", EntityKind::Component, "Sources/App"),
        ];
        let out = declarations(&inventory(files), ROOMY, &known);
        assert!(out.relations.is_empty(), "{:?}", out.relations);
        // The legacy graph's mode does link them, so the restriction is what
        // leaves the reference out.
        let mut legacy = crate::swift_index::Analyzer::new(Instant::now() + Duration::from_secs(3));
        let listed: BTreeMap<Vec<u8>, &'static str> = files
            .iter()
            .map(|(p, _)| (p.as_bytes().to_vec(), "regular"))
            .collect();
        for (path, text) in files {
            let _ = legacy.observe(
                path.as_bytes(),
                "regular",
                Some(text.as_bytes()),
                None,
                Some(text.len()),
            );
        }
        let membership: BTreeMap<Vec<u8>, String> = files
            .iter()
            .map(|(p, _)| {
                let area = if p.starts_with("Sources/Core") {
                    "core"
                } else if p.starts_with("Sources/App") {
                    "app"
                } else {
                    "root"
                };
                (p.as_bytes().to_vec(), area.to_owned())
            })
            .collect();
        let analysis = legacy.finish("architecture", &listed, &membership);
        assert!(analysis
            .edges
            .iter()
            .any(|e| e.source_area_id == "app" && e.target_area_id == "core"));
    }
}
