//! SM16.1: Skaffold, the literal Kustomize subset and Kubernetes objects
//! (adapter `kubernetes`, full tier, deployment declarations).
//!
//! - **Contexts:** a `skaffold` context per Skaffold file. Under it, a
//!   `kustomize` context per Kustomization its configs deploy, and a
//!   `kubernetes` context per raw manifest file. A root Kustomization (one no
//!   other Kustomization or Skaffold config includes) is its own context. The
//!   first config's first manifest context is the default.
//! - **The Kustomize subset:** only `apiVersion`, `kind`, `metadata` and
//!   `resources` (local YAML files, or directories holding a base read the same
//!   way), with `components` absent or empty. Anything else can change the
//!   objects, so the context is withheld with a note.
//! - **Objects:** workloads (Deployment, StatefulSet, DaemonSet, ReplicaSet,
//!   Job, CronJob, Pod) are entities homed in their context, named by
//!   `metadata.name`, with the catalog's kind and technology for their image.
//!   A LoadBalancer or NodePort Service is an `ingress` `<service>:<port>`
//!   under the one workload its selector matches. Other Services are how
//!   names reach pods: they appear in endpoint proof.
//! - **Configured endpoints:** a container env value `name:port` (or a URL)
//!   whose host names a Service in the same context and namespace, whose
//!   selector matches exactly one workload, and whose ports include the port.
//!   A name no Service declares gets an `unresolved_destination` note.
use super::catalog;
use super::inventory::Inventory;
use super::model::*;
use super::packages::{
    b64, join, normalize, parent_dir, record_id, text, Budget, Builder, Cite, Declarations,
    Placement,
};
use super::text::encode_path;
use super::yaml::{self, Node};
use std::collections::{BTreeMap, BTreeSet};

pub const ADAPTER: &str = "kubernetes";
pub const VERSION: u64 = 1;
/// Bounds: kustomization nesting, manifest files and objects per context,
/// containers per pod, env entries per container.
const MAX_DEPTH: usize = 16;
const MAX_FILES: usize = 512;
const MAX_OBJECTS: usize = 4_096;
const MAX_CONTAINERS: usize = 64;
const MAX_ENV: usize = 512;
/// Kustomization files read in the reference pre-pass.
const MAX_KUSTOMIZATIONS: usize = 1_024;

const KUSTOMIZATION_NAMES: [&[u8]; 3] = [
    b"kustomization.yaml",
    b"kustomization.yml",
    b"Kustomization",
];

/// A cited file and byte span.
type Located = (Vec<u8>, Option<(usize, usize)>);

/// A YAML node in a file: the file and the node's byte offset.
#[derive(Clone)]
struct Site {
    file: Vec<u8>,
    at: usize,
}

struct Container {
    image: Option<(String, Site)>,
    /// Literal env values: name, value, the name's and the value's sites.
    env: Vec<(String, String, Site, Site)>,
}

struct Workload {
    kind: String,
    name: String,
    namespace: String,
    name_site: Site,
    labels: BTreeMap<String, String>,
    labels_site: Option<Site>,
    containers: Vec<Container>,
    /// Init containers: their env counts for endpoints, their images do not.
    init: Vec<Container>,
}

struct Service {
    name: String,
    namespace: String,
    name_site: Site,
    kind: String,
    selector: BTreeMap<String, String>,
    selector_site: Option<Site>,
    ports: Vec<(u64, Site)>,
}

/// One deployable set of objects.
struct Scope {
    id: String,
    kind: ContextKind,
    name: String,
    inputs: Vec<Vec<u8>>,
    parent: Option<String>,
    default: bool,
    /// Manifest files, in order.
    files: Vec<Vec<u8>>,
    /// Skaffold artifacts that build this context's images: image → context dir.
    artifacts: BTreeMap<String, Vec<u8>>,
    cite: Site,
}

fn scalar(node: Option<&Node>) -> Option<&str> {
    node.and_then(Node::str)
}

fn string_map(node: Option<&Node>) -> Option<BTreeMap<String, String>> {
    let mut out = BTreeMap::new();
    for (k, v) in node?.map()? {
        out.insert(k.str()?.to_owned(), v.str()?.to_owned());
    }
    Some(out)
}

fn is_kustomization(path: &[u8]) -> bool {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    KUSTOMIZATION_NAMES.contains(&name)
}

/// The Kustomization file in `dir`, when exactly one exists.
fn kustomization_in(inventory: &Inventory, dir: &[u8]) -> Option<Vec<u8>> {
    let found: Vec<Vec<u8>> = KUSTOMIZATION_NAMES
        .iter()
        .map(|n| join(dir, n))
        .filter(|p| inventory.kept.contains_key(p))
        .collect();
    match found.as_slice() {
        [one] => Some(one.clone()),
        _ => None,
    }
}

/// A resource or path entry relative to `dir`, normalized, or `None` when it
/// is remote or escapes the repository.
fn local(dir: &[u8], entry: &str) -> Option<Vec<u8>> {
    if entry.contains("://") || entry.starts_with('/') || entry.contains('?') || entry.is_empty() {
        return None;
    }
    normalize(&join(dir, entry.as_bytes()))
}

