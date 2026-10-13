//! SM10.1: Docker Compose contexts (plan §3.3). Per directory, the default context
//! is the first of `compose.yaml`, `compose.yml`, `docker-compose.yaml` and
//! `docker-compose.yml`, merged with its `*.override.*` file. Every other Compose
//! file is a separate, unpaired context. Profiles are outside the default context:
//! each profile is its own context of the profile-less services plus its own.
//!
//! Each service is an entity homed in its context. Its kind and technology come
//! from the catalog by exact image repository; an unlisted image is only a
//! reference, and a name is never a role.
//! - Published ports are `ingress` under their service, named as written.
//! - `depends_on` is `starts_after` (ordering only); its condition is the label.
//! - An environment value is a `configured_endpoint` only when it names exactly
//!   one other service of the same context on a shared network.
//!
//! Interpolation stays symbolic: `${VAR:-default}` is never substituted, and
//! `env_file` and tracked `.env` files are never read. Values are never copied
//! into the publication; labels carry variable names.
//!
//! Merge subset for the override file:
//! - `image`, `container_name`, `network_mode` and `profiles` replace;
//! - `ports` append, without repeating an identical entry;
//! - `environment` merges by name, and the override's value wins;
//! - `depends_on` and `networks` merge by name;
//! - `!reset` removes a field and `!override` replaces it;
//! - `extends` and top-level `include` are not followed, and are noted.

use super::catalog;
use super::model::*;
use super::packages::{
    b64, parent_dir, record_id, text, Budget, Builder, Cite, Declarations, Placement,
};
use super::yaml::{self, Node};
use std::collections::{BTreeMap, BTreeSet};

pub const ADAPTER: &str = "compose";
pub const VERSION: u64 = 1;

/// Compose's own lookup order (compose-go `DefaultFileNames`).
const DEFAULT_NAMES: [&str; 4] = [
    "compose.yaml",
    "compose.yml",
    "docker-compose.yml",
    "docker-compose.yaml",
];
/// The override paired with any default file: the first present
/// (compose-go `DefaultOverrideFileNames`).
const OVERRIDE_NAMES: [&str; 4] = [
    "compose.override.yml",
    "compose.override.yaml",
    "docker-compose.override.yml",
    "docker-compose.override.yaml",
];
/// Profile contexts per Compose context.
const MAX_PROFILES: usize = 16;
const MAX_SERVICES: usize = 1000;
const MAX_PORTS: usize = 64;
const MAX_ENVIRONMENT: usize = 512;
const MAX_DEPENDENCIES: usize = 512;
const MAX_NETWORKS: usize = 64;
const MAX_ALIASES: usize = 64;
/// Variable-name segments that make a bare value an address.
const ADDRESS_SEGMENTS: [&str; 11] = [
    "HOST", "HOSTNAME", "ADDR", "ADDRESS", "SERVER", "URL", "URI", "ENDPOINT", "DSN", "BROKER",
    "BROKERS",
];

/// A declaration site: an input file (by index) and a byte offset in it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Site {
    file: usize,
    at: usize,
}

#[derive(Clone, Debug)]
struct Environment {
    /// The literal value; None when the variable has no value in the file.
    value: Option<String>,
    site: Site,
    /// The declaration this one replaced (base file, for an override).
    replaced: Option<Site>,
}

#[derive(Clone, Debug, Default)]
struct Service {
    name: String,
    sites: Vec<Site>,
    image: Option<(String, Site)>,
    ports: Vec<(String, Site)>,
    environment: BTreeMap<String, Environment>,
    depends: BTreeMap<String, (Option<String>, Site)>,
    /// Network → aliases; None means the default network.
    networks: Option<BTreeMap<String, BTreeSet<String>>>,
    network_mode: bool,
    container_name: Option<String>,
    profiles: Vec<String>,
    /// Profile names that are not valid; the service then joins no context.
    invalid_profiles: bool,
}

/// One Compose context: its inputs and the merged services.
struct Project {
    local: String,
    name: String,
    inputs: Vec<usize>,
    is_default: bool,
    services: Vec<Service>,
}

fn is_compose_name(name: &str) -> bool {
    if DEFAULT_NAMES.contains(&name) {
        return true;
    }
    let Some(stem) = name
        .strip_suffix(".yaml")
        .or_else(|| name.strip_suffix(".yml"))
    else {
        return false;
    };
    ["compose.", "docker-compose."]
        .iter()
        .any(|p| stem.strip_prefix(p).is_some_and(|rest| !rest.is_empty()))
}

fn file_name(path: &[u8]) -> &[u8] {
    path.rsplit(|b| *b == b'/').next().unwrap_or(path)
}

