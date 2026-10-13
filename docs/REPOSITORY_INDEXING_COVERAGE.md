# Repository indexing coverage

## Product goal

Atlas is intended for public release across different repository types. A useful map must not depend on the repository resembling the developer's own projects. Paloma Data, PixelPane, TigerMonkey and other connected repositories are supplemental examples; the reusable acceptance suite determines general coverage.

This plan supersedes the October 3 suggestion to prioritize SQL specifically for Paloma Data. It does not claim new adapters are implemented or that Atlas is ready for public distribution. Task definitions and model checks remain in [the execution guide](GRAPH_WORKSPACE_IMPLEMENTATION.md#public-repository-coverage--october-3-revision).

## What coverage means

| Layer | Expected behavior |
| --- | --- |
| Inventory | For any supported local Git repository, show eligible files and useful fallback groups within documented resource limits. Report exclusions, incomplete scans and unavailable paths. An unsupported language must not make the whole map unusable. |
| Project structure | Use observed manifests, package roots and folder structure to find meaningful areas. A repository may contain several languages, applications and build systems. A detected manifest identifies structure; it does not prove runtime dependencies or a successfully built target. |
| Verified relationships | Add only the import, type, resource or configured dependency forms an adapter can resolve with source/configuration evidence. Preserve unresolved and unsupported cases. More arrows are not a success metric. |
| Optional deeper analysis | Accept explicitly requested compiler evidence or reviewed installed-agent grouping proposals. Show their provenance and freshness. Automatic indexing remains local and does not require an AI subscription, build or package installation. |

Coverage belongs to each language and subproject, with an aggregate summary for the repository. Keep scan freshness, adapter availability, unsupported syntax, unresolved references, resource limits and analysis failures distinguishable. “No verified connections” must not imply “no dependencies.” Do not report a percentage of semantic completeness: Atlas cannot count relationships it does not understand.

## Current baseline

These descriptions reflect the implemented adapters, not a promise of complete language or framework support.

| Area | Implemented today | Important gaps |
| --- | --- | --- |
| Generic inventory/grouping | Bounded Git inventory, folder/package discovery, stable membership and fallback (named areas from older versions stay, no longer editable); Python package/filename groups and conventional Supabase layout groups; observed language/configuration coverage | Arbitrary frameworks and build layouts are not fully understood |
| JS/TS/JSX/TSX, HTML, CSS | Static ES imports/re-exports, selected aliases/workspace exports, HTML resources and CSS references; G10-D1 adds direct top-level literal CommonJS local file inputs in .cjs/non-module .js, resolver review complete | CommonJS package/directory/custom-loader and other dialect forms, dynamic imports, conditional/pattern exports and other configuration forms remain unsupported; recognizing a frontend project does not establish framework semantics |
| Python | Unconditional module-level imports to exact local modules/regular packages; supported literal root/src/Hatch/setuptools configuration | Namespace packages, conditional/function imports, dynamic loading and other build/configuration forms remain partial or unsupported |
| Swift | Selected explicit type references with static SwiftPM/Xcode membership; optional imported compiler evidence | Member/inferred resolution, macros, uncertain targets and unavailable/stale compiler output remain incomplete |
| Go | G10-E2: literal imports to observed local package files within go.mod or explicit go.work use membership; required resolver review complete | Build-conditioned/cgo/test/vendor inputs, replacements, exclusions, external packages and compiler membership remain unsupported; coverage stays partial |
| Rust | G10-E3: conventional Cargo roots, file modules, qualified module prefixes and literal local path-dependency crate inputs; required resolver review complete | Symbol/visibility lookup, attributes/conditionals/macros, custom targets/build scripts/configuration and external crates remain unsupported; coverage stays partial |
| Other source/configuration | Inventory and grouping where available | JVM, .NET, C/C++, Ruby/PHP, SQL, infrastructure and notebook relationship adapters are not implemented |

Current inventory, cache and adapter limits still apply. The suite must record the actual limit and resulting behavior rather than infer scalability from small examples. See [PROTOCOL.md](PROTOCOL.md) for implemented contracts and the source adapter scope descriptions for exact syntax exclusions.

## Shared acceptance corpus

Start with small, deterministic Git repositories generated locally, with no network, credentials, package installation or execution of repository code. Each row needs a named fixture profile even when its only current capability is inventory. Reuse existing parser fixtures where they cover the case; do not replace them with shallow language-presence checks.

| Repository profile | Representative fixture shapes | What the suite must distinguish |
| --- | --- | --- |
| Frontend web | JS/TS/JSX/TSX app, aliases, static resources, framework-style routes | File imports/resources versus unsupported framework conventions and generated output |
| Node backend/library | ES modules and CommonJS, package exports, tests, multiple packages | Supported literal imports versus missing CommonJS/dynamic/conditional resolution |
| Python backend/CLI/library | Flat, src, explicit custom roots, regular and namespace packages | Proven package boundaries versus unsupported roots, namespaces and runtime imports |
| Data/analytics | Python with SQL migrations/models, notebooks and assets | Mixed-language inventory versus Python imports, database relationships and notebook execution order |
| Apple app/library | SwiftPM, Xcode, nested source modules, resources, mixed Swift/Objective-C | Static target evidence versus unknown membership and unavailable compiler analysis |
| JVM/Android | Java/Kotlin with Maven/Gradle-style modules | Manifest locations versus unimplemented build-system and language resolution |
| .NET | C#/F# source, solution/project files and several projects | Project structure versus unimplemented source/project-reference resolution |
| Go | Single module and workspace with several modules | File grouping versus import/module/workspace resolution |
| Rust | Single crate and Cargo workspace, conditional modules | Package grouping versus verified module/use/build-configuration semantics |
| Native C/C++ | Headers, CMake/Make-style tree, generated-source placeholders | Directory structure versus include paths, macros and unavailable compile commands |
| Ruby/PHP | Conventional and custom library layouts, dependency manifests | Grouping versus dynamic loading/autoload semantics |
| Infrastructure/configuration | Terraform-style modules, container/Compose files, Kubernetes YAML | Inventory versus explicit configured relationships; shared names alone prove nothing |
| Docs/static/assets | Markdown, HTML/CSS, images, binary or resource-only content | Useful inventory/resource links even without application source or meaningful code dependencies |
| Mixed monorepo | Multiple languages, repeated package names, nested manifests, apps/libs/tools | Independent analysis scopes, correct ownership, explicit cross-package evidence and no name-based cross-project links |

Apply shared variations to representative profiles: tiny and large; flat and deeply nested; spaces/Unicode and raw path identities where supported by the host filesystem; ignored/generated/vendor folders; symlinks/gitlinks; malformed or missing manifests; duplicate names; cyclic and disconnected dependencies. Large fixtures must exercise documented bounds. A known limit is acceptable only with an explicit partial result or documented recoverable failure, without losing the last usable snapshot or session responsiveness.

### Fixture expectations and report

Each fixture records:

- Its repository profile, intended layout, current capability tier, exact eligible files and expected primary memberships. Grouping checks test discoverable modules, compact fallback, stable identities and preserved user overrides, not a desired node count.
- Expected relationships with direction, type and evidence locations/configuration proof. Also specify forbidden relationships, especially same-name targets across project boundaries and misleading comments, strings or unsupported configuration.
- Known gaps separately from passing assertions. Unsupported languages with a populated inventory do not receive a “relationship support passed” result. Baselines must not be regenerated from the implementation's output without reviewing the expectations.
- Cold/warm scan behavior, retained generation correctness, source/config/rename/ignore edits, restart and cache reuse for representative mixed projects. Record runtime/fixture version, timing, memory where measurable, analysis counters, diagnostics and resource limits.
- A machine-readable result with per-profile assertions, known gaps and failures. Preserve existing focused resolver tests and live-terminal responsiveness checks. A new adapter adds positive, negative and incremental cases before its advertised coverage changes.

Optional real-repository scans use pinned revisions and suitable licenses if added to the shared corpus later. Personal repositories remain read-only with separate application data and are never a CI requirement. Private contents and machine-specific absolute paths must not enter published fixtures or reports.

## Delivery order

1. **G10-H1 — shared corpus and baseline.** Run the existing index against the profiles above, document what works and what is missing, and rank the next bounded implementation from those results. This task does not add resolver behavior.
2. **G10-H2 — coverage by language and subproject.** Add a versioned coverage contract and compact native summary/details. Multiple profiles can coexist; unknown files remain visible. Separate structural discovery from successful relationship analysis and freshness.
3. **One evidence-driven adapter or grouping task.** Compare common gaps in existing JS/Python/Swift support with the planned Go/Rust/JVM/.NET/native/Ruby/PHP adapters and candidate SQL/configuration/notebook adapters. Before implementation, give the chosen scope its own inline model/review tags, semantics, resource limits and positive/negative acceptance cases. G10-E2–E7 retain their task identities; their numbering does not fix the priority order.
4. **Public release acceptance.** Repeat the shared suite and G12 native/concurrent-session checks; publish a feature-level support matrix, limitations and resource bounds. Packaging, signing/notarization, installation and upgrade validation need their own release work and evidence. Completing this indexing plan alone does not complete public release.

Prioritize fixes that prevent false connections or unusable maps first. Then weigh how many independent profiles benefit, frequency within the declared corpus, severity for navigation, evidence available for correct resolution, and implementation/maintenance cost. A rare dialect can retain explicit fallback while a widely reused configuration gap is repaired. Do not use personal repository size, raw edge count, or unsupported popularity claims as the ranking.

Framework/build adapters should follow verified language and manifest primitives. Route relationships, dependency injection, SQL object references, deployment links and runtime calls require their own evidence contracts; recognizing a framework or filename does not authorize those edges. Optional AI grouping remains G10-G and is not required for basic repository coverage.

## Release checks for indexing

- Every supported profile has documented positive and forbidden relationships; every inventory-only profile remains inspectable with its limits visible.
- Mixed repositories report coverage independently; one unsupported or broken subproject cannot silently claim full success or invalidate unrelated verified evidence.
- Repeated indexing, edits, regrouping and upgrade/restart preserve file identity, saved positions and user membership where identities survive; existing evidence remains tied to its published generation.
- Large and malformed fixtures remain within declared work/storage limits. Record cold/warm responsiveness and usable terminal/control behavior with concurrent sessions. Set and document performance budgets before treating the release performance gate as passed.
- Native details explain evidence and coverage without cluttering every node. Selection, keyboard access, minimum window size and low-zoom fallback remain usable across sparse and dense profiles.
- Production sessions, permissions, baselines and workspaces survive all navigation and indexing actions. Test using isolated repositories/data; no paid provider or real project mutation is needed for the indexing corpus.

## Status — October 3, 2026

**G10-H1 is complete:** 14 repository-profile fixtures and eight variants/validator tests pass within the 559-check integrated gate, with reproducible JSON/Markdown evidence. See [the feature baseline](REPOSITORY_INDEXING_BASELINE.md) for actual coverage and omissions. No production adapter/grouping/UI behavior changed. Existing G10-B/C/D/E1 acceptance remains valid for its documented subsets.

**G10-H2 is complete**, including its required **GPT-6 Astra / High contract review**, 580 integrated checks and isolated native acceptance. **G10-D1** is the separately scoped CommonJS local file-input implementation selected from frontend, Node and mixed profiles. Implementation used user-confirmed **GPT-6.1 Sol / High**; required **GPT-6 Astra / High resolver review is complete**, including the source-format cache repair, corrected coverage descriptions, 597 integrated checks and isolated native evidence/filter/coverage acceptance. G10-E2 local Go package inputs and required Astra resolver review are complete for the documented subset: five reproduced resolver defects are repaired, 629 integrated checks and six actual archive upgrades pass. The implementation’s isolated native acceptance remains applicable; no UI code changed during review. This expands the formerly inventory-only Go profile without claiming complete language support. Additional languages and SQL/configuration/notebooks remain queued. H1 itself changed no production indexing behavior.

### Observed coverage reporting (G10-H2 implementation)

The negotiated scope report now separates file discovery from implemented analysis across all 14 shared profiles. A project-header information button opens language/configuration details; area and relationship inspectors expose the same content. Supported adapters are labeled **Static subset**, other types **Inventory only**. Known omissions and parse/configuration limits are attributed where a source is known; global diagnostics stay explicitly project-wide. Freshness and retained-generation coverage are independent. The report does not add language resolvers or AI indexing. See [the contract](PROTOCOL.md#observed-scope-coverage-v1-g10-h2); the required Astra / High contract review is complete, with corrected extensionless/source/configuration attribution, bounded client decoding and retained cache upgrades. The integrated gate passes 580 checks. Broader import forms and new adapters remain separate tasks.

**G10-E3 Rust inputs and required Astra / High resolver review are complete for the documented subset.** Three reproduced alias/configuration/ownership defects are repaired; all 660 checks, eight actual cache upgrades, isolated minimum-size native evidence/coverage/filter checks and Debug/signature verification pass. The Rust corpus now requires one located local crate input with Cargo proof. Attributes/macros, compiler visibility, custom builds and broader symbol resolution remain omissions; other inventory-only profiles remain independently queued. The staged build was not launched over production.
