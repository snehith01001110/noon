# Terminal panel, one agent list, composer — handoff

October 16. The user asked for:
- changes to the terminal on the right, made as responsive as possible ("when
  I resize it it currently glitches a bit");
- a better task composer at the bottom left;
- a rethink of the map's Agents roster beside the Tasks list ("take the best
  of both");
- notifications that clear when a task is opened ("if I click agent 1 or
  agent 2, its notification everywhere is still there");
- a minimal animation on a working agent's token;
- improvements they didn't mention but the app needs.

**Model check:** the work is tagged Claude Opus 5.5 / High. The session
reported Opus 5.5, but its effort couldn't be verified. The user chose
"Continue (override)" for this work.

## What changed

**Notifications clear when a task is seen** (`AtlasStore.acknowledgeViewed`):
- **When:** while Atlas is the active app and a task's details are on screen,
  Atlas sends `session.acknowledge` for it. This is checked on selection,
  pane changes, app activation and every snapshot.
- **Where it clears:** the amber mark disappears from the Tasks list, the map
  (tokens and card badges), the bell's count and the new Dock badge.
- **No flicker:** the change shows at once. Core's
  `AttentionAcknowledgements` keeps a snapshot requested before the runtime
  confirmed from bringing the mark back.
- **If refused:** the mark shows again, and Atlas retries after 5 s, not on
  every poll.
- **Waiting agents:** an agent waiting for an approval or input
  (`SessionRecord.awaitsUser`) keeps its amber state, its raised hand and a
  banner above its terminal. The bell's inbox lists it until it is answered,
  with new items marked.

**Resizing:**
- **Pane dividers:** they drag in window coordinates, so the width no longer
  jitters under the pointer. They follow from the first point, show the
  resize pointer and save the width once, on release.
- **No redraws while dragging:** before, each drag step saved the
  preferences file and redrew every view of the store.
- **The terminal host** (`TerminalHostView`) holds the emulator's grid while
  sizes change in quick succession (under 0.12 s apart). The grid stays
  pinned to the bottom left and clipped, with the terminal background behind
  it.
- **Settling:** once the size holds still, or a live window resize ends, the
  grid reflows once and the PTY gets that one size. Before, every step
  reflowed up to 5,000 lines and resized the PTY every 100 ms, so the agent
  redrew its screen for sizes it kept for a moment.
- **The size badge:** a "120 × 36" badge shows the size while resizing.
- **The PTY delay:** sizes are now coalesced over 50 ms, and a held drag
  drops a size that wasn't sent yet.

**One agent list** (`AgentTaskRow`): the map roster is gone, and its content
moved into the Tasks rows.
- **Each row:** the agent's name on a bar and wash of its color (October 16: no
  dot, and no first-message line; the task is in the tooltip), then what the agent is
  doing ("Read Map.swift in AtlasCore", as the map places it, through
  `AgentActivityBoard`) or its state. Below that: project, agent and files
  changed and "Merged into …". Shared-file context lives in Changes and the
  merge check; it is omitted from the row and its accessibility label.
- **Order:** running agents stay in number order, so rows don't jump. Finished
  tasks are listed newest first.
- **Hover actions:** Locate on Map and Remove. Both are also in the context
  menu (with Show Changes, Rename, Copy Branch Name) and in the accessibility
  actions.
- **Locate:** opens the agent's project if the map shows another one, and
  waits for its scene to be laid out.
- **The tab label:** the segmented control says "Tasks 2" while agents run.
- **Notices:** the agent-names notice now shows at the top of the list.

**Terminal panel** (`SessionInspector`):
- **The header:** the agent's name (rename in place), a colored status pill,
  Task actions, Focus and Hide. Below it, the task.
- **The tab bar:** Terminal, and Changes with its file count; project and
  agent on the right.
- **Banners:** an agent waiting for your answer; provider errors; a stopped
  task with changes ("Review Changes").
- **The status bar:** the branch (Copy Branch Name), whether the agent is
  observed, recent observations, Inspect workspace, requested areas and
  systems, and text size.
- **The Task actions menu** adds Open Workspace in Finder, Copy Branch Name,
  Rename Agent and Locate on Map. Acknowledge is gone: opening the task does
  it.
- **In the terminal:** a focus ring shows where typing goes, and a "Latest"
  button appears while earlier output is on screen.

**Composer** (`QuickTaskComposer`, `PromptEditor`):
- **The field** grows with the text, from one line to about eight.
- **Chips:** project and agent sit under the field, amber when nothing is
  chosen or the agent can't run. A round send button shows progress while a
  task starts.
- **The placeholder** names the project: "Describe a task for atlas…".
- **The empty Tasks list** offers three starting points that fill the
  composer, without starting anything.

**Working pulse** (`WorkingPulse`):
- **What it does:** while an agent works, a soft disc of its color swells
  from its dot and fades, about once every 1.9 s.
- **Where:** the map token (and the numbered disc), the Tasks row, the task
  header and every agent label.
- **Restraint:** it never changes layout. With Reduce Motion it is a still,
  faint ring instead.

**Next and Previous Task:** ⌥⌘↓ and ⌥⌘↑, in the Tasks list's order, wrapping
around.

**Removed:**
- `GlobalAgentDock.swift` (no longer used);
- the map's `AgentRosterView`.

## Checks

| Check | Result |
| --- | --- |
| `swift test --package-path Terminal` | 28 pass, 2 new: continuous resize settles once into grid and PTY; Latest button |
| `swift test --package-path Core` | 253 pass, 2 new acknowledgement tests (live suites skip without their environment) |
| `bash scripts/test_session_inspector.sh` | 6 fixtures pass |
| `bash scripts/test_prompt_editor.sh` (new wrapper) | pass, with a new growth check |
| `bash scripts/test_architecture_map.sh` | pass |
| `bash scripts/test_inspection_coordinator.sh` | pass (real-runtime case skipped without `ATLAS_RUNTIME`) |
| Private Debug `xcodebuild` | `BUILD SUCCEEDED`, no Atlas warnings; `codesign --verify --deep --strict` OK |
| `git diff --check` | clean |

Build command:

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -derivedDataPath build/TerminalPanel/Debug \
  -destination 'platform=macOS,arch=arm64' \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.terminalpanel build
```

The runtime, protocol and Rust code are unchanged, so the Rust and live
runtime suites are reused. No app launch or GUI automation.

## Review

One fresh reviewer (Claude Opus, no inherited context), kept light:
- **Round 1: FAIL, 1 major.** Locate on Map was undone when it switched
  projects: the project's fit ran after it in the same update. It also did
  nothing when the map came back from Focus Details.
- **The fix (`80f260b`):**
  - Locate now runs after the update and cancels the pending fit;
  - a map created afterwards acts on a newer request only;
  - pending locates expire after 3 s.
- **Minor notes applied:** a task counts as viewed only while Atlas's window
  is on screen; a pane hidden mid-drag ends its drag; the status bar shows on
  both tabs.
- **Confirmation: PASS.** The reviewer re-ran its own headless ordering probe.
- **Files:** `build/TerminalPanel/review-1/` (`review.md`, `confirmation.md`
  and the probes).

**Merged with `main`** (CL0 runtime changes, `4b4ae0b`) at `5417ea7`. The
combined Debug build succeeds and codesign verifies.

## Limits

- **The first drag step still reflows:** a drag's first step applies at once,
  before Atlas can tell that a drag has begun. Only the following steps are
  held.
- **Map pans still redraw the window:** the map keeps its center as panes
  resize, which still redraws the window on each step.
- **Activity needs the map:** a row's activity comes from the map. With a
  single project shown, agents of other projects show their state instead.
- **Auto-acknowledging:** a task whose details are on screen is acknowledged
  as attention arrives, while Atlas is active. Its state ("Response finished",
  "Needs approval") still shows.

## User-owned acceptance

See "Terminal, Tasks and composer" in
[the UI checklist](UI_ACCEPTANCE_CHECKLIST.md).
