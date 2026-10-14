# SM22 — the Python imports lens

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM22 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM21. Model
check: the plan tags Claude Opus 5.5 / high; the session is Opus 5.5 / xhigh, a
match.

## The defect

The dependency lens was JavaScript and TypeScript only. A Python project such
as paloma-data, a Typer CLI with 119 internal imports across 34 modules, showed
its folders with no arrows between them.

## The change

- **`python_index` architecture mode** (`Analyzer::for_architecture`): the
  caller's deadline and a per-file parse time replace the legacy 3 s and 100 ms
  limits. The map uses 60 s and 5 s as safety limits, so the deterministic
  budgets (bytes, records, nodes, 2 million resolution steps) decide what is
  read, whatever the machine's speed. The legacy graph is unchanged.
- **Adapter `python_imports`** (`Runtime/src/architecture/pyimports.rs`, full
  tier). It follows `web_imports`:
  - each file belongs to its owner by the publication's ownership rule;
  - there is one `imports` relation per owner pair;
  - the proof cites up to 16 statement lines, with Python's universal
    newlines, and `evidence_count` counts all of them.
- **What it parses:** only content that was read. An unread module still
  resolves as a target, while a package whose initializer wasn't read
  withholds resolution through it.
- **Notes, in plain words:** imports inside functions, conditions or `try`
  blocks; dynamic imports; built-in and installed packages; unresolved and
  ambiguous imports; `setup.py` projects.
- **The full tier:** it gets what the web imports leave of the budget. When the
  publication is too large, both import adapters are left out together, each
  with a note (`extend` now takes several omissions).
- **Oracles:** the new synthetic case `synthetic/python-imports`, a src-layout
  CLI shaped like paloma-data.
  - Absolute, `..`-relative and package-level imports between `src/solo_cli`,
    `adapters` and `tests`.
  - Forbidden: a test-to-adapters arrow, and the settings text.
  - Completeness on `imports`.
  - The nested-imports note.

  The ticket grammar now runs to SM27, and `verify.sh` checks facts through
  SM22.
- **Docs:** PROTOCOL, the support matrix and the map guide.

## Results (read-only, private runtime)

| Repository | Python import relations | What the user sees |
| --- | --- | --- |
| paloma-data | 19, between `src/paloma_data`, its `adapters`, its module families and `tests` | The opening view (the application's inside) draws 6 arrows. `src/paloma_data`'s inside draws the rest. |
| FastAPI template | 20 in the backend (`routes → api`, `crud → core`, `backend/app → core`, `backend/tests → backend/app`, …) | The registrations are unchanged (6 `registers`), and the overview is unchanged because the imports sit inside the backend. |

## Checks

Logs: `build/SM22/final.log`.
- **Rust:** 312 + 1, with two new unit tests (owner pairs with CRLF spans and
  plain-word notes; order independence).
  - Clippy first failed on one complex tuple type. That was fixed and
    rechecked clean, and fmt is clean.
- **Oracles:** the corpus at SM22, 24 pass and 1 skipped (APFS), including the
  new synthetic case. Citations are checked against the pinned commits. The
  Swift validator accepts all 48 dumps.
- **Suites:**
  - the live suites (worker, protocol, refresh, determinism, task context);
  - the legacy Python and graph suites, unchanged by the new mode;
  - Core 234 with the runtime and helper;
  - the projection cross-process check.

## Review

A light fresh review (`build/SM22/review.md`) found two majors, both repaired:
- **False reasons and wrong units in the coverage notes.**
  - **The defect:**
    - a Poetry project was blamed on `setup.py`, and its count was files,
      not imports;
    - a star import in an `__init__.py` was described as "changed import
      paths";
    - the 200,000-node budget was reported as the time limit.
  - **The repair:** each code now has its own sentence, naming its cause and
    its unit (imports, Python files or `pyproject.toml` files). The
    configuration sentence includes Poetry and other build backends. The docs'
    withheld lists say the same. A new unit test checks the Poetry and
    star-import notes.
- **Map coverage showed the raw `python_imports`.**
  - **The repair:** it now reads "Python imports", with a UserText test line.

**Also applied:**
- the reviewer's suggestion to pin the FastAPI backend in the oracle:
  `fastapi-default` has four SM22 `imports` facts (`routes → api`,
  `api → routes`, `api → core`, `backend/app → api`), with their folder
  groups, cited at the pinned commit;
- the reviewer confirmed all 20 FastAPI relations from the source, with
  registrations unchanged.

**Checks after the repairs:**
- Rust 313 + 1, Clippy and fmt clean;
- the corpus oracles at SM22, 24 pass and 1 skipped, with citations checked;
- Core's UserText and architecture tests (64).

**Left as observed, not changed:**
- one `try:` or star import in a top-level `__init__.py` withholds imports
  through that package. That is the resolver's existing rule, and narrowing it
  would be a scope change;
- the rare subproject-root resolution;
- spans from the line start;
- the "imports ." claim;
- each import adapter's own 60 s window.

## Not done

- **User acceptance:** the UI is the user's to accept (pending): paloma-data's
  arrows.
- **Rust and Go:** the same pattern (`rust_index`, `go_index`) waits for the
  user's word, per the October 13 decision on file-level lenses.
