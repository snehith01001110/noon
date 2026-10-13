# Morning release checks

Backend development, source review and the final automated release gate passed.
The remaining gates need your notarization profile name and manual acceptance.
No additional feature work is required before these checks.

Agent follow-up: [bounded UI results](R5_UI_ACCEPTANCE_HANDOFF.md) record passing
removal, row click, map drag/scroll/zoom and cleanup-refusal checks. A real Claude
task attempt timed out during session.start; restart restored the test app.
Your first check is a short read-only task from Xcode current main. Successful
provider launch, input/approval/merge, eligible deletion, physical pinch and
minimum-window/install acceptance remain pending. The agent moved on from the
blocked launch as you requested.

## First UI pass when you return

Start with current main in Xcode (atlas → My Mac → Cmd-R) and the disposable
projects below. The reported UI fixes are already integrated; this pass establishes
whether they work comfortably in actual use. Every row is awaiting your check.

| Order | Try | Expected result / fix priority |
| --- | --- | --- |
| UI1 | Remove a finished chat, then a project with only stopped/exited tasks. | Chat disappears with no Removed collection; inactive history does not block project removal. A real running task must still block removal. Fix incorrect blockers first. |
| UI2 | Start from the bottom composer; check project selection and Cmd-Return. | Clear destination, successful launch and preserved draft if launch fails. Try Options for provider selection. Fix lost text, wrong destination or failed submission first. |
| UI3 | Click padded/blank parts of project, area and chat rows; right-click a different project from the selected one. | Full rows respond; the menu acts on the right-clicked project. Open/remove actions are understandable; disabled actions explain the blocker. Record any confusing action for a small wording/menu fix. |
| UI4 | Use mouse wheel to zoom; use trackpad scroll to pan across cards, pinch, and drag on the map at 50% and 100% zoom. | Wheel zooms at the pointer without Command. Trackpad pans continuously over cards; dragging anywhere, cards included, pans the view and never moves a system; clicks still select. Remove one fixture project and check that the remaining projects re-pack without a gap. |
| UI5 | Narrow the window, navigate controls by keyboard, and switch projects/panes during a real task. | Composer and essential controls remain reachable; focus and terminal input survive. Fix clipped controls or lost input before cosmetic spacing. |
| UI6 | Open File → Workspace Cleanup for the disposable stopped task. | Eligible/refused state is clear; permanent deletion names the intended workspace; completion or failure is visible. Use the detailed safe cleanup steps below. |

Report results as `UI4 — pan stops over a card at 50%`, or simply mark a row
passed. We fix demonstrated blockers first, then small usability issues such as
unclear labels, missing disabled-state explanations, focus behavior and clipping.
Purely cosmetic preferences can follow after the core flows pass. Agents implement
and run affected code checks; you retest the changed interaction. No new redesign
or UI automation is planned. Provider and final install acceptance below remain
separate required checks.

## 1. Provide the notarization profile name

Send the name of your existing `notarytool` Keychain profile, not a password.
The agent can then submit the reviewed signed ZIP to Apple, staple it, verify
Gatekeeper and prepare the installable download. The current candidate is
unnotarized and is not ready for public distribution.

Frozen candidate: `build/R4FinalPackage/Atlas-0.1.0-arm64-docs-unnotarized.zip`,
SHA256 `4500fcabdecd093caf129ff90e88e58708f55594562ed65fb886fa41f430787d`.
It contains shipping code `907484b` plus the documentation checkpoint `8944784`;
independent artifact review passed. Later backlog/checklist edits do not require
another build or repeat of this unchanged backend gate.

This frozen ZIP predates the subsequent [mouse-wheel UI fix](MOUSE_WHEEL_ZOOM_HANDOFF.md).
Use Xcode current main for that fix; rebuild the signed Release package after the
UI feedback batch before notarization. The earlier ZIP remains historical evidence.

## 2. Test the app controls

Open `atlas.xcodeproj`, choose **atlas → My Mac**, and press Cmd-R. This builds
current main; it does not run the older `build/Current` artifact. This can provide
UI feedback while notarization is pending. Downloaded install/upgrade acceptance
must use the eventual notarized candidate.

Use these disposable source repositories through Add project:

| Purpose | Folder under `/Users/nayak/Documents/atlas` |
| --- | --- |
| Clean workspace removal | `build/R1ManualFixtures/atlas-cleanup-demo` |
| Claude task/merge and map controls | `build/ReleaseAcceptance/claude-demo` |
| Codex task/merge and map controls | `build/ReleaseAcceptance/codex-demo` |

The provider repos have Project files, scripts, src/client and src/shared groups
for map interaction. They need no dependencies. Their local fixture Git author
and empty hook directory are configured; your global Git settings are unchanged.

- Check the bottom composer and full-row/button click targets. Right-click a
  project and check that its actions fit the selected project.
- Pan over cards with your trackpad and by dragging (systems never move), and
  remove a finished fixture project to check that the remaining projects re-pack
  without a gap.
- Edit a file in a fixture repository and check that its map refreshes by itself
  within a few seconds.
- Remove a finished chat: it should disappear without a Removed agents section.
  A project containing only stopped/exited tasks should be removable.
- Run a read-only task in atlas-cleanup-demo, explicitly stop it, close external
  editors/terminals using its workspace, then use **File → Workspace Cleanup**.
  Check eligibility against main and confirm the original disposable path.
  Workspace files should disappear; source README, branches and internal history
  should remain. An active or dirty/unmerged workspace must refuse cleanup.

If you inspect a workspace with Finder, its new .DS_Store can make cleanup refuse;
report the refusal rather than assuming deletion should discard that file.

## 3. Run one real task with each provider

In claude-demo, use Claude with this prompt:

> Append exactly `Claude acceptance: ok.` to NOTES.txt, keeping its existing
> content. Commit only NOTES.txt. Do not modify other files. Summarize the change.

In codex-demo, use Codex with the same prompt, replacing Claude with Codex.

Check that instructions arrive, output is readable and terminal input works.
Respond to any questions/approvals under your existing permission settings.
Switch projects/panes while the process runs, close/reopen the window and verify
the same session remains available. Then explicitly Stop the task; Response
finished does not necessarily mean its process has exited.

Before merge, the original project's NOTES.txt should still contain only the
baseline line. Review the workspace change and explicitly merge it into main.
After merge, the source NOTES.txt should contain the baseline plus the provider's
new line. The stopped clean merged workspace should become cleanup-eligible.

Report actual provider versions, whether authentication/input/approval worked,
and any error. Do not change permission settings just to force an approval;
mark an unexercised approval path honestly.

## 4. Accept the downloaded installation

After notarization, open the exact accepted download normally, then check an
upgrade without losing project/session history. You control when existing tasks
are finished/stopped and the old app is quit before replacement. Agents will not
interrupt your sessions or replace your installation for this check.

Send concrete failures with the action and expected/actual result. UI failures
are fixed with affected code checks, then you retest. Once those gates pass,
publication still needs your explicit instruction and a support contact/link for
the download. [Release guide](RELEASE_USER_GUIDE.md) covers installation, privacy
and retained data.
