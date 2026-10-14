# SM21 — "Partial map" says why, and code that isn't the project's doesn't count

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM21 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM19 and
SM20. Model check: the plan tags Claude Opus 5.5 / high; the session is Opus
5.5 / xhigh, a match.

## The defect

Atlas's own map said "Partial map: this repository is over the map's size
limit, so some files weren't read", though Atlas tracks 14.6 MiB, under the 25
MiB budget. The one unread file was the vendored, minified
`Atlas/Resources/elk/elk.bundled.js` (1.5 MiB, over the 1 MiB per-file cap).
The same would happen to any repository that vendors a bundle, and the status
line never said which limit was reached.

## The change

**Peripheral code (inventory).** Some files' content isn't the project's own
code. It never makes a map partial, and when it is known before reading it is
read last:
- **By name:** `*.min.js`, `*.min.css`, `*.bundled.js`, `*.bundle.js`.
- **By folder:** anything under a `vendor`, `third_party` or `node_modules`
  folder.
- **By attribute:** files the repository marks `linguist-vendored` or
  `linguist-generated`, read with `git check-attr`.
  - This uses the repository's own `.gitattributes` files and
    `info/attributes`.
  - `core.attributesFile`, `attr.tree` and the system file are disabled
    (`GIT_ATTR_NOSYSTEM`), like the ignore rules.
  - A reply that can't be read leaves the classification to the other
    signals, with an `attributes_unread` note, instead of failing the map.
  - The set is in the input fingerprint, because `info/attributes` isn't
    listed.
- **By line length:** files whose lines average over 1,000 bytes, measured
  while hashing.

**Notes (`structure` version 3):**
- **`analysis_budget`:** now the status-line sentence, naming the cause.
  - A file over the per-file limit: "1 file over 1 MiB wasn't read (path)." or
    "N files over 1 MiB weren't read."
  - The total: "N files weren't read because the analysis reads at most 25
    MiB in all."
  - Both sentences appear when both causes apply.
- **`unread_mapped_file`:** up to 16 notes, each with its path and cause.
- **`analysis_limits`:** the reading rule, stated once instead of repeated.
- **`unread_other`:** now includes minified, vendored and generated code.
- **The web adapter's file-budget note** names its files: "1 × web source over
  1 MiB isn't parsed: Atlas/Resources/elk/elk.bundled.js."

**App:**
- `ArchitectureMapStatus.partial` carries the runtime's sentence: "Partial
  map: 1 file over 1 MiB wasn't read (src/big.js). See Map coverage (ⓘ)."
- Publications from before `structure` 3 get a general "some of this
  repository wasn't read" instead of the old, false cause.

**Docs:** PROTOCOL (the structure tier's notes), the support matrix, the map
guide and the UI checklist.

## Results (read-only, private runtime)

| Repository | Before | Now |
| --- | --- | --- |
| Atlas | Partial (the vendored ELK bundle) | Complete. The bundle is counted under "other files" and named by the web adapter's note. |
| cal.com | Partial, 1,565 unread | Partial: "1429 files weren't read because the analysis reads at most 25 MiB in all." The other 136 are minified, vendored or generated. |
| Kubernetes | Partial, 23,073 unread | Partial: "1 file over 1 MiB wasn't read (pkg/apis/core/validation/validation_test.go). 16389 files weren't read because the analysis reads at most 25 MiB in all." Its `linguist-generated` files no longer count. |

## Checks

- **Rust:** 310 + 1, Clippy and fmt clean. It includes the new end-to-end test
  on a real Git repository:
  - a vendored folder, a `linguist-generated` file and a minified file stay
    complete;
  - the attribute file from repository config (`core.attributesFile`) is
    ignored;
  - a 1.5 MiB source is named;
  - files past a 1 MiB total give the second sentence.

  The web note test names its file.
- **Core:** 233 with the runtime and the release helper. After the rebase
  onto the repaired SM19 and SM20, the 58 architecture tests passed again.
  The states table is tested with the three new fixtures, `partial-none`,
  `partial-large-file` and `partial-over-total`. They come from synthetic
  repositories through the new `scripts/architecture_partial_map_fixtures.py`.
- **Other suites:**
  - the live suites (worker, protocol, refresh, determinism, task context);
  - the corpus oracles at SM16.2 (23 pass, 1 skipped), with the Swift
    validator accepting all 46 dumps;
  - the projection and map checks;
  - the runtime suite and the legacy graph suites (graph, web, JS).
- **Logs:** `build/SM21/final.log` and the per-repository summaries.

## Review

A light fresh review (`build/SM21/review.md`) found no blockers or majors.
- **What it measured:**
  - Atlas is complete at this commit.
  - cal.com's drop to 1,429 comes from its own `.gitattributes` marking
    `/.yarn/**` vendored.
  - Kubernetes excludes 1,375 files by attribute and 4,445 by folder.
  - `check-attr` takes 0.07 s on Kubernetes and handles odd paths exactly.
- **Its minor notes, applied** (confirmation PASS):
  - a global `attr.tree` is neutralized;
  - a reply over the limit or malformed (hostile attribute values) now
    degrades, with an `attributes_unread` note, instead of failing every run.
    Git failing to run, such as its 5 s per-command limit, still fails the
    capture, so the result doesn't depend on timing. That was the
    confirmation's one minor note, applied;
  - counts have thousands separators;
  - the docs say long-line files are found only while hashing.
- **Its minor notes, left as they are:** Linguist's broader value rules, the
  folder match at any depth (as the ticket words it), and rare
  developer-worded budget sentences.

## Not done

- **User acceptance:** the UI is the user's to accept (pending): the "Partial
  map" line on a large repository, and Atlas showing none.
