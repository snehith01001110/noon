# SM26 — the launch chain follows a deferred `let` and tuple assignment

Ticket: [map coverage review](MAP_COVERAGE_REVIEW_OCT14.md), SM26 (Stage 8 of
the [execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md)). Built on SM25. Model
check: the plan tags Claude Opus 5.5 / high; the session is Opus 5.5 / xhigh, a
match.

## The defect

Atlas's own `atlas → atlas-runtime` arrow (SM15.1) had disappeared. The launch
code moved into a `Task` closure. Now the looked-up URL is:
1. bound by `guard let bundled` in one branch of an `if/else`;
2. assigned through a tuple into a `let executable: URL, …` declared earlier
   in the closure;
3. passed to `RuntimeClient(executable:)` in a retry `while` loop.

The chain required the constant itself to reach the initializer later in the
same statement list. So Atlas got only `launch_unresolved`, and its
Interactions lens was empty. The pinned `atlas` oracle still passed, because it
pins an older snapshot.

## The change

- **`process_launch` follows a deferred `let`** (`deferred_calls`, version 2).
  - **The assignment:** after the lookup, in its statement list, the constant
    is assigned once into a local `e`, as `e = x` or at one tuple position.
  - **The declaration:** `e`'s nearest declaration before the lookup, within
    the same function or closure, is a `let` with no initializer.
  - **Never rebound:** `e` isn't rebound after its declaration.
  - **The call:** `T(label: e, …)` runs after the assignment on its path:
    later in the assignment's list, or after each enclosing statement up to
    the declaration's list. Loops and closures there count.
  - **Not followed:** a call in another branch, an assignment in a closure, a
    `var`, the constant assigned twice or at two tuple positions, and a
    rebinding. Each keeps the old refusal and note.
  - **The proof:** it adds "assigns it to executable" and "executable is a
    local declared with let, assigned once" between the lookup and the call.
- **Oracles:**
  - **The new case `atlas-current`:** it pins this repository at main
    `02c4af4`, with the `launches` relation and its ten cited lines. Its
    completeness covers `launches`. The old `atlas` case is unchanged.
  - **Corpus directories:** the runner and checker accept `--corpus` more
    than once, looking each case's checkout up by name. The checker lists a
    case found in none of them and checks its shape only, as the runner
    already skipped.
  - `verify.sh` checks facts through SM26.
- **Docs:** PROTOCOL (the deferred-`let` rule), the fixture README (repeated
  `--corpus`, the `atlas-current` corpus), and the UI checklist.

## Checks

Logs: `build/SM26/final.log`.
- **Totals:**
  - Rust 334 + 1, with Clippy and fmt clean;
  - citations checked for all 29 cases;
  - the corpus oracles at SM26: 28 pass and 1 skipped (APFS);
  - the Swift validator accepts the dumps.
- **Rust:** two new unit tests.
  - **Followed:** the app's shape, through a tuple or a direct assignment,
    with the proof's claims checked.
  - **Not followed:** six forms are refused (a `var`, a rebinding in the
    loop, the constant twice in the tuple, a second assignment, a call in the
    other branch, a declaration outside the assigning closure).
- **The oracles:**
  - `atlas-current` passes on SM26's runtime, and fails on SM25's runtime
    ("missing relation launches app -> runtime-bin"), so it guards the
    regression;
  - the old `atlas` case passes;
  - the whole corpus with both corpus directories, with citations checked.
- **Not run:** the app build and Core, since no Swift source changed.

## Review

A light fresh review (`build/SM26/review.md`) found three majors, all
repaired.
1. **A call the assigning path never reaches was claimed.**
   - **The defect:** a `return` or `throw` after the assignment, or an
     assignment inside a `guard`'s `else`, still let the call after the
     `if/else` count.
   - **The repair:** `after()` stops climbing after a level whose later
     statements hold a control transfer, and at a `guard` statement. The
     three shapes are refusal tests.
2. **The climbs were unbudgeted and quadratic in depth.**
   - **The defect:** depth 8,000 took 65.8 s.
   - **The repair:** both climbs stop at 64 levels and charge each level and
     each sibling scanned. A test with 8,000 nested `do` blocks runs in
     about a second in debug.
3. **The checker reported success with a checkout missing.**
   - **The repair:** a missing checkout is an error again, unless
     `--skip-missing` is given. The summary then names the skipped cases
     instead of saying all citations were checked.

Its minor note on comments is applied too: `tuple_values` reads the `value`
fields, so a comment can't shift a tuple position (a refusal test).

**Final confirmation: PASS.**
- **The probes:** the reviewer reran them on a fresh release runtime. The
  early exits are refused; conditional exits and calls before an exit are
  still followed.
- **Hostile depth:** 8,000 levels now take 0.5 s, down from 33–66 s.
- **The checker:** it gives the right exit code in every mode.
- **`atlas-current`:** it passes.

The reviewer also noted, for the backlog, an older SM15 cost: each walked
node can cost time in proportion to its depth. Both paths stop at `MAX_WORK`.

**Left as noted:**
- local types in the call region (SM15 has the same gap);
- `let directory = x, executable: URL` is refused, which is safe;
- the SM15 path's own linear cost at depth (a backlog note).

## Not done

- **User acceptance (pending):** Atlas's Interactions lens shows the arrow
  again.
