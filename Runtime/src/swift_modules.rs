//! Static module membership evidence. Never evaluate Package.swift or Xcode build rules.
use crate::swift_index::{Module, Parsed};
use anyhow::{bail, Context, Result};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, BTreeSet};

pub fn relative(base: &[u8], suffix: &str) -> Option<Vec<u8>> {
    if suffix.starts_with('/') || suffix.contains('$') || suffix.contains('\0') {
        return None;
    }
    let mut parts: Vec<Vec<u8>> = base
        .split(|b| *b == b'/')
        .filter(|p| !p.is_empty())
        .map(Vec::from)
        .collect();
    for p in suffix.as_bytes().split(|b| *b == b'/') {
        match p {
            b"" | b"." => {}
            b".." => {
                parts.pop()?;
            }
            _ => parts.push(p.to_vec()),
        }
    }
    Some(parts.join(&b'/'))
}
pub fn contains(root: &[u8], path: &[u8]) -> bool {
    root.is_empty()
        || path == root
        || (path.starts_with(root) && path.get(root.len()) == Some(&b'/'))
}

/// Bounded OpenStep plist parser: comments, strings, dictionaries and arrays only.
struct Plist<'a> {
    source: &'a [u8],
    offset: usize,
    nodes: usize,
    node_limit: usize,
    token_limit: usize,
    /// When set, records `(key, start, end)` of each member of a depth-1
    /// dictionary (the `objects` table), for citations.
    members: Option<Vec<(String, usize, usize)>>,
}
impl Plist<'_> {
    fn trivia(&mut self) -> Result<()> {
        loop {
            while self
                .source
                .get(self.offset)
                .is_some_and(u8::is_ascii_whitespace)
            {
                self.offset += 1;
            }
            if self.source[self.offset..].starts_with(b"//") {
                while self.source.get(self.offset).is_some_and(|b| *b != b'\n') {
                    self.offset += 1;
                }
            } else if self.source[self.offset..].starts_with(b"/*") {
                self.offset += 2;
                while !self.source[self.offset..].starts_with(b"*/") {
                    if self.offset >= self.source.len() {
                        bail!("unterminated Xcode comment");
                    }
                    self.offset += 1;
                }
                self.offset += 2;
            } else {
                return Ok(());
            }
        }
    }
    fn punctuation(&mut self, byte: u8) -> Result<()> {
        self.trivia()?;
        if self.source.get(self.offset) != Some(&byte) {
            bail!("invalid Xcode plist punctuation");
        }
        self.offset += 1;
        Ok(())
    }
    fn atom(&mut self) -> Result<String> {
        self.trivia()?;
        let mut out = Vec::new();
        let quoted = self.source.get(self.offset) == Some(&b'"');
        if quoted {
            self.offset += 1;
            loop {
                let mut b = *self
                    .source
                    .get(self.offset)
                    .context("unterminated Xcode string")?;
                self.offset += 1;
                if b == b'"' {
                    break;
                }
                if b == b'\\' {
                    b = *self
                        .source
                        .get(self.offset)
                        .context("invalid Xcode escape")?;
                    self.offset += 1;
                    b = match b {
                        b'"' | b'\\' => b,
                        b'n' => b'\n',
                        b'r' => b'\r',
                        b't' => b'\t',
                        _ => bail!("unsupported Xcode escape"),
                    };
                }
                out.push(b);
                if out.len() > self.token_limit {
                    bail!("Xcode token limit");
                }
            }
        } else {
            while let Some(&b) = self.source.get(self.offset) {
                if b.is_ascii_whitespace() || b"{}()=;,".contains(&b) {
                    break;
                }
                out.push(b);
                self.offset += 1;
                if out.len() > self.token_limit {
                    bail!("Xcode token limit");
                }
            }
        }
        if out.is_empty() && !quoted {
            bail!("empty Xcode token");
        }
        Ok(String::from_utf8(out)?)
    }
    fn value(&mut self, depth: usize) -> Result<Value> {
        self.trivia()?;
        self.nodes += 1;
        if depth > 64 || self.nodes > self.node_limit {
            bail!("Xcode plist budget");
        }
        match self.source.get(self.offset) {
            Some(b'{') => {
                self.offset += 1;
                let mut map = Map::new();
                loop {
                    self.trivia()?;
                    if self.source.get(self.offset) == Some(&b'}') {
                        self.offset += 1;
                        break;
                    }
                    let start = self.offset;
                    let key = self.atom()?;
                    self.punctuation(b'=')?;
                    let value = self.value(depth + 1)?;
                    self.punctuation(b';')?;
                    if depth == 1 {
                        if let Some(members) = self.members.as_mut() {
                            members.push((key.clone(), start, self.offset));
                        }
                    }
                    if map.insert(key, value).is_some() {
                        bail!("duplicate Xcode key");
                    }
                }
                Ok(Value::Object(map))
            }
            Some(b'(') => {
                self.offset += 1;
                let mut values = vec![];
                loop {
                    self.trivia()?;
                    if self.source.get(self.offset) == Some(&b')') {
                        self.offset += 1;
                        break;
                    }
                    values.push(self.value(depth + 1)?);
                    self.trivia()?;
                    if self.source.get(self.offset) == Some(&b',') {
                        self.offset += 1;
                    } else if self.source.get(self.offset) != Some(&b')') {
                        bail!("invalid Xcode array");
                    }
                }
                Ok(Value::Array(values))
            }
            _ => Ok(Value::String(self.atom()?)),
        }
    }
}
fn strings(value: &Value) -> impl Iterator<Item = &str> {
    value
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
}
fn string_list(value: &Value) -> Result<Vec<&str>> {
    if value.is_null() {
        return Ok(vec![]);
    }
    value
        .as_array()
        .context("invalid Xcode list")?
        .iter()
        .map(|v| v.as_str().context("invalid Xcode list entry"))
        .collect()
}
fn empty_setting(value: &Value) -> bool {
    value.is_null()
        || value.as_str().is_some_and(|s| s.is_empty())
        || value.as_array().is_some_and(|a| a.is_empty())
}
// All configurations must establish the same static Swift membership. Do not
// evaluate xcconfig includes, substitutions, platform conditions or build rules.
fn configuration_supported(objects: &Value, owner: &Value) -> Result<bool> {
    if owner["buildConfigurationList"].is_null() {
        return Ok(true);
    }
    let list = &objects[owner["buildConfigurationList"]
        .as_str()
        .context("invalid configuration list reference")?];
    if list["isa"] != "XCConfigurationList" {
        return Ok(false);
    }
    for id in string_list(&list["buildConfigurations"])? {
        let config = &objects[id];
        if config["isa"] != "XCBuildConfiguration"
            || !config["baseConfigurationReference"].is_null()
        {
            return Ok(false);
        }
        let settings = config["buildSettings"]
            .as_object()
            .context("missing build settings")?;
        for (key, value) in settings {
            let name = key.split('[').next().unwrap_or(key);
            if matches!(
                name,
                "EXCLUDED_SOURCE_FILE_NAMES" | "INCLUDED_SOURCE_FILE_NAMES"
            ) {
                if empty_setting(value) {
                    continue;
                }
                let patterns: Vec<_> = if let Some(s) = value.as_str() {
                    s.split_whitespace().collect()
                } else {
                    string_list(value)?
                };
                // A fixed final extension different from .swift cannot select a
                // Swift file. Any expansion or ambiguous glob remains unknown.
                if patterns.iter().any(|s| {
                    s.contains(['$', '/', '\\', '"', '\''])
                        || s.rsplit_once('.').is_none_or(|(_, ext)| {
                            ext.is_empty()
                                || ext.eq_ignore_ascii_case("swift")
                                || !ext.bytes().all(|b| b.is_ascii_alphanumeric())
                        })
                }) {
                    return Ok(false);
                }
            } else if matches!(
                name,
                "SOURCE_ROOT"
                    | "SRCROOT"
                    | "PROJECT_DIR"
                    | "SWIFT_OBJC_BRIDGING_HEADER"
                    | "SWIFT_OBJC_INTERFACE_HEADER_NAME"
            ) && !empty_setting(value)
            {
                return Ok(false);
            }
        }
    }
    Ok(true)
}
fn group_paths(
    objects: &Value,
    id: &str,
    base: &[u8],
    source_root: &[u8],
    active: &mut BTreeSet<String>,
    paths: &mut BTreeMap<String, Option<Vec<u8>>>,
    remaining: &mut usize,
) {
    if *remaining == 0 {
        return;
    }
    *remaining -= 1;
    if active.len() > 64 || !active.insert(id.into()) {
        *remaining = 0;
        return;
    }
    let object = &objects[id];
    let isa = object["isa"].as_str().unwrap_or("");
    if (!object["path"].is_null() && !object["path"].is_string())
        || (!object["sourceTree"].is_null() && !object["sourceTree"].is_string())
        || string_list(&object["children"]).is_err()
    {
        *remaining = 0;
        return;
    }
    let directory = match object["sourceTree"].as_str().unwrap_or("<group>") {
        "<group>" => base,
        "SOURCE_ROOT" => source_root,
        _ => {
            active.remove(id);
            return;
        }
    };
    if let Some(path) = relative(directory, object["path"].as_str().unwrap_or("")) {
        paths
            .entry(id.into())
            .and_modify(|old| {
                if old.as_ref() != Some(&path) {
                    *old = None;
                }
            })
            .or_insert(Some(path.clone()));
        if matches!(isa, "PBXGroup" | "PBXVariantGroup") {
            for child in strings(&object["children"]) {
                group_paths(objects, child, &path, source_root, active, paths, remaining);
            }
        }
    }
    active.remove(id);
}
/// Byte spans of object definitions, by object ID.
pub type ObjectSpans = BTreeMap<String, (usize, usize)>;

