# atlas: declarations and the runtime launch

- **Corpus:** `atlas-snapshot`, a read-only snapshot of Atlas `77b9c18` made for
  map research.
- **Pinned commit:** `ca220b95247971541fcb0daff75e16a067fae5b5`.
- **License:** Apache-2.0, as all of this repository (the snapshot
  predates its LICENSE file). Only the vendored `Runtime/vendor/iso-code` (MIT OR Apache-2.0) and
  `Terminal/vendor/SwiftTerm` (`LICENSE`) carry their own.
- **Scope:** `full`, limited to two things:
  - the declarations for SM06.0, SM06.2 and SM06.3;
  - the SM15 launch facts.

Every fact was written from reading these files at the pinned commit:
- `atlas.xcodeproj/project.pbxproj`;
- `Core/Package.swift`, `Terminal/Package.swift`,
  `Terminal/vendor/SwiftTerm/Package.swift` and
  `Tools/SwiftCompilerEvidence/Package.swift`;
- `Runtime/Cargo.toml` and `Runtime/vendor/iso-code/Cargo.toml`;
- the `Runtime/src` and `iso-code/src` file lists;
- `scripts/build-runtime.sh`, `Atlas/Models/AtlasStore.swift` and
  `Core/Sources/AtlasCore/RuntimeClient.swift`.

None of it comes from extractor output.

The snapshot predates the SM02 layout helper. It has **one** run-script phase,
and no `Helpers/` directory.

## Expected

| Ticket | Facts |
| --- | --- |
| SM06.0 | `repository` `atlas-snapshot`. Its source groups are not enumerated. |
| SM06.2 | Context `cargo` `Runtime` (`Runtime/Cargo.toml`, members `.` and `vendor/iso-code`). |
| SM06.2 | `application` `atlas-runtime`, the package. It is the workspace root and also a context member. |
| SM06.2 | `application` `atlas-runtime`, its implicit binary (`Runtime/src/main.rs`), with the package as parent. |
| SM06.2 | `library` `iso-code`, a member of the workspace. |
| SM06.2 | `references` atlas-runtime → iso-code (`Runtime/Cargo.toml:17`), with no conditions. |
| SM06.3 | Context `xcode` `atlas` (`atlas.xcodeproj/project.pbxproj`). |
| SM06.3 | `application` `atlas`, the only native target (`productType` application). It occurs in the Xcode context. |
| SM06.3 | `build_step` `Build and embed Atlas runtime`, with parent `atlas` and `unresolved: scripted_build_unresolved`. |
| SM06.3 | SwiftPM `library` packages `AtlasCore`, `AtlasTerminal` and `SwiftTerm`. Each has its `component` targets as children (`AtlasCoreTests` and `AtlasTerminalTests` included). Products are not entities. |
| SM06.3 | `application` package `SwiftCompilerEvidence` (its only product is an executable). Its child is the `component` target `SwiftCompilerEvidence`. |
| SM06.3 | `references` atlas → AtlasCore and atlas → AtlasTerminal (Xcode local package references). |
| SM06.3 | `references` AtlasTerminal → AtlasCore and AtlasTerminal → SwiftTerm (SwiftPM `.package(path:)`). |
| SM15 | `launches` atlas → the atlas-runtime **binary**. |
| SM15 | Coverage note `scripted_build_unresolved` on the run-script phase. |

### The launch proof chain

1. `Atlas/Models/AtlasStore.swift:160` calls
   `Bundle.main.url(forAuxiliaryExecutable: "atlas-runtime")` with a literal name.
2. `:180` passes the result to `RuntimeClient(executable:dataDirectory:)`.
3. `RuntimeClient.swift:35-37` sets `process.executableURL = executable`, and
   `:47` calls `process.run()`.
4. `AtlasStore.swift` belongs to the `atlas` target: file reference at
   `project.pbxproj:40`, build file at `:10`, Sources phase at `:117`.

### Completeness

- **Complete kinds:**
  - `build_step`: one run-script phase. There is no `package.json` and no
    Dockerfile.
  - `ingress`: no Compose, Traefik or other published port.
- **Complete families:** `routes`, `serves`, `configured_endpoint`, `registers`
  and `starts_after`. None may appear: the repository has no Compose file, no
  proxy and no web framework registration.
- **Contexts:** not exhaustive (`complete.contexts` is unset). The cargo and
  xcode contexts are required. A producer may also emit `swiftpm` contexts.

## Judgment calls

1. **Implicit binary as its own entity.** The naming convention names an
   implicit binary after its package. So `atlas-runtime` appears twice as an
   `application`:
   - the package, with no parent;
   - the binary, with the package as parent.

   The package is `application` because it is runnable, through
   `src/main.rs`.
2. **Workspace member placement.** `iso-code` gets an occurrence in the cargo
   context. It is **not** contained by the `atlas-runtime` package. The root is
   a real package and also the workspace context, but workspace membership is a
   context fact, not package containment. `iso-code` therefore has no parent.
