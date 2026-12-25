//! Explicitly imported compiler projection. Never open an index store or execute repository code.
use crate::{
    graph::{hash_field, identity, Diagnostic},
    graph_config,
    js_index::{Analysis, Edge, Evidence, Location},
};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Snapshot {
    pub schema_version: u32,
    pub producer: String,
    pub repository_root: String,
    pub head_commit: String,
    pub inventory_hash: String,
    pub omitted_references: usize,
    pub references: Vec<Reference>,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Reference {
    pub source_path: String,
    pub target_path: String,
    pub source_location: Location,
    pub target_location: Location,
    pub symbol_usr: String,
    pub symbol_name: String,
    pub target_module: String,
}
fn path(project: &str, encoded: &str) -> Result<Vec<u8>> {
    graph_config::file_path(project, &format!("file:{project}:{encoded}"))
}
pub fn validate(snapshot: &Snapshot, project: &str) -> Result<()> {
    if snapshot.schema_version != 1
        || snapshot.producer != "atlas-indexstoredb-v1"
        || snapshot.repository_root.len() > 4096
        || !snapshot.repository_root.starts_with('/')
        || snapshot.head_commit.len() > 64
        || snapshot.inventory_hash.len() != 64
        || !snapshot
            .inventory_hash
            .bytes()
            .all(|b| b.is_ascii_hexdigit())
        || snapshot.references.len() > 128
        || snapshot.omitted_references > 1_000_000
    {
        bail!("Invalid or oversized Swift compiler snapshot");
    }
    let mut occurrences = BTreeMap::new();
    for r in &snapshot.references {
        if !path(project, &r.source_path)?.ends_with(b".swift")
            || !path(project, &r.target_path)?.ends_with(b".swift")
            || r.symbol_usr.is_empty()
            || r.symbol_usr.len() > 2048
            || r.symbol_name.is_empty()
            || r.symbol_name.len() > 256
            || r.target_module.len() > 256
            || r.symbol_usr.chars().any(char::is_control)
            || r.symbol_name.chars().any(char::is_control)
            || r.target_module.chars().any(char::is_control)
            || [&r.source_location, &r.target_location]
                .iter()
                .any(|l| l.line == 0 || l.column == 0 || l.line > 1_000_000 || l.column > 1_048_576)
        {
            bail!("Invalid Swift compiler reference");
        }
        let key = (
            &r.source_path,
            r.source_location.line,
            r.source_location.column,
            &r.symbol_usr,
        );
        let target = (
            &r.target_path,
            r.target_location.line,
            r.target_location.column,
            &r.symbol_name,
            &r.target_module,
        );
        if occurrences
            .insert(key, target)
            .is_some_and(|old| old != target)
        {
            bail!("Conflicting Swift compiler occurrence");
        }
    }
    if serde_json::to_vec(snapshot)?.len() > 56 * 1024 {
        bail!("Swift compiler snapshot exceeds 56 KiB");
    }
    Ok(())
}
pub fn finish(
    snapshot: Option<&Snapshot>,
    project: &str,
    root: &std::path::Path,
    head: &str,
    inventory_hash: &str,
    files: &BTreeMap<Vec<u8>, &'static str>,
    membership: &BTreeMap<Vec<u8>, String>,
) -> Analysis {
    let mut result = Analysis {
        observations: Default::default(),
        coverage: "inventory_only",
        diagnostics: vec![],
        edges: vec![],
        evidence: BTreeMap::new(),
    };
    let Some(snapshot) = snapshot else {
        return result;
    };
    let current = validate(snapshot, project).is_ok()
        && root.to_str() == Some(snapshot.repository_root.as_str())
        && snapshot.head_commit == head
        && snapshot.inventory_hash == inventory_hash;
    if !current {
        result.diagnostics.push(Diagnostic {code:"swift_semantic_stale".into(),count:1,message:"Attached compiler evidence belongs to a different repository, Git baseline or source inventory. No compiler relationships from it are shown; Attach a snapshot that matches this repository and baseline.".into()});
        return result;
    }
    result.coverage = "partial";
    if snapshot.references.iter().any(|r| {
        [&r.source_path, &r.target_path].iter().any(|encoded| {
            path(project, encoded).map_or(true, |raw| {
                files.get(&raw) != Some(&"regular") || !membership.contains_key(&raw)
            })
        })
    }) {
        result.diagnostics.push(Diagnostic {
            code: "swift_semantic_invalid_endpoints".into(), count: 1,
            message: "The attached compiler projection names files outside the current regular-file inventory. No compiler relationships from it are shown; export and attach a fresh snapshot.".into(),
        });
        return result;
    }
    let mut endpoints = BTreeMap::new();
    for r in &snapshot.references {
        let (Ok(source), Ok(target)) =
            (path(project, &r.source_path), path(project, &r.target_path))
        else {
            continue;
        };
        if files.get(&source) != Some(&"regular") || files.get(&target) != Some(&"regular") {
            continue;
        }
        let (a, b) = (&membership[&source], &membership[&target]);
        let mut hash = Sha256::new();
        for field in [
            b"swift-indexstore-v1".as_slice(),
            a.as_bytes(),
            b.as_bytes(),
        ] {
            hash_field(&mut hash, field);
        }
        let edge = format!("edge:{project}:{:x}", hash.finalize());
        let mut hash = Sha256::new();
        for field in [
            project.as_bytes(),
            &source,
            &target,
            r.symbol_usr.as_bytes(),
            &(r.source_location.line as u64).to_be_bytes(),
            &(r.source_location.column as u64).to_be_bytes(),
        ] {
            hash_field(&mut hash, field);
        }
        let item = Evidence {
            id: format!("evidence:{project}:{:x}", hash.finalize()),
            source_file_id: identity("file", project, &source),
            source_location: r.source_location.clone(),
            import_specifier: r.symbol_name.clone(),
            target_file_id: identity("file", project, &target),
            resolver_kind: "swift_indexstoredb_imported".into(),
            target_location: Some(r.target_location.clone()),
            module_evidence_file_id: None,
            target_module: Some(r.target_module.clone()),
            symbol_usr: Some(r.symbol_usr.clone()),
            configuration_file_ids: None,
            specifier_suffix: None,
            confidence: None,
        };
        let items = result.evidence.entry(edge.clone()).or_default();
        if !items.iter().any(|existing| existing.id == item.id) {
            items.push(item);
        }
        endpoints.insert(edge, (a.clone(), b.clone()));
    }
    for (id, items) in &result.evidence {
        let (source, target) = &endpoints[id];
        result.edges.push(Edge {
            id: id.clone(),
            source_area_id: source.clone(),
            target_area_id: target.clone(),
            kind: "swift_compiler_reference",
            evidence_count: items.len(),
            evidence_sample: items.iter().take(3).cloned().collect(),
        });
    }
    result.diagnostics.push(Diagnostic {code:"swift_semantic_imported".into(),count:1,message:"Compiler occurrences were explicitly imported from a user-selected IndexStoreDB export and match the repository fingerprint. Noon trusts the selected artifact's provenance; this is not an independent compiler verification. Only bounded local source-to-declaration occurrences are included.".into()});
    if snapshot.omitted_references > 0 {
        result.diagnostics.push(Diagnostic {code:"swift_semantic_export_limit".into(),count:snapshot.omitted_references,message:"The imported compiler projection omitted occurrences at its export limit; coverage remains partial.".into()});
    }
    result
}
