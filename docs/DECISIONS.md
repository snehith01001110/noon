# Scope and decisions

What was settled with the maintainer ("the user") and still holds, and what is
published. Work, questions and findings are
[GitHub issues](https://github.com/snehith01001110/noon/issues) (AGENTS.md, "Issues"),
finished work is in `git log`, and what we accept for now is in
[KNOWN_LIMITS.md](KNOWN_LIMITS.md). Replace what changes; don't append history.

## Release scope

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

## Decisions that hold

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

## Published

**Noon 0.7.0 / build 15 / RC30** (December 24, frozen `9f1d52f9`;
ZIP SHA-256
`3e0e18466ab5ff471d6c96a7f88a259472098be6cb07beae68cb8c71555be587`; gates in
`build/RC30/gates.txt` of the main checkout). RC29 (build 14) failed on GitHub's slow Macs, in
tests that waited a fixed time. No gate opens the app: a release's
first launch is the user's. Earlier releases, each with its evidence in
`build/RC<N>/`:

- 0.6.0 (RC26, `a18ac579`)
- 0.5.1 (RC21, `a5adb201`), 0.5.0 (RC20, `90af7417`), 0.4.3 (RC18, `801a05e3`)
- 0.4.2 (RC17, `11f0f080`; freezes at launch and can't update itself),
  0.4.1 (RC16, `ea5f28ff`), 0.4.0 (RC15, `732fc75c`)
- 0.3.0 (RC14, `4bc1f6f385`), 0.2.0 (RC13, `05436ed`), 0.1.0 (RC10, `d054465`)

The iPhone app goes to TestFlight, for internal testers only; its releases run on GitHub alone
(RELEASE_PACKAGING.md, "The iPhone app's release"). A new upload needs a higher build number and a
new yes. The next Mac release needs a new version, build and notes section.

The first App Store release is planned as **Noon for Coding Agents 1.0.0 (build 3)**,
for iPhone only, with France deferred. The home-screen name is Noon. The release
still needs the maintainer's approval to start ([AS7](https://github.com/snehith01001110/noon/issues/222)).
The Mac release that accompanies it will offer two Noon-operated default relays on
separate hosts ([AS2](https://github.com/snehith01001110/noon/issues/217)).

## Standing facts

- The repository is public at github.com/snehith01001110/noon (Apache-2.0).
- `main` is protected on GitHub (ruleset 27432917: a pull request the code owner
  approves, no force-push or deletion); the admin, and agents pushing as them,
  bypass it. Nobody else has write access: anyone but the user is a contributor (the
  user's decision, December 25). Outside contributors' workflow runs wait for approval.
- The hosted fast gate runs on pull requests and by hand; the local gate still
  runs before every merge. `gh workflow run runtime.yml --ref <branch>` runs the
  release's tests on any branch.
- A clean passing `verify.sh full` is recorded and reused by a release candidate
  with the identical tree, so running it early shortens the release.
- Codex's upstream is reviewed through 0.169.0 (November 19).
- Opus 5.5 at high effort is the standing executor and reviewer selection (November 6); an
  issue that names a model follows AGENTS.md's model check.
- App files sit at their size limits (`scripts/file_sizes.txt`): split before adding, and stage
  that file's lowerings only for the files being committed. A new Swift file under `Atlas/Models`
  or `Atlas/Views` needs no project entry (synchronized folders); one directly in `Atlas/` does.

## Not now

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
- The paid measurements of parallel agents (PA9, PA10: about 200 agent runs); the plan is in
  [#183](https://github.com/snehith01001110/noon/issues/183).
- Replace across files.
- Renaming local task branches to `noon/<id>` (a change in `iso-code`).
- GUI automation frameworks and screenshot campaigns.
