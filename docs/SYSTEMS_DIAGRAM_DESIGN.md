# Systems diagram contract — L02

> **Superseded in part (October 12, 2026).** The sentence below stating that the
> first implementation introduces no automatic endpoint/service/database/deployment
> discovery, and the manual declared-role/area-editor design, are superseded by
> [the systems-map execution plan](REPO_SYSTEMS_MAP_EXECUTION_PLAN.md), which
> redesigns the map in place with evidence-based automatic analysis and removes the
> editor at SM13. The evidence rules, node vocabulary for source groups, agent-card
> separation and interaction constraints here remain valid until that plan replaces them.

October 9, 2026. Status: independently reviewed and passed at `67e18c4` by fresh `/root/s1_design_review` (GPT-6.1 Sol / High); evidence `build/L02ReviewEvidence/review.md`. Uses the standing GPT-6.1 Sol / High campaign override. The [launch audit](LAUNCH_AUDIT.md) establishes the problem and release limits. This is an inspectable native design using the current SwiftUI/AppKit canvas, not a replacement renderer or an AI architecture scan.

## Current pipeline and the specific problem

`code_map` obtains bounded Git inventory → `graph_config::discover` assigns single-primary source/logical groups → language adapters produce located static references → `graph_index`/cache publish retained generations → Core decodes graph/schema/generation/coverage records and the native inspection coordinator validates reply ownership/revision and file namespaces → the workspace layout ranks topology and preserves placements → native canvas projects groups, filtered routes and independent session overlays → GraphInspector pages source membership and edge evidence.

Existing code already supplies correct directed relationship evidence, selected-neighbor highlighting, coverage, pan/zoom, saved geometry and editable membership. Native baseline `build/L11Evidence/native/01-overview.png`, `07-area.png` and `08-edge.png` shows the missing meaning: baseline directory nodes show a folder icon/name and either a file count or activity; logical/user/Python-family nodes already have a distinct symbol, which by itself does not explain their grouping basis; most origins have no explanatory label. A user must infer whether a node is a user area, a conventional source folder, a discovered package folder or a fallback directory. Repeated names need parent context. Activity can replace contents information. Neither filename nor import is proof of a deployed service/database or runtime interaction.

## Meaning of each visible object

| Object | Guaranteed meaning and label | Proof and interaction |
| --- | --- | --- |
| Project container | Registered Git repository; project name, disclosure, coverage affordance | Existing registered root/common-directory identity. Selecting/focusing changes presentation only. No cross-project edge inferred from shared name/technology. |
| Ordinary source node | `Source group`, `Directory`, `Python package folder`, `Python module family`, or `Named area`, chosen from exact current grouping kind/origin | Details explain the basis, parent/path context and current membership. Unknown/legacy origins use `Source group · basis unavailable`, with inspectable raw origin; never upgraded to architectural certainty. |
| Declared role on a named area | `Application`, `Service`, `Module`, `Storage`, `External dependency`, or no role, explicitly selected by the user | Badge/detail says `Declared by you`. It is an annotation of an existing logical area, not discovery of deployment, access or runtime endpoints. No guessed role from names or imports. External role does not make local members remote resources. |
| Static analyzed connection | Source → referenced area, with existing `GraphEdge.typeLabel` and reference count | One selection opens located revision-bound evidence. Import/resource/type references stay distinct. Self-area references remain inspectable in details/search even when not drawn. Unsupported/dynamic cases remain unknown; missing edges do not mean no dependencies. |
| Agent/workspace card | Separate session identity and provider/process observation, linked through verified workspace changes/observations | Existing dock/inspector, requested scope versus observed reads/edits versus baseline diffs. Role/group changes never alter scope, sessions, provider permissions or execution. |
| Folder/project boundary | Membership/hierarchy only | Not a dependency. Preserve distinct native container/header styling; no arrows for containment. |

The first implementation does not introduce automatic endpoint/service/database/deployment discovery or a separate remote-dependency graph. Evidence-backed manifest/package expansion may follow only as its own scoped contract. Existing source folders and explicit roles provide a truthful architecture vocabulary now. User-added cross-project relationship editing remains the separately deferred G10-G scope unless an actual launch need emerges.

## Native layout and drill-down

```text
Toolbar:  [sidebar] [All projects v]        [Find…]     [Attention] [Layout v] [+ New task]

Projects / Agents     Project · coverage                          Details
                      ┌──────────────────────────────────────┐   Name
Project list          │  Name              →  Referenced name │   Source group / declared role
                      │  Source group         Named area      │   Parent / grouping basis
                      │  12 files             8 files         │
                      │  compact activity when observed       │   Files / Relationships / Agents
                      └──────────────────────────────────────┘   Located evidence / coverage
                      Independent agent card outside source groups
```

