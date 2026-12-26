# Known limits

What Noon doesn't do, or does imperfectly, and we accept for now. Something to be
fixed is an [issue](https://github.com/snehith01001110/noon/issues) instead. Remove a
line when a change makes it untrue.

## iPhone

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

## Git, merges and workspaces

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

## Agents and tasks

- **What agents are told:** a note arrives after the edit; shell edits only in
  plain literal forms; two tasks started together decide before either changed
  anything; Claude relays Noon's facts and over-warns, Codex never does; about
  +30 % input tokens on one-line tasks; 17 runs showed no fewer conflicts
  (`build/Agents/ac6-research/`).
- **Attachments:** a Codex model that takes no images leaves the first prompt unsent
  in its input, with Codex's own message; a Codex user's own restrictive permission
  profile can ask before a file that isn't an image; a PDF needs `pdftoppm` on the
  agent's computer (Claude Code, for a long one) or another tool there (Codex). A
  file dropped while a new Codex task asks to trust its folder or hooks can go into
  that question instead of the message (Codex doesn't say it is asking); drop it again.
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

## Map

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

## App, terminals and hosts

- **Terminal panel:** only beside the map and files; at most 16; not reopened after
  a quit; a host's end 15 minutes after Noon leaves; a shell's exit shows within
  1.5 s; a hidden terminal keeps 1 MiB of output; a timed-out close can bring its
  tab back once.
- **SSH terminals:** hidden terminals keep their newest 1 MiB on the helper. On
  return, Noon catches up from its last cursor and skips replies to terminal
  queries in the replayed output. A program that waited on one may need input
  after the terminal is visible again. First open and Resume request a 4 KiB
  preview, which may need earlier output to reproduce the full screen. A
  reopened, already visited terminal can also show recent output during a long
  catch-up. The preview is for viewing. Scrollback and input use the retained
  terminal, which restores its output and modes before accepting input.
- **A slow host disk:** agents stop a hook after 2 s, and Noon's own limit starts only once its
  program is loaded from that disk (DEVELOPMENT.md, "A hook that times out on a host").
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
  Of a function's own names it can miss: after a loop without braces, the loop's name; Kotlin lambdas inside a string's `${…}`; Ruby
  blocks inside a heredoc; Go's `var ( … )`; names C#, C++ and PHP take apart; closure
  parameters over several lines in Swift and Rust; Python's `match` patterns and `global`;
  shell variables; some in minified files and in code left half typed.
- **Your own terminal's ⌘K:** text cleared can come back when the terminal is attached again.
- **Find in Files:** one line a match; at most 2,000 lines; results don't follow
  later edits; no files over 8 MB, binary or ignored; a result far into a large
  file takes 0.2–0.5 s once.
- **Output storage:** a killed helper can lose 200 ms of output, a power cut about
  five seconds of output and relaxed records.
- **After a power loss:** when the disk lost records it had reported as written *and* kept an
  old index of the log, Noon can't tell that a checkpoint had already used them, and can open
  older records beside newer ones.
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
- **Two old freezes** aren't proved fixed (issue #165). If Noon freezes,
  `sample <pid> 2` before quitting: threads at `start_wqthread + 0` are the sign.
