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
//! SM10.2 adds each build's Dockerfile stages (`declare_image`) and Traefik
//! routes from Docker labels (`declare_routes`).
//!
//! Interpolation stays symbolic: `${VAR:-default}` is never substituted, and
//! `env_file` and tracked `.env` files are never read. Values are never copied
//! into the publication; labels carry variable names.
//!
//! Merge subset for the override file:
//! - `image`, `container_name`, `network_mode`, `profiles` and `command` replace;
//! - `ports` append, without repeating an identical entry;
//! - `environment` and `labels` merge by name, and the override's value wins;
//! - `depends_on` and `networks` merge by name, `build` by key, `volumes` by target;
//! - `!reset` removes a field and `!override` replaces it;
//! - `extends` and top-level `include` are not followed, and are noted.

use super::catalog;
use super::dockerfile::{self, Dockerfile, Stage};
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
const MAX_LABELS: usize = 512;
const MAX_COMMAND: usize = 256;
const MAX_VOLUMES: usize = 128;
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
    build: Option<Build>,
    /// Label → (value, declaration).
    labels: BTreeMap<String, (String, Site)>,
    /// `command` words; the last file that declares it wins.
    command: Vec<(String, Site)>,
    /// Mounts as (source, target, declaration).
    volumes: Vec<(String, String, Site)>,
    /// `env_file` paths as written.
    env_files: Vec<String>,
    /// `entrypoint` words; the last file that declares it wins.
    entrypoint: Vec<String>,
}

/// A service's `build` (SM10.2): context and Dockerfile relative to the project
/// directory, and the stage it builds.
#[derive(Clone, Debug, Default)]
struct Build {
    context: Option<String>,
    dockerfile: Option<String>,
    target: Option<String>,
    sites: Vec<Site>,
    inline: bool,
    /// Names `build.args` sets (values are never kept), or unknown.
    args: BTreeSet<String>,
    args_unknown: bool,
}