fn display(path: &[u8]) -> String {
    String::from_utf8_lossy(path).into_owned()
}

/// The line holding byte `at`, without its line break.
fn line_span(source: &[u8], at: usize) -> Option<(usize, usize)> {
    let at = at.min(source.len());
    let start = source[..at]
        .iter()
        .rposition(|b| *b == b'\n')
        .map_or(0, |i| i + 1);
    let mut end = source[at..]
        .iter()
        .position(|b| *b == b'\n')
        .map_or(source.len(), |i| at + i);
    if end > start && source[end - 1] == b'\r' {
        end -= 1;
    }
    (start < end).then_some((start, end))
}

fn valid_profile(name: &str) -> bool {
    let bytes = name.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 64
        && bytes[0].is_ascii_alphanumeric()
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(b))
}

fn valid_variable(name: &str) -> bool {
    let bytes = name.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 128
        && (bytes[0].is_ascii_alphabetic() || bytes[0] == b'_')
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || *b == b'_')
}

fn valid_protocol(scheme: &str) -> bool {
    let bytes = scheme.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 32
        && bytes[0].is_ascii_lowercase()
        && bytes
            .iter()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"+.-".contains(b))
}

fn is_hostname(host: &str) -> bool {
    let bytes = host.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 253
        && bytes[0].is_ascii_alphanumeric()
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(b))
}

/// What an environment value says about a destination.
#[derive(Debug, PartialEq, Eq)]
enum Address {
    /// A literal host, with the URL scheme when there is one.
    Host(String, Option<String>),
    /// An address whose host is interpolated.
    Symbolic,
    Other,
}

/// Masks interpolation: `${…}` (nested braces included) and `$NAME` become
/// U+0001; `$$` is a literal `$`. Nothing is substituted.
fn mask(value: &str) -> String {
    let chars: Vec<char> = value.chars().collect();
    let mut out = String::new();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] != '$' {
            out.push(chars[i]);
            i += 1;
            continue;
        }
        match chars.get(i + 1) {
            Some('$') => {
                out.push('$');
                i += 2;
            }
            Some('{') => {
                let mut depth = 0usize;
                let mut j = i + 1;
                while j < chars.len() {
                    match chars[j] {
                        '{' => depth += 1,
                        '}' => {
                            depth -= 1;
                            if depth == 0 {
                                break;
                            }
                        }
                        _ => {}
                    }
                    j += 1;
                }
                out.push('\u{1}');
                i = j + 1;
            }
            Some(c) if c.is_ascii_alphabetic() || *c == '_' => {
                let mut j = i + 1;
                while j < chars.len() && (chars[j].is_ascii_alphanumeric() || chars[j] == '_') {
                    j += 1;
                }
                out.push('\u{1}');
                i = j;
            }
            _ => {
                out.push('$');
                i += 1;
            }
        }
    }
    out
}

fn address_key(key: &str) -> bool {
    key.to_ascii_uppercase()
        .split('_')
        .any(|segment| ADDRESS_SEGMENTS.contains(&segment))
}

fn address(key: &str, value: &str) -> Address {
    let masked = mask(value);
    // A list of hosts (`a:1,b:2`, `http://a http://b`) names no single destination.
    if masked.contains(',') || masked.trim().contains(char::is_whitespace) {
        return Address::Other;
    }
    if let Some(i) = masked.find("://") {
        let scheme = &masked[..i];
        let valid_scheme = !scheme.is_empty()
            && scheme.as_bytes()[0].is_ascii_alphabetic()
            && scheme
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"+.-".contains(&b));
        if valid_scheme {
            let rest = &masked[i + 3..];
            let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
            let host_port = authority.rsplit('@').next().unwrap_or("");
            if host_port.starts_with('[') {
                return Address::Other;
            }
            let host = host_port.split(':').next().unwrap_or("");
            if host.contains('\u{1}') {
                return Address::Symbolic;
            }
            if !is_hostname(host) {
                return Address::Other;
            }
            let scheme = scheme.to_ascii_lowercase();
            let protocol = valid_protocol(&scheme).then_some(scheme);
            return Address::Host(host.to_owned(), protocol);
        }
    }
    let address_like = address_key(key);
    if let Some((host, port)) = masked.split_once(':') {
        let port_ok = port == "\u{1}"
            || (!port.is_empty() && port.len() <= 5 && port.bytes().all(|b| b.is_ascii_digit()));
        if port_ok && is_hostname(host) {
            return Address::Host(host.to_owned(), None);
        }
        if port_ok && host.contains('\u{1}') && address_like {
            return Address::Symbolic;
        }
        return Address::Other;
    }
    if address_like {
        if masked.contains('\u{1}') {
            return Address::Symbolic;
        }
        if is_hostname(&masked) {
            return Address::Host(masked, None);
        }
    }
    Address::Other
}

