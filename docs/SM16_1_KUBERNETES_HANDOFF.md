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

- Rust 294 (after the repairs), including behaviour tests:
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

One light fresh review of `88327e4` confirmed every spot-checked oracle fact.
It reproduced 2 blockers and 4 majors:

- **B1, duplicate context IDs:** two Skaffold files deploying one
  kustomization, or a repeated `rawYaml`, made duplicate context IDs. That
  emptied the whole full tier, Compose included. Each scope ID is now admitted
  once, with a note.
- **B2, more than 64 inputs:** a kustomization reaching more than 64 files
  failed the job, because the decoder caps context `inputs` at 64. Such a
  context is now withheld with an `analysis_budget` note.
  `validate::exceeds_limits` now also checks per-record bounds (context inputs
  and profiles, proof steps, conditions, coverage notes), so the worker never
  writes what a reader rejects.
- **M1, kinds with one name:** workloads of different kinds with the same
  name shared one ID slot, giving false endpoint ends and ingress parents.
  Entity IDs are now held by workload index.
- **M2, technology from one container:** one catalogued sidecar made a pod
  that technology. Now every container must run an image of one catalogued
  technology, and only long-running kinds (Deployment, StatefulSet,
  DaemonSet, ReplicaSet) get one. A database Job stays an application.
- **M3, artifact memory:** the artifact map was cloned into every scope (about
  4.8 GiB). There is now one map per Skaffold file, referenced by index.
  Configs (64), artifacts (4,096), manifest entries per config (256) and
  contexts (256) are capped.
- **M4, hostile time past 120 s:**
  - repeated resources are read once;
  - each manifest is parsed once across contexts (memoized);
  - each Service's selection is computed once through a label index;
  - shared budgets: 64 MiB parsed, 50,000 objects, 5 million selector
    candidates, 200,000 addresses, with a note.

**Minors fixed:**
- the default can be a raw manifest context;
- a Compose default takes precedence;
- past 1,024 kustomizations, no roots are guessed;
- the last value of a repeated env name counts.

**Kept:** duplicate objects in one raw manifest keep the first, with a note.

**Tests:** new unit tests cover B1 (both triggers), B2, M1, M2 and the
last-value rule.

**After the repairs:**
- Rust 293, clippy clean.
- Oracles at SM16.1: 22 pass, 1 skipped.
- The Swift validator accepts 44/44 dumps.
- The Online Boutique, FastAPI and Atlas full tiers are unchanged apart from
  envelope fields.
- The worker suite.

**Confirmation round 1** (`e9b1a0d`, fresh debug and release builds): B1, B2,
M1, M2 and M3 are fixed, and so is M4's original shape:
- 4.8 GiB → negligible memory;
- 107 s → 0.3 s;
- 22 s → 1.5 s.

**One shape remained, now repaired:** Kustomize walks were repeated before the
duplicate check, and every walk re-parsed its chain. A 16 × 1 MiB chain listed
3 × 256 times timed out at 120 s.
- **Fix:** a `Walker` parses and checks each kustomization once, dedupes
  listed files with a set, and charges every resource entry (one million steps
  in all).
- A kustomization already walked is not walked again; it gets a note.
- Root walks stop at the context cap.
- That shape, at full size, now takes 0.125 s on release.
- Test: `a_chain_reached_many_times_is_walked_once`.

After the repair: Rust 294; oracles at SM16.1: 22 pass, 1 skipped; Online
Boutique unchanged; the worker suite.

**Confirmation round 2** (`97fb4fc`, fresh release build, full-size repros):
**PASS, no majors.**
- **3 × 256 Skaffold entries:** 0.78 s; it was a timeout.
- **300 roots:** 0.75 s; it was 58 s.
- **1,000 roots:** 0.85 s.
- **64 × 256 entries:** 0.76 s.
- **The earlier confirmations stand.**
