# SM12 — Architecture task context — October 13, 2026

**Result:** a new task can capture systems selected on the map as explicit
context.
- **Selecting:** in New task, **Systems (optional)** lists the current map's
  entities, up to 16. A system selected on the canvas is preselected.
- **Capture:** the runtime checks it against the map it came from and saves it
  once with the draft. Launches carry exactly that capture, even after the map
  changes.
- **Prompt:** providers that take a prompt get a labeled "selected systems"
  block after the instructions (and after any requested areas).
- **Shown on:** the draft's Run sheet, the session inspector and the agent
  card. On the map, the session's card anchors to the first selected system.
- **Older data:** existing drafts, sessions and scopes are untouched and still
  launch.
- **Older runtime:** an older runtime is never sent the field; its tasks carry
  no systems, never a reinterpreted scope.

**Ticket:** [execution plan §SM12](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md); ground
truth G13.

**Model:** Claude Opus 5.5 / xhigh, Ultracode off. This matches the plan's Opus
high+ tag.

## Source

- **`Runtime/src/task_context.rs`** (new):
  - **`Context`:** project, publication and systems (ID, name, kind, owned
    paths).
  - **`validate`:**
    - 1–16 distinct systems;
    - ID grammar;
    - names: non-empty, at most 256 bytes, no control characters;
    - entity kinds;
    - safe paths;
    - 16 KiB.
  - **`matches`:** each system exists in the named publication with the same
    name, kind and owned paths.
  - **`block` and `effective_prompt`:** instructions, then the scope block,
    then the systems block.
  - The `CAPABILITY` constant.
- **`database.rs`:** `Session.requested_context` (serde default, skipped when
  none), `draft_context`, and snapshot drafts carry it.
- **`server.rs`:**
  - `hello` advertises `architecture_task_context_v1`.
  - **`draft.save`:**
    - validates the structure;
    - an idempotent retry must match the saved capture;
    - a new draft's capture must match a retained publication of the project;
    - persists `draft_context:<id>` in the same transaction.
  - **`draft.remove`:** deletes it.
  - **`session.start`:**
    - validates the structure;
    - the effective prompt includes the block when `integration` is set;
    - an existing session must match;
    - a draft launch must carry the draft's exact capture;
    - a launch without a draft is checked against a retained publication.
- **Core:**
  - `TaskContext.swift` (new): `ArchitectureTaskContext` (the same validation,
    `capture(projectID:publication:entityIDs:)`, a byte-identical `block`, and
    `effectivePrompt`), plus `TaskRequest.draft`, which omits the field without
    the capability.
  - `DraftRecord` and `SessionRecord` gain `requestedContext`.
  - `RuntimeClient.supportsTaskContext()` is reset on every handshake.
  - `TaskCreationContext` carries a selected `entityID`.
  - `ArchitectureOverlaySession.requestedEntityIDs` anchors a session before
    legacy areas.
- **App:**
  - **`AtlasStore`:** `taskContextAvailable`. `saveDraft`, `runClaudeTask` and
    `launch` carry the capture, sending it only with the capability, and a
    launch carries exactly what its draft saved.
  - **New task:** the Systems picker from the current scene's outline replaces
    target areas when the runtime supports it and the map is loaded. The legacy
    areas picker remains otherwise.
  - **Display:** the Run sheet shows the systems and an exact preview of the
    instructions sent. The session inspector and agent card show them, and the
    overlay anchors to them.
- **Docs:** PROTOCOL's methods table, plus a new "Selected systems" section.

## Checks

| Check | Result |
| --- | --- |
| `scripts/test_task_context.py` (new, live runtime, `ATLAS_PRE_CONTEXT_RUNTIME=build/SM12/atlas-runtime-pre-sm12`, built from main `24e1a53` before SM12) | 5 OK |
| — capability, capture, retries, removal and restart | The draft keeps its capture across a restart after the map changed; launching it carries the capture; `draft_context:<id>` is removed with the draft; the session keeps the capture after a restart |
| — refusals | Stale (renamed), missing, foreign-publication, foreign-project, 17 systems, oversized and unsafe paths are all refused, leaving no draft, session or workspace. A map whose records are unchanged keeps the same publication, so a capture stays current; a changed map refuses captures from the old one |
| — launch matching | A retry without the capture is a "different launch"; another launch of the draft without it "does not match" |
| — prompt | For a Claude-observed launch: instructions, then the areas block, then the systems block, byte for byte; nothing is injected into the workspace |
| — migration | On the pre-SM12 runtime: the capability is absent; an old draft and session are created; the old runtime refuses the new field. After upgrading, both are untouched (base commit, output), the draft has no context, and it launches |
| `test_task_scope.py` / `test_architecture_protocol.py` / `test_runtime.py` | 7 OK (1 pre-existing env skip) / 6 OK / 56 OK |
| Rust `cargo test` | 247 passed; clippy `-D warnings` and fmt clean |
| Core `swift test` | 206 passed. New: `ArchitectureTaskContextTests` (4): capture from the real FastAPI output, mirrored validation, a prompt byte-identical to the runtime's unit test, wire names, capability-gated requests, anchoring, prefill, and client negotiation with and without the capability. The SM08 prefill expectation is updated: an entity selection also preselects the system |
| App shell tests (architecture map, coordinator, graph shell, session inspector, workspace recovery, layout workspace) | All pass (the coordinator's real-runtime part skips without `ATLAS_RUNTIME`, as before) |
| Private Debug build (`build/SM08/DerivedData`) | `BUILD SUCCEEDED`. Not launched |

## Review

One light fresh review of `1d0b40b` found one major, in the New task sheet.
It confirmed:
- decoding of old data unchanged;
- atomic insert and remove;
- validation that refuses foreign or stale captures but never a saved draft's
  launch or a retry;
- capability gating, with `launch(draft:)` acceptable;
- a scope-only prompt that is byte-identical;
- JSON escaping that matches between Rust and Swift.

1. **Hidden area preselection.**
   - Cause: an area preselected from the navigator or the area inspector stayed
     selected but hidden once Systems replaced the area picker, and was still
     sent as a scope. With no legacy graph, it disabled Run with no reason
     shown.
   - Repair: with Systems shown, a selected area becomes the system carrying its
     `legacy_area_key` (`ArchitectureTaskContext.entityIDs(forAreaIDs:…)`), and
     no scope is sent. That covers both opening the sheet and the map arriving
     while it is open.
   - Unmatched areas are reported in the picker, and the warning now tells "not
     in the map" apart from "too large".
   - Test: `targetAreasBecomeTheirSystems`.

The stale SM12 note in PROTOCOL's "Notes for later tickets" is corrected.

**Confirmation** (`8efc947`): **PASS, no majors.** The reviewer rechecked every
NewTaskView path: preselected, map loaded before or during the sheet, legacy
picks, unmatched areas, project change.

After the repairs:
- Core 207.
- The Debug build succeeds.

## Limits

- **Picker contents:** the picker lists the current scene's outline entities
  (up to 500). Systems outside the current scene are reached by navigating
  there first.
- **No runtime support:** without the capability (or without a loaded map), New
  task offers the legacy target areas, which SM13 removes.
- **Old drafts:** a draft saved before SM12 has no systems, and a later edit
  cannot add them (drafts are immutable by ID).
- **User acceptance** of the picker, displays and anchoring is pending.