/// A host that clearly names no service: an IP literal or `localhost`.
fn never_a_service(host: &str) -> bool {
    host.eq_ignore_ascii_case("localhost") || host.bytes().all(|b| b.is_ascii_digit() || b == b'.')
}

/// A scalar's text, or None for a null or a collection.
fn scalar(node: &Node) -> Option<&str> {
    if node.is_null() {
        None
    } else {
        node.str()
    }
}

struct Reader<'b, 'a> {
    b: &'b mut Builder<'a>,
    files: Vec<Vec<u8>>,
}

impl<'b, 'a> Reader<'b, 'a> {
    fn cite(&self, site: Site) -> Cite<'_> {
        let path = self.files[site.file].as_slice();
        let span = self
            .b
            .inventory
            .kept
            .get(path)
            .and_then(|source| line_span(source, site.at));
        (path, span)
    }

    fn note(&mut self, code: &str, message: String, file: usize) {
        let path = self.files[file].clone();
        self.b.note(ADAPTER, code, message, Some(&path));
    }

    /// Reads and parses one Compose file; a failure is noted and withholds it.
    fn load(&mut self, file: usize) -> Option<Node> {
        let path = self.files[file].clone();
        let name = display(&path);
        let Some(source) = self.b.inventory.kept.get(&path) else {
            self.note(
                "excluded_input",
                format!("{name} is not read: it is outside the analysis budget or too large."),
                file,
            );
            return None;
        };
        let document = match yaml::parse(source) {
            Ok(document) => document,
            Err(failure) => {
                self.note(
                    "unsupported_construct",
                    format!(
                        "{name} is not read: {} (line {}).",
                        failure.reason, failure.line
                    ),
                    file,
                );
                return None;
            }
        };
        if document.more_documents {
            self.note(
                "unsupported_construct",
                format!("{name} holds more than one YAML document; only the first is read."),
                file,
            );
        }
        if let Some(first) = document.duplicate_keys.first() {
            let line = source[..(*first).min(source.len())]
                .iter()
                .filter(|b| **b == b'\n')
                .count()
                + 1;
            self.note(
                "unsupported_construct",
                format!(
                    "{name} repeats a key (first at line {line}); the first declaration is used."
                ),
                file,
            );
        }
        let mut root = document.root?;
        yaml::merge_keys(&mut root);
        if root.map().is_none() && !root.is_null() {
            self.note(
                "unsupported_construct",
                format!("{name} is not a Compose mapping."),
                file,
            );
            return None;
        }
        if root.get("include").is_some() {
            self.note(
                "unsupported_construct",
                format!("{name} includes other files; they are not followed."),
                file,
            );
        }
        Some(root)
    }

    /// Applies one file's declaration of a service onto the merged service.
    fn apply(&mut self, service: &mut Service, file: usize, key_at: usize, node: &Node) {
        let name = display(&self.files[file]);
        service.sites.push(Site { file, at: key_at });
        let Some(entries) = node.map() else {
            if !node.is_null() {
                self.note(
                    "unsupported_construct",
                    format!("Service {} in {name} is not a mapping.", service.name),
                    file,
                );
            }
            return;
        };
        for (key, value) in entries {
            let Some(field) = key.str() else { continue };
            let site = Site { file, at: key.at };
            let reset = value.tag.as_deref() == Some("reset");
            let replace = value.tag.as_deref() == Some("override");
            match field {
                "image" => {
                    service.image = if reset {
                        None
                    } else {
                        scalar(value).map(|image| (image.to_owned(), site))
                    };
                    if !reset && service.image.is_none() && !value.is_null() {
                        self.note(
                            "unsupported_construct",
                            format!("The image of service {} in {name} is not a literal; it is not shown.", service.name),
                            file,
                        );
                    }
                }
                "container_name" => {
                    service.container_name = if reset { None } else { scalar(value).map(str::to_owned) }
                }
                "network_mode" => service.network_mode = !reset && scalar(value).is_some(),
                "profiles" => {
                    service.profiles.clear();
                    service.invalid_profiles = false;
                    if reset {
                        continue;
                    }
                    for item in value.seq().unwrap_or_default() {
                        match scalar(item) {
                            Some(p) if valid_profile(p) => service.profiles.push(p.to_owned()),
                            _ => service.invalid_profiles = true,
                        }
                    }
                    service.profiles.sort();
                    service.profiles.dedup();
                    if service.invalid_profiles {
                        self.note(
                            "unsupported_construct",
                            format!("Service {} in {name} has a profile that is not a valid name; it is not shown.", service.name),
                            file,
                        );
                    }
                }
                "ports" => {
                    if reset || replace {
                        service.ports.clear();
                    }
                    for item in value.seq().unwrap_or_default() {
                        let Some(entry) = port_entry(item) else {
                            self.note(
                                "unsupported_construct",
                                format!("A ports entry of service {} in {name} is not understood.", service.name),
                                file,
                            );
                            continue;
                        };
                        if service.ports.len() < MAX_PORTS && !service.ports.iter().any(|(p, _)| *p == entry) {
                            service.ports.push((entry, Site { file, at: item.at }));
                        }
                    }
                }
                "environment" => {
                    if reset || replace {
                        service.environment.clear();
                    }
                    for (variable, value, at) in environment(value) {
                        if !valid_variable(&variable) || service.environment.len() >= MAX_ENVIRONMENT {
                            continue;
                        }
                        let site = Site { file, at };
                        let replaced = service.environment.get(&variable).map(|e| e.site);
                        service.environment.insert(variable, Environment { value, site, replaced });
                    }
                }
                "depends_on" => {
                    if reset || replace {
                        service.depends.clear();
                    }
                    let entries: Vec<(&Node, Option<String>)> = match (value.seq(), value.map()) {
                        (Some(items), _) => items.iter().map(|item| (item, None)).collect(),
                        (_, Some(map)) => map
                            .iter()
                            .map(|(key, options)| {
                                (key, options.get("condition").and_then(scalar).map(str::to_owned))
                            })
                            .collect(),
                        _ => Vec::new(),
                    };
                    for (key, condition) in entries {
                        let Some(dependency) = scalar(key) else { continue };
                        if service.depends.len() >= MAX_DEPENDENCIES && !service.depends.contains_key(dependency) {
                            continue;
                        }
                        service
                            .depends
                            .insert(dependency.to_owned(), (condition, Site { file, at: key.at }));
                    }
                }
                "networks" => {
                    if reset {
                        service.networks = None;
                        continue;
                    }
                    let networks = if replace {
                        service.networks.insert(BTreeMap::new())
                    } else {
                        service.networks.get_or_insert_with(BTreeMap::new)
                    };
                    let entries: Vec<(&Node, Option<&Node>)> = match (value.seq(), value.map()) {
                        (Some(items), _) => items.iter().map(|item| (item, None)).collect(),
                        (_, Some(map)) => map.iter().map(|(key, options)| (key, Some(options))).collect(),
                        _ => Vec::new(),
                    };
                    for (key, options) in entries {
                        let Some(network) = scalar(key) else { continue };
                        if networks.len() >= MAX_NETWORKS && !networks.contains_key(network) {
                            continue;
                        }
                        let aliases = networks.entry(network.to_owned()).or_default();
                        let declared = options.and_then(|o| o.get("aliases")).and_then(Node::seq);
                        for alias in declared.unwrap_or_default() {
                            if aliases.len() >= MAX_ALIASES {
                                break;
                            }
                            if let Some(alias) = scalar(alias) {
                                aliases.insert(alias.to_ascii_lowercase());
                            }
                        }
                    }
                }
                "extends" => self.note(
                    "unsupported_construct",
                    format!("Service {} in {name} extends another service; that declaration is not followed.", service.name),
                    file,
                ),
                _ => {}
            }
        }
    }
}

