# SM14.4 — the dependency lens: handoff

**Result:** the full tier now has `imports` relations for JavaScript and
TypeScript, from the existing web resolution. The dependency lens draws them
between packages, source groups and route components. On the corpus:

| Repository | `imports` relations |
| --- | --- |
| excalidraw | 290 (26 package pairs at the top level) |
| taxonomy | 72 |
| FastAPI frontend | 46 |
| node-express-realworld | 13 |

This completes SM14 (Next.js, Express/Fastify, same-origin calls, the
dependency lens). Model: Claude Opus 5.5 / xhigh (session metadata), matching
the plan's Opus 5.5 / high tag.

## Runtime

**`web_imports` adapter** (`architecture/webimports.rs`, VERSION 1, last in the
full-tier chain):
- **Owners:** each file's owner, by the ownership rule, among every entity
  published so far.
- **Analysis:** runs the `js_index` analyzer over the inventory's kept web
  sources, then joins resolved imports by owner pair.
- **Relations:** one per pair of different owners. The proof cites up to 16
  statements (the specifier's line, found with the analyzer's
  JavaScript line terminators); `evidence_count` counts them all.
- **Code imports only:** `import`, `type_import`, `commonjs_require` and
  `html_script`.
- **Notes:** everything withheld, counted by code with the resolution's own
  message.

**The resolver's architecture mode** (`Resolver::with_project_references`,
`Analyzer::for_architecture`). Opt-in, so the dependency graph keeps its
documented subset and settings unchanged:
- **Solution-style `tsconfig.json`:** a file outside the nearest config's scope
  uses the one referenced project that includes it, as TypeScript 3.9+ does.
  References are not inherited through `extends`; two including projects are
  ambiguous.
- **`compilerOptions.plugins` is ignored:** editor-only language-service
  plugins. Next.js adds one to every project.
- **Several `*` in one `include`/`exclude` segment:** `**/*.test.*`.
- **Extension search for dotted names:** `./tag.controller` →
  `tag.controller.ts`, after the exact file.
- **No machine-speed budgets:** the 3 s scan and 100 ms file budgets become
  60 s and 5 s safety limits. The byte, record, node and work budgets decide
  instead.

**Inventory:**
- Adapters receive declarations first (now every `tsconfig*`/`jsconfig*`
  JSON), then source code, then everything else.
- In excalidraw, fonts and images had used up the 25 MiB before
  `packages/tsconfig.base.json` and many sources were reached.

**What each change fixed on the corpus:**
- taxonomy: 0 → 72 (the Next.js plugin).
- FastAPI frontend: 1 → 46 (project references).
- node-express-realworld: 0 → 13 (solution style and dotted names).
- excalidraw: 53 → 290 (the base config kept, and `**/*.test.*`).

## Oracle facts

- **How they were written:** each fact was checked against its cited lines and
  against the configuration that resolves them.
- **Selection:** the candidate list came from the extractor's output, which
  the fixture README's rule ("never from extractor output") does not allow.
  The review should check the facts against source independently.
- **node-express-realworld:** all 13 relations, so `imports` stays complete.
  - An enumeration of the import statements, done without the extractor,
    agrees.
  - One true import is a deferred expectation: `src/tests/prisma-mock.ts` is in
    neither referenced project's scope.
- **synthetic/express-fastify:** the Fastify app's two plugin imports, and the
  family stays complete. Express's extensionless `require`s are withheld by the
  CommonJS subset.
- **taxonomy:** eight key relations (route handlers and pages to `lib` and
  `components`, `lib` → `config`). `imports` is no longer complete.
- **excalidraw-imports** (new, full scope, same checkout):
  - ten relations across the packages: the app to the editor, common, element
    and scripts; element ↔ common; element → math; math → common; the editor's
    components → common; one example to the other;
  - forbidden: dev-docs' import of the published package.
  - The `excalidraw` case keeps the declaration tier.

## Checks

- Rust 272 (after the repairs), with tests for owners, citations and several-star globs; clippy
  and fmt clean.
- Oracles at SM14.4: 21 pass, 1 skipped (APFS). Citations: 22 cases OK.
- The Swift validator accepts 42/42 dumps.
- Core 207, including the new dependency-lens test on the runtime's FastAPI
  output.
- The projection check (516 files) and the fixture generator check.
- Live suites: worker, protocol, determinism and refresh pass. Task context passes, with its opt-in pre-SM12 migration test skipped (it needs `ATLAS_PRE_CONTEXT_RUNTIME`).

## Limits

- **Test files** that a package config excludes resolve with no
  configuration. Their extensionless imports stay unresolved (excalidraw:
  about 550).
- **Version ranges such as `"*"`** on workspace packages are not resolved;
  manifest `references` still record them.
- **Focus scenes:** an import between the focused system's own root files and
  its children is internal and not drawn (for example `excalidraw-app/App.tsx`
  importing `./components`). Imports between children are drawn.
- **Python, Swift, Rust and Go imports:** SM15 adds the Swift and Rust lens.
  Python and Go imports are not in the map yet.

## Review

One light fresh review of `311249e` found one major, reproduced end to end:

**A referenced project with no `include` or `files` applied to every file in
the repository.** A root script could resolve that project's `@/*` alias, and
the result was a false `imports` relation.
- **The rule:** TypeScript's default `**/*` is relative to the configuration's
  own directory.
- **The fix:** `applicable` now limits the default scope to the directory of
  the configuration that sets it, the leaf of the `extends` chain. The nearest
  configuration always contains the source, so the dependency graph is
  unchanged.
- **Test:** a new resolver test fails without the fix and passes with it.

**Notes also addressed:**
- **A tracked `.env` whose content was not kept** (the new keep order makes
  this more likely) now counts as possibly setting any variable for the
  Python settings check.
- **The fallback** for a publication over a limit now leaves out the imports
  first, then the code level, then deployments.
- **Imports notes** are filtered before the 32-note cap. The time-limit note
  now states the architecture limits.

**Noted and kept:**
- **Hostile scope globs and huge workspaces** can take about 10 s on release
  before the 2M resolution budget binds. That is deterministic, and about 5×
  under the 60 s safety limit.
- **Bare third-party imports** in big workspaces spend the resolution budget,
  which limits coverage but makes no false claims.

**The reviewer confirmed:**
- the dependency graph's resolver path is unchanged;
- ownership matches PROTOCOL;
- citations under every JavaScript line terminator;
- the `evidence_count` override;
- determinism;
- spot-checked oracle facts in excalidraw and taxonomy;
- node-express-realworld's completeness, by its own grep.

**After the repairs:**
- Rust 272, clippy clean.
- Oracles at SM14.4: 21 pass, 1 skipped.
- The Swift validator accepts 42/42 dumps.
- The FastAPI output is unchanged apart from its project ID.
- The worker suite.

**Confirmation** (`02ddd26`, fresh release build, probes rerun): **PASS, no
majors.**
- **The original layout:** no relation; the import is counted as unresolved.
  With `include`: no relation. With a base config and no `include`: no
  relation.
- **A same-directory referenced config with no `include`:** still resolves
  the root script, which is correct TypeScript behaviour.
- **The rest:** the dependency graph is unchanged. The `.env`, fallback and
  note repairs are fine.
- **Oracles on the release build:** 21 pass, 1 skipped.
