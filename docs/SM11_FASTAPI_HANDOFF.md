# SM11 — FastAPI code-level slice — October 13, 2026

**Result:** the FastAPI map now has the code level.
- **The `app` package:** focusing it (in the whole repository) shows the
  registration tree:
  - `app.main:app` → `api_router` at `/api/v1`. The label comes from the
    settings default, with proof that no deployment or `.env` sets
    `API_V1_STR`.
  - `api_router` → the login, users, utils and items routers, with their own
    prefixes.
  - The private router, only when `FASTAPI_ENV == development`.
- **Serving:** the app `serves` `/` from the `frontend-build` stage. The proof
  runs from the `app.frontend` call through `FRONTEND_DIR =
  Path(__file__).parent / "frontend"`, the image's `COPY ./backend/app`, and
  the stage filling `/app/backend/app/frontend`.
- **Settings:** fields bind to the backend service's environment entries in
  the default context. The database engine binds to `DATABASE_URL`'s setting,
  whose `mode="before"` validator is noted as an unanalyzed transformation.
- **No new arrows:** none reaches the datastore, and there are no read/write
  claims.

**Ticket:** [execution plan §SM11](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md).

**Model:** Claude Opus 5.5 / xhigh, Ultracode off. This matches the plan's Opus
high+ tag.

## Placement (follows the oracle and SM07)

The app, routers, engine and settings are unhomed components and settings under
the `app` Python package. They are not under the `backend` Compose service:
- the oracle gives `pkg_app` as their parent;
- SM07 keeps a package's registration tree inside the package's focus scene.

In the default Compose overview, the code's `serves` and `binds` to
`frontend-build` and `backend` are relations leaving the scene, listed with the
scene's external relations and in the inspector. Showing the registration tree
inside the `backend` focus would need a service ↔ package bridge. That is a
projection decision for the user's Checkpoint A review, not a fact change.

## Source

- **`Runtime/src/architecture/python.rs`** (new, adapters `fastapi` and
  `binding` v1):
  - **Extraction:** tree-sitter-python into an owned form of module top-level
    statements:
    - imports (aliases, relative, star);
    - assignments, defs, and classes with `BaseSettings` fields, validators and
      `model_config`;
    - calls;
    - `if`/`elif`/`else` (as conditions) and `try` bodies.
  - **Bounds:** 200,000 visited nodes per module, nesting 48, and condition
    text up to 256 bytes. An unread module gets a note saying why.
  - **Program:** dotted names for files under each Python package root (the
    package directory and `src/`). Parsing is lazy and capped at 2,000 modules,
    and seeded by a byte prefilter. Per-module binder indexes make lookups
    logarithmic.
  - **Evaluator:** values for:
    - modules and external names;
    - FastAPI, APIRouter and engine objects (memoized per statement);
    - settings classes (inheritance, `env_prefix`, `case_sensitive`), their
      instances and fields;
    - strings, `__file__`, and `Path` arithmetic inside the repository.
  - **Rules:** as in PROTOCOL's new "FastAPI and settings adapters" section.
    - Image facts come from the Compose adapter (`ServiceImage`).
    - Provider checks use per-image environment maps and a per-directory `.env`
      name index (names only).
- **`compose.rs`:** exports `ServiceImage` per analyzed build: context, ignore
  rules, context copies, stage-filled paths and the declared environment with
  its cites. `image_path` maps a repository path into the image.
- **`packages.rs`:** `Builder::know` accepts earlier entities as relation ends;
  `Declarations` gains `images` and derives `Clone`.
- **`worker.rs`:** the full tier runs Compose, then the code level, with the
  remaining budget. `extend` merges any number of declaration sets with
  coverage per adapter (`compose`, `fastapi`, `binding`). Fallback is staged:
  without the code level, then without deployments, each with a note.

## Checks

| Check | Result |
| --- | --- |
| `scripts/run_architecture_oracles.py --ticket SM11 --corpus …` | 17 pass, 1 skip. Every SM11 fact passes, as do FastAPI's forbidden facts and its completeness: contexts, the datastore/channel/ingress/build_step kinds and the listed families, all checked at SM11 for the first time |
| Rust `cargo test` | 238 passed at `65b16bd`; 244 after the review repairs. clippy `-D warnings` and fmt clean |
| `fastapi_bindings_break_exactly_the_dependent_claims` | Alias import; settings default; non-literal prefix (relation kept, label withheld, note); reassignment (the second router, the first as `@L`); a shadowed name breaking only the later call; unused import (no registration); dynamic factory (note; nothing inside functions); a `!=` condition with `env_prefix`; serving through the image to the stage; binds to the service and from the engine; the validator note |
| `a_provided_setting_withholds_its_default_prefix` | A `.env` naming the variable withholds the default label; its value never appears |
| `hostile_python_stays_linear` | 10k routers, 1,000-deep nesting, a 5,000-field settings class with a 512-variable service, and a module past the node bound (noted). Release 2.5 s for two full runs |
| Live worker / protocol suites | 8 OK / 6 OK |
| Swift validator over 34 dumps | 34 `valid` |
| Core `swift test` | 202 passed. `runtimeComposeTierGivesTheSixServiceOverview` now also checks, on the runtime's own output: the package registration tree (6 edges, `/api/v1`, the conditional private router) and the app's `serves` |
| `test_architecture_projection.sh` / `test_architecture_map.sh` | 516 identical files / PASS |

No app source changed, so there was no app build.

## Review

One light fresh review of `65b16bd` found ten majors and no data-loss
blockers. All are repaired, each with a regression test. It confirmed:
- correct coverage per adapter in `extend`;
- correct evidence dedupe;
- the staged fallback;
- deterministic output.

