# excalidraw-imports — the dependency lens

- **Corpus:** `excalidraw` (excalidraw/excalidraw), commit
  `541653c7c9d587d463a47daacff9fb30e45a52e7`, MIT (`LICENSE`). The same
  checkout as the `excalidraw` case.
- **Scope:** `full`, ticket SM14.4. The `excalidraw` case keeps the declaration
  tier; this case holds the full tier's `imports`.
- **How the facts were written:** each fact was checked against its cited lines
  and against the configuration that resolves them, at the pinned commit. Imports
  are not enumerated (there are hundreds), so nothing is complete here.

## Expected

**Entities (keys only).**
- The four packages (SM06.1), each cited by its `name` line.
- The source groups the relations join. Each package folder is also a source
  group nested under its package, with `src` (or `components`) below it.
  Source groups are cited by a member file.

**Relations (10 `imports`, conditions empty).**

| Source → target | Why it resolves |
| --- | --- |
| `excalidraw-app` → `@excalidraw/excalidraw` | `App.tsx:10-11`. The root `tsconfig.json` includes `excalidraw-app`; its `paths` map `@excalidraw/excalidraw` to `./packages/excalidraw/index.tsx` and `/*` to `./packages/excalidraw/*`. Both files belong to the library itself. |
| `excalidraw-app` → `src` of common | `App.tsx:34`, `@excalidraw/common` → `./packages/common/src/index.ts`. |
| `excalidraw-app` → `src` of element | `App.tsx:50`. |
| `excalidraw-app` → `scripts` | `vite.config.mts:10`, `../scripts/woff2/woff2-vite-plugins`. Bundler resolution searches extensions and finds the `.js` file. |
| element `src` → common `src` | `bounds.ts:8`. `packages/element/tsconfig.json` extends `../tsconfig.base.json`, whose `paths` (base `packages/`) map `@excalidraw/common` to `./common/src/index.ts`. |
| element `src` → math `src` | `bounds.ts:15`. |
| common `src` → element `src` | `constants.ts:4`, `font-metadata.ts:4`: type-only imports of `@excalidraw/element/types`. A type import still names the module. |
| math `src` → common `src` | `range.ts:1`. |
| excalidraw `components` → common `src` | `components/App.tsx:95`. |
| `with-nextjs` → `with-script-in-browser` | `excalidrawWrapper.tsx:7`, a relative path into the other example. Its `tsconfig.json` uses the Next.js editor plugin, which does not change resolution. |

**Forbidden.** `imports` from dev-docs' `theme` group to `@excalidraw/excalidraw`
(`ReactLiveScope/index.js:6`).

## Judgment calls

1. **dev-docs uses the published package.** It is not a workspace member, and
   its `@excalidraw/excalidraw` comes from the registry (`dev-docs/yarn.lock`).
   Its `tsconfig.json` also extends `@tsconfig/docusaurus`, a package
   configuration, which the resolver does not read.
2. **Several `*` in an exclude pattern.** The package configurations exclude
   `**/*.test.*`. TypeScript's `*` matches any run of characters except `/`; the
   architecture resolver accepts several per segment (PROTOCOL, SM14.4).
3. **Known misses, not claimed:**
   - **Test files:** the package configurations exclude them, so they resolve
     with no configuration and their extensionless imports stay unresolved.
     Vitest resolves them through its own config.
   - **`with-script-in-browser` → `@excalidraw/excalidraw`:** the dependency is
     `"*"`. The resolver accepts only exact local versions or `workspace:`. The
     manifest-level `references` relation (`excalidraw` case) records it.

## Not enumerated

- **Every other `imports` relation:** about 290 in all, between source groups
  of the packages.
- **The full tier's other families:** Compose, the Dockerfile and Next.js routes
  of `with-nextjs`.