3. **Xcode project as a context.** The project object only groups the single
   target and the package references, so it is an `xcode` context, not an
   entity. `is_default` is `false` for both contexts. Defaultness is a Compose
   notion and is not part of context matching.
4. **SwiftPM products and targets.**
   - The package is the entity: `library`, or `application` when its products
     are all executables. Products are not separate entities (fixture naming
     conventions), so an `application` `atlas-swift-evidence` is forbidden.
   - Targets, including test and executable targets, are `component`, as
     modules, with the package as parent.
5. **Source of the Xcode references.** `packageReferences` sits on the project
   object (`:105`), but the only consumer is the `atlas` target, through
   `packageProductDependencies` (`:83`). So the declaring owner is the `atlas`
   target. The targets are the referenced *packages*, resolved:
   - `relativePath = Core` resolves to `Core/Package.swift` `name: "AtlasCore"`;
   - `relativePath = Terminal` resolves to `AtlasTerminal`.

   The product dependencies carry no `package =` field. They resolve because
   each `productName` is declared by exactly one referenced package.
   Target→product edges are not enumerated, and `references` is not complete.
6. **Launch source and target.**
   - **Source:** the `atlas` app target, because the literal executable name
     lives in its code. `RuntimeClient` in AtlasCore runs only an
     injected URL, so `AtlasCore → atlas-runtime` is forbidden.
   - **Target:** the binary, not the package. The literal auxiliary-executable
     name equals the name of the only declared executable called
     `atlas-runtime`. This is an executable-name binding, not a role inferred
     from a name.
7. **Embedding stays unresolved.** The phase declares an output file
   `$(TARGET_BUILD_DIR)/$(EXECUTABLE_FOLDER_PATH)/atlas-runtime` and runs an
   opaque script. So no `builds` or `packages` relation may come from the phase,
   or from the app, to the runtime. The `scripted_build_unresolved` note records
   this. The note is tagged SM15, where the plan asks for the unresolved
   embedding with its reason; the entity's `unresolved` code is tagged SM06.3.
8. **`starts_after` in the complete families.** This goes beyond the families
   the assignment named. It is safe because the repository has no deployment
   declarations.

## Forbidden

| Kind | Forbidden fact | Why |
| --- | --- | --- |
| Entity | `datastore` `database` | From `Runtime/src/database.rs` / `mod database;`. |
| Entity | `datastore` `AtlasStore` | A Swift model class. |
| Entity | `datastore` `rusqlite` | A crate dependency is not a store. |
| Entity | `library` `Core` and `Terminal` | Directory names instead of the declared package names. |
| Entity | `application` `Runtime` | A directory-name rule. |
| Entity | `application` `Atlas` | `productName`, `PRODUCT_NAME` and the directory are not a second app. |
| Entity | `application` for the run-script phase | A phase is a `build_step`. |
| Entity | `application` `atlas-swift-evidence` | A SwiftPM product is not a separate entity. |
| Relation | `builds`/`packages` from the phase to the runtime binary or package | Read from the phase name, the script name, the output path or the `cargo build` text. |
| Relation | `builds`/`packages` from `atlas` to the runtime binary | No target dependency exists (`dependencies = ();`). |
| Relation | `launches` from AtlasCore (target or package) to the runtime | |
| Relation | `launches` into the runtime *package* | |
| Relation | `references` atlas → SwiftTerm | Transitive flattening. |
| Relation | `references` atlas → SwiftCompilerEvidence | Not referenced by the project. |

There is no forbidden text, because no `.env` or secret is tracked.

## Not enumerated

- Source groups (SM06.0).
- `contains` relations, which are implied by `parent`.
- Target→product and target→target dependencies.
- The remote SwiftPM dependency `indexstore-db`, and external crates.
- Cargo features. iso-code's optional `junction` is external, so no conditioned
  local edge exists.
- `iso-code` examples and tests.
- GitHub workflow `run` steps, which are not a `build_step` source in the
  naming conventions.
- `imports`.
- Any other `launches` facts, for example SwiftTerm's shell spawning, the Swift
  evidence tool's `/usr/bin/git`, or the runtime's provider and Git processes.
  `launches` is not complete.
- Storage construction (a possible SM15 SQLite datastore), which is why
  `datastore` is not a complete kind.

## Review (consistency)

A cross-case consistency review compared this case with the shared fixture
conventions and the other cases.

- **Confirmed:** the four SwiftPM product entities (`AtlasCore`,
  `AtlasTerminal` and `SwiftTerm` libraries, `atlas-swift-evidence`
  application) contradicted the fixture convention "Products are not separate
  entities". They are removed, and the executable product's name is forbidden
  as an `application`. Judgment call 4 and the expected table are updated.
- **Checked and kept:** `is_default: false` for the cargo and xcode contexts now
  matches the shared convention (true only for a Compose default context);
  the implicit-binary naming matches ripgrep.
