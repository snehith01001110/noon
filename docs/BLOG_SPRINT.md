# The blog sprint (BL0–BL5)

Written on November 20, 2026, at the user's request: "create a blog post on
thenoonlight.com which will highlight the design decisions that we chose and
why we chose them … backed by common design principles and latest research …
include statistics … This will be the first of a few blog posts, so you
should format the website accordingly. Conduct the necessary research and
create the tickets … another agent will execute them. This is only a change
to the website, not the Atlas repo."

The research is done and is in this file. The tickets are written for a
session that starts with no memory of it. Nothing is started.

**Executor and reviewer: [Opus 5.5 or Fable 5.2, high+]**, the fact-check
(BL4) by one fresh Opus-or-stronger subagent that wrote none of it.
Written by Fable 5.2 at high effort (session metadata).

## Status (November 20)

- BL0 done (`5cac6cf` on the site's local `blog` branch, not pushed): the
  blog, template, feed, preview cards, `tools/check-site.py`.
- BL1 done: `build/Blog1/claims.md` (48 rows re-read at the source on
  November 20: 35 confirmed, 12 changed, 1 cut; plus three newer preprints,
  two against the design, which the post cites).
- BL2 done: `build/Blog1/draft.md` (2,374 words, three titles).
- BL3 done (`c1ab4be`): the page, generated from the draft by
  `build/Blog1/make_page.py` with `figures.py`.
- BL4 done: one fresh fact-check (`build/Blog1/review.md`): four majors
  and five minors, repaired (`4f2f552`, `b9497ac`) and confirmed.
- BL5: the user chose title option 2, "How Noon's agents learn about each
  other" (`bcb9232`); the preview and "publish" wait for them.

## For the executor: how to work these tickets

- **Removed sources.** The sprint files this one cites (`AC_SPRINT.md`,
  `MAP_ZOOM_SPRINT.md`, `LAUNCH_SPRINT.md`, `SSH_SPRINT.md`,
  `TERMINAL_SPRINT.md`) left `docs/` on November 20, finished;
  read them with `git show b53c49ae:docs/<name>`.
- **Where.** The site is `snehith01001110/theNoonLight` (GitHub Pages from
  `main`, no framework, no build step; read its README first). The user's
  clone is `~/Documents/thenoonlight`; on November 20 it was 20 commits
  behind `origin/main` with no local changes. Don't work in it and don't
  pull it. Fetch, then work in a worktree:
  `git -C ~/Documents/thenoonlight fetch origin` and
  `git -C ~/Documents/thenoonlight worktree add ~/Developer/noon-site-blog -b blog origin/main`.
  Commit on `blog`. Remove the worktree when BL5 is done.
- **Nothing is pushed without the user's word** (AGENTS.md: the site is
  another remote). That covers the `blog` branch too. BL5 is the push.
