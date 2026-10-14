# SM17 — scale, accessibility and capability claims: handoff

**Result:** measured limits and a truthful support matrix for the v1 systems
map ([MAP_SUPPORT_MATRIX.md](MAP_SUPPORT_MATRIX.md)), and a map that says when
it is incomplete.

The map was measured on the seven corpus repositories plus two larger cases
(cal.com, a 7,702-file TypeScript monorepo, and Kubernetes, 31,435 generated
and vendored Go files):
- every full map is published in at most 5.5 s, with at most 111 MiB of
  worker memory;
- control calls stay at about 0.02 ms p95 while analysis runs;
- every overview lays out in ELK with the shipped helper, the slowest in
  0.49 s.

The plan's targets are met. Partial and failed states now say what actually
happened.

Model: Claude Opus 5.5 (session metadata), effort xhigh as previously
declared, matching the plan's Opus 5.5 / high tag.

## What changed

- **Measurement tooling:**
  - `scripts/measure_architecture.py` drives the release worker under
    `/usr/bin/time -l`, as the runtime starts it. It records each tier's time,
    peak memory, inventory stats, publication and cache sizes, and control
    latency on a private runtime.
  - `scripts/measure_architecture_layout.swift` times decode, projection and
    layout per scene. Layout goes through a copy of the helper signed as the app
    embeds it.
- **Copy, against real partial and failed states:**
  - **The app:** a new `ArchitectureMapStatus.partial`. A full map whose
    structure coverage has an `analysis_budget` note (unread files the map
    uses) shows "Partial map: this repository is over the map’s size limit, so
    some files weren’t read. See Map coverage (ⓘ)." It offers no Retry.
  - **Web sources** the 25 MiB budget left out get the new
    `javascript_analysis_budget` note. Before, they were misreported as over
    the 1 MiB file budget. That note stays for files actually over 1 MiB, and
    the dependency graph's use is unchanged.
  - **Structure notes:** only nonzero kinds, singular and plural, sizes in
    MiB, and the budget rule stated.
  - **Over 50,000 files** (or a file listing over 16 MiB): the worker writes a
    `too_many_files` status line, the runtime fails the job with that reason
    (documented in PROTOCOL), and the app names the limit, keeping any earlier
    map. Before, the worker exited without a status, so
    the job showed `worker_failed`: "The analysis stopped unexpectedly".
- **Determinism (SM17's matrix gaps):**
  - A live case shows that modification-time-only changes, the same files
    created in the reverse order, and a user's global Git excludes publish
    identical maps. It first checks that untracked files do count.
  - A Rust test shows an adapter version bump changes `publication_id` and
    cache keys, but not `semantic_revision` or record IDs.

## Findings settled during measurement

- **Without JIT, ELK is about 10 times slower.** The first scene measurement
  used the bare SwiftPM helper, which lacks the `allow-jit` entitlement. Two
  cal.com overviews hit the 5 s deadline and fell back to native. The signed
  helper, as embedded by `build-layout-helper.sh`, lays out the same scene in
  0.59 s. The harness now measures a correctly signed copy. `verify.sh`'s
  helper tests still use the bare build, which is fine for correctness.
- **The extraction cache is never used.** It is opened and trimmed each run,
  but no adapter reads or writes it, so warm runs equal cold ones. This is
  documented, not built: every target is met without it.

## Checks

- Rust 303, clippy clean, including the version-bump, budget-note and
  classifier tests.
- Core 209, including the partial and too-many-files states on the new
  `over-budget.full` fixture.
- Oracles at SM16.2: 23 pass, 1 skipped. The Swift validator accepts 46/46
  dumps.
- The projection check (860 files) and the fixture check.
- Live suites:
  - worker, including the new over-the-file-limit case;
  - protocol;
  - determinism, including the new case;
  - refresh;
  - task context, with its opt-in pre-SM12 test skipped.
- A private Debug build (`build/SM17/DerivedData`, bundle
  `dev.thenoonlight.atlas.sm17`) succeeds, and strict codesign verifies. Not
  launched.
- **Measurements:** `build/SM17/measure3/report.{json,md}` (after the repairs; `measure2` before). The larger cases
  are clones at `calcom 54343aa` and `kubernetes a8b7c60` in
  `build/SM17/repos`. Corpus clones are taken from the read-only corpus,
  which is never written.

## User-owned (pending)

- Pan and zoom smoothness (60 fps) on accepted views.
- Keyboard and VoiceOver use of the map, the outline and Find.
- The 1120 × 720 minimum window.
- The 30-second comprehension check on the representative cases.
- The new "Partial map" line (open cal.com or another large repository).

## Review

One light fresh review of `def7537` found two majors. Both are repaired, along
with its minor findings.

1. **The 4 MiB Git listing cap came before the 50,000-file limit.** Kubernetes
   already uses 89% of it. With realistic paths, repositories under 50,000
   files failed as `worker_failed`.
   - **Now:** the inventory's listings get their own 16 MiB cap
     (`GitReader::bytes_within`), enough for 50,000 files with paths of about
     280 bytes on average. A longer listing is `too_many_files`.
   - The live test now uses paths of about 130 bytes: 40,000 files, past the
     old cap, are mapped, and 51,000 fail as `too_many_files` without a new
     publication.
2. **"Partial map" showed when only images or fonts were unread** (Online
   Boutique's two screenshots, excalidraw's fonts and snapshots).
   - **Now:** the structure note `analysis_budget` counts only unread files the
     map uses (`inventory::content_is_mapped`: build and deployment files,
     source code other than plain JSON, YAML, no lockfiles). The new
     `unread_other` note counts the rest.
   - **Result:** only cal.com (1,565) and Kubernetes (23,073) are partial.
   - **New coverage:** the `over-budget-assets` fixture (stays complete) and
     a classifier unit test.

**Minor findings, also fixed:**
- A too-large repository with an earlier map now shows
  `.tooManyFiles(showingPrevious: true)` with no Retry, instead of "Map update
  didn't finish".
- Layout errors take the status line's place beside the informational
  messages.
- The reading rule says "then everything else".
- The version-bump test now validates the bumped publication. Validation
  re-derives every ID, and the test also shows it rejects a stale ID.
- The cal.com count is stated as one note.
- The harness's unused `notes` field is removed.

**After the repairs:**
- Rust 303.
- Core 209.
- Oracles at SM16.2: 23 pass, 1 skipped. The Swift validator accepts 46/46
  dumps.
- The projection check (868 files) and the fixture check.
- All five live suites.
- The private Debug build succeeds, and codesign verifies.
- **Re-measured:** `build/SM17/measure3`. The matrix uses these numbers.

**Confirmation round 1** (`55c4b75`): Major 2 and the minor repairs are
confirmed, and untracked long-path listings now map. One part of Major 1
remained:
- **The problem:** the runtime's check after the run (`jobs.rs` `verify`)
  still listed tracked files with the 4 MiB cap. 40,000 tracked long paths
  were captured and then failed as `worker_failed`.
- **Now:** that check uses the inventory's `LISTING_LIMIT`. A stage that no
  longer fits has grown since the capture, so the run counts as changing.
- **Test:** the live case now also stages the 40,000 files and expects a map.
  Evidence and watcher listings are limited to specific paths and are
  unaffected.

**After:** Rust 303; the worker, protocol, determinism and refresh suites.

**Confirmation round 2** (`29df4f0`): **PASS**, with no remaining majors.
40,000 tracked long paths (a 5,960,060-byte stage listing) end idle with both
tiers published. The runtime's stderr is clean.

**Integrated:** merge `MERGE_SM17`.
