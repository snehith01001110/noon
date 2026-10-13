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
| Rust `cargo test` | 238 passed; clippy `-D warnings` and fmt clean |
| `fastapi_bindings_break_exactly_the_dependent_claims` | Alias import; settings default; non-literal prefix (relation kept, label withheld, note); reassignment (the second router, the first as `@L`); a shadowed name breaking only the later call; unused import (no registration); dynamic factory (note; nothing inside functions); a `!=` condition with `env_prefix`; serving through the image to the stage; binds to the service and from the engine; the validator note |
| `a_provided_setting_withholds_its_default_prefix` | A `.env` naming the variable withholds the default label; its value never appears |
| `hostile_python_stays_linear` | 10k routers, 1,000-deep nesting, a 5,000-field settings class with a 512-variable service, and a module past the node bound (noted). Release 2.5 s for two full runs |
| Live worker / protocol suites | 8 OK / 6 OK |
| Swift validator over 34 dumps | 34 `valid` |
| Core `swift test` | 202 passed. `runtimeComposeTierGivesTheSixServiceOverview` now also checks, on the runtime's own output: the package registration tree (6 edges, `/api/v1`, the conditional private router) and the app's `serves` |
| `test_architecture_projection.sh` / `test_architecture_map.sh` | 516 identical files / PASS |

No app source changed, so there was no app build.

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