/// One Compose context: its inputs and the merged services.
struct Project {
    local: String,
    /// The directory of its Compose files; relative build paths start here.
    dir: Vec<u8>,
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

/// Positions of `\n` in a file, so each line span is a binary search.
fn newline_index(source: &[u8]) -> Vec<usize> {
    source
        .iter()
        .enumerate()
        .filter(|(_, b)| **b == b'\n')
        .map(|(i, _)| i)
        .collect()
}

/// The line holding byte `at`, without its line break.
fn line_span_in(source: &[u8], newlines: &[usize], at: usize) -> Option<(usize, usize)> {
    let at = at.min(source.len());
    let index = newlines.partition_point(|p| *p < at);
    let start = if index == 0 {
        0
    } else {
        newlines[index - 1] + 1
    };
    let mut end = newlines.get(index).copied().unwrap_or(source.len());
    if end > start && source[end - 1] == b'\r' {
        end -= 1;
    }
    (start < end).then_some((start, end))
}

#[cfg(test)]
fn line_span(source: &[u8], at: usize) -> Option<(usize, usize)> {
    line_span_in(source, &newline_index(source), at)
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

/// An image analysis key: (Dockerfile, target, build context).
type ImageKey = (Vec<u8>, Option<String>, Vec<u8>);
/// A cite that owns its path.
type OwnedCite = (Vec<u8>, Option<(usize, usize)>);
/// A router's rule and the Traefik service it names.
type RouterLabels<'s> = (Option<&'s (String, Site)>, Option<&'s str>);

struct Reader<'b, 'a> {
    b: &'b mut Builder<'a>,
    files: Vec<Vec<u8>>,
    /// Dockerfiles read so far (None when unreadable), so each is read once.
    dockerfiles: BTreeMap<Vec<u8>, Option<std::rc::Rc<Dockerfile>>>,
    /// Image analyses by (Dockerfile, target, context), shared across services.
    images: BTreeMap<ImageKey, Option<std::rc::Rc<Image>>>,
    /// Newline positions per cited file.
    newlines: std::cell::RefCell<std::collections::HashMap<Vec<u8>, std::rc::Rc<Vec<usize>>>>,
    /// Every directory of the inventory, built on first use.
    directories: std::cell::OnceCell<BTreeSet<Vec<u8>>>,
    /// `.dockerignore` matching work spent (see [`MAPPING_WORK`]).
    mapping_work: std::cell::Cell<u64>,
    /// Unresolved routers already noted, by (service, router), across contexts.
    noted_routers: BTreeSet<(String, String)>,
    /// Budget notes already given, by kind.
    budget_noted: BTreeSet<&'static str>,
    /// Opaque stages already noted, by (Dockerfile, stage), across services.
    noted_stages: BTreeSet<(Vec<u8>, usize)>,
}

impl<'b, 'a> Reader<'b, 'a> {
    fn cite(&self, site: Site) -> Cite<'_> {
        let path = self.files[site.file].as_slice();
        (path, self.span(path, site.at))
    }

    /// The line span of byte `at` in a kept file, through a cached newline index.
    fn span(&self, path: &[u8], at: usize) -> Option<(usize, usize)> {
        let source = self.b.inventory.kept.get(path)?;
        let newlines = self
            .newlines
            .borrow_mut()
            .entry(path.to_vec())
            .or_insert_with(|| std::rc::Rc::new(newline_index(source)))
            .clone();
        line_span_in(source, &newlines, at)
    }

    /// Whether `path` is a directory of the inventory.
    fn is_directory(&self, path: &[u8]) -> bool {
        path.is_empty()
            || self
                .directories
                .get_or_init(|| {
                    let mut all = BTreeSet::new();
                    for entry in &self.b.inventory.entries {
                        let mut end = entry.path.len();
                        while let Some(i) = entry.path[..end].iter().rposition(|b| *b == b'/') {
                            if !all.insert(entry.path[..i].to_vec()) {
                                break;
                            }
                            end = i;
                        }
                    }
                    all
                })
                .contains(path)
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
                "build" => {
                    if reset {
                        service.build = None;
                        continue;
                    }
                    let build = if replace {
                        service.build.insert(Build::default())
                    } else {
                        service.build.get_or_insert_with(Build::default)
                    };
                    build.sites.push(site);
                    if let Some(context) = scalar(value) {
                        build.context = Some(context.to_owned());
                    } else if value.map().is_some() {
                        if let Some(context) = value.get("context").and_then(scalar) {
                            build.context = Some(context.to_owned());
                        }
                        if let Some((key, dockerfile)) = value.entry("dockerfile") {
                            if let Some(dockerfile) = scalar(dockerfile) {
                                build.dockerfile = Some(dockerfile.to_owned());
                                build.sites.push(Site { file, at: key.at });
                            }
                        }
                        if let Some(target) = value.get("target").and_then(scalar) {
                            build.target = Some(target.to_owned());
                        }
                        build.inline |= value.get("dockerfile_inline").is_some();
                        if let Some(args) = value.get("args") {
                            match (args.map(), args.seq()) {
                                (Some(map), _) => build
                                    .args
                                    .extend(map.iter().filter_map(|(k, _)| k.str().map(str::to_owned))),
                                (_, Some(items)) => build.args.extend(items.iter().filter_map(|item| {
                                    scalar(item).map(|w| w.split('=').next().unwrap_or(w).to_owned())
                                })),
                                _ => build.args_unknown = true,
                            }
                        }
                    }
                }
                "labels" => {
                    if reset || replace {
                        service.labels.clear();
                    }
                    let entries: Vec<(String, String, usize)> = match (value.map(), value.seq()) {
                        (Some(map), _) => map
                            .iter()
                            .filter_map(|(k, v)| Some((k.str()?.to_owned(), scalar(v).unwrap_or("").to_owned(), k.at)))
                            .collect(),
                        (_, Some(items)) => items
                            .iter()
                            .filter_map(|item| {
                                let (k, v) = scalar(item)?.split_once('=')?;
                                Some((k.to_owned(), v.to_owned(), item.at))
                            })
                            .collect(),
                        _ => Vec::new(),
                    };
                    for (label, text, at) in entries {
                        if service.labels.len() < MAX_LABELS || service.labels.contains_key(&label) {
                            service.labels.insert(label, (text, Site { file, at }));
                        }
                    }
                }
                "env_file" => {
                    if reset || replace {
                        service.env_files.clear();
                    }
                    let items: Vec<&Node> = match value.seq() {
                        Some(items) => items.iter().collect(),
                        None => vec![value],
                    };
                    for item in items.into_iter().take(64) {
                        let path = scalar(item).or_else(|| item.get("path").and_then(scalar));
                        match path {
                            Some(path) => service.env_files.push(path.to_owned()),
                            None => service.env_files.push(String::from("$unknown")),
                        }
                    }
                }
                "entrypoint" => {
                    service.entrypoint.clear();
                    if let Some(items) = value.seq() {
                        service.entrypoint = items.iter().take(MAX_COMMAND).filter_map(scalar).map(str::to_owned).collect();
                    } else if let Some(line) = scalar(value) {
                        service.entrypoint = line.split_whitespace().take(MAX_COMMAND).map(str::to_owned).collect();
                    }
                }
                "command" => {
                    service.command.clear();
                    if let Some(items) = value.seq() {
                        for item in items.iter().take(MAX_COMMAND) {
                            if let Some(word) = scalar(item) {
                                service.command.push((word.to_owned(), Site { file, at: item.at }));
                            }
                        }
                    } else if let Some(line) = scalar(value) {
                        for word in line.split_whitespace().take(MAX_COMMAND) {
                            service.command.push((word.to_owned(), Site { file, at: value.at }));
                        }
                    }
                }
                "volumes" => {
                    if reset || replace {
                        service.volumes.clear();
                    }
                    for item in value.seq().unwrap_or_default() {
                        let mount = match scalar(item) {
                            Some(text) => {
                                let mut parts = text.split(':');
                                let first = parts.next().unwrap_or("").to_owned();
                                match parts.next() {
                                    Some(target) => (first, target.to_owned()),
                                    None => (String::new(), first),
                                }
                            }
                            None => (
                                item.get("source").and_then(scalar).unwrap_or("").to_owned(),
                                item.get("target").and_then(scalar).unwrap_or("").to_owned(),
                            ),
                        };
                        // A later declaration of the same target replaces the earlier one.
                        service.volumes.retain(|(_, target, _)| *target != mount.1);
                        if service.volumes.len() < MAX_VOLUMES {
                            service.volumes.push((mount.0, mount.1, Site { file, at: item.at }));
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
        dockerfiles: BTreeMap::new(),
        images: BTreeMap::new(),
        newlines: Default::default(),
        directories: std::cell::OnceCell::new(),
        mapping_work: std::cell::Cell::new(0),
        noted_routers: BTreeSet::new(),
        budget_noted: BTreeSet::new(),
        noted_stages: BTreeSet::new(),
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
                dir: dir.clone(),
                name: names.join(" + "),
                inputs: indices,
                is_default,
                services: services.into_values().collect(),
            });
        }
    }
    emit(&mut reader, &projects);
    // SM25: every Dockerfile a service builds, read or not; the rest are standalone.
    let built: BTreeSet<Vec<u8>> = reader.dockerfiles.keys().cloned().collect();
    b.out.built_dockerfiles = built;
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
    dir: &'p [u8],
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
                dir: &project.dir,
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
        for service in &scene.services {
            declare_image(reader, scene, service);
        }
    }
    for scene in &scenes {
        resolve_endpoints(reader, scene);
    }
    for scene in &scenes {
        declare_routes(reader, scene);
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

/// `relative` joined onto the repository directory `base`, with `.` and `..`
/// resolved; None when it leaves the repository or interpolates.
pub(super) fn repo_path(base: &[u8], relative: &str) -> Option<Vec<u8>> {
    if relative.contains('$') || relative.starts_with('/') || relative.contains("://") {
        return None;
    }
    let mut parts: Vec<&[u8]> = base
        .split(|b| *b == b'/')
        .filter(|p| !p.is_empty())
        .collect();
    for part in relative.as_bytes().split(|b| *b == b'/') {
        match part {
            b"" | b"." => {}
            b".." => {
                parts.pop()?;
            }
            p => parts.push(p),
        }
    }
    Some(parts.join(&b'/'))
}

impl Reader<'_, '_> {
    /// A Dockerfile of the inventory, read once; failures are noted once.
    fn dockerfile(
        &mut self,
        path: &[u8],
        file: usize,
        service: &str,
    ) -> Option<std::rc::Rc<Dockerfile>> {
        if let Some(known) = self.dockerfiles.get(path) {
            return known.clone();
        }
        let name = display(path);
        let parsed = match self.b.inventory.kept.get(path) {
            None if self.b.has_file(path) => {
                self.note(
                    "excluded_input",
                    format!("{name} (built by service {service}) is not read: it is outside the analysis budget or too large."),
                    file,
                );
                None
            }
            None => {
                self.note(
                    "unresolved_reference",
                    format!("Service {service} builds {name}, which is not in the repository."),
                    file,
                );
                None
            }
            Some(source) => match dockerfile::parse(source) {
                Ok(parsed) => Some(std::rc::Rc::new(parsed)),
                Err(failure) => {
                    self.note(
                        "unsupported_construct",
                        format!(
                            "{name} is not read: {} (line {}).",
                            failure.reason, failure.line
                        ),
                        file,
                    );
                    None
                }
            },
        };
        self.dockerfiles.insert(path.to_vec(), parsed.clone());
        parsed
    }

    /// A cite of byte `at` in a repository file (a Dockerfile).
    fn cite_in(&self, path: &[u8], at: usize) -> (Vec<u8>, Option<(usize, usize)>) {
        (path.to_vec(), self.span(path, at))
    }
}

/// The `.dockerignore` rules of a build: `<Dockerfile>.dockerignore` first, then
/// the context's `.dockerignore`.
fn ignore_rules(reader: &Reader, context: &[u8], dockerfile_path: &[u8]) -> Vec<String> {
    let specific = [dockerfile_path, b".dockerignore"].concat();
    let general = super::packages::join(context, b".dockerignore");
    [specific, general]
        .iter()
        .find_map(|path| reader.b.inventory.kept.get(path))
        .map(|source| dockerfile::ignore_rules(source))
        .unwrap_or_default()
}

/// The source path an image path holds through the stage's own `COPY`s from the
/// build context (the latest copy wins), or None. A path excluded by
/// A built stage's `COPY` from the build context: its source inside the context
/// and its image destination. `ADD` (URLs, archives) is never mapped.
#[derive(Clone)]
struct ContextCopy {
    origin: Vec<u8>,
    destination: String,
    into_directory: bool,
    directory: bool,
    at: usize,
}

/// What a later adapter (SM11) needs about one service's analyzed image.
#[derive(Clone, Debug)]
pub struct ServiceImage {
    pub context_id: String,
    pub service_id: String,
    pub service: String,
    /// Declared environment variables: name → (the winning declaration, the one
    /// it replaced). Values are never kept.
    pub environment: BTreeMap<String, (OwnedCite, Option<OwnedCite>)>,
    /// The built stage's copies from the build context, latest first:
    /// (source path, image destination, source is a directory, the COPY line).
    pub copies: Vec<(Vec<u8>, String, bool, OwnedCite)>,
    /// Image paths filled from stages: (destination, stage entity, the COPY line).
    pub packaged: Vec<(String, String, OwnedCite)>,
    /// The build context and its `.dockerignore` rules.
    pub context: Vec<u8>,
    pub ignore: Vec<String>,
    /// Variable names the image or the service's `env_file`s provide besides
    /// `environment` (Dockerfile `ENV` of the built stage and its bases;
    /// tracked env files, names only).
    pub env_names: BTreeSet<String>,
    /// An `env_file` is not a tracked file, so what it provides is unknown.
    pub env_unknown: bool,
    /// The service's command or entrypoint runs a Python process.
    pub runs_python: bool,
    /// The stages of this build that have entities (SM14.3).
    pub stages: Vec<BuiltStage>,
}

/// A stage of a service's build that has an entity: the repository paths it
/// copies from the build context and its `ARG`s, for client adapters (SM14.3).
#[derive(Clone, Debug)]
pub struct BuiltStage {
    pub entity: String,
    /// Repository paths copied from the build context (no `--from`), with the
    /// offset of their `COPY`.
    pub sources: Vec<(Vec<u8>, usize)>,
    pub args: Vec<(super::dockerfile::Arg, OwnedCite)>,
    /// `RUN` offsets and texts (held to see which variables they mention).
    pub runs: Vec<(usize, String)>,
    /// `ENV` names of the stage and the stages it is based on.
    pub env: BTreeSet<String>,
    /// Names the service's `build.args` sets; or unknown.
    pub build_args: BTreeSet<String>,
    pub build_args_unknown: bool,
}

/// Commands that run Python code (by executable basename).
const PYTHON_RUNNERS: [&str; 8] = [
    "python",
    "python3",
    "fastapi",
    "uvicorn",
    "gunicorn",
    "hypercorn",
    "granian",
    "daphne",
];

fn runs_python(words: &[String]) -> bool {
    words.iter().flat_map(|w| w.split_whitespace()).any(|word| {
        let base = word.rsplit('/').next().unwrap_or(word);
        PYTHON_RUNNERS.contains(&base)
            || (base.starts_with("python3.") && base[8..].bytes().all(|b| b.is_ascii_digit()))
    })
}

/// Variable names an env file declares (`NAME=` or `export NAME=`); values are
/// never read.
pub fn env_file_names(source: &[u8]) -> BTreeSet<String> {
    String::from_utf8_lossy(source)
        .lines()
        .filter_map(|line| {
            let line = line.trim_start();
            let line = line.strip_prefix("export ").unwrap_or(line);
            let (name, _) = line.split_once('=')?;
            let name = name.trim();
            (!name.is_empty()
                && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
                && !name.as_bytes()[0].is_ascii_digit())
            .then(|| name.to_owned())
        })
        .take(4096)
        .collect()
}

impl ServiceImage {
    /// The image path a repository path holds, through the context copies (the
    /// latest copy wins); None when no copy brings it in or `.dockerignore`
    /// excludes it.
    pub fn image_path(
        &self,
        path: &[u8],
        charge: &mut dyn FnMut(u64) -> bool,
    ) -> Option<(String, &OwnedCite)> {
        for (origin, destination, directory, cite) in &self.copies {
            let rest = if path == origin.as_slice() {
                Some(&[][..])
            } else if *directory
                && (origin.is_empty() || path.starts_with(&[origin.as_slice(), b"/"].concat()))
            {
                Some(if origin.is_empty() {
                    path
                } else {
                    &path[origin.len() + 1..]
                })
            } else {
                None
            };
            let Some(rest) = rest else { continue };
            let relative = path
                .strip_prefix(self.context.as_slice())
                .map(|r| r.strip_prefix(b"/").unwrap_or(r))
                .unwrap_or(path);
            let ignored = dockerfile::ignored_within(&self.ignore, relative, charge);
            if ignored != Some(false) {
                return None;
            }
            let rest = std::str::from_utf8(rest).ok()?;
            let image = if rest.is_empty() {
                destination.clone()
            } else {
                dockerfile::absolute(destination, rest)
            };
            return Some((image, cite));
        }
        None
    }
}

/// Context copies considered per image (the latest first).
const MAX_CONTEXT_COPIES: usize = 256;
/// Image paths longer or deeper than this are not mapped to sources.
const MAX_IMAGE_PATH: usize = 4096;
const MAX_IMAGE_DEPTH: usize = 64;
/// Distinct image analyses per publication.
const MAX_IMAGES: usize = 64;
/// `.dockerignore` matching work per publication, in byte comparisons (an upper
/// bound; well under a second of matching).
const MAPPING_WORK: u64 = 2_000_000_000;
/// No file name is longer; a longer image path segment is never mapped.
const MAX_SEGMENT: usize = 255;

/// A source inside the build context. BuildKit keeps sources inside it, so `..`
/// stops at the context root.
fn context_path(context: &[u8], source: &str) -> Option<Vec<u8>> {
    if source.contains('$') || source.contains("://") || source.contains(['*', '?', '[']) {
        return None;
    }
    let mut parts: Vec<&str> = Vec::new();
    for part in source.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            p => parts.push(p),
        }
    }
    let relative = parts.join("/");
    Some(if relative.is_empty() {
        context.to_vec()
    } else {
        super::packages::join(context, relative.as_bytes())
    })
}

