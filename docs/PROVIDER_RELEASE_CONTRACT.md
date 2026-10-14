# Provider contract for the public release

Authenticated user acceptance is still pending. Automated fixtures and CLI help
checks do not establish that a paid task succeeds with a user's account.

| Provider/version | Atlas launch and observation contract | Current evidence |
| --- | --- | --- |
| Claude Code, any version (installed 2.1.299; earlier 2.1.296) | Literal prompt, isolated CWD, session-only hook plugin, existing login/permissions. Base hook observations remain; PostToolBatch is enabled from the inspected 2.1.289 contract onward. | Installed version checked, and the installed 2.1.299 binary names the PostToolBatch event; base prompt, attention, privacy and concurrent terminal fixtures pass. Real authenticated task pending. |
| Codex 0.160.0 and later (installed 0.162.1; earlier 0.162.0) | Default **Send task instructions** uses `codex_terminal`: `--no-daemon -- <literal prompt>`, isolated CWD, terminal replies/approvals and process status. Structured activity is unavailable. No hook/config/permission override is added. | Version/help and actual runtime discovery checked on 0.162.1; disposable launch/input/stop/restart/scope fixtures pass, including a newer fixture version. Real authenticated task pending. |
| Codex 0.160.0, prior adapter contract | `codex_hooks`: foreground literal prompt and invocation-only hooks; tools/attention/finished turns, no file read/edit attribution. `codex_terminal` also permits prompt-only launch. | Existing adapter regression fixtures pass. Exact version/help/features admission; hooks still require user trust. |
| Codex older than 0.160.0 or without the options, custom commands, Gemini/OpenCode | Manual terminal/process fallback; no inferred structured activity. User supplies instructions/options. Background/daemon behavior of arbitrary commands is outside the managed provider contract. | Experimental; no exhaustive version compatibility claim. |

Changing custom arguments, the executable, or opting out of task submission keeps
the manual launch path. Atlas does not upgrade providers, authenticate accounts,
grant permissions, infer tests passed from a finished turn, or attach to an
existing provider conversation. The task's requested areas are context, not an
access sandbox. Source repository files, session identity, creation baselines and
retained workspaces remain subject to the existing preservation rules.

**Latest versions (user decision, October 14):** Atlas always supports the
latest Claude Code and Codex. Version checks are minimums, not exact lists:
the Codex terminal contract accepts 0.160.0 and later while `--help` still
lists `--no-daemon` and `[PROMPT]`, with revalidated repository identity, and
refuses with a reason when an update drops them. Claude Code has no version
gate; its PostToolBatch hook starts at 2.1.289. Codex structured hooks stay
pinned to 0.160.0, whose hook payloads were checked; newer versions get the
terminal contract. [Official OpenAI hooks documentation](https://learn.chatgpt.com/docs/hooks)
requires review/trust of non-managed hooks; Atlas does not bypass that policy.

On the final release candidate, the user runs one authenticated task per provider
in a disposable repository, handles input/approval, inspects output/changes,
switches projects while work runs and stops the task. Record the exact versions
and outcomes. Final migration archives and candidate-wide checks remain R5.

Evidence for this slice: `build/R3Evidence/installed-contracts.json`, provider
fixture/unit/control logs, private arm64 Debug build and strict signature check.
