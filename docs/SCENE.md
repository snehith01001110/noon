# The map's publication, for other readers

Noon's systems map is published as one JSON document per project and
generation, `atlas.architecture-publication`. This page is the contract for a
reader that isn't Noon (an export, a web viewer, a script). The records and
every rule are in [PROTOCOL.md](PROTOCOL.md), "Architecture map v1"; the shape
is in [architecture-publication.schema.json](architecture-publication.schema.json).

## What a reader can rely on

- **Canonical bytes.** UTF-8 JSON with object keys sorted by their bytes, no
  whitespace, integers in shortest form (0 to 2^53 − 1), no `null`, no
  floats, strings escaping only `"`, `\` and bytes below 0x20 (`\u00XX`).
  Arrays of records are sorted by `id`.
- **Hashes.** `publication_id` is `sha256:` of the canonical bytes without
  the envelope (`project_id`, `generation`, `input_fingerprint`,
  `publication_id`). `semantic_revision` hashes only what the map means, so two
  generations with the same meaning share it (PROTOCOL, "Versioning").
- **Derived ids.** Relations, evidence, coverage and occurrences have ids
  derived from their fields (`H(tag, fields…)`, PROTOCOL), so they are stable
  across generations.
- **Paths.** Repository-relative raw bytes, as unpadded base64url; `""` is the
  repository root.

## Versions

- **Version 1** is closed: an unknown field or enumeration value makes the
  whole document invalid.
- **Version 2** (EN2) is open. A newer writer may add fields anywhere, and
  values to the open enumerations (entity `kind`, relation `family`, condition
  `kind`, context `kind`, coverage `status`, technology `basis.kind`). A
  version 2 reader keeps both and counts them in the hashes. Every key of a
  version 2 document is a lowercase identifier, and each record, unknown
  fields included, is at most 256 KiB, as is everything outside the six
  record arrays. To read version 2 as Noon does:
  1. Check the hashes over the document's own tree (unknown fields
     included), not over the fields you know.
  2. Treat an unknown value as "something else": never as `repository`,
     `source_group` or `contains`, and exempt it from rules about specific
     values.
  3. Show an unknown value by its text.
  4. Compute derived ids from the fields this version lists only.
- `tier` stays closed, and a document of a version above 2 is
  `unsupported_schema`.
- Noon itself still writes version 1. The test vectors
  (`Runtime/fixtures/architecture/vectors/`, made by
  `scripts/architecture_vectors.py`) include version 2 documents both of
  Noon's decoders read, and the ways one fails.