fn context_copies(reader: &Reader, stage: &Stage, context: &[u8]) -> Vec<ContextCopy> {
    stage
        .copies
        .iter()
        .rev()
        .filter(|copy| copy.from.is_none() && !copy.add)
        .filter_map(|copy| {
            let [source] = copy.sources.as_slice() else {
                return None;
            };
            let origin = context_path(context, source)?;
            Some(ContextCopy {
                directory: reader.is_directory(&origin),
                destination: copy.destination.clone()?,
                into_directory: copy.into_directory,
                origin,
                at: copy.at,
            })
        })
        .take(MAX_CONTEXT_COPIES)
        .collect()
}

/// The source path an image path holds through the built stage's context
/// copies (the latest wins), or None. A path `.dockerignore` excludes is not in
/// the image, so it maps to nothing; so does one past the matching budget.
fn source_path(
    reader: &Reader,
    copies: &[ContextCopy],
    context: &[u8],
    rules: &[String],
    image: &str,
) -> Option<Vec<u8>> {
    if image.len() > MAX_IMAGE_PATH
        || image.split('/').count() > MAX_IMAGE_DEPTH
        || image.split('/').any(|segment| segment.len() > MAX_SEGMENT)
    {
        return None;
    }
    for copy in copies {
        let destination = copy.destination.as_str();
        let candidate = if copy.directory {
            let rest = if image == destination {
                Some("")
            } else {
                image
                    .strip_prefix(destination)
                    .filter(|rest| rest.starts_with('/') || destination == "/")
            };
            rest.map(|rest| {
                let rest = rest.trim_start_matches('/');
                match (copy.origin.is_empty(), rest.is_empty()) {
                    (true, _) => rest.as_bytes().to_vec(),
                    (false, true) => copy.origin.clone(),
                    (false, false) => [copy.origin.as_slice(), b"/", rest.as_bytes()].concat(),
                }
            })
        } else {
            let base = String::from_utf8_lossy(file_name(&copy.origin)).into_owned();
            let target = if copy.into_directory {
                dockerfile::absolute(destination, &base)
            } else {
                destination.to_owned()
            };
            (image == target).then(|| copy.origin.clone())
        };
        if let Some(candidate) = candidate {
            let relative = candidate
                .strip_prefix(context)
                .map(|r| r.strip_prefix(b"/").unwrap_or(r))
                .unwrap_or(&candidate);
            let ignored = dockerfile::ignored_within(rules, relative, &mut |units| {
                let spent = reader.mapping_work.get().saturating_add(units);
                reader.mapping_work.set(spent);
                spent <= MAPPING_WORK
            })?;
            return (!ignored).then_some(candidate);
        }
    }
    None
}

