# raw-paths

**Corpus:** none. Synthetic, self-written for SM03, no third-party content. The
repository is `files.json`.

**Scope:** `declarations`, ticket SM06.0.

## What it covers

Three files whose directory names stress byte-exact handling:
- `dir\xff/a.py`, a non-UTF-8 byte. Its path is cited with `path_base64`
  `ZGly_y9hLnB5`.
- `café/main.py` in NFC (`63 61 66 c3 a9`).
- `café/main.py` in NFD (`63 61 66 65 cc 81`), canonically equivalent to the NFC
  name.

## Expected (SM06.0)

- The repository entity.
- Exactly three `source_group` entities, each contained by the repository:
  - `dir\u{FFFD}`, the `sanitize_text` result for the raw bytes;
  - `caf\u{E9}`;
  - `cafe\u{301}`.
- `source_group` is exhaustive. No file is at the root, so no root group exists.
- No contexts, and no entities of any other kind (`application`, `library`,
  `build_step`, `component`, `setting`, `datastore`, `channel`, `interface`,
  `external_endpoint`, `ingress`; all complete).
- No `references`, `imports`, `builds`, `packages` or `starts_after` relations
  (complete with no expectations).

The groups' owned paths and `legacy_area_key`s (`dir:` + base64url) keep the raw
bytes. Each file has exactly one owner, its own directory's group.

## Forbidden

- These source groups:
  - `dirÿ`, from a Latin-1 decode;
  - `dir\xff`, an escaped display form;
  - `dir`, which drops the invalid byte.
- Merging the NFC and NFD groups. Completeness with both expected rules this
  out, because each must match exactly one publication entity.

## Judgment calls

- **The name is lossy, the identity is raw.** The group name is the protocol's
  `sanitize_text` of the raw directory, whose `0xFF` becomes U+FFFD. Matching uses
  the name, but only the raw-byte path or ID can resolve the file.
- **The twins are directories.** Root files would share the `.` group and test
  nothing, so the NFC/NFD twins are directories (`café/main.py`) rather than root
  files (`café.py`). This gives two distinct groups.
- **The repository entity is named after the case.**

## Platform limits: materialized through Git objects

This case cannot be written to an APFS working tree. `mkdir` of `dir\xff` fails
with `EILSEQ`. Creating the NFD name after the NFC one fails with `EEXIST`. Both
failures were observed on this machine.

Tests therefore materialize it **through Git objects**, as the fixture README's
"Platform limits" section requires:
1. `git hash-object -w` for each blob;
2. `git update-index --add --cacheinfo 100644,<blob>,<raw path>` with the raw
   path bytes;
3. then commit.

A normalization-sensitive disk image is the README's alternative, and SM04
records its choice. Parser-unit tests over raw inventories, like
`graph_config.rs`'s `family_identity_preserves_raw_parent_bytes_and_inventory_order`,
complement the case but do not replace it.

**Consequence for SM04:** with this materialization the entries have no
working-tree files. The inventory reads working-tree content, and the legacy
inventory drops `ls-files --deleted` paths. So the SM04 inventory test must
either:
- admit and read these index entries from the committed blobs; or
- run this case on the disk image.

Otherwise the publication would hold no groups, and this oracle would fail
correctly.

## Not covered

Two distinct raw directories that sanitize to the same name
(for example `dir\xfe` and `dir\xff`) would give two groups that the oracle
cannot tell apart by `(kind, name, context, parent)`. They are deliberately left
out.

## Review (fresh)

A fresh review re-derived every fact from `files.json` and
`graph_config::discover`.

- **Confirmed (minor):** the README did not say how the case is materialized.
  It now says, as required: through Git objects, with the working-tree
  consequence stated for SM04.
- **Confirmed (minor):** `complete.families` was empty. The structure-tier
  families other than `contains` are now complete with no expectations.
- **Checked and kept:**
  - Each path's `area_key` is its first component (`dir\xff`, `café`, `café`),
    because none is a conventional root.
  - `discover` names a group with fewer than two slashes by its whole key, using
    `from_utf8_lossy`. That equals `sanitize_text` here, so the names are
    `dir\u{FFFD}`, NFC `café` and NFD `café`.
  - No root file exists, so `source_group` is complete with three groups.
  - A Latin-1, escaped or byte-dropping name stays forbidden. Completeness
    rules out a merge of the NFC and NFD twins.

## Review (consistency)

- **Confirmed (minor):** completeness of kinds was narrower than in the other
  declarations-scope cases. There is no manifest, so `build_step`, `component`,
  `setting`, `datastore`, `channel`, `interface`, `external_endpoint` and
  `ingress` are now complete with none.
