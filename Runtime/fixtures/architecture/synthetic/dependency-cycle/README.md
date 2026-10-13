# dependency-cycle

**Corpus:** none. Synthetic, self-written for SM03, no third-party content. The
repository is `files.json`.

**Scope:** `declarations`, ticket SM06.1.

## What it covers

An npm workspace root (`package.json`, `workspaces: ["packages/*"]`) with two
members that depend on each other with the `workspace:` protocol:
- `@cycle/alpha` depends on `@cycle/beta` (`workspace:*`);
- `@cycle/beta` depends on `@cycle/alpha` (`workspace:^`).

## Expected (SM06.1)

- One `npm` context with input `package.json`. `complete.contexts` is true.
- Two `library` entities, `@cycle/alpha` and `@cycle/beta`. Each occurs in the npm
  context and has no `contains` parent.
- Two `references` relations, one each way, with no conditions.
- Exhaustive: `application`, `library` and `build_step` (no scripts exist), and
  the `references` family.

The worker must terminate and the publication must validate. `references` may be
cyclic; only `contains` has to be a forest.

## Forbidden

- A `library` or `application` named `cycle-root`. The root only aggregates
  members, so it is a context.
- `contains` either way between the two packages. A dependency is not
  containment, and a cycle there would be invalid.
- `imports` alpha → beta and beta → alpha. The `require()` calls belong to the
  dependency lens (SM14), not the structure tier.

## Judgment calls

- **The root is a context only.** It has a `name` but no dependencies, scripts,
  `bin` or `main`. "Only aggregates members" therefore applies.
- **The members are libraries.** Each has `main` but no `bin` and no
  start or dev script.
- **`label` is not pinned.** The protocol's example label is `workspace:`, but a
  producer could keep the range (`workspace:*`). The oracle accepts any label.
- **`is_default` is `false`.** The fixture conventions make it `true` only for
  a Compose default context. It is not a match key.
- **The repository entity is named after the case.** Tests must materialize the
  case in a directory of that name, or match the single repository entity by kind.

## Not enumerated

- Source groups (`packages/alpha`, `packages/beta`) and their containment. This
  case is not about them, so `contains` is not listed as complete.

## Review (fresh)

A fresh review re-derived every fact from `files.json` against the fixture
README conventions and the PROTOCOL.md Architecture map v1 rules.

- **Confirmed (minor):** only alpha → beta was forbidden as `imports`. The
  mirror-image `require('@cycle/alpha')` in `packages/beta/index.js` was just as
  tempting, so beta → alpha is now forbidden too.
- **Clarified (minor):** the `is_default` note claimed false as a rule, which
  contradicts `excalidraw` (true). It is now marked as not asserted.
- **Checked and kept:**
  - The context input is the root `package.json` only.
  - The root is a context, not an entity, as in `excalidraw`.
  - The members are libraries: they have `main`, no `bin` and no scripts.
  - Both `references` follow the frozen direction (declaring manifest owner →
    referenced), come from `dependencies` (no `build_scope` condition), and
    carry no context, as in `excalidraw`.
  - No `parent`, because the repository may contain only source groups.

## Review (consistency)

- **Resolved:** the `is_default` disagreement with `excalidraw` is settled by
  the fixture convention (`true` only for a Compose default context);
  `excalidraw` now records `false` too.
- **Confirmed (minor):** completeness covered only `references`, while the other
  declarations-scope cases claim every structure family and every kind no
  SM06.1 rule can produce. `imports` (no structure-tier imports, plan SM06.0),
  `builds`, `packages` and `starts_after`, and the kinds `component`,
  `setting`, `datastore`, `channel`, `interface`, `external_endpoint` and
  `ingress`, are now complete with none. The explicit `imports` prohibitions
  stay as documentation.
