# Provider contract for the public release

Authenticated user acceptance is still pending. Automated fixtures and CLI help
checks do not establish that a paid task succeeds with a user's account.

| Provider/version | Atlas launch and observation contract | Current evidence |
| --- | --- | --- |
| Claude Code 2.1.296, installed | Literal prompt, isolated CWD, session-only hook plugin, existing login/permissions. Base hook observations remain; PostToolBatch is enabled only for the previously inspected 2.1.289 contract. | Installed version/help checked; base prompt, attention, privacy and concurrent terminal fixtures pass. Real authenticated task pending. |
| Codex 0.162.0, installed | Default **Send task instructions** uses `codex_terminal`: `--no-daemon -- <literal prompt>`, isolated CWD, terminal replies/approvals and process status. Structured activity is unavailable. No hook/config/permission override is added. | Version/help and actual runtime discovery checked; disposable launch/input/stop/restart/scope fixtures pass. Real authenticated task pending. |
| Codex 0.160.0, prior adapter contract | `codex_hooks`: foreground literal prompt and invocation-only hooks; tools/attention/finished turns, no file read/edit attribution. `codex_terminal` also permits prompt-only launch. | Existing adapter regression fixtures pass. Exact version/help/features admission; hooks still require user trust. |
| Other/unknown versions, custom commands, Gemini/OpenCode | Manual terminal/process fallback; no inferred structured activity. User supplies instructions/options. Background/daemon behavior of arbitrary commands is outside the managed provider contract. | Experimental; no exhaustive version compatibility claim. |

Changing custom arguments, the executable, or opting out of task submission keeps
the manual launch path. Atlas does not upgrade providers, authenticate accounts,
grant permissions, infer tests passed from a finished turn, or attach to an
existing provider conversation. The task's requested areas are context, not an
access sandbox. Source repository files, session identity, creation baselines and
retained workspaces remain subject to the existing preservation rules.

The terminal contract deliberately accepts only 0.160.0/0.162.0 with the required
help options and revalidated repository identity. Newer versions are not presumed
compatible. Broader structured support is deferred rather than extending a
version gate without evidence. [Official OpenAI hooks documentation](https://learn.chatgpt.com/docs/hooks)
requires review/trust of non-managed hooks; Atlas does not bypass that policy.

On the final release candidate, the user runs one authenticated task per provider
in a disposable repository, handles input/approval, inspects output/changes,
switches projects while work runs and stops the task. Record the exact versions
and outcomes. Final migration archives and candidate-wide checks remain R5.

Evidence for this slice: `build/R3Evidence/installed-contracts.json`, provider
fixture/unit/control logs, private arm64 Debug build and strict signature check.
