# excalidraw — yarn workspace declarations

- **Corpus:** `excalidraw` (excalidraw/excalidraw), commit
  `541653c7c9d587d463a47daacff9fb30e45a52e7`, MIT (`LICENSE`).
- **Scope:** `declarations`, ticket SM06.1 (plus the SM06.0 repository entity).
  Written from source review of the pinned tree. Generated JSON only locates the
  cited lines.

## Expected

**Context (1).** `npm-workspace`: kind `npm`, inputs `["package.json"]`, no
profiles, `is_default: false`. It comes from the root `workspaces` globs (`package.json:5-9`) under
`packageManager: yarn@1.22.22`. The globs expand against the pinned tree as
follows:
- `excalidraw-app` is a literal directory.
- `packages/*` matches common, element, excalidraw, fractional-indexing,
  laser-pointer, math and utils. `packages/eslintrc.base.json` and
  `packages/tsconfig.base.json` are files, not package directories.
- `examples/*` matches with-nextjs and with-script-in-browser.

**Entities (97).**
- `repository` `excalidraw` (SM06.0).
- 10 workspace members, each with `occurs_in: [npm-workspace]` and cited by its
  `name` line:
  - **application:** `excalidraw-app`, `with-nextjs`, `with-script-in-browser`;
  - **library:** `@excalidraw/common`, `@excalidraw/element`,
    `@excalidraw/excalidraw`, `@excalidraw/fractional-indexing`,
    `@excalidraw/laser-pointer`, `@excalidraw/math`, `@excalidraw/utils`.
- `docs` (`dev-docs/package.json`), an **application** outside the workspace,
  with no occurrence in `npm-workspace`.
- 85 `build_step` entities named `script <name>`, each `scripted_build_unresolved`:
  - 40 root scripts, homed in `npm-workspace` with no parent;
  - 45 member and docs scripts (excalidraw-app 9, the seven libraries 2 each,
    with-nextjs 7, with-script-in-browser 5, docs 10), parented under their package.

**Relations (10 `references`, conditions empty).**
- element → common, math, fractional-indexing;
- excalidraw → common, element, laser-pointer, math;
- math → common;
- utils → laser-pointer;
- with-script-in-browser → excalidraw.

Each relation cites the dependency line and the target's `version` line.

**Complete:**
- `contexts: true`;
- kinds `application`, `library`, `build_step`, plus `component`, `setting`,
  `datastore`, `channel`, `interface`, `external_endpoint` and `ingress`, which
  have no expectations;
- families `references`, plus `imports`, `builds`, `packages`, `starts_after`,
  `routes`, `calls` and `configured_endpoint`, which have no expectations, so
  none of them may appear.

**Forbidden:** 12 entities, 8 relations and 4 text values. See expected.json for
the reason and citation of each.

## Judgment calls

1. **Root is a context only.** `excalidraw-monorepo` is private. It has no
   main/module/exports/bin/files and no runtime `dependencies`, only
   devDependencies and scripts that delegate to members. It aggregates members, so
   it is the `npm` context and not an entity. Both `application` and `library`
   under that name are forbidden.
2. **Root scripts are homed in the npm context.** The root manifest that
   declares them is the context's input and has no package entity. Homing them
   keeps `script build` at the root apart from each member's `script build`.
   Member scripts are unhomed and parented through `contains`.
3. **When a version-range dependency on a member counts as local.** Under yarn 1,
   a dependency on a member's name links that member when the member's declared
   `version` satisfies the range.
   - Every exact pin here equals the member's version (0.18.0, 3.3.0, 1.3.1).
   - `"*"` (with-script-in-browser → `@excalidraw/excalidraw`) is satisfied by
     0.18.0, so it counts.
   - A dependency from a package that is **not** a member never counts, even
     with a matching exact version: `docs` → `@excalidraw/excalidraw` 0.18.0
     resolves from the registry through `dev-docs/yarn.lock`.
   - No `workspace:` protocol is used anywhere.
   - No relation label is asserted (absent means any).
4. **Runnability.** The rule is a start/dev script plus an app framework in
   `dependencies`, on a package with no main/exports:
   - `excalidraw-app` and `with-script-in-browser` qualify through react/react-dom;
   - `with-nextjs` through `next`;
   - `docs` through `@docusaurus/core`.

   The libraries declare main/module/exports and no start/dev script.
   `@excalidraw/excalidraw` has react only as a `peerDependency`. Names and
   descriptions play no part, in either direction.
5. **with-nextjs is a member despite its own `examples/with-nextjs/yarn.lock`.**
   Membership comes from the root globs. A stray member lockfile creates no
   separate context.
6. **Packages have no `parent`.** The repository may contain only source groups.
   Source groups are not enumerated, and declared packages take ownership
   precedence over them.
7. **No `occurs_in` on build steps.** It is not asserted for member scripts. This
   is open: an occurrence in `npm-workspace` is neither required nor forbidden.
8. **The script count is over 80 if the root is included.** 40 root and 45
   member/docs scripts make 85. "Under 80" was read as applying to member scripts
   (45), so all are enumerated and `build_step` is complete.
9. **The four `.env` values in `forbidden.text`** are the Firebase apiKeys and the
   collaboration WebSocket URLs from the tracked `.env.development` and
   `.env.production`. `.env` values are never facts.

## Not enumerated

- Source groups.
- Source imports belong to the full tier. The structure tier holds no `imports`
  (plan SM06.0), so the family is complete with none here. The full tier's
  imports are in the [`excalidraw-imports`](../excalidraw-imports/README.md) case
  (SM14.4).
- `contains` relations, other than through the build steps' `parent`.
- Technology entries.
- `docker-compose.yml`, `Dockerfile` and `.codesandbox/Dockerfile` (SM10). With
  them, a full-tier publication may add a compose context and an `excalidraw`
  service. Completeness here covers the declaration tier only.

## Review (consistency)

A cross-case consistency review compared this case with the other
declarations-scope cases and the shared fixture conventions.

- **Confirmed:** the npm context recorded `is_default: true`, while
  `dependency-cycle` and `fastapi-default` record `false` for the same kind of
  root workspace, and `atlas` says defaultness is a Compose notion. The shared
  convention is now `true` only for a Compose default context, so this is
  `false`. The field is not a match key.
- **Confirmed:** completeness was narrower than in `ripgrep`, `taxonomy` and
  the synthetic declarations cases. The structure tier holds SM06 facts only:
  no SM06.1 rule yields a `component`, `datastore`, `channel`, `interface`,
  `external_endpoint` or `ingress` from npm manifests, settings come only from
  code, and the tier has no `imports` (plan SM06.0), `builds`, `packages` or
  `starts_after` from these manifests. Those kinds and families are now
  complete with none.
- **Shared:** the root-script homing (judgment call 2) and the runnability rule
  (call 4) are now written into the fixture conventions; `fastapi-default`
  follows both.
