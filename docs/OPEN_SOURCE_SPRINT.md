# The open source sprint (OP0–OP8)

Written on November 30, 2026, at the user's request: "i want to open
source noon. make the necessary tickets to open source this project. and
then execute them." Untagged; executed and reviewed on Opus 5.5 (session
metadata), with one fresh review of the repository changes (AGENTS.md).

## Status (November 30)

All nine tickets are done, and the repository is public.
- **Commits:**
  - this repository: `50c101a2` and `42c0d20e`, review repair `99cf2274`,
    then `280b7fa9`;
  - noon-releases: `e54e1f0`;
  - the site: `4680cb1`.
- **Review:** one fresh review found four majors. Each was repaired and
  confirmed, and the logo question went to the user.
- **Evidence:** in the main checkout's `build/OP0/` and `build/OP4/`.
- **Acceptance from Play:** the About box, which is the user's.

## The user's decisions (November 30, one question round)

- **License: Apache-2.0.** It is permissive, with a patent grant. It's the
  license family of `iso-code` and nearly every crate Noon ships, and it
  doesn't conflict with ELK's EPL-2.0. "Paid later" now has to come from
  what isn't the code (signed builds, the Noon name, services). No CLA.
- **The full Git history is published** (1,910 commits since October 6),
  not a squashed copy.
- **The repository is renamed `atlas` → `noon`** on GitHub. GitHub
  redirects the old URL, so the Play folder, worktrees and `land.sh` keep
  working. The code and docs keep the codename Atlas.
- **All the way:** the repository goes public with its security settings,
  and noon-releases' README and LICENSE and the site's footer are updated
  and pushed.

## Decisions taken for the user (say if any should change)

- **The issue tracker stays in `noon-releases`**, where the app's Send
  Feedback, the site and the README already point. The source
  repository's New issue page links there (an issue template
  `config.yml`), and its private security advisories take
  vulnerabilities.
- **No license header in each source file.** Apache-2.0 doesn't require
  one. LICENSE and NOTICE at the root cover the tree.
- **The Code of Conduct adopts the Contributor Covenant 2.1 by
  reference.** The file links to the full text and names the contact.
- **Security reports:** a private advisory, or the support address as a
  fallback. Only the latest release is fixed. The reporter is credited
  unless they'd rather not be. A report stays private until the fix
  ships or for 90 days, whichever comes first.
- **The Noon name and logo stay trademarks.** Apache-2.0 §6 grants no
  trademark rights. The logo's files and the code that draws it are under
  Apache-2.0 like everything else, with no copyright carve-out. The README
  says a copy you distribute needs:
  - its own name and icon;
  - its own bundle identifier, the updater's included;
  - its own update feed and key.

  A carve-out of the artwork could be added only before publishing. The
  review raised it, so it was put to the user. Their answer, before the
  switch: the artwork is Apache-2.0 like the rest.
- **A contributor's work is untrusted** (AGENTS.md, Autonomy). The
  maintainer's agents review pull requests by reading them. They never
  check out, build or run a contributor's code on the maintainer's Mac,
  where it would hold the user's credentials beside the Sparkle key. The
  key's move to offline storage stays the user's. It doesn't block going
  public: a contributor can't push to this repository, and the rule above
  keeps their code from running here.
- **The maintainer's own agent rules stay in the repository.** CLAUDE.md,
  AGENTS.md and the worktable are how this project is built, so they stay.
  CLAUDE.md's Play-folder rule now applies only where that folder exists,
  AGENTS.md says which sections bind only the maintainer's sessions, and
  absolute paths under the maintainer's home are gone from tracked files.
- **The three `archive/*` tags stay** (the worktable names one). The two
  leftover remote branches (`atlas/9e5034bf…`, `claude/amazing-maxwell…`)
  are deleted; both were merged.

## OP0. Audit (done November 30)

The result: nothing in the repository or on GitHub blocks publishing.

- **Every blob in history** (10,408, all refs) was scanned for private key
  blocks, cloud, GitHub, Anthropic, OpenAI, Slack, Stripe, npm and
  Supabase tokens, JWTs, app-specific passwords and password assignments.
  It was also checked for the Sparkle private key's exact content. No
  secret was found, and the key is in no blob. Hits, all harmless:
  - two fake RSA blocks in `evidence.rs` tests;
  - `ANTHROPIC_API_KEY='stand-in'` in two probes;
  - Excalidraw's own public Firebase browser keys, copied from its public
    `.env` into `Runtime/fixtures/architecture/excalidraw/expected.json`.
    GitHub's secret scanning may flag these. They are dismissed as used
    in tests.
- **Authors:** 1,900 commits by the user and 10 by "Claude". There is no
  other human author (the collaborator `kGeee` wrote none), so the user can
  relicense alone.
- **Dependencies:** all permissive (MIT, Apache-2.0, BSD, ISC, Zlib,
  Unicode, CC0), plus ELK under EPL-2.0 as a separate file.
  `iso-code` (ISO-Framework, public, MIT OR Apache-2.0) is fetched at a
  pinned commit that anyone can reach.
- **Building from source needs nothing private.** Signing is ad hoc (`-`)
  in the project, and the Developer ID is applied only by
  `scripts/release/`. Debug builds never start Sparkle.
- **GitHub would also expose:**
  - 69 Actions runs from November 5 (all refused for billing, no logs of
    value);
  - two merged leftover branches and three archive tags;
  - no pull requests, issues, releases, secrets, deploy keys or webhooks.