/// A `ports` entry as written, or the long syntax as `[ip:]published:target[/protocol]`.
fn port_entry(item: &Node) -> Option<String> {
    if let Some(text) = scalar(item) {
        return (!text.is_empty() && text.len() <= 256).then(|| text.to_owned());
    }
    let target = item.get("target").and_then(scalar)?;
    let mut entry = String::new();
    if let Some(ip) = item.get("host_ip").and_then(scalar) {
        entry.push_str(ip);
        entry.push(':');
    }
    if let Some(published) = item.get("published").and_then(scalar) {
        entry.push_str(published);
        entry.push(':');
    }
    entry.push_str(target);
    if let Some(protocol) = item.get("protocol").and_then(scalar) {
        if protocol != "tcp" {
            entry.push('/');
            entry.push_str(protocol);
        }
    }
    (entry.len() <= 256).then_some(entry)
}

/// `environment` as (name, literal value, offset) in either syntax.
fn environment(node: &Node) -> Vec<(String, Option<String>, usize)> {
    let mut out = Vec::new();
    if let Some(map) = node.map() {
        for (key, value) in map {
            if let Some(name) = key.str() {
                out.push((name.to_owned(), scalar(value).map(str::to_owned), key.at));
            }
        }
    } else if let Some(items) = node.seq() {
        for item in items {
            let Some(entry) = scalar(item) else { continue };
            match entry.split_once('=') {
                Some((name, value)) => out.push((name.to_owned(), Some(value.to_owned()), item.at)),
                None => out.push((entry.to_owned(), None, item.at)),
            }
        }
    }
    out
}

