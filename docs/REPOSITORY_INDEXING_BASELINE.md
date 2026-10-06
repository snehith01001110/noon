# Repository indexing baseline — October 3, 2026

G10-H1 tests the existing index against synthetic repositories representing 14 project profiles. This is a feature baseline: passing an inventory test does not mean that the language's dependencies are supported. Fixtures are generated locally with isolated runtime data and have no network, dependency installation, provider or personal-repository requirement.

The tables and priority notes below preserve the original H1 observations. H2 subsequently completed language/configuration coverage reporting. G10-D1's current reviewed fixture expectations add one exact CommonJS file input each to frontend web (3 references), Node (2) and mixed monorepo (3), while keeping unsupported loading forms explicit. G10-D1 implementation acceptance and the completed Astra / High resolver review (597 final checks plus isolated native acceptance) are recorded independently in the execution guide; this historical baseline is not a claim of current CommonJS omission.

The expected files, primary areas, located relationships, configuration proof and forbidden connections are declared in `scripts/repository_corpus.py`. The runner never learns its expected results from the index's output. Existing focused parser/resolver fixtures remain part of the required verification gate.

## Profile results

| Profile | Files in this fixture | Verified references | Current capability and omissions |
| --- | --- | --- | --- |
| Frontend web | 10 | 2 | TypeScript alias/type import and CSS import; CommonJS and framework relationships omitted |
| Node backend/library | 7 | 1 | Literal ES import; CommonJS and literal dynamic import omitted |
| Python backend/CLI/library | 7 | 1 | Configured custom-root regular-package import; namespace and conditional imports omitted |
| Data/analytics | 9 | 1 | Configured src-layout Python import; SQL migrations, notebook and data assets retained as inventory |
| Apple app/library | 8 | 1 | Explicit Swift type with SwiftPM membership proof; unrelated target names stay disconnected; Objective-C inventory-only |
| JVM/Android | 6 | 0 | Inventory/grouping; Java/Kotlin and Gradle relationships unavailable |
| .NET | 7 | 0 | Inventory/grouping; C#/F# and project-reference relationships unavailable |
| Go | 6 | 0 | Module/workspace inventory; import and module relationships unavailable |
| Rust | 6 | 0 | Crate/workspace inventory; use/mod and Cargo relationships unavailable |
| Native C/C++ | 6 | 0 | Inventory/grouping; include/build-configuration relationships unavailable |
| Ruby/PHP | 7 | 0 | Inventory/grouping; Ruby loading and PHP/Composer relationships unavailable |
| Infrastructure/configuration | 6 | 0 | Inventory/grouping; Terraform, Compose and Kubernetes relationships unavailable |
| Docs/static/assets | 7 | 2 | Literal HTML stylesheet/image resources; Markdown links, binary and extensionless content remain inventory |
| Mixed monorepo | 15 | 2 | Declared local workspace import and independent Python-project import; Rust/CommonJS omitted; cross-project name collisions rejected |

These counts describe the handcrafted fixtures, not percentages of language support. Every inventory-only profile checks usable membership and absent fabricated relationships. Supported fixtures also verify source locations, evidence provenance and forbidden connections. A connection inside the same area remains inspected evidence even when it contributes no arrow between different nodes.

## Additional acceptance

The suite also checks:

- Small flat Python/JS layouts, cyclic imports, 24 nested resource directories and a disconnected documentation group.
- A missing Python package configuration: the src import remains explicitly unresolved rather than assuming interpreter search paths.
- Invalid syntax and malformed nearest TypeScript configuration, while an independent valid scope keeps its connection.
- Ignored/generated content, symlink targets and Git submodule contents remaining untraversed.
- A 503-file fixture, paged membership/evidence, 80 verified imports, and a source exceeding the 1 MiB web parsing limit remaining inventory-only.
- Source changes with restored mtime, configuration changes, rename, ignore changes, prior-generation evidence, durable restart and cache reuse.
- Real shell input during forced indexing, retaining its PID, in-memory marker, workspace and creation baseline; failed inventory scans retain the previous usable generation and recover.
- Expectation validation that rejects missing/duplicate references, incorrect targets/locations and unrelated configuration proof.

## Reporting gaps

The runtime's current coverage summary is per repository. The mixed fixture does not get independent web/Python/Rust coverage, and the data fixture reports its Python reference without explaining the SQL/notebook omissions. .NET, C/C++ and infrastructure fixtures get a generic dependency-analysis warning rather than a language-specific explanation. JVM/Ruby/PHP mixtures likewise cannot attribute the warning to every unsupported language. These are concrete reasons to implement **G10-H2 coverage by language/subproject** next.

Python src roots require supported configuration; malformed web configuration can suppress even relative imports in the affected scope because module resolution may be redirected. Both are conservative documented boundaries, and their omissions belong in coverage details.

## Priority after coverage reporting

The next adapter candidate is **literal local CommonJS require**, supported by an observed omission in three independent profiles: frontend, Node and workspace packages. It can reuse the existing web parsing/resolution infrastructure, but must first receive a separate scope and resolver review for shadowed names, literal arguments, configuration, package resolution and evidence. Recognition of `require` alone is insufficient.

Literal dynamic web imports, Python namespaces, additional language adapters and SQL/configuration/notebooks remain separate candidates. This ranking reflects the suite and implementation boundaries; it does not claim to measure public ecosystem popularity. Go/Rust/JVM/.NET/native/Ruby/PHP still provide broader new language coverage, with their own larger resolver/build-system contracts.

## Reproduce and interpret evidence

```sh
cargo build --locked --manifest-path Runtime/Cargo.toml
python3 scripts/test_repository_coverage.py --report-dir build/RepositoryCoverageEvidence
```

The runner writes `coverage.json` and `coverage.md`. JSON includes runtime and fixture-source SHA-256 hashes, actual assertions/failures, diagnostics, memberships, located proof and sampled measurements. `scripts/verify.sh` runs the baseline alongside existing adapter/cache/live-session regressions. Unexpected failures return a nonzero status; known gaps are listed separately and never automatically blessed from output.

Overview times include RPC/polling; RSS is a process sample after one scan, not peak memory. Last-scan counters describe a publication and are not a warm-request cache-hit counter. These measurements do not establish release performance budgets. Native coverage presentation, full dialect/build-system coverage, network filesystems, paid providers and public packaging remain separate acceptance work. See [the coverage plan](REPOSITORY_INDEXING_COVERAGE.md) and [task guide](GRAPH_WORKSPACE_IMPLEMENTATION.md#g10-h1-shared-repository-corpus-and-coverage-baseline).
