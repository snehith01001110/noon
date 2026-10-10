# L08.A18 — preserve space for projects that are still loading

Standing user-declared GPT-6.1 Sol / High campaign override; observed parent setup unknown. Required fresh review follows the frozen candidate. No production launch or user repository/session operation.

## Problem and contract

Actual L09 dense native acceptance at shipping `431d60c` showed newly loaded project cards overlapping saved cards. Fresh `/root/l09b1_cpu_review` independently reproduced L09B1-R1 with actual Release graphs: new eight projects arriving before two saved projects produced 60 overlapping node pairs; saved-first and explicit Arrange controls produced zero. CPU/indexing budgets passed separately, without closing placement or native latency acceptance.

The engine filtered saved coordinates to currently loaded nodes. WorkspaceModel retained unloaded project coordinates separately, so those coordinates occupied no space when placing a new graph. Keep finite coordinates for unloaded or evicted projects reserved until their snapshots arrive. Preserve surviving manual coordinates, session selection and runtime ownership. Reserved coordinates must not appear as visible nodes, routes or graph bounds. A loaded empty/changed graph prunes removed areas; authoritative project removal releases its reservation.

## Change

GraphLayoutEngine accepts separate space reservations. Ordinary placement and scoped/all Arrange avoid unloaded project space without returning those reservations as loaded structure. WorkspaceModel passes reservations only for projects without a current snapshot, keeping its existing persistence and authoritative removal behavior. Existing calls without reservations retain their layout behavior.

## Verification and evidence

`build/L08A18Evidence/contract.json` records the phase before implementation. The new persisted late-arrival model regression failed on original production code with “new project overlapped a late arriving saved graph” (actual shell exit133), then passed after repair (actual exit0). Original failure and process receipts remain. Added Core tests cover invisible/invalid reservations, new-node occupancy without moving survivors, and scoped/all Arrange. Compiled model checks cover both arrival orders, persistence, session selection, eviction, empty graph pruning and authoritative project removal.

Full frozen-candidate regression/all20 archive upgrades, signed isolated build/runtime/Core checks, optimized actual dense graph reproduction, matching native rendering/relaunch and independent review remain pending. Current stays on the accepted `431d60c` source until these gates pass; no Current executable launch. Native profiling already captured for the old candidate remains separate evidence under `build/L09BEvidence/`; it is not substituted for acceptance of this repair.
