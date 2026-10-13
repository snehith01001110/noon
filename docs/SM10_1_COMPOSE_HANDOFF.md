# SM10.1 — Compose contexts, symbolic interpolation and the technology catalog — October 13, 2026

**Result:** the FastAPI map opens on its default Compose context.
- **Services:** six, as `compose.yml` merged with `compose.override.yml` declares
  them. Catalog technology appears only for exact images (PostgreSQL, Traefik,
  Adminer, Mailpit); `backend` shows its reference. Published ports appear as
  ingress markers.
- **Endpoints:** configured endpoints resolve only to services of the same
  context on a shared network.
- **Ordering:** `depends_on` is ordering only, in the dependency lens.
- **Separate contexts:** `compose.deploy.yml` is its own context in the context
  menu, and so is each profile.

**Ticket:** [execution plan §SM10.1](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

**Model:** Claude Opus 5.5 / xhigh, Ultracode off. This matches the plan's Opus
high+ tag.

## Source

- **`Runtime/src/architecture/yaml.rs`** (new): a bounded tree built from the
  `yaml-rust2` 0.13.0 event parser.
  - **Pinning:** the crate is pinned `=`, with default features off. Its notices
    are in [RELEASE_PACKAGING.md](RELEASE_PACKAGING.md).
  - **What it reads:** the first document only, with byte offsets. The parser's
    marker counts characters, so offsets are converted. Duplicate keys keep the
    first value and are reported. YAML merge keys (`<<`) are applied. Tags are
    kept as text and never resolved.
  - **Rejections:** input over 1 MiB; nesting deeper than 64, with alias copies
    counted; more than 200,000 nodes; more than 50,000 nodes or 4 MiB of text
    copied for anchors and aliases (the alias-bomb bounds).
  - **Linear work:** repeated keys and merge keys are found through hash sets.
    Byte offsets come from a YAML line table (`\r\n`, `\r`, `\n`) plus the
    character column, with each line's ASCII flag computed once.
- **`Runtime/src/architecture/catalog.rs`** (new, catalog version 1):
  - Exact image repository → `{id, label, basis}` plus kind.
  - Docker Hub normalization: `docker.io/`, `library/`, then the tag and digest
    are stripped.
  - Symbolic or unlisted references get no technology.
- **`Runtime/src/architecture/compose.rs`** (new, adapter `compose` v1):
  - Contexts per directory: the default file plus its override, or any other
    Compose file on its own, and one context per profile.
  - The merge subset and the services, ingress and ordering are as above.
  - Endpoint resolution:
    - It masks interpolation and finds a literal host (URL, `host:port`, or a
      bare value under an address-like variable name).
    - It matches service names, `container_name` and network aliases on
      networks the consumer shares.
    - One match gives a `configured_endpoint`, labelled with the variable name
      and with the scheme as protocol. When the override replaced the value, the
      proof also cites the replaced declaration.
    - Several matches give an `ambiguous_host` note. An interpolated host gives
      an `unresolved_destination` note.
  - `env_file`, `.env` and every value stay unread or unpublished.
  - Budget order: contexts and services, then ingress, ordering and endpoints.
- **`packages.rs` Builder:** gains `relation_with`, which takes ordered proof
  steps and a placement (context, label, protocol). It also gains `add_proof`,
  `update`, `occurrence_under`, and a public `new`.
- **Full tier (`worker.rs`, `files.rs`, `jobs.rs`):**
  - **Worker:** writes the structure tier and its line, then `full_publication`:
    every structure record plus the Compose declarations. If those would make it
    invalid, exceed a decode limit or overflow the budget, it falls back to the
    structure records with a note. It writes this as
    `.<gen>.<run>.full.pending` and prints the full line.
  - **Runtime verification:** an optional second line must come from the same
    capture (same HEAD, index and `input_fingerprint`), carry the full staging
    name and match its checksum.
  - **Outcomes:**
    - A worker that dies between the two lines publishes the structure tier
      only.
    - A full line that does not verify fails the run.
    - Both tiers are promoted and retained.
  - **Test hook:** debug hook `structure-only`.
- **App:**
  - The entity inspector's "What it is" shows the catalog match and its basis
    ("PostgreSQL, matched by image repository postgres"), or the uncatalogued
    reference.
  - The client already defaults to the full tier, and the map header's context
    menu lists every context.
- **Docs:**
  - [PROTOCOL.md](PROTOCOL.md): the full-tier worker output and verification,
    and the Compose adapter rules.
  - Fixture README: the catalog IDs are now real.

## Checks

| Check | Result |
| --- | --- |
| `scripts/run_architecture_oracles.py --ticket SM10.1 --corpus …` | 17 pass, 1 skip (APFS `raw-paths`). Every SM10.1 fact is present, forbidden facts are absent, and completeness holds for the four synthetic Compose cases and `fastapi-deploy` |
| Rust `cargo test` | 222 passed at `b76ef88`; 225 after the review repairs. clippy `-D warnings` and fmt clean |
| New Rust tests | YAML: offsets, alias bomb, depth, size, invalid input, merge keys, tags. Catalog: exact repositories. Compose: names, symbolic addresses, line spans. Worker: merges, `!reset`, long ports, profiles, shared networks, inline and `.env` secrets absent, hostile files (alias bomb, template, oversize, malformed services and entries, an override that is not read), one default, ambiguous aliases, self-references, budget order |
| `scripts/test_architecture_worker.py` | 8 OK. Updated for two tiers. New: the worker dies after the structure tier → only that tier is published; the full tier stays at generation 1; two live sessions keep running |
| `scripts/test_architecture_protocol.py` | 6 OK. The full tier reassembles and re-hashes under the Python reference |
| Swift validator (`ATLAS_ARCH_DIFF_DIR`) over all 34 dumped publications (17 structure, 17 full) | 34 `valid` |
| Core `swift test` | 202 passed. New: `runtimeComposeTierGivesTheSixServiceOverview` on the real runtime output (`fastapi-compose.full.json`) |
| `scripts/test_architecture_projection.sh` | 516 files identical across processes |
| `scripts/test_architecture_map.sh` | PASS |
| Private Debug build (`build/SM08/DerivedData`) | `BUILD SUCCEEDED`, codesign OK. Not launched |

The pass criteria are all met:
- **Oracle facts:** all present, and forbidden facts are absent.
- **`compose.deploy.yml`:** a separate context.
- **Malformed and templated inputs:** withhold only the affected claim. An
  unreadable file withholds its context; a malformed service, entry or
  non-literal image withholds only that.
- **Redaction:** holds for inline and `.env` values; no value is ever copied.
- **Alias bomb:** rejected.

## Review

One light fresh review of `b76ef88` found one blocker and two majors, all in
the YAML layer. It confirmed:
- no panic paths on hostile input;
- correct fallback;
- no secret leaks (inline, `.env`, references, labels or notes);
- endpoint, ordering and catalog semantics;
- the two-line job verification, crash between tiers, sweeps and restore;
- determinism.

1. **Blocker: alias copies were charged by nodes, not bytes.**
   - Effect: a small file aliasing one large scalar thousands of times could
     allocate tens of GB. The reviewer measured 1.2 GB for 2,000 aliases of a
     600 KB scalar.
   - Repair: every node carries its scalar byte total. Anchors and aliases are
     charged by bytes too, capped at 4 MiB.
   - Test: `large_aliased_text_and_many_keys_stay_bounded`.
2. **Major: duplicate-key detection was quadratic** (5.6 s for a 99,000-key
   mapping), and so was `merge_keys`.
   - Effect: about 21 such files could time out the run and lose both tiers.
   - Repair: each mapping keeps a set of its keys, and `merge_keys` uses one too.
   - Same pass, in my own code:
     - The per-line ASCII check rescanned long lines; it is now precomputed.
     - The `depends_on` key lookup was quadratic; it now uses the key node.
     - `depends_on` and networks are capped at 512 and 64, aliases at 64.
     - Ordering looks services up in a set.
   - Result: an 80,000-key mapping now parses in a fraction of a second.
3. **Major: citations after non-ASCII block scalars named the wrong line.**
   yaml-rust2 counts block-scalar content in bytes. Offsets now come from the
   exact line plus the column.
   - Tests: `offsets_survive_non_ascii_block_scalars_and_line_breaks`, and
     `compose_lookup_order_default_claim_and_citations` for evidence after an
     `é` block.

The reviewer also noted three items below major, all fixed:
- The default context goes to the first directory with a default file, even an
  unreadable one.
- Compose's own lookup order is used: `docker-compose.yml` before `.yaml`, and
  any of the four override names.
- Host lists (comma or whitespace) give no arrow.

**Confirmation** (`2b6a8db`): **PASS, no blockers or majors.**
- The alias bombs are rejected in under 2 ms, at about 7 MB peak.
- In release, 99,000 keys parse in 37 ms, and `full_publication` over 25
  hostile files takes 458 ms.
- Citations after the `é` block land on the exact lines.
- A fuzz of 300,000 snippets found no panic or out-of-bounds offset.

After the repairs:
- Rust 225; clippy clean.
- Oracles: 17 pass, 1 skip.
- The Swift validator accepts all 34 new dumps.
- The FastAPI fixture is record-identical (only the oracle run's project ID
  differs).

## Limits

- **Progressive display:** the full tier is written right after the structure
  tier in the same run. The runtime still reads both lines after the worker
  exits, so the view does not yet show structure while full runs. That matters
  once SM11 adds slower analysis.
- **Host lists:** values with several hosts (`a:1,b:2`) are not resolved.
- **Timeouts:** a run that reaches the 120 s deadline still loses both tiers,
  because the runtime reads the status lines when the worker exits. With linear
  parsing, the full tier costs about as much as the structure tier.
- **`extends` and `include`:** not followed, and noted.
- **Other merge semantics:** Compose merge rules beyond the subset above (for
  example `ports` by key, or `labels`) wait for SM10.2.
- **Templates:** a template that still parses as YAML keeps its literal claims.
  A non-literal image is noted and withheld.
- **User acceptance:** the map on FastAPI is pending (Checkpoint A).