- **Nothing changes in this repository** except this file's Status, the
  worktable and the evidence under `build/Blog1/` (untracked, as other
  tickets' logs).
- **Preview.** `python3 -m http.server 8080 --directory ~/Developer/noon-site-blog`
  in the background, then `curl` the pages. Stop it when done. The user
  looks at `http://localhost:8080/blog/` themselves.
- **Looks are the user's.** Agents check structure, links and text, not
  appearance. No screenshots (AGENTS.md). See "Decisions taken for the
  user", item 6.
- **The site's promises hold on every new page:** no cookies, no analytics,
  nothing loaded from other sites (fonts, scripts, images and styles are
  self-hosted; charts are inline SVG). Readable with JavaScript off and
  with Reduce Motion. Dark only, as the home page.
- **Every number in the post is in the ledger** (`build/Blog1/claims.md`,
  BL1) with its source read at the source. A number that can't be re-read
  is cut, not softened.

## The post

**Series:** "Design notes" (the user can rename it). This is number 01.

**Working title:** "Agents don't talk to each other". Alternatives for the
user: "How Noon's agents learn about each other", "Tell, never block".
Address: `/blog/agents-dont-talk-to-each-other/`.

**Subject** (taken from the conversation the request came out of; say if
the first post should be about something else): how several agents on one
repository learn what the others are doing, and what Noon chose not to
build.

**Reader:** the launch user (the worktable's Audience row): a developer who
already runs Claude Code or Codex in a terminal and wants several at once.

**Length:** 1,800–2,500 words, about ten minutes. Five or six figures.

**The argument, in one paragraph.** Parallel agents collide often. The
obvious answers (let agents message each other, let them claim files, stop
an edit that would collide) each cost more than they return, and the
research and Noon's own runs say so. Noon does the cheap, certain things
itself: a workspace per task, facts observed from what agents do, a short
note at the moment a fact matters, a merge actually tried ahead of time,
and the same facts in front of the person. It never blocks.

**What "best" means here.** The post argues that this is the best trade
among the alternatives, on named criteria, with a comparison table. It
does not say Noon's notes prevent conflicts: Noon's own runs didn't show
that (below). Say what was measured, including what didn't go Noon's way.
That section is the post's strongest part, not a weakness to bury.

### Outline

Each section: the decision in a sentence, the alternative, the evidence,
what it costs. Numbers come with their denominators and their source's
kind (peer-reviewed, preprint, a vendor's post, documentation, Noon's own
runs).

1. **Agents collide.** Ledger rows A1–A4.
2. **A workspace and a branch per task.** A collision costs a merge, not
   lost work. Copy-modify-merge against lock-modify-unlock. Rows B1–B3.
3. **Agents never message each other; Noon is the board.** Rows C1–C8.
4. **Facts observed, not declared.** Hooks, file watching, Git. Rows D1–D3.
5. **Say little, at the moment it matters.** The four moments, the budgets
   (a brief at most 600 characters, a note at most 240, silence otherwise,
   the same file again after ten minutes), and what it costs. Rows E1–E6.
6. **Try the merge ahead of time.** The forecast runs a real merge of each
   pair, not a guess from file names. Rows F1–F3.
7. **Tell, never block.** No claims, no locks, no held edits. Rows G1–G5.
8. **What we measured, and what it didn't show.** Rows H1–H7, with the
   limits beside them.
9. **The person sees the same facts.** The map's tokens and amber rings,
   the forecast, "Noon told it N× recently" on the row. One short
   paragraph.
10. **What would change our mind.** Longer tasks; changes that merge
    cleanly and still break each other (rows F2, I1). No promise of a
    feature (decision 4 below).
11. **References,** numbered, each a link, each marked with its kind.

### The comparison table (section 7 or 8)

Rows: agents message each other; agents claim files before writing; Noon
holds or denies a colliding edit; one shared checkout; no coordination;
what Noon does. Columns: works across Claude Code and Codex; cost in
tokens; keeps the agents working in parallel; what happens when it fails;
the evidence (ledger row). Every cell is a fact from the ledger or says
"not measured".

### Figures

Inline SVG in the site's colour tokens, each with a text equivalent.

1. Two small diagrams side by side: agents all messaging each other, and
   agents each talking only to Noon.
2. One task's timeline with the four moments Noon speaks and the long
   silences between, the character budgets written on it.
3. Stat tiles for section 1 (one number each, its denominator and source
   under it). Not one bar chart: the numbers have different denominators.
4. Noon's own runs as dots, one dot a run: 4 of 7 silent, 8 of 17 told,
   conflicting runs filled. The small sample is visible in the picture.
5. The claims trade from row G2 as two bars side by side: merges that
   succeed, and work that ran one at a time.
6. The comparison table (HTML, not a picture).

## The evidence

Read on November 20, 2026, at the source unless the last column says
otherwise. BL1 re-reads every row before the post uses it. Quotes are
verbatim.

| Row | Claim | Source | Kind | Read |
| --- | --- | --- | --- | --- |
| A1 | 27.67 % of agents' pull requests conflict: 142K+ pull requests from 59K+ repositories, 107K+ replayed as merges, 29K+ conflicting. Agents' pull requests only; no comparison with people's. | Ogenrwot & Businge, "AgenticFlict", AIware 2026, arXiv 2604.03551 | peer-reviewed | abstract and tables |
| A2 | Bigger changes conflict more: "a median churn of 2 lines have a conflict rate of approximately 9.9%"; 25 lines, "nearly 30%". | same | | results section. Don't quote its per-agent rates: its table and prose disagree. |
| A3 | "40.2% of repositories contain co-active agent-authored PR pairs"; replaying 747 such pairs, textual conflicts were "41.7% vs. 19.8%" for pairs from two different agents against pairs from one. Only 0.5 % of pairs were cross-agent, so that group is small. | Xu, Subramanian & Karthik, arXiv 2607.04697 (33,596 pull requests, 2,807 repositories) | preprint | abstract |
| A4 | People collide too: "16 percent of all merges required human effort to resolve textual conflicts"; "33 percent of merges that were reported to contain no textual conflicts by the VCS in fact contained higher-order conflicts" (build or test failures; measured on three of the nine systems, 399 clean merges); "conflicts persist, on average, for 3.2 days (with a median conflict persisting 0.7 days)". | Brun, Holmes, Ernst & Notkin, "Early detection of collaboration conflicts and risks", IEEE TSE 39(10), 2013 (nine systems, 3.4 million lines) | peer-reviewed | the paper's PDF |
| B1 | On one checkout: "Two teammates editing the same file leads to overwrites. Break the work so each teammate owns a different set of files." | Claude Code docs, agent teams, code.claude.com/docs/en/agent-teams | documentation | page |
| B2 | Locks: "Locking may cause administrative problems." "Locking may cause unnecessary serialization." "Locking may create a false sense of security." Merging: "most of their concurrent changes don't overlap at all; conflicts are infrequent." | "Version Control with Subversion" (1.7), Version Control Basics, svnbook.red-bean.com | book | page |
| B3 | An agent's own words in a held run: "My worktree is separate, so making this edit won't overwrite its work. I'm going ahead and will flag the conflict." | Noon's runs, `build/Agents/ac6-research/CONCLUSION.md`, point 8 | Noon's own | record |
| C1 | Two agents working together with a message channel succeed less often than one agent doing both tasks: "30% lower success rates" on average. Failure modes named: channels "jammed with vague, ill-timed, and inaccurate messages", agents that "deviate from their commitments", wrong expectations of the partner. | "CooperBench: Why Coding Agents Cannot be Your Teammates Yet", arXiv 2601.13295, ICLR 2026 | peer-reviewed | **search summary only: read the paper** |
| C2 | "agents typically use about 4× more tokens than chat interactions, and multi-agent systems use about 15× more tokens than chats." | Anthropic, "How we built our multi-agent research system", June 13, 2025 | vendor's post | page |
| C3 | "some domains that require all agents to share the same context or involve many dependencies between agents are not a good fit for multi-agent systems today. For instance, most coding tasks involve fewer truly parallelizable tasks than research". The same post's 90.2 % gain is for research, not code: don't use it without that. | same | | page |
| C4 | Seven multi-agent frameworks failed on 41 % to 86.7 % of tasks; 1,642 annotated traces; 14 failure modes, agreement κ = 0.88. Modes between agents: reasoning-action mismatch 13.2 %, task derailment 7.4 %, failing to ask for clarification 6.8 %, conversation reset 2.2 %, ignoring the other agent's input 1.9 %, withholding information 0.85 %. | Cemri et al., "Why Do Multi-Agent LLM Systems Fail?", arXiv 2503.13657 v3 (listed as a NeurIPS 2025 poster: confirm) | peer-reviewed (confirm) | HTML. The three categories' totals are in a figure: read them there, don't sum. |
| C5 | "Share context, and share full agent traces, not just individual messages"; "Actions carry implicit decisions, and conflicting decisions carry bad results". | Walden Yan, Cognition, "Don't Build Multi-Agents", June 12, 2025 | vendor's post | page |
| C6 | A shared board read by the agents that need it was "competitive with the SOTA static and dynamic MASs by achieving the best average performance, and at the same time manage to spend less tokens." | Han & Zhang, arXiv 2507.01701 | preprint | abstract |
| C7 | Awareness is "an understanding of the activities of others, which provides a context for your own activity"; awareness "provided and exploited passively through the shared workspace" lets people "move smoothly between close and loose collaboration". | Dourish & Bellotti, "Awareness and Coordination in Shared Workspaces", CSCW 1992 | peer-reviewed | the paper's PDF |
| C8 | A message from one agent to another is a way in for a planted instruction that then copies itself from agent to agent. | Lee & Tiwari, "Prompt Infection", arXiv 2410.07283 | preprint | **search summary only** |
| D1 | "it's crucial for the agents to gain 'ground truth' from the environment at each step (such as tool call results or code execution) to assess its progress." | Anthropic, "Building effective agents", December 19, 2024 | vendor's post | page |
| D2 | "you should consider adding complexity only when it demonstrably improves outcomes." | same | | page |
| D3 | What Noon observes and how: hooks (reads, edits, turns), workspace file watching, Git change lists. | `docs/PROVIDER_RELEASE_CONTRACT.md`, "What Noon tells agents, and when" | Noon's docs | current |
| E1 | "good context engineering means finding the smallest possible set of high-signal tokens that maximize the likelihood of some desired outcome." Also its "just in time" passage. | Anthropic, "Effective context engineering for AI agents", September 29, 2025 | vendor's post | page |
| E2 | 18 models: "Even a single distractor reduces performance relative to the baseline"; "model performance consistently degrades with increasing input length." | Chroma, "Context Rot", July 14, 2025, trychroma.com/research/context-rot | vendor's report | page |
| E3 | The four moments and their limits (600 and 240 characters, two files a note, ten minutes). | provider contract, as D3 | Noon's docs | current |
| E4 | The hook's time, 95th percentile on 10 tasks of 5,000 changed files: a note 3 ms, a prompt 8 ms, a brief 29 ms; it stops at 500 ms and prints nothing on any error. | provider contract, as D3 | Noon's own | current |
| E5 | The standing cost of Noon's three tools: Codex carries their definitions in every request (the bar is 600 tokens, about 11 % of its built-in tools' 5,290); Claude Code carries only their names until it loads them. | `docs/AC_SPRINT.md`, "Token budget" and the baseline table. **Re-measure or say "as measured on Claude Code 2.1.319 and Codex 0.166.0".** | Noon's own | November 6 |
| E6 | Median input tokens a task with Noon's facts on: Claude Code 173k → 230k (+33 %), Codex 70k → 91k (+30 %), nearly all a cached prefix sent again on one or two extra requests. One-line tasks: the share is overstated, the one or two requests hold. | `CONCLUSION.md`, point 9 | Noon's own | record |
| F1 | Guessing from file names misses conflicts: of 167 textual conflicts in 715 pairs, "79 conflicts (47.3%) occur despite disjoint authored file sets." Replaying the merge is cheap: "median 0.02 s". The authors attribute the 47.3 % to how they approximate the merge, so word it as theirs. | Subramanian, Xu & Karthik, arXiv 2610.04779 | preprint | abstract |
| F2 | A clean merge isn't a working merge: on built tasks "interference occurred in 97% of runs" although each change passed alone; on 417 real Django pairs, "only one" of 834 runs did. Use both numbers together. | Xia, Wu & Park, "Passes Alone, Fails Together", EXPRESS 2026, arXiv 2609.25396 | peer-reviewed (workshop) | abstract and HTML |
| F3 | How Noon forecasts: each pair's merge run by Git (`merge-tree`) on the tasks' current state. Known limit: 190 live pairs pass the 60 s deadline. | `Runtime/src/coordination/forecast.rs`; the worktable's Known limits | Noon's code | read the file |
| G1 | The history of locks, B2. | | | |
| G2 | Claims before writing made merges succeed more, by making the work take turns: integration success "from 65.6% to 96.7%"; it "serialized 96.7% of executions, including 93.3% of clean cases"; the results "do not establish useful wall-clock parallel speedup". 30 task pairs, three seeds, one author. | Nikolaev, "Claim Plane … A 30-Pair, Three-Seed Confirmatory Study", arXiv 2608.00947 | preprint | abstract |
| G3 | A gate that keeps agents off each other's files removes "a median 91.7% of labeled scope collisions at 65.0% makespan inflation." | as F1 | preprint | abstract |
| G4 | Warnings alone aren't relied on: "no agent surfaced a warn (0/100)"; "reliably stopping a running agent needs enforcement, not a request." Agents found planted answers in 79–81 % of runs and used them in 37–50 %. | Munirathinam, arXiv 2606.06460; Engländer et al., arXiv 2604.17609 | preprints | abstracts |
| G5 | Noon's holds: of 3 held edits where the agent had a choice, 1 changed course; where the user had ordered the edit, both held agents made it again, as told. | `CONCLUSION.md`, point 8 | Noon's own | record |
| H1 | 31 paid runs of two real agents on one repository, 30 scored. | `CONCLUSION.md` | Noon's own | record |
| H2 | With Noon's facts on, 8 of 17 runs conflicted; silent, 4 of 7. No measurable difference. | same, Results | | record |
| H3 | Agents read and ask: 46 of 46 told tasks called Noon's tools before editing (the brief asks them to). | point 1 | | record |
| H4 | Claude Code named the other task in its final message in 22 of 22 told tasks; Codex in 0 of 24. | point 2 | | record |
| H5 | Outcomes followed each agent's habits more than Noon's facts; a fresh fact about the other's change moved the agent in 4 of 8 cases. | points 3–4 | | record |
| H6 | The limits: a toy repository, one-line tasks done in 15–60 s, two or three runs a cell, one model each, no project instructions. | Limits | | record |
| H7 | What changed because of it: shell edits get their note; answers read the last 60 s of edits; "no changes" never reads as an all-clear. What wasn't built: claims, holds. | the worktable (AF1; "Decisions that hold") | | current |
| I1 | "A message describing the completed concurrent change recovered 82% of runs", about 130 tokens. The message was written by the benchmark, not by an agent at work: "We do not evaluate messages generated during ongoing work." | as F2 | | abstract and HTML |

**Not read at the source on November 20** (BL1 reads them or the post
leaves them out): C1 and C8 (above); Heylighen, "Stigmergy as a universal
coordination mechanism", Cognitive Systems Research 38, 2016 (coordination
through traces left in a shared medium: the principle behind section 3);
Sarma, Redmiles & van der Hoek, "Palantír", IEEE TSE 38, 2012 (people shown
others' parallel changes left fewer conflicts unresolved); Ghiotto et al.,
"On the Nature of Merge Conflicts", IEEE TSE 2018; Weiser & Brown on calm
technology (for section 9). Codex's hooks page ("Context from multiple
hooks and plugins adds up and can degrade model performance") was read on
November 6 (`build/Agents/ac6-research/literature.md`): read it again.

**Noon's own records to read first:** `docs/AC_SPRINT.md` ("The question",
"What the research says", "The decision", "Why not the alternatives"),
`build/Agents/ac6-research/CONCLUSION.md` and `literature.md`, the provider
contract's section named above, and the worktable's "How agents learn
about each other".