/// What one build produces, shared by every service and context that builds it.
pub(super) struct Image {
    built: usize,
    /// Stages the built stage reaches through FROM and COPY --from, in order.
    reachable: Vec<usize>,
    /// `COPY --from` between reached stages: (stage, earlier stage, copy index,
    /// the source path the destination holds in the built stage).
    packages: Vec<(usize, usize, usize, Option<Vec<u8>>)>,
    /// The built stage's copies from the context, and the ignore rules.
    copies: Vec<ContextCopy>,
    rules: Vec<String>,
}

/// Packaging copies considered per image.
const MAX_PACKAGES: usize = 256;

fn analyze_image(
    reader: &Reader,
    parsed: &Dockerfile,
    built: usize,
    context: &[u8],
    path: &[u8],
) -> Image {
    let mut reachable = BTreeSet::new();
    let mut pending = vec![built];
    while let Some(index) = pending.pop() {
        if !reachable.insert(index) {
            continue;
        }
        let stage = &parsed.stages[index];
        let references = std::iter::once(stage.base.as_str())
            .chain(stage.copies.iter().filter_map(|c| c.from.as_deref()));
        for reference in references {
            if let Some(earlier) = parsed.stage_before(reference, index) {
                pending.push(earlier);
            }
        }
    }
    let rules = ignore_rules(reader, context, path);
    let copies = context_copies(reader, &parsed.stages[built], context);
    let mut packages = Vec::new();
    'stages: for &index in &reachable {
        let stage = &parsed.stages[index];
        for (copy_index, copy) in stage.copies.iter().enumerate() {
            let Some(earlier) = copy
                .from
                .as_deref()
                .and_then(|from| parsed.stage_before(from, index))
            else {
                continue;
            };
            if packages.len() >= MAX_PACKAGES {
                break 'stages;
            }
            let mapped = match (&copy.destination, index == built) {
                (Some(destination), true) => {
                    source_path(reader, &copies, context, &rules, destination)
                }
                _ => None,
            };
            packages.push((index, earlier, copy_index, mapped));
        }
    }
    Image {
        built,
        reachable: reachable.into_iter().collect(),
        packages,
        copies,
        rules,
    }
}

