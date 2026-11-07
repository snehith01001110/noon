//! EN3: the full tier's adapters, in the order they spend its budget, and
//! what they read (moved from `worker` by N7b).

use super::inventory::Inventory;
use super::model::*;
use super::packages::{Budget, Declarations};

/// EN3: which of `layered`'s layers an adapter's declarations are in, in table
/// order; when the full tier is too large, `layered` drops them in reverse
/// (imports first, then code, then deployment).
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub(super) enum Layer {
    Deployment,
    Code,
    Imports,
}

/// Coverage records' adapters, with their versions.
pub(super) type Versions = &'static [(&'static str, u64)];

/// EN3: one adapter of the full tier.
pub(super) struct Adapter {
    /// Its coverage records' adapters, with their versions.
    pub(super) versions: Versions,
    /// What its failure note calls it.
    pub(super) label: &'static str,
    pub(super) layer: Layer,
    /// Its entities own files for the import adapters.
    pub(super) owns: bool,
    pub(super) run: fn(&mut Run<'_>, Budget) -> Declarations,
}

/// EN3: what the full tier's adapters read besides the inventory: the
/// structure tier, and what earlier adapters returned or handed on.
pub(super) struct Run<'a> {
    pub(super) inventory: &'a Inventory,
    pub(super) structure: &'a Publication,
    /// The deployment layer so far, merged.
    pub(super) deployment: Declarations,
    /// Compose's analyzed service images (SM10.2).
    pub(super) images: Vec<super::compose::ServiceImage>,
    /// Kubernetes workloads (SM16.1).
    pub(super) workloads: Vec<super::packages::WorkloadFact>,
    /// The structure and deployment entities, from the code layer on.
    pub(super) known: Vec<Entity>,
    /// The code layer so far: (its adapters, whether they own files, their
    /// declarations).
    pub(super) code: Vec<(Versions, bool, Declarations)>,
    /// Who owns files for the import adapters: `known`, then each owning
    /// code adapter's entities.
    pub(super) owners: Vec<Entity>,
    pub(super) imports: Vec<Declarations>,
}

impl Run<'_> {
    /// What a layer reads, made as it starts.
    pub(super) fn begin(&mut self, layer: Layer) {
        match layer {
            Layer::Deployment => {}
            Layer::Code => {
                self.known = self
                    .structure
                    .entities
                    .iter()
                    .chain(self.deployment.entities.iter())
                    .cloned()
                    .collect();
            }
            Layer::Imports => {
                self.owners = self
                    .known
                    .iter()
                    .chain(
                        self.code
                            .iter()
                            .filter(|(_, owns, _)| *owns)
                            .flat_map(|(_, _, set)| set.entities.iter()),
                    )
                    .cloned()
                    .collect();
            }
        }
    }

    /// The declarations of the code adapter with `adapter` among its ids
    /// (None before it runs).
    pub(super) fn code_of(&self, adapter: &str) -> Option<&Declarations> {
        self.code
            .iter()
            .find(|(versions, _, _)| versions.iter().any(|(id, _)| *id == adapter))
            .map(|(_, _, set)| set)
    }
}

