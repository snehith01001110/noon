# Named agents sharing a map region

October 16. The user reported that a second agent on the same region became
a numbered circle. Every agent should remain visible by name.

`ArchitectureTokenPlacement` now gives every agent its own capsule, sharing
the strip's width and wrapping into rows above the host when necessary.
No numbered discs, `+N` overflow or hidden-agent Locate fallback remain.
Slots/session IDs give stable order instead of touches swapping the lead.

`AgentTokenView` always renders the same name/color/state capsule, retaining
its task actions, panning, activity tooltip, accessibility and working pulse.
File details require at least 180 world points of width, so narrow capsules
give priority to names. Existing zoom thresholds remain. The canvas retains
an individual frame, activity and Locate target for every agent.

Completion checks: existing and updated focused presence tests (including
two agents, crowded narrow ports, wrapped rows, deterministic ordering and
parking), map controller harness, private Debug build and strict codesign,
diff/link checks and one fresh independent source review. Results pending.

Model check: bounded release UI revision under the standing campaign
GPT-6.1 Sol / High override; parent model/effort unverified. Fresh review
requests GPT-6.1 Sol / High, no inherited conversation.

UI and VoiceOver acceptance remain with the user. No app launch, screenshots,
UI automation, session interruption, push or publication. Runtime, provider
hooks, Git inspection and process ownership are unchanged.