fn stage_name(stage: &Stage, index: usize) -> String {
    stage
        .name
        .clone()
        .unwrap_or_else(|| format!("stage {index}"))
}

/// SM10.2: the stages a service's build reaches become components under it;
/// `COPY --from` between them is `packages`, labelled with the image path. `RUN`
/// stays opaque, noted on its stage.
fn declare_image(reader: &mut Reader, scene: &Scene, service: &Service) {
    let Some(build) = &service.build else { return };
    let owner = service_id(scene, &service.name);
    if !reader.b.entity_ids.contains(&owner) {
        return;
    }
    let Some(&first) = build.sites.first() else {
        return;
    };
    let file = first.file;
    if build.inline {
        reader.note_about(
            "unsupported_construct",
            format!(
                "The inline Dockerfile of service {} is not read.",
                service.name
            ),
            file,
            &owner,
        );
        return;
    }
    let context_text = build.context.as_deref().unwrap_or(".");
    let dockerfile_text = build.dockerfile.as_deref().unwrap_or("Dockerfile");
    let paths = repo_path(scene.dir, context_text)
        .and_then(|context| repo_path(&context, dockerfile_text).map(|d| (context, d)));
    let Some((context, path)) = paths else {
        reader.note_about(
            "unresolved_reference",
            format!(
                "The build of service {} is not a repository path; its image is not analyzed.",
                service.name
            ),
            file,
            &owner,
        );
        return;
    };
    let Some(parsed) = reader.dockerfile(&path, file, &service.name) else {
        return;
    };
    let key = (path.clone(), build.target.clone(), context.clone());
    let image = match reader.images.get(&key) {
        Some(known) => known.clone(),
        None if reader.images.len() >= MAX_IMAGES => {
            if reader.budget_noted.insert("images") {
                reader.note(
                    "analysis_budget",
                    format!("More than {MAX_IMAGES} distinct builds; the rest are not analyzed."),
                    file,
                );
            }
            return;
        }
        None => {
            let image = parsed.built(build.target.as_deref()).map(|built| {
                std::rc::Rc::new(analyze_image(reader, &parsed, built, &context, &path))
            });
            reader.images.insert(key, image.clone());
            if reader.mapping_work.get() > MAPPING_WORK && reader.budget_noted.insert("mapping") {
                reader.note(
                    "analysis_budget",
                    "Some image paths are not mapped to sources: the .dockerignore matching budget is spent.".into(),
                    file,
                );
            }
            image
        }
    };
    let Some(image) = image else {
        reader.note_about(
            "unresolved_reference",
            format!(
                "Service {} builds a stage that {} does not declare.",
                service.name,
                display(&path)
            ),
            file,
            &owner,
        );
        return;
    };
    let service_cites: Vec<OwnedCite> = build
        .sites
        .iter()
        .map(|site| {
            let cite = reader.cite(*site);
            (cite.0.to_vec(), cite.1)
        })
        .collect();
    let path_name = display(&path);
    let mut entity_of: BTreeMap<usize, String> = BTreeMap::new();
    entity_of.insert(image.built, owner.clone());
    for &index in image.reachable.iter().filter(|i| **i != image.built) {
        let stage = &parsed.stages[index];
        let name = stage_name(stage, index);
        let id = record_id(
            ADAPTER,
            format!(
                "{}.s.{}.stage.{}",
                scene.local,
                b64(service.name.as_bytes()),
                b64(name.as_bytes())
            ),
        );
        let (from_path, from_span) = reader.cite_in(&path, stage.at);
        let accepted = reader.b.entity(
            ADAPTER,
            id.clone(),
            EntityKind::Component,
            text(&name, 256, "stage"),
            Vec::new(),
            (&from_path, from_span),
            Some(scene.id.clone()),
            None,
        );
        if !accepted {
            continue;
        }
        for (path, span) in &service_cites {
            reader.b.add_proof(
                &id,
                (path, *span),
                Some(format!("built by service {}", service.name)),
            );
        }
        let reference = (parsed.stage_before(&stage.base, index).is_none())
            .then(|| text(&stage.base, 256, ""))
            .filter(|r| !r.is_empty());
        let detail = text(
            &format!("Dockerfile stage in {path_name}"),
            256,
            "Dockerfile stage",
        );
        reader.b.update(&id, |entity| {
            entity.detail = Some(detail);
            entity.reference = reference;
        });
        reader.b.occurrence_under(&id, &scene.id, Some(&owner));
        reader.b.relation(
            ADAPTER,
            Family::Contains,
            &owner,
            &id,
            Some((&from_path, from_span)),
            Vec::new(),
        );
        entity_of.insert(index, id);
    }
    for &index in &image.reachable {
        let stage = &parsed.stages[index];
        let Some(source) = entity_of.get(&index) else {
            continue;
        };
        if !stage.runs.is_empty() && reader.noted_stages.insert((path.clone(), index)) {
            let which = match &stage.name {
                Some(name) => format!("stage {name}"),
                None => format!("unnamed stage {index}"),
            };
            let source = source.clone();
            reader.note_about(
                "scripted_build_unresolved",
                format!("RUN in {which} of {path_name} is opaque; what it writes is not inferred."),
                file,
                &source,
            );
        }
    }
    for (index, earlier, copy_index, mapped) in &image.packages {
        let (Some(source), Some(target)) = (
            entity_of.get(index).cloned(),
            entity_of.get(earlier).cloned(),
        ) else {
            continue;
        };
        let copy = &parsed.stages[*index].copies[*copy_index];
        let label = copy
            .destination
            .as_ref()
            .map(|d| text(d, 256, ""))
            .filter(|d| !d.is_empty());
        let from_name = stage_name(&parsed.stages[*earlier], *earlier);
        let claim = match (&copy.destination, mapped) {
            (Some(d), Some(m)) => format!(
                "copies stage {from_name} to {d}, which is {} in the source tree",
                display(m)
            ),
            (Some(d), None) => format!("copies stage {from_name} to {d}"),
            (None, _) => format!("copies stage {from_name} to a path not known statically (an interpolated or relative destination under an unknown working directory)"),
        };
        let (copy_path, copy_span) = reader.cite_in(&path, copy.at);
        let (stage_path, stage_span) = reader.cite_in(&path, parsed.stages[*earlier].at);
        let mut proof: Vec<(Cite, Option<String>)> = vec![
            ((&copy_path, copy_span), Some(claim)),
            ((&stage_path, stage_span), None),
        ];
        for (path, span) in &service_cites {
            proof.push((
                (path, *span),
                Some(format!("built by service {}", service.name)),
            ));
        }
        reader.b.relation_with(
            ADAPTER,
            Family::Packages,
            &source,
            &target,
            proof,
            Placement {
                context: Some(scene.id.clone()),
                label,
                protocol: None,
            },
            Vec::new(),
        );
    }
    // Facts for later adapters: where this image's sources land, which paths
    // stages fill, and the service's declared environment.
    let cite = |reader: &Reader, path: &[u8], at: usize| reader.cite_in(path, at);
    let packaged = image
        .packages
        .iter()
        .filter(|(index, _, _, _)| *index == image.built)
        .filter_map(|(index, earlier, copy_index, _)| {
            let copy = &parsed.stages[*index].copies[*copy_index];
            Some((
                copy.destination.clone()?,
                entity_of.get(earlier)?.clone(),
                cite(reader, &path, copy.at),
            ))
        })
        .collect();
    let copies = image
        .copies
        .iter()
        .map(|c| {
            (
                c.origin.clone(),
                c.destination.clone(),
                c.directory,
                cite(reader, &path, c.at),
            )
        })
        .collect();
    let environment = service
        .environment
        .iter()
        .map(|(name, entry)| {
            let winning = reader.cite(entry.site);
            let winning = (winning.0.to_vec(), winning.1);
            let replaced = entry.replaced.map(|site| {
                let c = reader.cite(site);
                (c.0.to_vec(), c.1)
            });
            (name.clone(), (winning, replaced))
        })
        .collect();
    // The built stage and the stages it is based on: their ENV, CMD and ENTRYPOINT.
    let mut chain = vec![image.built];
    while let Some(base) = parsed.stage_before(
        &parsed.stages[*chain.last().expect("non-empty")].base,
        *chain.last().expect("non-empty"),
    ) {
        if chain.len() >= 64 {
            break;
        }
        chain.push(base);
    }
    let mut env_names: BTreeSet<String> = chain
        .iter()
        .flat_map(|i| parsed.stages[*i].env.iter().cloned())
        .collect();
    let command = if service.command.is_empty() {
        chain
            .iter()
            .find_map(|i| parsed.stages[*i].command.clone())
            .unwrap_or_default()
    } else {
        service.command.iter().map(|(w, _)| w.clone()).collect()
    };
    let entrypoint = if service.entrypoint.is_empty() {
        chain
            .iter()
            .find_map(|i| parsed.stages[*i].entrypoint.clone())
            .unwrap_or_default()
    } else {
        service.entrypoint.clone()
    };
    let mut env_unknown = false;
    for env_file in &service.env_files {
        let source =
            repo_path(scene.dir, env_file).and_then(|path| reader.b.inventory.kept.get(&path));
        match source {
            Some(source) => env_names.extend(env_file_names(source)),
            None => env_unknown = true,
        }
    }
    let stages = entity_of
        .iter()
        .map(|(index, entity)| {
            let stage = &parsed.stages[*index];
            let sources = stage
                .copies
                .iter()
                .filter(|c| c.from.is_none())
                .flat_map(|c| c.sources.iter().map(move |s| (s, c.at)))
                .filter_map(|(source, at)| Some((repo_path(&context, source)?, at)))
                .collect();
            let mut env: BTreeSet<String> = BTreeSet::new();
            let mut current = Some(*index);
            let mut hops = 0;
            while let Some(i) = current {
                env.extend(parsed.stages[i].env.iter().cloned());
                hops += 1;
                current = if hops < 64 {
                    parsed.stage_before(&parsed.stages[i].base, i)
                } else {
                    None
                };
            }
            let runs = stage
                .runs
                .iter()
                .copied()
                .zip(stage.run_texts.iter().cloned())
                .collect();
            let args = stage
                .args
                .iter()
                .map(|a| (a.clone(), cite(reader, &path, a.at)))
                .collect();
            BuiltStage {
                entity: entity.clone(),
                sources,
                args,
                runs,
                env,
                build_args: build.args.clone(),
                build_args_unknown: build.args_unknown,
            }
        })
        .collect();
    reader.b.out.images.push(ServiceImage {
        context_id: scene.id.clone(),
        service_id: owner.clone(),
        service: service.name.clone(),
        environment,
        copies,
        packaged,
        context: context.clone(),
        ignore: image.rules.clone(),
        env_names,
        env_unknown,
        runs_python: runs_python(&[entrypoint, command].concat()),
        stages,
    });
}

