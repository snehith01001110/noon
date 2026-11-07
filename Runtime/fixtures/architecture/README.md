# Architecture oracle fixtures

These fixtures hold hand-reviewed expectations for the systems-map extractors
(SM06, SM10, SM11, SM14–SM16). Each expectation was written from source review of
a pinned checkout, never from extractor output.

The record shapes are defined in [docs/PROTOCOL.md](../../../docs/PROTOCOL.md),
"Architecture map v1". `vectors/` is a separate thing: the decoder test vectors
from `scripts/architecture_vectors.py`.

```
<case>/expected.json     schema atlas.architecture-oracle v1
<case>/README.md         what the case covers, decisions and their reasons
synthetic/<case>/files.json   atlas.architecture-synthetic-repo v1
synthetic/<case>/expected.json
synthetic/<case>/README.md
```

`scripts/check_architecture_oracles.py` checks:
- the shape of every oracle;
- that keys resolve and are unique;
- that every citation matches the pinned commit exactly.

It reads corpus files with `git show <commit>:<path>`. Run it with
`--corpus <dir>`, the directory that holds the corpus checkouts by name. Without
the corpus, it checks shape only. `--corpus` may be given more than once (SM26):
`atlas-current` pins this repository itself, so its directory is the one
holding this checkout. A case found in none of them is an error, unless
`--skip-missing` is given; it is then checked for shape only, and the summary
lists it.

## `expected.json`

```json
{
  "schema": "atlas.architecture-oracle",
  "schema_version": 1,
  "case": "fastapi-default",
  "description": "One sentence.",
  "corpus": {"name": "full-stack-fastapi-template", "commit": "<40 hex>", "license": "MIT"},
  "scope": "full",
  "contexts": [],
  "entities": [],
  "relations": [],
  "coverage": [],
  "complete": {"kinds": [], "families": []},
  "forbidden": {"entities": [], "relations": [], "text": []}
}
```

Top-level fields:
- **`corpus`:** use `null` for synthetic cases, which name `"synthetic": "files.json"`
  instead.
- **`scope`:**
  - `declarations` covers packages, workspaces, targets, binaries and scripts.
  - `full` adds deployment, routes, configuration and code-level facts.

### Citations

Every expected and forbidden fact has `cite`, a non-empty list of
`{"path", "lines": [first, last], "text"}`:
- `path` is the repository-relative UTF-8 path, or `path_base64` (canonical
  unpadded base64url of the raw bytes) for a path that is not UTF-8.
- `lines` are 1-based and inclusive.
- `text` is the exact content of line `first` without its line terminator.

The citations are the proof a reviewer reads. They are not byte ranges, which the
extractor computes.

### Records

- **Context:** `{key, kind, name, inputs, profiles, is_default, parent?, elsewhere?, cite}`.
  - `kind` and `profiles` follow the protocol.
  - `inputs` are repository paths in merge order.
  - `parent` is another context key.
- **Entity:** `{key, kind, name, context?, parent?, occurs_in?, technology?, unresolved?, ticket, cite, note?}`.
  - `key` is oracle-local.
  - `context` is the **home** context key.
  - `parent` is the expected container:
    - through `contains` for unhomed entities;
    - through the occurrence parent within the home context for homed ones.
  - `occurs_in` lists the context keys the entity must have an occurrence in,
    for example the npm workspace that lists a package as a member. A homed
    entity occurs only in its home context.
  - `technology` is a catalog `id`.
  - `unresolved` is the expected code.
- **Relation:** `{family, source, target, context?, label?, protocol?, conditions, ticket, cite, note?}`.
  - Endpoints are entity keys. `conditions` use the protocol shape and are
    compared as a set.
  - Absent `label` or `protocol` means "any".
- **Coverage note:** `{subject, code, ticket, cite, note?}`. `subject` is an
  entity key.

`ticket` is the systems-map ticket that must first produce the fact, for example
`SM06.0`, `SM06.1`, `SM10.1` or `SM11`. Each ticket's tests check the facts
tagged with it or with an earlier ticket. The AM sprint's tickets (`AM3`) come
after every SM ticket.

### Matching a publication

- **Contexts** match by `(kind, inputs, profiles)`.
- **Entities** match by `(kind, name, home context, parent)`. Each oracle entity
  must match exactly one publication entity.
- **Relations** match by family, direction, endpoints, context, label, protocol
  and conditions.
- **Coverage notes** match by subject and `code`.

### Absent fields

- **`parent`:** absent means the entity has **no** container.
- **`context`:** absent means unhomed.
- **`technology`:** absent means no claim; `null` means the entity must have none.
- **`label` and `protocol`:** absent means any.
- **`unresolved`:** absent means no claim.

### Tier and scope

- `declarations` cases are checked against the **structure** tier, which holds
  SM06 facts only.
- `full` cases are checked against the **full** tier.
- A ticket's tests check the facts tagged with that ticket or an earlier one.
- Completeness claims apply once the case's highest-tagged ticket has landed.

