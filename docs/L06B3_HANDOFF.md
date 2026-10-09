# L06.B3 restricted creation and owner records

Implementation branch `launch-l06b3`, based on reviewed UI/mainfe7e599. Standing user-declared GPT-6.1 Sol / High override; parent setup not independently observed. Required fresh correctness review follows frozen implementation and acceptance.

Bounded observable contract: new Atlas workspaces retain a versioned owner record alongside historical ISO UUID/date/baseline metadata. The record binds Session/Project, private-data filesystem identity, frozen root/common identity and exact path/branch/base. Restricted creation must not call general startup/list sweeps, setup, ports, attach, delete or GC. Persist Creating before Git; retain failed/incomplete artifacts; verify locked materialization and exact persisted owner before returning success.

State access must be bounded, fail closed on corrupt/oversized/future/invalid metadata, preserve unknown fields and use anchored no-follow directory/file access, checked lock identity and atomic fsync/rename/directory-fsync writes. Missing/replaced registered repositories must not be recreated. General ISO APIs remain unexposed. Existing sessions/history/baselines and A12 launch/merge/process identity gates remain authoritative; no implicit legacy owner adoption.

Implementation scope: maintained ISO restricted API/state storage, Atlas creation worker request/validation and regression fixtures. Acceptance: failure-before new owner/sweep/path safety checks, success/retained failure, state symlink/temp/oversized/future/corrupt/unknown-field and lock cases, independent simultaneous creation, signed archived-runtime retention/downgrade, full L11 and signed/native creation/restart/live continuity plus fresh independent review. Broader non-destructive reconcile/adoption is the next bounded phase before L07 cleanup; A04 setup environment stays separate.

Status: independent PASS at3e8796c for bounded restricted creation/launch; locally integrated main55e854c. Latest Current promoted/signature/runtime verified without launch. Final full906/signed97/native acceptance complete, all owned processes closed; campaign PAUSED at user request. Broader reconciliation/cleanup/release remain unfinished.

First implementation4e59c60 targeted7 restricted state units PASS; runtime build
PASS;11 black-box checks ran without skips,10 PASS and one fixture failed because
its synthetic state omitted serde default fields while asserting entire-entry
equality. Fixture now includes all standard fields; exact preservation assertions
remain. Log `build/L06B3aEvidence/targeted-2.log` retained. First scratch compile
needed an explicit closure Result type; its reused shared scratch target is
diagnostic only, excluded from acceptance. All subsequent acceptance uses immutable
own-Git source and fresh per-snapshot target/TMPDIR.

First full b/87dcf96 failed strict Clippy on two field-reassign-with-default
initializers; fixed with struct initializers, without suppression. Parent inspection
also requires carrying original owner intent through Runner and frozen owner record
into supervisor: validate exact Locked metadata under launch operation lock before
observer/provider probes and PTY. New paired valid/invalid direct-supervisor fixture
covers missing/future/Creating ownership and missing metadata without recreation.
Existing A12 negative supervisor fixtures now include valid owner evidence so their
filesystem refusal cannot pass merely because the added owner field is missing.

Candidate c/a3734e1 first full899 PASS with15 archives/no migration skips and four
optional ISO stress ignores; source296 inputs unchanged. This does not close review:
fresh reviewer independently reproduced R1 malformed state shape/version silently
defaulting to v1/empty and overwriting original bytes (five exact-c fixtures), and
R2 missing/future owner introduced during fake Claude version probe still reaching
actual PTY provider spawn. Valid paired controls included. Evidence
`build/L06B3ReviewEvidence/shapes-c.json`, `owner-during-probe-c.json`, `findings.md`.
Parent fixes explicit supported integer schema/object/versioned-map validation,
preserving supported v1/unknown fields, and exact frozen owner revalidation after
all probes immediately before PTY spawn. New mkdir parent directory is fsynced so
the state-home entry is durable before Creating/Git; source durability concern has
no crash reproduction. Fresh final gate/native/review remain required.

