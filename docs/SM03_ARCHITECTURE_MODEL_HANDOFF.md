# SM03 — architecture fact model, codecs, protocol document and slice oracle — October 12, 2026

Result: Rust and Swift share one versioned fact model, `architecture_map_v1`, with
strict decoding, validation, canonical bytes and the publication hashes. The
contract is in [PROTOCOL.md](PROTOCOL.md) ("Architecture map v1"), and
hand-reviewed oracle fixtures cover the Checkpoint A slice. Runtime behavior does
not change: the runtime neither advertises nor serves the capability until SM05.
Ticket: [execution plan §SM03](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

Model: session metadata reports Claude Opus 5.5. `/effort` reported high, and the
user later raised it to xhigh and turned Ultracode off. Both match the plan's
Opus 5.5 / high+ tag.

## Contract

The draft contract was revised **before** any code, after a fresh three-lens design
review covering downstream consumers, semantic expressiveness, and determinism and
parity.

**Records and relations:**
- Entities and relations carry ordered `proof` steps. Evidence is a pure location.
- Entities can be homed in a context, with `context_mismatch` rules. Occurrences
  place entities within contexts.
- The direction table for the 17 families is frozen, including the new `launches`
  and `binds`.
- Conditions form a conjunction, with grammars per kind.
- Ownership resolves ties (longest path, then declared kinds, then smallest ID),
  and `legacy_area_key` keeps only `dir:` and `module-family:` keys.

**Methods:**
- `records`: paged at 768 KiB, with a cursor bound to its publication.
- `children`: returns both directions plus the boundary entities.
- `evidence`: on the inspection lane, with descriptor-relative reads and excerpt
  redaction.

**Validation:** a normative precedence fixes which code every malformed document
reports, the same in both languages:
- visiting order;
- a lexical stage over bytes;
- the typed walk, which reports the smallest unknown key first;
- grammar, array, structure, derived-ID and hash stages.

**Redaction** is a byte-level scan with exact delimiters:
- URL userinfo, skipping `${…}` spans;
- sensitive query values;
- credential fields.

`sanitize_text` and `redact` are the producer helpers.

**Deviation from the ticket text.** The ticket says to decode with serde
`deny_unknown_fields`. Rust instead walks a `serde_json::Value` by hand, after its
own lexical pass, for two reasons:
- serde_json's derived structs accept positional arrays: `"profile":["default",1]`
  decodes, and its recomputed hashes still match.
- serde reports errors in document order, which Swift's dictionaries cannot
  reproduce.

The ticket's `read` signature was also superseded: `read` returns both tier
headers plus the job, and `records` pages the content.

## Source

**Rust, `Runtime/src/architecture/`** (`#[cfg_attr(not(test), allow(dead_code))]`
until SM04):

| File | Contents |
| --- | --- |
| `lexical.rs` | An iterative byte-level stage 2: BOM, NUL, UTF-8, depth 16, an 8M-token cap, strict integers, `null`, duplicate keys by bytes. |
| `decode.rs` | Envelope and typed walk. |
| `model.rs` | Record types and limits. |
| `text.rs` | Identifier, path, text and redaction grammar, plus `sanitize_text` and `redact`. |
| `canonical.rs` | Hand-written canonical writer, derived IDs `H(tag, …)` and both hashes. |
| `validate.rs` | Stages 5–9, `owner`, and the tests. |

**Swift, `Core/Sources/AtlasCore/`:**

| File | Contents |
| --- | --- |
| `ArchitectureJSON.swift` | A byte-level parser that builds a tree keyed by raw bytes. Foundation is not used: it accepts `1.0` as an integer and accepts a BOM, and `String` equality is canonical equivalence. Also the canonical writer, base64url and SHA-256. |
| `ArchitectureProtocol.swift` | Public model, typed walk, and grammar and redaction helpers. |
| `ArchitectureValidation.swift` | Canonical form and stages 5–9: a line-for-line port. |

**Vectors and fixtures:**
- `scripts/architecture_vectors.py` is an independent Python reference. It
  computes canonical bytes, derived IDs and hashes from the spec, and writes
  `Runtime/fixtures/architecture/vectors/`: 129 vectors, each a valid publication
  or one with a single defect, together covering every rejection code.
  `--check` is in `scripts/verify.sh`.
- `Runtime/fixtures/architecture/README.md` defines the oracle schema
  (`atlas.architecture-oracle` v1), matching, completeness and its reach, naming
  conventions, and the synthetic repository format.
- `scripts/check_architecture_oracles.py` checks:
  - shape, keys and vocabularies;
  - with `--corpus`, every citation against the pinned commit through `git show`.

  Shape mode is in `verify.sh`.
- Oracle cases:
  - `fastapi-default` and `fastapi-deploy`;
  - `ripgrep` and `atlas`;
  - `taxonomy`, `node-express-realworld` and `excalidraw` (declarations only);
  - 11 synthetic cases under `synthetic/`.
- The TypeScript corpus was cloned shallow and pinned in the research workspace's
  `corpus-manifest.json`, with licenses.

## Checks

| Check | Result |
| --- | --- |
| `cargo test` | 171 passed before the repairs. After them, the 14 architecture tests pass; the repairs touched only `architecture/`. |
| `cargo clippy --all-targets -D warnings`, `cargo fmt --check` | Clean |
| `swift test` (Core) | 168 passed before the repairs. After them, the 9 architecture tests pass; the repairs touched only the `Architecture*` files. |
| Shared vectors | 129/129 in both languages. Each rejection message was read to confirm it fires for its intended reason; one vector was corrected. |
| Differential run | 8,000 random multi-defect documents. Half were re-canonicalized so they reach stages 6–9. Rust and Swift returned identical codes for all of them, both before and after the repairs. |
| Oracle checker with `--corpus` | All cases OK. Every citation matches its pinned blob. |

## Review

The user asked for a lighter review partway through, so the process changed.

**Oracle fixtures:**
- Nine authoring agents wrote the cases.
- A fresh reviewer re-derived the facts of four cases from source and fixed them:
  `fastapi-deploy`, `ripgrep`, `taxonomy` and synthetic batch B. Five other
  reviews timed out against the API. Of those, `node-express-realworld`
  completed its fixes before it was stopped.
- A cross-case consistency critic fixed 11 inconsistencies across all 18 cases.
  These covered SwiftPM product entities, the `elsewhere` marker,
  `technology: null`, catalog IDs, package kinds, root workspace scripts,
  `is_default` and unresolved addresses.
- **Not done:** an individual fresh source review of `fastapi-default`, `atlas`,
  `excalidraw` and synthetic batch A. Each extractor ticket checks its own oracle
  facts against source when it lands.

**Code and contract:** one fresh reviewer, limited to blockers and majors. It
found no blockers and three majors, all repaired in `d9891b8`:
1. **Quoted credentials.** JSON-quoted credentials (`"password": "x"`) and
   `${X}literal` values passed the check and `redact()`. Fixed in the scanner,
   the spec and five new vectors.
2. **Quadratic containment.** The containment coverage check re-decoded base64
   paths in a quadratic loop: 15 s for a 1.9 MB document in a Rust release
   build, and minutes in Swift. Each container is now decoded once and checked
   with a prefix lookup, and Swift base64 is table-driven. Perf tests were added
   in both languages.
3. **`children` ancestry.** `children` followed `contains` only, which
   contradicted occurrence parentage. A shared "Context scope" now defines scene
   scope and parentage for `children` and SM07.

Reviewer probes: 15 differential documents, with identical codes in both
languages.

**Confirmation pass** (the same reviewer, short). Repairs 2 and 3 were
confirmed: the 1.9 MB case now takes 0.08 s in a Rust release build, against
14.9 s before. It found one regression in repair 1. Exempting "one closed
`${…}` span" also exempted committed defaults such as
`${POSTGRES_PASSWORD:-changethis}`. It also noted two smaller problems: `covered`
was quadratic on paths with thousands of `/`, and `children` could disagree with
scene parentage.

All three were fixed:
- Only `${NAME}`, `${NAME:?message}` and `${NAME?message}` are exempt.
  Default and alternate literals are checked in turn, and `redact` writes
  `${NAME:-<redacted>}`.
- Coverage uses a length-and-prefix-hash index, so each query is one pass over
  the file.
- `children` follows the scene parent.

Afterwards, Rust and Swift returned the same code for every one of 9,515
documents: the 8,000-document differential corpus, the reviewer's 1,500-label
redaction fuzz, and 15 probes.

**Notes for later tickets:**
- SM07 should precompute an ownership index; `owner()` decodes paths on each call.
- SM07's overview relies on the new context scope to show FastAPI's six services
  without packages that occur only in workspace contexts.

## Limits

- The oracle fixtures are expectations only. No extractor exists yet; SM06, SM10,
  SM11 and SM14–SM16 test against them.
- **Redaction is a heuristic.** Still accepted:
  - `Authorization: Bearer <token>` (no credential key);
  - `--password <value>` (a space instead of `=` or `:`);
  - `Pwd=<value>` (`pwd` is sensitive only as a query name);
  - an unclosed `${` that swallows the rest of the text.

  SM06.1 is the first ticket that writes command text into `detail`. It must
  extend the rule for these forms, or keep commands out of text, before shipping.
- `FastAPI.frontend()` semantics in the pinned fastapi 0.141.1 could not be
  checked offline. The serving claim rests on the call site.
- The synthetic `raw-paths` case cannot be written to APFS. SM04 materializes it
  through Git objects; see the fixture README, "Platform limits".
- No app build was needed: no app target changed, and Core was built by
  `swift test`. No app launch, push or publication.
