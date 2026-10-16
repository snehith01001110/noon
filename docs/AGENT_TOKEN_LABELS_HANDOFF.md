# Named agents sharing a map region

October 16. The user reported that a second agent on the same region became
a numbered circle. Every agent should remain visible by name.

`ArchitectureTokenPlacement` now gives every agent its own capsule in one
row along the host's top edge, sharing its width.
No numbered discs, `+N` overflow or hidden-agent Locate fallback remain.
Slots/session IDs give stable order instead of touches swapping the lead.

`AgentTokenView` always renders the same name/color/state capsule, retaining
its task actions, panning, activity tooltip, accessibility and working pulse.
File details require at least 180 world points of width and names 56;
narrower capsules show only the colored dot, the name staying in the
tooltip and VoiceOver label. Existing zoom thresholds remain. The canvas retains
an individual frame, activity and Locate target for every agent.

Completion checks: focused presence tests 10 (two agents, crowded narrow
ports, nothing above the edge line for 1–8 agents on 160/220/280 pt hosts,
deterministic ordering, parking), the map controller harness, a private
Debug build and strict codesign: all pass (`build/Capsules/`).

Review: one fresh light review FAILED with one major: wrapped rows rose up
to 195 pt above a small host, covering the system above, its edge labels or
the project title, and could hide an agent under another's strip. Repaired
by keeping one row on the edge (the width is split; below 56 pt only the
dot shows; an overfull row of minimum-width capsules extends evenly past
the host's sides, which needs about six or more agents on a 160 pt port).
Two minor notes stay for the user's visual check: other capsules resize when
an agent joins or leaves, and shared or narrow hosts drop the file name.

Model check: bounded release UI revision under the standing campaign
GPT-6.1 Sol / High override; parent model/effort unverified. Fresh review
requests GPT-6.1 Sol / High, no inherited conversation.

UI and VoiceOver acceptance remain with the user. No app launch, screenshots,
UI automation, session interruption, push or publication. Runtime, provider
hooks, Git inspection and process ownership are unchanged.