/// Declares every Compose context of the repository, within `budget`.
pub fn declarations(inventory: &super::inventory::Inventory, budget: Budget) -> Declarations {
    let mut b = Builder::new(inventory, budget);
    let mut reader = Reader {
        b: &mut b,
        files: Vec::new(),
    };
    // Compose files by directory, from every regular file of the inventory.
    let mut directories: BTreeMap<Vec<u8>, Vec<Vec<u8>>> = BTreeMap::new();
    for entry in &inventory.entries {
        let path = &entry.path;
        let name = String::from_utf8_lossy(file_name(path)).into_owned();
        if !matches!(entry.kind, super::inventory::Kind::Regular { .. })
            || !is_compose_name(&name)
            || path.split(|b| *b == b'/').any(|p| p == b"node_modules")
        {
            continue;
        }
        directories
            .entry(parent_dir(path))
            .or_default()
            .push(path.clone());
    }
    let mut projects: Vec<Project> = Vec::new();
    let mut default_taken = false;
    for (dir, mut paths) in directories {
        paths.sort();
        let in_dir = |name: &str| super::packages::join(&dir, name.as_bytes());
        let base = DEFAULT_NAMES
            .iter()
            .map(|n| in_dir(n))
            .find(|p| paths.contains(p));
        let override_file = base.as_ref().and_then(|_| {
            OVERRIDE_NAMES
                .iter()
                .map(|n| in_dir(n))
                .find(|p| paths.contains(p))
        });
        // The first directory in path order with a default file holds the default
        // context, even when that file cannot be read.
        let claims_default = base.is_some() && !default_taken;
        default_taken |= claims_default;
        let mut groups: Vec<(Vec<Vec<u8>>, bool)> = Vec::new();
        if let Some(base) = &base {
            groups.push((
                [Some(base.clone()), override_file.clone()]
                    .into_iter()
                    .flatten()
                    .collect(),
                true,
            ));
        }
        for path in &paths {
            if Some(path) != base.as_ref() && Some(path) != override_file.as_ref() {
                groups.push((vec![path.clone()], false));
            }
        }
        for (inputs, is_base) in groups {
            let indices: Vec<usize> = inputs
                .iter()
                .map(|p| {
                    reader.files.push(p.clone());
                    reader.files.len() - 1
                })
                .collect();
            let roots: Vec<Option<Node>> = indices.iter().map(|i| reader.load(*i)).collect();
            if roots.iter().any(Option::is_none) {
                if indices.len() > 1 {
                    reader.note(
                        "unsupported_construct",
                        format!(
                            "The Compose context of {} is not shown: one of its files is not read.",
                            display(&inputs[0])
                        ),
                        indices[0],
                    );
                }
                continue;
            }
            let mut services: BTreeMap<String, Service> = BTreeMap::new();
            for (index, root) in indices.iter().zip(roots.iter().flatten()) {
                let declared = root.get("services");
                let Some(entries) = declared.and_then(Node::map) else {
                    if declared.is_some_and(|d| !d.is_null()) {
                        reader.note(
                            "unsupported_construct",
                            format!("services in {} is not a mapping.", display(&inputs[0])),
                            *index,
                        );
                    }
                    continue;
                };
                for (key, node) in entries {
                    let Some(name) = key.str() else { continue };
                    if services.len() >= MAX_SERVICES && !services.contains_key(name) {
                        continue;
                    }
                    let service = services.entry(name.to_owned()).or_insert_with(|| Service {
                        name: name.to_owned(),
                        ..Default::default()
                    });
                    reader.apply(service, *index, key.at, node);
                }
            }
            let names: Vec<String> = inputs.iter().map(|p| display(p)).collect();
            let local = if is_base {
                format!("d.{}", b64(&dir))
            } else {
                format!("f.{}", b64(&inputs[0]))
            };
            let is_default = is_base && claims_default;
            projects.push(Project {
                local,
                name: names.join(" + "),
                inputs: indices,
                is_default,
                services: services.into_values().collect(),
            });
        }
    }
    emit(&mut reader, &projects);
    let declared = b.out.entities.len() as u64;
    let related = b.out.relations.len() as u64;
    if !projects.is_empty() || b.out.notes.contains_key(ADAPTER) {
        b.out.counts.insert(ADAPTER, (declared, related));
    }
    b.out
}