/// EN3: the full tier's adapters, in the order they spend its budget.
pub(super) const FULL_TIER: [Adapter; 14] = [
    Adapter {
        versions: &[(super::compose::ADAPTER, super::compose::VERSION)],
        label: "Compose",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| {
            let mut found = super::compose::declarations(c.inventory, budget);
            c.images = std::mem::take(&mut found.images);
            found
        },
    },
    // SM16.1: Skaffold, Kustomize and Kubernetes objects join the deployment set.
    Adapter {
        versions: &[(super::kubernetes::ADAPTER, super::kubernetes::VERSION)],
        label: "Kubernetes",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| {
            let mut found = super::kubernetes::declarations(c.inventory, budget);
            c.workloads = std::mem::take(&mut found.workloads);
            // A Compose default keeps the map opening there.
            if c.deployment.contexts.iter().any(|x| x.is_default) {
                for context in &mut found.contexts {
                    context.is_default = false;
                }
            }
            found
        },
    },
    // SM24: Cloudflare Workers.
    Adapter {
        versions: &[(super::cloudflare::ADAPTER, super::cloudflare::VERSION)],
        label: "Cloudflare",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| super::cloudflare::declarations(c.inventory, budget),
    },
    // SM25: Dockerfiles that no Compose service or Skaffold artifact builds.
    Adapter {
        versions: &[(super::dockerimage::ADAPTER, super::dockerimage::VERSION)],
        label: "Dockerfile",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| {
            let built = std::mem::take(&mut c.deployment.built_dockerfiles);
            let image_dirs = std::mem::take(&mut c.deployment.image_dirs);
            super::dockerimage::declarations(
                c.inventory,
                budget,
                &built,
                &image_dirs,
                &c.structure.entities,
            )
        },
    },
    // SM25: Supabase projects (functions, the Postgres they use).
    Adapter {
        versions: &[(super::supabase::ADAPTER, super::supabase::VERSION)],
        label: "Supabase",
        layer: Layer::Deployment,
        owns: false,
        run: |c, budget| super::supabase::declarations(c.inventory, budget),
    },
    Adapter {
        versions: &[
            (super::python::FASTAPI, super::python::VERSION),
            (super::python::BINDING, super::python::VERSION),
        ],
        label: "Python web",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| super::python::declarations(c.inventory, budget, &c.known, &c.images),
    },
    Adapter {
        versions: &[(super::nextjs::ADAPTER, super::nextjs::VERSION)],
        label: "Next.js",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| super::nextjs::declarations(c.inventory, budget, &c.structure.entities),
    },
    Adapter {
        versions: &[
            (super::nodehttp::EXPRESS, super::nodehttp::VERSION),
            (super::nodehttp::FASTIFY, super::nodehttp::VERSION),
        ],
        label: "Express and Fastify",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| super::nodehttp::declarations(c.inventory, budget, &c.structure.entities),
    },
    Adapter {
        versions: &[(super::webclient::ADAPTER, super::webclient::VERSION)],
        label: "OpenAPI client",
        layer: Layer::Code,
        owns: true,
        run: |c, budget| {
            let none = Declarations::default();
            let python = c.code_of(super::python::FASTAPI).unwrap_or(&none);
            super::webclient::declarations(c.inventory, budget, &c.known, &c.images, python)
        },
    },
    Adapter {
        versions: &[(super::launch::ADAPTER, super::launch::VERSION)],
        label: "process launch",
        layer: Layer::Code,
        owns: false,
        run: |c, budget| super::launch::declarations(c.inventory, budget, c.structure),
    },
    Adapter {
        versions: &[(super::grpc::ADAPTER, super::grpc::VERSION)],
        label: "gRPC",
        layer: Layer::Code,
        owns: false,
        run: |c, budget| super::grpc::declarations(c.inventory, budget, &c.known, &c.workloads),
    },
    // Imports join each file's owner among every entity published so far.
    Adapter {
        versions: &[(super::webimports::ADAPTER, super::webimports::VERSION)],
        label: "web import",
        layer: Layer::Imports,
        owns: false,
        run: |c, budget| super::webimports::declarations(c.inventory, budget, &c.owners),
    },
    // SM22: Python imports.
    Adapter {
        versions: &[(super::pyimports::ADAPTER, super::pyimports::VERSION)],
        label: "Python import",
        layer: Layer::Imports,
        owns: false,
        run: |c, budget| super::pyimports::declarations(c.inventory, budget, &c.owners),
    },
    // SM23: Swift type references inside one module.
    Adapter {
        versions: &[(super::swiftrefs::ADAPTER, super::swiftrefs::VERSION)],
        label: "Swift type reference",
        layer: Layer::Imports,
        owns: false,
        run: |c, budget| super::swiftrefs::declarations(c.inventory, budget, &c.owners),
    },
];