**Untrusted input:**
1. **Quadratic `elif` conditions** (4.2 GB for 8,000 clauses).
   - Repair: conditions are shared per block (`Rc`). Past 16 they are one
     opaque marker, and the chain stops growing. Nothing under an opaque
     condition is claimed; it is noted instead.
2. **`collect_names` recursion.** Nested tuple targets overflowed the stack.
   - Repair: depth-capped; past the cap, later names are unknown.
3. **Quadratic settings inheritance.**
   - Repair: a parent-linked chain, 16 deep. Entities are only each class's own
     fields.
4. **A fresh `.dockerignore` budget per `image_path` call.**
   - Repair: image paths are memoized per (image, path) under one shared
     budget, and serves are deduplicated.

   Test: `long_chains_deep_targets_and_inheritance_stay_bounded`, which covers
   all four: 20,000 elifs, 30,000-deep tuples, 1,000 subclasses over 4,000
   fields, and 2,000 serves × 100 services under hostile ignore rules.

**False claims:**
5. **Rebindings in unread blocks** (`with`, `for`, `try` handlers,
   `else`/`finally`, `global`, walrus, `del`, chained assignment).
   - Repair: they are now unknown bindings. Chained targets alias the first
     target's object.
   - Test: `rebindings_in_unread_blocks_make_names_unknown`.
6. **Wrong variable names** (class keywords, dict or splatted `model_config`,
   v1 `Config`, annotation aliases, constructor arguments, validated prefix
   fields).
   - Repair: all of these now withhold the variable or the default label.
   - Test: `settings_variables_stay_unknown_when_configured_dynamically`.
7. **Missed providers.**
   - Repair: `ServiceImage` reports tracked `env_file` names and the image's
     Dockerfile `ENV` names. An untracked `env_file`, or the class's own
     non-literal or untracked `env_file`, makes the variable unknown.
   - Test: `env_files_and_image_env_provide_variables`.
8. **`environment_equals` on fields with defaults.**
   - Repair: it is used only for fields without a default (or with `None`)
     and without validators; otherwise the condition is an `expression`.
   - Repair: more than 16 conditions withhold the claim instead of
     truncating.
   - Tests: the updated `fastapi_bindings…` (a `None` default gives
     `environment_equals`; a defaulted field gives an `expression`).

**Secrets:**
9. **Literal values leaked through `expression` conditions.**
   - Repair: string literals are blanked when the condition mentions a
     sensitive name, and sensitive fields never give a default label.
   - Test: `sensitive_condition_literals_are_redacted`.

**Binds to the wrong service:**
10. **Binds and serves to services that don't run the code.**
    - Repair: they now require the service's command or entrypoint (Compose,
      else the image's `CMD`/`ENTRYPOINT`) to run Python.
    - Test: `services_that_do_not_run_python_get_no_binds`.

Found while repairing:
- Conditional `serves` ignored its conditions; it now carries them, or is
  withheld with a note.
- `None`, `True` and `False` are separate tree-sitter node kinds, and are now
  read.
- `@model_validator` handling:
  - in `after` mode, it marks the fields it assigns on `self`, so FastAPI's
    `EMAILS_FROM_NAME` is noted;
  - other model validators and root validators mark every field.

**Confirmation round 1** (`8ff20be`): M1–M10 were confirmed fixed. In release:
- 8,000 elifs: 43 ms.
- Inheritance: 90 ms.
- Serves: 14–20 ms.
- No leaks, false labels or false binds.

It found three new majors in the repair code, all fixed:
1. **Function locals.**
   - Cause: the `global` walk recorded every local of a top-level function as
     a module binder, so a handler's `r = 1` hid the module's `r`.
   - Repair: function bodies are walked as functions; only `global` is
     collected.
   - Test: `r7` in `rebindings_in_unread_blocks_make_names_unknown`.
2. **The serves × services memo grew with their product** (570 MB).
   - Repair: image paths are memoized per build (services built the same way
     share it). Carriers are found per build, and (serve, service) pairs are
     capped at 1M with a note.
3. **Quadratic validator scans.**
   - Cause: `self_assignments` copied and scanned the validator body once per
     stacked decorator.
   - Repair: it is read once per definition, scanning the source slice in
     place.

   Test for 2 and 3: `many_serves_services_and_stacked_validators_stay_bounded`
   (400 services × 3,000 served directories, 5,000 stacked validators), 0.5 s in
   release.

**Confirmation round 2** (`87738c5`): **PASS, no majors.** In release:
- The function-local cases register.
- 1,000 × 5,000 serves take 0.48 s and 44 MB.
- 15,000 stacked validators take 44 ms.

After the repairs:
- Rust 245; clippy clean.
- Oracles: 17 pass.
- The Swift validator accepts 34/34 dumps.
- Core 202 with the refreshed fixture; the cross-process check (516 files); the
  controller test.
- The live suites: 8 / 6 OK.

## Limits

- **SessionDep:** not linked to the setting. It is an `Annotated[Session,
  Depends(get_db)]` alias whose session comes from a function body; the
  oracle does not list it.
- **What is read:** only module top-level statements. App factories
  (`create_app()`) and routers built inside functions are unresolved and noted.
- **Settings sources:** `Field(alias=…)`, `validation_alias` and a non-literal
  `env_prefix` withhold that field's variable. `.env` names are read only from
  tracked `.env` files in the module's directory or above.
- **Image coverage:** the code is "in" an image only through that image's
  context copies. Volume mounts of source into containers are not followed.
- **Checkpoint A:** SM01–SM11 are done. User acceptance of the map on FastAPI,
  the TypeScript corpus (structure tier), ripgrep and Atlas is pending.
