# SM27 — raise the size limits by measurement, with a per-project override

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM27 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM26.
Model check: the plan tags Claude Opus 5.5 / high; the session is Opus 5.5 /
xhigh, a match.

## The defect

The map read at most 25 MiB of text in all and listed at most 50,000 files
(with a 16 MiB cap on each Git listing). Large but ordinary repositories were
"partial": cal.com left 1,429 of its own files unread, and Kubernetes about
16,000. Nothing let a user read more, and nothing said what reading more
would cost.

## The change

- **Streamed listings:**
  - **The runtime:** `GitReader::records` streams Git's NUL-terminated output
    through a bounded channel. A sink may stop it, and then Git is killed.
  - **The inventory:** it parses `ls-files --deleted`, `--stage` and
    `--others` as they arrive and stops at the profile's file limit. The
    index digest is computed on the fly; it equals the old one.
  - **The linguist attributes:** these are streamed too.
  - **Removed:** the 16 MiB listing cap and the 48 MiB attributes cap.
  - **The runtime's post-run check:** it streams the same digest.
- **Profiles** (`worker::limits`):
  - **`default` v2:** 50,000 files, 1 MiB per file, 256 MiB in all (was 25
    MiB). v1 is retired; the version is part of every fingerprint.
  - **`everything` v1** ("Read everything"): 250,000 files, 8 MiB per file,
    512 MiB in all.
  - **`measure` v1:** explicit limits, for `scripts/measure_limits.py` only.
    The runtime never sends it.
  - **The deadline:** 120 s for both, as the ticket's backstop.
- **The run's cost:** the worker reports `run: {milliseconds,
  peak_memory_bytes}` on its full-tier status line (`getrusage`, the worker
  and its Git children). The runtime keeps it as `last_run.json` with the
  profile and generation.
- **The setting:**
  - **The method:** `project.architecture.settings` (capability
    `architecture_settings_v1`) reads or sets `read_everything`, and reports
    both profiles' limits.
  - **Storage:** `settings.json` in the project's architecture directory. It
    is also kept by the repository's root path, so a project removed without
    history (its ID is then forgotten) and added again keeps it.
  - **A change:** it starts a run with the other profile.
  - **The read reply:** `project.architecture.read` carries `settings` and
    `last_run`.
- **The app:**
  - **Core:** decodes the settings, the limits and the last run.
  - **Map coverage (ⓘ):** a "Read everything for this project" checkbox, what
    it changes in the runtime's own figures, and "Last map: 4.2 s, 80 MB of
    memory".
  - **The ⓘ button:** it shows without a map too, so a project too large to
    map can reach the checkbox.
  - **"Too large to map":** it names the profile's limit, and says how to
    turn Read everything on when that would admit the repository.
- **Measurement:**
  - `scripts/measure_limits.py` runs the release worker cold at each budget.
  - `scripts/architecture_scale_fixture.py N OUT [BYTES]` builds disposable
    repositories of N files.
- **Docs:** PROTOCOL (profiles, streaming, the method, the read reply, the
  status line, the deadline), the support matrix (limits and the measured
  table), the map guide, and the UI checklist.

## Measurements

The table is in [MAP_SUPPORT_MATRIX.md](MAP_SUPPORT_MATRIX.md) ("Size
limits"); the reports are under `build/SM27/`. In short:
- **The default** (1 MiB per file, 256 MiB in all, 50,000 files) reads
  cal.com completely, in 3.4–5.3 s at 170 MiB. Kubernetes takes 7.2–11.2 s
  at 358 MiB, with only one test file over 1 MiB unread (Read everything reads
  it). Before, they left 1,429 and 16,390 of their own files unread.
- **The slowest default** is a synthetic repository at both caps (50,000
  files, 277 MiB of text): 14.7 s and 383 MiB.
- **Read everything** (8 MiB, 512 MiB, 250,000 files) maps the Linux kernel
  in 17.2 s at 807 MiB, and 250,000 files in 51 s at 749 MiB. That is within
  the 120 s deadline, which therefore stays for both settings.
- **Time follows the file count:** listing and hashing every file costs more
  than the text read. That is why the default keeps 50,000 files and lifts
  the text budget instead.

## Checks

Logs: `build/SM27/checks.log` and `build/SM27/stack.log`.
- **The stack** (rebased onto the repaired SM25 and SM26):
  - Rust 341, Clippy and fmt clean (fmt first failed on the new code's
    formatting, which is fixed);
  - citations checked for all 29 cases;
  - the corpus oracles at SM27, 28 pass and 1 skipped (APFS);
  - the Swift validator on the dumps.
- **Before the rebase:**
  - the live suites: worker, protocol (with the new setting test), the
    determinism suite with its preserved pre-SM12 upgrade, refresh, and task
    context (5, 1 skipped);
  - Core 234, with new UserText and status lines;
  - the map harness;
  - the Debug build.
- **The new protocol test:** the setting's default, the limits reported, a
  change that starts an `everything` run, no run for the same value, the
  setting kept across a restart and across removal and re-add under a new
  ID, another folder not inheriting it, and refused wrong types.
- **The streamed listing:** it keeps `index_sha256` byte-identical (the
  determinism suite and the preserved upgrade data pass).

## Review

A light fresh review (`build/SM27/review.md`) found one major and no
blockers.
- **The major:** the guide, the support matrix and this handoff said
  Kubernetes is read completely at the new default. One test file over 1 MiB
  is still unread, so its map says "Partial map", and the times quoted were
  the low end. The texts now say so, with the measured ranges.
- **Confirmed sound:**
  - the streamed listing: a byte-identical digest; records across chunks;
    early stop with no Git left running; every error path;
  - persistence, including symlinked paths and malformed files;
  - the cost units;
  - profile separation;
  - Swift with older runtimes.

Its minor notes, applied:
- **Deleted files** no longer count toward the file limit; their paths are
  bounded at 64 MiB. Listing records are capped at 8 KiB.
- **`read_plain`** opens with `O_NONBLOCK` and reads only regular files, so a
  FIFO can't block.
- **`last_run`** is decoded to its typed shape in the runtime (a damaged file
  is left out). Swift uses `Int(exactly:)`, with a test.
- **The setter** writes the repository's copy, then the project's. After
  that the call succeeds, and a refresh that can't start shows in the job.
- **The checkbox text** names the file limits (50,000 → 250,000), and the
  cost line reads "Last full map".
- **PROTOCOL** says the larger of the worker's and its largest Git child's
  peak, and the stale 25 MiB passages are updated.

**Confirmation: PASS.** The reviewer reran the probes on a fresh release
runtime:
- 4,720 present files among 55,280 deletions now map;
- 60,000 files still exceed the default, and map in 7.9 s with Read
  everything;
- the digest is unchanged.

Its wording note on the 64 MiB bound of deleted paths is applied to PROTOCOL.

Left as noted:
- **The setter's order:** if the project's file can't be written after the
  repository's copy was, a later re-add picks up the new value.
- **The deadline:** it stays 120 s for both settings. The case at both of
  Read everything's caps at once (250,000 files and 512 MiB) isn't measured,
  and is estimated at about 55–60 s.

## Not done

- **User acceptance (pending):**
  - the checkbox and its texts in Map coverage;
  - a re-map after turning it on;
  - the choice kept after a restart and after removing and re-adding the
    folder;
  - the "too large" message and its ⓘ.