R3 normal concurrency is a preexisting required blocker: independent c/d paired private runtimes intermittently fail before Creating; two isolated diagnostic source/targets identify common StateLock openat O_CREAT returningENOENT. Pre-created regular lock control10/10PASS; actual signed reviewedB5 hash92528e3 repeats3/10fail. All failed fixtures/logs retained in build/L06B3ReviewEvidence. Pause B3 at2193 for separately bounded priority L08.A14 repair from reviewed main; B3 d full gate may finish only for its actual source. No native B3 GUI built/launched; actual signed B5 legacy private fixtures prepared, preparer closed. R1/R2 independently verified repaired on d, but no final PASS while R3 open.

Reviewed prerequisite A14 fcb437b independently PASS/no findings, parent second883/independent first883 plus signed81/native continuity/restart PASS, locally integrated maina3d3f22; Current signature/hash2548de0 verified without launch. Merge into preserved B3 retains all owner2193 code, integrates exact reviewed lock/new concurrency fixture, and keeps both verify suites. Old d903 is pre-A14 attribution only, not final merged acceptance. Final merged source/build/full/signed/native/independent B3 review next.

Final merged frozen candidate19b00da201ac44e34a86c319771908c59c13fb26: source298/252nonMarkdown, ownGit/fresh target/TMPDIR/15 archives in build/L06B3eEvidence; parent full session21727 running. Fresh /root/l06b3_final_review none-context Sol/High independently reviews combined source (not implementing). Final e native helpers preserve original actual signed B5 legacy data/path identities under build/L06B3dEvidence/native; before-final-build snapshot retains original session/ISO/source HEAD/status. No B3 GUI built/launched yet; no final acceptance claimed.

Fresh final review required R4 on19b00da: actual Git administrative lock removed before supervisor or during fake Claude version probe still permits probe/PTY launch while owner/state bytes remain unchanged. Paired valid control passes; evidence build/L06B3FinalReviewEvidence/locked-probe.json/findings.md. Repair requires actual matched Git registry record Locked before probes/under operation lock/postprobes; general inspection/merge validation retains prior contract. No automatic relock or deletion; artifacts stay retained. Worktree.validate_locked uses existing bounded GitReader/registration parser and supervisor invokes it at all three launch revalidation points. Existing paired owner probe fixture adds unlocked-before/unlocked-during vectors, asserting no probe before-unlocked, no PTY/provider in both, no relock/state mutation. Latest candidate tests/review/build pending.

User requested winding down to a clean pause: finish current bounded repair verification, commit/cleanup/latest candidate build; do not start another ticket. Update Current only after required final review passes, otherwise retain latest isolated candidate and clearly record blockers. Pause native goal only at completed checkpoint; campaign remains incomplete.

Winding-down repair frozen3e8796c34ba865528f7df6431149a06f29497ff6, parent final ownGit snapshot298 in build/L06B3fEvidence/source/new target/TMPDIR. New before fixture against actual19b runtime fails unlocked-before with actual provider probe/started, retained R4-new-fixture-before.log; initial incorrect unittest class name failed before execution and is separately excluded. Fresh reviewer repaired/source298/new target runs15-archive full gate session72759; latest signed L06B3f build and parent repaired full/native gates pending. Original private B5 legacy paths remain retained/closed.

Final candidate build and parent acceptance: immutable3e8796c,298 exact tracked
inputs; build/L06B3f privateIDdev.thenoonlight.atlas.l06b3f deep strict signature
PASS. Embedded runtimeSHA256
`c6656f869c694398e5964004e58907a2e3440c83e9cb6a2f544877dffb20c080`.
Parent actual-signed97 PASS: operation2, ownership15, identity17, Git21,
integration41 and one additional actual signed reviewed A14 upgrade/downgrade
control. All15 archive hashes verified, no required skips. Evidence
build/L06B3fEvidence/signed-summary.json/signed-results.json/signed-gate.log.
Reviewer independently passed signed34 changed/identity/operation checks and two
actual-signed killed-worker Creating/materialized restart controls, retaining
original owner/state/files and proving a new valid creation can proceed.

