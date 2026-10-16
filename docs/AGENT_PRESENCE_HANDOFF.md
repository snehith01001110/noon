# Parallel agents on the map — handoff

October 15. The user asked to see exactly what each agent is looking at and
working on, with the agents in their own colors from the Noonlight theme
(`themes/noonlight-color-theme.json` in their site repository). The old agent
panel should become much smaller, "Agent 1", "Agent 2" and so on as tasks start,
and be renameable. A small colored token should move around the map as each
agent looks at and edits files. They also asked for whatever else helps run
agents in parallel: worktrees, diffs and visual cues.

## User decisions (asked October 15)

- **Remove the lane:** the 240 × 192 agent cards beside the map are gone. The
  token is the agent's presence on the map.
- **Numbering:** across all projects. A task keeps its number until it is
  removed, and a new task takes the lowest free number.
- **Also this round:** the roster, overlap warnings and colors everywhere,
  visuals first.

Plan: `~/.claude/plans/temporal-petting-lynx.md` (tickets T1–T8). The model
check matched: the user switched to Claude Opus 5.5 before implementation, and
the session's `/effort` was xhigh. Reviews ran as fresh subagents on the same
model.

## What changed

**Identity (`AgentIdentity.swift`, `AtlasStore`):**
- Each listed (non-archived) task holds a slot and is shown as `Agent N` or a
  name the user chose.
- The roster is saved in `agent-identities-v1.json` in the data folder, written
  atomically with mode 0600.
- An unreadable file is moved aside to `agent-identities-v1.invalid.json`,
  agents are numbered again, and the roster says so once. Names are cleaned
  (one line, at most 40 characters and 160 bytes; cleaning is idempotent), and
  loading cleans names instead of rejecting the file.
- Colors (`AtlasTheme.agentPalette`) come from the theme's terminal palette:
  `#d8a657`, `#7daea3`, `#a9b665`, `#d3869b`, `#e78a4e`, `#89b482`. Red stays for
  errors. Slots 7–12 have hollow dots, and the colors cycle after that.

**Presence (`ArchitectureOverlay`, `AgentChangeLedger`):**
- Touches carry time and kind (search < read < changed < edit). The overlay
  receives history too, and `presence` is each task's newest touch and its
  drawn node.
- Only live touches (5 s) light a card. The ring takes the color of the agent
  that touched it (`lastTouchBy`).
- Change sets feed a ledger:
  - the first set seen is the starting point;
  - a file that newly appears becomes a "changed" touch, keyed by path, so
    staging a new file doesn't count;
  - this is how Codex edits and command writes move an agent.

**Tokens (`ArchitectureTokenPlacement`, `AgentPresenceViews.swift`,
`WorkspaceCanvasView`):**
- **Where a token stands:** on the system owning its newest touch's file.
  Before any activity, it stands on the task's selected system, or in a column
  right of its project ("outside this view", also for undrawn owners and
  collapsed projects).
- **Named capsules along a system's top edge (October 16 revision):** every
  agent keeps its name and color instead of becoming a numbered disc or `+N`.
  They share one row's width; the row rises 13 pt above the border, clear of
  its title and chevron, and never higher, so it never covers the system,
  edge label or project title above. Agent-number order stays stable as
  activity changes. File details show only in capsules at least 180 pt wide,
  names in capsules at least 56 pt wide; narrower ones show the colored dot.
  [Revision handoff](AGENT_TOKEN_LABELS_HANDOFF.md).
- **Interaction:** tap opens the task, drag pans, and the context menu has
  Open Task, Show Changes and Rename Agent…. VoiceOver reads name, state and
  last activity.
- **Zoom:** the file name hides below 0.7×, and the name below 0.45×.
- **Movement:** tokens are keyed by session and scene. A live move springs and
  leaves a fading dashed trail in the agent's color. A new scene (Open, Back,
  collapse, relayout, re-pack) draws fresh tokens without animation.
- **Card badges:** a dot for each agent with work in that system.

**Everywhere else:**
- The navigator rows, attention inbox, inspectors and cleanup rows lead with
  the agent's dot and name, and the prompt comes second.
