# Optional Swift compiler evidence

Atlas indexes Swift syntax without executing the repository. This separate, opt-in command queries an **existing** compiler index through the official IndexStoreDB library. It creates its query database in a temporary directory outside the repository and removes it afterward. Building this tool builds its own pinned dependencies; it never builds the selected repository.

Requires macOS 14 or later and a compatible Swift toolchain/libIndexStore. IndexStoreDB is pinned in `Package.swift`; transitive revisions are recorded in `Package.resolved`.

```sh
swift build --package-path Tools/SwiftCompilerEvidence
Tools/SwiftCompilerEvidence/.build/debug/atlas-swift-evidence \
  /absolute/path/to/repository \
  /absolute/path/to/existing/index/store \
  /absolute/path/to/toolchain/usr/lib/libIndexStore.dylib \
  > /path/outside/the/repository/compiler-evidence.json
```

Keep the export outside the repository: adding a nonignored export changes the inventory fingerprint and makes that export stale.

**Retired in the app (SM23):** Atlas no longer offers an Attach export control. Exports fed only the legacy area graph, which no view draws; the systems map's Swift references (`swift_references`) are syntax evidence. The runtime still accepts the `swift_semantic` configuration edit, and attachments made earlier are left untouched. This tool and its test remain for that path.

The exporter reads Git's tracked/nonignored inventory through descriptor-relative regular-file reads. Symlinks, special files, invalid UTF-8 paths and exceeded limits fail explicitly. It requires compiler occurrence timestamps to be at least as recent as every inventoried file's modification/change time. This intentionally rejects some otherwise usable indexes. Files changed during export fail the final content/HEAD/metadata comparison.

Only local Swift occurrences with a unique declaration location are included. The projection contains source/declaration locations, symbol USRs, target module, HEAD and a complete local inventory fingerprint. Up to 128 references / 56 KiB are accepted; omitted-reference counts keep coverage partial. Queries stop at symbol/occurrence/time budgets. An absent index, stale build, no current local references or oversized projection produces a nonzero exit; no empty success artifact is emitted.

Enumeration has a shared 100,000-item budget across names, canonical symbols, declarations and references, in addition to the per-query limits and 15-second query deadline. The deadline begins after IndexStoreDB initialization; it does not bound initial ingestion or Git subprocess duration. Exported symbol text and positions obey the runtime's record limits. Conflicting occurrences are rejected on attachment, and missing/nonregular endpoints invalidate the projection instead of silently disappearing.

Atlas verifies the selected artifact's shape, root, HEAD and current local inventory fingerprint before publishing compiler edges. This proves the local baseline matches, not that the artifact is authentic or that external dependencies/build settings remain current. Compiler edges are explicitly **imported evidence**, distinct from syntax edges. Artifact provenance is trusted because the user explicitly selects it; the `producer` string is not authentication. No compiler query or build runs on the runtime control loop or during automatic indexing.

Acceptance builds only disposable, agent-owned sources:

```sh
python3 scripts/test_swift_compiler_evidence.py
```

This optional check is separate from `scripts/verify.sh` so normal Atlas verification does not download/build the compiler exporter. References: [IndexStoreDB](https://github.com/swiftlang/indexstore-db), [compiler index format and stale units](https://github.com/swiftlang/indexstore-db/blob/main/Sources/IndexStore/Index%20Store.md).