/// Proxies with the Docker provider considered per context.
const MAX_PROXIES: usize = 16;

/// One router of a container: its rule and, when it resolves to one Traefik
/// service the container defines, that service's port declaration.
struct Router<'s> {
    name: &'s str,
    rule: &'s (String, Site),
    resolved: Result<Option<Site>, ()>,
}

/// A container's `traefik.http` routers.
fn routers(service: &Service) -> Vec<Router<'_>> {
    let mut found: BTreeMap<&str, RouterLabels> = BTreeMap::new();
    let mut defined: BTreeMap<&str, Option<Site>> = BTreeMap::new();
    for (label, value) in &service.labels {
        if let Some(rest) = label.strip_prefix("traefik.http.routers.") {
            if let Some((router, attribute)) = rest.split_once('.') {
                let entry = found.entry(router).or_default();
                match attribute {
                    "rule" => entry.0 = Some(value),
                    "service" => entry.1 = Some(value.0.as_str()),
                    _ => {}
                }
            }
        } else if let Some(rest) = label.strip_prefix("traefik.http.services.") {
            if let Some((name, attribute)) = rest.split_once('.') {
                let port = defined.entry(name).or_default();
                if attribute == "loadbalancer.server.port" {
                    *port = Some(value.1);
                }
            }
        }
    }
    found
        .into_iter()
        .filter_map(|(name, (rule, named))| {
            let rule = rule?;
            let resolved = match named {
                Some(service) => defined.get(service).copied().ok_or(()),
                None if defined.len() <= 1 => Ok(defined.values().next().copied().flatten()),
                None => Err(()),
            };
            Some(Router {
                name,
                rule,
                resolved,
            })
        })
        .collect()
}