- **Personal details in tracked files:**
  - the user's Gmail as the support address (already public on the site
    and noon-releases);
  - absolute paths under the maintainer's home folder (CLAUDE.md,
    DEVELOPMENT.md, ISO.md, `map_corpus.json`);
  - private projects' names as test fixtures (paloma, pixel-pane);
  - the GitHub billing failure in the worktable and a few commit messages.

  The paths are removed (OP3). The rest is accepted with the full history
  (the user's answer above).

## OP1. Apache-2.0

The result: every place that states Noon's terms says Apache-2.0.

- LICENSE is the canonical Apache-2.0 text, and a short NOTICE names
  Noon, its copyright and where the third-party notices are.
- These say "Licensed under the Apache License 2.0", not "All rights
  reserved":
  - the app's copyright string (`NSHumanReadableCopyright`, both
    configurations);
  - the Terms sections of NOON_HELP.md and RELEASE_USER_GUIDE.md;
  - the UI checklist's About row;
  - the README.
- Checks: no tracked file outside vendored code and notices still says
  "All rights reserved" about Noon; `verify.sh static`; a private Debug
  build (the project file changed).

## OP2. Contributor documents

The result: a stranger can learn from the repository what Noon is, how to
build and test it, how to contribute, where to report bugs and
vulnerabilities, and what they may do with the Noon name.

- **README:** written for that reader, with:
  - building from source;
  - testing;
  - contributing;
  - the license;
  - "Building your own copy": change the name, icon, bundle identifier,
    `SUFeedURL` and `SUPublicEDKey` before distributing.
- **CONTRIBUTING.md:**
  - setup;
  - the checks a change needs;
  - the pull request flow (the code owner reviews every change to
    `main`);
  - file size limits;
  - agents working in the repository (AGENTS.md's shared sections);
  - inbound = outbound under Apache-2.0.
- **SECURITY.md:** GitHub's private vulnerability reporting, the support
  address as a fallback, what's in scope (the app, the runtime, the host
  helper, the update feed).
- **CODE_OF_CONDUCT.md:** described in the decisions above.
- **`.github/`:** a pull request template, and an issue template
  `config.yml` that sends bugs and ideas to noon-releases and
  vulnerabilities to advisories.
- Checks: every relative link in the new and changed Markdown resolves.

## OP3. Maintainer-only content

The result: nothing tracked depends on the maintainer's Mac or reads as an
instruction to a contributor's agent that only the maintainer can follow.

- **CLAUDE.md:** the Play-folder rule applies only where
  `~/Developer/atlas-play` exists, written with `~` and no absolute paths.
- **AGENTS.md:** a preface says which sections bind everyone (How to work,
  Preserve the application foundation) and which bind only the
  maintainer's sessions (Worktable, Autonomy, Model check).
- **Other files:**
  - DEVELOPMENT.md, ISO.md and `scripts/map_corpus.json` use
    placeholders for the maintainer's paths;
  - the workflows' comments no longer call the repository private;
  - `.gitignore` names `/noon-sparkle-key.txt`, so a fresh clone ignores
    it too (half of P0.1).
- Checks: `git grep` finds no absolute path under the maintainer's home;
  `verify.sh static`.

## OP4. A stranger's clone builds

The result: a plain `git clone` of the task branch builds and passes the
fast tier with nothing from this Mac's checkout. That clone has no
`.git/info/exclude` and no shared `Runtime/target`.

- Checks: `cargo fetch --locked`, `scripts/verify.sh fast` and a Debug
  `xcodebuild` with its own DerivedData, each with exit 0. The logs go in
  `build/OP4/`.

## OP5. GitHub before the switch

The result: what goes public is only what should.

- Delete the two merged remote branches.
- Set the description and homepage, with no "Private source".
- Rename the repository to `noon` and point `origin` at the new URL.
  `land.sh`, Play and the worktrees share that remote.
- Checks: `git ls-remote` lists only `main` and the archive tags; a fetch
  through the new URL works.

## OP6. Public

The result: anyone can read and clone the source, and the repository is
protected as a public one.

- Change the visibility to public.
- Turn on private vulnerability reporting, secret scanning, push
  protection and Dependabot alerts.
- Make every outside contributor's workflow runs wait for the
  maintainer's approval, not only a first-timer's.
- Check that the "main protection" ruleset still applies after the
  rename.
- Dismiss the Excalidraw fixture alerts as used in tests.
- Checks: an anonymous clone and `cargo fetch` (no credentials) succeed;
  the page is reachable logged out; the ruleset is active. Public
  repositories run GitHub's hosted runners free, so the Fast gate is
  started once by hand to see whether the billing block is gone.

## OP7. noon-releases and the site

The result: no public page says the source is closed.

- **noon-releases:**
  - the README links to the source and its license, in place of "the
    source code isn't public";
  - LICENSE is Apache-2.0, with a line that the binaries also carry their
    third-party notices.
- **The site:** the footer's License link points to the source
  repository's LICENSE, and a Source link sits beside it.
  `tools/check-site.py` passes.
- Both repositories are pushed, and the live pages are checked.
- The published 0.5.1 still shows the old copyright string in its About
  box until the next release (Known limits).

## OP8. The worktable

The result: the worktable says what changed and what waits on the user.

- **Release scope:** the Business and Distribution rows.
- **State:** a line.
- **Waiting on the user:**
  - the About box from Play;
  - whether to keep the decisions taken above;
  - the Sparkle key's backup (more urgent now that every clone lacks
    `.git/info/exclude`).