/// One context to emit: its record, local key and the services it holds.
struct Scene<'p> {
    id: String,
    local: String,
    services: Vec<&'p Service>,
    /// The services' names, for constant-time lookups.
    names: BTreeSet<&'p str>,
}

fn emit(reader: &mut Reader, projects: &[Project]) {
    // Contexts and services first, so a tight budget drops arrows before systems.
    let mut scenes: Vec<Scene> = Vec::new();
    for project in projects {
        let profiles: BTreeSet<&String> = project
            .services
            .iter()
            .filter(|s| !s.invalid_profiles)
            .flat_map(|s| &s.profiles)
            .collect();
        if profiles.len() > MAX_PROFILES {
            reader.note(
                "analysis_budget",
                format!(
                    "{} declares more than {MAX_PROFILES} profiles; the rest are not shown.",
                    project.name
                ),
                project.inputs[0],
            );
        }
        let mut variants: Vec<(Option<&String>, String)> = vec![(None, project.local.clone())];
        for profile in profiles.into_iter().take(MAX_PROFILES) {
            variants.push((
                Some(profile),
                format!("{}.p.{}", project.local, b64(profile.as_bytes())),
            ));
        }
        for (profile, local) in variants {
            let id = record_id(ADAPTER, local.clone());
            let context = Context {
                id: id.clone(),
                kind: ContextKind::Compose,
                name: text(
                    &match profile {
                        None => project.name.clone(),
                        Some(p) => format!("{} · profile {p}", project.name),
                    },
                    256,
                    "Compose",
                ),
                adapter: ADAPTER.into(),
                inputs: project
                    .inputs
                    .iter()
                    .map(|i| super::text::encode_path(&reader.files[*i]))
                    .collect(),
                is_default: project.is_default && profile.is_none(),
                profiles: profile.map(|p| vec![p.clone()]).unwrap_or_default(),
                parent_id: None,
                instantiated_by: None,
            };
            if !reader.b.context(ADAPTER, context) {
                break;
            }
            let services: Vec<&Service> = project
                .services
                .iter()
                .filter(|s| !s.invalid_profiles)
                .filter(|s| {
                    s.profiles.is_empty() || profile.is_some_and(|p| s.profiles.contains(p))
                })
                .collect();
            let names = services.iter().map(|s| s.name.as_str()).collect();
            scenes.push(Scene {
                id,
                local,
                services,
                names,
            });
        }
    }
    for scene in &scenes {
        for service in &scene.services {
            declare_service(reader, scene, service);
        }
    }
    for scene in &scenes {
        for service in &scene.services {
            declare_ports(reader, scene, service);
        }
    }
    for scene in &scenes {
        for service in &scene.services {
            declare_ordering(reader, scene, service);
        }
    }
    for scene in &scenes {
        resolve_endpoints(reader, scene);
    }
}

fn service_id(scene: &Scene, name: &str) -> String {
    record_id(
        ADAPTER,
        format!("{}.s.{}", scene.local, b64(name.as_bytes())),
    )
}

fn declare_service(reader: &mut Reader, scene: &Scene, service: &Service) {
    let id = service_id(scene, &service.name);
    let name = text(&service.name, 256, "service");
    let technology = service
        .image
        .as_ref()
        .and_then(|(image, _)| catalog::technology(image));
    let kind = technology
        .as_ref()
        .map_or(EntityKind::Application, |(_, k)| *k);
    let Some(first) = service.sites.first().copied() else {
        return;
    };
    let cite = reader.cite(first);
    let (path, span) = (cite.0.to_vec(), cite.1);
    if !reader.b.entity(
        ADAPTER,
        id.clone(),
        kind,
        name,
        Vec::new(),
        (&path, span),
        Some(scene.id.clone()),
        None,
    ) {
        return;
    }
    for site in service.sites.iter().skip(1) {
        let cite = reader.cite(*site);
        let (path, span) = (cite.0.to_vec(), cite.1);
        reader.b.add_proof(&id, (&path, span), None);
    }
    if let Some((_, site)) = &service.image {
        let cite = reader.cite(*site);
        let (path, span) = (cite.0.to_vec(), cite.1);
        reader.b.add_proof(&id, (&path, span), Some("image".into()));
    }
    let reference = match (&technology, &service.image) {
        (None, Some((image, _))) => Some(text(image, 256, "")).filter(|r| !r.is_empty()),
        _ => None,
    };
    reader.b.update(&id, |entity| {
        entity.detail = Some("Compose service".into());
        entity.technology = technology.map(|(t, _)| t);
        entity.reference = reference;
    });
    reader.b.occurrence(&id, &scene.id);
}

