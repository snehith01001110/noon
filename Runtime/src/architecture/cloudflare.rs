//! SM24: Cloudflare Workers. Each `wrangler.json`, `wrangler.jsonc` or
//! `wrangler.toml` the analysis read is a `cloudflare` context. Its Worker is an
//! `application` homed there, owning the folder of `main` (or `main` itself when
//! it sits beside the configuration). Durable Object classes are components
//! under the Worker, each owning the file that exports its class. `vars` names
//! (never values), `workers_dev` and `routes` go into the Worker's detail.
//! Nothing is run or deployed. Client calls to a Worker are not drawn: its
//! address is the deployment's, not a literal the client reads (noted).
use super::inventory::Inventory;
use super::model::*;
use super::packages::{
    b64, join, normalize, parent_dir, record_id, text, Budget, Builder, Declarations,
};
use super::text::encode_path;
use atlas_syntax::toml_io;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde_json::Value;

pub const ADAPTER: &str = "cloudflare";
pub const VERSION: u64 = 1;

fn file_name(path: &[u8]) -> &[u8] {
    path.rsplit(|b| *b == b'/').next().unwrap_or(path)
}

/// Skips the string starting at `i` (a `"`), returning the index after it.
fn string_end(bytes: &[u8], mut i: usize) -> usize {
    i += 1;
    while i < bytes.len() && bytes[i] != b'"' {
        i += if bytes[i] == b'\\' { 2 } else { 1 };
    }
    i + 1
}

/// JSON with comments (`//`, `/* */`) and trailing commas, as plain JSON:
/// comments, then trailing commas, become spaces, so byte offsets stay put. Two
/// passes, so a comment between a trailing comma and its `}` is no obstacle.
fn without_comments(source: &[u8]) -> Option<Vec<u8>> {
    let mut bytes = source.to_vec();
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'"' => {
                i += 1;
                while i < bytes.len() && bytes[i] != b'"' {
                    i += if bytes[i] == b'\\' { 2 } else { 1 };
                }
                i += 1;
            }
            b'/' if bytes.get(i + 1) == Some(&b'/') => {
                while i < bytes.len() && !matches!(bytes[i], b'\n' | b'\r') {
                    bytes[i] = b' ';
                    i += 1;
                }
            }
            b'/' if bytes.get(i + 1) == Some(&b'*') => {
                let end = bytes[i + 2..].windows(2).position(|w| w == b"*/")? + i + 4;
                for b in &mut bytes[i..end] {
                    if !matches!(*b, b'\n' | b'\r') {
                        *b = b' ';
                    }
                }
                i = end;
            }
            _ => i += 1,
        }
    }
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'"' => i = string_end(&bytes, i),
            b',' => {
                let next = bytes[i + 1..].iter().find(|b| !b.is_ascii_whitespace());
                if matches!(next, Some(b'}' | b']')) {
                    bytes[i] = b' ';
                }
                i += 1;
            }
            _ => i += 1,
        }
    }
    Some(bytes)
}

/// The configuration as JSON: JSON with comments, or TOML.
fn read(path: &[u8], source: &[u8]) -> Option<Value> {
    if path.ends_with(b".toml") {
        let text = std::str::from_utf8(source).ok()?;
        let value: toml_io::Value = toml_io::from_str(text).ok()?;
        serde_json::to_value(value).ok()
    } else {
        serde_json::from_slice(&without_comments(source)?).ok()
    }
    .filter(Value::is_object)
}

/// The line declaring `key` (`"key"` in JSON, `key =` in TOML), for citations.
fn key_line(source: &[u8], key: &str) -> Option<(usize, usize)> {
    let quoted = format!("\"{key}\"");
    let mut start = 0;
    for line in source.split(|b| *b == b'\n') {
        let end = start + line.len();
        let trimmed = std::str::from_utf8(line).unwrap_or("").trim_start();
        if trimmed.starts_with(&quoted)
            || trimmed
                .strip_prefix(key)
                .is_some_and(|rest| rest.trim_start().starts_with('='))
        {
            let indent = line.len() - trimmed.len();
            let stop = if line.ends_with(b"\r") { end - 1 } else { end };
            return (stop > start + indent).then_some((start + indent, stop));
        }
        start = end + 1;
    }
    None
}