/// What a supported Kustomization deploys: its own and its bases' files, and
/// its manifests. `Err` says why it is not read.
fn kustomize(
    inventory: &Inventory,
    file: &[u8],
    depth: usize,
    inputs: &mut Vec<Vec<u8>>,
    files: &mut Vec<Vec<u8>>,
) -> Result<(), String> {
    if depth > MAX_DEPTH || inputs.len() >= MAX_FILES {
        return Err("its bases nest too deep".into());
    }
    if inputs.iter().any(|i| i == file) {
        return Err("its bases form a cycle".into());
    }
    inputs.push(file.to_vec());
    let source = inventory
        .kept
        .get(file)
        .ok_or_else(|| "a kustomization file is not available".to_string())?;
    let document =
        yaml::parse(source).map_err(|f| format!("it is not valid YAML ({})", f.reason))?;
    let root = document.root.ok_or_else(|| "it is empty".to_string())?;
    let entries = root
        .map()
        .ok_or_else(|| "it is not a mapping".to_string())?;
    for (key, value) in entries {
        match key.str() {
            Some("apiVersion" | "metadata" | "resources") => {}
            Some("kind") if value.str() == Some("Kustomization") => {}
            Some("components") if value.is_null() || value.seq().is_some_and(|s| s.is_empty()) => {}
            Some(other) => {
                return Err(format!(
                    "it uses `{}`, which can change the objects",
                    text(other, 64, "a field")
                ))
            }
            None => return Err("it has a non-text key".into()),
        }
    }
    let dir = parent_dir(file);
    let Some(resources) = root.get("resources") else {
        return Ok(());
    };
    let list = resources
        .seq()
        .ok_or_else(|| "`resources` is not a list".to_string())?;
    for entry in list {
        let entry = entry
            .str()
            .ok_or_else(|| "a resource is not text".to_string())?;
        let path = local(&dir, entry)
            .ok_or_else(|| format!("resource `{}` is not a local path", text(entry, 128, "")))?;
        if inventory.kept.contains_key(&path)
            && (path.ends_with(b".yaml") || path.ends_with(b".yml"))
        {
            if files.len() >= MAX_FILES {
                return Err("it lists too many files".into());
            }
            files.push(path);
        } else if let Some(base) = kustomization_in(inventory, &path) {
            kustomize(inventory, &base, depth + 1, inputs, files)?;
        } else {
            return Err(format!(
                "resource `{}` is not a readable file or base",
                text(entry, 128, "")
            ));
        }
    }
    Ok(())
}

fn context_id(kind: &str, path: &[u8]) -> String {
    record_id(ADAPTER, format!("{kind}:{}", b64(path)))
}

/// Reads the pod template of a workload object.
fn pod<'n>(kind: &str, object: &'n Node) -> Option<&'n Node> {
    match kind {
        "Deployment" | "StatefulSet" | "DaemonSet" | "ReplicaSet" | "Job" => {
            object.get("spec")?.get("template")
        }
        "CronJob" => object
            .get("spec")?
            .get("jobTemplate")?
            .get("spec")?
            .get("template"),
        "Pod" => Some(object),
        _ => None,
    }
}

fn containers(file: &[u8], list: Option<&Node>) -> Vec<Container> {
    let mut out = Vec::new();
    for c in list
        .and_then(Node::seq)
        .unwrap_or(&[])
        .iter()
        .take(MAX_CONTAINERS)
    {
        let image = c.get("image").and_then(|n| {
            Some((
                n.str()?.to_owned(),
                Site {
                    file: file.to_vec(),
                    at: n.at,
                },
            ))
        });
        let mut env = Vec::new();
        for e in c
            .get("env")
            .and_then(Node::seq)
            .unwrap_or(&[])
            .iter()
            .take(MAX_ENV)
        {
            if let (Some(name), Some(value)) = (e.get("name"), e.get("value")) {
                if let (Some(n), Some(v)) = (name.str(), value.str()) {
                    env.push((
                        n.to_owned(),
                        v.to_owned(),
                        Site {
                            file: file.to_vec(),
                            at: name.at,
                        },
                        Site {
                            file: file.to_vec(),
                            at: value.at,
                        },
                    ));
                }
            }
        }
        out.push(Container { image, env });
    }
    out
}

/// A host and port from an address value: `name:port`, or a URL. Only a value
/// with a port or a scheme is an address; a bare word may be anything.
fn address(value: &str) -> Option<(String, Option<u64>)> {
    let (scheme, rest) = match value.split_once("://") {
        Some((s, r))
            if !s.is_empty()
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"+.-".contains(&b)) =>
        {
            (Some(s), r)
        }
        Some(_) => return None,
        None => (None, value),
    };
    let authority = rest.split(['/', '?', '#']).next()?;
    let (host, port) = match authority.rsplit_once(':') {
        Some((h, p)) => (h, Some(p.parse::<u64>().ok()?)),
        None => (authority, None),
    };
    let valid = !host.is_empty()
        && host.len() <= 253
        && host.split('.').all(|l| {
            !l.is_empty()
                && l.bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        });
    if !valid || (scheme.is_none() && port.is_none()) {
        return None;
    }
    let port = port.or(match scheme {
        Some("http") => Some(80),
        Some("https") => Some(443),
        _ => None,
    });
    Some((host.to_owned(), port))
}