fn declare_ports(reader: &mut Reader, scene: &Scene, service: &Service) {
    let parent = service_id(scene, &service.name);
    if !reader.b.entity_ids.contains(&parent) {
        return;
    }
    for (entry, site) in &service.ports {
        let id = record_id(
            ADAPTER,
            format!(
                "{}.s.{}.port.{}",
                scene.local,
                b64(service.name.as_bytes()),
                b64(entry.as_bytes())
            ),
        );
        let cite = reader.cite(*site);
        let (path, span) = (cite.0.to_vec(), cite.1);
        let name = text(entry, 256, "port");
        if reader.b.entity(
            ADAPTER,
            id.clone(),
            EntityKind::Ingress,
            name,
            Vec::new(),
            (&path, span),
            Some(scene.id.clone()),
            None,
        ) {
            reader.b.occurrence_under(&id, &scene.id, Some(&parent));
            reader.b.relation(
                ADAPTER,
                Family::Contains,
                &parent,
                &id,
                Some((&path, span)),
                Vec::new(),
            );
        }
    }
}

fn declare_ordering(reader: &mut Reader, scene: &Scene, service: &Service) {
    let source = service_id(scene, &service.name);
    for (dependency, (condition, site)) in &service.depends {
        if dependency == &service.name || !scene.names.contains(dependency.as_str()) {
            continue;
        }
        let target = service_id(scene, dependency);
        let cite = reader.cite(*site);
        let (path, span) = (cite.0.to_vec(), cite.1);
        let label = condition
            .as_ref()
            .map(|c| text(c, 256, ""))
            .filter(|c| !c.is_empty());
        reader.b.relation_with(
            ADAPTER,
            Family::StartsAfter,
            &source,
            &target,
            vec![((&path, span), None)],
            Placement {
                context: Some(scene.id.clone()),
                label,
                protocol: None,
            },
            Vec::new(),
        );
    }
}

/// Networks a service joins, with its aliases on each; None with `network_mode`.
fn networks(service: &Service) -> Option<BTreeMap<String, BTreeSet<String>>> {
    if service.network_mode {
        return None;
    }
    Some(
        service
            .networks
            .clone()
            .unwrap_or_else(|| BTreeMap::from([("default".to_owned(), BTreeSet::new())])),
    )
}

fn resolve_endpoints(reader: &mut Reader, scene: &Scene) {
    // Host name → (service index, network) for every name a service answers to.
    let mut names: BTreeMap<String, Vec<(usize, String)>> = BTreeMap::new();
    for (index, service) in scene.services.iter().enumerate() {
        let Some(joined) = networks(service) else {
            continue;
        };
        for (network, aliases) in &joined {
            let mut answers: BTreeSet<String> = aliases.clone();
            answers.insert(service.name.to_ascii_lowercase());
            if let Some(container) = &service.container_name {
                answers.insert(container.to_ascii_lowercase());
            }
            for name in answers {
                names
                    .entry(name)
                    .or_default()
                    .push((index, network.clone()));
            }
        }
    }
    for (index, consumer) in scene.services.iter().enumerate() {
        let source = service_id(scene, &consumer.name);
        if !reader.b.entity_ids.contains(&source) {
            continue;
        }
        let joined = networks(consumer);
        for (variable, entry) in &consumer.environment {
            let Some(value) = &entry.value else { continue };
            let file = entry.site.file;
            match address(variable, value) {
                Address::Other => {}
                Address::Symbolic => reader.note_about(
                    "unresolved_destination",
                    format!("The host in {variable} is interpolated, so its destination is not resolved."),
                    file,
                    &source,
                ),
                Address::Host(host, protocol) => {
                    let host = host.to_ascii_lowercase();
                    let all: Vec<&(usize, String)> = names.get(&host).map(|v| v.iter().collect()).unwrap_or_default();
                    let shared: BTreeSet<usize> = all
                        .iter()
                        .filter(|(target, network)| {
                            *target != index && joined.as_ref().is_some_and(|j| j.contains_key(network))
                        })
                        .map(|(target, _)| *target)
                        .collect();
                    if all.iter().any(|(target, _)| *target == index) && shared.is_empty() {
                        continue; // the service names itself
                    }
                    match shared.len() {
                        1 => {
                            let target = scene.services[*shared.iter().next().unwrap()];
                            let target_id = service_id(scene, &target.name);
                            let mut proof = Vec::new();
                            let cite = reader.cite(entry.site);
                            let (path, span) = (cite.0.to_vec(), cite.1);
                            let replaced = entry.replaced.map(|site| {
                                let cite = reader.cite(site);
                                (cite.0.to_vec(), cite.1)
                            });
                            proof.push(((path.as_slice(), span), Some(format!("{variable} names service {}", target.name))));
                            if let Some((path, span)) = &replaced {
                                proof.push(((path.as_slice(), *span), Some("replaced in the merged context".into())));
                            }
                            reader.b.relation_with(
                                ADAPTER,
                                Family::ConfiguredEndpoint,
                                &source,
                                &target_id,
                                proof,
                                Placement {
                                    context: Some(scene.id.clone()),
                                    label: Some(text(variable, 256, "variable")),
                                    protocol,
                                },
                                Vec::new(),
                            );
                        }
                        0 if !all.is_empty() => reader.note_about(
                            "unresolved_destination",
                            format!("{variable} names a service that shares no network with {}.", consumer.name),
                            file,
                            &source,
                        ),
                        0 if !host.contains('.') && !never_a_service(&host) && joined.is_some() => reader.note_about(
                            "unresolved_destination",
                            format!("{variable} names no service of this context."),
                            file,
                            &source,
                        ),
                        0 => {}
                        _ => reader.note_about(
                            "ambiguous_host",
                            format!("{variable} names more than one service of this context ({host})."),
                            file,
                            &source,
                        ),
                    }
                }
            }
        }
    }
}