/// The whole plist of a `project.pbxproj` (at most 1 MiB, so the limits are
/// sized to the file) and the byte span of each object definition.
pub fn pbxproj(source: &[u8]) -> Result<(Value, ObjectSpans)> {
    let mut parser = Plist {
        source,
        offset: 0,
        nodes: 0,
        node_limit: 400_000,
        token_limit: 1024 * 1024,
        members: Some(Vec::new()),
    };
    let plist = parser.value(0)?;
    parser.trivia()?;
    if parser.offset != source.len() {
        bail!("trailing Xcode data");
    }
    if !plist["objects"].is_object() {
        bail!("missing Xcode objects");
    }
    let spans = parser
        .members
        .take()
        .unwrap_or_default()
        .into_iter()
        .map(|(key, start, end)| (key, (start, end)))
        .collect();
    Ok((plist, spans))
}

/// Group and file-reference locations reached from the main group, relative to
/// `root` (the directory holding the `.xcodeproj`). `None` marks an ambiguous
/// location. Empty when the project sets its own directory.
pub fn locations(plist: &Value, root: &[u8]) -> BTreeMap<String, Option<Vec<u8>>> {
    let mut locations = BTreeMap::new();
    let project = &plist["objects"][plist["rootObject"].as_str().unwrap_or("")];
    if project["isa"] != "PBXProject"
        || !empty_setting(&project["projectDirPath"])
        || !empty_setting(&project["projectRoot"])
    {
        return locations;
    }
    if let Some(main) = project["mainGroup"].as_str() {
        let mut remaining = 50_000;
        group_paths(
            &plist["objects"],
            main,
            root,
            root,
            &mut BTreeSet::new(),
            &mut locations,
            &mut remaining,
        );
    }
    locations
}