### What the post must not say

- That Noon's notes prevent or reduce conflicts (H2).
- "The best" without the criteria beside it.
- That no text written by an agent reaches another agent: a task's name
  can be the title its agent gave the conversation, and other agents are
  told names. Say what is told: a name, an agent, files, times.
- That Noon reads no prompts: other agents are told the first line of a
  task's instruction when that is its name, and those agents' providers
  receive it.
- A preprint's number without the word "preprint", or a vendor's number as
  independent research.
- A number about one group as if it were about another: A1 is agents'
  pull requests, A4 is people's merges, C3's 90.2 % is research tasks.
- Anything about a product whose documentation wasn't read. Claude Code's
  agent teams are quoted from their docs (B1) and are experimental there:
  say so. Name no other tool.
- A feature that isn't on `main`, or a promise of one.
- AC6's "E3", "ND2", "AF1" or any ticket name. Plain words.

### How it reads

Plain and specific, in "we". Short sentences. No "revolutionary",
"seamless" or "game-changing". The main clause carries the point; one idea
a paragraph. Every figure has its number in the text too. US English, as
the site.

## Decisions taken for the user (say if any should change)

1. **The first post's subject** is how agents learn about each other.
2. **The series** is "Design notes", posts numbered `[01]`, `[02]`, in the
   site's own label style. Later subjects are candidates only (end of this
   file); the blog lists what exists, never what's coming.