/// The Service name and namespace an in-cluster host names: `name`,
/// `name.namespace`, `name.namespace.svc` or `name.namespace.svc.cluster.local`.
fn service_host(host: &str) -> Option<(&str, Option<&str>)> {
    let parts: Vec<&str> = host.split('.').collect();
    match parts.as_slice() {
        [name] => Some((name, None)),
        [name, ns] | [name, ns, "svc"] | [name, ns, "svc", "cluster", "local"] => {
            Some((name, Some(ns)))
        }
        _ => None,
    }
}

struct Reader<'a> {
    b: Builder<'a>,
}

impl Reader<'_> {
    /// The line holding `site`, from the node to the end of its line.
    fn cite(&self, site: &Site) -> Located {
        let Some(source) = self.b.inventory.kept.get(&site.file) else {
            return (site.file.clone(), None);
        };
        let at = site.at.min(source.len());
        let end = source[at..]
            .iter()
            .position(|b| *b == b'\n')
            .map_or(source.len(), |p| at + p);
        let end = if end > at && source[end - 1] == b'\r' {
            end - 1
        } else {
            end
        };
        (site.file.clone(), (end > at).then_some((at, end)))
    }
}

/// Deployment declarations from Skaffold, Kustomize and Kubernetes manifests.
pub fn declarations(inventory: &Inventory, budget: Budget) -> Declarations {
    let mut r = Reader {
        b: Builder::new(inventory, budget),
    };
    let mut scopes: Vec<Scope> = Vec::new();
    let mut consumed: BTreeSet<Vec<u8>> = BTreeSet::new();
    let mut first_default = true;
    // Skaffold files, in path order.
    let skaffold_files: Vec<Vec<u8>> = inventory
        .kept
        .keys()
        .filter(|p| {
            let name = p.rsplit(|b| *b == b'/').next().unwrap_or(p);
            name == b"skaffold.yaml" || name == b"skaffold.yml"
        })
        .cloned()
        .collect();
    for file in &skaffold_files {
        let source = &inventory.kept[file];
        let documents = match yaml::parse_all(source) {
            Ok(d) => d,
            Err(f) => {
                r.b.note(
                    ADAPTER,
                    "unsupported_construct",
                    format!("This Skaffold file is not read: {}.", f.reason),
                    Some(file),
                );
                continue;
            }
        };
        let dir = parent_dir(file);
        let configs: Vec<&Node> = documents
            .iter()
            .filter(|d| {
                scalar(d.get("kind")) == Some("Config")
                    && scalar(d.get("apiVersion")).is_some_and(|v| v.starts_with("skaffold/"))
            })
            .collect();
        let Some(first) = configs.first() else {
            continue;
        };
        let skaffold_id = context_id("skaffold", file);
        let name = scalar(first.get("metadata").and_then(|m| m.get("name"))).unwrap_or("skaffold");
        let kind_site = Site {
            file: file.clone(),
            at: first.get("kind").map_or(0, |n| n.at),
        };
        let cite = r.cite(&kind_site);
        let created = r.b.context(
            ADAPTER,
            Context {
                id: skaffold_id.clone(),
                kind: ContextKind::Skaffold,
                name: text(name, 256, "skaffold"),
                adapter: ADAPTER.into(),
                inputs: vec![encode_path(file)],
                is_default: false,
                profiles: Vec::new(),
                parent_id: None,
                instantiated_by: None,
            },
        );
        let _ = cite;
        if !created {
            continue;
        }
        // Every artifact of the file: image → context directory.
        let mut artifacts: BTreeMap<String, Vec<u8>> = BTreeMap::new();
        for config in &configs {
            for a in config
                .get("build")
                .and_then(|b| b.get("artifacts"))
                .and_then(Node::seq)
                .unwrap_or(&[])
            {
                if let Some(image) = scalar(a.get("image")) {
                    let context = scalar(a.get("context")).unwrap_or(".");
                    if let Some(path) =
                        local(&dir, context).or_else(|| (context == ".").then(|| dir.clone()))
                    {
                        artifacts.insert(image.to_owned(), path);
                    }
                }
            }
        }
        for config in &configs {
            let manifests = config.get("manifests");
            let deploy = config.get("deploy");
            let kustomize_paths = manifests
                .and_then(|m| m.get("kustomize"))
                .or_else(|| deploy.and_then(|d| d.get("kustomize")))
                .and_then(|k| k.get("paths"))
                .and_then(Node::seq)
                .unwrap_or(&[]);
            let raw = manifests
                .and_then(|m| m.get("rawYaml"))
                .or_else(|| {
                    deploy
                        .and_then(|d| d.get("kubectl"))
                        .and_then(|k| k.get("manifests"))
                })
                .and_then(Node::seq)
                .unwrap_or(&[]);
            for entry in kustomize_paths {
                let Some(dir_entry) = entry.str() else {
                    continue;
                };
                let Some(target) = local(&dir, dir_entry) else {
                    r.b.note(
                        ADAPTER,
                        "unsupported_construct",
                        format!(
                            "Kustomize path `{}` is not a local directory; it is not read.",
                            text(dir_entry, 128, "")
                        ),
                        Some(file),
                    );
                    continue;
                };
                let Some(kfile) = kustomization_in(inventory, &target) else {
                    r.b.note(
                        ADAPTER,
                        "unsupported_construct",
                        format!(
                            "Kustomize path `{}` holds no single kustomization; it is not read.",
                            text(dir_entry, 128, "")
                        ),
                        Some(file),
                    );
                    continue;
                };
                consumed.insert(kfile.clone());
                let mut inputs = Vec::new();
                let mut files = Vec::new();
                match kustomize(inventory, &kfile, 0, &mut inputs, &mut files) {
                    Ok(()) => {
                        consumed.extend(inputs.iter().cloned());
                        scopes.push(Scope {
                            id: context_id("kustomize", &kfile),
                            kind: ContextKind::Kustomize,
                            name: text(&String::from_utf8_lossy(&target), 256, "kustomization"),
                            inputs,
                            parent: Some(skaffold_id.clone()),
                            default: std::mem::take(&mut first_default),
                            files,
                            artifacts: artifacts.clone(),
                            cite: Site {
                                file: file.clone(),
                                at: entry.at,
                            },
                        });
                    }
                    Err(reason) => {
                        r.b.note(
                            ADAPTER,
                            "unsupported_construct",
                            format!("This kustomization is not read: {reason}."),
                            Some(&kfile),
                        );
                    }
                }
            }
            for entry in raw {
                let Some(raw_entry) = entry.str() else {
                    continue;
                };
                let path = local(&dir, raw_entry)
                    .filter(|p| inventory.kept.contains_key(p) && !raw_entry.contains('*'));
                let Some(path) = path else {
                    r.b.note(ADAPTER, "unsupported_construct", format!("Manifest `{}` is not a readable local file (patterns are not expanded); it is not read.", text(raw_entry, 128, "")), Some(file));
                    continue;
                };
                scopes.push(Scope {
                    id: context_id("kubernetes", &path),
                    kind: ContextKind::Kubernetes,
                    name: text(&String::from_utf8_lossy(&path), 256, "manifest"),
                    inputs: vec![path.clone()],
                    parent: Some(skaffold_id.clone()),
                    default: false,
                    files: vec![path],
                    artifacts: artifacts.clone(),
                    cite: Site {
                        file: file.clone(),
                        at: entry.at,
                    },
                });
            }
        }
        // Only the first Skaffold file's first config sets the default.
        first_default = false;
    }
    // Root Kustomizations: those no Kustomization includes and Skaffold does not deploy.
    let all: Vec<Vec<u8>> = inventory
        .kept
        .keys()
        .filter(|p| is_kustomization(p))
        .take(MAX_KUSTOMIZATIONS)
        .cloned()
        .collect();
    let mut included: BTreeSet<Vec<u8>> = BTreeSet::new();
    let mut components: BTreeSet<Vec<u8>> = BTreeSet::new();
    for k in &all {
        let Ok(document) = yaml::parse(&inventory.kept[k]) else {
            continue;
        };
        let Some(root) = document.root else { continue };
        if scalar(root.get("kind")) == Some("Component") {
            components.insert(k.clone());
        }
        let dir = parent_dir(k);
        for key in ["resources", "components", "bases"] {
            for entry in root.get(key).and_then(Node::seq).unwrap_or(&[]) {
                if let Some(base) = entry
                    .str()
                    .and_then(|e| local(&dir, e))
                    .and_then(|p| kustomization_in(inventory, &p))
                {
                    included.insert(base);
                }
            }
        }
    }
    for k in &all {
        if consumed.contains(k) || included.contains(k) || components.contains(k) {
            continue;
        }
        let mut inputs = Vec::new();
        let mut files = Vec::new();
        match kustomize(inventory, k, 0, &mut inputs, &mut files) {
            Ok(()) => {
                let dir = parent_dir(k);
                scopes.push(Scope {
                    id: context_id("kustomize", k),
                    kind: ContextKind::Kustomize,
                    name: text(
                        &String::from_utf8_lossy(if dir.is_empty() { b"." } else { &dir }),
                        256,
                        "kustomization",
                    ),
                    inputs,
                    parent: None,
                    default: false,
                    files,
                    artifacts: BTreeMap::new(),
                    cite: Site {
                        file: k.clone(),
                        at: 0,
                    },
                })
            }
            Err(reason) => r.b.note(
                ADAPTER,
                "unsupported_construct",
                format!("This kustomization is not read: {reason}."),
                Some(k),
            ),
        }
    }
    let mut entities = 0u64;
    let mut relations = 0u64;
    for scope in &scopes {
        let (e, rel) = declare_scope(&mut r, scope);
        entities += e;
        relations += rel;
    }
    if !scopes.is_empty() || !skaffold_files.is_empty() {
        r.b.out.counts.insert(ADAPTER, (entities, relations));
    }
    r.b.out
}