### Completeness

`complete.contexts: true` means the context list is exhaustive. `complete.kinds`
and `complete.families` list the entity kinds and relation
families whose expectations are **exhaustive** for the case's scope and tickets.
The publication may contain no others of those kinds or families **within the
case's reach**:
- With `complete.contexts: true`, the reach is every record, except records homed
  in, or relations carrying, a context marked `"elsewhere": "<case>"`; another
  case covers those.
- With `complete.contexts: false`, the reach is only the records homed in, and the
  relations carrying, the listed contexts.
- With `complete.contexts` unset, the reach is the whole publication (minus any
  `elsewhere` contexts), but the context list is not exhaustive.

Anything not listed may hold additional, correct facts that the oracle does not
enumerate.

### Forbidden facts

- **`forbidden.entities`:** `{kind?, name, context?, reason, cite}`. No
  publication entity may match the given fields.
- **`forbidden.relations`:** `{families, source, target, context?, reason, cite}`.
  - `families` is a list, or `["*"]` for any family.
  - `source` and `target` are entity keys, `"*"` for any entity, or a
    `{kind?, name}` pattern for entities that must not exist.
  - To say a family must not appear at all, list it in `complete.families`
    with no expected relations of that family.
- **`forbidden.text`:** `{value, reason, cite}`. The exact string must not
  appear in any text field or identifier of the publication. Use it for tracked
  `.env` values and other secrets.

## Naming conventions

Producers and oracles share these naming rules:
- **Compose service:** the service key. Its home is the context.
- **Published port (`ingress`):** the port entry as written, for example
  `"80:80"` or `${PORT:-80}:80`. Its parent is the service.
- **Package:** the declared package name (`package.json` `name`, PEP 621
  `project.name`, Cargo `package.name`). A package without a name uses its
  directory path.
- **Gradle and Maven module (N7b):** a Gradle module is named by its path
  without the leading colon (`core`, `web:api`), the settings folder's own
  project by `rootProject.name`; a Maven module by its own `artifactId`. An
  application plugin (Gradle's `application`, Spring Boot, Android's) or
  `spring-boot-maven-plugin`/`war` makes an `application`, otherwise a
  `library`. A folder Gradle reads isn't read again for Maven; an
  aggregator POM (`packaging` `pom`) is no entity. No contexts.
- **Cargo binary:** the `[[bin]]` `name`, or the package name for the implicit
  binary. It is an `application` under its package, which is then an
  `application` too. A package with no binary is a `library`.
- **Cargo workspace context:** `inputs` is the workspace `Cargo.toml`, and it is
  named by its directory (or by the root package at the repository root).
  - **Members:** listed members, the root package, and path dependencies inside
    the workspace directory. A nested `[workspace]` is its own root.
  - **Virtual manifest:** a manifest with no `[package]` is only a context.
- **Xcode target:** the target name. SwiftPM targets and products use their
  declared names.
- **Xcode project:** an `xcode` context named by the `.xcodeproj` (without the
  extension), with the `project.pbxproj` as its input.
  - **Targets:** unhomed entities that occur in the project context.
    - An application, tool, extension or XPC service is an `application`.
    - A unit or UI test bundle is a `component`.
    - Any other product type is a `library`.
    - Aggregate and legacy targets are `build_step`s.
  - **Ownership:** a target owns its synchronized folders.
  - **Script phases:** a shell script phase is a `build_step` under its target.
    It is named by the phase name, or `Run Script` when unnamed, with
    `scripted_build_unresolved`. Its declared outputs are in `detail`.
  - **References:**
    - A target references the local Swift package whose product it uses. Xcode
      omits `package` for local products, so the product name selects the one
      local package that declares it.
    - `PBXTargetDependency` gives target-to-target references.
- **SwiftPM manifest:** only a literal `let package = Package(…)` is read.
  - A computed name declares the package by its directory, with a
    `manifest_unresolved` note on it.
  - Computed targets, products or dependencies are withheld and also noted.
- **Script (`build_step`):** `script <name>` for a `package.json` script, or the
  phase name for an Xcode run-script phase.
  `unresolved` is `scripted_build_unresolved`. `detail` is the redacted command.
- **Setting:** the field or variable name, for example `DATABASE_URL`.
- **Repository:** the corpus name. Source groups are named by their directory,
  and the root-level group is `Project files`, as in `graph_config::discover`.
  Source groups are not enumerated unless a case is about them.
- **SwiftPM:** the package is the entity: a `library`, or an `application` when
  its products are all executables. Each target is a `component` under it.
  Products are not separate entities.
- **Dockerfile:**
  - A stage (`FROM … AS name`) is a `component` named by the stage.
  - A Dockerfile reached through a Compose `build:` is evaluated inside that
    Compose context. Its stages are homed there, under the service.
  - A Dockerfile no Compose file references is its own `dockerfile` context.
  - `RUN` instructions are not entities: the stage gets a
    `scripted_build_unresolved` coverage note.