3. **The post reports Noon's own runs with their numbers,** naming Claude
   Code and Codex and their versions, including that the notes didn't
   reduce conflicts and that Codex never mentioned the other task. Say if
   the agents shouldn't be named.
4. **No roadmap in the post.** Section 10 says what evidence would change
   the design, not what will be built.
5. **Byline** "Snehith Nayak", as the site's footer and metadata.
6. **Agents don't look at the pages.** If a headless, off-screen render of
   the blog pages (no window, like the map's renders) is allowed, say so
   and BL3 uses it; until then looks are checked by the user from the
   local preview.
7. **No feed reader sign-up, comments or newsletter.** An Atom feed only.
8. **The home page changes by one link** ("Blog" in the footer row). No
   new section, so its draw-in effect is untouched.

## BL0: the site holds a blog

**Result:** `/blog/` lists posts; a post is a folder with one `index.html`;
adding the next post is copying a template and four small edits.

- `blog/index.html`: the series' name, one line on what it is, the posts
  newest first (number, title, one sentence, date, minutes).
- `tools/post-template.html` (not served as a post): header (Noon's logo
  linking home, "Blog" linking `/blog/`), the label (`[01] Design notes`),
  title, a standfirst, byline, date and minutes, the article, references,
  previous and next post, a download link, the home page's footer without
  its checksum.
- `blog/blog.css`: the reading layout. Text in Inter at 17–18 px with a
  line height near 1.65 and a measure near 68 characters; headings in
  Bricolage Grotesque; labels and captions in Martian Mono; `h2` with
  anchors; figures with captions; stat tiles (a number, what it counts,
  its source); a callout for "what we measured" and "limits"; tables that
  scroll sideways on a phone; code; numbered references; focus rings.
  Colours only from `style.css`'s tokens; body text at 4.5:1 or better.
  No animation.
- Pages load `/style.css` (tokens, fonts, footer) and `/blog/blog.css`,
  by absolute paths. Don't restructure the home page's CSS. Check that
  nothing in `style.css` or `swarm.css` hides content on a page without
  the home page's scripts (the `sw-hold` class).
- Each page's head: title, description, canonical, Open Graph and Twitter
  tags, the icons, `<link rel="alternate" type="application/atom+xml">`,
  JSON-LD (`Blog` on the index, `BlogPosting` on a post: headline, dates,
  author, image).
- `blog/feed.xml`: Atom, written by hand, one entry a post.
- `sitemap.xml`: `/blog/` and each post.
- A link preview image per post: extend `tools/make-og.py` to take a title
  and write `blog/<slug>/og.png` (1200 × 630).
- `index.html`: "Blog" in the footer row, and the feed's `<link>`. Nothing
  else on the home page changes.
- `README.md`: "Writing a post" (copy the template; add the index entry,
  the feed entry, the sitemap line and the preview image; the next number).
- `tools/check-site.py` (run with `python3 -I`): every local `href` and
  `src` resolves to a file; no page loads anything from another host; the
  feed and the sitemap parse and list the same posts as the index; each
  post has its title, description, canonical, preview tags and JSON-LD that
  parses; every `h2` has an `id`; every figure has a text equivalent.

**Checks:** `tools/check-site.py` exit 0; each new address answers 200 from
the local preview and an unknown one still gets `404.html` on Pages' rules;
`xmllint --noout` on the feed and sitemap; `git diff origin/main -- index.html`
shows only the footer link and the feed link; the pages hold their text
with a placeholder post and JavaScript off (`curl` shows the article).

## BL1: the ledger

**Result:** `build/Blog1/claims.md` in this repository: one row for every
number and quotation the post may use, re-read at its source.

- Start from "The evidence" above. For each row: the claim as it will be
  worded, the source, its address, the verbatim sentence, the date read,
  the kind, and a status (confirmed, changed, cut).
- Read the rows marked "search summary only" and "not read at the source";
  confirm C4's venue and read its three category totals from the figure;
  confirm each preprint is still a preprint (a venue is worth saying).
- Noon's own rows: read the record named, and for D3, E3, E4, F3 and H7
  the current docs and code, since the product moved after November 6
  (shell edits, the one-name change). E5 is re-measured with
  `scripts/measure_agent_channels.py` (no account needed) or worded with
  its versions.
- Look once more for anything newer than this file that bears on a
  section, for or against, and add it. A source that weakens the argument
  goes in.
- No paid agent runs.

**Checks:** every row has a status and an address that answers; no row
rests on a secondary write-up alone; the list of cut rows is at the end.

## BL2: the text

**Result:** `build/Blog1/draft.md`: the post's words, the comparison table
and each figure's specification (what it shows and its data), from the
ledger only.

- Follow "The post" above: the outline, "What the post must not say",
  "How it reads".
- Each number is followed by its reference; each reference is in the
  ledger as confirmed.
- The table's cells are ledger rows or "not measured".
- Three titles and standfirsts for the user to choose from.

**Checks:** a script or a careful pass lists every number and quotation in
the draft against the ledger with none unmatched; 1,800–2,500 words; no
ticket names; the "must not say" list read against the draft line by line.

## BL3: the page

**Result:** `blog/agents-dont-talk-to-each-other/index.html` in the site
worktree, from the template, with the figures as inline SVG, listed on
`/blog/`, in the feed and the sitemap, with its preview image.

- Figures: the six above. The site's tokens (aqua, pink and green are the
  three agents; amber is attention). Each has `role="img"`, a `<title>`
  and `<desc>`, and its data as text or a table nearby. Labels are text,
  not outlines, at 12 px or more at a phone's width. The `dataviz` skill
  has the method.
