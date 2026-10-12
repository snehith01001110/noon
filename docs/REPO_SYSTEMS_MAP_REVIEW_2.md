# Systems-map plan — second review

October 12, 2026 · Planning review requested by the user ("make sure it is as
good as we can make it") · Reviewed commit `bda34ab`.

**Outcome:** the first-review plan had sound contracts but relied on a layout
result that was never measured the way it was described, left the new RPCs on
the client's fatal-timeout path, under-sized its worker I/O, and had no bridge
from map entities to the task-scope validators. The user answered seven
product questions that change the shape of delivery: one map redesigned in
place (no preview toggle, legacy editor removed), agent overlay in the first
checkpoint, TypeScript and Swift/Rust as priority stacks beside Python/Compose,
Opus implementation and review, and a v1 release that waits for the full
redesign. [The execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md) is rewritten
as Opus-sized tickets with verified ground truth.

**Method.** Session metadata reported Claude Fable 5.1; effort was not
reported. Three read-only reconnaissance agents inspected the runtime, the app
and the research workspace; the parent spot-checked the critical anchors
(`RuntimeClient.swift:190-204`, `server.rs:569-615`, `task_scope.rs:21-50`,
`swift_modules.rs:33`, `graph.rs:709-726`, `scripts/build-runtime.sh`,
`project.pbxproj`). No build, test run, app launch, provider launch, network
fetch or repository mutation occurred. Disk free was about 828 MiB.

## Findings

Numbered P1 (would produce a wrong map or block delivery) and P2 (correctness,
determinism or packaging). "Verified" means read in the named file this review.

1. **P1 — The readable overview was flat, not compound (verified).** The only
   layout that fit 1100 × 650 at 1:1 was a four-node flat graph with the backend
   as a childless 280 × 256 reserved box; component previews were drawn by hand
   (`design/compact-overview-followup.svg`, `results/fastapi-compact-overview-RIGHT.layout.json`).
   Every compound layout shrank text to 1.6–7.5 pt. The plan now lays the
   overview out as fixed-size cards with previews rendered inside; nesting is
   reserved for focus scenes.
2. **P1 — ELK's order sensitivity was not tested (verified).** `probes/layout.js`
   reversed the input and then sorted it before calling ELK, so ELK received
   identical input every run. Geometry was compared as raw doubles and outputs
   carry engine-only `$H` fields. SM02 canonicalizes by byte order, quantizes to
   0.5 pt, strips `$H`, and feeds real permutations.
3. **P1 — New RPCs would bypass SM00 (verified).** `RuntimeClient.swift:202`
   closes the runtime and every session when any method outside the seven
   inspection methods (or the activity/workspace sets) times out. SM05 registers
   `project.architecture.*` with a non-fatal policy.
4. **P1 — Map entities cannot scope tasks (verified).** Both `task_scope.rs:27`
   and `TaskScope.swift:17-33` accept only `dir:|logical:|module-family:` IDs.
   SM06.0 publishes a fallback tier whose `source_group` entities carry the
   existing area IDs, so every repository has a map and task scoping keeps
   working until SM12 adds `architecture_task_context_v1`.
5. **P2 — Worker I/O (verified).** The `workspace-create` template caps stdout at
   16 KiB (`server.rs:604`); a facts frame will exceed it. The worker writes a
   checksummed file and prints a one-line status. Replies have no size cap in
   the protocol, so reads are cursor-paged by design.
6. **P2 — Timer pump risk (verified).** ELK's GWT runtime rethrows errors through
   `setTimeout` and routes every layout through it; a hostile graph spins
   synchronously. SM02 bounds the pump by wall clock, captures exceptions, and
   the parent SIGKILLs after SIGTERM. No load time, memory or JIT behavior had
   been measured; SM02 measures and decides the entitlement by threshold.
7. **P2 — Packaging (verified).** No `.entitlements` file exists; one Xcode
   target; the runtime is embedded by a script phase. SM02 embeds the helper the
   same way rather than adding a target.
8. **P2 — Existing parsers (verified).** A bounded OpenStep `project.pbxproj`
   parser exists in `swift_modules.rs`; `toml` is present; no YAML crate exists
   and `serde_yaml` is deprecated upstream. SM06.3 reuses the parser; SM10.1
   pins a maintained YAML crate with caps.
9. **P2 — Determinism tests are thin (verified).** No cold/warm, shuffled-
   inventory or cross-process tests exist on either side; Swift `Dictionary`
   order is per-process random. SM01/SM04/SM05/SM07 add them.
10. **P2 — L02 contract conflict (verified).** `SYSTEMS_DIAGRAM_DESIGN.md:22`
    forbids automatic discovery "in the first implementation". It now carries a
    superseded banner.
11. **P2 — No accessible outline exists (verified).** Only on-screen nodes at
    zoom ≥ 0.4 are in the AX tree. SM07/SM08 build the outline model and view.
12. **P3 — Dead views.** `CodeMapView` and `LiveCodeMapView` are compiled but
    unreferenced; SM13 removes them with the editor.

## User decisions recorded in this review

| Question | Answer |
| --- | --- |
| Layout engine | ELK helper primary; native engine measured on the same fixtures as a real fallback. |
| Priority stacks for Checkpoint A | Python + Compose, TypeScript/Node, Swift + Rust; "as many as possible". |
| Replacement | "There's no old and new map. We are just redesigning the map." Replace in place; remove the legacy map, area editor and declared roles (data preserved). |
| Agent overlay | In Checkpoint A. |
| Release coupling | v1 waits for the full redesign (Checkpoint C). |
| Disk | The user frees space before implementation. |
| Review model | Fresh Opus subagent per ticket. |
| Implementer | Claude Opus (tickets written for an Opus agent). |
| Corpus | Cloning popular open-source repos into helpatlas is authorized (SM03 names three TypeScript candidates). |

## Changes made

- Rewrote the execution plan as 19 tickets (SM00–SM18, with SM06.0–.3 and
  SM10.1–.2 sub-tickets), each with ground truth, work, pass, scope and review
  focus; retagged model to Claude Opus 5.5 / high.
- Added this review; banners on `SYSTEMS_DIAGRAM_DESIGN.md` and the research
  plan; updated AGENTS.md's systems-map paragraph, the worktable and the log.

## Unresolved gates

- SM02 measurements (JSC start time, JIT need, order sensitivity) and the
  engine decision memo.
- Worker performance at 2,500 files and the consistency check (SM04/SM05).
- All UI acceptance is user-owned and unperformed.
- Disk space for builds and corpus cloning.
- The release-readiness queue's own blockers (launch delay, notices,
  notarization) remain open and are not resolved by this plan.