/// A binding's own `class_name` and its value, for its citation: from the key to
/// the end of the quoted class name, never the rest of the line (a config on
/// one line holds `vars` values too).
fn binding_line(source: &[u8], class: &str) -> Option<(usize, usize)> {
    let value = format!("\"{class}\"");
    let mut start = 0;
    for line in source.split(|b| *b == b'\n') {
        let text = std::str::from_utf8(line).unwrap_or("");
        let mut from = 0;
        while let Some(key) = text[from..].find("class_name").map(|k| from + k) {
            let after = key + "class_name".len();
            // The key's closing quote (JSON), the separator, then this class's value.
            let rest = &text[after..];
            let rest = rest.strip_prefix('"').unwrap_or(rest).trim_start();
            let rest = rest
                .strip_prefix(':')
                .or_else(|| rest.strip_prefix('='))
                .map(str::trim_start);
            if let Some(rest) = rest.filter(|r| r.starts_with(&value)) {
                let end = text.len() - rest.len() + value.len();
                return Some((start + key, start + end));
            }
            from = after;
        }
        start += line.len() + 1;
    }
    None
}

/// Durable Object bindings read per Worker.
const MAX_OBJECTS: usize = 256;
const SCRIPT_EXTENSIONS: [&[u8]; 8] = [
    b".js", b".mjs", b".cjs", b".jsx", b".ts", b".mts", b".cts", b".tsx",
];

/// Exported classes by name: (file, the declaration's span), in path order.
type Classes<'i> = std::collections::BTreeMap<&'i [u8], Vec<(&'i [u8], (usize, usize))>>;

/// Every exported class of the kept scripts, read once: class name → (file,
/// the declaration's span), in path order. Only declarations that open a line
/// (`export class Name`, `export default class Name`) count, so commented-out
/// ones don't.
fn exported_classes(inventory: &Inventory) -> Classes<'_> {
    let mut classes: Classes = Default::default();
    for (path, source) in &inventory.kept {
        if !SCRIPT_EXTENSIONS.iter().any(|e| path.ends_with(e))
            || path.split(|b| *b == b'/').any(|p| p == b"node_modules")
        {
            continue;
        }
        let mut start = 0;
        for line in source.split(|b| *b == b'\n') {
            let indent = line
                .iter()
                .take_while(|b| matches!(b, b' ' | b'\t'))
                .count();
            let rest = &line[indent..];
            let after = rest
                .strip_prefix(b"export default class ")
                .or_else(|| rest.strip_prefix(b"export class "));
            if let Some(after) = after {
                let name_len = after
                    .iter()
                    .take_while(|b| b.is_ascii_alphanumeric() || **b == b'_' || **b == b'$')
                    .count();
                if name_len > 0 {
                    let at = start + indent;
                    let end = start + line.len() - after.len() + name_len;
                    classes
                        .entry(&after[..name_len])
                        .or_default()
                        .push((path.as_slice(), (at, end)));
                }
            }
            start += line.len() + 1;
        }
    }
    classes
}

/// The first file under `folder` that exports `class`.
fn class_file<'i>(
    classes: &Classes<'i>,
    folder: &[u8],
    class: &str,
) -> Option<(&'i [u8], (usize, usize))> {
    classes
        .get(class.as_bytes())?
        .iter()
        .copied()
        .find(|(path, _)| {
            folder.is_empty() || (path.starts_with(folder) && path.get(folder.len()) == Some(&b'/'))
        })
}