pub fn xcode(raw: &[u8], source: &[u8]) -> Result<Parsed> {
    let mut parser = Plist {
        source,
        offset: 0,
        nodes: 0,
        node_limit: 50_000,
        token_limit: 4096,
        members: None,
    };
    let plist = parser.value(0)?;
    parser.trivia()?;
    if parser.offset != source.len() {
        bail!("trailing Xcode data");
    }
    let objects = plist["objects"]
        .as_object()
        .context("missing Xcode objects")?;
    let project = &plist["objects"][plist["rootObject"].as_str().context("missing Xcode root")?];
    if project["isa"] != "PBXProject" {
        bail!("unknown Xcode root");
    }
    let pieces: Vec<_> = raw.split(|b| *b == b'/').collect();
    let source_root = pieces[..pieces.len().saturating_sub(2)].join(&b'/');
    if !empty_setting(&project["projectDirPath"]) || !empty_setting(&project["projectRoot"]) {
        bail!("custom Xcode project directory unsupported");
    }
    let mut locations = BTreeMap::new();
    let mut remaining = 50_000;
    group_paths(
        &plist["objects"],
        project["mainGroup"]
            .as_str()
            .context("missing Xcode main group")?,
        &source_root,
        &source_root,
        &mut BTreeSet::new(),
        &mut locations,
        &mut remaining,
    );
    if remaining == 0 {
        bail!("Xcode group traversal limit");
    }
    let mut parsed = Parsed::default();
    let project_supported = configuration_supported(&plist["objects"], project)?;
    for target_id in string_list(&project["targets"])? {
        let target = objects.get(target_id).context("missing Xcode target")?;
        if target["isa"] != "PBXNativeTarget" {
            continue;
        }
        let mut incomplete = !project_supported
            || !configuration_supported(&plist["objects"], target)?
            || !string_list(&target["buildRules"])?.is_empty();
        let mut module = Module {
            name: target["name"]
                .as_str()
                .context("missing target name")?
                .into(),
            key: target_id.into(),
            ..Module::default()
        };
        for group_id in string_list(&target["fileSystemSynchronizedGroups"])? {
            let group = &plist["objects"][group_id];
            if group["isa"] != "PBXFileSystemSynchronizedRootGroup"
                || !string_list(&group["exceptions"])?.is_empty()
                || (!group["explicitFileTypes"].is_null()
                    && group["explicitFileTypes"]
                        .as_object()
                        .is_none_or(|v| !v.is_empty()))
            {
                parsed.diagnostic("swift_xcode_membership_unsupported");
                incomplete = true;
                continue;
            }
            if let Some(Some(path)) = locations.get(group_id) {
                module.roots.push(path.clone());
            } else {
                parsed.diagnostic("swift_xcode_membership_unsupported");
                incomplete = true;
            }
        }
        for phase_id in string_list(&target["buildPhases"])? {
            let phase = &plist["objects"][phase_id];
            if phase["isa"] == "PBXShellScriptBuildPhase" || !phase["isa"].is_string() {
                incomplete = true;
            }
            if phase["isa"] != "PBXSourcesBuildPhase" {
                continue;
            }
            for build_id in string_list(&phase["files"])? {
                let build = &plist["objects"][build_id];
                if build["isa"] != "PBXBuildFile"
                    || !build["platformFilter"].is_null()
                    || !build["platformFilters"].is_null()
                {
                    parsed.diagnostic("swift_xcode_membership_unsupported");
                    incomplete = true;
                    continue;
                }
                if let Some(Some(path)) = build["fileRef"].as_str().and_then(|id| locations.get(id))
                {
                    let file = &plist["objects"][build["fileRef"].as_str().unwrap()];
                    let file_type = file
                        .get("explicitFileType")
                        .or_else(|| file.get("lastKnownFileType"));
                    if file["isa"] != "PBXFileReference"
                        || (path.ends_with(b".swift")
                            && file_type.is_some_and(|v| v != "sourcecode.swift"))
                    {
                        incomplete = true;
                    }
                    module.files.push(path.clone());
                } else {
                    parsed.diagnostic("swift_xcode_membership_unsupported");
                    incomplete = true;
                }
            }
        }
        if !incomplete && (!module.roots.is_empty() || !module.files.is_empty()) {
            parsed.modules.push(module);
        } else if incomplete {
            parsed.diagnostic("swift_xcode_membership_unsupported");
        }
    }
    Ok(parsed)
}