- **Traefik:** routes start at the proxy service. Entrypoints are proxy
  configuration, not entities; published ports are the ingress.
- **Settings:** `setting` entities come from code-declared configuration (SM11:
  pydantic `BaseSettings` fields). Compose `environment` entries are not
  entities; they appear as `binds` labels and `configured_endpoint` labels.
- **npm workspace context:** `inputs` is the root `package.json` only, never a
  lockfile. A root that only aggregates members (no main/module/exports/bin and
  no runtime `dependencies`) is the context, not a package entity. Its scripts
  are `build_step`s homed in that context with no parent.
- **Root ownership:** a package at the repository root owns the root `""`
  only when it has runtime facts:
  - npm: runnable, main/module/exports/bin, or runtime `dependencies`;
  - Python: any `[project]`;
  - Cargo: any `[package]`.

  A tooling-only root `package.json` (linters, scripts) owns just itself. Only a
  package owning a directory gathers the source groups under it.
- **npm package kind:** `application` when the package declares `bin`, or a
  `start`/`dev` script together with an app framework in `dependencies` (for
  example react/react-dom, next, express, @docusaurus/core) and no
  main/module/exports. Otherwise `library`. Names and descriptions play no
  part.
  SM24: also `application` when a wrangler configuration is beside the
  package.json, or an `index.html` there loads a module script and the package
  declares no main/module/exports; such a root package owns the repository
  root.
- **Standalone images (SM25):** a Dockerfile no Compose service builds is a
  `dockerfile` context keyed by its path. Dockerfiles in a Skaffold artifact's
  context, or under a hidden folder, are not. The image is an `application`
  named by its literal `LABEL org.opencontainers.image.title`, or else its
  folder (the repository's name at the root).
- **Supabase (SM25):** the `supabase` context is keyed by `supabase/config.toml`
  (or the `supabase` folder). The application is named by `project_id`, or
  "Supabase". The datastore is named "Postgres", and the functions by their
  folders.

- **Context records:** `name` and `is_default` are informational; contexts
  match by `(kind, inputs, profiles)`. `is_default` is `true` only for a
  Compose default context and for the first Skaffold config's first manifest
  context (SM16), and `false` for every other kind.
- **Technology:** the IDs come from the catalog
  (`Runtime/src/architecture/catalog.rs`): `postgresql` for image repository
  `postgres` (as in the shared vector), and `traefik`, `adminer`, `mailpit` and
  `redis`. A
  Compose service whose image is not in the catalog, or that has no image, has
  `technology: null`.
- **Kubernetes (SM16):**
  - **Contexts:** a `skaffold` context per Skaffold file. Under it, a
    `kustomize` context per Kustomization its configs deploy, and a
    `kubernetes` context per raw manifest. Root Kustomizations are their own
    contexts. The first Skaffold config's first manifest context is the
    default.
  - **Workloads:** named by `metadata.name`, homed in their context. A
    catalogued image gives `datastore`; anything else is an `application`.
  - **Services:** a LoadBalancer or NodePort Service is an `ingress`
    `<service>:<port>` under the workload it selects. Other Services are not
    entities.
  - **Endpoints:** a `configured_endpoint` is labelled with the env name, and
    requires a same-context Service, one selected workload and a matching
    port.
- **Unresolvable addresses:** an environment value that names no same-context
  service yields no `configured_endpoint`. At most an unresolved `interface` or
  a coverage note records it (plan §3.1). A bare service name, such as one
  defined only in another Compose file or profile, is not an
  `external_endpoint`.

## `files.json` (synthetic repositories)

```json
{
  "schema": "atlas.architecture-synthetic-repo",
  "schema_version": 1,
  "entries": [
    {"path": "<base64url of raw path bytes>", "type": "file", "content": "<UTF-8 text>"},
    {"path": "...", "type": "file", "content_base64": "<base64 bytes>", "executable": true},
    {"path": "...", "type": "symlink", "target": "<base64url of raw target bytes>"},
    {"path": "...", "type": "gitlink", "commit": "<40 hex>"}
  ]
}
```

- **Paths and targets** use the protocol's canonical unpadded base64url.
- **Tests** materialize a synthetic case in a temporary directory and run
  `git init`. Every entry is committed, with gitlinks added through
  `git update-index --cacheinfo 160000,<commit>,<path>`.
- **Citations** in synthetic oracles refer to these files.

## Platform limits

Some synthetic cases cannot be written to an APFS working tree: non-UTF-8 names,
and NFC/NFD twins on a normalization-insensitive volume. Their `README.md` says
so. Tests materialize them through Git objects (`git hash-object -w`,
`git update-index --add --cacheinfo`, then commit), or on a case- and
normalization-sensitive disk image. The inventory test (SM04) chooses one and
records it.