impl Reader<'_, '_> {
    fn note_about(&mut self, code: &str, message: String, file: usize, subject: &str) {
        let path = self.files[file].clone();
        self.b
            .note_about(ADAPTER, code, message, Some(&path), subject);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_pair_and_classify() {
        for name in [
            "compose.yml",
            "docker-compose.yaml",
            "compose.deploy.yml",
            "docker-compose.prod.yaml",
            "compose.override.yml",
        ] {
            assert!(is_compose_name(name), "{name}");
        }
        for name in [
            "compose.yml.j2",
            "my-compose.yml",
            "compose.json",
            "docker-compose-dev.yml",
            "compose.yaml.bak",
        ] {
            assert!(!is_compose_name(name), "{name}");
        }
    }

    #[test]
    fn addresses_stay_symbolic() {
        let host = |h: &str, p: Option<&str>| Address::Host(h.into(), p.map(str::to_owned));
        assert_eq!(
            address(
                "DATABASE_URL",
                "postgresql://postgres:${POSTGRES_PASSWORD:?Variable not set}@db:5432/app"
            ),
            host("db", Some("postgresql"))
        );
        assert_eq!(address("SMTP_HOST", "mailpit"), host("mailpit", None));
        assert_eq!(address("SMTP_HOST", "${SMTP_HOST}"), Address::Symbolic);
        assert_eq!(
            address("FRONTEND_HOST", "https://${DOMAIN:?Variable not set}"),
            Address::Symbolic
        );
        assert_eq!(
            address("RELAY_URL", "smtp://mailer-prod:25"),
            host("mailer-prod", Some("smtp"))
        );
        assert_eq!(address("REDIS", "cache:6379"), host("cache", None));
        assert_eq!(
            address("DB_HOST", "${DB_HOST:-db}"),
            Address::Symbolic,
            "a default is never substituted"
        );
        // Not addresses: ordinary values, even when they equal a service name.
        assert_eq!(address("POSTGRES_DB", "app"), Address::Other);
        assert_eq!(address("FASTAPI_ENV", "development"), Address::Other);
        assert_eq!(address("TZ", "Europe/London"), Address::Other);
        assert_eq!(address("SQLITE_URL", "sqlite:///data.db"), Address::Other);
        assert_eq!(address("PRICE", "$$5"), Address::Other);
        assert_eq!(
            address("KAFKA_BROKERS", "kafka1:9092,kafka2:9092"),
            Address::Other
        );
        assert_eq!(
            address("UPSTREAM_URLS", "http://a:1 http://b:2"),
            Address::Other
        );
    }

    #[test]
    fn line_spans() {
        let source = b"a: 1\r\n  b: 2\n\nc";
        assert_eq!(line_span(source, 0), Some((0, 4)));
        assert_eq!(line_span(source, 8), Some((6, 12)));
        assert_eq!(line_span(source, 13), None);
        assert_eq!(line_span(source, 14), Some((14, 15)));
    }
}