pub fn declarations(inventory: &Inventory, budget: Budget) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    let mut declared = 0u64;
    let mut related = 0u64;
    let mut classes = None;
    for (path, source) in &inventory.kept {
        if !matches!(
            file_name(path),
            b"wrangler.json" | b"wrangler.jsonc" | b"wrangler.toml"
        ) || path.split(|b| *b == b'/').any(|p| p == b"node_modules")
        {
            continue;
        }
        let Some(config) = read(path, source) else {
            b.note(
                ADAPTER,
                "unsupported_construct",
                "This Wrangler configuration couldn't be read.".into(),
                Some(path),
            );
            continue;
        };
        let dir = parent_dir(path);
        let label = config["name"]
            .as_str()
            .map(str::to_owned)
            .unwrap_or_else(|| String::from_utf8_lossy(path).into_owned());
        let Some(main) = config["main"]
            .as_str()
            .and_then(|m| normalize(&join(&dir, m.as_bytes())))
            .filter(|m| {
                inventory
                    .entries
                    .binary_search_by(|e| e.path.as_slice().cmp(m))
                    .is_ok()
            })
        else {
            b.note(
                ADAPTER,
                "unsupported_construct",
                "This Worker's `main` is missing or not a file in the repository, so the Worker isn't shown.".into(),
                Some(path),
            );
            continue;
        };
        let context = record_id(ADAPTER, format!("config:{}", b64(path)));
        if !b.context(
            ADAPTER,
            Context {
                id: context.clone(),
                kind: ContextKind::Cloudflare,
                name: text(&label, 256, "Worker"),
                adapter: ADAPTER.into(),
                inputs: vec![encode_path(path)],
                is_default: false,
                profiles: Vec::new(),
                parent_id: None,
                instantiated_by: None,
            },
        ) {
            continue;
        }
        // The Worker owns `main`'s folder, or `main` itself beside the configuration.
        let folder = parent_dir(&main);
        let owned = if folder == dir {
            main.clone()
        } else {
            folder.clone()
        };
        let worker = record_id(ADAPTER, format!("worker:{}", b64(path)));
        if !b.entity(
            ADAPTER,
            worker.clone(),
            EntityKind::Application,
            text(&label, 256, "Worker"),
            vec![encode_path(&owned)],
            (path, key_line(source, "main")),
            Some(context.clone()),
            None,
        ) {
            continue;
        }
        declared += 1;
        b.occurrence(&worker, &context);
        let mut detail = vec!["Cloudflare Worker".to_owned()];
        if let Some(vars) = config["vars"].as_object().filter(|v| !v.is_empty()) {
            let names: Vec<&str> = vars.keys().map(String::as_str).collect();
            detail.push(format!("vars {}", names.join(", ")));
        }
        if config["workers_dev"].as_bool() == Some(true) {
            detail.push("workers.dev".into());
        }
        let routes: Vec<&str> = config["routes"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|r| r.as_str().or_else(|| r["pattern"].as_str()))
            .chain(config["route"].as_str())
            .collect();
        if !routes.is_empty() {
            detail.push(format!("routes {}", routes.join(", ")));
        }
        b.detail(&worker, &detail.join(" · "));
        b.note_about(
            ADAPTER,
            "calls_unresolved",
            "Calls from client code to Workers aren't drawn yet, so this Worker's callers aren't shown.".into(),
            Some(path),
            &worker,
        );
        let bindings = config["durable_objects"]["bindings"]
            .as_array()
            .cloned()
            .unwrap_or_default();
        if bindings.len() > MAX_OBJECTS {
            b.note_about(
                ADAPTER,
                "analysis_budget",
                format!(
                    "This Worker declares {} Durable Object bindings; the first {MAX_OBJECTS} are read.",
                    bindings.len()
                ),
                Some(path),
                &worker,
            );
        }
        let classes = classes.get_or_insert_with(|| exported_classes(inventory));
        for binding in bindings.into_iter().take(MAX_OBJECTS) {
            let Some(class) = binding["class_name"].as_str() else {
                continue;
            };
            if binding.get("script_name").is_some() {
                b.note_about(
                    ADAPTER,
                    "unsupported_construct",
                    format!("The Durable Object {class} belongs to another Worker (script_name), so it isn't shown here."),
                    Some(path),
                    &worker,
                );
                continue;
            }
            let Some((file, span)) = class_file(classes, &folder, class) else {
                b.note_about(
                    ADAPTER,
                    "unsupported_construct",
                    format!(
                        "No file in the Worker's folder exports the Durable Object class {class}."
                    ),
                    Some(path),
                    &worker,
                );
                continue;
            };
            let id = record_id(
                ADAPTER,
                format!(
                    "object:{}:{}",
                    b64(path),
                    URL_SAFE_NO_PAD.encode(class.as_bytes())
                ),
            );
            if b.entity(
                ADAPTER,
                id.clone(),
                EntityKind::Component,
                text(class, 256, "Durable Object"),
                vec![encode_path(file)],
                (file, Some(span)),
                Some(context.clone()),
                None,
            ) {
                declared += 1;
                b.detail(&id, "Durable Object");
                b.add_proof(
                    &id,
                    (path, binding_line(source, class)),
                    Some("binding".into()),
                );
                if b.relation(ADAPTER, Family::Contains, &worker, &id, None, Vec::new()) {
                    related += 1;
                }
                b.occurrence_under(&id, &context, Some(&worker));
            }
        }
    }
    b.out.counts.insert(ADAPTER, (declared, related));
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

    const WRANGLER: &str = "{\n  \"$schema\": \"./node_modules/wrangler/config-schema.json\",\n  \"name\": \"game-api\",\n  \"main\": \"worker/index.js\",\n  // comments are allowed\n  \"durable_objects\": {\n    \"bindings\": [\n      {\n        \"name\": \"ROOMS\",\n        \"class_name\": \"GameRoom\"\n      },\n      {\n        \"name\": \"OTHER\",\n        \"class_name\": \"Elsewhere\"\n      }\n    ]\n  },\n  \"vars\": {\n    \"ALLOWED_ORIGINS\": \"https://example.invalid\"\n  },\n  \"workers_dev\": true\n}\n";

    #[test]
    fn wrangler_files_read_with_comments_trailing_commas_and_toml() {
        let jsonc = read(
            b"wrangler.jsonc",
            b"{ // c\n \"main\": \"a/b.js\", /* x */ \"vars\": {\"A\": \"//not\",},\n}",
        );
        assert_eq!(jsonc.as_ref().unwrap()["main"], "a/b.js");
        assert_eq!(jsonc.unwrap()["vars"]["A"], "//not");
        let toml = read(
            b"wrangler.toml",
            b"name = \"api\"\nmain = \"src/index.ts\"\nworkers_dev = true\n",
        )
        .unwrap();
        assert_eq!(toml["main"], "src/index.ts");
        assert_eq!(read(b"wrangler.json", b"[1]"), None, "not an object");
        // A comment between a trailing comma and its bracket (Wrangler accepts it).
        let commented = read(
            b"wrangler.jsonc",
            b"{\n  \"main\": \"w.js\",\n  \"routes\": [\"a/*\", // last\n  ],\n  // done\n}",
        )
        .expect("read");
        assert_eq!(commented["routes"][0], "a/*");
    }

    #[test]
    fn each_binding_cites_its_own_line_and_lookups_stay_linear() {
        let mut config = String::from(
            "{\n  \"main\": \"w/index.js\",\n  \"durable_objects\": { \"bindings\": [\n",
        );
        let classes = 3_000;
        for i in 0..classes {
            config.push_str(&format!(
                "    {{ \"name\": \"B{i}\", \"class_name\": \"Room{i}\" }},\n"
            ));
        }
        config.push_str("  ] }\n}\n");
        let mut room = String::new();
        for i in 0..classes {
            room.push_str(&format!("export class Room{i} {{}}\n"));
        }
        // A commented-out declaration is not the class.
        let index = "// export class Room1 {}\nexport default { fetch() {} };\n".to_owned();
        let filler = "const x = 1;\n".repeat(200_000);
        let files = [
            ("wrangler.jsonc", config.as_str()),
            ("w/index.js", index.as_str()),
            ("w/rooms.js", room.as_str()),
            ("w/big.js", filler.as_str()),
        ];
        let inventory = inventory(&files);
        let started = std::time::Instant::now();
        let out = declarations(&inventory, ROOMY);
        assert!(
            started.elapsed() < std::time::Duration::from_secs(5),
            "{:?}",
            started.elapsed()
        );
        let objects: Vec<&Entity> = out
            .entities
            .iter()
            .filter(|e| e.kind == EntityKind::Component)
            .collect();
        assert_eq!(objects.len(), MAX_OBJECTS);
        assert!(out
            .notes
            .values()
            .flatten()
            .any(|n| n.code == "analysis_budget"));
        let room1 = objects.iter().find(|e| e.name == "Room1").unwrap();
        assert_eq!(room1.owned_paths, [encode_path(b"w/rooms.js")]);
        // The binding proof cites Room1's own line, not the first class_name.
        let binding = out
            .evidence
            .iter()
            .find(|ev| {
                room1.proof.iter().any(|p| p.evidence_id == ev.id)
                    && ev.path == encode_path(b"wrangler.jsonc")
            })
            .expect("binding proof");
        assert_eq!(binding.line_start, 5, "{binding:?}");
        // On one line, the span covers only this binding's key and value.
        let one = br#"{"main":"w.js","vars":{"K":"secret"},"durable_objects":{"bindings":[{"name":"A","class_name":"Alpha"},{"name":"B","class_name":"Beta"}]}}"#;
        let (from, to) = binding_line(one, "Beta").unwrap();
        assert_eq!(&one[from..to], br#"class_name":"Beta""#);
        assert_eq!(
            binding_line(b"class_name = \"Lobby\"\n", "Lobby"),
            Some((0, 20))
        );
    }

    #[test]
    fn a_wrangler_file_is_a_context_with_its_worker_and_durable_objects() {
        let inventory = inventory(&[
            ("wrangler.jsonc", WRANGLER),
            (
                "worker/index.js",
                "export { GameRoom } from './room.js';\nexport default { fetch() {} };\n",
            ),
            (
                "worker/room.js",
                "export class GameRoom {\n  constructor(state) {}\n}\n",
            ),
        ]);
        let out = declarations(&inventory, ROOMY);
        let notes: Vec<(&str, &str)> = out
            .notes
            .values()
            .flatten()
            .map(|n| (n.code.as_str(), n.message.as_str()))
            .collect();
        let names: Vec<(&str, EntityKind, Option<&str>)> = out
            .entities
            .iter()
            .map(|e| (e.name.as_str(), e.kind, e.detail.as_deref()))
            .collect();
        assert_eq!(out.contexts.len(), 1, "{notes:?}");
        assert_eq!(out.contexts[0].kind, ContextKind::Cloudflare);
        assert_eq!(
            names,
            [
                (
                    "game-api",
                    EntityKind::Application,
                    Some("Cloudflare Worker · vars ALLOWED_ORIGINS · workers.dev")
                ),
                ("GameRoom", EntityKind::Component, Some("Durable Object")),
            ],
            "{notes:?}"
        );
        // Values never reach the publication.
        let all = format!("{:?}", out.entities);
        assert!(!all.contains("example.invalid"));
        let worker = &out.entities[0];
        assert_eq!(worker.owned_paths, [encode_path(b"worker")]);
        let object = &out.entities[1];
        assert_eq!(object.owned_paths, [encode_path(b"worker/room.js")]);
        assert!(out.relations.iter().any(|r| r.family == Family::Contains
            && r.source == worker.id
            && r.target == object.id));
        assert!(notes
            .iter()
            .any(|(code, m)| *code == "unsupported_construct" && m.contains("Elsewhere")));
        assert!(notes.iter().any(|(code, _)| *code == "calls_unresolved"));
    }
}