- Find, the inbox and the Tasks filter match agent names.
- The task header renames in place, bound to the task it began on. Rename
  Agent… opens one shared dialog.

**Roster (bottom left):**
- Each agent on the canvas with its state and last activity ("Read X in
  AtlasCore"), files changed, and the agents it shares files with.
- Row click opens the task, and Locate centers the map on the agent.
- It collapses to colored dots, and is hidden below 520 pt.

**Overlaps:**
- `InspectionCoordinator.overlapPartners` gives, per task and changed file, the
  other tasks that changed it.
- The Changes list marks "Also changed by Agent 2", and the merge check, merge
  sheet and area inspector name the agents.
- A system's badge shows two overlapping agent colors with the count. Still
  "potential overlap, not a confirmed conflict".

**Changes from the plan:**
- Tokens use the top-edge strip instead of stacks down the card's side; the
  October 16 revision splits a crowded strip's width.
- The file shows while the task runs, instead of for 8 s.
- The card badge stays where it was.
- T6 and T7 shared one commit and review.

## Commits

| Commit | Ticket | Review |
| --- | --- | --- |
| `5d77eaf` | T1–T2 presence model, ledger, placement, overlap counts | PASS (minor notes applied in `e0eee1a`) |
| `85d71bb` | T3 identities, palette, store | PASS (notes applied in `6571bd7`) |
| `e0eee1a` | T4 tokens, lane removed | FAIL: 2 majors (drag opened the task; scene changes animated) → `7f813b1` |
| `1633f67` | T5 names everywhere, rename | FAIL: 1 major (a rename could land on another task) → `7f813b1` |
| `422f03a` | T6–T7 roster, named overlaps | PASS (notes applied in `614950d`) |
| `7f813b1` | repairs for T4 and T5 | confirmation PASS: all three majors resolved, nothing new (its notes applied in the docs commit) |

## Checks

- `swift test --package-path Core --filter "AgentPresenceTests|AgentIdentityTests|ArchitectureOverlayTests|ArchitectureTaskContextTests"`:
  26 tests pass on the final source.
- Full `swift test --package-path Core` on the repaired source: 251 tests
  pass (the live runtime and layout-helper tests skip without their
  environment; their code is untouched).
- `bash scripts/test_architecture_map.sh`: PASS.
- `bash scripts/test_inspection_coordinator.sh`: exit 0, including the new
  overlap-partner check. The real-runtime case is skipped without
  `ATLAS_RUNTIME`.
- `bash scripts/test_session_inspector.sh`: 6 fixtures pass.
- The private Debug build succeeds with no Atlas warnings, and `codesign
  --verify --deep --strict` passes (last: `build/AgentPresence/final-build.log`).
  Command:
  `xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug
  -derivedDataPath build/AgentPresence/Debug -destination
  'platform=macOS,arch=arm64' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=-
  DEVELOPMENT_TEAM= PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.agentpresence build`.
- Reviews: `build/AgentPresence/review-*/review.md`.
- **Unchanged scope:** the runtime, protocol and Rust code are untouched, so the
  Rust and live runtime suites are reused.

## Limits

- **Change sets have no per-file times.** A file counts once, when it first
  appears (within a few seconds), at the time Atlas notices it. A further edit
  to an already-changed file only moves Claude's agent (hooks); Codex reports no
  edits.
- **Numbers grow with history:** stopped tasks still listed keep theirs.
  Removing a task frees its number.
- **Crowding:** five or more agents parked beside a collapsed project can reach
  the next project's header. Above about 1×, a focus group's own badge can sit
  under its tokens.
- **Uncommitted new files:** two agents creating the same uncommitted file show
  the overlap mark on the map, but not in Changes or the roster. That follows
  the existing count, whose file IDs skip untracked files; this is a follow-up.
- **Keyboard:** tokens aren't in the Tab order. With the keyboard, open a task
  from the navigator or the Agents list, which shows from a 600 pt canvas.
- Visual acceptance belongs to the user: the checklist's "Agents on the map".
  No app launch, screenshots, push or publication.