At ordinary zoom, each node shows a name, a compact kind/declared-role label and its file count. Current observed activity appears separately without replacing what the node contains. Labels are not permanently expanded into explanatory paragraphs. Larger logical names can use two lines; context remains in details/tooltips. Use a small consistent symbol for source group versus declared role; status colors remain reserved for selection, attention, failure and success.

Project header occupies a dedicated visible strip above nodes. Verify settled initial load, Fit, node drag, sparse/dense projects and low zoom; do not let a clamped unscaled header obscure a scaled node title. Overview below current 40% threshold remains project summary, with access through search/list. Dense routing remains bounded; route-unavailable notice and ambiguity chooser are preserved.

Selecting a node highlights immediate neighbors and shows three factual sections: what it is (kind, optional explicit role and grouping basis), what it contains (paged files), and what references it/what it references (typed directional relationships). Existing observed agents/requested tasks are separate. Selecting a connection shows direction, type, exact file/location/config proof, generation and partial/stale/unavailable states. Selection and filtering preserve saved positions. Opening terminal/diff, hiding panes or changing project focus preserves runtime ownership and unsent terminal input.

## Selected bounded implementation

**L03.A — grouping/meaning contract.** Start with Core presentation of the existing kind/origin fields; fill the missing source-layout/directory/user/legacy explanations without inferring package semantics. Add an optional explicit role for logical areas through the authoritative graph configuration and existing editor mutation path, if that part of the design passes independent review. Roles are validated against a closed vocabulary and exact project-owned logical identity, persisted atomically with the configuration revision, projected to the matching area only, and never inferred for directory groups. Existing logical IDs/memberships/file IDs/topology/baselines are unchanged. Old configuration defaults to no role; absent/stale/unknown input fails closed or stays visibly unavailable rather than resetting source data. Deleting an area deletes only its metadata/role and follows existing fallback membership behavior.

Files: Runtime `graph_config`/graph projection and protocol docs only if adding the reviewed role field; Core `GraphProtocol`/new pure presentation projection; fixture corpus/config tests. No new language resolver, setup script execution, session operation, source-file mutation or broad schema replacement. The exact wire/config compatibility and byte bounds must be pinned in A's implementation handoff before downstream native use.

**L03.B — native presentation.** Consume reviewed A in area nodes, GraphInspector and GraphAreaEditor, add kind/role/basis details and role picker, maintain compact file/activity hierarchy, fix reproduced header/title overlap and selected-edge label crowding, and preserve keyboard/search equivalents. Reuse source grouping and routed evidence; do not reorganize graph placements merely because labels or activity changed. Pane controls belong to L05.A and visual polish to L05.B, with shared canvas changes coordinated.

Each implementation slice has its own fresh independent review and relevant full regression/native checks. Review A before implementing B. If review rejects the role contract, repair that bounded design rather than silently substituting guessed roles or expanding analysis scope.

## Positive, negative and recovery acceptance

- Atlas source and disposable Web/CLI/mixed fixtures: each visible node identifies its grouping basis, shows its actual members, and opens actual typed incoming/outgoing evidence. Record native before/after views; no demo claims installed-provider evidence.
- Python package/family, source-layout, directory fallback, user logical area, missing/unknown legacy origin and unsupported-language inventory: labels make only the exact supported claim. A directory named storage/service/database cannot automatically receive an architectural role. Same names in different projects never produce relationships.
- Explicit logical role create/change/clear/delete, invalid role, directory-role refusal, wrong project/ID, stale revision, persistence/relaunch and old configuration compatibility: user choices affect only the intended metadata/area, not memberships, file identity, saved geometry, session scope or source contents. Corrupt configuration stays preserved/unavailable.
- Existing relationship categories/resolvers, self-area references, cycles/back edges, dense/shared routes, disconnected projects, filters, missing/stale evidence and revision-bound paging remain correct. No import is described as runtime call/data flow.
- Minimum 1120×720 window, overview/normal zoom, long names/context, header clearance, selected-neighbor contrast, keyboard search and AX labels. Test graph responsiveness with simultaneous retained sessions and output, and exact before/after PID/marker/unsent input/baseline/source HEAD continuity.
- Behavior tests verify truthfulness, forbidden role inference, project ownership, persistence/error paths and existing graph contracts; do not add tests that merely count label strings in view source. Native captures establish rendered labels/evidence access, not full architecture, performance or spoken VoiceOver acceptance.

Review prerequisites: role capability negotiation, exact authoritative user-area ownership (automatic Python families are ineligible), bounded persistent-role validation, strict-decoder downgrade preservation and immutable generation identity. Freeze exact wire/bounds in A; old runtime readers are not transparently compatible with an added persisted field. Complete/review L04's native interaction plan, then L03.A. L09/L10/L11 final candidate gates remain separate.
