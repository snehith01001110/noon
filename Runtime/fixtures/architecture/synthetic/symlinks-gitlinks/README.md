# symlinks-gitlinks

**Corpus:** none. Synthetic, self-written for SM03, no third-party content. The
repository is `files.json`.

**Scope:** `declarations`, ticket SM06.0.

## What it covers

The repository holds these entries:
- `lib/util.py`, a regular source file;
- `lib-link`, a symlink to `lib` inside the repository;
- `external`, a symlink to `../outside`, which escapes the repository;
- `vendor/sub`, a gitlink at commit `0123…4567`, declared in `.gitmodules`;
- `README.md` and `.gitmodules`.

## Expected (SM06.0)

- The repository entity.
- A `source_group` named `lib`, contained by the repository.
- The root `source_group` `Project files`, contained by the repository. It holds
  `README.md` and `.gitmodules`.
- A coverage note `excluded_input` on the repository.
- No contexts (`complete.contexts` is true).
- No `application`, `library`, `build_step`, `component`, `setting`,
  `datastore`, `channel`, `interface`, `external_endpoint` or `ingress`
  entities (all complete).
- No `references`, `imports`, `builds`, `packages` or `starts_after` relations.
  These families are complete with no expectations. `contains` is not complete,
  because the `vendor` group is unsettled (see below).

## Forbidden

- These source groups:
  - `vendor/sub`, since submodule contents are never scanned;
  - `lib-link`, since an in-repo symlink is not followed;
  - `external` and `outside`, since an escaping symlink is not followed.
- A `library` named `sub`. A `.gitmodules` entry is a boundary, not a package.
- Any entity named after the submodule URL `https://example.invalid/sub.git`.

## Judgment calls

- **In-repo symlinks are not followed.** This was recommended and is adopted. The
  inventory records `lib-link` as a symlink entry with an `excluded_input` note.
  Following it would duplicate `lib` under a second path and contradict
  plan §3 ("no symlink following").
- **One coverage note stands for three.** Coverage notes match by
  `(subject, code)`, so the oracle cannot tell the three `excluded_input` notes
  apart. A producer should emit one per entry, with `path` set to `vendor/sub`,
  `lib-link` and `external`. The code is the protocol's example `excluded_input`.
  The legacy graph used `symlinks_not_followed` and
  `submodule_contents_unavailable` diagnostics, which are not architecture codes.
- **The citations are stand-ins.** Symlink and gitlink entries have no lines.
  The note cites `.gitmodules`, and the symlink facts cite the fixture's own
  `README.md` lines that name the links.
- **The repository entity is named after the case.**

## Not enumerated

- **A `vendor` source group** is neither required nor forbidden. The legacy
  `project.graph` passes every inventory path, symlink and gitlink entries
  included, to `graph_config::discover` (`graph.rs`). That gives a `dir:vendor`
  area holding only the gitlink. SM06.0 carries legacy area IDs so that task
  scoping keeps working, which argues for keeping the group. Admitting only
  regular files to `discover` argues against it. SM06.0 must choose and then
  update this oracle.
- Which group owns the `lib-link` and `external` entries: `Project files` if
  they are passed to `discover`, otherwise the repository.

## Review (fresh)

A fresh review re-derived every fact from `files.json`, `graph_config::discover`
and the settled conventions.

- **Confirmed (major):** the oracle forbade a `vendor` source group because
  "symlink and gitlink entries are not passed to grouping". Neither SM06.0 nor
  the conventions settle that. The legacy scan, whose area IDs SM06.0 must
  preserve, passes gitlink paths to `discover` and so does form `dir:vendor`. The
  forbidden fact is removed and the question is recorded above.
- **Confirmed (minor):** the root group was left unenumerated as "unsettled".
  The fixture README now settles it as `Project files`. It is expected, because
  the regular root files form it in either design.
- **Confirmed (minor):** `complete.families` was empty. The structure-tier
  families other than `contains` are now complete with no expectations. There is
  no manifest, and `lib/util.py` imports nothing.
- **Added (minor):** an entity from the `.gitmodules` URL is forbidden. That URL
  is a tempting external endpoint.
- **Checked and kept:**
  - `lib` is the `area_key` of `lib/util.py` and is named `lib`.
  - The `lib-link`, `external`, `outside`, `vendor/sub` and `sub` prohibitions
    still hold.

## Review (consistency)

- **Confirmed (minor):** completeness of kinds was narrower than in the other
  declarations-scope cases. There is no manifest, so no SM06 adapter can produce
  a `component`, `setting`, `datastore`, `channel`, `interface`,
  `external_endpoint` or `ingress`; those are now complete with none.
  `source_group` stays open because of the `vendor` question.