/// SM10.2: Traefik routes from Docker labels. A proxy routes only when its own
/// command enables the Docker provider and it mounts the Docker socket. With
/// `exposedbydefault=false` a service needs `traefik.enable=true`. A router binds
/// to its container's one Traefik service (the documented default); a router
/// naming a service the container does not define, or a container with several
/// services and a router that names none, stays unresolved.
fn declare_routes(reader: &mut Reader, scene: &Scene) {
    let proxies: Vec<(&Service, Site)> = scene
        .services
        .iter()
        .filter_map(|proxy| {
            let (_, site) = proxy.command.iter().find(|(word, _)| {
                matches!(
                    word.to_ascii_lowercase().as_str(),
                    "--providers.docker" | "--providers.docker=true"
                )
            })?;
            Some((*proxy, *site))
        })
        .collect();
    if proxies.is_empty() {
        return;
    }
    if proxies.len() > MAX_PROXIES {
        reader.note(
            "analysis_budget",
            format!("More than {MAX_PROXIES} services enable Traefik's Docker provider; the rest are not analyzed."),
            proxies[MAX_PROXIES].1.file,
        );
    }
    // Each container's routers, once per context.
    let tables: Vec<Vec<Router>> = scene.services.iter().map(|s| routers(s)).collect();
    for (proxy, flag_site) in proxies.into_iter().take(MAX_PROXIES) {
        let proxy_id = service_id(scene, &proxy.name);
        if !reader.b.entity_ids.contains(&proxy_id) {
            continue;
        }
        // Constraints filter which containers this proxy serves; they are not
        // evaluated, so no route is claimed for it.
        if proxy.command.iter().any(|(word, _)| {
            word.to_ascii_lowercase()
                .starts_with("--providers.docker.constraints")
        }) {
            reader.note_about(
                "unresolved_destination",
                format!("{} filters Docker containers with constraints, which are not evaluated; no routes are claimed.", proxy.name),
                flag_site.file,
                &proxy_id,
            );
            continue;
        }
        let exposed_by_default = !proxy.command.iter().any(|(word, _)| {
            word.eq_ignore_ascii_case("--providers.docker.exposedbydefault=false")
        });
        let socket = proxy.volumes.iter().find(|(source, _, _)| {
            matches!(
                source.as_str(),
                "/var/run/docker.sock" | "/run/docker.sock" | "//var/run/docker.sock"
            )
        });
        let Some((_, _, socket_site)) = socket else {
            reader.note_about(
                "unresolved_destination",
                format!("{} enables the Docker provider but mounts no Docker socket in this context; no routes are claimed.", proxy.name),
                flag_site.file,
                &proxy_id,
            );
            continue;
        };
        for (target, table) in scene.services.iter().zip(&tables) {
            if target.name == proxy.name || table.is_empty() {
                continue;
            }
            let target_id = service_id(scene, &target.name);
            let enable = target.labels.get("traefik.enable");
            let enabled = match enable {
                Some((value, _)) => value.eq_ignore_ascii_case("true"),
                None => exposed_by_default,
            };
            if !enabled || !reader.b.entity_ids.contains(&target_id) {
                continue;
            }
            for router in table {
                let Ok(port) = router.resolved else {
                    if reader
                        .noted_routers
                        .insert((target.name.clone(), router.name.to_owned()))
                    {
                        reader.note_about(
                            "unresolved_destination",
                            format!("Router {} of {} does not name one Traefik service this container defines; its route is not resolved.", router.name, target.name),
                            router.rule.1.file,
                            &target_id,
                        );
                    }
                    continue;
                };
                let mut sites: Vec<(Site, String)> =
                    vec![(router.rule.1, format!("router {}", router.name))];
                if let Some((_, site)) = enable {
                    sites.push((*site, "traefik.enable".into()));
                }
                if let Some(site) = port {
                    sites.push((site, "service port".into()));
                }
                sites.push((flag_site, "Docker provider".into()));
                sites.push((*socket_site, "Docker socket".into()));
                let cites: Vec<(OwnedCite, String)> = sites
                    .into_iter()
                    .map(|(site, claim)| {
                        let cite = reader.cite(site);
                        ((cite.0.to_vec(), cite.1), claim)
                    })
                    .collect();
                let proof = cites
                    .iter()
                    .map(|((path, span), claim)| ((path.as_slice(), *span), Some(claim.clone())))
                    .collect();
                reader.b.relation_with(
                    ADAPTER,
                    Family::Routes,
                    &proxy_id,
                    &target_id,
                    proof,
                    Placement {
                        context: Some(scene.id.clone()),
                        label: Some(text(&router.rule.0, 256, "rule")),
                        protocol: Some("http".into()),
                    },
                    Vec::new(),
                );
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
