# R5 — bounded agent UI checks, October 12

The user explicitly authorized running the release checks, including UI, and
asked to hand over any blocked check instead of spending time debugging it.
This overrides the earlier no-agent-UI-testing instruction for this pass.
Source was unchanged: reviewed shipping code `907484b`, checkout `e6da56f`.
The signed public Release candidate was not launched or changed.

## Setup and results

Used the existing reviewed private Debug app in `build/R1Private`, bundle ID
`dev.thenoonlight.atlas.release-r1`. Computer-use actions used node_repl/sky.
Explicit environment injection was unavailable in node_repl; after two setup
failures, used the app's own separate bundle-ID data directory:
`~/Library/Application Support/dev.thenoonlight.atlas.release-r1`.
It initially had no projects or tasks. Only the agent-created `claude-demo` and
`codex-demo` sources under `build/ReleaseAcceptance` were added. Production app
and data were untouched. Evidence is in `build/ReleaseUIEvidence`.

| Check | Actual outcome |
| --- | --- |
| Project navigation | Clicking the blank right side of the padded row changed scope from All projects to claude-demo. Cmd-O opened Add project. |
| Context menu | Observed New task, Show tasks, Show on map, Reveal in Finder, Copy path, Map submenu and Remove from Atlas. Removal explicitly stated source/workspaces remain. Cross-project targeting was not independently exercised. |
| Composer | Destination and instructions were entered; Cmd-Return attempted a Claude launch. Instructions survived the failed launch. Successful submission/provider conversation is not accepted. |
| Chat removal | After restart, the failed chat appeared under Recent. Remove made it disappear and cleared attention; no Removed collection appeared. |
| Project removal / packing | Removed claude-demo with retained inactive/removed task history. Remaining codex-demo was fitted and displayed as one compact project group. Source repos and baseline NOTES.txt stayed clean/intact. |
| Map | Area drag moved the card at 93% and 47% zoom. A scroll directly over a card panned the map; Fit recovered the view. This does not certify physical trackpad momentum or pinch. Dragging can extend a group into its neighbor's existing position; this observation needs user usability feedback. |
| Keyboard / window | Tab moved focus to the New task control. Composer controls were visible at the existing window size. Corner-drag resizing did not establish a smaller size; minimum-window acceptance remains with the user. |
| Cleanup | Removed-chat/project workspace remained discoverable in File → Workspace Cleanup. Check eligibility refused the failed incomplete launch: original historical proof required. Delete remained disabled. Successful eligible deletion was not exercised. |

## Blocked real task: hand over to the user

The GUI attempt used a read-only prompt in claude-demo. `session.start` timed
out, closed the runtime connection and retained workspace records. Disabled
submission/draft controls during this operation were not a separately established
button defect. The UI reported: `Runtime request 'session.start' timed out;
connection closed and workspaces retained.`

Restarting only the owned test app restored Connected and showed Launch failed.
Its stored failed-session error was `IO error: Interrupted system call (os error
4): Interrupted system call (os error 4)`. That is retained evidence, not a
diagnosis of the original timeout. No authenticated conversation completed.

First user retry: Xcode Cmd-R current main, add a disposable fixture and submit a
short read-only task. Report whether it starts or shows the same timeout. Until
this is resolved or given a supported disposition, successful real-provider
launch and release acceptance remain pending. Codex conversation, live terminal
continuity/input/approval, review/merge, eligible cleanup, physical gestures and
final downloaded install/upgrade also remain user checks.

## Focused automated checks

Three existing tests passed against the same private embedded runtime:
project removal with a live-task blocker and finished history/file retention;
retained draft visibility/re-add; Codex terminal literal prompt/input/stop/restart.
`focused-results.json` records commands, runtime path, exit 0 and logs. These
synthetic checks do not resolve the real GUI launch timeout. Prior matching full
backend gate remains recorded; it was not repeated.

All owned GUI/runtime processes were closed after testing. Private history,
workspace bookkeeping and evidence remain preserved. No code edits, app
promotion, user session interruption, remote push or publication occurred.
