# Atlas worktable

The resume point: release scope, current state, what's next, what waits on
the user and the known limits. [AGENTS.md](../AGENTS.md) has the working
rules. Keep this file short: finished work goes in a commit message and, in
a line, under State; `git log` is the history. Every session loads this whole
file, so State keeps only the latest few entries: when you add one, remove the
oldest that are finished, after checking that their commits hold the detail and
moving anything still open to Next, Waiting on the user or Known limits. The
Finished
sprint files are removed and stay in Git: `git show b53c49ae:docs/<name>.md`
(AC, ACROSS_PROJECTS, FOLDERS_SPEED, LAUNCH, MAP_ZOOM, SSH and TERMINAL sprints,
HISTORY, TICKETS) and `git show 64f278da:docs/<name>.md` (BLOG, MANAGED_AGENTS,
OPEN_SOURCE, OUTSIDE_GIT, PHONE_ANYWHERE and PHONE_RELIABILITY sprints).

## Release scope (settled with the user)

Ship a public, limited-feature v1, used by friends first, as soon as the gates
below pass. No readiness percentage or date.

| Topic | Decision |
| --- | --- |
| Audience | Public release; unfinished optional features wait. The launch user (the user's answer, November 14): a developer who already runs Claude Code or Codex in a terminal, fluent in Git, wanting several agents at once; the promise is seeing every agent. |
| Hardware / OS | Apple Silicon only; macOS 14 (Sonoma) or later from the next release (the user's decision, November 2; 0.1.0 and 0.1.1 need 27.0). Tested on 27.0.1; 14 and 15 are tested by the user on a second Mac before a release claims them. Future macOS versions are maintained as they ship, never claimed in advance. Intel is deferred. The public launch claims macOS 27 only (the user's decision, November 14). |
| Hosts | Linux x86_64/aarch64 over SSH in the next release; macOS and Windows hosts unsupported. Manual SSH/real-agent acceptance pending. |
| Providers | Claude Code and Codex are supported (hooks: reads, edits, approvals, turns). Gemini CLI, OpenCode and custom commands are terminal options whose edits move their agent and show it Working while it writes (workspace tier, AM5); no new hook adapters. |
| Agent versions | Always support the latest versions. Version checks are minimums: Codex 0.160.0 or later while it accepts the foreground launch flag and advertises prompt input, with hooks whenever `features list` reports them stable (trusted once). Claude Code has no launch gate. Check new Codex releases with `scripts/check_codex_hooks_upstream.py` and `scripts/check_codex_hooks_installed.py`, and new Claude Code releases with `scripts/check_claude_hooks_installed.py`. |
| Cleanup | The user's decisions, December 22: a finished task's workspace is deleted as soon as its work is merged and its agent has ended, ignored files with it; Remove deletes a task whole, after saying which work would be lost; nothing is left on the computer. There is no recovery copy. Uncommitted, untracked, unmerged, unsaved or in-use work is never deleted without that question. |
| Distribution | Signed, notarized direct download from noon-releases. The Mac App Store is deferred. The user has Developer ID membership and signing on this Mac. The source is public at github.com/snehith01001110/noon (renamed from `atlas`, November 30). |
| Agent activity on the map | Shell reads (plain, literal commands only; the command is never stored) count for both providers. Each agent has its own token. Rules: [provider contract](PROVIDER_RELEASE_CONTRACT.md). |
| UI quality | Agents keep improving the UI in bounded, reviewed changes. Screenshots and app automation are denied here, so visual acceptance is the user's. Agents look at the UI through off-screen renders: the map's, and from PL0 the other screens' (the user's decision, November 14). The reference look is Zed and Ghostty. |
| Prompts and transcripts | Noon reads the conversation title Claude Code or Codex sets on its terminal (PL6). A user's own task name takes precedence. The original instructions remain available. Noon does not read conversation transcripts to name tasks. |
| After a task | A local merge today. The user's decision, November 14: also a pushed branch with a readable name and its pull request opened in the browser (PL12). |
| Business | Free now, paid later (the user's decision, November 14). The site no longer says so: its buttons read "Download Public Beta" and the free/paid line is gone (the user's request, November 19). No accounts or billing before launch. Open source under Apache-2.0 since November 30 (the user's decision). Anything paid can only come from what isn't the code: signed builds, the Noon name, services. |
| Feedback | No analytics. Opt-in feedback and crash reports sent only on a click, a public issue tracker and a support address at thenoonlight.com (the user's decision, November 14; PL23). |

## State (December 23, 2026)

**On `main`, not yet in a release** (acceptance is the user's):

- **Long drafts in the Mac task box** (`4f99286b`, recovered from `949a4171`).
  The box grows to 168 points, keeps a steady wrapping width with classic
  scrollbars and scrolls to the caret after paste. The prompt editor fixture
  (including a large Unicode paste, resize and clear), private Debug build,
  static checks and diff check exited 0. Fresh review found no blockers or
  majors. GPT-6. Hands-on acceptance pending.
- **Play starts Noon without the debugger, and a freeze is always logged** (`c0a3f2b2`…`0aef2ced`),
  at the user's report: Noon froze December 23, 20:49, on the same stack as November 8. Six idle
  worker threads had been suspended and CoreAnimation waited for one; resuming them brought the
  app back with its agent running. Xcode's debugger is the likely cause, by elimination
  (DEVELOPMENT.md); GPU frame capture, blamed in November, was already off. The freeze detector
  ran on the same threads and wrote nothing; it has a thread of its own now
  (`scripts/test_stall_watch.sh`; the old one fails it). Reviewed: one major (the performance
  report counted idle time as a gesture's), repaired and confirmed. Opus 5.6. Not yet seen.
- **Privacy Mode on iPhone** (`1b314a08`…`2e7a16dc`). The app switcher always
  hides Noon. In the task list’s … menu, choose app lock and private notifications
  independently. The review found unlocking could take the Mac’s terminal size
  and lose a typing warning. Repair confirmed. GPT-6. Phone link tests (94),
  device and simulator Debug builds, static, link and diff checks exited 0.
  Hands-on checks pending.
- **Tasks that read "Launch failed" after Noon closed can be resumed** (`5bc4407a`,
  `f27634b3`), at the user's report: four on their Mac, December 23. A signal to Noon's
  whole process group ends the tasks' supervisors before they report, and the runtime took
  that for a failed launch, which Resume refuses. Reproduced in a test; that Stop in Xcode
  sent it is likely, not proved. They end `interrupted` now, and those four come back at
  the next Play. RC28 (`fc0b4098`) doesn't have it. Opus 5.6. Not yet seen.
- **SwiftTerm 1.21.0 (DP1;** `9388e3e5`…`1eb79984`), which 0.7.0 waited for: the terminal
  on both apps, with Noon's patch on top. Two things 1.21.0 changed were put back: the
  keys a shell expects (Option-arrows, Page Up/Down, the number pad) and the speed of
  printing (1.6 ms for 64 KiB; it had become 2.3, over the gate's 2). New tests press the
  keys and feed random output. Reviewed: one major (keys with Shift), repaired and
  confirmed. Not yet seen.
- **VS Code's key bindings (KB0–KB7;** `e096bf5b`…`0b50b2a4`), at the user's request: every
  row of VS Code's Mac shortcut sheet works, keeps Noon's meaning or is listed as not
  available (Help → Keyboard Shortcuts, ⌘K ⌘S). New with them: a command palette, Noon's own
  find bar with regular expressions and replace, several cursors, folding, Go to Definition
  and symbols, Go Back, Save As, Zen Mode and a split editor of up to three groups, each with
  a preview of its own (ARCHITECTURE.md, "Shortcuts"; "The split editor"). F12 was measured
  against TypeScript's and Python's own answers: over 99 % of a function's own names in whole
  files. Reviewed ticket by ticket, the findings repaired. Opus 5.6. Not yet seen.
- **Markdown, SVG, PDFs and pictures open in Noon's own viewers (PV1–PV3;** `0273bd7a`…),
  at the user's request, their choices: Markdown and SVG beside their page (a switch gives
  Source, Side by Side or Preview; the two scroll together and the page follows typing), and
  a real PDF viewer, on SSH hosts too (`files.bytes`). Quick Look stays for the rest. A file's
  text is anyone's: nothing on the web is fetched, an SVG is drawn in a child process, and a
  page has limits (ARCHITECTURE.md). The reviews' findings are repaired, the last a page
  that moved itself and pulled the source off a search result. With scroll bars that take
  room (a mouse; this Mac shows them), opening a Markdown file side by side could hang Noon:
  fixed December 23 (`f3c7c9cd`, `e9ac9260`), the review having found the first repair to be
  half of it. No off-screen render shows a PDF's pages, and no real host was tried. Opus 5.6.
  Not yet seen.
- **Every file opens in Noon, in an editor laid out as VS Code's (ED2–ED6;** `596955db`…`fc68e992`),
  at the user's request. No "Open in Visual Studio Code" anywhere; what isn't text is
  previewed in its tab (Quick Look). Breadcrumbs, indent guides, matching brackets, line and
  column in the status bar, a minimap, sticky scroll (both with switches), coloured file
  icons, and colours for JSON, Markdown, YAML and shell, in Noon's own colours (the user's
  choice). Colouring runs in a child of the runtime (`atlas-runtime highlight`), so a file
  that breaks a parser costs only its colours. The reviews' blockers (that one, a hang with
  scroll bars always shown, pinned lines over the find bar) and majors are repaired. A
  scrolled file's tab no longer comes back at line 1 (0.6.0 does that). The Linux helper
  grew 2.2 MB (7 %); the child hasn't run on Linux. RC28 has none of this. Opus 5.6. Not
  yet seen.
- **Your own theme (TH1;** `883009d1`…): Settings → Appearance → Add Theme… takes a Zed
  theme file; the whole window and open terminals change at once, agents keep running
  (BRAND.md, "A user's theme"). The review found four majors (the phone's terminal size,
  the keyboard, the composer's project, a sheet opened meanwhile), all repaired. Not yet
  seen.
- **Codex starts chats and offers specific models** (`fb575d98`, `02435608`,
  `b7378fc8`, `267e6298`, `70fa7bce`). Noon accepts 0.180.0's longer feature
  list and uses the project's Codex CLI catalog in both Mac pickers. The shipped
  CLI listed 12 visible IDs in both discovery endpoints. Swift tests (14), Rust
  tests (26), Codex activity suite (21 passed, historical archive case skipped),
  tool discovery tests (2), private Debug build and static checks exited 0.
  Review found two process ownership and responsiveness issues, repaired and
  confirmed. GPT-6. Hands-on checks pending.
- **Codex chat titles and cross-task tools** (`53fb80b9`, `db44dacf`,
  `a2fb6664`, `a3c4bdcf`). New Codex chats get both by default. The earlier
  opt-out is now Settings → General → Skip cross-task tools for Codex.
  With plugins disabled, the direct server works but 0.180.0 can keep the
  prompt as the title. See the [provider contract](PROVIDER_RELEASE_CONTRACT.md).
  Two concurrent chats on the private Debug runtime with installed Codex
  0.180.0 and a local test model got distinct generated titles and real
  `noon_status` replies. A rename survived restart. Rust (72 passed, two
  benchmarks ignored), Swift (12), Codex activity (24 passed, historical
  archive unavailable), agent options (5), MCP (3), discovery (2), installed
  and upstream checks, Clippy, static and private Debug build exited 0.
  Review found one blocker and three majors on isolation, configuration
  and test setup, all repaired and confirmed. GPT-6. Hands-on Xcode Play
  acceptance pending.
- **Nothing is left behind (NL0–NL9;** `e68ac6b4`…; PROTOCOL.md, "Removing a task" on):
  every cleanup goes one way: the workspace is renamed away, looked at once more, then
  deleted, and an interruption finishes by itself, also what 0.6.0 left. Noon never waits
  for itself; squashed and rebased merges count; removed tasks that hold nothing go;
  what holds work is asked about in one list, at the sidebar's foot. The repository keeps
  no record, branch, setting or file of Noon's once no task needs it, and strays in
  Noon's workspaces folder go after a day. `scripts/test_nothing_left.py` ends tasks in 67
  ways and finds nothing with `scripts/leftover_audit.py`; on 0.6.0's code its concurrency
  cases fail. The reviews found ways to lose or strand work in most tickets, all repaired. On the user's
  Mac, at the first Play: the half-deleted `623d6ed0` and `e7599d1d` go and the list asks
  about four removed tasks. Not yet seen.
- **⌘-click a file an agent names, and it opens in Noon (TL1–TL3;** `67bdb74c`…`463f002d`),
  at the user's request: in a tab, at its line, from a task's terminal or your own, also
  on an SSH host. The computer that holds the file says which one the text names
  (`files.locate`); a file outside every project opens read-only. Not yet seen.
- **A task opens on the iPhone in one step (PH26;** `13e9a11e`…`d4465f16`), at the
  user's report that it scrolled and resized before it settled. It opened at a
  placeholder size, bars changed the size, and the history played on screen (from the
  code; not reproduced on a phone). It opens at one settled size now, under a cover (the
  last picture, for a task seen before) until the history is through: PHONE.md, "Opening a
  task in one step". Needs both apps built again. Not yet seen.
- **The live card shows another agent at once (PN5;** `a8034543`…`84790385`): with two
  at work the user's card named one for minutes. A change in who works went as a push Apple
  may drop for a phone asleep, and wasn't repeated for ten minutes (inferred from the code
  and the times; reproduced in a test). It's urgent now, is sent again after 30 s, 2 and 5
  minutes, and once more when the phone connects; `runtime.log` has a line for each push of a
  card. Only the Mac app changed. Not yet seen on the iPhone.
- **An ended agent's terminal says so** (`01a74e23`): a large Resume Agent card over the
  dimmed terminal instead of a thin bar, which stays on Changes. The user's choice: the
  old output can't be scrolled or copied with the pointer until it is resumed.
- **A task open on the phone shows a notice on the Mac (PH25;** `4e0b6b34`…), at the
  user's request: "Open on <phone>" with "Use on This Mac" in place of the phone's
  narrow screen in a wide pane; a click or a key (not sent) brings the terminal back.
  The phone's home screen says "Live", without "through the relay". Not yet seen.
- **The live card follows your agents (PN3;** `fd2d4c71`…`a4808a0d`): on the
  user's locked iPhone PN2's card said only "Agents are working": iOS refuses the
  Keychain to what draws a live card, so its key is now a file in the App Group
  `group.dev.thenoonlight.noon`. It names the agent that needs a response, or how
  many do, and the Mac; and changes within seconds of an answer on the Mac. An
  approval counts as answered at the key that answers it, and an interrupted turn
  reads Ready, on the Mac too (provider contract, "An answered approval"). The user
  saw on their locked iPhone (December 22): one card with its sound and no second
  notification, the task's title with "Needs a response", and the red going when they
  answered on the Mac. **PN4** (`5f65c122`…`d9a944fe`): one agent at
  work is its title and "Agent working", a number only from two (at their request); and
  the card comes back after an update of the iPhone app, which takes it away (found when
  one was installed over the cable). The user saw both on the iPhone (back 13 s after an
  install, by itself), two agents asking, and a tap opening a task that needs them.
  Approving a command isn't seen yet.
- **One live card on the iPhone does everything (PN2;** `94d2d48e`…`bdfab839`):
  it sounds and opens large when an agent needs you, finishes or fails; an
  ordinary alert only where the card can't tell it (PHONE.md, "Notifications").
  The new `noon-push` runs on the relay server (the old one is kept as
  `/usr/local/bin/noon-push.before-pn2`), and the phone app is on the user's
  iPhone. An installed 0.6.0 sends nothing. PN1 (notifications themselves,
  `708b7897`) is under it.
- **Both apps release from one GitHub page** (`a83da333`…, `0c633d3c`…):
  `scripts/release/pipeline.py` and `iphone.py` (RELEASE_PACKAGING.md). No real
  release has gone through either yet. **Faster since December 23** (`ba37e3b2`…), at the
  user's request: `pipeline.py prepare` tests `main` ahead of time and a release of the
  same files reuses what passed; the Mac is checked first (`ready.py`); the soak waits for
  a quiet Mac. The page's job order was tried on GitHub in six cases.

**Published: Noon 0.6.0 / build 11 / RC26** (December 21, frozen `a18ac579`;
ZIP SHA-256
`ed544f2247147762da6949fa7661a9694ba439a45d9b40dfabaefb49e6f3d092`; gates in
`build/RC26/gates.txt` of the main checkout). No gate opens the app: a release's
first launch is the user's. Earlier releases, each with its evidence in
`build/RC<N>/`:

- 0.5.1 (RC21, `a5adb201`), 0.5.0 (RC20, `90af7417`), 0.4.3 (RC18, `801a05e3`)
- 0.4.2 (RC17, `11f0f080`; freezes at launch and can't update itself),
  0.4.1 (RC16, `ea5f28ff`), 0.4.0 (RC15, `732fc75c`)
- 0.3.0 (RC14, `4bc1f6f385`), 0.2.0 (RC13, `05436ed`), 0.1.0 (RC10, `d054465`)

**Standing facts:**

- The repository is public at github.com/snehith01001110/noon (Apache-2.0).
- `main` is protected on GitHub (ruleset 27432917: a pull request the code owner
  approves, no force-push or deletion); the admin, and agents pushing as them,
  bypass it. Outside contributors' workflow runs wait for approval.
- The hosted fast gate runs on pull requests and by hand; the local gate still
  runs before every merge. `gh workflow run runtime.yml --ref <branch>` runs the
  release's tests on any branch.
- A clean passing `verify.sh full` is recorded and reused by a release candidate
  with the identical tree, so running it early shortens the release.
- Codex's upstream is reviewed through 0.169.0 (November 19).
- The site's blog is live (thenoonlight.com/blog/; README there, "Writing a
  post").

## Next

Opus 5.5 at high effort is the standing executor and reviewer selection
(November 6); a tagged item follows AGENTS.md's model check.

- **After 0.7.0: the dependency sprint** ([DEPENDENCY_SPRINT.md](DEPENDENCY_SPRINT.md),
  DP2–DP10, approved by the user December 23): fewer outside packages, a check that
  notices when one goes bad, the rest easy to replace. First the test file DP1 left in
  the main checkout's `build/DP1/`, then DP2. Yours when they come: pushing ISO (DP5),
  installing the push server (DP8), judging the layout pictures (DP9).
- **After 0.7.0: the rest of the cleanup sprint** ([NOTHING_LEFT_SPRINT.md](NOTHING_LEFT_SPRINT.md),
  NL10–NL13; [Opus 5.6, Opus 5.5 or Fable 5.2, high+]): the agents' own history goes with
  the task, a temporary folder per task, uninstalling and hosts, the old deleter out.
  `scripts/leftover_audit.py` (read-only) lists what tasks left behind.

0. **The next releases.** Mac 0.7.0, then the iPhone app 0.1.0 (build 2) on TestFlight,
   internal testers only: the user said yes to both (December 23), each with their own
   Approve. The SwiftTerm update 0.7.0 waited for is on `main` (DP1).
   **The user said go for both on December 24.** RC30, 0.7.0 (build 15), is started from
   `main` with `pipeline.py start --rc 30 --version 0.7.0 --build 15`; its state is in
   `build/RC30/` of the main checkout (`pipeline.py status --rc 30`). **RC29** (build 14,
   `dbbafa83`) isn't published: it passed on the Mac (the regression at its second run), but GitHub's
   slow Macs failed two tests that waited a fixed time. They wait for the result now; under
   `taskpolicy -b`, which slows a program as those Macs are slow, the old window test
   failed 3 of 3 and the new one passed 8 of 8.
   1. **Land nothing until the iPhone's release has started too.** After a failure,
      `resume --rc 30` on the same commit; a change to the source needs RC31. **RC28**
      (build 13, `fc0b4098`) isn't published. The faults `prepare` found on December 23 are
      fixed: a Terminal test (`9ddaeed2`), the Markdown freeze above and three runtime
      tests too strict for GitHub's slow Macs (`163c5fb4`). Noon stays open, the lid too.
   2. Once it's published, `iphone.py start` before anything else lands: it then takes the
      Mac app's three long tests. The user declared Device ID in App Store Connect.
   3. **RC27** (`3e199e55`) was dropped, nothing published. Its candidate first failed
      because Apple's container service was off (now checked and started), then passed,
      as did the regression and GitHub's tests. Its soak failed (overlay p95 16 s against
      5) beside other agents' builds, the load at 93 on 18 cores; 0.6.0's passed at 23, and
      RC28's on a quieter Mac.

   The iPhone rehearsal passed; the Mac's (RC900) failed in two phone tests,
   which pass in GitHub's run 51140345231 on `f84ec6be`. The candidate's Linux
   tier is the first to run the last two follow-up batches on Linux. Later,
   PH14: outside testers need Apple's review, a short video, the public link on
   the site and a choice of relay.
1. **The SSH typing sprint** ([SSH_TYPING_SPRINT.md](SSH_TYPING_SPRINT.md),
   ST0–ST11; [Opus 5.5 or Fable 5.2, high+]): typing over SSH was still slow on
   0.5.0. ST10 shipped in 0.5.1. ST1 (a measurement that can fail) is next, ST2
   and ST8 beside it; ST3–ST7 and ST11 are kept or cut by ST1's numbers. ST0 is
   the user's (Waiting on the user).
2. **MG13**, the managed agents sprint's "after": measure an ordinary session of
   five or more tasks on this build (`scripts/measure_managed_agents.py`) ([Opus 5.5 or 5.6, high+]; waits for the
   user's session).
3. **Six Claude Code tasks on one project (MP1–MP5, proposed only).** December 23,
   01:31–01:56 PST, Xcode Debug (0.6.0 version string). Five new tasks started
   from `3e199e55`. The sixth installed the iPhone build, went back to review,
   then resumed on a message. At 01:52 the editor, shortcuts, themes and previews
   shared ten paths. Noon warned the editor and shortcuts agents before the
   editor agent resolved two test script conflicts. Previews used `noon_file`
   to build on the editor's Quick Look work. No landing on `main` in this
   window to score for MG13.

   **Where the release warning came from.** The dependency agent found the
   release agent with Claude Code's `ListAgents`. Claude delivered the decision
   via `SendMessage`. The recipient checked the local pipeline and GitHub,
   found the run still active and corrected the sender. Noon supplied task names
   and [recorded the two deliveries](../Runtime/src/messages.rs) at 01:54:15 and
   01:54:44. Only sender, recipient and time belong in that record.

   Work in this order, with six stand-ins in disposable workspaces.

   - **MP1 — Recover missing forecasts.** The Git ignore check timed out on four
     shortcut files at 01:48:34. Three pairs lost their forecasts. Shortcuts
     stayed incomplete until a commit triggered a rescan over seven minutes
     later. The [indexer](../Runtime/src/codegraph/indexer.rs)
     retries a failed listing but treats unread paths as done. Retry transient
     failures at the existing bounded pace. Inject one timeout, then no edits.
     All three forecasts must return without a commit or refresh. Repeat across
     restart and with a persistent error. Keep prior data and check that retries
     don't delay other tasks (one editor update already took 29 s under load).
   - **MP2 — Say whose changes are missing.** During that gap `noon_status` said
     “As of just now” and ranked five of six without explaining the omission.
     Carry `tracking_limited` through [agent facts](../Runtime/src/codegraph/facts.rs).
     Check the brief and all three tools with one incomplete task and five fresh
     ones. Name the gap even in a short reply, qualify negative results and
     merge order, and clear the warning only after a successful rescan.
   - **MP3 — Shorten workspace preparation.** Five starts took 18.9–33.7 s.
     About 11–26 s elapsed under the project lock before ISO's creation record.
     The first task waited another 12.1 s behind the second checkout at launch.
     Extend [the start probe](../scripts/measure_task_start.py) with large ignored
     build folders in sibling worktrees. Time ISO's aggregate disk walk separately
     from Git, then fix the measured cost. Compare one and five starts before and
     after. A ready task should launch before the next slow checkout. Preserve
     disk limits, ownership, baselines and cancellation under contention.
   - **MP4 — Make Claude handoffs clear.** Two sends to old names failed after
     previews and themes were renamed. Both retries worked after `ListAgents`.
     Give peers that knew the old name one rename notice at the next eligible
     hook. Point them to Claude's live list to confirm the recipient. Name
     Claude Code as the messenger in the task row help. Check duplicate
     names, rapid renames, a missed hook and a two-way exchange.
     Never guess a recipient, send a message or store its text.
   - **MP5 — Warn working agents when builds overlap under load.** Editor and
     shortcuts builds overlapped the theme renders and a separate release check.
     Previews and dependencies saw load 62 and 75 on 18 cores via `noon_status`.
     The three building tasks last asked before the warnings. A terminal test
     timed out for an unknown reason. Deliver MG11's sustained overload warning
     at the next tool completion, once per active task per episode. Test a spike,
     sustained load, recovery and recurrence. Give conflict news priority.
     Never queue or stop work.
4. **PA9 and PA10, the paid measurements**
   ([PARALLEL_SPRINT.md](PARALLEL_SPRINT.md)), at the user's word.
5. **TP8** of the terminal sprint waits for the user's Release performance
   report.
6. **Later blog posts** only at the user's word (candidates:
   `git show 64f278da:docs/BLOG_SPRINT.md`, "Later posts"; copy
   `tools/post-template.html` in the site's repository).
7. **[FOLLOW_UPS.md](FOLLOW_UPS.md)**, newest first.

Each item goes as AGENTS.md says: its own workspace, checks, one fresh review,
the worktable in the last commit, then `scripts/land.sh`.

App files sit at their size limits (`scripts/file_sizes.txt`): split before
adding, and stage that file's lowerings only for the files being committed. A new
Swift file under `Atlas/Models` or `Atlas/Views` needs no project entry
(synchronized folders); one directly in `Atlas/` does. Review minors go to
FOLLOW_UPS.md or Known limits the same day.

**Decisions that hold:**

- **Noon's MCP server** offers three pre-approved read-only tools. Claude
  Code uses `--mcp-config` and `--allowedTools`. Codex uses an invocation-only
  local plugin when supported, with `-c mcp_servers.noon.*` as fallback.
  Both Codex paths set `default_tools_approval_mode="approve"` for Noon.
- **How agents learn about each other**
  ([provider contract](PROVIDER_RELEASE_CONTRACT.md), "What Noon tells agents"):
  Noon carries no messages between agents (it shows that theirs happened); it
  tells each what the others do, from observed facts, through the hooks it has,
  and answers three read-only MCP tools. No intents or claims, no holding or
  denying edits.
- **The overview isn't drawn from the code graph** (CG5 stays out).
- **The release gate is the realistic soak** (`verify.sh soak`); the stress
  profile is reported, never required.
- **No launch check in the release gates** (November 20): agents never launch the
  app.
- **Hosts over SSH:** the runtime runs on the host unchanged (static musl builds,
  uploaded over the user's own `ssh`, in `~/.noon`); one `ControlMaster` per
  host, prompts as ssh prints them, no agent forwarding, no stored secrets; a
  Unix socket, no TCP port, no mounts, no bundled SSH library; one connection per
  host.
- **Model tags:** a tagged ticket needs that model, reviewed by one fresh
  Opus-or-stronger subagent.
- **Across projects:** the map's scope is a set of projects; a touch is a place
  (project, checkout, file); a task's copy of another project is a task of its
  own, declared at the start; `iso-code` and the ownership checks don't change;
  Noon tells, never blocks, when an agent edits a project's own folder.
- **The public launch:** for developers already running agents in a terminal,
  leading with the map; Noon does what is mechanical and certain in Git and
  pastes a message for what needs judgement, never sending it; a setup command is
  the user's own, never read from the repository; one cleanup proof; Noon never
  stops an agent to free its workspace; a task's branch stays `atlas/<id>`; no
  GitHub API, token or `gh`.
- **The map at any zoom** (ARCHITECTURE.md): each box draws by its size on
  screen; text is 10 pt or absent and never over tiles; the check is an
  off-screen render, never a screenshot.

**Releases need the user's explicit instruction** (AGENTS.md). Raise the build
for each candidate (Sparkle compares it), and follow
[RELEASE_PACKAGING.md](RELEASE_PACKAGING.md). A new TestFlight upload needs a
higher build number and a new yes. Pending acceptance is never assumed passed.

## Waiting on the user

Choices already shipped in a release are settled and no longer listed here; the
sprint files and commits keep them.

### Answers only you can give

- **The default relays for everyone** (recommended: Noon's own, with n0's as the
  spare; about $5 a month and a DNS record at GoDaddy, `deploy/relay/` has
  everything), or n0's shared relays at $19 a month. 0.6.0 ships n0's free public
  ones, meant for testing. One line: `PhoneBridge.defaultRelays`.
- **Paid measuring runs (PA9, PA10):** build the driver (free), then one paid run
  to measure the cost, reported before any more (about 60 and 140 runs). None
  made.
- **May a task be told another task's full instruction?** Today it gets the task's
  name and, since MG9, the first line.
- **Open source:** should the README say commits before `42c0d20e` are Apache-2.0
  too (they carry the old LICENSE)? Should `kGeee` keep write access now that the
  repository is public (branches, not `main`)?
- **May agents render the blog pages off screen** (a headless browser) to check
  the layout?
- **ISO:** push `owned-no-count-limit` to its `main` (Noon builds from the branch
  meanwhile)?
- **An old task branch,** `atlas/8eb0ff31…` ("UI5: text that is right", November 6,
  two commits not on `main`): free or drop it if it's done with.
- **P1.14c, removing the rest of the legacy graph** (the legacy area inspector;
  its types are shared with the canvas's connection filter).

### Choices made for you on unreleased work

Say if any should change.

- **The editor:** the minimap and sticky scroll are on until switched off; file icons take
  the code's colours, but not on the map.
- **Shortcuts (KB):** ⌘N, ⌘O, ⌘1–3 and ⇧⌘W keep Noon's meaning, as you chose; Tab with a
  caret or a selection in one line types a tab; left out: Replace in Files, hover, New Window.
- **Split editor (KB7):** the map is in one group; what opens while the map is in use goes
  beside it.
- **Previews:** Markdown and SVG open side by side in a wide tab and as the page alone in
  a narrow one, until switched; pictures on the web show as links, never loaded.
- **Terminal keys (DP1):** Option-Left/Right, Page Up/Down and the number pad do what they
  did; Shift or Control with the arrows and function keys now reaches the program, and
  text a program marks as blinking blinks.
- **Themes:** Zed files only, dark only, kept on this Mac; `warning` is the accent, not the
  theme's own; agents' colours and the iPhone app don't change.
- **Files named in a terminal:** ⌘-click, as web links work; files outside your projects
  can't be edited in Noon.
- **Managed agents:** landings are looked for at every tool call, forecasts once a
  minute; a rewritten `main` is told to nobody.
- **Freeing (WL):** a merged task whose agent ended because you quit Noon waits a
  day; a task with no commits stays until removed; a 1, 3 or 7 day setting moves
  once to "As soon as they're merged" (Never stays); Remove is refused while a
  program works in the workspace, and goes on if the project's folder is missing.
- **Finished tasks that need you (NL):** the foot counts a removed task at once, and one
  still in the list a day after it ended; Keep lasts until something in it changes; Delete
  there deletes the task whole, history included; removing a project whose tasks hold work
  offers Remove and Keep Work first; leftovers are looked for hourly.
- **Notifications:** off until turned on; news waits while you use Noon on the
  Mac; a card starts after 20 s of work or with the first news and goes 10 minutes
  after all are done; an ordinary notification with Noon open on the phone, and on
  top of the card if it isn't confirmed within 30 s; a finished agent sounds too
  and stays named until opened on the Mac, an hour at most; every Mac sends
  through your server.
- **iPhone scrolling:** a drag in a full-screen agent scrolls and doesn't select
  text; the function-key pad is gone.
- **Merged on GitHub:** fetching is on by default with no switch in Settings (`git
  config noon.autoFetch false`; an SSH key that asks at each use would ask); Noon
  never pulls by itself; the label is "In origin/main".
- **Side-panel dividers:** the terminal panel's still turns amber while dragged.
- **SSH typing sprint (not built):** an Update Now button that stops the host's
  tasks on your click; hidden host terminals catch up when shown; no typing
  prediction; no second SSH connection; a hosted test server optional.

### Yours to do

- **The Sparkle update key:** move `noon-sparkle-key.txt` out of the repository
  root to offline storage, and back it up with `generate_keys --account
  dev.thenoonlight.atlas -x <file>`. Losing it means installed copies can't be
  updated.
- **SSH typing (ST0),** on the computer where it is slow:
  - If the host's status line reads "Noon's helper on … updates when …", it runs
    an old runtime: stop its tasks, close its Noon terminals, reconnect, retry.
  - On the host: `nproc; ls -d /proc/[0-9]* | wc -l; time (for i in $(seq 200);
    do cat /proc/stat > /dev/null; done)`.
  - Say which scrolling is slow (the terminal's history, or inside the agent's
    screen), and whether tasks on the Mac are slow too.
  - Still slow while "Connected": Help → Troubleshooting → Save Diagnostics, and
    say where the file is.
- **The hook that timed out on a host:** there, while it is slow, `df -T ~/.noon`
  and `time ~/.noon/runtime/<version>/atlas-runtime version`. Over half a second
  means 0.6.0 won't end every timeout (FOLLOW_UPS.md has the remedy).
- **The pairing code as a web link (PH22)** needs the app's public link, a page at
  thenoonlight.com/pair and your yes to push it.
- **Revoke the first push key** (8G8J8H57U2, Sandbox only); P5XM6P364S replaced it.
- **Before any marketing:** the Sparkle key, a support mailbox at
  thenoonlight.com (the domain's DNS; support mail goes to your Gmail until then),
  the report endpoint, issue templates in `noon-releases`, and a 60–90 s recording
  for the site.

### Hands-on checks, all pending

From Play, with the rows of the
[checklist](UI_ACCEPTANCE_CHECKLIST.md) (named in quotes). Each finding becomes a
ticket.

On `main` since 0.6.0:

- **Play without the debugger:** press Play: Noon starts, its console still shows in Xcode, and
  Stop ends it. None of the three was tried.
- **Cleanup (NL2–NL8), press Play:** "What an earlier version left half deleted", the rows
  under "Workspace Cleanup" ("The foot", "The list", "Show, Keep, Delete…", "Delete All",
  "A removed task's work", "Removing a project", "Stray files").
- **The terminal (DP1),** press Play and build the iPhone app again: "The terminal on
  SwiftTerm 1.21.0".
- **The editor (ED2–ED6):** "The editor's look", "Minimap and sticky scroll", "Previews
  by Quick Look" (a video stops with its window), "Coloured file icons", "JSON, Markdown, YAML
  and shell colours".
- **Shortcuts (KB0–KB7):** the rows under "Keyboard shortcuts (KB)", above all "Another
  keyboard layout", "Several cursors", "Folding", "The split editor", "The map beside a file",
  "Previews and the split editor".
- **Previews (PV1–PV3):** "Markdown beside its page" (also short files, with a mouse), "An SVG" (no second Dock icon), "PDFs"
  (sharp pages, one an agent writes again, one on an SSH host), "Pictures".
- **Themes (TH1):** "Your own theme"; also whether the toolbar flickers at the change.
- **Files named in a terminal (TL3):** "⌘-click a file an agent names".
- **Resume Agent over an ended terminal:** "Resume after Noon closes"; first the four tasks
  that read "Launch failed".
- **The map's colours after a removed task:** press Play, resume the agent, and see a
  file it edits take its colour; Recent activity's clock isn't amber.
- **Privacy Mode:** on a new iPhone build, check app switcher previews, Face ID
  cancellation and retry, the live card and ordinary alerts under “Noon for iPhone”.
- **Opening a task on the iPhone (PH26):** press Play, build the iPhone app again, then the
  row "Opening a task on the iPhone".
- **A task open on both (PH25):** the row "One task open on both".
- **A second agent on the live card (PN5):** press Play, lock the phone, start a second
  agent: "2 agents working" within seconds of it working. If not, `runtime.log`'s "iPhone card"
  lines say what was sent.
- **The live card (PN3, PN4),** the rest of "The live card follows what you do on the
  Mac" with the phone locked: approving a long command (the red goes when you approve).
  Then the rest of "One live card" (finishing, failing, the Dynamic Island), "The card's
  life", "Without a card", "Notifications after unpairing".
- **The iPhone app:** build it again (PHONE.md) and go through "Noon for iPhone";
  above all "Scrolling" (also a task that has run for hours), "Hiding the
  keyboard" and the PH18–PH24 rows. You say the card before PN2, one task on both
  screens and changing networks work, and an alert arrived; scrolling, the
  keyboard, Airplane Mode and a tap on a notification aren't confirmed.
- **Managed agents:** work as you do with five or more tasks, then tell an agent
  "measure the managed agents sprint". Rows "Your own commits on main (MG7)",
  "Agents messaging each other (MG10)", "An overloaded Mac (MG11)".
- **Nothing left behind (WL):** "Merged workspaces freed by themselves", "Removing
  a task", "A kept row".
- **Small ones:** "Side-panel dividers", "A subfolder added over SSH", and the
  merged-on-GitHub part of the push row (its row reads "In origin/main").

Published, never checked by hand:

- **The map:** open this repository and `build/SM17/repos/excalidraw`: the
  "systems map" rows, "The map at any zoom" (renders in `build/MZ12/renders/`),
  "Agents' tokens at any zoom", "Agents' files on the map", "A task's new files
  (EM1)".
- **Agents together:** "What agents are told and can ask"; "Merges and updates
  told to running agents", "Running now in New Task", "Start a task after another
  is merged", "Merge finished work first"; "Merged in a terminal (OG1)", "Questions
  asked mid-operation are sheets (OG5)".
- **One real Claude Code and one real Codex task** in a disposable repository,
  editing one file: the folder-trust question in a new workspace (does Noon record
  it for its own, AG-R4b), Codex's "Hooks need review", approvals, Stop, Resume,
  Changes, Merge, shared tiles and the forecast.
- **The window:** "The terminal panel (T1)", "Find in Files (FF1)", "Repository
  pane (GP4)", "A diff tab", "The Agents list", "Agent attention", "Projects shown
  or hidden", "No menu bar icon", "Full screen beside the camera", "Rows, sheets
  and tabs", "Settings, and words", "Typing in a local task", "About".
- **Tasks and projects:** "Effort (EF1)", notifications (NT1: real banners, clicks,
  category and sound controls), "Skills in the task box (SK3)", "One name for a
  task and its agent", the XP rows (across projects), the folder-setup rows,
  "Performance routine (SP0)" (Release scheme only).
- **SSH:** a real Linux host, the "Hosts over SSH" rows.
- **The rest of the checklist:** several agents typing at once, Resume, Workspace
  Cleanup, map progress and Cancel, Save Diagnostics, coordination and forecasts.
- **Install:** the notarized ZIP on a clean Mac without Command Line Tools or
  agents; upgrading keeps history; the first real Sparkle update to 0.6.0 (0.4.2
  can't update itself). Remove an old Atlas.app first (one bundle id).
- **macOS 14 and 15 (OS1):** "Older macOS (14 and 15)" on the second Mac. Until it
  passes, the docs say tested on 27.0.1 only.
- **Last, before any marketing:** "Launch walk-through (PL28)".

## Known limits

### iPhone

- **Slow networks:** what is skipped leaves a gap in the phone's scrollback; a
  watch-only phone gets no redraw after a skip; the first key into a new flood
  takes 1.5–3.5 s; a very distant link carries 60–85 % of its rate; an older
  phone app can wait behind about 1 MB; an agent is asked for a redraw three
  times at most; a silently dead link is noticed after 25 s.
- **Relays:** a relay takes one token, so a phone away when it changes must
  connect once on the Mac's network or the spare; four relays are kept, so a
  phone away through several changes pairs again; an app from before PH23 uses
  the main relay only.
- **Scrolling:** if a long task's history was trimmed past the codes that say the
  agent scrolls itself, a drag scrolls only the phone's lines (not measured); a
  Mac on 0.6.0 or older sends a flick to a far host line by line.
- **Notifications:** none while the Mac sleeps or Noon is closed (a card says "Not
  updated lately" after 20 minutes); a phone without a network catches up with the card's next
  push, 10 minutes at most, or when Noon is opened there, and Apple never says what the
  phone shows (PN5); Apple keeps one push for a phone that's off,
  and news answered meanwhile can still sound; quitting Noon within 30 s of
  starting a card that never comes loses its backup alert; before iOS 17.2 a card
  starts only from the open app; unpaired with the Mac out of reach, fixed-word
  alerts come until the Mac removes the phone; another bundle ID needs its own
  push server; a card swiped away with the app closed can return after an app update,
  and one the Mac had just started, never confirmed by the phone, doesn't.
- **An answered approval (PN3)** is told by the key: one pressed for something else
  can clear the wait early (Claude Code's is put back when its hooks show it, Codex's
  isn't); after an interrupt, agents still running in the background show with their
  next tool. A refusal in real Codex, and Claude Code before 2.1.335, weren't tried.
- **Opening a task (PH26):** on a network too slow for the history, it still scrolls by after
  5 s; with a Mac from before PH26, after 1.2 s; taps wait until the cover goes; "Use iPhone
  Size" within 0.15 s of the Mac's own change is lost, and its button comes back.
- **One task on both screens:** over a slow link the phone's re-layout can take
  the size back until the Mac is used again; on the Mac the agent can't be watched
  while the phone has it; a 0.1.0 (1) app ignores the
  Mac's size.
- **Staying reachable:** a `bye` behind busy output on a slow link can be lost;
  an unplugged Mac is noticed within 10 s, and not at all if no phone's socket
  could be served.
- **Pairing:** a phone paired over SSH is forgotten (pair again); another data
  folder's `authorized_keys` lines stay until that build starts; a phone using a
  code the instant it's cancelled believes it paired; a PH1–PH7 build on the same
  data folder drops newer pairings; a relay change waits up to 3 s for phones.
- **Building it** needs `scripts/build-noon-link-xcframework.sh` and Rust's iOS
  targets; Intel simulators aren't built.
- **Checks:** a direct path lost mid-session (falling back to the relay) isn't
  automated; a phone killed without closing keeps a task's size for 30 s.

### Git, merges and workspaces

- **Merged on GitHub:** only a merge commit or fast-forward, into the upstream of
  the branch the project's folder has checked out; missed until your own Fetch if
  the remote branch is deleted and Noon didn't see the push (Git before 2.54,
  your own Trace2 target, a restart between); with a custom merge driver a
  squash-merged task is fetched for until archived; a task's own work is read
  from its branch's newest 64 reflog entries.
- **Merged outside Noon:** seen only on the checked-out branch; not a squash or
  rebase, nor commits made on a detached HEAD and landed by a pull that doesn't
  name it; your own commits or pulls tell running tasks nothing; first looked
  for 10 s after the runtime starts; a power cut can lose one landing.
- **What Git writes:** still counted as the agent's edits under your own Trace2
  target, past the trace socket's 2 KiB or 256 commands, in a task's copy, when
  another program writes during the command, and on Git before 2.54 (Debian 12).
- **Telling a task what it took:** not told again after undoing a merge; with a
  packed ref or reftable the call that merged `main` can be told its copy is old.
- **Automatic freeing:** not for work merged only on the remote, nor squashed and then
  changed on the same lines, nor a commit with its own revert; a workspace with submodules
  stays until Remove, which asks; unsaved text in an editor outside Noon that doesn't hold
  the file open isn't seen; a freed task can't be resumed; a host does this only once its
  helper updates.
- **Workspace Cleanup and leftovers:** a workspace folder deleted outside Noon blocks Remove
  All Data until its task is removed; a creation that failed in an LFS repository whose
  content isn't stored reads as changed; a clean worktree an agent moved out of its
  workspace without `git worktree move` loses its record. These stay, with a line in
  `runtime.log`: strays that hold a Git repository or are named as a workspace Noon didn't
  delete, and strays while any task runs. A script that an interpreter elsewhere (`node`, a
  virtual environment's Python) runs from a day-old stray isn't seen as using it. Kept
  too: the records of a data folder moved to another
  path; a freed task's branch in use elsewhere once its project is removed; an ISO state
  file this version can't fully read. 2,000 ids of deleted tasks are kept.
- **Git filters (LFS):** files are read with filters off: other filters' files,
  and LFS files not yet checked, can show as changed; a merge of filtered files
  can't be checked or made (LF3); relocated `lfs.storage` keeps a workspace; LFS
  `lockable` files aren't made read-only (no hooks run).
- **Repository-configured programs:** creation runs filters (and LFS transfer
  agents, credential helpers, includes) named in the shared `.git/config`, which
  an agent can write; accepted and documented in Help (tag
  `archive/f2-creation-programs`). A filter set inside a submodule the agent
  initialized runs during Changes refreshes after it stopped.
- **Git before 2.39** is refused (`git_too_old`; Ubuntu 22.04's 2.34 is below it).
- **Landing:** `scripts/land.sh` needs origin reachable.

### Agents and tasks

- **What agents are told:** a note arrives after the edit; shell edits only in
  plain literal forms; two tasks started together decide before either changed
  anything; Claude relays Noon's facts and over-warns, Codex never does; about
  +30 % input tokens on one-line tasks; 17 runs showed no fewer conflicts
  (`build/Agents/ac6-research/`).
- **Running in background:** a held reply can stay held until the next prompt;
  Codex misses commands detached from its tree or started under a second before
  the turn ended (rule rests on 0.162.1; `check_codex_hooks_installed.py`).
- **Codex background subagents** don't keep a task Working (changing that needs
  another trust prompt).
- **Stop** misses a daemon whose middle process exits as it forks; it keeps shared
  servers (ssh, watchman, gpg-agent, tmux…).
- **Work outside the workspace** is seen only where a hook names it, in imported
  projects; Codex's and Claude's shell work in another checkout of the same
  repository is unseen, as is terminal providers' work outside their workspace.
- **Workspace writes:** a flooding task turns the 4,096-record journal over in
  minutes; a `chmod` or `touch` just after a write counts as an edit; a refused
  batch over 16 paths is dropped with a gap; a first `npm install` can leave one
  `tracking_limit` gap; ignore answers can be stale until `.gitignore` changes; a
  terminal task looks busy only if it prints while it writes.
- **A task's copies:** its Git activity isn't observed, copies are prepared one
  after another, a copy has no process of its own, and copies aren't arranged like
  the originals (`../backend` doesn't reach one).
- **Tasks started together:** a waiting row reads "Preparing workspace"; a merge
  or cleanup can be refused while starts poll for the lock.
- **Resume:** Codex resumes the workspace's newest conversation.
- **Older runtimes and apps** (before XP4, AC2 or 0.1.0's `background` records)
  can't read newer activity: run them on their own data folder.
- **Agent environment:** read once per runtime start; a slow profile pauses the
  task service; csh/tcsh get the basic environment; workspace creation uses
  Noon's own PATH for `git`; Claude's batch-hook probe runs without the login
  environment. After a SIGKILL of the runtime, a hung profile keeps its shell.
  Not checked with fish.
- **Long instructions:** a launch that fails for good keeps its draft, resent in
  every snapshot.
- **Shell-read attribution:** two rare gaps, in the provider contract.
- **Forecasts:** 190 live pairs pass the 60 s deadline, so late ones read
  `merge_failed` until a later round.
- **Skill suggestions:** committed skills only; not built-in commands, Codex's
  plugin skills, Claude Code's project-scoped plugins or "Also works in" projects'
  skills; at most 300, 1 MiB and 2 s; cached 30 s; needs `agent_skills_v1`.

### Map

- **Connections** are mostly likely, not proved, outside TypeScript (Go all
  likely); third-party Python imports stay unresolved; Kotlin bare-name extension
  calls and `.kts` scripts aren't read; generated types aren't seen; C#, C++,
  Ruby, PHP and Dart get folders and names only. Swift files past 50,000 records
  lose their declarations.
- **Size limits:** a run over 120 s shows `timeout` and no map; at the
  1,000,000-file ceiling a card's file list can time out; very deep paths take up
  to about 18 s; past 1,990 boxes the smallest systems are left out; after an
  update projects aren't rebuilt in map order.
- **Layout:** no lines between projects; connected systems sit further apart so
  that the map fills the window; loose folders make some overviews large;
  thresholds are tuned on three maps.
- **Ownership:** the repository card and Xcode folder claims have edge cases (a
  synchronized test target's subfolders; `AtlasApp.swift`, `Info.plist` and the
  assets sit in an `Atlas` group beside the `atlas` card).
- **A task's added files:** they sit after their frame's own; a new folder gets no
  frame until a merge; each change lays the whole map out again (not measured);
  tiles can vanish for a moment after a merge. `render_map --check` on
  `empty-base` fails two older gates (`rule6`, `mz5_strokes`).
- **Hover, zoom and capsules:** a connection's card stays where it appeared;
  hovering has no keyboard equivalent, and leaving an agent's card can hide it
  over a token until re-entered; new cards appear without a fade and a slow
  inside jumps to fit; capsule names truncate and glyphs hide below 56 pt.

### App, terminals and hosts

- **Terminal panel:** only beside the map and files; at most 16; not reopened after
  a quit; a host's end 15 minutes after Noon leaves; a shell's exit shows within
  1.5 s; a hidden terminal keeps 1 MiB of output; a timed-out close can bring its
  tab back once.
- **Themes:** a change closes popovers and takes the keyboard from the terminal (click it
  again); macOS's own text fields and system sheets keep their greys.
- **Files named in a terminal:** ⌘-click only; a name with no folder (`app.ts`) isn't a
  link; a path whose first word ends like an extension stops at the space after it
  (`docs/v1.2 notes/a.md`); an agent that changed folder and prints paths relative to it isn't
  followed; files outside projects are read-only and not reopened after a quit; the
  phone app has none of this; a path on a dead network mount holds one of the two
  inspection slots until the system gives up.
- **The editor:** sticky scroll goes by indentation, so a line indented oddly can pin the wrong
  one; ⌥Page Down (which moves the caret) can pass a line or two under the pinned ones; the
  first jump far down a 2 MiB file takes up to a second or two; code in a Markdown fence is plain;
  a host's older helper sends no colours for JSON, Markdown, YAML and shell; text that takes
  the parser over 4 s, or breaks it, stays plain.
- **Previews:** Mermaid and formulas show as their code, code in the page has no colours,
  footnotes aren't made; the page can't be edited; PDF forms can't be filled in; no before
  and after for pictures in Changes; Markdown and SVG over 512 KiB show as source, PDFs and
  pictures over 64 MiB not at all; the iPhone app has none of this.
- **Editing:** folding goes by indentation and `#region`, isn't kept after a quit and is shared
  by two editors of one file; several cursors aren't kept across a tab switch and VoiceOver
  reads the main one; a box selection in wrapped text goes by whole lines; ⇧⌘T doesn't bring
  back one of two tabs of a file that is still open.
- **Go to Definition:** by name, without a compiler; what is uncommitted in the project's own
  folder is found only by text search, which can take another kind of line for a definition.
  Of a function's own names it can miss: after a loop without braces, the loop's name; Java
  and Kotlin lambda parameters right after `->`; Kotlin lambdas inside a string's `${…}`; Ruby
  blocks inside a heredoc; Go's `var ( … )`; names C#, C++ and PHP take apart; closure
  parameters over several lines in Swift and Rust; Python's `match` patterns and `global`;
  shell variables; some in minified files and in code left half typed.
- **Your own terminal's ⌘K:** text cleared can come back when the terminal is attached again.
- **Find in Files:** one line a match; at most 2,000 lines; results don't follow
  later edits; no files over 8 MB, binary or ignored; a result far into a large
  file takes 0.2–0.5 s once.
- **Output storage:** a killed helper can lose 200 ms of output, a power cut about
  five seconds of output and relaxed records.
- **Runtime input closing:** requests queued then, `shutdown` included, are
  dropped unanswered (the app waits for its reply).
- **Questions as sheets:** with no window, or a stack over eight, a modal dialog.
- **Lagging or not kept:** an off-screen, unselected task's change counts lag up to
  15 s; diff and commit tabs aren't reopened after a quit.
- **Window:** dark only; at least 760 × 600 pt; the opt-in full screen beside the
  camera has no Space or Split View; a slow runtime can flash "Starting…".
- **Hosts:** Linux x86_64 and aarch64; 13 Linux-suite skips
  (`scripts/linux/skips.txt`); a Debug build without zig carries no host runtime.
- **Before 0.6.0,** About and Help say "All rights reserved".
- **Flaky tests** on a busy Mac are in FOLLOW_UPS.md; also the `listen::` socket
  test and `git_ops`' signal tests.
- **Old freezes, not proved fixed:** the October 18 hang; and November 8's and December 23's
  in CoreAnimation, with worker threads left suspended (evidence in `build/Hang-20261108/` and
  `build/Hang-20261223/`). Play runs without the debugger since; the **Noon (Release)** scheme
  still has it. If Noon freezes, `sample <pid> 2` before quitting: threads at
  `start_wqthread + 0` are the sign, and `resume-threads.c` in the second folder brings it back.

## Deferred until after release

- Intel, macOS 13 and older, the Mac App Store.
- Python HTTP-client calls (`requests`, `httpx`) on the map.
- Official Gemini CLI/OpenCode support, more adapters, provider conversation
  titles.
- A unified provider picker, a first-run checklist.
- Recovery copies, deleting unmerged work (automatic cleanup of merged
  work is no longer deferred: PL13).
- Running local agents after Atlas fully quits (tasks on an SSH host keep
  running), macOS and Windows hosts, automatic task
  decomposition, test-result ingestion.
- Accounts, billing.
- Replace across files.
- Renaming local task branches to `noon/<id>` (a change in `iso-code`).
- GUI automation frameworks and screenshot campaigns.

## How to resume

1. Read this file and AGENTS.md; check the branch and `git status`, and
   preserve edits you didn't make.
2. Do the user's newer request, else the first open item in **Next**.
   Check the model (AGENTS.md's model check) against the item's tag. Define
   the result and its checks, implement on a task branch, run the affected
   checks and a private Debug build, and get one fresh review.
3. Then take `main` (`git merge main`) and make the task's last commit,
   documentation only: **State**, **Next**, **Waiting on the user** and
   **Known limits** here (replace what changed, keep finished detail in
   commit messages, don't append history). Land with `scripts/land.sh`: it
   fast-forwards and pushes `main` and moves the Xcode Play folder
   (CLAUDE.md); report what it says blocks.
