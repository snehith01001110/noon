# SM16.1 — Skaffold, Kustomize and Kubernetes: handoff

**Result:** Online Boutique's map opens on what `skaffold run` deploys, the
`kubernetes-manifests` Kustomization:
- 11 workloads: 10 services, plus `redis-cart` as a Redis datastore;
- the `frontend-external:80` ingress on `frontend`;
- 15 configured endpoints, each resolved through a Service selector.

The loadgenerator stays outside that Kustomization: it is in its own raw
manifest context under the Skaffold file. The standalone `kustomize/` tree is
its own context. `SHOPPING_ASSISTANT_SERVICE_ADDR` makes no connection.

SM16 is split:
- **SM16.1 (this):** deployment declarations.
- **SM16.2:** the Go code level, a gRPC client call (`frontend` →
  `ProductCatalogService.ListProducts`) with its full chain.

Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's Opus
5.5 / high tag.

## Oracle (written first, committed `c7f0d2c`)

The new case is `online-boutique` (corpus `microservices-demo`, `38e7348`).
The facts come from reading `skaffold.yaml`, every kustomization and the
manifests. A line scanner only located the citations.
- **Contexts (complete, 4).**
- **Entities:** 27 (workloads, datastores, ingresses).
- **`configured_endpoint`:** 31, complete (15 + 16).
- **Notes:** three `unresolved_destination`.
- **Forbidden:** `shoppingassistantservice`, and a loadgenerator in the Kustomize
  context.

The README records the judgment calls, and the shared fixture conventions now
cover Kubernetes and the Skaffold default.

## Runtime

- **`kubernetes`** (`architecture/kubernetes.rs`, VERSION 1): merged into the
  full tier's deployment set, so the fallbacks drop it with Compose. Rules
  and bounds are in PROTOCOL.
- **`yaml::parse_all`:** reads every document of a stream (anchors per
  document, the same node and alias bounds over the stream). `parse` is
  unchanged.

## Checks

- Rust 288, including behaviour tests:
  - endpoints only through one selected workload and a matching port;
  - unresolved notes;
  - an ingress;
  - the subset (`namePrefix` withheld, a file beside a kustomization not
    read);
  - Skaffold nesting and the default;
  - no cross-context relation;
  - namespaces;
  - the multi-document YAML reader.

  clippy and fmt are clean.
- Oracles at SM16.1: 22 pass, 1 skipped. Citations: the new case is OK.
- The Swift validator accepts 44/44 dumps. The FastAPI and Atlas outputs are
  unchanged.
- Core 209: the new `boutiqueOpensOnTheSkaffoldKustomization` test, on the new
  `online-boutique.full.json` fixture.
- The projection check (852 files) and the fixture generator check.
- Live suites: worker, protocol, determinism and refresh pass. Task context passes, with its opt-in pre-SM12 migration test skipped.

## Limits

- **Not evaluated:**
  - Skaffold profiles;
  - Kustomize beyond literal `resources`;
  - Helm;
  - raw YAML no Skaffold config names (`release/`, `istio-manifests/`).
- **Kubernetes Ingress objects and NetworkPolicies** are not entities.
- **Cross-context addresses** (the loadgenerator → frontend) are notes, not
  relations.

## Review

REVIEW_PENDING