/// Declares one context's objects and endpoints; returns (entities, relations).
fn declare_scope(r: &mut Reader, scope: &Scope) -> (u64, u64) {
    let created = r.b.context(
        ADAPTER,
        Context {
            id: scope.id.clone(),
            kind: scope.kind,
            name: scope.name.clone(),
            adapter: ADAPTER.into(),
            inputs: scope.inputs.iter().map(|p| encode_path(p)).collect(),
            is_default: scope.default,
            profiles: Vec::new(),
            parent_id: scope.parent.clone(),
            instantiated_by: None,
        },
    );
    if !created {
        return (0, 0);
    }
    let _ = &scope.cite;
    let mut workloads: Vec<Workload> = Vec::new();
    let mut services: Vec<Service> = Vec::new();
    let mut seen: BTreeSet<(String, String, String)> = BTreeSet::new();
    for file in &scope.files {
        let documents = match yaml::parse_all(&r.b.inventory.kept[file]) {
            Ok(d) => d,
            Err(f) => {
                r.b.note(
                    ADAPTER,
                    "unsupported_construct",
                    format!("This manifest is not read: {}.", f.reason),
                    Some(file),
                );
                continue;
            }
        };
        for object in &documents {
            if workloads.len() + services.len() >= MAX_OBJECTS {
                r.b.note(
                    ADAPTER,
                    "analysis_budget",
                    "Further Kubernetes objects are not shown: the context has too many.".into(),
                    Some(file),
                );
                break;
            }
            let (Some(kind), Some(metadata)) = (scalar(object.get("kind")), object.get("metadata"))
            else {
                continue;
            };
            let Some(name_node) = metadata.get("name").filter(|n| n.str().is_some()) else {
                continue;
            };
            let name = name_node.str().unwrap_or_default().to_owned();
            let namespace = scalar(metadata.get("namespace")).unwrap_or("").to_owned();
            if !seen.insert((kind.to_owned(), namespace.clone(), name.clone())) {
                r.b.note(
                    ADAPTER,
                    "unsupported_construct",
                    format!(
                        "{kind} `{}` is declared twice in this context; the first is used.",
                        text(&name, 128, "")
                    ),
                    Some(file),
                );
                continue;
            }
            let name_site = Site {
                file: file.clone(),
                at: name_node.at,
            };
            if kind == "Service" {
                let spec = object.get("spec");
                let selector_node = spec.and_then(|s| s.get("selector"));
                services.push(Service {
                    name,
                    namespace,
                    name_site,
                    kind: scalar(spec.and_then(|s| s.get("type")))
                        .unwrap_or("ClusterIP")
                        .to_owned(),
                    selector: string_map(selector_node).unwrap_or_default(),
                    selector_site: selector_node.map(|n| Site {
                        file: file.clone(),
                        at: n.at,
                    }),
                    ports: spec
                        .and_then(|s| s.get("ports"))
                        .and_then(Node::seq)
                        .unwrap_or(&[])
                        .iter()
                        .filter_map(|p| {
                            let port = p.get("port")?;
                            Some((
                                port.str()?.parse::<u64>().ok()?,
                                Site {
                                    file: file.clone(),
                                    at: port.at,
                                },
                            ))
                        })
                        .collect(),
                });
            } else if let Some(template) = pod(kind, object) {
                let labels_node = template.get("metadata").and_then(|m| m.get("labels"));
                let spec = template.get("spec");
                workloads.push(Workload {
                    kind: kind.to_owned(),
                    name,
                    namespace,
                    name_site,
                    labels: string_map(labels_node).unwrap_or_default(),
                    labels_site: labels_node.map(|n| Site {
                        file: file.clone(),
                        at: n.at,
                    }),
                    containers: containers(file, spec.and_then(|s| s.get("containers"))),
                    init: containers(file, spec.and_then(|s| s.get("initContainers"))),
                });
            }
        }
    }
    let local_key = |w: &str, ns: &str, name: &str| {
        format!(
            "{}.{}.{}.{}",
            b64(scope.id.as_bytes()),
            w,
            b64(ns.as_bytes()),
            b64(name.as_bytes())
        )
    };
    let mut entities = 0u64;
    let mut ids: BTreeMap<(String, String), String> = BTreeMap::new();
    for w in &workloads {
        let id = record_id(ADAPTER, local_key(&w.kind, &w.namespace, &w.name));
        let techs: BTreeSet<String> = w
            .containers
            .iter()
            .filter_map(|c| c.image.as_ref())
            .filter_map(|(image, _)| catalog::technology(image).map(|(t, _)| t.id))
            .collect();
        let technology = (techs.len() == 1)
            .then(|| {
                w.containers
                    .iter()
                    .filter_map(|c| c.image.as_ref())
                    .find_map(|(i, _)| catalog::technology(i))
            })
            .flatten();
        let kind = technology
            .as_ref()
            .map_or(EntityKind::Application, |(_, k)| *k);
        let (path, span) = r.cite(&w.name_site);
        if !r.b.entity(
            ADAPTER,
            id.clone(),
            kind,
            text(&w.name, 256, "workload"),
            Vec::new(),
            (&path, span),
            Some(scope.id.clone()),
            None,
        ) {
            continue;
        }
        entities += 1;
        let image = w.containers.iter().find_map(|c| c.image.as_ref());
        if let Some((_, site)) = image {
            let (path, span) = r.cite(site);
            r.b.add_proof(&id, (&path, span), Some("image".into()));
        }
        let built = image.and_then(|(i, _)| scope.artifacts.get(i));
        let mut detail = format!("Kubernetes {}", w.kind);
        if let Some((i, _)) = image {
            detail.push_str(&format!(" · image {}", text(i, 96, "")));
        }
        if let Some(dir) = built {
            detail.push_str(&format!(
                ", built by Skaffold from {}",
                text(&String::from_utf8_lossy(dir), 96, ".")
            ));
        }
        let reference = match (&technology, image) {
            (None, Some((i, _))) => Some(text(i, 256, "")).filter(|s| !s.is_empty()),
            _ => None,
        };
        r.b.update(&id, |e| {
            e.detail = Some(text(&detail, 256, "Kubernetes workload"));
            e.technology = technology.map(|(t, _)| t);
            e.reference = reference;
        });
        r.b.occurrence(&id, &scope.id);
        ids.insert((w.namespace.clone(), w.name.clone()), id);
    }
    // The one workload a Service selects, in its namespace.
    let selects = |s: &Service| -> Option<&Workload> {
        if s.selector.is_empty() {
            return None;
        }
        let matched: Vec<&Workload> = workloads
            .iter()
            .filter(|w| {
                w.namespace == s.namespace
                    && s.selector.iter().all(|(k, v)| w.labels.get(k) == Some(v))
            })
            .collect();
        match matched.as_slice() {
            [one] => Some(*one),
            _ => None,
        }
    };
    for s in services
        .iter()
        .filter(|s| matches!(s.kind.as_str(), "LoadBalancer" | "NodePort"))
    {
        let Some(w) = selects(s) else {
            r.b.note(
                ADAPTER,
                "unresolved_destination",
                format!(
                    "Service `{}` is published, but its selector matches no single workload.",
                    text(&s.name, 128, "")
                ),
                Some(&s.name_site.file),
            );
            continue;
        };
        let Some(parent) = ids.get(&(w.namespace.clone(), w.name.clone())).cloned() else {
            continue;
        };
        for (port, site) in &s.ports {
            let id = record_id(
                ADAPTER,
                format!(
                    "{}.port.{port}",
                    local_key("Service", &s.namespace, &s.name)
                ),
            );
            let (path, span) = r.cite(&s.name_site);
            if r.b.entity(
                ADAPTER,
                id.clone(),
                EntityKind::Ingress,
                text(&format!("{}:{port}", s.name), 256, "ingress"),
                Vec::new(),
                (&path, span),
                Some(scope.id.clone()),
                None,
            ) {
                entities += 1;
                for extra in [s.selector_site.as_ref(), Some(site)].into_iter().flatten() {
                    let (path, span) = r.cite(extra);
                    r.b.add_proof(&id, (&path, span), None);
                }
                r.b.update(&id, |e| {
                    e.detail = Some(format!(
                        "Kubernetes Service, type {}",
                        text(&s.kind, 32, "")
                    ))
                });
                r.b.occurrence_under(&id, &scope.id, Some(&parent));
                let (path, span) = r.cite(&s.name_site);
                r.b.relation(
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
    // Configured endpoints through Services.
    let by_name: BTreeMap<(&str, &str), &Service> = services
        .iter()
        .map(|s| ((s.namespace.as_str(), s.name.as_str()), s))
        .collect();
    let mut relations = 0u64;
    for w in &workloads {
        let Some(source) = ids.get(&(w.namespace.clone(), w.name.clone())).cloned() else {
            continue;
        };
        let mut done: BTreeSet<(String, String)> = BTreeSet::new();
        for (env, value, name_site, value_site) in
            w.containers.iter().chain(&w.init).flat_map(|c| &c.env)
        {
            let Some((host, port)) = address(value) else {
                continue;
            };
            let Some((service_name, ns)) = service_host(&host) else {
                continue;
            };
            let ns = ns.unwrap_or(&w.namespace);
            let Some(service) = by_name.get(&(ns, service_name)) else {
                r.b.note_about(
                    ADAPTER,
                    "unresolved_destination",
                    format!(
                        "{} names `{}`, which no Service in this context declares.",
                        text(env, 128, "An address"),
                        text(&host, 128, "")
                    ),
                    Some(&value_site.file),
                    &source,
                );
                continue;
            };
            let Some(target_workload) = selects(service) else {
                r.b.note_about(
                    ADAPTER,
                    "unresolved_destination",
                    format!(
                        "{} names Service `{}`, whose selector matches no single workload.",
                        text(env, 128, "An address"),
                        text(service_name, 128, "")
                    ),
                    Some(&value_site.file),
                    &source,
                );
                continue;
            };
            let port_site = match port {
                Some(p) => match service.ports.iter().find(|(sp, _)| *sp == p) {
                    Some((_, site)) => Some(site),
                    None => {
                        r.b.note_about(
                            ADAPTER,
                            "unresolved_destination",
                            format!(
                                "{} names port {p}, which Service `{}` does not expose.",
                                text(env, 128, "An address"),
                                text(service_name, 128, "")
                            ),
                            Some(&value_site.file),
                            &source,
                        );
                        continue;
                    }
                },
                None => None,
            };
            let Some(target) = ids
                .get(&(
                    target_workload.namespace.clone(),
                    target_workload.name.clone(),
                ))
                .cloned()
            else {
                continue;
            };
            if target == source || !done.insert((target.clone(), env.clone())) {
                continue;
            }
            let mut steps: Vec<(Located, String)> = vec![
                (r.cite(name_site), format!("{env} is set")),
                (
                    r.cite(value_site),
                    format!("to {}", text(value, 128, "an address")),
                ),
                (
                    r.cite(&service.name_site),
                    format!("Service {}", service.name),
                ),
            ];
            if let Some(site) = &service.selector_site {
                steps.push((r.cite(site), format!("selects {}", target_workload.name)));
            }
            if let Some(site) = port_site {
                steps.push((r.cite(site), "on this port".into()));
            }
            if let Some(site) = &target_workload.labels_site {
                steps.push((
                    r.cite(site),
                    format!("the labels of {}", target_workload.name),
                ));
            }
            let proof: Vec<(Cite, Option<String>)> = steps
                .iter()
                .map(|((p, s), c)| ((p.as_slice(), *s), Some(c.clone())))
                .collect();
            if r.b.relation_with(
                ADAPTER,
                Family::ConfiguredEndpoint,
                &source,
                &target,
                proof,
                Placement {
                    context: Some(scope.id.clone()),
                    label: Some(text(env, 256, "address")),
                    protocol: None,
                },
                Vec::new(),
            ) {
                relations += 1;
            }
        }
    }
    (entities, relations)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_need_a_port_or_a_scheme() {
        assert_eq!(
            address("productcatalogservice:3550"),
            Some(("productcatalogservice".into(), Some(3550)))
        );
        assert_eq!(
            address("http://frontend/path"),
            Some(("frontend".into(), Some(80)))
        );
        assert_eq!(address("redis-cart"), None);
        assert_eq!(address("Not An Address:1"), None);
        assert_eq!(address("10"), None);
        assert_eq!(
            service_host("db.prod.svc.cluster.local"),
            Some(("db", Some("prod")))
        );
        assert_eq!(service_host("api.example.com"), None);
    }

    fn publish(files: &[(&str, &str)]) -> Declarations {
        use crate::architecture::inventory::{Entry, Kind, Stats};
        let inventory = Inventory {
            entries: files
                .iter()
                .map(|(p, t)| Entry {
                    path: p.as_bytes().to_vec(),
                    kind: Kind::Regular {
                        digest: [1; 32],
                        size: t.len() as u64,
                        executable: false,
                        oversized: false,
                    },
                })
                .collect(),
            kept: files
                .iter()
                .map(|(p, t)| (p.as_bytes().to_vec(), t.as_bytes().to_vec()))
                .collect(),
            head: String::new(),
            index_sha256: String::new(),
            stats: Stats::default(),
        };
        declarations(
            &inventory,
            Budget {
                entities: 10_000,
                relations: 10_000,
                bytes: 1 << 24,
            },
        )
    }

    fn workload(name: &str, app: &str, env: &[(&str, &str)]) -> String {
        let env: String = env
            .iter()
            .map(|(n, v)| format!("        - name: {n}\n          value: \"{v}\"\n"))
            .collect();
        format!("apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: {name}\nspec:\n  template:\n    metadata:\n      labels:\n        app: {app}\n    spec:\n      containers:\n      - name: main\n        image: {name}\n        env:\n{env}")
    }

    fn service(name: &str, app: &str, port: u32, kind: &str) -> String {
        format!("apiVersion: v1\nkind: Service\nmetadata:\n  name: {name}\nspec:\n  type: {kind}\n  selector:\n    app: {app}\n  ports:\n  - port: {port}\n")
    }

    fn endpoints(out: &Declarations) -> Vec<(String, String, String)> {
        let name = |id: &str| {
            out.entities
                .iter()
                .find(|e| e.id == id)
                .map(|e| e.name.clone())
                .unwrap_or_default()
        };
        let mut v: Vec<_> = out
            .relations
            .iter()
            .filter(|r| r.family == Family::ConfiguredEndpoint)
            .map(|r| {
                (
                    name(&r.source),
                    name(&r.target),
                    r.label.clone().unwrap_or_default(),
                )
            })
            .collect();
        v.sort();
        v
    }

    #[test]
    fn endpoints_resolve_through_one_selected_workload_and_a_matching_port() {
        let manifests = [
            workload(
                "web",
                "web",
                &[
                    ("API_ADDR", "api:8080"),
                    ("BAD_PORT", "api:9"),
                    ("NOWHERE", "ghost:80"),
                    ("TWO", "shared:80"),
                ],
            ),
            workload("api", "api", &[]),
            workload("api-canary", "shared", &[]),
            workload("api-blue", "shared", &[]),
            service("api", "api", 8080, "ClusterIP"),
            service("shared", "shared", 80, "ClusterIP"),
            service("web-external", "web", 80, "LoadBalancer"),
        ]
        .join("---\n");
        let out = publish(&[
            ("deploy/kustomization.yaml", "resources:\n- app.yaml\n"),
            ("deploy/app.yaml", &manifests),
        ]);
        assert_eq!(
            endpoints(&out),
            [("web".to_owned(), "api".to_owned(), "API_ADDR".to_owned())]
        );
        let notes: Vec<&str> = out.notes[ADAPTER]
            .iter()
            .map(|n| n.message.as_str())
            .collect();
        assert!(notes.iter().any(|n| n.contains("port 9")), "{notes:?}");
        assert!(notes.iter().any(|n| n.contains("ghost")), "{notes:?}");
        assert!(
            notes
                .iter()
                .any(|n| n.contains("matches no single workload")),
            "{notes:?}"
        );
        assert!(out
            .entities
            .iter()
            .any(|e| e.kind == EntityKind::Ingress && e.name == "web-external:80"));
        // A root kustomization is its own context, not the default.
        assert!(out.contexts.iter().all(|c| !c.is_default));
    }

    #[test]
    fn kustomizations_outside_the_subset_and_files_beside_them_are_not_read() {
        let out = publish(&[
            (
                "k/kustomization.yaml",
                "resources:\n- a.yaml\nnamePrefix: dev-\n",
            ),
            ("k/a.yaml", &workload("a", "a", &[])),
            (
                "m/kustomization.yaml",
                "resources:\n- a.yaml\ncomponents: []\n",
            ),
            ("m/a.yaml", &workload("a", "a", &[])),
            ("m/beside.yaml", &workload("beside", "b", &[])),
        ]);
        let names: Vec<&str> = out.entities.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(names, ["a"], "only m's listed resource");
        assert!(out.notes[ADAPTER]
            .iter()
            .any(|n| n.message.contains("namePrefix")));
        assert_eq!(out.contexts.len(), 1);
    }

    #[test]
    fn skaffold_contexts_nest_and_the_first_config_is_the_default() {
        let skaffold = "apiVersion: skaffold/v3\nkind: Config\nmetadata:\n  name: app\nbuild:\n  artifacts:\n  - image: api\n    context: src/api\nmanifests:\n  kustomize:\n    paths:\n    - deploy\n---\napiVersion: skaffold/v3\nkind: Config\nmetadata:\n  name: extra\nmanifests:\n  rawYaml:\n  - deploy/extra.yaml\n";
        let out = publish(&[
            ("skaffold.yaml", skaffold),
            ("deploy/kustomization.yaml", "resources:\n- api.yaml\n"),
            ("deploy/api.yaml", &workload("api", "api", &[])),
            (
                "deploy/extra.yaml",
                &workload("extra", "extra", &[("API", "api:80")]),
            ),
        ]);
        let kinds: Vec<(ContextKind, bool, bool)> = out
            .contexts
            .iter()
            .map(|c| (c.kind, c.is_default, c.parent_id.is_some()))
            .collect();
        assert_eq!(
            kinds,
            [
                (ContextKind::Skaffold, false, false),
                (ContextKind::Kustomize, true, true),
                (ContextKind::Kubernetes, false, true)
            ]
        );
        let api = out.entities.iter().find(|e| e.name == "api").unwrap();
        assert!(api
            .detail
            .as_deref()
            .unwrap()
            .contains("built by Skaffold from src/api"));
        // No relation crosses contexts: the raw manifest's address is a note.
        assert!(endpoints(&out).is_empty());
        assert!(out.notes[ADAPTER]
            .iter()
            .any(|n| n.code == "unresolved_destination"));
    }

    #[test]
    fn namespaces_must_match() {
        let mut other = service("api", "api", 80, "ClusterIP");
        other = other.replace("  name: api\n", "  name: api\n  namespace: prod\n");
        let manifests = [
            workload("web", "web", &[("A", "api:80"), ("B", "api.prod:80")]),
            workload("api", "api", &[]),
            other,
        ]
        .join("---\n");
        let out = publish(&[
            ("kustomization.yaml", "resources:\n- m.yaml\n"),
            ("m.yaml", &manifests),
        ]);
        // The Service is in `prod`; the workloads are in the default namespace, so
        // the selector matches no workload there.
        assert!(endpoints(&out).is_empty());
    }
}