- The comparison table is HTML with a caption and header cells.
- References link out with plain `<a>`; nothing is loaded from them.
- The date is filled in by BL5.

**Checks:** `tools/check-site.py` exit 0; the text of the page equals the
draft's (extract and diff); each figure's numbers equal the ledger's;
readable from `curl` alone; the home page's diff is still two lines.

## BL4: the fact-check

**Result:** one fresh subagent that wrote none of BL1–BL3 has checked the
page against the sources, and its findings are repaired and confirmed.

- Give it: this file, the ledger, the draft, the page, and AGENTS.md.
- Ask for blockers and majors only: a number or quotation that doesn't
  match its source; a claim stronger than its evidence; a source's kind
  missing; anything on the "must not say" list; a figure that misleads (a
  cut axis, mixed denominators, a small sample drawn as certain); a
  broken link or an off-site load.
- It re-reads at least every source behind a headline number (A1, A4, C1,
  C2, G2, H2) itself.

**Checks:** its report and the confirmation in `build/Blog1/review.md`.

## BL5: the user reads it, then it goes live

**Result:** the post is on thenoonlight.com, at the user's word.

- Tell the user the preview's address and the three titles. Wait.
- Apply what they change. A change to a number goes back through the
  ledger.
- On their word: set the date in the page, the index, the feed and the
  JSON-LD; fast-forward the site's `main` to `blog`; push; wait for Pages;
  compare the live pages with the worktree's byte for byte; fetch the
  feed and the preview image. Remove the worktree.
- Update the worktable.

**Checks:** live HTML identical; `/blog/`, the post, the feed, the sitemap
and the image answer 200; the home page still draws.

## Order

BL0 and BL1 don't depend on each other. Then BL2, BL3, BL4, BL5.

## Done when

The first post is live with every number traceable to a source read at the
source, the next post is a template away, and the worktable says so.

## Later posts (candidates, not promises)

Each has a design record here already: the map at any zoom
(MAP_ZOOM_SPRINT.md, "The decision"); what Noon deletes and what it
refuses to (the cleanup rules, LAUNCH_SPRINT.md PL13); one runtime, on your
Mac or over SSH (SSH_SPRINT.md); typing that never waits for a disk
(TERMINAL_SPRINT.md, with its before and after numbers).

## What the research says Noon itself could do better

Noted at the user's request, in [FOLLOW_UPS.md](FOLLOW_UPS.md) ("From the
blog's research"). None is ticketed.
