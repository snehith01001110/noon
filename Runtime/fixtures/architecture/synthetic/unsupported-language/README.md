# unsupported-language

**Corpus:** none. Synthetic, self-written for SM03, no third-party content. The
repository is `files.json`.

**Scope:** `full`, ticket SM06.0.

## What it covers

A Haskell project under `hello/`:
- a Cabal file with a `library` stanza and an `executable hello` stanza;
- `app/Main.hs`, which imports `Parser`;
- `src/Parser.hs`.

No adapter reads Cabal or Haskell.

## Expected (SM06.0)

- The repository entity.
- One `source_group`, `hello`, contained by the repository. Every path's
  `area_key` is `hello`, because no conventional root is the first component.
  `.hs` is not a source extension in `discover`, so no further boundaries form.
- A coverage note `unsupported_construct` on the repository, explaining that no
  adapter applies.
- No contexts.
- Exhaustive kinds: every kind except `repository`. Only the one `source_group`
  exists.
- Exhaustive families: every family except `contains`. None appears.

## Forbidden

- These entities:
  - an `application` named `hello`, from the `executable` stanza;
  - a `library` named `hello`, from the `library` stanza;
  - a `component` named `Parser`.
- Any outgoing `imports`, `references` or `calls` from the group.

## Judgment calls

- **The note code is `unsupported_construct`.** The protocol has no dedicated
  "unsupported language" code, and `unsupported_construct` is the closest listed
  example. A producer may add more notes. The coverage record's `status` should be
  `unsupported` or `partial`; the oracle does not match on status.
- **The note is on the repository.** It sits there rather than on the group
  because the unsupported input is repository-wide.
- **The citation is a stand-in.** It is the `executable hello` line, the
  declaration that a Cabal adapter would read.
- **The forbidden relation's target is `"*"`.** That is stronger than a
  `{name: "Parser"}` pattern, which the checker now also accepts. The complete
  families already rule these relations out; the explicit fact names the
  tempting Haskell import.
- **The repository entity is named after the case.**

## Not enumerated

The `contains` relation from the repository to the group.

## Review (fresh)

A fresh review re-derived every fact from `files.json` and
`graph_config::discover`.

- **Confirmed (minor):** completeness listed only some kinds and families. A
  Haskell-only repository with no adapter can prove nothing beyond the
  repository, its group and their `contains`. Every other kind and family is now
  complete. That rules out, for example:
  - a `setting` or `external_endpoint` guessed from the Cabal fields;
  - `references` from `build-depends: base, hello`.
- **Confirmed (minor):** the README said the checker crashes on a pattern
  endpoint. The checker now accepts patterns, so the stale claim is removed.
- **Checked and kept:**
  - Every path's `area_key` is `hello`. The `src` boundary rule needs `src` at
    a component that `hello/src/Parser.hs` does not reach.
  - `.hs` is not a source extension, so no further boundary forms.
  - There is no root file, so `hello` is the only group.
- **Unresolved, reported:** no convention settles the code for "no adapter
  applies". `unsupported_construct` is the closest protocol example. It is kept
  as the case's one positive coverage claim, but SM06.0 may settle a dedicated
  code. If so, it should update this note in the same change.