Private native15 assertions PASS at build/L06B3fEvidence/native/result.json:
original actual B5 legacy Session/ISO(no owner adoption)/output exact; new exact
owner IDs/path/branch/base/root/common/private-data identities and actual Git
Locked; same ShellPID4902/starttime/cwd/session through project/area navigation,
focus/restore and history inspection; unsent input retained, executes once;
explicit Stop/controlled Quit/restart keeps exact stopped history/output/ISO,
no auto-start. Reviewer independently checks raw12+7 native assertions and
screenshots. Both native apps81529/37481, serves81555/37496 and owned
worker/supervisor/Shell4348/4726/4902 absent; all-native-closed.json/app-closed.json.
Original private B5 data/workspace/source paths retained. Early UI capture guard
refused due a stale node_repl lexical identifier, with no implicit launch or UI
action; corrected uniquely named guarded capture. An inline process assertion
syntax error failed before execution; corrected process_snapshot.py. These are
excluded harness attempts, not application failures.

Parent pre-R4 merged19b full906 PASS is historical attribution only, not final
acceptance. Final repaired full regression is independently run on exact3e source
by fresh none-context /root/l06b3_final_review configured GPT-6.1 Sol/High. Its
first run stopped on deterministic AF_UNIX fixture socket path overflow caused
by the nested evidence TMPDIR; paired110-byte failure/99-byte success proves the
harness cause. Original log/exit preserved; no source/assertion edits. Exact-source
full rerun uses a61-byte private TMPDIR and remains pending. The earlier separate
A14 opaque pre-lock Codex rejection remains preserved/A05 cause unestablished.
No parent duplicate full rerun is used to claim final acceptance: final reviewer
full plus parent's actual signed/native changed-path acceptance are the gates.

Latest default-ID build staged in build/L06B3Current from the exact immutable
source, deep strict signature and same runtime hash PASS, never launched.
Authoritative build/Current remains reviewed A14 until final independent PASS.
Do not start another ticket: user requested commit/cleanup and pause.

Final independent PASS: /root/l06b3_final_review, no inherited conversation, did not implement; configured GPT-6.1 Sol/High. Accepted source3e8796c34ba865528f7df6431149a06f29497ff6. Full906 exit0 (Runtime123/ISO231/Python381/Core90/application56/Terminal25),15 verified archives/zero required skips/four documented optional stress ignores; all298 source hashes unchanged. Independent signed34, crash checkpoint2 and raw native19 PASS, parent signed97/native15 assessed. No open required bounded findings. Review build/L06B3FinalReviewEvidence/review-summary.md, repaired/verification-counts.json/final-audit.json; diagnostics retain the deterministic long-socket harness failure and exact-source corrected rerun. No reviewer fixtures remain. Broader reconciliation/adoption/A04/A05/L07/S4 and release/human/provider gates remain open.

Clean pause checkpoint: local main integration55e854c39a3b2f0606fdde9e4cc00bf8bc619cc0. Verified default-ID staging build promoted to build/Current/Build/Products/Debug/atlas.app; deep strict signature and runtimec6656f869c694398e5964004e58907a2e3440c83e9cb6a2f544877dffb20c080 verified again after promotion, never launched. build/L06B3fEvidence/current-proof.json/current-signature.log/parent-process-cleanup.json; previous reviewed Current retained at build/L08A14CurrentBeforeB3. Task branch retained, no push/publish or user session interruption. Native goal pause is the final chat action after committing this handoff. A later continue starts non-destructive L06 reconciliation/adoption, with current source/build/test/review accepted; no B3 process to resume.
