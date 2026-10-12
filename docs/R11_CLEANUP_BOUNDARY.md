# R1.1 — permanent cleanup safety boundary

The user chose confirmed permanent deletion of stopped, merged, clean workspaces,
without a user recovery-copy feature. Existing preview/owner/journal code remains
useful, but there is currently no effectful cleanup API. This slice exposes none.

## Observable result and checks

Reproduce the two known Git hazards and test whether private directory staging
removes the remaining external-writer hazard. Run
`python3 scripts/test_cleanup_deletion_boundary.py` with only disposable fixture
repositories. Check a clean positive removal and preservation of source files,
source HEAD and the workspace branch in every case. Obtain one independent source
review of the counterexamples and the proposed boundary below; do not rerun the
whole application suite or drive the UI for this non-shipping probe.

## Findings

Normal force-free `git worktree remove` can delete ignored/Finder files added
after a clean observation and can execute a configured clean filter. It is not
the selected deletion mechanism, and the rejected status-child interception
proposal is not being revived.

Renaming a workspace into a private staging directory does not revoke file
handles already held by another process. Such a process can save through its
open handle after a final content/identity check and before unlink. File identity
pinning, Atlas/ISO locks and another advisory check do not exclude that writer.
The fixture deliberately schedules that save and demonstrates the loss of its
directory entry. This is a counterexample to a proposed primitive, not a
reproduction of an exposed Atlas cleanup operation.

## Accepted product boundary — answer A

The smallest practical contract requires the user to close editors, terminals
and other processes using the workspace before confirming cleanup, and not
resume them until cleanup finishes. Atlas still refuses running managed agents,
unmerged work, modified/staged/untracked/ignored files and identity changes at
its own admission and effect boundaries. It must not promise protection from
arbitrary external writes throughout deletion. The proposed implementation uses
original ownership, fresh no-filter content/ref checks, pinned directory/file
identities, a journal, private staging and removal limited to validated entries;
new/unexpected entries cause refusal rather than recursive sweeping. It preserves
source repositories, branches, session history and creation baselines. Partial
failure remains discoverable and never triggers automatic retry.

The user accepted boundary **A** on 2026-10-11: external writers must stay closed
through deletion. This authorizes implementation under that boundary, not real
user-data deletion now or a claim that the mechanism passed safety review. If the
user requires preservation against arbitrary external writers until deletion
finishes, the current no-copy design is blocked; consider deferring cleanup or
revising the preservation policy rather than spending another session on helper
dispatch machinery. Proceed with independent R2 release work while that decision
is pending. Implementation/recovery still need their own targeted checks and
fresh review after the decision.

## Model and execution

Standing user-declared GPT-6.1 Sol / High campaign override applies. Parent
model/effort are not verified from current selection metadata. Fresh source
review uses explicitly selected GPT-6.1 Sol / High with no inherited conversation.
No UI testing, production launch, user-session interruption or real-repository
deletion is part of this slice.

## Review checkpoint

Fresh no-history Sol / High review passed for `3579d6c`, limited to these
counterexamples and the proposed product question. Reviewer independently ran
4/4 fixtures with exit 0; report: `build/R11CleanupReview/review.md`. Integrated
locally into main. The user subsequently answered A; no destructive mechanism or cleanup API is
accepted by the earlier investigation review.
